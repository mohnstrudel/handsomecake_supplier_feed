require_relative "storemate_helpers"

# Made-up answers of StoreMate's API (#21). No unit, name or number is a real
# one. Every entry also has fields the format does not have, with canaries: a
# spec proves that none of them is kept, logged or shown.
module StoremateApiHelpers
  API_HOST = "storemate.example.com".freeze
  API_URL = "https://#{API_HOST}/api/v1/purchased_units".freeze
  API_TOKEN = "made-up-storemate-token".freeze
  API_ENV = { "STOREMATE_READING" => "true", "STOREMATE_API_HOST" => API_HOST, "STOREMATE_API_TOKEN" => API_TOKEN }.freeze
  # Fields outside the format, as an endpoint might add them one day.
  EXTRA = { "customer_name" => StoremateHelpers::CANARIES[:sale], "email" => StoremateHelpers::CANARIES[:email], "price" => StoremateHelpers::CANARIES[:price] }.freeze
  API_VARIANT = {
    "product_id" => 40, "variant_id" => 60, "product_title" => "Made-up Statue", "variant_title" => "Regular", "shopify_product_id" => nil, "shopify_variant_id" => nil, "sku" => nil
  }.freeze

  def api_unit(id, **changes)
    API_VARIANT.merge("id" => id, "purchase_id" => 1, "purchase_date" => "2026-10-15", "purchase_paid" => true, "variant_deactivated" => false, "warehouse_id" => 3,
                      "warehouse_name" => StoremateHelpers::SHELF, "sale_linked" => false, "sale_status" => nil).merge(EXTRA, changes.stringify_keys)
  end

  def api_sale(**changes) = API_VARIANT.except("shopify_product_id", "sku").merge("quantity" => 1).merge(EXTRA, changes.stringify_keys)
  def api_without_units(purchase, **changes) = API_VARIANT.merge("purchase_id" => purchase, "purchase_date" => "2026-10-15", "variant_deactivated" => false, "quantity" => 1).merge(EXTRA, changes.stringify_keys)

  # The shop's numbers of a variant, for any of the three.
  def api_shop(shop_variant) = { shopify_product_id: shop_variant.shop_product.shopify_product_id, shopify_variant_id: shop_variant.shopify_variant_id, sku: shop_variant.sku }

  def api_answer(units: [ api_unit(101) ], sales: [], without_units: [], **meta)
    {
      "meta" => {
        "generated_at" => Time.current.utc.iso8601, "shopify_sales_synced_at" => 5.minutes.ago.utc.iso8601, "failed_sales_count" => 0, "units_count" => units.size,
        "unlinked_sales_count" => sales.size, "purchases_without_units_count" => without_units.size
      }.merge(EXTRA, meta.stringify_keys),
      "units" => units, "unlinked_sales" => sales, "purchases_without_units" => without_units, "customers" => [ EXTRA ]
    }
  end

  def stub_storemate(*answers)
    replies = answers.map { |answer| answer.is_a?(Hash) && answer.key?("meta") ? { status: 200, body: JSON.generate(answer), headers: { "Content-Type" => "application/json" } } : answer }
    stub_request(:get, API_URL).to_return(*replies)
  end

  # StoreMate is asked once, with the reading switched on, and says this.
  def read_storemate(answer = api_answer)
    stub_storemate(answer)
    with_environment(API_ENV) { Stock::Storemate::Reading.new.call }
  end
end

RSpec.configure { |config| config.include StoremateApiHelpers }
