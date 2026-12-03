require "bigdecimal"
require "bigdecimal/util"

module Normalization
  # Money parsing with exact decimals. Floats are never used for prices: Float
  # inputs are converted through their shortest string representation.
  module Currency
    Amount = Data.define(:amount, :currency, :raw) do
      def to_s = amount.to_s("F")
    end

    CODES = %w[USD EUR GBP JPY CNY AUD CAD HKD SGD CHF NZD KRW TWD].freeze
    ALIASES = { "RMB" => "CNY", "US$" => "USD", "$" => "USD", "€" => "EUR", "£" => "GBP", "¥" => "JPY", "USDT" => nil }.freeze
    CODE_PATTERN = /(?<![A-Za-z])(#{(CODES + %w[RMB]).join('|')})(?![A-Za-z])/i
    NUMBER_PATTERN = /\d[\d.,]*/
    # "-609", "-$609", "$-609". A spaced dash ("Full price - 609USD") is a separator.
    NEGATIVE_PATTERN = /(?:\A|[\s(])[-−](?:[$€£¥]\s?)?\d|[$€£¥]\s?[-−]\d/
    UNSUPPORTED_PATTERN = /(?<![A-Za-z])USDT(?![A-Za-z])/i
    LIST_SEPARATOR = %r{\s*[/|;]\s*}

    module_function

    # "609USD", "$209.00", "USD 1,299.50", "609" -> Amount, or nil when the text
    # does not contain exactly one unambiguous number.
    def parse(text, default_currency: nil)
      raw = Text.squish(text.to_s.unicode_normalize(:nfkc))
      return nil if raw.empty?

      numbers = raw.scan(NUMBER_PATTERN)
      return nil unless numbers.size == 1
      # A negative amount is not a price.
      return nil if raw.match?(NEGATIVE_PATTERN)

      amount = decimal(numbers.first)
      return nil if amount.nil? || amount.negative?

      # A currency the text names but we do not support must not silently become the default.
      fallback = raw.match?(UNSUPPORTED_PATTERN) ? nil : code(default_currency)
      Amount.new(amount: amount, currency: currency_in(raw) || fallback, raw: raw)
    end

    # "239USD/349USD" -> [Amount, Amount]. Returns [] if any element is unreadable,
    # because a partially parsed price list cannot be mapped to variants reliably.
    def parse_list(text, default_currency: nil)
      raw = Text.squish(text.to_s.unicode_normalize(:nfkc))
      return [] if raw.empty?

      parts = raw.split(LIST_SEPARATOR).map { |part| parse(part, default_currency: default_currency) }
      return [] if parts.any?(&:nil?)

      shared = parts.filter_map(&:currency).first
      parts.map { |part| part.currency ? part : part.with(currency: shared) }
    end

    def decimal(value)
      case value
      when nil then nil
      when BigDecimal then value
      when Integer then BigDecimal(value)
      when Float then value.finite? ? BigDecimal(value.to_s) : nil
      else decimal_from_string(value.to_s)
      end
    end

    def code(value)
      candidate = value.to_s.strip.upcase
      return nil if candidate.empty?

      candidate = ALIASES.fetch(candidate, candidate)
      CODES.include?(candidate) ? candidate : nil
    end

    def currency_in(text)
      if (match = text.match(CODE_PATTERN))
        return code(match[1])
      end

      symbol = ALIASES.keys.select { |key| key.match?(/[^A-Za-z]/) }.sort_by { |key| -key.length }.find { |key| text.include?(key) }
      symbol ? ALIASES[symbol] : nil
    end

    def format(amount)
      amount.nil? ? nil : Kernel.format("%.2f", amount.round(2))
    end

    def decimal_from_string(string)
      text = string.strip.delete(" ")
      return nil unless text.match?(/\A\d[\d.,]*\z/)

      text = text.sub(/[.,]+\z/, "")
      normalized =
        if text.include?(",") && text.include?(".")
          text.rindex(",") > text.rindex(".") ? text.delete(".").tr(",", ".") : text.delete(",")
        elsif text.include?(",")
          text.match?(/\A\d{1,3}(,\d{3})+\z/) ? text.delete(",") : (text.count(",") == 1 ? text.tr(",", ".") : nil)
        else
          text.count(".") > 1 ? (text.match?(/\A\d{1,3}(\.\d{3})+\z/) ? text.delete(".") : nil) : text
        end
      normalized ? BigDecimal(normalized) : nil
    rescue ArgumentError
      nil
    end
  end
end
