require "rails_helper"

# What a row of Shop import says is open (owner, decision V; #77, PR 3), and
# the line of its status bar on the model work (decision T).
RSpec.describe Admin::ImportsHelper, type: :helper do
  def entry(code, detail = nil, **extra) = { "code" => code, "detail" => detail, **extra.transform_keys(&:to_s) }.compact

  def prepared(state: "review", reviews: [], exclusions: [])
    build(:prepared_product, state: state, review_reasons: reviews, exclusion_reasons: exclusions)
  end

  def note(step, status, reason = nil) = Admin::ImportList::StepNote.new(step: step, status: status, blocked_reason: reason)

  describe "#main_reason" do
    it "names an excluded product's first exclusion, in the colour of an error" do
      excluded = prepared(state: "excluded", exclusions: [ entry("not_a_statue", "An action figure."), entry("explicit_content") ],
                          reviews: [ entry("variant_values_missing") ])
      reason = helper.main_reason(excluded)

      expect(reason).to have_attributes(code: "not_a_statue", label: "Not a statue", title: "In the photos this is not a statue.", tone: "text-error-ink", anchor: nil, action: "Open")
      expect(helper.more_reasons(excluded, reason)).to eq(1)
      expect(helper.main_reason(prepared(state: "excluded", exclusions: [ entry("manual_exclusion", "Excluded by a person.") ])).label).to eq("Excluded by a person")
    end

    # A step that stored the same code twice (two variants, say) still counts one reason more.
    it "counts each other reason once, however often a step stored it" do
      product = prepared(reviews: [ entry("variant_values_missing", "Edition of A"), entry("sku_incomplete", "No edition of A"),
                                    entry("sku_incomplete", "No edition of B"), entry("variant_values_missing", "Edition of B") ])
      reason = helper.main_reason(product)

      expect(reason.code).to eq("variant_values_missing")
      expect(helper.more_reasons(product, reason)).to eq(1)
    end

    # The brief's example: missing variant values and an incomplete SKU.
    it "takes what is missing or undecided before a doubt, each in the order the steps stored it" do
      product = prepared(reviews: [ entry("model_concerns", "Base looks cropped | Two figures"), entry("variant_values_missing", "Edition of A"),
                                    entry("sku_incomplete", "No edition") ])
      reason = helper.main_reason(product)

      expect(reason).to have_attributes(code: "variant_values_missing", label: "Edition, colour or scale missing", title: "Edition, colour or scale of the variants is not clear.", tone: "text-review-ink",
                                        anchor: "shop-entries", action: "Set variant values")
      expect(helper.more_reasons(product, reason)).to eq(2)
    end

    it "shows a doubt where nothing is missing, and never one a person accepted" do
      accepted = entry("franchise_uncertain", "Maybe Bleach", acknowledged: true, acknowledged_by: "owner@example.com")
      product = prepared(reviews: [ accepted, entry("few_images_left", "2 images"), entry("few_images_left", "again") ])
      reason = helper.main_reason(product)

      expect(reason).to have_attributes(code: "few_images_left", label: "Few images left", tone: "text-muted", anchor: "images", action: "Check images")
      expect(helper.more_reasons(product, reason)).to eq(0)
      expect(helper.main_reason(prepared(state: "ready", reviews: [ accepted ]))).to be_nil
    end

    it "names the first of the model's concerns, cut to 60 characters, with all of them as the title" do
      concerns = "#{'The base is cut off at the bottom edge of every photo shown' * 2} | Two figures"
      reason = helper.main_reason(prepared(reviews: [ entry("model_concerns", concerns) ]))

      expect(reason.label).to eq(concerns.split(" | ").first.truncate(60))
      expect(reason.label.length).to eq(60)
      expect(reason.title).to eq(concerns)
      expect(helper.main_reason(prepared(reviews: [ entry("model_concerns") ])).label).to eq("Something to look at")
    end

    it "writes SKU and USD as such" do
      expect(%w[sku_incomplete sku_not_unique currency_not_usd franchise_unconfirmed].map { |code| helper.reason_words(code) })
        .to eq([ "SKU missing", "Same SKU twice", "Price not in US dollars", "Franchise not confirmed" ])
    end

    # Who ends a wait (the review of step 3 of #111): a new reason of the pipeline is decided on here.
    it "waits for a person only where nobody but a person ends the wait" do
      ended = Admin::ImportsHelper::BLOCKED_REASONS.keys.index_with { |blocked| helper.main_reason(prepared(state: "waiting"), note("analysis", "blocked", blocked)).waits }

      expect(ended).to eq("ai_disabled" => false, "ai_not_configured" => true, "ai_budget" => false, "ai_product_budget" => true, "ai_account" => true, "ai_price_unknown" => true,
                          "no_exchange_rate" => false, "picture_changed" => false, "successor_busy" => false)
      expect(ended.keys).to include(*Imports::Pipeline::AI_STOPS, Imports::Pipeline::PRODUCT_BUDGET, Imports::Pipeline::PICTURE_CHANGED)
      expect(helper.main_reason(prepared(state: "waiting"), note("copy", "blocked", "waiting_for_analysis")).waits).to be(false)
      expect(helper.main_reason(prepared(state: "failed"), note("franchise", "failed")).waits).to be(true)
    end

    it "names the step that failed or waits, where no reason is open" do
      expect(helper.main_reason(prepared(state: "failed"), note("franchise", "failed")))
        .to have_attributes(label: "Failed at the franchise", tone: "text-error-ink", anchor: nil, action: "Open")
      expect(helper.main_reason(prepared(state: "waiting"), note("analysis", "blocked", "ai_disabled")))
        .to have_attributes(label: "Waits: the AI is switched off in the settings (IMPORT_AI_ENABLED)", tone: "text-info-ink")
      expect(helper.main_reason(prepared(state: "waiting"), note("copy", "blocked", "waiting_for_analysis")).label).to eq("Waits for the AI's look at the product")
      expect(helper.main_reason(prepared(state: "waiting"), note("copy", "blocked")).label).to eq("Waits at the description")
      # A reason that is open comes first; a ready product has no step note.
      expect(helper.main_reason(prepared(state: "failed", reviews: [ entry("studio_missing") ]), note("franchise", "failed")).label).to eq("Studio missing")
      expect(helper.main_reason(prepared(state: "ready"), note("franchise", "failed"))).to be_nil
      expect(helper.main_reason(prepared(state: "waiting"))).to be_nil
      expect(helper.more_reasons(prepared(state: "waiting"), nil)).to eq(0)
    end

    it "escapes what a step stored when it is rendered" do
      reason = helper.main_reason(prepared(reviews: [ entry("model_concerns", "<img src=x onerror=alert(1)> | b") ]))

      expect(helper.link_to(reason.label, "/", title: reason.title)).not_to include("<img")
    end
  end

  # Each anchor is read from the product page's source, so that a section that goes is seen here first.
  it "leads every mapped reason to a section the product's page has; a reason without an action of its own says Open" do
    sources = Rails.root.glob("app/views/admin/preparations/**/*.erb").map(&:read).join
    anchors = sources.scan(/\bid="([a-z-]+)"/).flatten.uniq

    expect(described_class::REASON_SECTIONS.values.uniq).to contain_exactly(
      "images", "shop-entries", "field-franchise", "field-character", "field-studio", "descriptions", "successors", "open-points"
    )
    expect(described_class::REASON_SECTIONS.values.uniq - anchors).to be_empty
    expect(described_class::REASON_SECTIONS.keys - described_class::REASON_ACTIONS.keys).to contain_exactly("full_price_unknown", "currency_not_usd", "no_variants", "no_images")
    expect(described_class::REASON_SECTIONS.keys.select { |code| Imports::State::ACKNOWLEDGEABLE.include?(code) })
      .to contain_exactly("few_images_left", "variant_values_unconfirmed", "variant_option_unresolved", "possible_duplicate",
                          "model_concerns", "product_type_unclear", "analysis_refused", "franchise_conflict", "franchise_uncertain",
                          "character_unconfirmed", "many_characters", "copy_length", "copy_money_amount", "translation_refused", "translation_incomplete")
  end

  describe "#model_work_note" do
    let(:room) { { day: { spent: 0, limit: BigDecimal("3") }, month: { spent: 0, limit: BigDecimal("30") } } }

    def budget(day, month) = { day: { spent: BigDecimal(day[0]), limit: BigDecimal(day[1]) }, month: { spent: BigDecimal(month[0]), limit: BigDecimal(month[1]) } }

    it "is nothing while model work is on and both budgets have room" do
      expect(helper.model_work_note(nil, room)).to be_nil
    end

    it "is grey where the owner switched model work off or set a budget of 0, amber where a key is missing or a budget is used up" do
      expect(helper.model_work_note("ai_disabled", room)).to eq([ "No AI at the moment: the AI is switched off in the settings (IMPORT_AI_ENABLED).", :neutral ])
      expect(helper.model_work_note("ai_not_configured", room)).to eq([ "No AI at the moment: the AI has no key yet (OPENAI_API_KEY).", :warn ])
      expect(helper.model_work_note(nil, budget(%w[0 0], %w[0 30]))).to eq([ "Model work has no budget: the daily model budget is 0.", :neutral ])
      expect(helper.model_work_note(nil, budget(%w[1 3], %w[1 0]))).to eq([ "Model work has no budget: the monthly model budget is 0.", :neutral ])
      expect(helper.model_work_note(nil, budget(%w[3 3], %w[3 30]))).to eq([ "The daily model budget is used up (3.00 USD).", :warn ])
      expect(helper.model_work_note(nil, budget(%w[1 3], %w[30 30]))).to eq([ "The monthly model budget is used up (30.00 USD).", :warn ])
      # The day's budget is said before the month's, and the tone is that of the budget that is said.
      expect(helper.model_work_note(nil, budget(%w[3 3], %w[0 0]))).to eq([ "The daily model budget is used up (3.00 USD).", :warn ])
      # Why model work is off comes before a budget.
      expect(helper.model_work_note("ai_disabled", budget(%w[3 3], %w[3 30]))).to eq([ "No AI at the moment: the AI is switched off in the settings (IMPORT_AI_ENABLED).", :neutral ])
    end
  end
end
