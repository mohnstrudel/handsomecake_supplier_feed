# Prepared products whose variants the shop has, for the specs of the stock.
module StockHelpers
  STOCK_LOCATION = "gid://shopify/Location/11".freeze

  # A prepared product linked to a product of the shop, with one variant
  # per SKU, each with a listing of the supplier behind it and paired with
  # a variant of the shop. managed: the import manages their stock (since
  # a day). listing: attributes of the supplier's listing.
  def stocked_product(skus: [ "dragon-studio-messmer" ], origin: "existing", managed: false, listing: {}, now: Time.current)
    product = create(:product, :published, last_scraped_at: now - 1.hour, **listing)
    prepared = create(:prepared_product, supplier_product: product)
    link = prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{7000 + prepared.id}", origin: origin, linked_by: "owner@example.com")
    skus.each_with_index do |sku, index|
      supplier_variant = create(:product_variant, product: product, position: index)
      variant = create(:prepared_variant, prepared_product: prepared, sku: sku, position: index)
      variant.sources.create!(product_variant: supplier_variant, role: "base")
      number = 72_000 + variant.id
      management = managed ? { location_id: STOCK_LOCATION, managed_since: now - 1.day, managed_by: "owner@example.com", purchases_count_from: (now - 1.day).to_date } : {}
      link.shop_variants.create!(
        prepared_variant: variant, shopify_variant_id: "gid://shopify/ProductVariant/#{number}", inventory_item_id: "gid://shopify/InventoryItem/#{number}",
        basis: origin == "created" ? "created" : "paired", sku: sku, **management
      )
    end
    prepared.reload
  end

  # The starting stock a variant the import created was given.
  def started_with(variant, quantity = 2, at: variant.managed_since)
    variant.stock_entries.create!(reason: "starting_stock", quantity_before: 0, quantity_after: quantity, change: quantity, location_id: STOCK_LOCATION, recorded_by: "owner@example.com", created_at: at)
  end

  # What the shop stated, as a reading of a job.
  def shop_stated(variant, available, at: Time.current)
    variant.record_shop_quantity!(available, at: at, via: "reading", location: STOCK_LOCATION, read_at: at)
    variant.reload
  end
end

RSpec.configure { |config| config.include StockHelpers }
