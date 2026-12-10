require "rails_helper"

# The receiver of the shop's webhooks: the one endpoint without a session
# or a token (AGENTS.md, rule 11). It verifies the signature of every
# request before it does anything else, answers without data, and takes
# each delivery once.
RSpec.describe "Shopify webhooks" do
  include ActiveJob::TestHelper

  let(:secret) { "app-client-secret" }
  let(:prepared) { stocked_product(origin: "created", managed: true) }
  let(:variant) { prepared.shop_variants.sole }
  let(:item) { variant.inventory_item_id[/\d+\z/].to_i }
  let(:payload) do
    { "inventory_item_id" => item, "location_id" => 11, "available" => 1, "updated_at" => "2026-12-10T10:00:00+01:00",
      "admin_graphql_api_id" => "gid://shopify/InventoryLevel/11?inventory_item_id=#{item}" }
  end
  let(:body) { JSON.generate(payload) }

  around { |example| with_env("SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_CLIENT_SECRET" => secret) { example.run } }

  def sign(text, with: secret) = Base64.strict_encode64(OpenSSL::HMAC.digest("SHA256", with, text))

  def deliver(text = body, signature: sign(text), topic: "inventory_levels/update", shop: ShopifyHelpers::SHOP, id: "b54557e4-bdd9-4b37-8a5f-bf7d70bcd043")
    headers = {
      "CONTENT_TYPE" => "application/json", "X-Shopify-Topic" => topic, "X-Shopify-Shop-Domain" => shop, "X-Shopify-Webhook-Id" => id,
      "X-Shopify-Triggered-At" => "2026-12-10T09:00:01Z", "X-Shopify-API-Version" => "2026-10", "X-Shopify-Hmac-SHA256" => signature
    }.compact
    post "/webhooks/shopify", params: text, headers: headers
  end

  def answered_without_data(status)
    expect(response).to have_http_status(status)
    expect(response.body).to be_empty
    expect(response.headers["Set-Cookie"]).to be_nil
  end

  it "takes a signed delivery, answers without data, and records the number in a job" do
    variant

    expect { deliver }.to change(StockWebhookEvent, :count).by(1).and have_enqueued_job(StockWebhookJob).exactly(:once)

    answered_without_data(:ok)
    expect(StockWebhookEvent.sole).to have_attributes(
      inventory_item_id: variant.inventory_item_id, location_id: StockHelpers::STOCK_LOCATION, available: 1,
      shop_updated_at: Time.iso8601("2026-12-10T10:00:00+01:00"), triggered_at: Time.iso8601("2026-12-10T09:00:01Z"), applied_at: nil
    )
    # Of the delivery, nothing else is kept.
    expect(StockWebhookEvent.column_names).to match_array(%w[id webhook_id inventory_item_id location_id available shop_updated_at triggered_at received_at applied_at outcome])
    expect(variant.reload.shop_available).to be_nil

    perform_enqueued_jobs

    expect(variant.reload).to have_attributes(shop_available: 1, shop_available_at: Time.iso8601("2026-12-10T10:00:00+01:00"), shop_read_via: "webhook")
    expect(StockWebhookEvent.sole).to have_attributes(outcome: "recorded", applied_at: be_present)
    expect(a_request(:any, //)).not_to have_been_made
  end

  it "takes a delivery Shopify repeats once" do
    variant
    deliver

    expect { deliver }.not_to change(StockWebhookEvent, :count)

    answered_without_data(:ok)
    expect(enqueued_jobs.size).to eq(1)
  end

  describe "a request the shop did not sign" do
    it "is refused, and nothing is kept, queued or looked up" do
      variant
      [ nil, "", "not base64", Base64.strict_encode64("x" * 32), sign(body, with: "another-secret"), sign("#{body} ") ].each do |signature|
        expect { deliver(signature: signature) }.not_to change(StockWebhookEvent, :count)
        answered_without_data(:unauthorized)
      end
      expect(enqueued_jobs).to be_empty
    end

    it "is every request while no secret is configured" do
      with_env("SHOPIFY_CLIENT_SECRET" => nil, "SHOPIFY_WEBHOOK_SECRET" => nil) do
        deliver(signature: sign(body, with: ""))
        answered_without_data(:unauthorized)
        deliver
        answered_without_data(:unauthorized)
      end
      expect(StockWebhookEvent.count).to eq(0)
    end

    it "is a body over the limit, signed or not" do
      large = JSON.generate(payload.merge("padding" => "x" * Stock::Webhook::MAX_BYTES))

      deliver(large)

      answered_without_data(:unauthorized)
      expect(StockWebhookEvent.count).to eq(0)
    end
  end

  it "takes the key of a subscription entered in the shop's settings instead of the app's secret, once it is configured" do
    variant
    with_env("SHOPIFY_WEBHOOK_SECRET" => "shop-notification-key") do
      deliver(signature: sign(body))
      answered_without_data(:unauthorized)

      deliver(signature: sign(body, with: "shop-notification-key"))
      answered_without_data(:ok)
    end
    expect(StockWebhookEvent.count).to eq(1)
  end

  it "keeps nothing of another shop, another topic, or a body that is not an inventory level, and answers each without data" do
    variant
    deliver(shop: "another-shop.myshopify.com", id: "a1")
    deliver(topic: "orders/create", id: "a2")
    deliver(id: nil)
    [ payload.except("available"), payload.merge("available" => "1"), payload.merge("inventory_item_id" => "gid://x"), payload.merge("updated_at" => "yesterday"), [ payload ] ].each_with_index do |wrong, index|
      deliver(JSON.generate(wrong), id: "b#{index}")
    end
    deliver("{ not json", id: "c1")

    answered_without_data(:ok)
    expect(StockWebhookEvent.count).to eq(0)
    expect(enqueued_jobs).to be_empty
  end

  it "is the one route without a session or a token, and takes nothing but a POST" do
    expect(Rails.application.routes.recognize_path("/webhooks/shopify", method: :post)).to eq(controller: "shopify_webhooks", action: "create")
    expect { Rails.application.routes.recognize_path("/webhooks/shopify", method: :get) }.to raise_error(ActionController::RoutingError)
    expect(ShopifyWebhooksController.ancestors).not_to include(AdminAuthentication)
  end
end
