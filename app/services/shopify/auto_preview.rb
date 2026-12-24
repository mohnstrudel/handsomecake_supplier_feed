module Shopify
  # A dry run nobody clicked for (as #97 asks: the owner's two clicks,
  # "Finish review und Push to shop", leave none for it; docs/SHOPIFY.md,
  # "The dry run without a click"). It is the dry run of the button "Read
  # the shop (dry run)": a row of shop_push_requests for the person, and
  # ShopPreviewJob, which sends queries only. Nothing else.
  #
  #   Shopify::AutoPreview.request(prepared, by: "anna@example.com")                  # of a push
  #   Shopify::AutoPreview.request(prepared, by: "anna@example.com", activate: true)  # of the activation of its draft
  #
  # Who calls it: a person's POST about that product, and nothing else
  # (AGENTS.md): "Finish review" and "Release" that leave the product ready,
  # "This is the product" and "Another statue" where no preparation follows,
  # the end of a preparation a person queued (ProductPreparationJob, which is
  # told who), and the end of a person's push that left a complete draft the
  # import created (ShopPushJob: the dry run of its activation). Never a
  # page view, a script, a timer, a webhook or the scheduled run, which
  # makes its own dry runs.
  #
  # It queues none where
  #
  # * nobody is named, or the name is the scheduled run's,
  # * Shopify is not configured,
  # * the product is held, not ready or not eligible, or a preparation of it
  #   waits (its end asks again),
  # * a request of the product waits or runs,
  # * for an activation: the import did not create the shop's product, or
  # * the product's latest push is a person's dry run, of any kind, that
  #   still shows the product as it is: younger than Preview::MAX_AGE, no
  #   decision after it, the shop's domain unchanged, the plan's digest.
  #
  # Its request is marked (shop_push_requests.automatic): it is the dry run
  # of the button in everything but one, it lifts no doubt about a write
  # (Shopify::PushAndActivate.doubt).
  #
  # One POST, at most one dry run: a person's dry run keeps the scheduled run
  # off the product for Preview::MAX_AGE (Imports::Automation.person_at?),
  # and nothing here asks again by itself.
  module AutoPreview
    module_function

    # The request it queued, or nil.
    def request(prepared, by:, activate: false, now: Time.current)
      return nil if prepared.nil? || reason(prepared, by: by, activate: activate, now: now)

      request = prepared.shop_push_requests.create!(dry_run: true, automatic: true, activate: activate, requested_by: by.to_s.strip, created_at: now)
      ShopPreviewJob.perform_later(request.id)
      EventLog.info("shopify.preview_queued", prepared_product: prepared.id, activate: activate)
      request
    end

    # Why no dry run is queued, as a word; nil where one is.
    def reason(prepared, by:, activate: false, now: Time.current)
      return :nobody if by.to_s.strip.empty? || Imports::Automation.scheduled_name?(by)
      return :not_configured unless FeedSettings.shopify_configured?
      return :not_ready unless ProductPlan.plannable?(prepared)
      return :being_prepared if prepared.run_pending?(now)
      return :busy if prepared.shop_push_requests.where(finished_at: nil).any? { |waiting| waiting.pending?(now) }
      return :not_ours if activate && !prepared.shop_product&.created?

      :fresh if fresh?(prepared.shop_pushes.order(:id).last, prepared, now: now)
    end

    # Whether the product's latest push is a person's dry run that still
    # shows the product as it is, of whatever kind: a dry run of the stock
    # or of an activation a person asked for is not replaced as the latest
    # push by one nobody asked for.
    def fresh?(latest, prepared, now:)
      return false unless latest&.dry_run? && !Imports::Automation.scheduled?(latest)
      return false if latest.created_at < now - Preview::MAX_AGE
      return false if prepared.decisions.where("created_at >= ?", latest.created_at).exists? || Preview.domain_changed_since?(latest)

      !Preview.changed?(latest, ProductPlan.call(prepared, now: now))
    end
  end
end
