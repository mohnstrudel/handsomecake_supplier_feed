module Admin
  module ImportsHelper
    include DashboardHelper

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
      "picture_changed" => "a photo is no longer the file the content review approved: the next run reviews the images again",
      "successor_busy" => "a person is at the product of the shop it would join, or another process works on it: the next run tries again"
    }.freeze

    FIELD_CLASS = "field block w-full".freeze

    def reason_hint(code) = REASON_HINTS[code.to_s]

    def blocked_reason_text(reason)
      return nil if reason.blank?
      return "waits for the step \"#{reason.delete_prefix('waiting_for_')}\"" if reason.start_with?("waiting_for_")

      BLOCKED_REASONS.fetch(reason, reason.tr("_", " "))
    end

    def usd(amount, places = 4)
      "#{Ai::Cost.format(amount || 0, places)} USD"
    end

    def eur(amount)
      amount.nil? ? "—" : "#{number_with_precision(amount, precision: 2, delimiter: ',')} EUR"
    end

    def features_text(value) = Array(value).join("\n")

    # The reason a row of Shop import shows (owner, decision V): its words, the
    # detail behind it, its tone, the section of the product's page that
    # settles it, and the words of the card's action.
    Reason = Data.define(:code, :label, :title, :tone, :anchor, :action)

    # Where on the product's page a reason is settled, for the sections the
    # page has (spec/helpers/admin/imports_helper_spec.rb reads each anchor
    # from the page's source). Every other reason leads to the page, whose
    # first card lists the reasons with their hints.
    REASON_SECTIONS = {
      "no_approved_image" => "images", "images_need_review" => "images", "few_images_left" => "images", "no_images" => "images",
      "variant_values_missing" => "shop-entries", "variant_values_unconfirmed" => "shop-entries", "variant_values_proposed" => "shop-entries",
      "variant_option_unresolved" => "shop-entries", "manual_price_required" => "shop-entries", "shipping_cost_required" => "shop-entries",
      "full_price_unknown" => "shop-entries", "currency_not_usd" => "shop-entries", "no_variants" => "shop-entries",
      "sku_incomplete" => "shop-entries", "sku_not_unique" => "shop-entries", "possible_duplicate" => "shop-entries",
      # The fields and sections of the product's page that settle the rest (#77, PR 4): each a literal id in app/views/admin/preparations.
      "franchise_unknown" => "field-franchise", "franchise_unconfirmed" => "field-franchise", "franchise_conflict" => "field-franchise",
      "franchise_uncertain" => "field-franchise", "character_missing" => "field-character", "character_unconfirmed" => "field-character",
      "many_characters" => "field-character", "studio_missing" => "field-studio", "copy_refused" => "descriptions", "copy_length" => "descriptions",
      "copy_money_amount" => "descriptions", "translation_refused" => "descriptions", "translation_incomplete" => "descriptions",
      "successor_undecided" => "successors", "model_concerns" => "open-points", "product_type_unclear" => "open-points",
      "analysis_refused" => "open-points", "manual_review" => "open-points"
    }.freeze

    # The words of a card's one action, by its main reason; "Open" otherwise.
    REASON_ACTIONS = {
      "no_approved_image" => "Review images", "images_need_review" => "Review images", "few_images_left" => "Check images",
      "variant_values_missing" => "Set variant values", "variant_option_unresolved" => "Set variant values",
      "variant_values_unconfirmed" => "Check variant values", "variant_values_proposed" => "Check variant values",
      "manual_price_required" => "Set price", "shipping_cost_required" => "Enter shipping cost",
      "sku_incomplete" => "Check SKUs", "sku_not_unique" => "Check SKUs", "possible_duplicate" => "Check SKUs",
      "franchise_unknown" => "Choose franchise", "franchise_unconfirmed" => "Confirm franchise",
      "character_missing" => "Enter character", "studio_missing" => "Enter studio", "copy_refused" => "Write description",
      "successor_undecided" => "Decide successor",
      # What a model found (#77, PR 4): a person looks at the field or the findings, and corrects or accepts.
      "character_unconfirmed" => "Check character", "many_characters" => "Check character",
      "franchise_conflict" => "Check franchise", "franchise_uncertain" => "Check franchise",
      "copy_length" => "Check description", "copy_money_amount" => "Check description",
      "translation_refused" => "Check translation", "translation_incomplete" => "Check translation",
      "model_concerns" => "Read findings", "product_type_unclear" => "Read findings", "analysis_refused" => "Read findings", "manual_review" => "Read findings"
    }.freeze

    # Codes whose words are not the code's own.
    REASON_WORDS = {
      "manual_exclusion" => "Excluded by a person", "joined" => "Joined into another product", "manual_review" => "Review asked for by a person"
    }.freeze

    # A reason's colour, which only supports its words.
    REASON_TONES = { excluded: "text-error-ink", failed: "text-error-ink", gap: "text-review-ink", doubt: "text-muted", waiting: "text-info-ink" }.freeze

    # How long the first of the model's concerns may be in a row: the rest is the link's title.
    CONCERN_LENGTH = 60

    # The one reason a row shows: an excluded product's first exclusion;
    # otherwise the first open reason that names something missing or
    # undecided, then the first doubt a person may accept (in the order the
    # steps stored them); without one, the step that failed or waits
    # (step_note, Admin::ImportList#step_notes). nil where nothing is open.
    def main_reason(prepared, step_note = nil)
      return reason(prepared.exclusion_reasons.first, :excluded) if prepared.excluded? && prepared.exclusion_reasons.any?

      open = prepared.open_review_reasons
      gap = open.find { |entry| !Imports::State::ACKNOWLEDGEABLE.include?(entry["code"]) }
      return reason(gap, :gap) if gap
      return reason(open.first, :doubt) if open.any?

      step_reason(prepared, step_note)
    end

    # How many other reasons are open beside the main one, each code once.
    def more_reasons(prepared, main)
      return 0 if main.nil?

      entries = prepared.excluded? ? prepared.exclusion_reasons : prepared.open_review_reasons
      (entries.map { |entry| entry["code"].to_s }.uniq - [ main.code ]).size
    end

    # A code in words: "SKU incomplete", "Currency not USD", "Variant values missing".
    def reason_words(code)
      REASON_WORDS.fetch(code.to_s) { code.to_s.humanize.gsub(/\bsku(s?)\b/i, "SKU\\1").gsub(/\busd\b/i, "USD") }
    end

    # The line of Shop import's status bar on the model work (owner, decision
    # T), as [words, tone], or nil while model work is on and both budgets
    # have room. Grey where the owner switched it off or set a budget of 0,
    # amber where a key is missing or a budget is used up.
    def model_work_note(blocker, budget)
      if blocker
        [ "Model work is off: #{blocked_reason_text(blocker)}.", blocker == "ai_disabled" ? :neutral : :warn ]
      elsif (stopping = budget_stopping(budget))
        [ budget_stop(budget), stopping[1] == :none ? :neutral : :warn ]
      end
    end

    # The prepared product's page: the tab of the listing it is read from.
    def prepared_product_path(prepared)
      source = prepared.sources.detect(&:primary?) || prepared.sources.first
      source && admin_product_preparation_path(source.product_id)
    end

    private

    def reason(entry, kind)
      code = entry["code"].to_s
      detail = entry["detail"].to_s.presence
      label = code == "model_concerns" && detail ? detail.split(" | ").first.truncate(CONCERN_LENGTH) : reason_words(code)
      Reason.new(code: code, label: label, title: detail, tone: REASON_TONES.fetch(kind), anchor: REASON_SECTIONS[code],
                 action: REASON_ACTIONS.fetch(code, "Open"))
    end

    def step_reason(prepared, note)
      return nil unless note && prepared.state.in?(%w[failed waiting])

      step = "\u201c#{note.step}\u201d"
      if note.failed?
        Reason.new(code: "step_failed", label: "Step #{step} failed", title: nil, tone: REASON_TONES[:failed], anchor: nil, action: "Open")
      else
        waiting = note.blocked_reason.to_s
        label = if waiting.start_with?("waiting_for_") then "Waits for the step \u201c#{waiting.delete_prefix('waiting_for_')}\u201d"
        elsif waiting.present? then "Waits: #{blocked_reason_text(waiting)}"
        else "Step #{step} waits"
        end
        Reason.new(code: "step_waiting", label: label, title: nil, tone: REASON_TONES[:waiting], anchor: nil, action: "Open")
      end
    end
  end
end
