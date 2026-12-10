module Shopify
  # The dry run a person looked at before a write from the admin interface,
  # and whether a write may still rest on it (docs/SHOPIFY.md, "In the admin
  # interface"). It may while
  #
  # * it is a dry run of this product that found nothing in the way and
  #   something to send,
  # * a person asked for it: a dry run of the scheduled run
  #   (Imports::Automation) is a report, and a write never rests on it,
  # * it is the product's latest push: a later dry run or write replaces it,
  # * it is younger than MAX_AGE,
  # * no decision about the product was made after it and no preparation is
  #   waiting to run, and
  # * the plan, built again, would write the same (Plan#digest).
  #
  # Everything here reads the database; the shop is asked by the push itself,
  # which stops at whatever the shop shows in the way by then.
  module Preview
    # Long enough to read a preview and confirm it, short enough that the
    # shop a person saw is the shop the write goes to.
    MAX_AGE = 30.minutes
    CHANGED = "The product changed after the preview: read the shop again.".freeze
    SCHEDULED = "The scheduled run made this dry run: read the shop yourself before a write.".freeze

    module_function

    # Why a write may not rest on the preview, as a sentence; nil when it may.
    # The plan is not built here (see .changed?).
    def refusal(preview, prepared, now: Time.current)
      return "There is no preview of this product: read the shop first." if preview.nil?
      return "That is not a preview of this product." unless preview.dry_run? && preview.prepared_product_id == prepared.id
      return SCHEDULED if Imports::Automation.scheduled?(preview)
      return "The preview found something in the way: settle it and read the shop again." unless preview.planned?
      return "The preview found nothing to send." unless sends?(preview)
      return "The product was read or pushed again after this preview: use the latest one." if prepared.shop_pushes.where("id > ?", preview.id).exists?
      return "The preview is older than #{MAX_AGE.in_minutes.to_i} minutes: read the shop again." if preview.created_at < now - MAX_AGE
      return "A decision about the product was made after the preview: read the shop again." if prepared.decisions.where("created_at >= ?", preview.created_at).exists?
      return "The product is being prepared: read the shop again once that is done." if prepared.run_pending?(now)

      nil
    end

    # The same, and the plan built again from the database, without a request
    # to the shop: what the admin interface asks before it offers a write,
    # shows the confirmation and takes it. The push asks again under the lock.
    def refusal_with_plan(preview, prepared, now: Time.current)
      refusal(preview, prepared, now: now) || (CHANGED if changed?(preview, ProductPlan.call(prepared, now: now)))
    end

    # Whether the plan would write something else than the preview's did.
    def changed?(preview, plan) = preview.plan_digest.nil? || plan.digest != preview.plan_digest

    # The step of a dry run that would send something.
    def sends?(push) = push.steps.any? { |step| step["status"] == "planned" }
  end
end
