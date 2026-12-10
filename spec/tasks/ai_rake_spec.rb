require "rails_helper"
require "rake"

RSpec.describe "rake ai" do
  before(:all) do
    Rake.application = Rake::Application.new
    Rails.application.load_tasks
  end

  before do
    Rake::Task["ai:benchmark"].reenable
    Rake::Task["ai:costs"].reenable
    seed_ai_prices
  end

  let(:supplier) { create(:fnc_supplier) }
  let!(:product) do
    create(:product, :published, supplier: supplier, original_title: "Messmer").tap do |product|
      2.times { |index| create(:product_image, product: product, position: index) }
    end
  end

  def invoke(task, env = {})
    output = StringIO.new
    original_stdout = $stdout
    env.each { |key, value| ENV[key] = value }
    $stdout = output
    Rake::Task[task].invoke
    output.string
  ensure
    $stdout = original_stdout
    env.each_key { |key| ENV.delete(key) }
  end

  def invoke_again(env = {})
    Rake::Task["ai:benchmark"].reenable
    invoke("ai:benchmark", env)
  end

  describe "ai:benchmark" do
    it "prints the plan and sends nothing without a confirmation, even with a key" do
      output = invoke("ai:benchmark", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY)

      expect(output).to include("AI benchmark plan (an estimate: nothing was sent, nothing was written)", "Messmer", "Expected cost: 0.00")
      expect(output).to include("This was the plan only.", "CONFIRM=yes bin/rails ai:benchmark")
      expect(a_request(:any, //)).not_to have_been_made
      expect(AiRequest.count).to eq(0)
    end

    it "says in the plan what is still missing for a run" do
      allow(Images::Processor).to receive(:problem).and_return("libvips is not installed or cannot be loaded: Could not open library 'vips.42'")

      output = invoke("ai:benchmark")

      expect(output).to include("Not ready to run: OPENAI_API_KEY is not set.", "Not ready to run: images cannot be processed on this machine: libvips is not installed")
      expect(invoke_again("OPENAI_API_KEY" => AiHelpers::TEST_API_KEY)).not_to include("OPENAI_API_KEY is not set")
    end

    it "takes nothing but a plain yes for a confirmation" do
      %w[true 1 y].each do |value|
        Rake::Task["ai:benchmark"].reenable
        expect(invoke("ai:benchmark", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY, "CONFIRM" => value)).to include("This was the plan only.")
      end
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "refuses to run without a key" do
      expect { invoke("ai:benchmark", "CONFIRM" => "yes") }
        .to raise_error(SystemExit).and output(/OPENAI_API_KEY is not set\. Nothing was sent\./).to_stderr
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "refuses to run when images cannot be processed, before anything is sent" do
      allow(Images::Processor).to receive(:problem).and_return("libvips is not installed or cannot be loaded: Could not open library 'vips.42'")

      expect { invoke("ai:benchmark", "CONFIRM" => "yes", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY) }
        .to raise_error(SystemExit).and output(/Images cannot be processed on this machine: libvips is not installed.*Nothing was sent\./m).to_stderr
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "says so when there is nothing to work on" do
      Product.destroy_all

      expect { invoke("ai:benchmark") }.to raise_error(SystemExit).and output(/No published product with images/).to_stderr
    end

    it "runs with a confirmation and a key, within the cap, and writes the report" do
      allow(Images::Processor).to receive(:problem).and_return(nil)
      workspaces = fake_workspaces
      allow(Images::Workspace).to receive(:open) { |supplier, &block| workspaces.open(supplier, &block) }
      stub_openai_pipeline

      Dir.mktmpdir do |directory|
        stub_const("Ai::BenchmarkReport::DIRECTORY", Pathname(directory))

        output = invoke("ai:benchmark", "CONFIRM" => "yes", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY, "MAX_COST" => "0.5", "LIMIT" => "5")

        expect(output).to include("Cost cap of the run: 0.5000 USD", "Running benchmark-", "Products finished: 1, failed: 0.", "Second pass over the same products: 0 paid calls")
        expect(Dir.children(directory).map { |name| File.extname(name) }).to match_array(%w[.json .txt])
        expect(output).to include(directory)
      end
      expect(AiRequest.paid.count).to eq(5)
      expect(AiRequest.pluck(:run_key).uniq.sole).to match(/\Abenchmark-\d{8}-\d{6}\z/)
    end

    it "compares models under one shared cap" do
      allow(Images::Processor).to receive(:problem).and_return(nil)
      workspaces = fake_workspaces
      allow(Images::Workspace).to receive(:open) { |supplier, &block| workspaces.open(supplier, &block) }
      stub_openai_pipeline

      Dir.mktmpdir do |directory|
        stub_const("Ai::BenchmarkReport::DIRECTORY", Pathname(directory))

        output = invoke("ai:benchmark", "CONFIRM" => "yes", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY, "MODELS" => "gpt-6-luna, gpt-6.1-terra")

        expect(output).to include("vision gpt-6-luna, content gpt-6-luna", "vision gpt-6.1-terra, content gpt-6.1-terra")
        expect(Dir.children(directory).size).to eq(4)
      end
      expect(AiRequest.paid.group(:model).count).to eq("gpt-6-luna" => 5, "gpt-6.1-terra" => 5)
      expect(AiRequest.pluck(:run_key).uniq.size).to eq(2)
    end
  end

  describe "ai:costs" do
    it "shows what today and the month have cost against the budgets" do
      create(:ai_request, purpose: "content_review", estimated_cost: "0.25", input_tokens: 2_000, output_tokens: 400)
      create(:ai_request, purpose: "translation", estimated_cost: "1.5", started_at: Time.current.beginning_of_month + 1.hour)

      output = travel_to(Time.zone.parse("2026-12-15 12:00:00 UTC")) do
        AiRequest.update_all(started_at: Time.current)
        AiRequest.where(purpose: "translation").update_all(started_at: 5.days.ago)
        invoke("ai:costs")
      end

      expect(output).to include("today:      0.2500 of 3.00 USD", "this month: 1.7500 of 30.00 USD", "content_review", "translation", "1.5000 USD")
    end
  end
end
