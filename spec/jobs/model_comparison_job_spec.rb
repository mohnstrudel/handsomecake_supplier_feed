require "rails_helper"

# The run a person started (#165; docs/AI.md, "The statue comparison"): slices
# that hand on to each other, one at a time, that survive a restart, end at
# the ceiling, a budget, a refusal and a person's stop, and write their own
# tables alone. Titles and pictures are made up; the model is a stand-in.
RSpec.describe ModelComparisonJob do
  include SettingsHelpers

  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:supplier) { create(:fnc_supplier) }
  let(:now) { Time.utc(2026, 12, 29, 10) }
  let(:walk) { catalogue_walks(supplier).last }
  let(:run) { ModelComparisonRun.request!(by: "owner@example.com", questions: 3) }
  let(:answer) { ->(_body) { openai_http(openai_answer(AiHelpers::SAMPLE_COMPARISON)) } }

  around do |example|
    travel_to(now) { with_env("OPENAI_API_KEY" => AiHelpers::TEST_API_KEY, "IMPORT_AI_ENABLED" => "true", **PictureHelpers::SHOP_ENV) { example.run } }
  end

  before do
    seed_ai_prices
    walk
    names = %w[Mira Tavi Orrin]
    store_inventory(names.each.with_index(1).map { |name, id| inventory_row(id, title: "Made-up Saga - #{name} | 1:6 Resin Statue | by Nimbus Studio", vendor: "Nimbus Studio", level: [ id == 3 ? 5 : 0, 5, 0 ]) }, at: 7.days.ago)
    names.each.with_index(1) do |name, id|
      card = catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 Harbour #{name}", id: 100 + id, walk: walk, thumbnail_url: card_picture_url(100 + id))
      card_picture(card, seed: 100 + id)
      shop_picture(id, 1, seed: id)
      stub_picture(shop_picture_url("#{id}-1"), seed: id)
      stub_picture(card_picture_url(100 + id), seed: 100 + id)
    end
    stub_openai_with { |body| openai_schema(body) == "content_review" ? openai_approve_all(body) : answer.call(body) }
  end

  def slice(number = 0) = described_class.perform_now(run.id, number)
  def queued = enqueued_jobs.map { |job| [ job["arguments"].last, job[:at] && (Time.zone.at(job[:at]) - Time.current).round ] }
  def asked = ModelComparison.order(:id).pluck(:external_id).map(&:to_i)
  def comparison = Admin::InventoryList.new({}).comparison
  def comparing(&) = allow(self).to(receive(:answer).and_return(->(body) { yield(body) || openai_http(openai_answer(AiHelpers::SAMPLE_COMPARISON)) }))

  it "asks about every product that needs clarification, those with units on offer first, and the classes follow" do
    expect(comparison.counts).to include("not_clear" => 3)
    slice
    expect(asked).to eq([ 103, 101, 102 ])
    expect(run.reload).to have_attributes(state: "complete", slices: 1, ended: nil)
    expect(comparison.verdicts.values.map(&:reason)).to all(eq("same_statue"))
  end

  it "writes its own tables, the costs and the reviews, and nothing else" do
    run
    everything = lambda do
      ApplicationRecord.connection.tables.without("model_comparisons", "model_comparison_runs", "ai_requests", "ai_results", "image_reviews", "http_throttles").sort
                       .to_h { |table| [ table, ApplicationRecord.connection.select_all("SELECT * FROM #{table} ORDER BY 1").to_a ] }
    end
    before = everything.call
    slice
    expect(run.reload).to be_complete
    expect(everything.call).to eq(before)
  end

  it "ends its slice after some minutes and hands on to the next, behind every other job, which asks nothing twice" do
    comparing { travel(2.minutes) && nil }
    slice
    expect(asked).to eq([ 103, 101 ])
    expect(run.reload).to have_attributes(state: "asking", slices: 1)
    expect(queued.map(&:first)).to eq([ 1, 1 ])
    expect(enqueued_jobs.map { |job| job["priority"] }).to all(eq(50))

    slice(1)
    expect(asked).to eq([ 103, 101, 102 ])
    expect(run.reload).to be_complete
    expect { slice(1) }.not_to change(ModelComparison, :count)
  end

  it "queues the slice that goes on after a restart before it works, and does not take up for ever what ends the process" do
    comparing { |body| openai_text(body).include?("Orrin") ? raise(PictureHelpers::Killed) : nil }
    expect { slice }.to raise_error(PictureHelpers::Killed)
    expect(queued).to eq([ [ 1, 300 ] ])
    expect { slice(1) }.to raise_error(PictureHelpers::Killed)
    slice(2)
    expect(run.reload).to be_complete
    expect(asked).to eq([ 101, 102 ])
  end

  it "never works twice at once" do
    allow(described_class::Lock).to receive(:hold).and_yield(false)
    slice
    expect(queued).to eq([ [ 0, 60 ] ])
    expect(run.reload.slices).to eq(0)
    expect(openai_requests).to be_empty
  end

  it "has a lock of its own, in the database" do
    expect(described_class::Lock::NAMESPACE).not_to eq(ShopPicturesJob::Lock::NAMESPACE)
    other = PG.connect(dbname: ShopPicture.connection.current_database, **ShopPicture.connection_db_config.configuration_hash.slice(:host, :port, :password), **{ user: ShopPicture.connection_db_config.configuration_hash[:username] }.compact)
    other.exec("SELECT pg_advisory_lock(#{described_class::Lock::NAMESPACE}, 1)")
    expect(described_class::Lock.hold { |held| held }).to be(false)
  ensure
    other&.close
  end

  describe "ends before every question was asked, and keeps what was answered" do
    def ended(why, asked: self.asked)
      slice
      expect(run.reload).to have_attributes(state: "ended", ended: a_string_including(why))
      expect(ModelComparison.count).to eq(asked.is_a?(Integer) ? asked : asked.size)
      expect { slice(1) }.not_to(change { [ ModelComparison.count, openai_requests.size, enqueued_jobs.size ] })
    end

    it "at the ceiling of all runs together, and none starts after that" do
      # The first question of this run costs almost all of it.
      comparing { openai_http(openai_answer(AiHelpers::SAMPLE_COMPARISON, usage: openai_usage(input: 2_995_000, output: 1))) }
      with_env("AI_DAILY_BUDGET_USD" => "100") { ended("The USD 3 for all runs together are used up", asked: 1) }
      expect(ModelComparisonRun.spent).to be <= ModelComparisonRun::CEILING
      again = ModelComparisonRun.request!(by: "owner@example.com", questions: 2)
      expect { with_env("AI_DAILY_BUDGET_USD" => "100") { described_class.perform_now(again.id) } }.not_to(change { openai_requests.size })
      expect(a_request(:get, shop_picture_url("1-1"))).to have_been_made.once
      expect(again.reload.ended).to eq(described_class::CEILING)
    end

    it "at the budget of the day or the month" do
      with_env("AI_DAILY_BUDGET_USD" => "0.001") { ended("day's budget", asked: 0) }
      run.class.delete_all
      again = ModelComparisonRun.request!(by: "owner@example.com", questions: 3)
      with_env("AI_MONTHLY_BUDGET_USD" => "0.001") { described_class.perform_now(again.id) }
      expect(again.reload.ended).to include("month's budget")
    end

    it "where a person stops it" do
      comparing { run.stop!(by: "anna@example.com") && nil }
      slice
      expect(run.reload).to have_attributes(state: "ended", stopped_by: "anna@example.com", ended: ModelComparisonRun::STOPPED)
      expect(asked).to be_empty
      expect(openai_requests.size).to eq(2)
      slice(1)
      expect(openai_requests.size).to eq(2)
    end

    it "where model work is off, or is switched off meanwhile" do
      ENV.delete("IMPORT_AI_ENABLED")
      ended("IMPORT_AI_ENABLED", asked: 0)
      expect(a_request(:any, //)).not_to have_been_made

      ENV["IMPORT_AI_ENABLED"] = "true"
      again = ModelComparisonRun.request!(by: "owner@example.com", questions: 3)
      comparing { ENV.delete("IMPORT_AI_ENABLED") && nil }
      described_class.perform_now(again.id)
      expect(again.reload.ended).to include("IMPORT_AI_ENABLED")
      expect(asked).to eq([ 103 ])
    end

    it "without a key, and where the model's API refuses it" do
      with_env("OPENAI_API_KEY" => "") { ended("OPENAI_API_KEY", asked: 0) }
      again = ModelComparisonRun.request!(by: "owner@example.com", questions: 3)
      ENV["OPENAI_API_KEY"] = AiHelpers::TEST_API_KEY
      comparing { openai_http(openai_error(code: "invalid_api_key"), status: 401) }
      described_class.perform_now(again.id)
      expect(again.reload.ended).to include("AuthenticationError")
      expect(openai_requests.count { |body| openai_schema(body) == "listing_comparison" }).to eq(1)
    end

    it "where the supplier's picture server refuses, which holds the hourly portion back as well" do
      stub_request(:get, card_picture_url(103)).to_return(status: 403)
      ended("HTTP 403", asked: 0)
      expect(Synchronization::CardPictures.refused_until(supplier)).to eq(now + 1.day)
      expect(Shopify::ListingReading.held_back(supplier)).to be_present

      again = ModelComparisonRun.request!(by: "owner@example.com", questions: 3)
      described_class.perform_now(again.id)
      expect(again.reload.ended).to include("The supplier refused a request")
      expect(a_request(:get, /bigcommerce/)).to have_been_made.once
    end

    it "where the shop's picture server refuses, which says nothing about the supplier" do
      stub_request(:get, shop_picture_url("3-1")).to_return(status: 429)
      ended("HTTP 429", asked: 0)
      expect(supplier.sync_runs).to be_empty
    end

    it "where nobody answers again and again" do
      stub_const("#{described_class}::FAILED_IN_A_ROW", 2)
      comparing { openai_http(openai_error, status: 503) }
      ended("in a row could not be asked about", asked: 0)
      expect(openai_requests.count { |body| openai_schema(body) == "listing_comparison" }).to eq(2)
    end
  end

  it "asks about a product that got no answer once more, and is done after that" do
    failing = true
    comparing { |body| openai_http(openai_error, status: 503) if failing && openai_text(body).include?("Orrin") }
    slice
    expect(asked).to eq([ 101, 102 ])
    expect(run.reload).to be_asking
    failing = false
    slice(1)
    expect(asked).to eq([ 101, 102, 103 ])
    expect(run.reload).to be_complete
  end

  it "closes with the error of the application, and passes it on" do
    allow(OlderProducts::ModelQuestions).to receive(:new).and_raise("Broken")
    expect { slice }.to raise_error("Broken")
    expect(run.reload).to have_attributes(state: "ended", ended: described_class::BROKE, error_class: "RuntimeError")
  end

  describe ModelComparisonRun do
    it "is one at a time, and one that stands still is closed for the next" do
      run
      expect(described_class.request!(by: "anna@example.com", questions: 1)).to be_nil
      travel(16.minutes)
      expect(described_class.request!(by: "anna@example.com", questions: 1)).to be_asking
      expect(run.reload).to have_attributes(state: "ended", ended: described_class::BROKEN_OFF)
    end

    def ask(**more) = AiRequest.create!(provider: "openai", model: "a", purpose: "a", prompt_version: "1", fingerprint: "a" * 64, run_key: described_class::KEY, started_at: now, **more)

    it "goes on within what the runs before it left" do
      comparing { openai_http(openai_answer(AiHelpers::SAMPLE_COMPARISON, usage: openai_usage(input: 1_000_000, output: 1))) }
      with_env("AI_DAILY_BUDGET_USD" => "100") do
        run
        allow(OlderProducts::ModelQuestions).to receive(:new).and_wrap_original { |new, *args, **more| new.call(*args, **more).tap { |questions| questions.products.replace(questions.products.first(1)) } }
        ModelComparisonJob.perform_now(run.id)
        spent = described_class.spent
        expect(spent).to be > 1
        again = described_class.request!(by: "owner@example.com", questions: 2)
        ModelComparisonJob.perform_now(again.id)
        expect(described_class.spent).to be > spent
        expect(described_class.left).to eq(3 - described_class.spent)
      end
    end

    it "can be started while there is room for the most one call can cost" do
      ask(status: "succeeded", cost_basis: "usage", reserved_cost: 0, estimated_cost: described_class::CEILING - described_class::ROOM)
      expect(described_class).not_to be_used_up
      ask(status: "succeeded", cost_basis: "usage", reserved_cost: 0, estimated_cost: "0.0001")
      expect(described_class).to be_used_up

      part = ->(side) { Ai::ImagePart.new(identity: "a", path: "a", width: side, height: side) }
      largest = [
        Ai::Prompts::StatueComparison.request(shop: [ "a" * 255, [ part.call(768) ] * 3 ], listing: [ "a" * 255, [ part.call(768) ] ], model: Ai::Tasks::CompareStatue::MODEL, reasoning_effort: "low"),
        Ai::Prompts::ContentReview.request("gpt-6.1-terra", "Single image. Its number is 1.", part.call(Ai::Tasks::ReviewGallery::SINGLE_IMAGE_SIDE))
      ]
      costs = largest.map { |one| Ai::Cost.worst_case(Ai::PriceList.price_for!("openai", one.model), input_tokens: Ai::Estimate.input_tokens(one), max_output_tokens: one.max_output_tokens) }
      expect(costs.max).to be_between(described_class::ROOM / 2, described_class::ROOM)
    end

    it "counts what a call may have cost that was sent and not answered, of every run" do
      ask(status: "succeeded", cost_basis: "usage", reserved_cost: "1", estimated_cost: "0.2")
      ask(status: "reserved", cost_basis: "none", reserved_cost: "0.3")
      ask(status: "failed", cost_basis: "none", reserved_cost: "0.5", estimated_cost: 0)
      ask(status: "succeeded", cost_basis: "usage", reserved_cost: "1", estimated_cost: "1", run_key: "another")
      expect(described_class.spent).to eq(BigDecimal("1.0"))
      expect(described_class.limit).to eq(BigDecimal("2.5"))
      # The budget lets go of what a process reserved that died, before it adds up: it stays counted.
      travel(16.minutes)
      expect(described_class.spent).to eq(BigDecimal("1.0"))
      expect(described_class.limit).to eq(BigDecimal("2.2"))
    end
  end

  it "is started by the page's POST alone: no schedule, no other caller" do
    callers = Dir.glob(Rails.root.join("{app,lib,config}/**/*.{rb,yml,rake,erb}")).select { |file| File.read(file).match?(/ModelComparisonJob\.|ModelComparisonRun\.request!|AskModel\.new/) }
    expect(callers.map { |file| Pathname(file).relative_path_from(Rails.root).to_s }).to contain_exactly("app/jobs/model_comparison_job.rb", "app/controllers/admin/inventory_model_controller.rb")
  end
end
