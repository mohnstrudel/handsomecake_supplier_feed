module Admin
  module ImportsHelper
    # How a reason that cannot simply be accepted goes away.
    REASON_HINTS = {
      "no_variants" => "The supplier's listing has no variant. Re-fetch it on the supplier tab.",
      "full_price_unknown" => "The supplier states no full price. Nothing is priced from a deposit.",
      "currency_not_usd" => "The supplier's price is not in USD.",
      "variant_values_missing" => "Set edition, colour or scale of the variants below from the shop's lists, or create the entry in Shopify and read the shop's entries again.",
      "variant_values_unconfirmed" => "Check the edition and colour proposed below: correct them, or finish the review to accept them.",
      "manual_price_required" => "Set the price of the variant below.",
      "shipping_cost_required" => "Enter the shipping cost of the variant below, next to its price.",
      "no_images" => "The listing has no image.",
      "no_approved_image" => "No image may be used. Decide about the images below.",
      "images_need_review" => "Decide about the images below: approve them or leave them out.",
      "franchise_unknown" => "Choose the franchise below.",
      "franchise_unconfirmed" => "Confirm the franchise under Franchises, or choose another one below.",
      "character_missing" => "Enter the character below.",
      "studio_missing" => "Enter the studio below.",
      "possible_duplicate" => "Another prepared product has this SKU. Exclude one of the two, or give this variant its own SKU.",
      "sku_not_unique" => "Two variants would share a SKU. Give one of them its own edition, colour or SKU.",
      "sku_incomplete" => "A SKU needs studio, character and edition.",
      "copy_refused" => "The model wrote no description. Write one below.",
      "supplier_listing_gone" => "The supplier's listing is gone.",
      "successor_undecided" => "Decide in \"A successor listing\" below: the same statue joins the product of the shop, another statue is prepared as a product of its own.",
      "manual_review" => "Finish the review when you have looked at it."
    }.freeze

    BLOCKED_REASONS = {
      "ai_disabled" => "model work is switched off (IMPORT_AI_ENABLED)",
      "ai_not_configured" => "no model API key is set (OPENAI_API_KEY)",
      "ai_budget" => "the model budget is used up",
      "ai_product_budget" => "the product's own model budget is used up (AI_MAX_COST_PER_PRODUCT_USD, 30 days)",
      "ai_account" => "the model provider rejected the key or the account has no credit",
      "ai_price_unknown" => "the model has no price in config/ai_model_prices.yml",
      "no_exchange_rate" => "no recent ECB exchange rate is stored",
      "successor_busy" => "a person is at the product of the shop it would join, or another process works on it: the next run tries again"
    }.freeze

    FIELD_CLASS = "block w-full rounded-md border border-zinc-300 px-2.5 py-1.5 text-sm text-zinc-900 focus:border-zinc-900 focus:outline-none".freeze

    def reason_hint(code) = REASON_HINTS[code.to_s]

    def blocked_reason_text(reason)
      return nil if reason.blank?
      return "waits for the step \"#{reason.delete_prefix('waiting_for_')}\"" if reason.start_with?("waiting_for_")

      BLOCKED_REASONS.fetch(reason, reason.tr("_", " "))
    end

    # Where a prepared value comes from, and whether a person locked it.
    def origin_note(record, field)
      origin = record.origin_of(field)
      locked = record.locked?(field)
      return nil if origin.nil? && !locked

      tone = locked ? "text-sky-700" : "text-zinc-400"
      tag.span([ origin, ("locked" if locked) ].compact.join(" · "), class: "text-xs #{tone}")
    end

    def usd(amount, places = 4)
      "#{Ai::Cost.format(amount || 0, places)} USD"
    end

    def eur(amount)
      amount.nil? ? "—" : "#{number_with_precision(amount, precision: 2, delimiter: ',')} EUR"
    end

    def features_text(value) = Array(value).join("\n")

    # The prepared product's page: the tab of the listing it is read from.
    def prepared_product_path(prepared)
      source = prepared.sources.detect(&:primary?) || prepared.sources.first
      source && admin_product_preparation_path(source.product_id)
    end
  end
end
