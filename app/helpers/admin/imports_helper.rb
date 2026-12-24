module Admin
  module ImportsHelper
    include DashboardHelper

    # Why a part of the preparation could not run, in words a person knows (ImportStep#blocked_reason).
    BLOCKED_REASONS = {
      "ai_disabled" => "the AI is switched off in the settings (IMPORT_AI_ENABLED)",
      "ai_not_configured" => "the AI has no key yet (OPENAI_API_KEY)",
      "ai_budget" => "the AI budget is used up",
      "ai_product_budget" => "the AI budget of this product is used up (AI_MAX_COST_PER_PRODUCT_USD, 30 days)",
      "ai_account" => "the AI provider refuses the key, or the account has no credit left",
      "ai_price_unknown" => "the app does not know what this AI model costs (config/ai_model_prices.yml)",
      "no_exchange_rate" => "there is no recent exchange rate yet",
      "picture_changed" => "a photo at the supplier changed: the next run checks the images again",
      "successor_busy" => "somebody is working on the product in the shop it may belong to: the next run tries again"
    }.freeze

    # The waits that end only when a person does something: raises the
    # product's budget, sets the key, settles it with the provider, adds a
    # price. The others end by themselves (the budget of the day or the
    # month, the exchange rate, another step, a changed photo, a busy
    # product), and "ai_disabled" is the owner's own switch, which asks
    # nobody for anything (decision T).
    WAITS_FOR_A_PERSON = %w[ai_product_budget ai_not_configured ai_account ai_price_unknown].freeze

    FIELD_CLASS = "field block w-full".freeze

    def blocked_reason_text(reason)
      return nil if reason.blank?
      return "waits for #{PlainWords.step(reason.delete_prefix('waiting_for_'))}" if reason.start_with?("waiting_for_")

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
    # settles it, and the words of the card's action. waits: a person is
    # asked for something (missing, to decide, failed, or a step that waits
    # for a person: WAITS_FOR_A_PERSON), which the row marks (`mark-wait`);
    # an exclusion and a wait for the next run ask nobody.
    Reason = Data.define(:code, :label, :title, :tone, :anchor, :action, :waits)

    # The SKUs a row names, in the parts the stylesheet cuts: match is what a
    # search found in the first of them, before and after what stands around
    # it; without a match all of it is before. more: how many it leaves out.
    SkuLine = Data.define(:before, :match, :after, :more)
    SKUS_SHOWN = 3

    # Up to three SKUs of the variants that are offered. A search that the
    # name and the key do not have names the SKUs with it first, one of a
    # variant that is not offered among them, so that the row shows why it is
    # in the list.
    def sku_line(prepared, name, query)
      skus = prepared.variants.select(&:active?).filter_map(&:sku)
      found = query.present? && [ name, prepared.import_key ].none? { |text| holds?(text, query) } ? prepared.variants.filter_map(&:sku).select { |sku| holds?(sku, query) } : []
      skus = found | skus
      words = skus.first(SKUS_SHOWN).join(" · ")
      at = found.any? ? words.downcase.index(query.downcase) : words.length
      SkuLine.new(before: words[0...at], match: (words[at, query.length] if found.any?), after: (words[(at + query.length)..] if found.any?), more: [ skus.size - SKUS_SHOWN, 0 ].max)
    end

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

    # A reason's colour, which only supports its words.
    REASON_TONES = { excluded: "text-error-ink", failed: "text-error-ink", gap: "text-review-ink", doubt: "text-muted", waiting: "text-info-ink" }.freeze

    # The icon beside a product's state in its row, where one helps; the word says the state.
    STATE_ICONS = { "review" => "circle-exclamation-point", "failed" => "triangle-exclamation-point", "ready" => "check", "excluded" => "x" }.freeze

    # How long the first of the model's concerns may be in a row: the rest is the link's title.
    CONCERN_LENGTH = 60

    # The one reason a row shows: an excluded product's first exclusion;
    # otherwise the first open reason that names something missing or
    # undecided, then the first doubt a person may accept (in the order the
    # steps stored them); without one, the step that failed or waits
    # (step_note, Admin::ImportList#step_notes). nil where nothing is open.
    def main_reason(prepared, step_note = nil)
      return reason(prepared, prepared.exclusion_reasons.first, :excluded) if prepared.excluded? && prepared.exclusion_reasons.any?

      open = prepared.open_review_reasons
      gap = open.find { |entry| !Imports::State::ACKNOWLEDGEABLE.include?(entry["code"]) }
      return reason(prepared, gap, :gap) if gap
      return reason(prepared, open.first, :doubt) if open.any?

      step_reason(prepared, step_note)
    end

    # How many other reasons are open beside the main one, each code once.
    def more_reasons(prepared, main)
      return 0 if main.nil?

      entries = prepared.excluded? ? prepared.exclusion_reasons : prepared.open_review_reasons
      (entries.map { |entry| entry["code"].to_s }.uniq - [ main.code ]).size
    end

    # What a code is called: "SKU missing", "Edition, colour or scale missing" (PlainWords::Reasons).
    def reason_words(code) = PlainWords::Reasons.label(code)

    # The line of Shop import's status bar on the model work (owner, decision
    # T), as [words, tone], or nil while model work is on and both budgets
    # have room. Grey where the owner switched it off or set a budget of 0,
    # amber where a key is missing or a budget is used up.
    def model_work_note(blocker, budget)
      if blocker
        [ "No AI at the moment: #{blocked_reason_text(blocker)}.", blocker == "ai_disabled" ? :neutral : :warn ]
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

    def holds?(text, query) = text.to_s.downcase.include?(query.downcase)

    # The label in the row, and what is missing as its title: what to do is on the product's page.
    def reason(prepared, entry, kind)
      code = entry["code"].to_s
      detail = entry["detail"].to_s.presence
      concern = detail if code == "model_concerns"
      label = concern ? concern.split(" | ").first.truncate(CONCERN_LENGTH) : reason_words(code)
      Reason.new(code: code, label: label, title: concern || PlainWords::Reasons.call([ entry ], prepared: prepared, look_up: false).first.says,
                 tone: REASON_TONES.fetch(kind), anchor: REASON_SECTIONS[code], action: REASON_ACTIONS.fetch(code, "Open"), waits: kind != :excluded)
    end

    def step_reason(prepared, note)
      return nil unless note && prepared.state.in?(%w[failed waiting])

      part = PlainWords.step(note.step)
      if note.failed?
        Reason.new(code: "step_failed", label: "Failed at #{part}", title: nil, tone: REASON_TONES[:failed], anchor: nil, action: "Open", waits: true)
      else
        waiting = note.blocked_reason.to_s
        label = if waiting.start_with?("waiting_for_") then "Waits for #{PlainWords.step(waiting.delete_prefix('waiting_for_'))}"
        elsif waiting.present? then "Waits: #{blocked_reason_text(waiting)}"
        else "Waits at #{part}"
        end
        Reason.new(code: "step_waiting", label: label, title: nil, tone: REASON_TONES[:waiting], anchor: nil, action: "Open", waits: WAITS_FOR_A_PERSON.include?(waiting))
      end
    end
  end
end
