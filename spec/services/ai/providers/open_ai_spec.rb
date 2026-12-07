require "rails_helper"

RSpec.describe Ai::Providers::OpenAi do
  subject(:provider) { described_class.new(api_key: AiHelpers::TEST_API_KEY) }

  let(:request) { ai_request }

  def error_from
    yield
    nil
  rescue Ai::Error => e
    e
  end

  describe "the request" do
    before { stub_openai(openai_http(openai_answer({ "answer" => "A statue." }))) }

    it "asks the Responses API for an answer in the request's schema" do
      provider.call(request)

      expect(openai_requests.size).to eq(1)
      expect(openai_requests.first).to include(
        "model" => "gpt-6-luna", "instructions" => "Answer in JSON.", "max_output_tokens" => 1_000,
        "reasoning" => { "effort" => "low" },
        "input" => [ { "role" => "user", "content" => [ { "type" => "input_text", "text" => "What is shown?" } ] } ],
        "text" => { "format" => { "type" => "json_schema", "name" => "answer", "strict" => true, "schema" => request.schema } }
      )
    end

    it "keeps nothing at the provider: no stored response, no prompt cache" do
      provider.call(request)

      expect(openai_requests.first).to include("store" => false, "prompt_cache_options" => { "mode" => "explicit" })
      expect(openai_requests.first.keys).not_to include("tools", "previous_response_id", "conversation")
    end

    it "sends the key in the Authorization header and nowhere else" do
      provider.call(request)

      expect(a_request(:post, AiHelpers::OPENAI_URL).with(headers: { "Authorization" => "Bearer #{AiHelpers::TEST_API_KEY}" })).to have_been_made.once
      expect(JSON.generate(openai_requests.first)).not_to include(AiHelpers::TEST_API_KEY)
    end

    it "identifies itself without the crawler's contact details" do
      with_env("SCRAPER_CONTACT" => "https://shop.example/bot") { described_class.new(api_key: AiHelpers::TEST_API_KEY).call(request) }

      expect(a_request(:post, AiHelpers::OPENAI_URL).with(headers: { "User-Agent" => "HandsomeCakeSupplierFeed/1.0" })).to have_been_made.once
    end

    it "sends an image as a data URL with its detail level" do
      file = Tempfile.new([ "tile", ".jpg" ], binmode: true)
      file.write("\xFF\xD8\xFF\xE0image-bytes".b)
      file.close
      image = Ai::ImagePart.new(path: file.path, identity: "image:abc", width: 768, height: 512, detail: "high")

      provider.call(ai_request(parts: [ Ai::TextPart.new(text: "Look."), image ]))

      expect(openai_requests.first.dig("input", 0, "content", 1)).to eq(
        "type" => "input_image", "detail" => "high",
        "image_url" => "data:image/jpeg;base64,#{Base64.strict_encode64("\xFF\xD8\xFF\xE0image-bytes".b)}"
      )
    end
  end

  describe "the answer" do
    it "is the parsed JSON object with the reported usage" do
      stub_openai(openai_http(openai_answer({ "answer" => "A statue." }, usage: openai_usage(input: 2_800, cached: 100, cache_write: 50, output: 420, reasoning: 256))))

      response = provider.call(request)

      expect(response).to have_attributes(output: { "answer" => "A statue." }, refusal: nil, request_id: "req_test_1")
      expect(response).not_to be_refused
      expect(response.usage).to have_attributes(
        input_tokens: 2_800, cached_input_tokens: 100, cache_write_tokens: 50, output_tokens: 420, reasoning_tokens: 256
      )
      expect(response.usage.raw).to include("total_tokens" => 3_220)
    end

    it "falls back to the response id when there is no request id header" do
      stub_openai(openai_http(openai_answer({ "answer" => "x" }, id: "resp_42"), headers: { "x-request-id" => "" }))

      expect(provider.call(request).request_id).to eq("resp_42")
    end

    it "reports a refusal as a refusal, not as an error" do
      stub_openai(openai_http(openai_refusal("I can't help with that.")))

      response = provider.call(request)

      expect(response).to be_refused
      expect(response).to have_attributes(output: nil, refusal: "I can't help with that.")
      expect(response.usage.output_tokens).to eq(20)
    end

    it "does not take missing usage for zero tokens" do
      stub_openai(openai_http(openai_answer({ "answer" => "x" }).except("usage")))

      expect(provider.call(request).usage).to be_nil
    end

    it "rejects an answer that was cut off, and keeps what it cost" do
      body = { "id" => "resp_cut", "status" => "incomplete", "incomplete_details" => { "reason" => "max_output_tokens" }, "output" => [], "usage" => openai_usage(output: 1_000) }
      stub_openai(openai_http(body))

      error = error_from { provider.call(request) }

      expect(error).to be_a(Ai::UnusableAnswerError)
      expect(error.message).to eq("OpenAI cut the answer short (max_output_tokens).")
      expect(error).not_to be_retryable
      expect(error.usage.output_tokens).to eq(1_000)
    end

    it "rejects text that is not the promised JSON object" do
      body = openai_answer({}).merge("output" => [ { "type" => "message", "content" => [ { "type" => "output_text", "text" => "Sure! Here you go" } ] } ])
      stub_openai(openai_http(body))

      error = error_from { provider.call(request) }

      expect(error).to be_a(Ai::UnusableAnswerError)
      expect(error.code).to eq("invalid_output")
      expect(error.usage).to be_present
    end

    it "rejects a body that is not JSON" do
      stub_request(:post, AiHelpers::OPENAI_URL).to_return(status: 200, body: "<html>gateway</html>")

      expect(error_from { provider.call(request) }).to be_a(Ai::ProviderError).and have_attributes(message: /not a JSON object/)
    end

    it "rejects a response that failed at the provider" do
      stub_openai(openai_http({ "id" => "resp_f", "status" => "failed", "error" => { "code" => "server_error", "message" => "The model failed." } }))

      expect(error_from { provider.call(request) }).to have_attributes(class: Ai::ProviderError, code: "server_error", message: /The model failed/)
    end
  end

  describe "failures" do
    it "does not retry by itself: the caller accounts for every attempt" do
      stub_openai(openai_http(openai_error(message: "Server error", type: "server_error"), status: 500))

      error = error_from { provider.call(request) }

      expect(error).to be_a(Ai::ProviderError)
      expect(error).to be_retryable
      expect(error.status).to eq(500)
      expect(openai_requests.size).to eq(1)
      expect(NetworkStubs.sleeps).to be_empty
    end

    it "treats a rejected key as final and does not repeat the provider's message, which can quote the key" do
      stub_openai(openai_http(openai_error(message: "Incorrect API key provided: sk-te**********0000.", type: "invalid_request_error", code: "invalid_api_key"), status: 401))

      error = error_from { provider.call(request) }

      expect(error).to be_a(Ai::AuthenticationError)
      expect(error).not_to be_retryable
      expect(error.message).to eq("OpenAI rejected the API key or its permissions (HTTP 401).")
      expect(error.code).to eq("invalid_api_key")
    end

    it "treats a rate limit as temporary and passes on how long to wait" do
      stub_openai(openai_http(openai_error(message: "Rate limit reached", type: "rate_limit_error", code: "rate_limit_exceeded"), status: 429, headers: { "Retry-After" => "7" }))

      error = error_from { provider.call(request) }

      expect(error).to be_retryable
      expect(error).to have_attributes(status: 429, retry_after: 7.0, code: "rate_limit_exceeded")
    end

    %w[insufficient_quota credit_balance_exhausted project_spend_limit_exceeded billing_hard_limit_reached].each do |code|
      it "treats an exhausted account (#{code}) as final, although it arrives as HTTP 429" do
        stub_openai(openai_http(openai_error(message: "You exceeded your current quota.", type: "insufficient_quota", code: code), status: 429))

        error = error_from { provider.call(request) }

        expect(error).to be_a(Ai::QuotaError)
        expect(error).not_to be_retryable
        expect(error.code).to eq(code)
      end
    end

    it "recognises an exhausted account by the error type alone" do
      stub_openai(openai_http(openai_error(type: "insufficient_quota", code: nil), status: 429))

      expect(error_from { provider.call(request) }).to be_a(Ai::QuotaError)
    end

    it "explains a request the API rejects, and does not retry it" do
      stub_openai(openai_http(openai_error(message: "Unsupported value: 'none' for reasoning.effort.", code: "unsupported_value", param: "reasoning.effort"), status: 400))

      error = error_from { provider.call(request) }

      expect(error).not_to be_retryable
      expect(error).to have_attributes(status: 400, code: "unsupported_value", message: "OpenAI answered HTTP 400: Unsupported value: 'none' for reasoning.effort.")
    end

    it "does not retry an unknown model" do
      stub_openai(openai_http(openai_error(message: "The model does not exist.", code: "model_not_found"), status: 404))

      expect(error_from { provider.call(request) }).to have_attributes(code: "model_not_found", retryable?: false)
    end

    it "treats a timeout as temporary" do
      stub_openai(openai_timeout)

      error = error_from { provider.call(request) }

      expect(error).to be_a(Ai::ProviderError)
      expect(error).to be_retryable
      expect(error.message).to start_with("OpenAI could not be reached")
    end

    it "never follows a redirect with the key" do
      stub_request(:post, AiHelpers::OPENAI_URL).to_return(status: 307, headers: { "Location" => "https://elsewhere.example.com/v1/responses" })

      expect(error_from { provider.call(request) }).to be_a(Ai::ProviderError)
      expect(a_request(:any, /elsewhere\.example\.com/)).not_to have_been_made
    end

    it "sends nothing without a key" do
      expect { described_class.new(api_key: nil).call(request) }.to raise_error(Ai::NotConfiguredError)
      expect(a_request(:post, AiHelpers::OPENAI_URL)).not_to have_been_made
    end
  end
end
