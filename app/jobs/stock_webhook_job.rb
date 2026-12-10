# Applies what a webhook of the shop said about a variant's stock
# (Stock::Webhook.apply). Queued by the receiver, once per delivery; it
# records a number and sends nothing anywhere.
class StockWebhookJob < ApplicationJob
  queue_as :default

  def perform(event_id)
    event = StockWebhookEvent.find_by(id: event_id) or return

    Stock::Webhook.apply(event)
  end
end
