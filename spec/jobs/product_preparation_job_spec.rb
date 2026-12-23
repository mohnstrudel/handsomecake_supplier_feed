require "rails_helper"

RSpec.describe ProductPreparationJob do
  let(:supplier) { create(:fnc_supplier) }
  let(:product) { supplier_listing(supplier: supplier, original_title: "Elden Ring Messmer 1/6", franchise: "Elden Ring", character: "Messmer", studio: "Dragon Studio", scale: "1:6") }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  it "prepares the product with the switches every run obeys: no model unless model work is on" do
    prepared = Imports::Intake.call(product)
    prepared.update_columns(run_requested_at: Time.current)

    described_class.perform_now(prepared.id)

    expect(prepared.reload).to have_attributes(state: "waiting", run_requested_at: nil)
    expect(prepared.variants).to be_present
    expect(openai_requests).to be_empty
  end

  it "asks a model when model work is on, under a run key of its own" do
    prepared = Imports::Intake.call(product)
    allow(Images::Workspace).to receive(:open) { |_supplier, &block| block.call(FakeWorkspace.new) }

    with_env("IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY) { described_class.perform_now(prepared.id) }

    expect(prepared.reload.state).to eq("ready")
    expect(AiRequest.pluck(:run_key).uniq.sole).to match(/\Aadmin-#{prepared.id}-\d{14}\z/)
  end

  it "runs the named steps again" do
    prepared = prepare(product).prepared
    finished = prepared.steps.find_by(name: "pricing").finished_at

    travel(1.minute) { described_class.perform_now(prepared.id, force: %w[pricing]) }

    expect(prepared.steps.find_by(name: "pricing").finished_at).to be > finished
    expect(prepared.steps.find_by(name: "variants").finished_at).to be < finished + 30.seconds
  end

  it "clears the request also when the run fails, and does nothing for a product that is gone" do
    prepared = Imports::Intake.call(product)
    prepared.update_columns(run_requested_at: Time.current)
    allow(Imports::Pipeline).to receive(:new).and_raise(ActiveRecord::ConnectionNotEstablished)

    expect { described_class.perform_now(prepared.id) }.to raise_error(ActiveRecord::ConnectionNotEstablished)
    expect(prepared.reload.run_requested_at).to be_nil
    expect { described_class.perform_now(0) }.not_to raise_error
  end

  # #97: the shop is read for the person whose POST queued the run, where the run leaves the product ready.
  describe "the dry run without a click" do
    include ShopifyHelpers
    include ActiveJob::TestHelper

    # What an example queued is not the next example's: nothing clears the test adapter here.
    after { ActiveJob::Base.queue_adapter.enqueued_jobs.clear }

    let(:configured) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN } }

    it "is queued after a run that leaves the product ready, for who asked, once the page no longer waits" do
      prepared = prepare(product).prepared
      prepared.update_columns(run_requested_at: Time.current)

      with_env(configured) { expect { described_class.perform_now(prepared.id, by: "anna@example.com") }.to have_enqueued_job(ShopPreviewJob).exactly(:once) }

      expect(prepared.reload).to have_attributes(state: "ready", run_requested_at: nil)
      expect(prepared.shop_push_requests.sole).to have_attributes(dry_run: true, activate: false, requested_by: "anna@example.com")
      expect(a_request(:any, /myshopify/)).not_to have_been_made
    end

    it "is not queued without a name, for a product that is not ready, or after a run that failed" do
      ready = prepare(product).prepared
      waiting = Imports::Intake.call(supplier_listing(supplier: supplier, original_title: "Another 1/6", franchise: "Elden Ring", character: "Malenia", studio: "Dragon Studio", scale: "1:6",
                                                      external_id: "88", source_url: "https://www.fanaticanimestore.com/another/"))

      with_env(configured) do
        expect { described_class.perform_now(ready.id) }.not_to have_enqueued_job(ShopPreviewJob)
        expect { described_class.perform_now(waiting.id, by: "anna@example.com") }.not_to have_enqueued_job(ShopPreviewJob)
        expect(waiting.reload.state).to eq("waiting")

        allow(Imports::Pipeline).to receive(:new).and_raise(ActiveRecord::ConnectionNotEstablished)
        expect {
          expect { described_class.perform_now(ready.id, by: "anna@example.com") }.to raise_error(ActiveRecord::ConnectionNotEstablished)
        }.not_to have_enqueued_job(ShopPreviewJob)
      end
      expect(ShopPushRequest.count).to eq(0)
    end
  end

  it "leaves a paused product alone" do
    prepared = Imports::Intake.call(product)
    Imports::Decisions.new(prepared, by: "owner@example.com").pause

    described_class.perform_now(prepared.id)

    expect(prepared.reload.steps).to be_empty
  end
end
