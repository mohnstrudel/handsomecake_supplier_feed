module Stock
  # What the shop tells by webhook about its stock (docs/SHOPIFY.md,
  # "Webhooks"). ShopifyWebhooksController is the one endpoint without a
  # session or a token (AGENTS.md, rule 11): it verifies the signature of
  # every request before anything else (authentic?), answers without data,
  # and hands the rest to receive, which takes each delivery once.
  #
  # Only inventory_levels/update of the configured shop is taken, and of it
  # only the inventory item, the location, the available number and the
  # times. The number is recorded by a job (StockWebhookJob, apply): the
  # receiver sends nothing anywhere and writes nothing to the shop. The app
  # registers no subscription; the owner enters it (docs/SHOPIFY.md).
  module Webhook
    TOPIC = "inventory_levels/update".freeze
    # An inventory level is a few hundred bytes.
    MAX_BYTES = 16.kilobytes
    WEBHOOK_ID = /\A[\w-]{1,100}\z/
    NUMBER = /\A\d{1,20}\z/
    # What the column holds.
    QUANTITY = (-2**31)..(2**31 - 1)

    module_function

    # Whether the body was signed with the secret the shop signs with. A
    # body over the limit, and any body without a secret, is not authentic.
    def authentic?(body, signature, secret: FeedSettings.shopify_webhook_secret)
      return false if secret.blank? || signature.blank? || body.bytesize > MAX_BYTES

      expected = Base64.strict_encode64(OpenSSL::HMAC.digest("SHA256", secret, body))
      ActiveSupport::SecurityUtils.secure_compare(expected, signature.to_s)
    end

    # An authentic delivery: stored once and applied by a job. Returns
    # :stored, :repeated, or :ignored (another shop, another topic, a body
    # that is not an inventory level).
    def receive(body, shop:, topic:, webhook_id:, triggered_at: nil, now: Time.current)
      domain = FeedSettings.shopify_shop_domain
      return ignored("shop") unless domain && shop.to_s.strip.downcase == domain
      return ignored("topic") unless topic == TOPIC
      return ignored("webhook_id") unless webhook_id.to_s.match?(WEBHOOK_ID)

      row = level(JSON.parse(body)) or return ignored("payload")
      stored = StockWebhookEvent.insert(row.merge(webhook_id: webhook_id, triggered_at: time(triggered_at), received_at: now), unique_by: :webhook_id, returning: :id)
      return logged(:repeated) if stored.rows.empty?

      StockWebhookJob.perform_later(stored.rows.first.first)
      logged(:stored)
    rescue JSON::ParserError
      ignored("payload")
    end

    # What the job does with a stored delivery: the variant's number, unless
    # the import knows a newer one or it is another location's. Once.
    def apply(event, now: Time.current)
      StockWebhookEvent.transaction do
        event.lock!
        next event.outcome if event.applied_at

        outcome = outcome_of(event)
        event.update!(applied_at: now, outcome: outcome)
        EventLog.info("stock.webhook_applied", event: event.id, outcome: outcome)
        outcome
      end
    end

    def outcome_of(event)
      variant = ShopVariant.find_by(inventory_item_id: event.inventory_item_id) or return "unknown_item"
      location = variant.location_id || Shopify::References.latest.stock_location&.shop_id
      return "other_location" unless event.location_id == location

      recorded = variant.record_shop_quantity!(event.available, at: event.shop_updated_at, via: "webhook", location: event.location_id, read_at: event.received_at)
      recorded ? "recorded" : "older"
    end

    # The fields of an inventory level the stock needs, and nothing else.
    def level(payload)
      return nil unless payload.is_a?(Hash)

      item, location, available, updated = payload.values_at("inventory_item_id", "location_id", "available", "updated_at")
      return nil unless item.to_s.match?(NUMBER) && location.to_s.match?(NUMBER) && available.is_a?(Integer) && QUANTITY.cover?(available) && (at = time(updated))

      { inventory_item_id: "gid://shopify/InventoryItem/#{item}", location_id: "gid://shopify/Location/#{location}", available: available, shop_updated_at: at }
    end

    def time(value)
      Time.iso8601(value.to_s)
    rescue ArgumentError
      nil
    end

    def ignored(reason)
      EventLog.info("stock.webhook_ignored", reason: reason)
      :ignored
    end

    def logged(outcome)
      EventLog.info("stock.webhook_received", outcome: outcome)
      outcome
    end
  end
end
