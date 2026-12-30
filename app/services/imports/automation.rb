module Imports
  # The scheduled run of the import (bin/rails imports:automate, which Heroku
  # Scheduler starts every hour; docs/IMPORT.md, "The scheduled run"). What
  # it may do is the stage an owner set on the settings page or on the app
  # (IMPORT_AUTOMATION); off is the default and does nothing.
  module Automation
    # Who a dry run or a write of the scheduled run was made by, in
    # shop_pushes. Not an e-mail address, so no administrator has this name,
    # and the task shopify:push refuses it. A person's write never rests on
    # such a dry run, and the scheduled run's write rests on nothing else
    # (Shopify::Preview).
    BY = "scheduled run".freeze

    # Why the run asked no model, or stopped asking: the pipeline's reasons
    # that hold for every product alike (Imports::Pipeline::AI_STOPS).
    MODEL_STOPS = {
      "ai_disabled" => "the AI is switched off (IMPORT_AI_ENABLED)",
      "ai_not_configured" => "the AI has no key (OPENAI_API_KEY)",
      "ai_budget" => "the AI budget is used up (AI_DAILY_BUDGET_USD or AI_MONTHLY_BUDGET_USD)",
      "ai_account" => "the AI provider refuses the key, or the account has no credit left",
      "ai_price_unknown" => "the app does not know what this AI model costs (config/ai_model_prices.yml)"
    }.freeze

    # What a run says when the stage was switched off while it worked (#76).
    STAGE_OFF = "The stage was switched off (IMPORT_AUTOMATION) while the run worked: it ended there, and the rest waits.".freeze

    # What a run says when it reached its time box.
    TIME_BOX = "The run reached its time box (IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS); the rest waits for the next run.".freeze

    # Why the run made no dry run, or stopped making them.
    SHOP_STOPS = {
      "shop_not_configured" => "Shopify is not configured (SHOPIFY_SHOP_DOMAIN and the app's credentials)",
      "shop_refused" => "the shop refused access",
      "shop_throttled" => "the shop kept throttling the requests after the client waited",
      "shop_unreadable" => "the shop's answer could not be used",
      "seal_failed" => "Seal could not be asked whether its rule lists a product"
    }.freeze

    # Why the run's writes (the stages drafts and activate, Drafts) ended.
    # The limits and the time end them too, and are notes only.
    WRITE_STOPS = {
      "stage_changed" => "the stage creates no drafts (IMPORT_AUTOMATION is not drafts or activate)",
      "shop_not_named" => "IMPORT_AUTOMATION_SHOP does not name the configured shop",
      "stopped_by_person" => "an administrator stopped the writes of the scheduled run",
      "doubt_today" => "a draft of this business day failed, or its outcome is not known: a person looks first",
      "shop_stopped" => "the shop or Seal stopped the dry runs",
      "supplier_refused" => "the supplier refused the reading of a listing in this run",
      "write_incomplete" => "a draft does not read back as complete",
      "write_blocked" => "a write was blocked",
      "write_failed" => "a write failed"
    }.freeze

    # Why the run's stock writes (IMPORT_AUTOMATION_STOCK, Maintenances, #30)
    # ended. The limits and the time end them too, and are notes only.
    STOCK_STOPS = {
      "stock_not_released" => "the stock is not released (IMPORT_AUTOMATION_STOCK is off, or the stage is off)",
      "shop_not_named" => "IMPORT_AUTOMATION_SHOP does not name the configured shop",
      "stopped_by_person" => "an administrator stopped the writes of the scheduled run",
      "doubts_today" => "three stock writes of this business day failed, or their outcome is not known: a person looks first",
      "shop_stopped" => "the shop stopped the run's readings",
      "supplier_refused" => "the supplier refused the reading of a listing in this run",
      "write_blocked" => "a stock write was blocked",
      "write_differs" => "the shop does not show what a stock write wrote",
      "write_failed" => "a stock write failed",
      "stock_error" => "the stock work broke off with an error"
    }.freeze

    # Why the run's writes of the prices (IMPORT_AUTOMATION_PRICES, Prices,
    # #30, part 2) ended. The limits and the time end them too, and are
    # notes only. stock_ended: the stock's writes ended before them. After a
    # doubt or an error of the stock the discounts that are over still end
    # (Run::STOCK_DOUBTS), and nothing else of the prices is written.
    PRICE_STOPS = {
      "prices_not_released" => "the prices are not released (IMPORT_AUTOMATION_PRICES or IMPORT_AUTOMATION_STOCK is off, or the stage is off)",
      "shop_not_named" => "IMPORT_AUTOMATION_SHOP does not name the configured shop",
      "stopped_by_person" => "an administrator stopped the writes of the scheduled run",
      "doubts_today" => "three writes of prices of this business day failed, their outcome is not known, or the shop does not show them: a person looks first",
      "stock_ended" => "the stock's writes of the run ended before them: at most discounts that are over were ended",
      "shop_stopped" => "the shop stopped the run's readings",
      "write_blocked" => "a write of prices was blocked",
      "write_differs" => "the shop does not show the prices a run wrote",
      "write_failed" => "a write of prices failed",
      "price_error" => "the work on the prices broke off with an error"
    }.freeze

    # Why the run's activations (the stage activate, Activations, #29)
    # ended. The limits and the time end them too, and are notes only.
    # activation_error is an error of the activations as a whole
    # (Run#activations_broke_off): an error of one draft's work keeps that
    # draft back for the day, and the run goes on with the next.
    ACTIVATE_STOPS = {
      "stage_changed" => "the stage activates nothing (IMPORT_AUTOMATION is not activate, now or when the run started)",
      "shop_not_named" => "IMPORT_AUTOMATION_SHOP does not name the configured shop",
      "stopped_by_person" => "an administrator stopped the writes of the scheduled run",
      "doubt_today" => "an activation or a draft of this business day failed, or its outcome is not known: a person looks first",
      "shop_stopped" => "the shop stopped the run's readings",
      "supplier_refused" => "the supplier refused the reading of a listing in this run",
      "write_incomplete" => "the shop does not show an activated draft as active",
      "write_blocked" => "an activation was blocked",
      "write_failed" => "an activation failed",
      "activation_error" => "the activations as a whole broke off with an error"
    }.freeze

    module_function

    # What a dry run found, as words in a sentence of a check (#118): "the
    # shop could not be read, SKU already in the shop".
    def in_words(problems) = PlainWords::Pushes.labels(problems.map { |problem| problem["code"].to_s }.uniq).join(", ").presence || "it is not known what"

    def scheduled?(push) = push&.started_by == BY

    # Whether a name is the scheduled run's, spaces and case aside: a name no
    # person may write under.
    def scheduled_name?(name) = name.to_s.squish.casecmp?(BY)

    # Whether a person is at the prepared product, so that the code leaves
    # it alone: a preparation a person queued, a dry run or a write a person
    # asked for that waits, or a push of theirs a preview may still be
    # confirmed from. The scheduled run makes no dry run of such a product
    # (DryRuns), and a step joins no listing into it
    # (Steps::CompareSuccessor).
    # requests, latest: the product's open requests and its latest push,
    # where the caller has read them for many products at once (DraftCheck).
    def person_at?(prepared, now:, requests: nil, latest: nil)
      return true if prepared.run_pending?(now)
      return true if (requests || prepared.shop_push_requests.where(finished_at: nil)).any? { |request| request.pending?(now) }

      # A caller that read the requests read the latest push too: nil is "none".
      latest ||= prepared.shop_pushes.order(:id).last if requests.nil?
      latest.present? && !scheduled?(latest) && latest.created_at >= now - Shopify::Preview::MAX_AGE
    end
  end
end
