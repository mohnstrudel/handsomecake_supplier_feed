module Ai
  # The one way a model is called.
  #
  #   result = Ai::Client.new(run_key: "import-42").call(request, product: product)
  #   result.output      # the JSON object the schema describes, or nil
  #   result.refused?    # the model declined; callers send that to a person
  #
  # In this order: answer from the result cache if the same question was asked
  # before; otherwise look up the model's price, reserve the worst-case cost
  # against the budgets, send the request, and record what it used. A paid
  # call always leaves an ai_requests row, whether it succeeded or not.
  #
  # Retries are bounded (AI_MAX_RETRIES) and only for failures where the
  # provider delivered nothing: unreachable, HTTP 5xx, rate limited. An answer
  # that arrived but cannot be used is not asked for again with the same
  # request; the caller decides whether a stronger model is worth it.
  class Client
    RETRY_BASE_DELAY = 2
    MAX_RETRY_WAIT = 60

    Result = Data.define(:output, :refusal, :cached, :record) do
      def refused? = !refusal.nil?
      def cached? = cached
    end

    def initialize(provider: nil, budget: nil, run_key: nil, run_limit: nil,
                   max_retries: FeedSettings.ai_max_retries, sleeper: Http::Client.default_sleeper)
      @provider = provider || Providers::OpenAi.new
      @budget = budget || Budget.new
      @run_key = run_key
      @run_limit = run_limit
      @max_retries = max_retries
      @sleeper = sleeper
    end

    def call(request, product: nil)
      fingerprint = request.fingerprint
      cached = AiResult.find_by(fingerprint: fingerprint)
      return from_cache(request, cached, fingerprint, product) if cached

      raise NotConfiguredError, "No model API key is configured (OPENAI_API_KEY); the request was not sent." unless @provider.configured?

      price = PriceList.price_for!(request.provider, request.model)
      reserved = Cost.worst_case(price, input_tokens: Estimate.input_tokens(request), max_output_tokens: request.max_output_tokens)
      record = @budget.reserve!(
        record_attributes(request, fingerprint).merge(ai_model_price: price, currency: price.currency),
        cost: reserved, product: product, run_key: @run_key, run_limit: @run_limit
      )

      perform(request, record, price)
    end

    private

    def perform(request, record, price)
      started = monotonic
      attempt = 0

      begin
        attempt += 1
        response = @provider.call(request)
      rescue ProviderError => e
        delay = retry_delay(e, attempt)
        if delay
          EventLog.warn("ai.retry", purpose: request.purpose, model: request.model, attempt: attempt, wait_seconds: delay, reason: e.code || e.class.name.demodulize)
          @sleeper.call(delay)
          retry
        end

        failed(record, e, price, attempt, started)
        raise
      rescue StandardError => e
        failed(record, e, price, attempt, started)
        raise
      end

      succeeded(request, record, response, price, attempt, started)
    end

    def retry_delay(error, attempt)
      return nil unless error.retryable? && attempt <= @max_retries
      return nil if error.retry_after && error.retry_after > MAX_RETRY_WAIT

      [ RETRY_BASE_DELAY * (2**(attempt - 1)), error.retry_after.to_f.ceil ].max
    end

    def succeeded(request, record, response, price, attempt, started)
      record.update!(
        usage_attributes(response.usage, price, record).merge(
          status: response.refused? ? "refused" : "succeeded", provider_request_id: response.request_id,
          retry_count: attempt - 1, duration_ms: elapsed_ms(started), finished_at: Time.current
        )
      )
      remember(request, record, response)
      log(record)
      Result.new(output: response.output, refusal: response.refusal, cached: false, record: record)
    end

    def failed(record, error, price, attempt, started)
      usage = error.respond_to?(:usage) ? error.usage : nil
      attributes = usage ? usage_attributes(usage, price, record) : { estimated_cost: 0, cost_basis: "none" }
      record.update!(
        attributes.merge(
          status: "failed", retry_count: [ attempt - 1, 0 ].max, duration_ms: elapsed_ms(started), finished_at: Time.current,
          provider_request_id: (error.request_id if error.respond_to?(:request_id)),
          error: {
            "class" => error.class.name, "message" => error.message.to_s.truncate(500),
            "code" => (error.code if error.respond_to?(:code)), "status" => (error.status if error.respond_to?(:status))
          }.compact
        )
      )
      log(record)
    end

    # Without reported usage the reservation stands in: the call was answered
    # and therefore billed, and the books must not show it as free.
    def usage_attributes(usage, price, record)
      return { estimated_cost: record.reserved_cost, cost_basis: "reservation" } unless usage

      {
        input_tokens: usage.input_tokens, cached_input_tokens: usage.cached_input_tokens, cache_write_tokens: usage.cache_write_tokens,
        output_tokens: usage.output_tokens, reasoning_tokens: usage.reasoning_tokens, usage: usage.raw,
        estimated_cost: Cost.for_usage(price, usage), cost_basis: "usage"
      }
    end

    # A refusal is remembered too: the same request would be refused, and
    # billed, again.
    def remember(request, record, response)
      AiResult.create_or_find_by!(fingerprint: record.fingerprint) do |result|
        result.assign_attributes(
          provider: request.provider, model: request.model, purpose: request.purpose, prompt_version: request.prompt_version,
          output: response.output, refusal: response.refusal, ai_request: record
        )
      end
    end

    def from_cache(request, cached, fingerprint, product)
      now = Time.current
      record = AiRequest.create!(
        record_attributes(request, fingerprint).merge(
          product: product, run_key: @run_key, status: "cached", estimated_cost: 0, cost_basis: "none",
          started_at: now, finished_at: now, duration_ms: 0
        )
      )
      log(record)
      Result.new(output: cached.output, refusal: cached.refusal.presence, cached: true, record: record)
    end

    def record_attributes(request, fingerprint)
      { provider: request.provider, model: request.model, purpose: request.purpose, prompt_version: request.prompt_version, fingerprint: fingerprint }
    end

    def log(record)
      EventLog.info(
        "ai.request", purpose: record.purpose, model: record.model, status: record.status, product: record.product_id, run: record.run_key,
        input_tokens: record.input_tokens, output_tokens: record.output_tokens, cost: record.estimated_cost&.to_s("F"),
        duration_ms: record.duration_ms, retries: record.retry_count, error: record.error&.dig("class")
      )
    end

    def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    def elapsed_ms(started) = ((monotonic - started) * 1000).round
  end
end
