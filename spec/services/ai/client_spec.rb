require "rails_helper"

RSpec.describe Ai::Client do
  subject(:client) { described_class.new(provider: provider, run_key: "run-1") }

  let(:provider) { Ai::Providers::OpenAi.new(api_key: AiHelpers::TEST_API_KEY) }
  let(:product) { create(:product) }
  let(:request) { ai_request }
  let(:answer) { openai_http(openai_answer({ "answer" => "A statue." }, usage: openai_usage(input: 3_000, output: 400, reasoning: 128))) }
  let(:server_error) { openai_http(openai_error(type: "server_error"), status: 500) }

  before { seed_ai_prices }

  def error_from
    yield
    nil
  rescue Ai::Error => e
    e
  end

  describe "a paid call" do
    before { stub_openai(answer) }

    it "returns the answer" do
      result = client.call(request, product: product)

      expect(result.output).to eq("answer" => "A statue.")
      expect(result).not_to be_cached
      expect(result).not_to be_refused
    end

    it "records what the call used and what it cost" do
      result = freeze_time { client.call(request, product: product) }

      expect(AiRequest.count).to eq(1)
      expect(result.record).to have_attributes(
        provider: "openai", model: "gpt-6-luna", purpose: "test_question", prompt_version: "test-1",
        fingerprint: request.fingerprint, product: product, run_key: "run-1", status: "succeeded",
        input_tokens: 3_000, cached_input_tokens: 0, cache_write_tokens: 0, output_tokens: 400, reasoning_tokens: 128,
        # 3,000 x 0.10 + 400 x 0.50 per million
        estimated_cost: BigDecimal("0.0005"), cost_basis: "usage", currency: "USD", retry_count: 0,
        provider_request_id: "req_test_1", error: nil
      )
      expect(result.record.usage).to include("total_tokens" => 3_400)
      expect(result.record.ai_model_price).to eq(AiModelPrice.find_by!(model: "gpt-6-luna"))
      expect(result.record.finished_at).to be_present
      expect(result.record.duration_ms).to be >= 0
    end

    it "reserved the worst case before sending and keeps that figure" do
      result = client.call(request)

      estimate = Ai::Estimate.input_tokens(request)
      expect(result.record.reserved_cost).to eq(Ai::Cost.worst_case(result.record.ai_model_price, input_tokens: estimate, max_output_tokens: 1_000))
      expect(result.record.reserved_cost).to be > result.record.estimated_cost
    end

    it "logs the call without its content" do
      lines = []
      allow(Rails.logger).to receive(:info) { |*args, &block| lines << (block ? block.call : args.first).to_s }

      client.call(ai_request(text: "A SECRET SUPPLIER TEXT"), product: product)

      line = lines.find { |entry| entry.include?('"ai.request"') }
      expect(JSON.parse(line)).to include("event" => "ai.request", "purpose" => "test_question", "model" => "gpt-6-luna", "status" => "succeeded", "cost" => "0.0005", "product" => product.id, "run" => "run-1")
      expect(lines.join).not_to include("SECRET SUPPLIER TEXT", "A statue.", AiHelpers::TEST_API_KEY)
    end
  end

  describe "the result cache" do
    before { stub_openai(answer) }

    it "answers the same question a second time without a call" do
      client.call(request, product: product)

      result = client.call(request, product: product)

      expect(result.output).to eq("answer" => "A statue.")
      expect(result).to be_cached
      expect(openai_requests.size).to eq(1)
    end

    it "books the cached answer at no cost, so nothing is counted twice" do
      client.call(request, product: product)
      client.call(request, product: product)

      expect(AiRequest.order(:id).pluck(:status, :estimated_cost)).to eq([ [ "succeeded", BigDecimal("0.0005") ], [ "cached", BigDecimal("0") ] ])
      expect(AiRequest.committed_cost).to eq(BigDecimal("0.0005"))
      expect(AiResult.count).to eq(1)
    end

    it "serves the cache without a key, a price or any budget" do
      client.call(request)
      AiModelPrice.delete_all
      offline = described_class.new(provider: Ai::Providers::OpenAi.new(api_key: nil), budget: Ai::Budget.new(daily: 0, monthly: 0, per_product: 0))

      expect(offline.call(request)).to be_cached
    end

    it "asks again when the prompt version, the rules or the model change" do
      client.call(request)

      client.call(ai_request(prompt_version: "test-2"))
      client.call(ai_request(rules_version: "2027-01-01.1"))
      client.call(ai_request(model: "gpt-6.1-terra"))

      expect(openai_requests.size).to eq(4)
    end

    it "remembers a refusal, which would be refused and billed again" do
      WebMock.reset!
      stub_openai(openai_http(openai_refusal("No.")))

      first = client.call(request)
      second = client.call(request)

      expect(first).to be_refused
      expect(first.record).to have_attributes(status: "refused", cost_basis: "usage")
      expect(second).to be_refused
      expect(second).to be_cached
      expect(second.refusal).to eq("No.")
      expect(openai_requests.size).to eq(1)
    end

    it "does not remember a failure" do
      WebMock.reset!
      stub_openai(openai_http(openai_error(code: "unsupported_value"), status: 400), answer)

      expect { client.call(request) }.to raise_error(Ai::ProviderError)

      expect(client.call(request)).not_to be_cached
      expect(openai_requests.size).to eq(2)
    end
  end

  describe "retries" do
    it "repeats a call the provider did not answer, and counts the attempts" do
      stub_openai(server_error, openai_timeout, answer)

      result = client.call(request)

      expect(result.output).to eq("answer" => "A statue.")
      expect(result.record).to have_attributes(status: "succeeded", retry_count: 2, estimated_cost: BigDecimal("0.0005"))
      expect(AiRequest.count).to eq(1)
      expect(NetworkStubs.sleeps).to eq([ 2, 4 ])
    end

    it "gives up after AI_MAX_RETRIES and books the failure at no cost" do
      stub_openai(server_error)

      error = error_from { described_class.new(provider: provider, max_retries: 2).call(request, product: product) }

      expect(error).to be_a(Ai::ProviderError)
      expect(openai_requests.size).to eq(3)
      expect(AiRequest.sole).to have_attributes(
        status: "failed", retry_count: 2, estimated_cost: BigDecimal("0"), cost_basis: "none", product: product, input_tokens: nil
      )
      expect(AiRequest.sole.error).to include("class" => "Ai::ProviderError", "status" => 500)
      expect(AiRequest.sole.finished_at).to be_present
    end

    it "waits as long as the provider asks" do
      stub_openai(openai_http(openai_error(type: "rate_limit_error"), status: 429, headers: { "Retry-After" => "20" }), answer)

      client.call(request)

      expect(NetworkStubs.sleeps).to eq([ 20 ])
    end

    it "does not hold a job open for a long rate-limit pause" do
      stub_openai(openai_http(openai_error(type: "rate_limit_error"), status: 429, headers: { "Retry-After" => "600" }))

      expect { client.call(request) }.to raise_error(Ai::ProviderError)
      expect(openai_requests.size).to eq(1)
      expect(NetworkStubs.sleeps).to be_empty
    end

    it "never retries a rejected key, an exhausted account or a rejected request" do
      [
        openai_http(openai_error(code: "invalid_api_key"), status: 401),
        openai_http(openai_error(type: "insufficient_quota", code: "credit_balance_exhausted"), status: 429),
        openai_http(openai_error(code: "unsupported_value"), status: 400)
      ].each_with_index do |response, index|
        WebMock.reset!
        openai_requests.clear
        stub_openai(response)

        expect { client.call(ai_request(text: "question #{index}")) }.to raise_error(Ai::ProviderError)
        expect(openai_requests.size).to eq(1)
      end
      expect(NetworkStubs.sleeps).to be_empty
    end

    it "does not ask again for an answer that was cut off, and books what it cost" do
      stub_openai(openai_http({ "status" => "incomplete", "incomplete_details" => { "reason" => "max_output_tokens" }, "usage" => openai_usage(input: 3_000, output: 1_000) }))

      expect { client.call(request) }.to raise_error(Ai::UnusableAnswerError)

      expect(openai_requests.size).to eq(1)
      expect(AiRequest.sole).to have_attributes(status: "failed", output_tokens: 1_000, estimated_cost: BigDecimal("0.0008"), cost_basis: "usage")
      expect(AiResult.count).to eq(0)
    end
  end

  describe "limits" do
    it "sends nothing when the budget is used up" do
      stub_openai(answer)
      create(:ai_request, estimated_cost: "3")

      expect { client.call(request) }.to raise_error(Ai::BudgetExceededError)
      expect(openai_requests).to be_empty
    end

    it "sends nothing when the run's cap is reached" do
      stub_openai(answer)
      capped = described_class.new(provider: provider, run_key: "benchmark-1", run_limit: BigDecimal("0.0001"))

      expect { capped.call(request) }.to raise_error(Ai::BudgetExceededError, /cost cap of this run/)
      expect(openai_requests).to be_empty
    end

    it "sends nothing for a model without a price" do
      stub_openai(answer)

      expect { client.call(ai_request(model: "gpt-unpriced")) }.to raise_error(Ai::UnknownPriceError)
      expect(openai_requests).to be_empty
      expect(AiRequest.count).to eq(0)
    end

    it "sends nothing without a key" do
      unconfigured = described_class.new(provider: Ai::Providers::OpenAi.new(api_key: nil))

      expect { unconfigured.call(request) }.to raise_error(Ai::NotConfiguredError, /OPENAI_API_KEY/)
      expect(AiRequest.count).to eq(0)
    end

    it "books an answer without usage at the reserved amount instead of as free" do
      stub_openai(openai_http(openai_answer({ "answer" => "x" }).except("usage")))

      record = client.call(request).record

      expect(record).to have_attributes(status: "succeeded", cost_basis: "reservation", input_tokens: nil)
      expect(record.estimated_cost).to eq(record.reserved_cost)
      expect(record.estimated_cost).to be > 0
    end

    it "does not leave a reservation behind when something unexpected breaks" do
      broken = instance_double(Ai::Providers::OpenAi, configured?: true)
      allow(broken).to receive(:call).and_raise(ArgumentError, "boom")

      expect { described_class.new(provider: broken).call(request) }.to raise_error(ArgumentError, "boom")

      expect(AiRequest.sole).to have_attributes(status: "failed", estimated_cost: BigDecimal("0"))
      expect(AiRequest.sole.error).to include("class" => "ArgumentError", "message" => "boom")
    end
  end
end
