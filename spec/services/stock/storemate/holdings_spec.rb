require "rails_helper"

# The free units per variant of the shop, as an uploaded export says them
# (#107): the counting rule with the examples of the plan (T1 to T6, T10),
# and which variant a purchase belongs to.
RSpec.describe Stock::Storemate::Holdings do
  let(:prepared) { stocked_product(skus: %w[made-up-regular made-up-deluxe]) }
  let(:regular) { prepared.shop_variants.find_by!(sku: "made-up-regular") }
  let(:deluxe) { prepared.shop_variants.find_by!(sku: "made-up-deluxe") }
  let(:sent) { StoremateHelpers::SENT }
  let(:waiting) { StoremateHelpers::WAITING }

  before { decide_warehouses }

  def upload(rows, sales: nil)
    Stock::Storemate::Intake.new(by: "owner@example.com").call(purchases: storemate_file(storemate_csv(rows)), sales: sales && storemate_file(unlinked_sales_csv(sales)))
  end

  def holdings(*rows, sales: nil) = described_class.new(upload(rows, sales: sales))
  def held(units, sales: nil) = holdings(storemate_row_for(regular, 1, units: units), sales: sales).for(regular)
  def reasons(result) = result.list("no_variant").map { |entry| [ entry.purchase.storemate_purchase_id, entry.reason ] }

  describe "the counting" do
    it "T1: of 8 units, 6 sent (4 with a sale, 2 without) and 2 on a shelf without a sale, proposes 2" do
      expect(held(storemate_units(free: 2, others: { sent => [ 2, 4 ] }))).to have_attributes(units: 8, free: 2, linked: 4, left_out: { sent => 2 }, proposal: 2, owed: 0)
    end

    it "T2: of 4 units, 3 sold, proposes 1" do
      expect(held(storemate_units(free: 1, linked: 3))).to have_attributes(units: 4, free: 1, linked: 3, left_out: {}, proposal: 1)
    end

    it "T3: with more sold and not linked than free, proposes 0 and says what is owed" do
      expect(held(storemate_units(free: 2), sales: [ [ 40, 60, 3 ] ])).to have_attributes(free: 2, unlinked_sales: 3, proposal: 0, owed: 1)
      expect(held(storemate_units(free: 5), sales: [ [ 40, 60, 3 ] ])).to have_attributes(proposal: 2, owed: 0)
    end

    it "T4: does not subtract sales of the product without a variant, and says how many there are" do
      expect(held(storemate_units(free: 2), sales: [ [ 40, nil, 1 ] ])).to have_attributes(unlinked_sales: 0, proposal: 2, sold_without_variant: 1, sold_elsewhere: 0)
    end

    it "T5: without a sales file, proposes the free units and does not know the sales" do
      expect(held(storemate_units(free: 2))).to have_attributes(unlinked_sales: nil, proposal: 2, sold_without_variant: 0)
      expect(held(storemate_units(free: 2), sales: [])).to have_attributes(unlinked_sales: 0, proposal: 2)
    end

    it "T6: lists a variant that was taken over by hand with both numbers, and proposes nothing for it" do
      regular.update!(managed_since: 1.day.ago, managed_by: "owner@example.com", purchases_count_from: Date.current, location_id: StockHelpers::STOCK_LOCATION)
      regular.purchases.create!(quantity: 1, purchased_on: 1.day.ago, source: "take_over", entered_by: "owner@example.com")
      shop_stated(regular, 0)

      result = holdings(storemate_row_for(regular, 1, units: storemate_units(free: 3)))

      expect(result.list("proposed")).to be_empty
      expect(result.list("kept").sole).to have_attributes(shop_variant: regular, free: 3, counted: 1, sold_in_shop: 0, own: 1)
    end

    it "T10: knows a product linked after the upload, from the same upload" do
      kept = upload([ storemate_row(1, units: storemate_units(free: 2), shopify_product_id: "7999", shopify_variant_id: "72999") ])
      before = described_class.new(kept)
      expect(before.list("not_linked").sole).to have_attributes(shopify_product_id: "gid://shopify/Product/7999", free: 2, shop_product: nil)

      prepared.shop_product.update!(shopify_product_id: "gid://shopify/Product/7999")
      expect(described_class.new(kept).list("not_linked").sole.shop_product).to eq(prepared.shop_product)

      regular.update!(shopify_variant_id: "gid://shopify/ProductVariant/72999")
      after = described_class.new(kept)
      expect(after.list("not_linked")).to be_empty
      expect(after.for(regular)).to have_attributes(proposal: 2)
    end

    it "counts units waiting for payment as left out, and a unit with a cancelled sale as not free" do
      expect(held(storemate_units(free: 1, closed: 1, others: { waiting => [ 2, 0 ] }))).to have_attributes(units: 4, free: 1, linked: 1, closed: 1, left_out: { waiting => 2 }, proposal: 1)
    end

    it "adds up every purchase of a variant, whatever its date, and two of StoreMate's variants with one ID of the shop" do
      result = holdings(
        storemate_row_for(regular, 1, units: storemate_units(free: 1), purchase_date: "2019-01-01"), storemate_row_for(regular, 2, units: storemate_units(free: 2, linked: 1)),
        storemate_row_for(regular, 3, units: storemate_units(free: 3), variant_id: 61), sales: [ [ 40, 60, 1 ], [ 40, 61, 1 ], [ 40, 62, 5 ], [ 41, 60, 9 ] ]
      )

      expect(result.for(regular)).to have_attributes(units: 7, free: 6, linked: 1, unlinked_sales: 2, proposal: 4, sold_elsewhere: 5)
      expect(result.for(deluxe)).to be_nil
    end

    it "names a sale of the product as sold elsewhere where the shop's variant of it is not known, and not where another variant subtracts it" do
      bought = [ storemate_row_for(regular, 1, units: storemate_units(free: 2)), storemate_row_for(deluxe, 2, units: storemate_units(free: 1), variant_id: 61), storemate_row(3, units: storemate_units(free: 1), variant_id: 62) ]
      result = holdings(*bought, sales: [ [ 40, 61, 3 ], [ 40, 62, 4 ] ])

      expect([ result.for(regular), result.for(deluxe) ]).to all(have_attributes(sold_elsewhere: 4))
    end

    it "proposes nothing where StoreMate has no unit of any purchase, and says how many purchases that are" do
      expect(holdings(storemate_row_for(regular, 1, amount: 3)).for(regular)).to have_attributes(units: 0, without_units: 1, proposal: nil)
      expect(holdings(storemate_row_for(regular, 1, amount: 3), storemate_row_for(regular, 2, units: storemate_units(linked: 1))).for(regular)).to have_attributes(units: 1, without_units: 1, proposal: 0)
    end
  end

  describe "the warehouses" do
    it "an undecided warehouse counts nothing, and leaves every variant without a proposal" do
      result = holdings(storemate_row_for(regular, 1, units: storemate_units(free: 2, others: { "New shelf" => [ 3, 1 ] })), storemate_row_for(deluxe, 2, units: storemate_units(free: 1), variant_id: 61))

      expect(result.for(regular)).to have_attributes(units: 6, free: 2, linked: 1, undecided: 3, left_out: {}, proposal: nil)
      expect(result.for(deluxe)).to have_attributes(free: 1, proposal: nil)
      expect(result.decided?).to be(false)
      expect(result.undecided_warehouses.map(&:name)).to eq([ "New shelf" ])
      expect(result.totals).to have_attributes(units: 7, free: 3, undecided: 3)
    end

    it "a decision changed later changes the proposal of the same upload" do
      kept = upload([ storemate_row_for(regular, 1, units: storemate_units(free: 2, others: { "New shelf" => [ 3, 1 ] })) ])
      decide_warehouses("New shelf" => true)
      expect(described_class.new(kept).for(regular).proposal).to eq(5)

      decide_warehouses("New shelf" => false)
      expect(described_class.new(kept).for(regular)).to have_attributes(proposal: 2, left_out: { "New shelf" => 3 })
    end

    it "lists each with its units, those without a sale and its decision, and has another basis once one changes" do
      result = holdings(storemate_row(1, units: storemate_units(free: 1, linked: 1, others: { sent => [ 1, 3 ], "New shelf" => [ 1, 0 ] })))

      expect(result.warehouses.map { |warehouse| warehouse.to_h.except(:number, :before) }).to eq(
        [ { name: sent, units: 4, without_sale: 1, counts: false }, { name: "Shelf N", units: 2, without_sale: 1, counts: true }, { name: "New shelf", units: 1, without_sale: 1, counts: nil } ]
      )
      decide_warehouses("New shelf" => true)
      expect(described_class.new(result.upload).basis).not_to eq(result.basis)
      expect(described_class.new(result.upload).basis).to eq(described_class.new(result.upload).basis)
    end
  end

  describe "the variant of a purchase" do
    let(:units) { storemate_units(free: 1) }
    # A row that names a SKU and no number of the shop.
    def by_sku(id, sku, variant:, **changes) = storemate_row(id, units: units, variant_sku: sku, variant_id: variant, **changes)

    it "is the one with the shop's number, whatever the SKU says" do
      expect(holdings(storemate_row_for(regular, 1, units: units, variant_sku: "made-up-deluxe")).for(regular)).to have_attributes(free: 1, by_sku: false)
    end

    it "is never found by a title" do
      regular.prepared_variant.prepared_product.update_columns(title: "Made-up Statue")

      result = holdings(storemate_row(1, units: units, product_full_title: "Made-up Statue"))

      expect(reasons(result)).to eq([ [ 1, :no_sku ] ])
      expect([ result.for(regular), result.for(deluxe) ]).to eq([ nil, nil ])
    end

    it "is none where the variant is deactivated or missing in StoreMate" do
      result = holdings(storemate_row_for(regular, 1, units: units, variant_deactivated_at: "2026-01-01"), storemate_row_for(regular, 2, units: units, variant_id: nil))

      expect(result.for(regular)).to be_nil
      expect(reasons(result)).to eq([ [ 1, :deactivated ], [ 2, :no_variant ] ])
    end

    it "is the one with the SKU, without case, where the export has no number of the shop" do
      expect(holdings(by_sku(1, "MADE-UP-Regular", variant: 60)).for(regular)).to have_attributes(free: 1, by_sku: true)
    end

    it "is none where the SKU is unknown, two of StoreMate's variants have it, or two of the shop's" do
      stocked_product(skus: %w[other-statue]).shop_variants.sole.update!(sku: "Made-up-Deluxe")
      deluxe

      result = holdings(by_sku(1, "nobody-has-it", variant: 60), by_sku(2, "made-up-regular", variant: 61), by_sku(3, "Made-up-regular", variant: 62), by_sku(4, "made-up-deluxe", variant: 63))

      expect(reasons(result)).to eq([ [ 1, :sku_unknown ], [ 2, :sku_twice_in_export ], [ 3, :sku_twice_in_export ], [ 4, :sku_twice_in_shop ] ])
      expect([ result.for(regular), result.for(deluxe) ]).to eq([ nil, nil ])
    end

    it "is none where another of StoreMate's variants names the shop's variant by its number" do
      result = holdings(storemate_row_for(regular, 1, units: units, variant_sku: "renamed"), by_sku(2, "made-up-regular", variant: 61))

      expect(result.for(regular)).to have_attributes(free: 1)
      expect(reasons(result)).to eq([ [ 2, :sku_taken ] ])
    end

    it "is none where the row names another product of the shop than the one whose variant has the SKU" do
      result = holdings(by_sku(1, "made-up-regular", variant: 60, shopify_product_id: "999"), by_sku(2, "made-up-deluxe", variant: 61, shopify_product_id: prepared.shop_product.shopify_product_id[/\d+\z/]))

      expect(reasons(result)).to eq([ [ 1, :sku_other_product ] ])
      expect(result.for(regular)).to be_nil
      expect(result.for(deluxe)).to have_attributes(by_sku: true, proposal: 1)
    end

    it "has words for every reason" do
      expect(described_class::REASONS.keys).to include(:deactivated, :no_variant, :no_sku, :sku_unknown, :sku_twice_in_export, :sku_twice_in_shop, :sku_other_product, :sku_taken)
    end
  end

  describe "the lists" do
    it "have every purchase once: proposed, kept, not linked, without a variant of the shop, without a unit" do
      created = stocked_product(skus: %w[made-by-import], origin: "created", managed: true).shop_variants.sole
      result = holdings(
        storemate_row_for(regular, 1, units: storemate_units(free: 1)), storemate_row_for(created, 2, units: storemate_units(free: 2), product_id: 41, variant_id: 70),
        storemate_row(3, units: storemate_units(free: 1), product_id: 42, variant_id: 80, shopify_product_id: "5", shopify_variant_id: "51", product_full_title: "Older statue"),
        storemate_row(4, units: storemate_units(free: 3, others: { sent => [ 1, 0 ] }), product_id: 42, variant_id: 81, shopify_product_id: "5", shopify_variant_id: "52", product_full_title: "Older statue"),
        storemate_row(5, units: storemate_units(free: 9), product_id: 43, variant_id: 82, shopify_product_id: "6", shopify_variant_id: "61", product_full_title: "Another statue"),
        storemate_row(6, units: storemate_units(free: 1), variant_id: nil), storemate_row(7, amount: 4), storemate_row_for(regular, 8, amount: 2), storemate_row(9, amount: "x")
      )

      expect(result.counts).to eq("proposed" => 1, "kept" => 1, "not_linked" => 2, "no_variant" => 1, "no_units" => 2, "unreadable" => 1)
      expect(result.list("proposed").map(&:shop_variant)).to eq([ regular ])
      expect(result.list("kept").map(&:shop_variant)).to eq([ created ])
      expect(result.list("not_linked").map { |group| [ group.title, group.variants, group.units, group.free, group.left_out ] }).to eq([ [ "Another statue", 1, 9, 9, 0 ], [ "Older statue", 2, 5, 4, 1 ] ])
      expect(result.list("no_units").map(&:storemate_purchase_id)).to eq([ 7, 8 ])
      expect(result.list("unreadable")).to eq([ { "line" => 10, "reason" => "amount" } ])
      expect(result.totals.to_h).to eq(purchases: 8, units: 18, free: 17, linked: 0, left_out: 1, undecided: 0)
    end
  end

  it "lists a variant the import created and does not keep yet as kept by the import, never as proposed" do
    created = stocked_product(skus: %w[made-by-import], origin: "created").shop_variants.sole
    result = holdings(storemate_row_for(created, 1, units: storemate_units(free: 1)))

    expect(result.list("proposed")).to be_empty
    expect(result.list("kept").sole).to have_attributes(shop_variant: created, own: nil)
  end

  it "takes a variant's title from its newest purchase" do
    result = holdings(
      storemate_row_for(regular, 1, purchase_date: "2025-01-01", product_full_title: "Old name", variant: "Old"), storemate_row_for(regular, 2, purchase_date: "2026-05-01", product_full_title: "New name", variant: "New"),
      storemate_row_for(regular, 3, purchase_date: "2026-01-01", product_full_title: "Middle name", variant: "Middle")
    )

    expect(result.for(regular)).to have_attributes(title: "New name", variant_title: "New")
  end

  it "is of the upload in use, once there is one" do
    expect(described_class.current).to be_nil
    kept = upload([ storemate_row(1) ])
    expect(described_class.current).to be_nil

    kept.use!(by: "owner@example.com")
    expect(described_class.current.upload).to eq(kept)
  end
end
