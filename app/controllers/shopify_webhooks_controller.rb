# The receiver of the shop's webhooks (docs/SHOPIFY.md, "Webhooks"), the
# one endpoint without a session or a token (AGENTS.md, rule 11). The
# signature of the body is verified before anything else; the answer
# carries no data; a delivery is taken once (Stock::Webhook).
class ShopifyWebhooksController < ActionController::API
  def create
    body = request.body.read(Stock::Webhook::MAX_BYTES + 1).to_s
    return head(:unauthorized) unless Stock::Webhook.authentic?(body, request.headers["X-Shopify-Hmac-SHA256"])

    Stock::Webhook.receive(
      body, shop: request.headers["X-Shopify-Shop-Domain"], topic: request.headers["X-Shopify-Topic"],
            webhook_id: request.headers["X-Shopify-Webhook-Id"], triggered_at: request.headers["X-Shopify-Triggered-At"]
    )
    head :ok
  end
end
