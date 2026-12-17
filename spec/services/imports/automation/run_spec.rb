require "rails_helper"

# The scheduled run of the import: the owner's stage, one run at a time, the
# time box, the record, and the preparation it does by itself.
RSpec.describe Imports::Automation::Run do
  let(:supplier) { create(:fnc_supplier) }
  # The start of 2026-12-10 in the business time zone (Europe/Berlin).
  let(:midnight) { Time.utc(2026, 12, 9, 23) }
  let(:released) { { "IMPORT_AUTOMATION" => "dry_run", "IMPORT_AUTOMATION_SINCE" => "2026-12-10" } }
  let(:model) { { "IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY } }
  let(:logged) { [] }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
    allow(EventLog).to receive(:write).and_wrap_original do |original, level, event, context|
      logged << [ level, event, context ]
      original.call(level, event, context)
    end
  end

  # A listing the feed first saw on 2026-12-10, number hours after midnight.
  def listing(number, **attributes)
    supplier_listing(
      supplier: supplier, original_title: "Elden Ring Statue #{number}", franchise: "Elden Ring", studio: "Studio #{number}",
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", first_seen_at: midnight + number.hours, **attributes
    )
  end

  def automate(env = {}, **options) = with_env(released.merge(env)) { described_class.new(workspaces: import_workspaces, **options).call }
  def events(name) = logged.select { |_level, event, _context| event == name }
  def other_session
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    connection = PG.connect({ dbname: config[:database], host: config[:host], port: config[:port], user: config[:username], password: config[:password] }.compact)
    yield connection
  ensure
    connection&.close
  end

  describe "the stage" do
    it "is off unless the owner released one: then the run does nothing and records nothing" do
      listing(1)

      result = with_env(model.merge("IMPORT_AUTOMATION_SINCE" => "2026-12-10")) { described_class.new(workspaces: import_workspaces).call }

      expect(result).to have_attributes(stage: "off", unknown: nil, run: nil)
      expect([ ImportRun.count, PreparedProduct.count ]).to eq([ 0, 0 ])
      expect(openai_requests).to be_empty
      expect(a_request(:any, //)).not_to have_been_made
      expect(events("import.automation_off")).to eq([ [ :info, "import.automation_off", {} ] ])
    end

    it "counts a value that is not a stage of this version as off, the stages of the next tickets included, and says which" do
      listing(1)

      %w[publish draft yes].each do |value|
        result = automate(model.merge("IMPORT_AUTOMATION" => value))

        expect(result).to have_attributes(stage: "off", unknown: value, run: nil)
        expect(events("import.automation_off").last).to eq([ :warn, "import.automation_off", { setting: value, stages: %w[off dry_run drafts activate] } ])
      end
      expect([ ImportRun.count, PreparedProduct.count ]).to eq([ 0, 0 ])
      expect(openai_requests).to be_empty
    end
  end

  describe "a run" do
    it "prepares the new listings, asks a model only under the switch and the budgets, and records what it did" do
      listing(1)
      listing(2)

      run = automate(model).run

      expect(run).to have_attributes(stage: "dry_run", status: "done", trigger: "cli", since: Date.new(2026, 12, 10), batch_limit: 10, ai_stop: nil)
      # Without the shop's credentials there is no dry run: the two ready products wait for one.
      expect(run.counts).to eq(ImportRun::COUNTS.index_with(0).merge("listings_new" => 2, "steps_run" => 24, "ai_requests" => openai_requests.size, "dry_runs_waiting" => 2))
      expect(run).to have_attributes(shop_stop: "shop_not_configured")
      expect(run.notes).to eq([ { "code" => "shop_not_configured", "detail" => "No dry run was made: Shopify is not configured (SHOPIFY_SHOP_DOMAIN and the app's credentials). The ready products wait for one." } ])
      expect(openai_requests.size).to be >= 7
      expect(run.ai_cost_usd).to be_a(BigDecimal).and(be_positive)
      expect(run.ai_cost_usd).to eq(AiRequest.committed_cost)
      expect(AiRequest.distinct.pluck(:run_key)).to eq([ "automation-#{run.id}" ])
      expect(PreparedProduct.pluck(:state)).to eq(%w[ready ready])
      expect(run.finished_at).to be >= run.started_at
      expect(run).to be_readonly
      expect(events("import.automation_finished").sole.last).to include(run: run.id, status: "done", listings_new: 2, ai_requests: openai_requests.size)
    end

    it "costs no model call when nothing is new and nothing changed" do
      listing(1)
      automate(model)
      requests = openai_requests.size

      run = automate(model).run

      expect(run.counts).to include("listings_new" => 0, "products_again" => 0, "steps_run" => 0, "ai_requests" => 0)
      expect(run.ai_cost_usd).to eq(0)
      expect(openai_requests.size).to eq(requests)
    end

    it "costs no model call for a listing that changed only in quantity, availability or price" do
      product = listing(1)
      automate(model)
      requests = openai_requests.size

      product.variants.sole.update!(stock_quantity: 4, availability: "in_stock")
      product.update!(stock_quantity: 4)
      quantity = automate(model).run
      product.update!(availability: "in_stock")
      availability = automate(model).run
      product.variants.sole.update!(full_price: BigDecimal("629.00"))
      price = automate(model).run

      expect([ quantity, availability, price ].map { |run| run.number(:products_again) }).to eq([ 0, 1, 1 ])
      expect([ quantity, availability, price ].map { |run| run.number(:steps_run) }).to eq([ 0, 1, 2 ])
      expect([ quantity, availability, price ].map { |run| run.number(:ai_requests) }).to eq([ 0, 0, 0 ])
      expect(openai_requests.size).to eq(requests)
      expect(PreparedVariant.sole.supplier_price_usd).to eq(BigDecimal("629.00"))
    end

    it "takes at most the limit; what did not fit waits for the next run" do
      first, second, third = listing(1), listing(2), listing(3)

      run = automate(model.merge("IMPORT_AUTOMATION_LIMIT" => "2")).run
      expect(run.counts).to include("listings_new" => 2, "listings_waiting" => 1)
      expect(PreparedProduct.joins(:sources).pluck("prepared_product_sources.product_id")).to contain_exactly(third.id, second.id)

      run = automate(model.merge("IMPORT_AUTOMATION_LIMIT" => "2")).run
      expect(run.counts).to include("listings_new" => 1, "listings_waiting" => 0)
      expect(PreparedProduct.joins(:sources).pluck("prepared_product_sources.product_id")).to include(first.id)
    end

    it "takes no listing the feed saw before the start date, and none without a start date: it says so and takes up what is due" do
      listing(1, first_seen_at: midnight - 1.minute)
      taken_in = Imports::Intake.call(listing(2))
      listing(3)

      run = automate(model.merge("IMPORT_AUTOMATION_SINCE" => "")).run

      expect(run).to have_attributes(status: "done", since: nil)
      expect(run.counts).to include("listings_new" => 0, "listings_waiting" => 0, "products_again" => 1)
      expect(run.notes.map { |note| note["code"] }).to eq(%w[no_start_date shop_not_configured])
      expect(taken_in.reload.state).to eq("ready")
      expect(PreparedProduct.count).to eq(1)

      run = automate(model).run
      expect(run.counts).to include("listings_new" => 1)
      expect(PreparedProduct.count).to eq(2)
    end

    it "leaves a product a person queued a run for to that run" do
      prepared = Imports::Intake.call(listing(1, first_seen_at: midnight - 1.day))
      prepared.update!(run_requested_at: 1.minute.ago)

      run = automate(model).run

      expect(run.counts).to include("products_again" => 0, "products_left" => 1)
      expect(prepared.steps).to be_empty
    end
  end

  describe "model work" do
    it "is not asked for while it is off: the run prepares what needs no model, says why, and does not take those products up again for nothing" do
      listing(1)

      run = automate.run

      expect(run).to have_attributes(status: "done", ai_stop: "ai_disabled")
      expect(run.notes).to include({ "code" => "ai_disabled", "detail" => "No model was asked: model work is switched off (IMPORT_AI_ENABLED). The steps that need a model wait for a later run." })
      expect(PreparedVariant.sole.price_status).to eq("calculated")
      expect(PreparedProduct.sole.state).to eq("waiting")
      expect(openai_requests).to be_empty

      expect(automate.run.counts).to include("products_again" => 0, "steps_run" => 0)
      expect(automate(model).run.counts).to include("products_again" => 1)
      expect(PreparedProduct.sole.state).to eq("ready")
    end

    it "is not asked for when a budget is used up before the run" do
      listing(1)

      run = automate(model.merge("AI_DAILY_BUDGET_USD" => "0")).run

      expect(run).to have_attributes(status: "done", ai_stop: "ai_budget", ai_cost_usd: 0)
      expect(run.notes.map { |note| note["detail"] }).to include(a_string_starting_with("No model was asked: a model budget is used up"))
      expect(openai_requests).to be_empty
      expect(PreparedVariant.sole.price_status).to eq("calculated")
    end

    it "stops when a budget is used up during the run, and the rest is prepared without it" do
      listing(1)
      listing(2)
      reservations = 0
      allow_any_instance_of(Ai::Budget).to receive(:reserve!).and_wrap_original do |original, *arguments, **options|
        reservations += 1
        raise Ai::BudgetExceededError.new("The daily budget is used up.", limit: :daily) if reservations > 1

        original.call(*arguments, **options)
      end

      run = automate(model).run

      expect(run).to have_attributes(status: "done", ai_stop: "ai_budget")
      expect(run.notes.map { |note| note["detail"] }).to include(a_string_starting_with("Model work stopped during the run: a model budget is used up"))
      expect(run.counts).to include("listings_new" => 2, "ai_requests" => 1)
      expect(asked).to eq(%w[content_review])
      expect(PreparedVariant.pluck(:price_status)).to eq(%w[calculated calculated])
    end
  end

  # #76: an owner may change the stage or the model work on the settings
  # page while a run works; the run reads them again before each product.
  describe "settings saved while it works" do
    # Saves a setting the way the settings page does, after the first product was prepared.
    def after_first_product(key, value)
      prepared = 0
      allow(Imports::Runner).to receive(:new).and_wrap_original do |original, **arguments|
        original.call(**arguments).tap do |runner|
          allow(runner).to receive(:call).and_wrap_original do |call|
            call.call.tap { confirmed_save(key, value, owner: create_owner) if (prepared += 1) == 1 }
          end
        end
      end
    end

    it "ends the run before the next product where the stage was switched off: nothing further is prepared, and no dry run made" do
      listing(1)
      listing(2)
      listing(3)
      after_first_product("IMPORT_AUTOMATION", "off")

      run = automate(model.merge("SHOPIFY_SHOP_DOMAIN" => "test-shop.myshopify.com")).run

      expect(run).to have_attributes(stage: "dry_run", status: "done", shop_stop: nil)
      expect(run.counts).to include("listings_new" => 1, "listings_waiting" => 2, "dry_runs_waiting" => 0)
      expect(run.notes).to include({ "code" => "stage_off", "detail" => Imports::Automation::STAGE_OFF })
      expect(PreparedProduct.count).to eq(1)
      expect(ShopPush.count).to eq(0)
      expect(a_request(:any, /myshopify/)).not_to have_been_made
    end

    it "asks no model from the next product on where model work was switched off" do
      listing(1)
      listing(2)
      after_first_product("IMPORT_AI_ENABLED", "false")

      run = automate(model).run

      expect(run).to have_attributes(status: "done", ai_stop: "ai_disabled")
      expect(run.notes.map { |note| note["detail"] }).to include(a_string_starting_with("Model work stopped during the run: model work is switched off"))
      expect(run.counts).to include("listings_new" => 2)
      expect(PreparedProduct.order(:id).map(&:state)).to eq(%w[ready waiting])
    end
  end

  describe "one run at a time" do
    it "records a run that finds another one working as skipped; it does nothing" do
      listing(1)

      other_session do |connection|
        connection.exec("SELECT pg_advisory_lock(#{Imports::Automation::Lock::NAMESPACE}, #{Imports::Automation::Lock::KEY})")
        run = automate(model).run

        expect(run).to have_attributes(status: "skipped", counts: {}, notes: [ { "code" => "locked", "detail" => "Another scheduled run was working; this one did nothing." } ])
        expect(run.finished_at).to eq(run.started_at)
        expect(PreparedProduct.count).to eq(0)
        expect(openai_requests).to be_empty
      end

      expect(automate(model).run).to have_attributes(status: "done", counts: a_hash_including("listings_new" => 1))
      expect(events("import.automation_skipped").size).to eq(1)
    end

    it "is taken up where an interrupted one stopped; the interrupted run is closed as such" do
      listing(1)
      listing(2)
      calls = 0
      allow(Imports::Steps::FindFranchise).to receive(:new).and_wrap_original do |original, *arguments|
        calls += 1
        raise Interrupt if calls == 1

        original.call(*arguments)
      end

      expect { automate(model) }.to raise_error(Interrupt)
      interrupted = ImportRun.sole
      expect(interrupted).to have_attributes(status: "interrupted", notes: [ a_hash_including("code" => "interrupted") ])
      expect(interrupted.finished_at).to be_present
      expect(PreparedProduct.sole.steps.find_by(name: "franchise")).to be_nil.or(have_attributes(status: "pending"))
      requests = openai_requests.size

      run = automate(model).run

      expect(run).to have_attributes(status: "done", counts: a_hash_including("listings_new" => 1, "products_again" => 1))
      expect(PreparedProduct.pluck(:state)).to eq(%w[ready ready])
      # The interrupted product's review and analysis were done and are not asked again: these are the other product's.
      expect(asked.drop(requests).tally).to include("content_review" => 1, "product_analysis" => 1, "product_copy" => 2)
    end

    it "closes a run whose process died before it could say so" do
      died = ImportRun.create!(stage: "dry_run", status: "running", trigger: "scheduler", started_at: 2.hours.ago, batch_limit: 10)
      died.update_columns(updated_at: 90.minutes.ago)

      run = automate.run

      expect(died.reload).to have_attributes(status: "interrupted", finished_at: be_within(1.second).of(90.minutes.ago))
      expect(died.notes.sole).to include("code" => "interrupted")
      expect(run.status).to eq("done")
    end
  end

  describe "its end" do
    it "comes at the time box: what was not reached waits for the next run" do
      listing(1)
      listing(2)
      listing(3)
      ticks = [ 0, 10, 4000 ]
      clock = -> { ticks.size > 1 ? ticks.shift : ticks.first }

      run = automate(model, clock: clock).run

      expect(run).to have_attributes(status: "time_box")
      expect(run.counts).to include("listings_new" => 1, "listings_waiting" => 2)
      expect(run.notes.map { |note| note["code"] }).to include("time_box")
      expect(PreparedProduct.count).to eq(1)
    end

    it "is blocked when the supplier's host refuses access, and nothing more is asked of it" do
      listing(1)
      listing(2)
      refusing = workspaces_with(failures: ProductImage.pluck(:id).index_with { Http::BlockedError.new("cdn answered HTTP 403", status: 403) })

      run = with_env(released.merge(model)) { described_class.new(workspaces: refusing).call.run }

      expect(run).to have_attributes(status: "blocked")
      expect(run.notes.map { |note| note["code"] }).to include("supplier_refused")
      expect(PreparedProduct.count).to eq(1)
      expect(events("import.automation_finished").sole.first).to eq(:warn)
    end

    it "is failed when something it did not expect breaks; it says what, and not more" do
      allow(Imports::Automation::Selection).to receive(:new).and_raise(ActiveRecord::StatementInvalid, "PG::Error: something with secrets")

      run = automate(model).run

      expect(run).to have_attributes(status: "failed", notes: [ { "code" => "error", "detail" => "The run broke off: ActiveRecord::StatementInvalid." } ])
      expect(events("import.automation_failed").sole.last).to include(error: "ActiveRecord::StatementInvalid")
    end
  end
end
