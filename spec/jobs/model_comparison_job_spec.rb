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
    store_inventory(names.each.with_index(1).map { |name, id| inventory_row(id, title: "Made-up Saga - #{name} Orn | 1:6 Resin Statue | by Nimbus Studio", vendor: "Nimbus Studio", level: [ id == 3 ? 5 : 0, 5, 0 ]) }, at: 7.days.ago)
    names.each.with_index(1) do |name, id|
      card = catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 #{name}", id: 100 + id, walk: walk, thumbnail_url: card_picture_url(100 + id))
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
      ApplicationRecord.connection.tables.without("model_comparisons", "model_comparison_runs", "ai_requests", "ai_results", "image_reviews", "http_throttles", "held_back_pictures").sort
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

    it "where the API does not know the model" do
      comparing { openai_http(openai_error(code: "model_not_found"), status: 404) }
      ended("HTTP 404", asked: 0)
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

  describe "what does not answer for several products in a row" do
    # So long that a slice has room for one product alone.
    def hangs = travel(described_class::SLICE + 1.second) || true

    it "is counted over the slices, so that an API that hangs ends the run" do
      stub_const("#{described_class}::FAILED_IN_A_ROW", 2)
      comparing { hangs && openai_timeout }
      slice
      expect(run.reload).to have_attributes(state: "asking", in_a_row: { "silent" => 1 })
      slice(1)
      expect(run.reload.ended).to include("in a row could not be asked about")
      failed = AiRequest.where(status: "failed")
      expect(failed.count).to eq(2)
      expect(ModelComparisonRun.spent).to eq(AiRequest.sum(:estimated_cost) + failed.sum(:reserved_cost))
    end

    it "is counted anew after one that was answered, and by the next run" do
      stub_const("#{described_class}::FAILED_IN_A_ROW", 2)
      comparing { |body| hangs && openai_text(body).include?("Mira") ? nil : openai_timeout }
      slice
      slice(1)
      expect(run.reload).to have_attributes(state: "asking", in_a_row: {})
      slice(2)
      expect(run.reload).to have_attributes(state: "asking", in_a_row: { "silent" => 1 })
      run.stop!(by: "anna@example.com")
      expect(ModelComparisonRun.request!(by: "anna@example.com", questions: 1).in_a_row).to eq({})
    end

    it "is a server that sends web pages in place of pictures as well: the run ends, and no question is given up for it" do
      stub_const("OlderProducts::AskModel::PAGES_IN_A_ROW", 2)
      [ 101, 102, 103 ].each { |id| stub_page(card_picture_url(id)) }
      comparing { nil }
      slice
      expect(run.reload).to have_attributes(state: "ended", ended: described_class::PAGES, failures: { "gid://shopify/Product/3" => "picture", "gid://shopify/Product/1" => "picture" })
      expect(a_request(:get, /bigcommerce/)).to have_been_made.twice
      expect(ModelComparison.count).to eq(0)

      # The next run begins with the one that was not taken up, and the server sends pictures again.
      [ 101, 102, 103 ].each { |id| stub_picture(card_picture_url(id), seed: id) }
      again = ModelComparisonRun.request!(by: "owner@example.com", questions: 3)
      described_class.perform_now(again.id)
      expect(asked).to eq([ 102, 103, 101 ])
      expect(again.reload).to be_complete
    end

    it "is no page for one picture among others: that question alone is given up, before or after the server sent one" do
      stub_const("OlderProducts::AskModel::PAGES_IN_A_ROW", 2)
      stub_page(card_picture_url(103))
      stub_page(card_picture_url(102))
      slice
      # 103 waited until 101 came; 102 is the last, so nothing says yet what its page means.
      expect(ModelComparison.order(:id).pluck(:external_id, :result)).to eq([ %w[103 unavailable], %w[101 answered] ])
      expect(run.reload).to have_attributes(state: "complete", failures: { "gid://shopify/Product/2" => "picture" }, in_a_row: { "listing_pages" => 1 })
    end
  end

  describe "a product that cannot be asked about" do
    def compared = openai_requests.select { |body| openai_schema(body) == "listing_comparison" }.map { |body| openai_text(body)[/Mira|Tavi|Orrin/] }
    def again = ModelComparisonRun.request!(by: "owner@example.com", questions: 3).tap { |another| described_class.perform_now(another.id) }.reload

    it "is noted, is no sign of a service that is down, and costs nothing where the API did not run the question" do
      stub_const("#{described_class}::FAILED_IN_A_ROW", 1)
      comparing { |body| openai_http(openai_error(code: "invalid_prompt"), status: 400) if openai_text(body).match?(/Orrin|Mira/) }
      slice
      expect(asked).to eq([ 102 ])
      expect(run.reload).to have_attributes(state: "complete", failures: { "gid://shopify/Product/1" => "question", "gid://shopify/Product/3" => "question" })
      expect(enqueued_jobs.size).to eq(1)
      expect(AiRequest.where(status: "failed").sum(:reserved_cost)).to be_positive
      expect(ModelComparisonRun.spent).to eq(AiRequest.sum(:estimated_cost))
    end

    it "is not tried again where the run goes on for another" do
      comparing { |body| { "Orrin" => openai_http(openai_error, status: 400), "Mira" => openai_http(openai_error, status: 503) }[openai_text(body)[/Orrin|Mira/]] }
      slice
      slice(1)
      expect(compared).to eq(%w[Orrin Mira Tavi Mira])
      expect(run.reload.failures).to eq("gid://shopify/Product/1" => "no_answer", "gid://shopify/Product/3" => "question")
    end

    it "is asked about by the next run, after all others" do
      comparing { |body| openai_http(openai_error, status: 503) if openai_text(body).include?("Orrin") }
      slice
      slice(1)
      slice(2)
      expect(compared).to eq(%w[Orrin Mira Tavi Orrin])
      expect(run.reload).to have_attributes(state: "complete", failures: { "gid://shopify/Product/3" => "no_answer" })
      ModelComparison.delete_all
      AiResult.delete_all
      openai_requests.clear
      comparing { nil }
      expect(again.failures).to eq({})
      expect(compared).to eq(%w[Mira Tavi Orrin])
      # It was answered, so it is no longer behind the others.
      ModelComparison.delete_all
      expect(ModelComparisonRun.failed).to be_empty
      expect(again).to be_complete
      expect(asked).to eq([ 103, 101, 102 ])
    end

    it "does not end a run in five that fail with their pictures, and the picture of one that breaks off keeps nobody back" do
      stub_const("#{described_class}::FAILED_IN_A_ROW", 1)
      stub_page(shop_picture_url("3-1"))
      file = picture_file(1)
      stub_picture(shop_picture_url("1-1"), body: file.byteslice(0, file.bytesize / 2))
      slice
      expect(ModelComparison.order(:id).pluck(:external_id, :result)).to eq([ %w[101 unavailable], %w[103 unavailable], %w[102 answered] ])
      expect(run.reload).to have_attributes(state: "complete", failures: {})
    end

    it "is noted where a picture breaks the work on it, and the run goes on" do
      allow(Images::ContactSheet).to receive(:new).and_wrap_original { |new, *args, **more| (@sheets = @sheets.to_i + 1) == 1 ? raise(Images::ProcessingError, "Broken") : new.call(*args, **more) }
      slice
      expect(asked).to eq([ 101, 102 ])
      expect(run.reload).to have_attributes(state: "complete", failures: { "gid://shopify/Product/3" => "picture" })
    end

    it "is noted as cut off where the run ended in the middle of it" do
      comparing { |body| raise(PictureHelpers::Killed) if openai_text(body).include?("Orrin") }
      expect { slice }.to raise_error(PictureHelpers::Killed)
      expect(run.reload.failures).to eq("gid://shopify/Product/3" => "cut_off")
      expect(ModelComparisonRun.failed.to_a).to eq([ "gid://shopify/Product/3" ])
    end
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

    it "counts nothing for a call the API did not run, and all of one whose outcome is not known" do
      described_class::NOT_RUN.each { |status| ask(status: "failed", cost_basis: "none", reserved_cost: "1", estimated_cost: 0, error: { "class" => "a", "status" => status.to_i }) }
      expect(described_class.spent).to eq(0)
      expect(described_class.limit).to eq(3)
      [ { "status" => 500 }, { "status" => 408 }, { "class" => "a" }, nil ].each { |error| ask(status: "failed", cost_basis: "none", reserved_cost: "0.1", estimated_cost: 0, error: error) }
      expect(described_class.spent).to eq(BigDecimal("0.4"))
      expect(described_class.limit).to eq(BigDecimal("2.6"))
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
