require "rails_helper"

# The one writer of a stock file (#51): what it keeps, that it checks every
# condition when the file is made and again when it is downloaded, and that
# it writes nothing else and asks nobody.
RSpec.describe InventoryFiles::Maker do
  let(:now) { Time.utc(2026, 12, 25, 10) }
  let!(:supplier) { create(:fnc_supplier) }
  let(:orrin) { "gid://shopify/Product/1" }
  let(:tavi) { "gid://shopify/Product/2" }

  around do |example|
    travel_to(now) { with_env("SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN) { example.run } }
  end

  before do
    stock_file_basis(supplier)
    store_inventory(shop_rows)
    use_export(usual_purchases)
  end

  def numbers(file) = file.rows.to_h { |row| [ row.shopify_variant_id[/\d+\z/].to_i, [ row.on_hand_current, row.on_hand_new ] ] }

  # Every table but the four of the stock file, row by row.
  def everything_else
    ApplicationRecord.connection.tables.sort.without("inventory_files", "inventory_file_rows", "inventory_confirmations", "inventory_headers", "schema_migrations", "ar_internal_metadata").to_h do |table|
      [ table, ApplicationRecord.connection.select_all("SELECT * FROM #{ApplicationRecord.connection.quote_table_name(table)} ORDER BY 1").to_a ]
    end
  end

  describe "#one_product" do
    it "keeps what the file said: who, when, the reading, the export, and per row the numbers and what they came from" do
      file = stock_maker.one_product(orrin)

      expect(file).to have_attributes(
        kind: "one_product", made_by: "anna@example.com", created_at: now, shop_domain: ShopifyHelpers::SHOP, format: InventoryFiles::Csv::FORMAT, reading: ShopInventoryReading.current, header: InventoryHeader.current,
        storemate_upload: StoremateUpload.current, location_id: "gid://shopify/Location/11", location_name: "Main Warehouse", rows_count: 1, beside: {}, postponed: 0,
        others: { "21" => 5, "22" => 0, "3" => 4 }, checked_at: nil
      )
      expect(file.rows.sole).to have_attributes(
        shopify_product_id: orrin, shopify_variant_id: "gid://shopify/ProductVariant/1", handle: "made-up-orrin", product_title: "Made-up Saga - Orrin | by Nimbus Studio", sku: "ORRIN",
        free_units: 0, available: 2, committed: 1, unavailable: 0, on_hand_current: 3, on_hand_new: 1, outcome: nil
      )
    end

    it "takes the rows of that product alone, and refuses one with nothing to change or of another class" do
      expect(numbers(stock_maker.one_product(tavi))).to eq(21 => [ 5, 1 ])
      expect(refusal { stock_maker.one_product("gid://shopify/Product/3") }).to eq([ :product_not_there ])
      expect(refusal { stock_maker.one_product("") }).to eq([ :product_not_there ])
    end

    it "is refused with every reason that holds when it is made" do
      travel 25.hours

      expect(refusal { stock_maker.one_product(orrin) }).to eq([ :reading_old, :upload_old ])
      expect(InventoryFile.count).to eq(0)
    end
  end

  describe "#whole" do
    it "is refused before a try worked, and has every row after it" do
      expect(refusal { stock_maker.whole }).to eq([ :not_tried, :products_not_looked_at ])
      tried
      use_export(usual_purchases)

      expect(numbers(stock_maker.whole)).to eq(21 => [ 5, 1 ])
    end

    it "is refused before a person looked at a listing the app cannot read, which the try does not wait for" do
      tried
      use_export(usual_purchases)
      catalogue_card("【PRE-ORDER】星空 1:6 レム", id: 501, walk: CatalogWalk.last)

      expect(refusal { stock_maker.whole }).to eq([ :listings_not_looked_at ])
      expect(stock_maker.one_product(tavi)).to be_persisted
    end

    it "is refused where nothing differs" do
      tried
      read_shop_again([ file_row(1, "Orrin", level: [ 0, 1, 1 ]) ])
      use_export(usual_purchases.last(1))

      expect(refusal { stock_maker.whole }).to eq([ :nothing_to_set ])
    end
  end

  it "is refused where the reading was replaced or the export went out of use while the file was made" do
    stale = shop_list.tap(&:reading)
    travel 1.minute
    store_inventory(shop_rows)
    expect(refusal { described_class.new(by: "anna@example.com", list: -> { stale }).one_product(orrin) }).to eq([ :reading_replaced ])

    upload = StoremateUpload.current
    use_export(usual_purchases)
    allow(StoremateUpload).to receive(:current).and_return(upload)
    expect(refusal { stock_maker.one_product(orrin) }).to eq([ :upload_partly ])
    # Another export came into use between finding the one and holding it.
    old = StoremateUpload.where(state: "replaced").last || upload
    allow(StoremateUpload).to receive(:current).and_return(old)
    allow(old).to receive_messages(lock!: old, in_use?: false)
    allow(Stock::Storemate::Holdings).to receive(:new).and_raise("an export that is out of use was read")
    expect(refusal { stock_maker.one_product(orrin) }).to eq([ :upload_partly ])
  end

  it "holds off another file and every decision about the older products while it works" do
    sent = []
    ActiveSupport::Notifications.subscribed(->(*, payload) { sent << payload[:sql] }, "sql.active_record") { stock_maker.one_product(orrin) }

    expect(described_class::LOCK).to eq(OlderProducts::Decisions::LOCK)
    held = sent.index("SELECT pg_advisory_xact_lock(#{described_class::LOCK.join(', ')})")
    expect(held).to be_present.and be < sent.index { |sql| sql.include?("older_product_decisions") }
  end

  it "says who, or makes nothing" do
    expect { described_class.new(by: " ", list: -> { shop_list }) }.to raise_error(ArgumentError)
  end

  describe "#confirm" do
    before { catalogue_card("【PRE-ORDER】星空 1:6 レム", id: 501, walk: CatalogWalk.last) }

    def digest(kind = "listings") = described_class.digest(stock_plan.shown(kind))

    it "keeps who looked at what, with their number" do
      row = stock_maker.confirm("listings", digest: digest)

      expect(row).to have_attributes(kind: "listings", shown: [ { "id" => "501", "title" => "【PRE-ORDER】星空 1:6 レム" } ], shown_count: 1, confirmed_by: "anna@example.com", created_at: now)
      expect { row.update!(shown_count: 2) }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect { row.destroy! }.to raise_error(ActiveRecord::ReadOnlyRecord)
    end

    it "keeps of the units what the page showed and nothing else, and nothing where one is another by now or too many are named" do
      strays = (1..52).map { |id| storemate_row(100 + id, product_full_title: "Made-up Stray #{id}", variant_sku: "S-#{id}", variant_id: 700 + id, units: storemate_units(free: 1)) }
      use_export([ *usual_purchases, *strays ])
      digests = stock_plan.shown("units").map { |entry| described_class.digest([ entry ]) }

      row = stock_maker.confirm_units(digests.first(2))
      expect([ row.shown_count, row.shown.map { |entry| entry["id"] } ]).to eq([ 2, stock_plan.unplaced.first(2).map(&:id) ])
      [ [], digests.first(51), [ digests[5], "0" * 24 ] ].each { |seen| expect(refusal { stock_maker.confirm_units(seen) }).to eq([ :shown_changed ]) }
      expect { stock_maker.confirm("units", digest: "any") }.to raise_error(ArgumentError)
      expect(InventoryConfirmation.count).to eq(1)
    end

    it "keeps nothing before the shop was read, or read completely" do
      use_export([ *usual_purchases, storemate_row(8, variant_sku: "STRAY", units: storemate_units(free: 1)) ])
      seen = [ digest("units") ]
      ShopInventoryReading.current.update_columns(variants_count: 99)
      expect(refusal { stock_maker.confirm_units(seen) }).to eq([ :reading_partly ])
      ShopInventoryReading.current.update_columns(shop_domain: "another-shop.myshopify.com")
      expect(refusal { stock_maker.confirm_units(seen) }).to eq([ :no_reading ])
      expect(refusal { stock_maker.confirm("products", digest: digest("products")) }).to eq([ :no_reading ])
      expect(InventoryConfirmation.count).to eq(0)
    end

    it "keeps nothing where the page showed another list, or where there is nothing to look at" do
      seen = digest
      catalogue_card("【PRE-ORDER】星空 1:6 ラム", id: 502, walk: CatalogWalk.last)

      expect(refusal { stock_maker.confirm("listings", digest: seen) }).to eq([ :shown_changed ])
      expect(refusal { stock_maker.confirm("sales", digest: digest("sales")) }).to eq([ :shown_changed ])
      expect(InventoryConfirmation.count).to eq(0)
    end
  end

  describe "#save_header" do
    it "keeps the names of the columns, who and when, and nothing of a line that is refused" do
      row = stock_maker.save_header("Handle,Title,Option 1 Name,Option 1 Value,Option 2 Name,Option 2 Value,Option 3 Name,Option 3 Value,SKU,HS Code,Location,On hand (current),On hand (new)")

      expect(row).to have_attributes(saved_by: "anna@example.com", created_at: now, left_out: [ "HS Code" ])
      expect(InventoryHeader.current).to eq(row)
      expect(refusal { stock_maker.save_header("made-up-orrin,Made-up,Title,Default Title") }).to eq([ :header_missing ])
      expect(InventoryHeader.count).to eq(2)
      expect { row.update!(saved_by: "ben@example.com") }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect { row.destroy! }.to raise_error(ActiveRecord::ReadOnlyRecord)
    end
  end

  describe "#text" do
    let(:file) { stock_maker.one_product(orrin) }

    it "gives the file as it was kept" do
      expect(stock_maker.text(file)).to eq(InventoryFiles::Csv.generate(file.rows, location: "Main Warehouse", columns: file.header.columns))
      # A file with the columns of an earlier version is not written with today's.
      InventoryFile.where(id: file.id).update_all(format: 0)
      expect(refusal { stock_maker.text(file.reload) }).to eq([ :file_out_of_date ])
      InventoryFile.where(id: file.id).update_all(format: InventoryFiles::Csv::FORMAT)
      # Nor one made with other names than the shop's export has by now.
      export_header(InventoryFiles::Csv::HEADERS.map { |name| name.sub("Option1", "Option 1") })
      expect(refusal { stock_maker.text(file.reload) }).to eq([ :file_out_of_date ])
      expect(stock_maker.text(stock_maker.one_product(orrin)).lines.first).to start_with("Handle,Title,Option 1 Name,Option 1 Value,Option2 Name")
      export_header
      expect(stock_maker.text(file.reload).lines.last).to eq("made-up-orrin,Made-up Saga - Orrin | by Nimbus Studio,Title,Default Title,,,,,ORRIN,Main Warehouse,,0,1,2,3,1\n")
    end

    it "gives none that says another thing than a file made now" do
      file
      expect(refusal { stock_maker.text(file) }).to be_nil

      # Its product is still listed after all.
      card = catalogue_card("【PRE-ORDER】Nimbus Studio Orrin", id: 102, walk: CatalogWalk.last)
      expect(refusal { stock_maker.text(file) }).to eq([ :file_out_of_date ])
      CatalogCard.where(id: card.id).delete_all
      # The import keeps it by now: the list no longer has its class.
      link = create(:prepared_product).create_shop_product!(shopify_product_id: orrin, origin: "existing", linked_by: "anna@example.com")
      expect(refusal { stock_maker.text(file) }).to eq([ :file_out_of_date ])
      ShopProduct.where(id: link.id).delete_all
      # The owner has a unit of it now.
      use_export([ bought(1, variant: 1, product: 1, units: storemate_units(free: 1)) ])
      expect(refusal { stock_maker.text(file) }).to eq([ :file_out_of_date ])
      use_export(usual_purchases)
      expect(refusal { stock_maker.text(file) }).to be_nil
      # The shop has another number, title or location.
      [ [ file_row(1, "Orrin", sku: "ORRIN", level: [ 1, 2, 1 ]) ], [ file_row(1, "Orrin 2", sku: "ORRIN", level: [ 2, 3, 1 ]) ] ].each do |rows|
        store_inventory(rows + shop_rows.drop(1))
        expect(refusal { stock_maker.text(file) }).to eq([ :file_out_of_date ])
      end
      store_inventory(shop_rows, location: "Side Warehouse")
      expect(refusal { stock_maker.text(file) }).to eq([ :file_out_of_date ])
      store_inventory(shop_rows)
      expect(refusal { stock_maker.text(file) }).to be_nil
      travel 25.hours
      expect(refusal { stock_maker.text(file) }).to eq([ :reading_old, :upload_old ])
    end

    it "gives none once a listing is known to show the product's picture (#165), and never sets such a product to 0" do
      file
      keeper = catalogue_card("【PRE-ORDER】Nimbus Studio Harbour Keeper", id: 102, walk: CatalogWalk.last, thumbnail_url: card_picture_url("keeper"))
      card_picture(keeper, seed: 7)
      expect(refusal { stock_maker.text(file) }).to be_nil
      shop_picture(1, 1, seed: 7)

      expect(refusal { stock_maker.text(file) }).to eq([ :file_out_of_date ])
      expect(refusal { stock_maker.one_product(orrin) }).to eq([ :product_not_there ])
      expect(stock_plan.no_longer_listed).to contain_exactly(tavi)
    end

    it "gives a whole file without looking again while pictures only take products away, and asks again for one that comes back unseen" do
      keeper = catalogue_card("【PRE-ORDER】Nimbus Studio Harbour Keeper", id: 102, walk: CatalogWalk.last, thumbnail_url: card_picture_url("keeper"))
      card_picture(keeper, seed: 7)
      shop_picture(1, 1, seed: 7)
      looked_at("products")
      expect(stock_plan.looked_at?("products")).to be(true)
      # The product's picture was replaced in the shop, and nothing says any more that it is listed.
      ShopPicture.sole.update!(fingerprint: print_of(8).to_s)
      expect(stock_plan.no_longer_listed).to contain_exactly(orrin, tavi)
      expect(stock_plan.looked_at?("products")).to be(false)

      looked_at("products")
      ShopPicture.sole.update!(fingerprint: print_of(7).to_s)
      expect(stock_plan.looked_at?("products")).to be(true)
    end

    it "checks the whole file's own conditions too" do
      tried
      use_export(usual_purchases)
      whole = stock_maker.whole
      expect(refusal { stock_maker.text(whole) }).to be_nil
      catalogue_card("【PRE-ORDER】星空 1:6 レム", id: 501, walk: CatalogWalk.last)

      expect(refusal { stock_maker.text(whole) }).to eq([ :listings_not_looked_at ])
    end
  end

  describe "#reverse" do
    let(:orrin_done) { file_row(1, "Orrin", sku: "ORRIN", level: [ 0, 1, 1 ]) }

    it "puts back what was there, with the file's number as the current one, and needs no export" do
      file = tried
      StoremateUpload.current.update_columns(created_at: 3.days.ago)
      back = stock_maker.reverse(file)

      expect(back).to have_attributes(kind: "reverse", reverse_of: file, storemate_upload: nil, rows_count: 1, beside: {})
      expect(back.rows.sole).to have_attributes(on_hand_current: 1, on_hand_new: 3, free_units: nil)
      expect(stock_maker.text(back).lines.last).to end_with(",Main Warehouse,,0,1,0,1,3\n")
    end

    it "respects a sale since: the number on hand is the file's still, and the row names it" do
      file = tried
      travel 1.minute
      read_shop_again([ file_row(1, "Orrin", sku: "ORRIN", level: [ -1, 1, 2 ]) ])

      expect(numbers(stock_maker.reverse(file))).to eq(1 => [ 1, 3 ])
    end

    it "waits for a reading started after the file was made, a fresh one, at the same location" do
      file = stock_maker.one_product(orrin)
      expect(refusal { stock_maker.reverse(file) }).to eq([ :reading_before ])
      travel 1.minute
      read_shop_again([ orrin_done ])
      expect(refusal { stock_maker.text(stock_maker.reverse(file)) }).to be_nil
      InventoryFile.where(id: file.id).update_all(location_id: "gid://shopify/Location/12")
      expect(refusal { stock_maker.reverse(file.reload) }).to eq([ :other_location ])
      travel 25.hours
      expect(refusal { stock_maker.reverse(file) }).to eq([ :reading_old, :other_location ])
    end

    it "needs a reading of this shop, with all its variants" do
      file = tried
      ShopInventoryItem.where(shopify_variant_id: "gid://shopify/ProductVariant/3").delete_all
      expect(refusal { stock_maker.reverse(file) }).to eq([ :reading_partly ])
      allow(InventoryHeader).to receive(:current).and_return(nil)
      expect(InventoryFiles::Reversal.new(list: shop_list, file: file).blockers).to eq([ :reading_partly, :no_header ])
      allow(InventoryHeader).to receive(:current).and_call_original
      ShopInventoryReading.update_all(shop_domain: "another-shop.myshopify.com")
      expect(refusal { stock_maker.reverse(file) }).to eq([ :no_reading ])
    end

    it "leaves a variant out that the import keeps, and one whose cells would run as a formula" do
      file = tried
      list = shop_list
      kept = list.variants.map { |variant| variant.with(kept: true, linked: false) }
      allow(list).to receive(:variants).and_return(kept)
      expect(InventoryFiles::Reversal.new(list: list, file: file)).to have_attributes(rows: [], left_out: { kept: 1 })

      travel 1.minute
      read_shop_again([ file_row(1, "Orrin", sku: "=ORRIN", level: [ 0, 1, 1 ]) ])
      expect(InventoryFiles::Reversal.new(list: shop_list, file: file)).to have_attributes(rows: [], left_out: { cells: 1 })
    end

    it "leaves a row out that the shop never took, or whose variant is gone, is kept by the import or is not counted any more" do
      file = stock_maker.one_product(orrin)
      travel 1.minute
      { [ 2, 3, 1 ] => {}, [ 0, 2, 2 ] => {}, nil => {}, [ 0, 1, 1 ] => { tracked: false } }.each do |level, change|
        read_shop_again([ file_row(1, "Orrin", sku: "ORRIN", level: level, **change) ])
        expect(refusal { stock_maker.reverse(file) }).to eq([ :nothing_to_put_back ]), level.inspect
      end
      read_shop_again([ file_row(3, "Mira") ])
      expect(refusal { stock_maker.reverse(file) }).to eq([ :nothing_to_put_back ])
      read_shop_again([ orrin_done ])
      expect(numbers(stock_maker.reverse(file))).to eq(1 => [ 1, 3 ])
      create(:prepared_product).create_shop_product!(shopify_product_id: orrin, origin: "existing", linked_by: "anna@example.com")
      expect(InventoryFiles::Reversal.new(list: shop_list, file: file).left_out).to eq(kept: 1)
      expect(refusal { stock_maker.reverse(file) }).to eq([ :nothing_to_put_back ])
    end

    it "undoes no undo" do
      back = stock_maker.reverse(tried)
      travel 1.minute
      read_shop_again(shop_rows)

      expect(refusal { stock_maker.reverse(back) }).to eq([ :not_reversible ])
    end
  end

  it "never changes and never deletes what a file said" do
    file = stock_maker.one_product(orrin)

    expect { file.update!(made_by: "someone@example.com") }.to raise_error(ActiveRecord::ReadonlyAttributeError)
    expect { file.rows.sole.update!(on_hand_new: 9) }.to raise_error(ActiveRecord::ReadonlyAttributeError)
    expect { file.destroy! }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect { file.rows.sole.destroy! }.to raise_error(ActiveRecord::ReadOnlyRecord)
  end

  it "writes its own tables and nothing else, queues nothing, asks nobody, and logs counts" do
    tried
    use_export(usual_purchases)
    catalogue_card("【PRE-ORDER】星空 1:6 レム", id: 501, walk: CatalogWalk.last)
    before = everything_else
    lines = []
    allow(EventLog).to receive(:write) { |_level, event, context| lines << [ event, context ] }

    stock_maker.confirm("listings", digest: described_class.digest(stock_plan.shown("listings")))
    whole = stock_maker.whole
    stock_maker.text(whole)
    stock_maker.reverse(InventoryFile.first)

    expect(everything_else).to eq(before)
    expect(ActiveJob::Base.queue_adapter.enqueued_jobs).to be_empty if ActiveJob::Base.queue_adapter.respond_to?(:enqueued_jobs)
    expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
    expect(lines.map(&:first).uniq).to eq([ "inventory.file_made" ])
    expect(lines.map(&:last).inspect).not_to match(/Made-up|ORRIN|TAVI|example\.com/)
  end
end
