# A stored reading of the shop's inventory (ShopInventoryReading), made
# without a request: for the specs of the page "Shop inventory" and its list.
module InventoryHelpers
  # A variant as Shopify::Inventory reads it. level: [ available, on hand,
  # committed ], nil where the location does not stock it.
  def inventory_row(id, product: id, title: "Made-up Saga - Hero #{product} | 1:6 Resin Statue | by Example Studio", vendor: "Example Studio", status: "ACTIVE",
                    handle: "made-up-hero-#{product}", sku: nil, options: { "Title" => "Default Title" }, policy: "DENY", tracked: true, position: 1, level: [ 2, 2, 0 ])
    Shopify::Inventory::Variant.new(
      product_id: "gid://shopify/Product/#{product}", handle: handle, title: title, vendor: vendor, status: status,
      variant_id: "gid://shopify/ProductVariant/#{id}", position: position, sku: sku, options: options.map { |name, value| { "name" => name, "value" => value } },
      policy: policy, tracked: tracked, inventory_item_id: "gid://shopify/InventoryItem/#{id}", stocked: !level.nil?,
      available: level&.[](0), on_hand: level&.[](1), committed: level&.[](2)
    )
  end

  # Keeps a complete reading of these variants, as the job would. The shop's domain must be configured.
  def store_inventory(rows, by: "owner@example.com", at: Time.current, location: "Main Warehouse")
    reading = ShopInventoryReading.request!(by: by, now: at) or raise "a reading is under way"
    reading.claim!(now: at)
    reading.complete!(Shopify::Inventory::Reading.new(location_id: "gid://shopify/Location/11", location_name: location, variants: rows), now: at)
    reading.reload
  end

  # The same variant as the stand-in shop's row of a variant the import knows (StockHelpers#stocked_product).
  def inventory_row_of(shop_variant, **options)
    inventory_row(shop_variant.number, product: shop_variant.shop_product.number, sku: shop_variant.sku, **options)
  end

  # Two complete walks of the supplier's catalogue that bear a basis
  # (CatalogWalk.absence_walks): the older began three days ago, the newer
  # yesterday. Returns [ older, newer ].
  def catalogue_walks(supplier, older: 3.days.ago, newer: 1.day.ago)
    [ older, newer ].map { |start| create(:catalog_walk, :complete, supplier: supplier, started_at: start, completed_at: start + 5.hours) }
  end

  # A card with this title, last seen by that walk. Made-up titles only.
  def catalogue_card(title, id:, walk:, **attributes) = create(:catalog_card, walk: walk, external_id: id.to_s, title: title, **attributes)

  # A product of the shop as the comparison takes it (OlderProducts::Classes::Product): older, not known to the import, first read a week ago.
  def older_product(id, title, vendor: "Nimbus Studio", kept: false, linked: false, first_read_at: 7.days.ago)
    OlderProducts::Classes::Product.new(id: "gid://shopify/Product/#{id}", title: title, vendor: vendor, kept: kept, linked: linked, first_read_at: first_read_at)
  end
end

RSpec.configure { |config| config.include InventoryHelpers }
