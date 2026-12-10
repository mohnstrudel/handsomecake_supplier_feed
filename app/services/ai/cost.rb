module Ai
  # The estimated cost of a call. BigDecimal throughout.
  #
  # The provider bills three kinds of input token at three rates (plain, read
  # from its prompt cache, written to its prompt cache) and reports the last
  # two as parts of the input count. Reasoning tokens are part of the output
  # count and are billed as output, so they are not added again.
  module Cost
    MILLION = BigDecimal("1000000")
    # A single token of the cheapest model costs 0.0000001 USD.
    SCALE = 8

    module_function

    def for_usage(price, usage)
      cached = [ usage.cached_input_tokens, 0 ].max
      written = [ usage.cache_write_tokens, 0 ].max
      plain = [ usage.input_tokens - cached - written, 0 ].max

      total = (plain * price.input_per_million) + (cached * price.cached_input_per_million) +
        (written * price.cache_write_per_million) + (usage.output_tokens * price.output_per_million)
      (total / MILLION).round(SCALE)
    end

    # The most a request can cost: every input token at the dearest input
    # rate and the answer as long as the request allows.
    def worst_case(price, input_tokens:, max_output_tokens:)
      input_rate = [ price.input_per_million, price.cache_write_per_million ].max
      total = (input_tokens * input_rate) + (max_output_tokens * price.output_per_million)
      (total / MILLION).round(SCALE, BigDecimal::ROUND_UP)
    end

    # "0.0123" for messages and reports, without a detour through Float.
    def format(amount, places = 4)
      whole, fraction = BigDecimal(amount.to_s).round(places).to_s("F").split(".")
      "#{whole}.#{fraction.to_s.ljust(places, '0')}"
    end
  end
end
