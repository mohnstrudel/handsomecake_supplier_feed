# The warehouse location of the stand-in shop's products (#168), and the
# goods that arrive at the supplier.
module WarehousePlaceHelpers
  IN_PRODUCTION = "gid://shopify/Metaobject/601".freeze
  RELEASED = "gid://shopify/Metaobject/602".freeze
  GERMANY = "gid://shopify/Metaobject/603".freeze

  # The two entries and the field that takes them, as a reading of the shop's references keeps them.
  def store_place_entries(at: Time.current)
    ShopReference.create!(kind: "metafield_definition", name: "Warehouse Location", name_key: "warehouse location", handle: "#{Shopify::References::NAMESPACE}.warehouse_location",
                          shop_id: "gid://shopify/MetafieldDefinition/9", read_at: at, data: { "key" => "warehouse_location", "type" => "metaobject_reference", "points_to" => "warehouse_location" })
    { "in-production" => [ IN_PRODUCTION, "In Production" ], "warehouse-china" => [ RELEASED, "Released in China" ] }.each do |handle, (id, name)|
      ShopReference.create!(kind: "entry", reference_type: "warehouse_location", handle: handle, name: name, name_key: name.downcase, shop_id: id, read_at: at)
    end
  end

  def place_of(prepared) = shop.place_of(prepared.shop_product.shopify_product_id)
  def set_place(prepared, value) = shop.place!(prepared.shop_product.shopify_product_id, value)
  def place_writes = shop.sent("SetMetafields").map { |variables| variables["metafields"].sole.slice("ownerId", "key", "value") }

  # The listing in stock, as the synchronisation leaves it after a reading that found it so.
  def goods_arrive(prepared, at: Time.current)
    prepared.supplier_product.update_columns(availability: "in_stock", last_scraped_at: at, last_error: nil)
    create(:product_change, product: prepared.supplier_product, change_type: "availability_change", field_name: "availability", previous_value: "preorder", new_value: "in_stock", detected_at: at)
  end

  # The listing is a pre-order again.
  def goods_on_order(prepared, at: Time.current)
    prepared.supplier_product.update_columns(availability: "preorder", last_scraped_at: at)
    create(:product_change, product: prepared.supplier_product, change_type: "availability_change", field_name: "availability", previous_value: "in_stock", new_value: "preorder", detected_at: at)
  end
end

RSpec.configure { |config| config.include WarehousePlaceHelpers }
