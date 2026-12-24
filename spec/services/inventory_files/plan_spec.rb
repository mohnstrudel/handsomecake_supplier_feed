require "rails_helper"

# What a stock file would say (#51): which variants are in it, with which
# number, which are named beside it, and on what conditions a file is made
# at all. Each condition has an example that fails without it.
RSpec.describe InventoryFiles::Plan do
  let(:now) { Time.utc(2026, 12, 25, 10) }
  let!(:supplier) { create(:fnc_supplier) }
  let(:orrin) { "gid://shopify/Product/1" }
  let(:tavi) { "gid://shopify/Product/2" }

  around do |example|
    travel_to(now) { with_env("SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN) { example.run } }
  end

  before { stock_file_basis(supplier) }

  # The shop as it is now, and the owner's export after it.
  def ready(rows: shop_rows, purchases: usual_purchases, **export)
    store_inventory(rows)
    use_export(purchases, **export)
    stock_plan
  end

  def numbers(plan) = plan.rows.to_h { |row| [ row.shopify_variant_id[/\d+\z/].to_i, [ row.on_hand_current, row.on_hand_new ] ] }
  def beside(plan) = plan.beside.to_h { |entry| [ entry.variant.variant_id[/\d+\z/].to_i, entry.reason ] }

  describe "the rows" do
    it "sets the owner's free units, with what is ordered and set aside on top, for the products no longer listed alone" do
      plan = ready(rows: shop_rows(orrin: [ 2, 6, 1 ]))

      expect(plan.blockers).to eq([])
      # Orrin: 1 ordered and 3 set aside stay; Tavi's regular edition: the one free unit. Mira is still listed.
      expect(numbers(plan)).to eq(1 => [ 6, 4 ], 21 => [ 5, 1 ])
      expect(plan.rows.map { |row| [ row.free_units, row.committed, row.unavailable, row.available_new ] }).to eq([ [ 0, 1, 3, 0 ], [ 1, 0, 0, 1 ] ])
      expect(plan.right.map(&:sku)).to eq([ "TAVI-D" ])
      expect([ plan.beside, plan.selling_on, plan.untracked ]).to eq([ [], [], [] ])
    end

    it "raises a number too, where the owner has more units than the shop says" do
      expect(numbers(ready(rows: shop_rows(regular: [ 0, 0, 0 ]), purchases: [ bought(1, variant: 21, product: 2, units: storemate_units(free: 2)) ]))[21]).to eq([ 0, 2 ])
    end

    it "covers the orders where the shop has sold more than it had" do
      # 2 ordered, nothing on hand: available stands at -2.
      expect(numbers(ready(rows: shop_rows(orrin: [ -2, 0, 2 ])))[1]).to eq([ 0, 2 ])
    end

    it "writes the title, the handle, the options and the SKU as the shop has them" do
      row = ready.rows.last

      expect(row.to_h).to include(handle: "made-up-tavi", product_title: "Made-up Saga - Tavi | by Nimbus Studio", options: [ { "name" => "Edition", "value" => "Regular" } ], sku: "TAVI-R")
    end

    it "has no variant the import keeps, nor any other of its product" do
      kept = stocked_product(skus: %w[made-up-a made-up-b], managed: true, listing: { supplier: supplier })
      kept.shop_variants.last.update_columns(managed_since: nil, managed_by: nil, purchases_count_from: nil)
      rows = kept.shop_variants.map { |variant| inventory_row_of(variant, title: "Made-up Saga - Kept | by Nimbus Studio", vendor: "Nimbus Studio", level: [ 2, 2, 0 ]) }
      ShopProductSighting.note!([ kept.shop_product.shopify_product_id ], at: 7.days.ago)

      expect(numbers(ready(rows: shop_rows + rows)).keys).to eq([ 1, 21 ])
    end

    it "has no product the import has linked to a listing" do
      linked = stocked_product(skus: %w[made-up-linked], listing: { supplier: supplier })
      ShopProductSighting.note!([ linked.shop_product.shopify_product_id ], at: 7.days.ago)
      row = inventory_row_of(linked.shop_variants.sole, title: "Made-up Saga - Linked | by Nimbus Studio", vendor: "Nimbus Studio")

      expect(numbers(ready(rows: shop_rows + [ row ])).keys).to eq([ 1, 21 ])
    end

    it "has no product of a vendor that is not this supplier's, none that is left out, and none that is not clear" do
      ready
      VendorDecision.create!(vendor: "Nimbus Studio", not_suppliers: true, decided_by: "anna@example.com")
      expect(stock_plan.rows).to eq([])
      VendorDecision.create!(vendor: "Nimbus Studio", not_suppliers: false, decided_by: "anna@example.com")
      expect(numbers(stock_plan).keys).to eq([ 1, 21 ])

      OlderProductDecision.create!(shopify_product_id: orrin, kind: "left_out", product_title: "Made-up Saga - Orrin | by Nimbus Studio", vendor: "Nimbus Studio", decided_by: "anna@example.com")
      expect(numbers(stock_plan).keys).to eq([ 21 ])

      catalogue_card("【IN-STOCK】Nimbus Studio Tavi 2.0", id: 102, walk: CatalogWalk.last)
      expect(numbers(stock_plan)).to eq({})
    end

    it "follows the class as it is now: a listing that is back takes its product out" do
      ready
      create(:product, supplier: supplier, external_id: "777", original_title: "【PRE-ORDER】Nimbus Studio 1:6 Orrin", last_seen_at: now)

      expect(numbers(stock_plan).keys).to eq([ 21 ])
    end
  end

  describe "what is beside the file" do
    it "names a variant that is not tracked or not stocked at the location, and has no row for it" do
      rows = [ file_row(1, "Orrin", tracked: false), file_row(21, "Tavi", product: 2, options: { "Edition" => "Regular" }, level: nil) ]
      plan = ready(rows: rows, purchases: [ bought(1, variant: 9, product: 9, units: storemate_units(linked: 1)) ])

      expect([ numbers(plan), beside(plan) ]).to eq([ {}, { 1 => :untracked, 21 => :not_stocked } ])
      expect([ plan.untracked.size, plan.left_out.transform_values(&:size) ]).to eq([ 1, { not_stocked: 1 } ])
    end

    it "names a variant that goes on selling when out of stock, and sets its number all the same" do
      plan = ready(rows: [ file_row(1, "Orrin", policy: "CONTINUE", level: [ 2, 2, 0 ]), file_row(3, "Mira", policy: "CONTINUE") ])

      expect([ numbers(plan), plan.selling_on.map(&:variant_id) ]).to eq([ { 1 => [ 2, 0 ] }, [ "gid://shopify/ProductVariant/1" ] ])

      # One that is not tracked is named once, under that.
      store_inventory([ file_row(1, "Orrin", policy: "CONTINUE", tracked: false) ])
      expect([ stock_plan.selling_on, stock_plan.untracked.size ]).to eq([ [], 1 ])
    end

    it "names a variant whose units are not sure instead of setting it to 0" do
      plan = ready(purchases: [ storemate_row(1, shopify_product_id: 2, variant_id: nil, units: storemate_units(free: 1)), bought(2, variant: 1, product: 1, amount: 1) ])

      expect([ numbers(plan), beside(plan) ]).to eq([ {}, { 1 => :units_missing, 21 => :units_unassigned, 22 => :units_unassigned } ])
    end

    it "names a variant whose numbers do not add up, or whose cells would run as a formula" do
      rows = [ file_row(1, "Orrin", level: [ 2, 1, 0 ]), file_row(21, "Tavi", product: 2, sku: "=1+1", options: { "Edition" => "Regular" }), file_row(22, "Tavi", product: 2, position: 2, options: { "Edition" => "Deluxe" }) ]
      plan = ready(rows: rows, purchases: [ bought(1, variant: 9, product: 9, units: storemate_units(linked: 1)) ])

      expect([ numbers(plan), beside(plan) ]).to eq([ { 22 => [ 2, 0 ] }, { 1 => :numbers, 21 => :cells } ])
      store_inventory(rows.drop(1).unshift(file_row(1, "Orrin", level: [ 2, 1, -1 ])))
      expect(beside(stock_plan)).to include(1 => :numbers)
    end
  end

  describe "the conditions" do
    it "makes no file without a complete reading of the shop" do
      use_export(usual_purchases)
      ShopInventoryReading.current.update_columns(shop_domain: "another-shop.myshopify.com")

      expect(stock_plan.blockers).to include(:no_reading)
      expect(stock_plan.rows).to eq([])
    end

    it "makes no file from a reading more than 24 hours old" do
      ready
      travel 24.hours
      expect(stock_plan.blockers).not_to include(:reading_old)
      travel 1.second
      expect(stock_plan.blockers).to include(:reading_old)
    end

    it "makes no file from a part of a reading or of an export" do
      ready
      StorematePurchase.order(:id).first.then { |row| StorematePurchase.where(id: row.id).delete_all }
      expect(stock_plan.blockers).to eq([ :upload_partly ])
      ShopInventoryItem.where(shopify_variant_id: "gid://shopify/ProductVariant/3").delete_all
      expect(stock_plan.blockers).to eq([ :reading_partly, :upload_partly ])
    end

    it "makes no file without two complete walks of the catalogue" do
      ready
      CatalogWalk.first.update_columns(completed_at: 31.days.ago)

      expect(stock_plan.blockers).to eq([ :no_basis ])
    end

    it "makes no file, and works out no number, without an export of StoreMate in use" do
      store_inventory(shop_rows)

      expect([ stock_plan.blockers, stock_plan.rows ]).to eq([ [ :no_upload ], [] ])
    end

    it "makes no file with an export more than 24 hours old, whichever of its two files is" do
      ready(at: 25.hours.ago, sales: [ [ 1, 1, 1 ] ])
      expect(stock_plan.blockers).to eq([ :upload_old ])
      StoremateUpload.current.update_columns(created_at: now)
      expect(stock_plan.blockers).to eq([ :upload_old ])
      StoremateUpload.current.update_columns(sales_exported_at: now)
      expect(stock_plan.blockers).to eq([])
    end

    it "makes no file while nobody said whether a warehouse counts" do
      ready
      StoremateWarehouse.find_by!(name: StoremateHelpers::SHELF).destroy!

      expect(stock_plan.blockers).to eq([ :warehouse_undecided ])
    end

    it "makes no file before a person looked at the units that name no product, and asks again when another appears" do
      stray = storemate_row(8, variant_sku: "STRAY", units: storemate_units(free: 1))
      ready(purchases: [ *usual_purchases, stray ])
      expect(stock_plan.blockers).to eq([ :units_not_looked_at ])

      looked_at("units")
      expect(stock_plan.blockers).to eq([])

      use_export([ *usual_purchases, stray ])
      expect(stock_plan.blockers).to eq([])
      use_export([ *usual_purchases, stray, storemate_row(9, variant_sku: "STRAY-2", variant_id: 61, units: storemate_units(free: 1)) ])
      expect(stock_plan.blockers).to eq([ :units_not_looked_at ])
    end

    it "asks again for a purchase that was looked at and has more units now, or units where it had none, and not for one with fewer" do
      stray = ->(free) { storemate_row(8, variant_sku: "STRAY", amount: 5, units: storemate_units(free: free)) }
      ready(purchases: [ *usual_purchases, stray.(0) ])
      asked = ->(free) { use_export([ *usual_purchases, stray.(free) ]) && stock_plan.blockers.include?(:units_not_looked_at) }
      looked_at("units")
      expect(asked.(0)).to be(false)
      expect(asked.(2)).to be(true)
      looked_at("units")
      expect([ asked.(2), asked.(1), asked.(3) ]).to eq([ false, false, true ])
    end

    it "takes a purchase that got another title or SKU for one nobody has looked at" do
      ready(purchases: [ *usual_purchases, storemate_row(8, variant_sku: "STRAY", units: storemate_units(free: 1)) ])
      looked_at("units")
      [ { variant_sku: "STRAY-2" }, { variant_sku: "STRAY", product_full_title: "Made-up Other" } ].each do |change|
        use_export([ *usual_purchases, storemate_row(8, units: storemate_units(free: 1), **change) ])
        expect(stock_plan.blockers).to eq([ :units_not_looked_at ])
      end
    end

    it "waits until every page of them was looked at, the most free units first and what cannot be read last" do
      strays = (1..60).map { |id| storemate_row(100 + id, product_full_title: "Made-up Stray #{id}", variant_sku: "S-#{id}", variant_id: 700 + id, units: storemate_units(free: id % 3)) }
      strays.each { |row| row["amount"] = 2 }
      ready(purchases: [ *usual_purchases, *strays, storemate_row(9, amount: "x") ])
      expect(stock_plan.unplaced.map { |entry| entry.read? ? entry.free.to_i : :unread }).to eq([ 2 ] * 20 + [ 1 ] * 20 + [ 0 ] * 20 + [ :unread ])

      looked_at("units")
      expect([ stock_plan.unplaced_open.size, stock_plan.blockers ]).to eq([ 11, [ :units_not_looked_at ] ])
      stock_maker.confirm_units(stock_plan.unplaced_open.map { |entry| InventoryFiles::Maker.digest([ stock_plan.shown_unit(entry) ]) })
      expect([ stock_plan.unplaced_open.size, stock_plan.blockers ]).to eq([ 0, [] ])
    end

    it "names no unit without a product before the shop was read, or read completely: every purchase would be one" do
      use_export([ *usual_purchases, storemate_row(8, variant_sku: "STRAY", units: storemate_units(free: 1)) ])
      ShopInventoryReading.current.update_columns(variants_count: 99)
      expect([ stock_plan.unplaced, stock_plan.blockers & %i[reading_partly units_not_looked_at] ]).to eq([ [], [ :reading_partly ] ])
      ShopInventoryReading.current.update_columns(shop_domain: "another-shop.myshopify.com")
      expect([ stock_plan.unplaced, stock_plan.blockers & %i[no_reading units_not_looked_at] ]).to eq([ [], [ :no_reading ] ])
    end

    it "takes a second file with its header alone only on a person's word, and asks again with the next upload" do
      ready(sales: [])
      expect([ stock_plan.sales_unsure?, stock_plan.blockers ]).to eq([ true, [ :sales_not_confirmed ] ])
      looked_at("sales")
      expect(stock_plan.blockers).to eq([])
      use_export(usual_purchases, sales: [])
      expect(stock_plan.blockers).to eq([ :sales_not_confirmed ])

      # With a time of its own, or without the file, there is nothing to say.
      use_export(usual_purchases)
      expect([ stock_plan.sales_unsure?, stock_plan.blockers ]).to eq([ false, [] ])
      use_export(usual_purchases, sales: nil)
      expect([ stock_plan.sales_unsure?, stock_plan.blockers ]).to eq([ false, [] ])
    end

    it "makes no file before the first line of the shop's own export was pasted" do
      ready
      InventoryHeader.delete_all

      expect(stock_plan.blockers).to eq([ :no_header ])
    end

    it "asks to look at a row of the export that could not be read, and again with the next export" do
      broken = storemate_row(8, amount: "x")
      ready(purchases: [ *usual_purchases, broken ])
      looked_at("units")
      expect(stock_plan.blockers).to eq([])

      use_export([ *usual_purchases, broken ])
      expect(stock_plan.blockers).to eq([ :units_not_looked_at ])
    end
  end

  describe "the conditions of the whole file" do
    it "asks for a try with one product first" do
      expect(ready.whole_blockers).to eq([ :not_tried, :products_not_looked_at ])
      tried
      use_export(usual_purchases)

      expect(stock_plan.whole_blockers).to eq([])
      expect(numbers(stock_plan)).to eq(21 => [ 5, 1 ])
    end

    it "takes a try for the names of the columns as they are now" do
      ready
      tried
      export_header(InventoryFiles::Csv::HEADERS.map { |name| name.sub("Option1", "Option 1") })
      expect(stock_plan.worked).to be_nil
      # Another column the file does not have changes nothing.
      export_header(InventoryFiles::Csv::HEADERS + [ "Variant Packed Length" ])
      expect(stock_plan.worked).to be_present
    end

    it "closes the whole file again after a later try that failed, or an undo of the one that worked" do
      ready
      first = tried
      use_export(usual_purchases)
      later = stock_maker.one_product("gid://shopify/Product/2")
      expect(stock_plan.worked).to eq(first)
      travel 1.minute
      read_shop_again([ file_row(1, "Orrin", sku: "ORRIN", level: [ 0, 1, 1 ]), *shop_rows(regular: [ 3, 3, 0 ]).drop(1) ])
      expect([ later.reload.worked?, stock_plan.worked ]).to eq([ false, nil ])
      # The number the file said arrives with a later reading.
      travel 1.minute
      done = [ file_row(1, "Orrin", sku: "ORRIN", level: [ 0, 1, 1 ]), *shop_rows(regular: [ 1, 1, 0 ]).drop(1) ]
      read_shop_again(done)
      expect(stock_plan.worked).to eq(later)

      stock_maker.reverse(later)
      expect(stock_plan.worked).to be_nil
    end

    it "asks to look through the class, and again when a product is added to it, not when one leaves" do
      ready
      tried
      expect(stock_plan.whole_blockers).to eq([])
      expect(InventoryConfirmation.latest("products")).to have_attributes(shown_count: 2, confirmed_by: "anna@example.com")
      card = catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 Tavi", id: 102, walk: CatalogWalk.last)
      expect([ stock_plan.no_longer_listed.size, stock_plan.whole_blockers ]).to eq([ 1, [] ])
      CatalogCard.where(id: card.id).delete_all
      CatalogCard.where(external_id: "101").update_all(title: "【PRE-ORDER】Nimbus Studio 1:6 Vale")

      expect([ stock_plan.no_longer_listed.size, stock_plan.whole_blockers ]).to eq([ 3, [ :products_not_looked_at ] ])
    end

    it "takes a try for this shop, this location by its name, and today's columns only" do
      ready
      file = tried
      expect(stock_plan.worked).to eq(file)
      { shop_domain: "other.myshopify.com", location_id: "gid://shopify/Location/12", location_name: "Side Warehouse", format: 0 }.each do |name, value|
        before = file.public_send(name)
        InventoryFile.where(id: file.id).update_all(name => value)
        expect(stock_plan.worked).to be_nil, name.to_s
        InventoryFile.where(id: file.id).update_all(name => before)
      end
    end

    it "asks to look at the listings the app cannot read, and again when another appears or one gets a new title" do
      ready
      tried
      card = catalogue_card("【PRE-ORDER】星空 1:6 レム", id: 501, walk: CatalogWalk.last)
      expect([ stock_plan.blockers, stock_plan.whole_blockers ]).to eq([ [], [ :listings_not_looked_at ] ])

      confirm = -> { stock_maker.confirm("listings", digest: InventoryFiles::Maker.digest(stock_plan.shown("listings"))) }
      confirm.call
      expect(stock_plan.whole_blockers).to eq([])
      other = catalogue_card("【PRE-ORDER】星空 1:6 ラム", id: 502, walk: CatalogWalk.last)
      expect(stock_plan.whole_blockers).to eq([ :listings_not_looked_at ])
      confirm.call
      expect(stock_plan.whole_blockers).to eq([])
      # One less is no new one.
      CatalogCard.where(id: other.id).delete_all
      expect(stock_plan.whole_blockers).to eq([])
      card.update_columns(title: "【PRE-ORDER】星空 1:4 エミリア")
      expect(stock_plan.whole_blockers).to eq([ :listings_not_looked_at ])
    end
  end

  describe "the size" do
    it "takes whole products as far as Shopify's limit allows, and says how many are left" do
      plan = ready
      full = InventoryFiles::Csv.generate(plan.rows, location: "Main Warehouse", columns: plan.header.columns).bytesize

      expect(plan.file_rows(limit: full).then { |rows, left| [ rows.size, left ] }).to eq([ 2, 0 ])
      expect(plan.file_rows(limit: full - 1).then { |rows, left| [ rows.map(&:shopify_product_id), left ] }).to eq([ [ orrin ], 1 ])
      expect(InventoryFiles::Csv::MAX_BYTES).to eq(15_000_000)
    end
  end
end
