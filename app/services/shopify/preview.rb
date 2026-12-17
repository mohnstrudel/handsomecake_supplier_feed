module Shopify
  # The dry run a write rests on, and whether it still may (docs/SHOPIFY.md,
  # "In the admin interface"): the one a person looked at before a write
  # from the admin interface, or the one the scheduled run made itself
  # before it creates a draft, writes the stock or activates a draft
  # (Imports::Automation::Writer, for Drafts, Maintenances and Activations).
  # It may while
  #
  # * it is a dry run of this product that found nothing in the way and
  #   something to send,
  # * it is the writer's kind: a person's write rests on a dry run a person
  #   asked for, never on one of the scheduled run (Imports::Automation),
  #   which is a report for them; the scheduled run's write rests on a dry
  #   run of the scheduled run and on no person's (by:),
  # * it is the product's latest push: a later dry run or write replaces it,
  # * it is younger than MAX_AGE,
  # * no decision about the product was made after it and no preparation is
  #   waiting to run,
  # * the shop's domain was not changed on the settings page after it, and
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
    PERSONS = "A person made this dry run: the scheduled run writes on its own dry runs only.".freeze
    DOMAIN_CHANGED = "The shop's domain (SHOPIFY_SHOP_DOMAIN) changed after the preview: read the shop again.".freeze

    module_function

    # Why a write may not rest on the preview, as a sentence; nil when it may.
    # The plan is not built here (see .changed?). by: who writes; the
    # scheduled run's name (Imports::Automation::BY) takes only its own dry
    # runs, any other name, or none, only a person's.
    def refusal(preview, prepared, now: Time.current, by: nil)
      return "There is no preview of this product: read the shop first." if preview.nil?
      return "That is not a preview of this product." unless preview.dry_run? && preview.prepared_product_id == prepared.id
      if Imports::Automation.scheduled_name?(by)
        return PERSONS unless Imports::Automation.scheduled?(preview)
      elsif Imports::Automation.scheduled?(preview)
        return SCHEDULED
      end
      return "The preview found something in the way: settle it and read the shop again." unless preview.planned?
      return "The preview found nothing to send." unless sends?(preview)
      return "The product was read or pushed again after this preview: use the latest one." if prepared.shop_pushes.where("id > ?", preview.id).exists?
      return "The preview is older than #{MAX_AGE.in_minutes.to_i} minutes: read the shop again." if preview.created_at < now - MAX_AGE
      return "A decision about the product was made after the preview: read the shop again." if prepared.decisions.where("created_at >= ?", preview.created_at).exists?
      return DOMAIN_CHANGED if domain_changed_since?(preview)
      return "The product is being prepared: read the shop again once that is done." if prepared.run_pending?(now)

      nil
    end

    # The same, and the plan built again from the database, without a request
    # to the shop: what the admin interface asks before it offers a write,
    # shows the confirmation and takes it. The push asks again under the lock.
    def refusal_with_plan(preview, prepared, now: Time.current)
      refusal(preview, prepared, now: now) || (CHANGED if changed?(preview, ProductPlan.call(prepared, now: now)))
    end

    # A preview read before the shop's domain was changed on the settings
    # page (#76) read another shop, or the same one under another name:
    # either way no basis. Any change of the row counts, a takeover and a
    # clear included.
    def domain_changed_since?(preview) = SettingChange.where(key: "SHOPIFY_SHOP_DOMAIN").where("created_at >= ?", preview.created_at).exists?

    # Whether the plan would write something else than the preview's did.
    def changed?(preview, plan) = preview.plan_digest.nil? || plan.digest != preview.plan_digest

    # The step of a dry run that would send something.
    def sends?(push) = push.steps.any? { |step| step["status"] == "planned" }
  end
end
