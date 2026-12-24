require "rails_helper"

# How a preparation runs: the order of the steps, what is repeated and what
# is not, and what happens when a step cannot run or fails.
RSpec.describe Imports::Pipeline do
  let(:supplier) { create(:fnc_supplier) }
  let(:listing) do
    supplier_listing(
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6", variants: [ { full_price: BigDecimal("609.00") } ]
    )
  end

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  it "runs the steps in a fixed order" do
    expect(described_class::STEP_NAMES).to eq(%w[eligibility variants pricing image_review variant_values version_lines successor analysis franchise identity copy translation image_order])
  end

  it "lists what the steps found in the order of the steps, whatever order the rows come in" do
    listing.update!(studio: nil)
    # #73: two values to read and no reading of the shop's entries is the
    # finding of the step variant_values.
    listing.variants.sole.update!(options: { "Style" => "Battle Damaged" })
    create(:product_variant, product: listing, position: 1, variant_key: "clean", options: { "Style" => "Clean" }, full_price: BigDecimal("609.00"))
    stub_openai_pipeline("product_copy" => openai_http(openai_answer(AiHelpers::SAMPLE_COPY.merge("paragraph" => "Too short."))))
    prepared = prepare(listing.reload).prepared

    10.times do
      ImportStep.where(prepared_product: prepared).order("random()").limit(4).each(&:touch)
      Imports::State.refresh!(prepared)
      expect(codes(prepared.review_reasons)).to eq(%w[variant_values_missing studio_missing sku_incomplete copy_length])
    end
  end

  describe "a product nothing stands in the way of" do
    let!(:result) { prepare(listing, random: fixed_random(3)) }
    let(:prepared) { result.prepared }

    it "is prepared completely" do
      expect(result).to have_attributes(ran: described_class::STEP_NAMES, locked: false, ai_stop: nil, supplier_refused: false)
      expect(step_states(prepared).values).to all(eq("succeeded"))
      expect(prepared).to have_attributes(state: "ready", eligibility: "eligible", review_reasons: [], exclusion_reasons: [])
      expect(prepared.prepared_at).to be_present
    end

    it "has the shop's names, title and SKU" do
      expect(prepared).to have_attributes(
        character: "Messmer", studio: "Dragon Studio", material: "Resin", theme: nil,
        title: "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio"
      )
      expect(prepared.franchise.name).to eq("Elden Ring")
      expect(prepared.variants.sole).to have_attributes(sku: "dragon-studio-messmer", edition: "Regular", scale: "1:6", status: "active")
    end

    it "has a price and a cost, with the rate they were calculated with" do
      expect(prepared.variants.sole).to have_attributes(
        supplier_price_usd: BigDecimal("609"), price_status: "calculated", price_eur: BigDecimal("1520"), price_surcharge_eur: 20,
        shipping_cost_eur: BigDecimal("250"), cost_per_item_eur: BigDecimal("840.52"), usd_per_eur: BigDecimal("1.0865"),
        exchange_rate_date: Date.current, exchange_rate_source: "ecb", pricing_rules_version: Pricing::Rules::VERSION
      )
    end

    it "has the reviewed images, the description and its translations" do
      expect(prepared.images.map(&:status)).to eq(%w[approved approved])
      expect(prepared.copy).to include("heading" => "Messmer the Impaler")
      expect(prepared.translations.keys).to contain_exactly("de", "fr")
    end

    it "records where each value comes from" do
      expect(prepared.field_origins).to include(
        "character" => "model", "studio" => "supplier", "title" => "derived", "copy" => "model", "translations" => "model", "franchise_id" => "derived"
      )
      expect(prepared.variants.sole.field_origins).to include("sku" => "derived", "price_eur" => "derived", "scale" => "supplier")
    end

    it "leaves the supplier data as the supplier stated it" do
      expect(listing.reload).to have_attributes(character: "Messmer the Impaler", franchise: "Elden Ring", original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue")
      expect(listing.variants.sole.full_price).to eq(BigDecimal("609"))
    end

    it "asks each kind of question once, and none about a franchise the shop already has" do
      expect(asked.tally).to eq("content_review" => 1, "product_analysis" => 1, "product_copy" => 1, "translation" => 1, "image_framing" => 1)
    end
  end

  describe "an unchanged product" do
    it "causes no work and no model cost on the next run" do
      prepared = prepare(listing).prepared
      requests = openai_requests.size

      result = nil
      expect { result = prepare(prepared) }.not_to change(AiRequest, :count)

      expect(result.ran).to be_empty
      expect(openai_requests.size).to eq(requests)
      expect(import_workspaces.opened.last.downloads).to be_empty
      expect(prepared.reload.state).to eq("ready")
    end

    it "is not repriced by a new exchange rate alone" do
      prepared = prepare(listing, random: fixed_random(0)).prepared
      price = prepared.variants.sole.price_eur
      store_rate("0.9000", date: Date.current + 1)

      expect(prepare(prepared).ran).to be_empty
      expect(prepared.variants.reload.sole).to have_attributes(price_eur: price, usd_per_eur: BigDecimal("1.0865"))
    end

    it "pays nothing for a step that is repeated with the same question" do
      prepared = prepare(listing).prepared
      requests = openai_requests.size
      paid = AiRequest.sum(:estimated_cost)

      result = prepare(prepared, force: %w[analysis copy])

      expect(result.ran).to eq(%w[analysis copy])
      expect(openai_requests.size).to eq(requests)
      expect(AiRequest.where(status: "cached").pluck(:purpose)).to contain_exactly("product_analysis", "product_copy")
      expect(AiRequest.sum(:estimated_cost)).to eq(paid)
    end
  end

  describe "a changed listing" do
    it "repeats only the steps that read what changed" do
      prepared = prepare(listing).prepared
      requests = openai_requests.size
      listing.variants.sole.update!(full_price: BigDecimal("649.00"))

      result = prepare(prepared)

      expect(result.ran).to eq(%w[variants pricing])
      expect(openai_requests.size).to eq(requests)
      expect(prepared.variants.reload.sole.supplier_price_usd).to eq(BigDecimal("649"))
    end

    it "has a new description written when the supplier's text changes" do
      prepared = prepare(listing).prepared
      listing.update!(description: "Now with a second head sculpt.")

      result = prepare(prepared)

      expect(result.ran).to include("analysis", "copy")
      expect(result.ran).not_to include("image_review", "pricing")
    end
  end

  describe "without model work" do
    it "does everything that needs no model and lets the rest wait" do
      result = prepare(listing, model: false)
      prepared = result.prepared

      expect(result).to have_attributes(ran: %w[eligibility variants pricing image_review variant_values version_lines], ai_stop: "ai_disabled")
      expect(step_states(prepared)).to eq(
        "eligibility" => "succeeded", "variants" => "succeeded", "pricing" => "succeeded", "image_review" => "blocked", "variant_values" => "succeeded",
        "version_lines" => "succeeded", "successor" => "blocked", "analysis" => "blocked", "franchise" => "blocked", "identity" => "blocked", "copy" => "blocked", "translation" => "blocked", "image_order" => "blocked"
      )
      expect(prepared.steps.index_by(&:name).transform_values(&:blocked_reason).compact).to eq(
        "image_review" => "ai_disabled", "successor" => "waiting_for_image_review", "analysis" => "waiting_for_image_review", "franchise" => "waiting_for_analysis",
        "identity" => "waiting_for_analysis", "copy" => "waiting_for_identity", "translation" => "waiting_for_copy", "image_order" => "waiting_for_image_review"
      )
      expect(prepared).to have_attributes(state: "waiting", eligibility: "undecided", prepared_at: nil)
      expect(prepared.variants.sole.price_status).to eq("calculated")
      expect(openai_requests).to be_empty
      expect(import_workspaces.opened.last.downloads).to be_empty
    end

    it "does not count waiting as an attempt" do
      prepared = prepare(listing, model: false).prepared
      3.times { prepare(prepared, model: false) }

      expect(prepared.steps.find_by(name: "image_review")).to have_attributes(status: "blocked", attempts: 0, error: nil)
    end

    it "takes the work up where it stopped once a model may be asked" do
      prepared = prepare(listing, model: false).prepared

      result = prepare(prepared)

      expect(result.ran).to eq(%w[image_review successor analysis franchise identity copy translation image_order])
      expect(prepared.reload.state).to eq("ready")
    end

    it "knows from the settings whether a model may be asked" do
      expect(described_class.ai_blocker).to eq("ai_disabled")
      with_env("IMPORT_AI_ENABLED" => "true") { expect(described_class.ai_blocker).to eq("ai_not_configured") }
      with_env("IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY) { expect(described_class.ai_blocker).to be_nil }
      with_env("OPENAI_API_KEY" => AiHelpers::TEST_API_KEY) { expect(described_class.ai_blocker).to eq("ai_disabled") }
    end
  end

  describe "a budget that is used up" do
    it "lets the model steps wait, without an attempt and without a request" do
      result = with_env("AI_DAILY_BUDGET_USD" => "0") { prepare(listing) }
      prepared = result.prepared

      expect(result.ai_stop).to eq("ai_budget")
      expect(prepared.steps.find_by(name: "image_review")).to have_attributes(status: "blocked", blocked_reason: "ai_budget", attempts: 0)
      expect(prepared.state).to eq("waiting")
      expect(openai_requests).to be_empty
      expect(prepared.variants.sole.price_status).to eq("calculated")
    end

    it "goes on when there is a budget again" do
      prepared = with_env("AI_DAILY_BUDGET_USD" => "0") { prepare(listing) }.prepared

      expect(prepare(prepared).prepared.state).to eq("ready")
    end

    it "stops model work for that product alone when its own budget is used up" do
      result = with_env("AI_MAX_COST_PER_PRODUCT_USD" => "0") { prepare(listing) }

      expect(result.ai_stop).to be_nil
      expect(result.prepared.steps.find_by(name: "image_review")).to have_attributes(status: "blocked", blocked_reason: "ai_product_budget", attempts: 0)
      expect(result.prepared.state).to eq("waiting")
      expect(openai_requests).to be_empty
    end

    it "keeps what was already paid for when the budget ends in the middle" do
      reservations = 0
      budget_back = false
      # The budget ends at the third reservation and stays used up for the rest of the run.
      allow_any_instance_of(Ai::Budget).to receive(:reserve!).and_wrap_original do |original, *arguments, **options|
        reservations += 1
        raise Ai::BudgetExceededError.new("The daily budget is used up.", limit: :daily) if reservations >= 3 && !budget_back

        original.call(*arguments, **options)
      end

      result = prepare(listing)
      prepared = result.prepared

      expect(result.ai_stop).to eq("ai_budget")
      expect(step_states(prepared)).to include(
        "image_review" => "succeeded", "analysis" => "succeeded", "identity" => "succeeded", "copy" => "blocked", "translation" => "blocked", "image_order" => "blocked"
      )
      expect(prepared.steps.find_by!(name: "image_order").blocked_reason).to eq("ai_budget")
      expect(asked).to eq(%w[content_review product_analysis])
      # The description is required: the product waits for it, not for the optional image order.
      expect(prepared.reload.state).to eq("waiting")

      budget_back = true
      prepare(prepared)

      expect(prepared.reload.state).to eq("ready")
      expect(asked).to eq(%w[content_review product_analysis product_copy translation image_framing])
    end
  end

  # The image order is the one optional step (owner, 2026-12-16, decision 4 of #80); every other step holds
  # readiness as before.
  describe "an optional step" do
    it "is the image order alone" do
      expect(described_class::OPTIONAL).to eq(%w[image_order])
      expect(described_class::STEPS.select(&:optional?)).to eq([ Imports::Steps::OrderImages ])
    end

    it "does not make a required step that failed count for less: the product is failed, not ready, while the image order succeeded" do
      stub_openai_pipeline("product_copy" => openai_http(openai_error(message: "The schema is invalid."), status: 400))

      prepared = prepare(listing).prepared.reload

      expect(step_states(prepared)).to include("copy" => "failed", "translation" => "blocked", "image_order" => "succeeded")
      expect(prepared).to have_attributes(state: "failed", eligibility: "undecided", prepared_at: nil)
      expect(Shopify::ProductPlan.plannable?(prepared)).to be(false)
      expect(described_class.new(prepared).due_step(required_only: true)).to eq("copy")
    end

    it "is due for a run, but not for a push" do
      prepared = prepare(listing).prepared
      prepared.steps.find_by!(name: "image_order").update!(status: "failed", attempts: 1)

      expect(described_class.new(prepared.reload).due_step).to eq("image_order")
      expect(described_class.new(prepared).due_step(required_only: true)).to be_nil
    end
  end

  describe "a step that fails" do
    let(:broken) { { "product_copy" => openai_http(openai_error(message: "The schema is invalid."), status: 400) } }

    it "is recorded, and does not undo the steps before it" do
      stub_openai_pipeline(broken)
      prepared = prepare(listing).prepared

      expect(step_states(prepared)).to include("identity" => "succeeded", "copy" => "failed", "translation" => "blocked")
      expect(prepared.steps.find_by(name: "copy")).to have_attributes(attempts: 1, error: include("class" => "Ai::ProviderError"))
      expect(prepared).to have_attributes(state: "failed", title: "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio")
    end

    it "is tried again on the next run, alone" do
      stub_openai_pipeline(broken)
      prepared = prepare(listing).prepared
      WebMock.reset!
      openai_requests.clear
      stub_openai_pipeline

      result = prepare(prepared)

      expect(result.ran).to eq(%w[copy translation])
      expect(asked).to eq(%w[product_copy translation])
      expect(prepared.reload.state).to eq("ready")
      expect(prepared.steps.find_by(name: "copy")).to have_attributes(status: "succeeded", attempts: 2, error: nil)
    end

    it "is given up after the allowed number of attempts for the same input" do
      stub_openai_pipeline(broken)
      prepared = prepare(listing).prepared
      2.times { prepare(prepared) }
      requests = openai_requests.size

      result = prepare(prepared)

      expect(result.ran).to be_empty
      expect(openai_requests.size).to eq(requests)
      expect(prepared.steps.find_by(name: "copy")).to have_attributes(status: "failed", attempts: 3)
      expect(prepared.reload.state).to eq("failed")
    end

    it "is tried again when a person asks for it" do
      stub_openai_pipeline(broken)
      prepared = prepare(listing).prepared
      2.times { prepare(prepared) }
      WebMock.reset!
      stub_openai_pipeline

      expect(prepare(prepared, force: %w[copy]).ran).to eq(%w[copy translation])
      expect(prepared.reload.state).to eq("ready")
    end

    it "is tried again when its input changes" do
      stub_openai_pipeline(broken)
      prepared = prepare(listing).prepared
      2.times { prepare(prepared) }
      listing.update!(description: "A new text from the supplier.")

      prepare(prepared)

      expect(prepared.steps.find_by(name: "copy")).to have_attributes(status: "failed", attempts: 1)
    end

    it "respects IMPORT_STEP_MAX_ATTEMPTS" do
      stub_openai_pipeline(broken)
      prepared = prepare(listing).prepared

      with_env("IMPORT_STEP_MAX_ATTEMPTS" => "1") { expect(prepare(prepared).ran).to be_empty }
    end

    it "leaves no half-written product behind when it fails in the middle of its writes" do
      allow(Imports::SkuAssignment).to receive(:call).and_raise(ActiveRecord::StatementInvalid, "connection lost")
      prepared = prepare(listing).prepared

      expect(prepared.steps.find_by(name: "identity")).to have_attributes(status: "failed", error: include("class" => "ActiveRecord::StatementInvalid"))
      expect(prepared.reload).to have_attributes(title: nil, state: "failed")
      expect(prepared.variants.sole.sku).to be_nil
    end
  end

  describe "an interrupted run" do
    it "is completed by the next one without repeating what was done" do
      calls = 0
      allow(Imports::Steps::FindFranchise).to receive(:new).and_wrap_original do |original, *arguments|
        calls += 1
        raise Interrupt if calls == 1

        original.call(*arguments)
      end

      expect { prepare(listing) }.to raise_error(Interrupt)
      prepared = PreparedProduct.sole
      expect(step_states(prepared)).to include("analysis" => "succeeded")
      requests = openai_requests.size

      result = prepare(prepared)

      expect(result.ran).to eq(%w[franchise identity copy translation image_order])
      expect(asked.drop(requests)).to eq(%w[product_copy translation image_framing])
      expect(prepared.reload.state).to eq("ready")
    end

    it "runs a step again that was left as running" do
      prepared = prepare(listing).prepared
      prepared.steps.find_by(name: "copy").update!(status: "running", finished_at: nil)

      expect(prepare(prepared).ran).to eq(%w[copy])
      expect(prepared.reload.state).to eq("ready")
    end
  end

  describe "what a run would do" do
    def due(prepared, ai_blocker: nil) = described_class.new(prepared.reload, ai_blocker: ai_blocker).due_step

    it "is said without doing it: the first step a run would execute, or nothing" do
      taken_in = Imports::Intake.call(listing)
      expect(due(taken_in)).to eq("eligibility")
      expect(taken_in.steps).to be_empty

      prepared = prepare(taken_in).prepared
      requests = openai_requests.size
      expect(due(prepared)).to be_nil

      listing.variants.sole.update!(stock_quantity: 3, availability: "in_stock")
      expect(due(prepared)).to be_nil
      listing.update!(availability: "in_stock")
      expect(due(prepared)).to eq("identity")
      listing.variants.sole.update!(full_price: BigDecimal("629.00"))
      expect(due(prepared)).to eq("variants")
      expect(openai_requests.size).to eq(requests)
    end

    it "is nothing for steps that would only wait again: no model may be asked, the product's own budget, the last attempt" do
      prepared = prepare(listing, model: false).prepared
      expect(due(prepared, ai_blocker: "ai_disabled")).to be_nil
      expect(due(prepared, ai_blocker: "ai_budget")).to be_nil
      expect(due(prepared)).to eq("image_review")

      prepared.steps.find_by!(name: "image_review").update!(blocked_reason: described_class::PRODUCT_BUDGET)
      expect(due(prepared)).to be_nil

      prepared.steps.find_by!(name: "image_review").update!(status: "failed", blocked_reason: nil, attempts: FeedSettings.import_step_max_attempts)
      expect(due(prepared)).to be_nil
      prepared.steps.find_by!(name: "image_review").update!(attempts: 1)
      expect(due(prepared)).to eq("image_review")
    end

    it "is nothing for a product a person holds" do
      prepared = Imports::Intake.call(listing)
      prepared.update!(hold: "paused")

      expect(due(prepared)).to be_nil
    end
  end

  describe "an exclusion" do
    it "ends the preparation before anything is downloaded or asked" do
      listing.update!(original_title: "Elden Ring Messmer Action Figure")

      result = prepare(listing)
      prepared = result.prepared

      expect(result.ran).to eq(%w[eligibility])
      expect(step_states(prepared)).to eq(described_class::STEP_NAMES.index_with { |name| name == "eligibility" ? "succeeded" : "skipped" })
      expect(prepared.steps.select(&:skipped?).map(&:result).uniq).to eq([ {} ])
      expect(prepared).to have_attributes(state: "excluded", eligibility: "excluded")
      expect(codes(prepared.exclusion_reasons)).to eq(%w[action_figure])
      expect(openai_requests).to be_empty
      expect(prepared.variants).to be_empty
    end

    it "is taken back when its reason goes away" do
      listing.update!(original_title: "Elden Ring Messmer Action Figure")
      prepared = prepare(listing).prepared
      listing.update!(original_title: "Elden Ring Messmer Statue")

      expect(prepare(prepared).prepared).to have_attributes(state: "ready", exclusion_reasons: [])
    end

    it "excludes a product the supplier no longer lists" do
      prepared = prepare(listing).prepared
      listing.update!(delisted_at: Time.current)

      prepare(prepared)

      expect(prepared.reload.state).to eq("excluded")
      expect(codes(prepared.exclusion_reasons)).to eq(%w[supplier_delisted])
    end
  end

  describe "the supplier's listing" do
    it "is needed: without it nothing runs and a person has to look" do
      prepared = prepare(listing).prepared
      listing.destroy!

      result = prepare(prepared)

      expect(result.ran).to be_empty
      expect(prepared.reload.state).to eq("review")
      expect(codes(prepared.review_reasons)).to eq(%w[supplier_listing_gone])
      expect(prepared.title).to eq("Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio")
    end
  end

  describe "when the image host refuses access" do
    let(:refusing) { workspaces_with(failures: ProductImage.pluck(:id).index_with { Http::BlockedError.new("cdn answered HTTP 403", status: 403) }) }

    before { listing }

    it "stops, reports it and does not try again by itself" do
      result = prepare(listing, workspaces: refusing)
      prepared = result.prepared

      expect(result).to have_attributes(supplier_refused: true, ran: %w[eligibility variants pricing image_review])
      expect(prepared.steps.find_by(name: "image_review")).to have_attributes(status: "failed", attempts: 3, error: include("class" => "Http::BlockedError"))
      expect(prepared.state).to eq("failed")
      expect(openai_requests).to be_empty

      # The run ended at the refusal, before the edition of the variant was
      # proposed: that step and the lines of the letters, which need no model
      # and no image, run once.
      expect(prepare(prepared, workspaces: refusing).ran).to eq(%w[variant_values version_lines])
      expect(prepare(prepared, workspaces: refusing).ran).to be_empty
    end
  end

  describe "two runs at the same time" do
    def other_session
      config = ActiveRecord::Base.connection_db_config.configuration_hash
      connection = PG.connect({ dbname: config[:database], host: config[:host], port: config[:port], user: config[:username], password: config[:password] }.compact)
      yield connection
    ensure
      connection&.close
    end

    it "never prepare the same product side by side" do
      prepared = Imports::Intake.call(listing)

      other_session do |connection|
        connection.exec("SELECT pg_advisory_lock(#{Imports::Lock::NAMESPACE}, #{prepared.id})")
        result = prepare(prepared)

        expect(result).to have_attributes(locked: true, ran: [])
        expect(prepared.steps).to be_empty
        expect(openai_requests).to be_empty
      end

      expect(prepare(prepared)).to have_attributes(locked: false)
      expect(prepared.reload.state).to eq("ready")
    end

    it "do not hinder each other on different products" do
      other = Imports::Intake.call(supplier_listing(supplier: supplier))
      prepared = Imports::Intake.call(listing)

      other_session do |connection|
        connection.exec("SELECT pg_advisory_lock(#{Imports::Lock::NAMESPACE}, #{other.id})")

        expect(prepare(prepared).locked).to be(false)
      end
    end

    it "release the lock when a run raises" do
      prepared = Imports::Intake.call(listing)
      allow(Imports::State).to receive(:refresh!).and_raise("boom")

      expect { prepare(prepared) }.to raise_error("boom")
      other_session do |connection|
        expect(connection.exec("SELECT pg_try_advisory_lock(#{Imports::Lock::NAMESPACE}, #{prepared.id})").getvalue(0, 0)).to eq("t")
      end
    end
  end

  # #71: at the end of a run, after the state, a successor proposal the
  # product is the new listing of lapses where it no longer stands.
  describe "the successor proposals at the end of a run" do
    let(:prepared) { prepare(listing).prepared }

    def product_of_the_shop
      shop = create(:prepared_product)
      shop.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{70_000 + shop.id}", origin: "created", linked_by: "owner@example.com")
      shop
    end

    it "lapse where the product is the new side, and only there" do
      as_new = SuccessorCandidate.create!(prepared_product: product_of_the_shop, successor: prepared)
      as_old = SuccessorCandidate.create!(prepared_product: prepared, successor: create(:prepared_product))
      # A pause that did not go through a decision, as before #71.
      prepared.update!(hold: "paused")
      step = prepared.steps.find_or_initialize_by(name: "successor")
      step.update!(status: "succeeded", input_fingerprint: "abc", result: { "stop" => [ { "code" => "successor_undecided", "detail" => "…" } ] })

      described_class.new(prepared, run_key: "prepare-1").run

      expect(as_new.reload).to have_attributes(status: "lapsed", lapse_reason: "listing_paused")
      expect(as_old.reload).to have_attributes(status: "open", lapse_reason: nil)
      # Released later, the new listing runs the step again instead of keeping a stop nobody can end.
      expect(step.reload.input_fingerprint).to be_nil
      expect(prepared.decisions.sole.details).to include("reason" => "listing_paused", "cause" => "preparation", "run" => "prepare-1")
    end

    it "are left alone while another process holds the product, and by due_step" do
      row = SuccessorCandidate.create!(prepared_product: product_of_the_shop, successor: prepared)
      prepared.update!(hold: "paused")

      expect(described_class.new(prepared.reload).due_step).to be_nil
      config = ActiveRecord::Base.connection_db_config.configuration_hash
      other = PG.connect({ dbname: config[:database], host: config[:host], port: config[:port], user: config[:username], password: config[:password] }.compact)
      other.exec("SELECT pg_advisory_lock(#{Imports::Lock::NAMESPACE}, #{prepared.id})")
      expect(described_class.new(prepared).run.locked).to be(true)

      expect([ row.reload.status, ImportDecision.count ]).to eq([ "open", 0 ])
    ensure
      other&.close
    end
  end
end
