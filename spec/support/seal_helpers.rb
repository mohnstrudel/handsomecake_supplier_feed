# A stand-in for Seal Subscriptions' Merchant API. No spec reaches Seal:
# WebMock answers as Seal does.
module SealHelpers
  SEAL_BASE = "https://app.sealsubscriptions.com/shopify/merchant/api".freeze
  SEAL_TOKEN = "seal_test_token".freeze
  SEAL_GROUP = { "id" => "gid://shopify/SellingPlanGroup/77160218953", "name" => "Partial Payments" }.freeze

  # Seal with one rule. Appending a product makes Seal add it to its group
  # in the shop (a WritableShop, the example's shop unless given), as Seal
  # does. @seal_append is the stub of the append.
  def seal_with(products: [], writes: true, name: "Partial Payments", shop: self.shop)
    listed = products.map { |id| { "product_id" => id.to_s, "variant_id" => nil } }
    rule = -> { { "id" => 4711, "name" => name, "selling_plans" => [ { "selling_plan_id" => 1 } ], "product_variants" => listed } }
    answer = ->(body) { { status: 200, body: JSON.generate(body), headers: { "Content-Type" => "application/json" } } }
    stub_request(:get, /#{Regexp.escape(SEAL_BASE)}\/subscription-rules\?page=\d+/).to_return { answer.call({ "success" => true, "payload" => { "subscription_rules" => [ rule.call.except("product_variants").merge("product_variants" => []) ] } }) }
    stub_request(:get, "#{SEAL_BASE}/subscription-rule?id=4711").to_return { answer.call({ "success" => true, "payload" => rule.call }) }
    @seal_append = stub_request(:put, "#{SEAL_BASE}/subscription-rule/append-product-variants").to_return do |request|
      JSON.parse(request.body)["product_variants"].each do |entry|
        listed << entry
        shop.join_group("gid://shopify/Product/#{entry['product_id']}", SEAL_GROUP)
      end
      answer.call({ "success" => true })
    end
    Seal::Client.new(token: SEAL_TOKEN, allow_writes: writes)
  end
end

RSpec.configure { |config| config.include SealHelpers }
