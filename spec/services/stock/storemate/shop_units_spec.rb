require "rails_helper"

# The owner's free units per variant of the whole shop (#51), for the stock
# file: a number only where it is sure, a doubt where it is not, and what
# names no product of the shop, for a person to look at. Never a silent 0.
RSpec.describe Stock::Storemate::ShopUnits do
  let(:now) { Time.utc(2026, 12, 25, 10) }
  let(:variants) { [ variant(1, 1, "ORRIN"), variant(21, 2, "TAVI-R"), variant(22, 2, "TAVI-D"), variant(31, 3, "TWICE"), variant(41, 4, "TWICE") ] }

  around { |example| travel_to(now) { example.run } }

  def variant(id, product, sku) = Struct.new(:variant_id, :product_id, :sku).new("gid://shopify/ProductVariant/#{id}", "gid://shopify/Product/#{product}", sku)
  def units(rows, sales: [], read_at: now, at: now)
    @upload = use_export(rows, sales: sales, at: at)
    Stock::Storemate::Holdings.current.shop_units(variants, read_at: read_at)
  end
  def of(units, id) = units.of("gid://shopify/ProductVariant/#{id}").then { |found| found.doubt || found.free }
  def all(units) = [ 1, 21, 22, 31, 41 ].to_h { |id| [ id, of(units, id) ] }

  it "counts the units without a sale in a warehouse that counts, over all purchases of a variant, and 0 where no purchase names one" do
    found = units([
      bought(1, variant: 21, product: 2, units: storemate_units(free: 2, linked: 3, others: { StoremateHelpers::SENT => [ 4, 1 ] })),
      bought(2, variant: 21, product: 2, units: storemate_units(free: 1))
    ])

    expect(all(found)).to eq(1 => 0, 21 => 3, 22 => 0, 31 => 0, 41 => 0)
    expect(found.unplaced).to eq([])
  end

  it "takes off the units sold and not linked yet, never below 0" do
    rows = [ bought(1, variant: 21, product: 2, storemate: [ 40, 60 ], units: storemate_units(free: 3)), bought(2, variant: 1, product: 1, storemate: [ 41, 61 ], units: storemate_units(free: 1)) ]

    expect(all(units(rows, sales: [ [ 40, 60, 1 ], [ 41, 61, 2 ] ])).slice(1, 21)).to eq(1 => 0, 21 => 2)
  end

  it "finds a variant by its SKU where one has it on either side, whatever its case" do
    row = storemate_row(1, variant_sku: "orrin", units: storemate_units(free: 2))

    expect(of(units([ row ]), 1)).to eq(2)
    other = storemate_row(2, variant_sku: "ORRIN", variant_id: 61, units: storemate_units(free: 1))
    expect(of(units([ row, other ]), 1)).to eq(:units_unassigned)
  end

  it "never takes a SKU two variants of the shop have, or one another product or another of StoreMate's variants has" do
    expect(all(units([ storemate_row(1, variant_sku: "TWICE", units: storemate_units(free: 1)) ])).slice(31, 41, 1)).to eq(31 => :units_unassigned, 41 => :units_unassigned, 1 => 0)
    expect(all(units([ storemate_row(1, variant_sku: "ORRIN", shopify_product_id: 2, units: storemate_units(free: 1)) ])).slice(1, 21, 22, 31)).to eq(1 => :units_unassigned, 21 => :units_unassigned, 22 => :units_unassigned, 31 => 0)
    named = bought(1, variant: 1, product: 1, storemate: [ 40, 60 ], units: storemate_units(free: 1))
    expect(of(units([ named, storemate_row(2, variant_sku: "ORRIN", variant_id: 61, units: storemate_units(free: 1)) ]), 1)).to eq(:units_unassigned)
  end

  it "doubts every variant of a product that has a free unit on no variant for sure" do
    [
      storemate_row(1, shopify_product_id: 2, variant_id: nil, units: storemate_units(free: 1)),
      storemate_row(1, shopify_product_id: 2, shopify_variant_id: 999, units: storemate_units(free: 1)),
      storemate_row(1, shopify_product_id: 2, shopify_variant_id: 21, variant_deactivated_at: "2026-11-01", units: storemate_units(free: 1))
    ].each { |row| expect(all(units([ row ]))).to include(21 => :units_unassigned, 22 => :units_unassigned, 1 => 0) }
    # The variant's number and the product's disagree: any of the two products.
    expect(all(units([ bought(1, variant: 21, product: 1, units: storemate_units(free: 1)) ]))).to include(1 => :units_unassigned, 21 => :units_unassigned)
  end

  it "does not mind a purchase it cannot place whose units are all sold or gone" do
    found = units([ storemate_row(1, shopify_product_id: 2, variant_id: nil, units: storemate_units(linked: 2, others: { StoremateHelpers::SENT => [ 1, 0 ] })) ])

    expect([ all(found).values.uniq, found.unplaced ]).to eq([ [ 0 ], [] ])
  end

  it "says that a purchase has no units, instead of 0" do
    expect(of(units([ bought(1, variant: 1, product: 1, amount: 2) ]), 1)).to eq(:units_missing)
    expect(of(units([ bought(1, variant: 1, product: 1, units: storemate_units(free: 1)), bought(2, variant: 1, product: 1, amount: 2) ]), 1)).to eq(:units_missing)
    expect(of(units([ bought(1, variant: 1, product: 1, amount: 0) ]), 1)).to eq(0)
  end

  it "gives free units only where the open sales are known and none of the product is on no variant" do
    row = bought(1, variant: 21, product: 2, storemate: [ 40, 60 ], units: storemate_units(free: 2))
    sold = bought(2, variant: 1, product: 1, units: storemate_units(linked: 1))

    expect(all(units([ row, sold ], sales: nil)).slice(1, 21)).to eq(1 => 0, 21 => :sales_not_known)
    expect(of(units([ row ], sales: [ [ 40, nil, 1 ] ]), 21)).to eq(:sales_unassigned)
    expect(of(units([ row ], sales: [ [ 40, 99, 1 ] ]), 21)).to eq(:sales_unassigned)
    expect(of(units([ row ], sales: [ [ 41, nil, 1 ] ]), 21)).to eq(2)
  end

  it "gives free units only from an export made after the shop was read: a unit sold in between would count twice" do
    rows = [ bought(1, variant: 21, product: 2, units: storemate_units(free: 2)), bought(2, variant: 1, product: 1, units: storemate_units(linked: 1)) ]

    expect(all(units(rows, at: now - 1.minute)).slice(1, 21)).to eq(1 => 0, 21 => :export_before)
    expect(of(units(rows, at: now), 21)).to eq(2)
  end

  it "names a stray unit in a warehouse nobody decided about as well: it may be a free one" do
    found = units([ storemate_row(1, product_full_title: "Made-up Stray", variant_sku: "STRAY", units: storemate_units(free: 1)) ])
    StoremateWarehouse.delete_all

    expect(found.unplaced.map(&:id)).to eq([ "purchase 1" ])
    expect(Stock::Storemate::Holdings.new(@upload).shop_units(variants, read_at: now).unplaced.map { |entry| [ entry.id, entry.free ] }).to eq([ [ "purchase 1", 1 ] ])
  end

  it "names what belongs to no product of the shop, and every row that could not be read" do
    found = units([
      storemate_row(1, product_full_title: "Made-up Stray", variant_sku: "STRAY", units: storemate_units(free: 2)), storemate_row(2, amount: 1),
      storemate_row(3, units: storemate_units(linked: 1)), storemate_row(4, amount: "x"), storemate_row(5, amount: "y")
    ])

    expect(found.unplaced.map { |entry| [ entry.id, entry.title, entry.sku, entry.free, entry.line ] }).to eq([
      [ "purchase 1", "Made-up Stray", "STRAY", 2, 2 ], [ "purchase 2", "Made-up Statue", nil, nil, 3 ],
      [ "upload #{@upload.id} row 1", nil, nil, nil, 5 ], [ "upload #{@upload.id} row 2", nil, nil, nil, 6 ]
    ])
    expect(all(found).values.uniq).to eq([ 0 ])
  end
end
