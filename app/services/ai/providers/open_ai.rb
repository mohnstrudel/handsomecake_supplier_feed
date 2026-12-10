require "base64"

module Ai
  module Providers
    # OpenAI's Responses API, spoken directly over Http::Client.for_service:
    # the allow-list holds exactly api.openai.com, a redirect is refused, and
    # no vendor SDK opens connections of its own (AGENTS.md, rule 6).
    #
    # One request, one answer: no tools, no conversation state, nothing stored
    # at the provider ("store": false). The answer must follow the request's
    # JSON schema (strict structured output). Retrying is the caller's
    # business (Ai::Client), so that every attempt is accounted for.
    class OpenAi
      HOST = "api.openai.com".freeze
      ENDPOINT = "https://#{HOST}/v1/responses".freeze
      USER_AGENT = "HandsomeCakeSupplierFeed/1.0".freeze
      MAX_RESPONSE_BYTES = 2_000_000
      MESSAGE_LIMIT = 300

      # A 429 with one of these is not "slow down" but "no money": waiting
      # does not help, so it is never retried.
      QUOTA_CODES = %w[
        insufficient_quota credit_balance_exhausted billing_hard_limit_reached organization_spend_limit_exceeded
        project_spend_limit_exceeded api_key_spend_limit_exceeded organization_usage_limit_exceeded
      ].freeze

      def initialize(api_key: FeedSettings.openai_api_key, http: nil, timeout: FeedSettings.ai_request_timeout)
        @api_key = api_key
        @http = http
        @timeout = timeout
      end

      def name = Ai::PROVIDER
      def configured? = @api_key.present?

      def call(request)
        raise NotConfiguredError, "OPENAI_API_KEY is not set." unless configured?

        response = http.post_json(ENDPOINT, payload(request), headers: { "Authorization" => "Bearer #{@api_key}" })
        interpret(response)
      rescue Http::BlockedError => e
        # The provider's message can quote part of the key; ours does not.
        raise AuthenticationError.new("OpenAI rejected the API key or its permissions (HTTP #{e.status}).", status: e.status, code: error_code(e.body))
      rescue Http::RateLimitedError => e
        raise rate_limit_error(e)
      rescue Http::RequestFailedError => e
        raise ProviderError.new("OpenAI could not be reached: #{e.message.truncate(MESSAGE_LIMIT)}", retryable: true)
      rescue Http::StatusError => e
        raise ProviderError.new(
          "OpenAI answered HTTP #{e.status}: #{error_message(e.body)}", status: e.status, code: error_code(e.body),
          retryable: e.status.to_i >= 500
        )
      rescue Http::Error => e
        raise ProviderError.new("The request to OpenAI failed: #{e.class.name.demodulize}: #{e.message.truncate(MESSAGE_LIMIT)}")
      end

      def payload(request)
        {
          "model" => request.model,
          "instructions" => request.instructions,
          "input" => [ { "role" => "user", "content" => request.parts.map { |part| content_part(part) } } ],
          "text" => { "format" => { "type" => "json_schema", "name" => request.schema_name, "schema" => request.schema, "strict" => true } },
          "reasoning" => { "effort" => request.reasoning_effort },
          "max_output_tokens" => request.max_output_tokens,
          "store" => false,
          # Every request differs in its images and the application has its
          # own result cache, so a provider-side prompt cache would only add
          # the write surcharge. Explicit mode without a breakpoint: no cache.
          "prompt_cache_options" => { "mode" => "explicit" }
        }
      end

      private

      def http
        @http ||= Http::Client.for_service(
          hosts: [ HOST ], max_retries: 0, read_timeout: @timeout, max_response_bytes: MAX_RESPONSE_BYTES, user_agent: USER_AGENT
        )
      end

      def content_part(part)
        case part
        when Ai::TextPart then { "type" => "input_text", "text" => part.text }
        when Ai::ImagePart
          data = Base64.strict_encode64(File.binread(part.path))
          { "type" => "input_image", "image_url" => "data:#{part.media_type};base64,#{data}", "detail" => part.detail }
        else raise ArgumentError, "unknown request part #{part.class}"
        end
      end

      def interpret(response)
        request_id = response.header("x-request-id").presence
        data = parse_object(response.body) or raise ProviderError.new("OpenAI answered with something that is not a JSON object.", request_id: request_id)
        request_id ||= data["id"].presence
        usage = usage_from(data["usage"])

        if data["error"].is_a?(Hash)
          raise ProviderError.new("OpenAI reported an error: #{data.dig('error', 'message').to_s.truncate(MESSAGE_LIMIT)}",
                                  code: data.dig("error", "code"), usage: usage, request_id: request_id)
        end

        case data["status"]
        when "completed" then completed(data, usage, request_id)
        when "incomplete"
          reason = data.dig("incomplete_details", "reason").presence || "unknown reason"
          raise UnusableAnswerError.new("OpenAI cut the answer short (#{reason}).", code: "incomplete", usage: usage, request_id: request_id)
        else
          raise ProviderError.new("OpenAI returned the response in status #{data['status'].inspect}.", usage: usage, request_id: request_id)
        end
      end

      def completed(data, usage, request_id)
        parts = Array(data["output"]).select { |item| item.is_a?(Hash) && item["type"] == "message" }
                                     .flat_map { |item| Array(item["content"]) }.grep(Hash)
        refusal = parts.find { |part| part["type"] == "refusal" }
        return Response.new(output: nil, refusal: refusal["refusal"].to_s, usage: usage, request_id: request_id) if refusal

        text = parts.select { |part| part["type"] == "output_text" }.map { |part| part["text"].to_s }.join
        output = parse_object(text) or
          raise UnusableAnswerError.new("OpenAI's answer is not the JSON object the schema asks for.", code: "invalid_output", usage: usage, request_id: request_id)
        Response.new(output: output, refusal: nil, usage: usage, request_id: request_id)
      end

      # nil when the provider reported no usage: the caller must not take
      # that for "no tokens".
      def usage_from(usage)
        return nil unless usage.is_a?(Hash) && usage["input_tokens"] && usage["output_tokens"]

        input_details = usage["input_tokens_details"].is_a?(Hash) ? usage["input_tokens_details"] : {}
        output_details = usage["output_tokens_details"].is_a?(Hash) ? usage["output_tokens_details"] : {}
        Usage.new(
          input_tokens: usage["input_tokens"].to_i, cached_input_tokens: input_details["cached_tokens"].to_i,
          cache_write_tokens: input_details["cache_write_tokens"].to_i, output_tokens: usage["output_tokens"].to_i,
          reasoning_tokens: output_details["reasoning_tokens"].to_i, raw: usage
        )
      end

      def rate_limit_error(error)
        code = error_code(error.body)
        type = error_field(error.body, "type")
        if QUOTA_CODES.include?(code) || QUOTA_CODES.include?(type)
          return QuotaError.new("OpenAI refuses further requests: the credit or a spending limit of the account is used up (#{code || type}).",
                                status: 429, code: code || type)
        end

        ProviderError.new("OpenAI is rate limiting requests (HTTP 429).", status: 429, code: code, retryable: true, retry_after: error.retry_after)
      end

      def error_code(body) = error_field(body, "code")
      def error_message(body) = error_field(body, "message").to_s.truncate(MESSAGE_LIMIT).presence || "no explanation given"

      def error_field(body, field)
        value = parse_object(body)&.dig("error", field)
        value.is_a?(String) ? value.presence : nil
      end

      def parse_object(text)
        value = JSON.parse(text.to_s)
        value.is_a?(Hash) ? value : nil
      rescue JSON::ParserError
        nil
      end
    end
  end
end
