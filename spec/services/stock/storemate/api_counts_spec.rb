require "rails_helper"

# Where a person chose the readings of StoreMate's API as the source (#21):
# the proposals at a take-over and the stock files rest on the last good
# reading and on no upload, and a variant whose number is not sure has its
# reason instead of one.
RSpec.describe "Where StoreMate's API counts" do
  let(:now) { Time.utc(2026, 12, 25, 10) }
  let!(:supplier) { create(:fnc_supplier) }

  around do |example|
    travel_to(now) { with_env("SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN, "STOREMATE_SOURCE" => "api") { example.run } }
  end

  before { decide_warehouses }

  def holdings = Stock::Storemate::Holdings.current
  def shop_ids(product, variant, sku = nil) = { shopify_product_id: "gid://shopify/Product/#{product}", shopify_variant_id: variant && "gid://shopify/ProductVariant/#{variant}", sku: sku }
  # What a reading says, without a wait for the person: the source is what is tested here.
  def reading(units: [], sales: [], without_units: [], **meta)
    result = read_storemate(api_answer(units: units, sales: sales, without_units: without_units, **meta))
    result.status == "waiting" ? Stock::Storemate::Reading.new.use(result.reading.id, by: "owner@example.com") : result.reading
  end

  it "takes the last good reading and no upload, and the upload again once it is chosen" do
    upload = use_export([ storemate_row(1, units: storemate_units(free: 1)) ])
    expect([ StoremateUpload.in_force, holdings ]).to eq([ nil, nil ])
    kept = reading(units: [ api_unit(1) ])

    expect(StoremateUpload.in_force).to eq(kept)
    with_env("STOREMATE_SOURCE" => "upload") { expect(StoremateUpload.in_force).to eq(upload) }
    with_env("STOREMATE_SOURCE" => "something") { expect(StoremateUpload.in_force).to eq(upload) }
    with_env("STOREMATE_SOURCE" => nil) { expect(StoremateUpload.in_force).to eq(upload) }
  end

  describe "a take-over" do
    before do
      products = waiting_products({ "Juna" => { "made-up-juna" => 4 }, "Tavi" => { "tavi-r" => 1, "tavi-d" => 1 } }, supplier: supplier)
      @juna, @tavi = products.values_at("Juna", "Tavi")
      read_waiting
    end

    def juna = variant_of("made-up-juna")
    def of(variant, id, purchase: 1, storemate: 60, **changes) = api_unit(id, purchase_id: purchase, variant_id: storemate, **api_shop(variant), **changes)
    def lines = take_overs.rows.flat_map(&:lines).to_h { |line| [ line.variant.sku, [ line.basis, line.proposal ] ] }

    it "proposes the free units less those sold and not linked, and 0 where nothing was bought" do
      reading(units: [ of(juna, 1), of(juna, 2), of(juna, 3), of(juna, 4, sale_linked: true, sale_status: "completed"), of(juna, 5, warehouse_id: 4, warehouse_name: StoremateHelpers::SENT) ], sales: [ api_sale ])

      expect(lines).to eq("made-up-juna" => [ "export", 2 ], "tavi-r" => [ "none_bought", 0 ], "tavi-d" => [ "none_bought", 0 ])
      expect(holdings.for(juna)).to have_attributes(units: 5, free: 3, linked: 1, left_out: { StoremateHelpers::SENT => 1 }, doubt: nil, proposal: 2)
    end

    it "holds up only the variants with a unit in a warehouse nobody decided about" do
      regular = variant_of("tavi-r")
      reading(units: [ of(juna, 1), of(regular, 2, purchase: 2, storemate: 61), of(regular, 3, purchase: 2, storemate: 61, warehouse_id: 8, warehouse_name: "Shelf Z") ])
      expect(lines).to include("made-up-juna" => [ "export", 1 ], "tavi-r" => [ "undecided", nil ], "tavi-d" => [ "none_bought", 0 ])

      StoremateWarehouse.decide_numbers!({ "8" => "true" }, by: "anna@example.com")
      expect(lines).to include("tavi-r" => [ "export", 2 ])
    end

    it "is not held up by a sold unit in such a warehouse" do
      reading(units: [ of(juna, 1), of(juna, 2, warehouse_id: 8, warehouse_name: "Shelf Z", sale_linked: true, sale_status: "completed") ])
      expect(lines["made-up-juna"]).to eq([ "export", 1 ])
    end

    it "names its doubt where StoreMate's units or sales are not clear, and proposes nothing" do
      regular, deluxe = variant_of("tavi-r"), variant_of("tavi-d")
      both = [ of(regular, 2, purchase: 2, storemate: 61), of(deluxe, 3, purchase: 3, storemate: 62), of(juna, 1) ]
      {
        # Fewer units than were bought.
        { without_units: [ api_without_units(2, variant_id: 61, **api_shop(regular)) ] } => { "tavi-r" => "no_units", "tavi-d" => "export" },
        # A purchase of the product on no variant, or one with the SKU of a variant.
        { units: [ *both, api_unit(4, purchase_id: 4, variant_id: nil, shopify_product_id: api_shop(regular)[:shopify_product_id]) ] } => { "tavi-r" => "not_told", "tavi-d" => "not_told" },
        { units: [ *both, api_unit(4, purchase_id: 4, variant_id: 77, sku: "TAVI-D") ] } => { "tavi-r" => "export", "tavi-d" => "not_told" },
        # Units of the product sold on no variant, or on one nobody bought.
        { sales: [ api_sale(variant_id: nil) ] } => { "tavi-r" => "sold_unplaced", "tavi-d" => "sold_unplaced", "made-up-juna" => "sold_unplaced" },
        { sales: [ api_sale(product_id: 41, variant_id: nil) ] } => { "tavi-r" => "export", "tavi-d" => "export" }
      }.each do |changes, bases|
        travel 1.minute
        reading(**{ units: both }.merge(changes))
        expect(lines.slice(*bases.keys).transform_values(&:first)).to eq(bases), changes.keys.join
        expect(lines.values.select { |basis, _| basis != "export" && basis != "none_bought" }.map(&:last).compact).to eq([])
      end
    end

    it "names its doubt where a sale under another of StoreMate's products may be of the variant" do
      regular, deluxe = variant_of("tavi-r"), variant_of("tavi-d")
      both = [ of(regular, 2, purchase: 2, storemate: 61), of(deluxe, 3, purchase: 3, storemate: 62) ]
      again = { product_id: 90, variant_id: 91 }
      sold = ->(**changes) { [ api_sale(**again, **changes) ] }
      {
        # The sale names the shop's variant itself, with and without a purchase behind it.
        { sales: sold.call(shopify_variant_id: regular.shopify_variant_id) } => %w[sold_unplaced export],
        # The purchases of the sale's product name the shop's product, or the SKU.
        { units: [ *both, api_unit(4, purchase_id: 4, **again, variant_id: 92, sale_linked: true, sale_status: "completed", shopify_product_id: api_shop(regular)[:shopify_product_id]) ], sales: sold.call } => %w[sold_unplaced sold_unplaced],
        { units: [ *both, api_unit(4, purchase_id: 4, **again, sku: "TAVI-D", sale_linked: true, sale_status: "completed") ], sales: sold.call } => %w[export sold_unplaced],
        # A title alone, another variant of the shop, and the SKU of another variant of that product say nothing.
        { sales: sold.call } => %w[export export],
        { sales: sold.call(shopify_variant_id: juna.shopify_variant_id) } => %w[export export],
        { units: [ *both, api_unit(4, purchase_id: 4, **again, variant_id: 92, sku: "TAVI-D", sale_linked: true, sale_status: "completed") ], sales: sold.call } => %w[export export]
      }.each do |changes, bases|
        travel 1.minute
        reading(**{ units: both }.merge(changes))
        expect(lines.values_at("tavi-r", "tavi-d").map(&:first)).to eq(bases), changes.inspect
        listed = holdings.list("sold_unplaced").map { |entry| entry.values_at("product", "variant", "units") }
        expect(listed).to eq(bases.include?("sold_unplaced") ? [ [ 90, 91, 1 ] ] : [])
      end
    end

    it "takes a sale off that the purchases of a second product of StoreMate's place, without a doubt" do
      again = { product_id: 90, variant_id: 91 }
      reading(units: [ of(juna, 1), of(juna, 2), of(juna, 3, purchase: 2, **again) ], sales: [ api_sale(**again, shopify_variant_id: juna.shopify_variant_id) ])
      expect(lines["made-up-juna"]).to eq([ "export", 2 ])
    end

    it "asks the database for no product one by one, whatever the source" do
      more = ->(names) { waiting_products(names.to_h { |name| [ name, { "made-up-#{name.downcase}" => 1 } ] }, supplier: supplier) }
      queries = lambda do
        count = 0
        counter = ->(*, payload) { count += 1 if payload[:sql].include?('FROM "shop_products"') }
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { take_overs.rows }
        count
      end
      reading(units: [ of(juna, 1) ])
      use_export([ storemate_row(1, units: storemate_units(free: 1)) ])
      before = %w[api upload].map { |source| with_environment("STOREMATE_SOURCE" => source) { queries.call } }
      more.call(%w[Runa Sefa Tolu Umaro])
      expect(take_overs.rows.size).to eq(6)
      expect(%w[api upload].map { |source| with_environment("STOREMATE_SOURCE" => source) { queries.call } }).to eq(before)
    end

    it "does not say none was bought where only the SKU of an unclear purchase names the variant" do
      reading(units: [ api_unit(1, variant_id: nil, sku: "TAVI-D") ])
      expect(lines).to include("tavi-d" => [ "not_told", nil ], "tavi-r" => [ "none_bought", 0 ])
    end

    it "names sales on no variant as no doubt where no unit is free" do
      reading(units: [ of(juna, 1, sale_linked: true, sale_status: "completed") ], sales: [ api_sale(variant_id: nil) ])
      expect(lines["made-up-juna"]).to eq([ "export", 0 ])
    end

    it "proposes nothing from a reading older than a day, one without StoreMate's own time, or none" do
      expect(lines["made-up-juna"]).to eq([ "no_export", nil ])
      reading(units: [ of(juna, 1) ])
      travel 23.hours + 55.minutes
      expect(lines["made-up-juna"]).to eq([ "export", 1 ])
      travel 1.second
      expect(lines.values.uniq).to eq([ [ "old_export", nil ] ])
      expect(holdings.for(juna)).to have_attributes(doubt: :old, proposal: nil)

      reading(units: [ of(juna, 1) ], shopify_sales_synced_at: nil)
      expect(lines["made-up-juna"]).to eq([ "old_export", nil ])
    end

    it "is logged with the reading it rests on, which is then never forgotten" do
      stub_const("StoremateUpload::READINGS_KEPT", 2)
      named = reading(units: [ of(juna, 1), of(juna, 2) ])
      Imports::Decisions.new(@juna, by: "owner@example.com").take_over_stock({ juna.id => 2 }, seen: { juna.id => juna.shop_read_at.utc.iso8601(6) })
      expect(ImportDecision.order(:id).last.details["variants"].sole["export"]).to eq("upload" => named.id, "source" => "api", "free" => 2, "unlinked_sales" => 0, "proposed" => 2)

      6.times do |index|
        travel 1.minute
        reading(units: [ of(juna, 1), of(juna, 2) ], sales: [ api_sale(product_id: 900 + index) ])
      end
      expect(StoremateUpload.readings.order(:id).pluck(:state)).to eq(%w[passed passed passed kept])
      expect(named.reload).to have_attributes(state: "passed", purchases: be_empty)
    end
  end

  describe "a stock file" do
    before { stock_file_basis(supplier) && store_inventory(shop_rows, at: now - 10.minutes) }

    def tavi(id, variant = 21, **changes) = api_unit(id, purchase_id: 1, product_id: 402, variant_id: 600 + variant, **shop_ids(2, variant), **changes)
    def beside = stock_plan.beside.to_h { |entry| [ entry.variant.sku, entry.reason ] }
    def make = stock_maker.one_product("gid://shopify/Product/2")

    it "is made on a reading, keeps until when StoreMate knew the sales, and asks for nobody's word on a second file" do
      kept = reading(units: [ tavi(1), tavi(2, sale_linked: true, sale_status: "completed") ])
      expect(stock_plan.blockers).to eq([])

      file = make
      expect(file).to have_attributes(storemate_upload: kept, units_known_until: now - 5.minutes)
      expect(file.rows.map { |row| [ row.sku, row.free_units ] }).to eq([ [ "TAVI-R", 1 ] ])
    end

    it "stays valid while StoreMate says the same, and while the rows stay the same" do
      reading(units: [ tavi(1) ])
      file = make
      text = stock_maker.text(file)
      travel 1.hour
      reading(units: [ tavi(1) ])
      expect(stock_maker.text(file.reload)).to eq(text)
      expect(file).to have_attributes(storemate_upload: StoremateUpload.reading, units_known_until: now - 5.minutes)

      travel 1.hour
      reading(units: [ tavi(1) ], sales: [ api_sale(product_id: 900) ])
      expect(file.reload.storemate_upload.state).to eq("passed")
      expect(stock_maker.text(file)).to eq(text)

      travel 1.hour
      reading(units: [ tavi(1), tavi(2) ])
      expect(refusal { stock_maker.text(file) }).to eq([ :file_out_of_date ])
    end

    it "keeps the reading it was made on, and the others stay bounded" do
      stub_const("StoremateUpload::READINGS_KEPT", 2)
      reading(units: [ tavi(1) ])
      file = make
      6.times do |index|
        travel 1.minute
        reading(units: [ tavi(1) ], sales: [ api_sale(product_id: 900 + index) ])
      end

      expect(StoremateUpload.readings.order(:id).pluck(:state)).to eq(%w[passed passed passed kept])
      expect(file.reload.storemate_upload.purchases).to be_empty
    end

    it "leaves the variants beside whose number is not sure, each with its reason, and makes the others" do
      reading(units: [ tavi(1), tavi(2, 22, purchase_id: 2, warehouse_id: 8, warehouse_name: "Shelf Z") ])
      expect(beside).to eq("TAVI-D" => :warehouse_undecided)
      expect(stock_plan.blockers).to eq([])

      travel 1.minute
      reading(units: [ tavi(1), tavi(2, 22, purchase_id: 2) ], without_units: [ api_without_units(2, product_id: 402, variant_id: 622, **shop_ids(2, 22)) ])
      expect(beside).to eq("TAVI-D" => :units_missing)
    end

    it "leaves a variant beside where a sale under another of StoreMate's products may be of it" do
      again = { product_id: 90, variant_id: 91 }
      reading(units: [ tavi(1) ], sales: [ api_sale(**again, shopify_variant_id: "gid://shopify/ProductVariant/21") ])
      expect(beside).to eq("TAVI-R" => :sales_unassigned)
      reading(units: [ tavi(1) ], sales: [ api_sale(**again, shopify_variant_id: "gid://shopify/ProductVariant/22") ])
      expect(beside).to eq({})
      reading(units: [ tavi(1), tavi(2, 21, purchase_id: 2, **again) ], sales: [ api_sale(**again, shopify_variant_id: "gid://shopify/ProductVariant/21") ])
      expect([ beside, stock_plan.blockers ]).to eq([ {}, [] ])
    end

    it "gives the free units of a purchase without a product, says apart that some are not entered, and asks again for more alone" do
      elsewhere = { product_id: 90, variant_id: 91, product_title: "Made-up Elsewhere" }
      free = ->(count) { Array.new(count) { |index| api_unit(50 + index, purchase_id: 5, **elsewhere) } }
      partly = [ api_without_units(5, quantity: 2, **elsewhere) ]
      shown = -> { stock_plan.unplaced.map { |entry| [ entry.free, entry.partly ] } }
      reading(units: [ tavi(1), *free.call(1) ], without_units: partly)
      expect(shown.call).to eq([ [ 1, true ] ])
      expect(stock_plan.shown("units")).to eq([ { "id" => "purchase 5", "title" => "Made-up Elsewhere", "sku" => nil, "units" => 1 } ])
      looked_at("units")

      reading(units: [ tavi(1), *free.call(1) ])
      expect([ shown.call, stock_plan.unplaced_open ]).to eq([ [ [ 1, false ] ], [] ])
      reading(units: [ tavi(1), *free.call(2) ], without_units: partly)
      expect([ shown.call, stock_plan.unplaced_open.size ]).to eq([ [ [ 2, true ] ], 1 ])
      reading(units: [ tavi(1) ], without_units: partly)
      expect(shown.call).to eq([ [ nil, false ] ])
    end

    it "gives no number to a variant with free units where StoreMate's sales are not five minutes newer than the shop" do
      reading(units: [ tavi(1) ], shopify_sales_synced_at: (5.minutes + 1.second).ago.utc.iso8601)
      expect(beside).to eq("TAVI-R" => :export_before)
      reading(units: [ tavi(1) ], shopify_sales_synced_at: 5.minutes.ago.utc.iso8601)
      expect(beside).to eq({})
    end

    it "is not made on a reading older than a day, one without StoreMate's own time, or none" do
      expect(stock_plan.blockers).to include(:no_upload)
      reading(units: [ tavi(1) ], shopify_sales_synced_at: nil)
      expect(refusal { make }).to eq([ :upload_old ])
      reading(units: [ tavi(1) ])
      expect(refusal { make }).to be_nil
      travel 23.hours + 56.minutes
      expect(stock_plan.blockers).to include(:upload_old)
    end

    it "is not made where the next reading took the place of this one meanwhile" do
      kept = reading(units: [ tavi(1) ])
      allow(StoremateUpload).to receive(:in_force).and_return(kept)
      StoremateUpload.where(id: kept.id).update_all(state: "passed")
      expect(refusal { make }).to eq([ :upload_partly ])
    end
  end

  it "lists the sales on no clear variant of a product that is there, and every purchase that lacks units" do
    products = waiting_products({ "Juna" => { "made-up-juna" => 4 } }, supplier: supplier)
    shop = api_shop(products.fetch("Juna").shop_product.shop_variants.sole)
    reading(units: [ api_unit(1, **shop), api_unit(2, purchase_id: 2, **shop) ], without_units: [ api_without_units(2, quantity: 2, **shop), api_without_units(3) ],
            sales: [ api_sale(quantity: 4), api_sale(variant_id: nil, quantity: 2), api_sale(variant_id: 77, variant_title: "Deluxe", quantity: 3), api_sale(product_id: 41, variant_id: nil) ])

    expect(holdings.lists).to eq(%w[proposed kept not_linked no_variant no_units sold_unplaced])
    expect(holdings.list("sold_unplaced").map { |entry| entry.values_at("variant", "variant_title", "units") }).to eq([ [ nil, "Regular", 2 ], [ 77, "Deluxe", 3 ] ])
    expect(holdings.list("no_units").map { |purchase| [ purchase.storemate_purchase_id, purchase.amount, purchase.units_count ] }).to eq([ [ 2, 3, 1 ], [ 3, 1, 0 ] ])
    expect(holdings.counts).to include("sold_unplaced" => 2, "no_units" => 2)
  end
end
