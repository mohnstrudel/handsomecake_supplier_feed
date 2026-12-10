module Imports
  # The scheduled run of the import (bin/rails imports:automate, which Heroku
  # Scheduler starts every hour; docs/IMPORT.md, "The scheduled run"). What
  # it may do is the stage the owner set on the app (IMPORT_AUTOMATION); off
  # is the default and does nothing.
  module Automation
    # Who a dry run of the scheduled run was made by, in shop_pushes. Not an
    # e-mail address, so no administrator has this name; a write from the
    # admin interface never rests on such a dry run (Shopify::Preview).
    BY = "scheduled run".freeze

    # Why the run asked no model, or stopped asking: the pipeline's reasons
    # that hold for every product alike (Imports::Pipeline::AI_STOPS).
    MODEL_STOPS = {
      "ai_disabled" => "model work is switched off (IMPORT_AI_ENABLED)",
      "ai_not_configured" => "no model API key is set (OPENAI_API_KEY)",
      "ai_budget" => "a model budget is used up (AI_DAILY_BUDGET_USD or AI_MONTHLY_BUDGET_USD)",
      "ai_account" => "the model provider rejected the key, or the account has no credit",
      "ai_price_unknown" => "the model has no price in config/ai_model_prices.yml"
    }.freeze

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

    module_function

    def scheduled?(push) = push&.started_by == BY
  end
end
