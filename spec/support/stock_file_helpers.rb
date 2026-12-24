# What a stock file rests on (InventoryFiles, #51), made without a request:
# the shop as it was read, the supplier's catalogue read twice, and an
# export of StoreMate in use. Every name and number is made up.
module StockFileHelpers
  STUDIO = "Nimbus Studio".freeze

  # A made-up product of the studio: "Orrin" gives "Made-up Saga - Orrin | by Nimbus Studio".
  def file_row(id, name, product: id, vendor: STUDIO, **options)
    inventory_row(id, product: product, title: "Made-up Saga - #{name} | by #{vendor}", vendor: vendor, handle: "made-up-#{name.parameterize}", **options)
  end

  # Orrin: one variant, 3 on hand, one of them ordered. Tavi: two editions. The catalogue shows neither. Mira is still listed.
  def shop_rows(orrin: [ 2, 3, 1 ], regular: [ 5, 5, 0 ], deluxe: [ 0, 0, 0 ], mira: [ 4, 4, 0 ])
    [
      file_row(1, "Orrin", sku: "ORRIN", level: orrin),
      file_row(21, "Tavi", product: 2, sku: "TAVI-R", options: { "Edition" => "Regular" }, level: regular),
      file_row(22, "Tavi", product: 2, sku: "TAVI-D", options: { "Edition" => "Deluxe" }, position: 2, level: deluxe),
      file_row(3, "Mira", sku: "MIRA", level: mira)
    ]
  end

  # The catalogue's two complete walks with a card of the studio, and the shop as it was read before them.
  def stock_file_basis(supplier, rows: shop_rows)
    walks = catalogue_walks(supplier)
    catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 Mira", id: 101, walk: walks.last)
    store_inventory(rows, at: 7.days.ago)
    export_header
    walks
  end

  # The first line of the shop's own export, as a person pasted it.
  def export_header(names = InventoryFiles::Csv::HEADERS + [ "HS Code", "COO", "Bin name" ]) = InventoryHeader.create!(names: names, saved_by: "anna@example.com")

  # A person looked at all there is of a kind.
  def looked_at(kind)
    return stock_maker.confirm(kind, digest: InventoryFiles::Maker.digest(stock_plan.shown(kind))) unless kind == "units"

    stock_maker.confirm_units(stock_plan.shown("units").first(InventoryConfirmation::PAGE).map { |entry| InventoryFiles::Maker.digest([ entry ]) })
  end

  # A purchase of a variant of the shop by the shop's own numbers.
  def bought(id, variant:, product:, storemate: [ product.to_i + 400, variant.to_i + 600 ], **changes)
    storemate_row(id, shopify_product_id: product, shopify_variant_id: variant, product_id: storemate.first, variant_id: storemate.last, **changes)
  end

  # A sale that touches no variant of the examples, so that the second file names its time.
  ELSEWHERE = [ [ 999, nil, 1 ] ].freeze

  # An export of StoreMate that a person put in use. sales: nil without the second file, [] with its header alone.
  def use_export(rows, sales: ELSEWHERE, at: Time.current)
    decide_warehouses
    upload = Stock::Storemate::Intake.new(by: "owner@example.com").call(purchases: storemate_file(storemate_csv(rows)), sales: sales && storemate_file(unlinked_sales_csv(sales, at: at.utc.iso8601)))
    upload.use!(by: "owner@example.com")
    upload.update_columns(created_at: at)
    upload
  end

  # One free unit of Tavi's regular edition, and a sold one of Orrin.
  def usual_purchases
    [ bought(1, variant: 21, product: 2, units: storemate_units(free: 1, linked: 1)), bought(2, variant: 1, product: 1, units: storemate_units(linked: 1)) ]
  end

  def shop_list = Admin::InventoryList.new({})
  def stock_plan = InventoryFiles::Plan.new(list: shop_list)
  def stock_maker(by: "anna@example.com") = InventoryFiles::Maker.new(by: by, list: -> { shop_list })

  # The shop read again, as the job does it: kept, and compared with the latest file.
  def read_shop_again(rows, at: Time.current)
    store_inventory(rows, at: at).tap { |reading| InventoryFiles::Check.note!(Admin::InventoryList.new({}, reading: reading), now: at) }
  end

  # A try with Orrin that worked: made, imported, and found by the next reading; and a person looked through the class. Leaves the time a minute later.
  def tried(rows: shop_rows)
    file = stock_maker.one_product("gid://shopify/Product/1")
    travel 1.minute
    read_shop_again([ file_row(1, "Orrin", sku: "ORRIN", level: [ 0, 1, 1 ]), *rows.drop(1) ])
    looked_at("products")
    file.reload
  end

  def refusal
    yield
    nil
  rescue InventoryFiles::Refused => e
    e.codes
  end
end

RSpec.configure { |config| config.include StockFileHelpers }
