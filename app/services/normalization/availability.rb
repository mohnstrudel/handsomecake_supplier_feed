module Normalization
  # Maps supplier vocabulary and schema.org availability URLs to a fixed set.
  module Availability
    VALUES = %w[preorder in_stock out_of_stock discontinued unknown].freeze

    PATTERNS = {
      "discontinued" => /discontinued|no longer available/,
      "out_of_stock" => /out[\s_-]*of[\s_-]*stock|sold[\s_-]*out|unavailable|not\s+(?:currently\s+|yet\s+)?available|not\s+in\s+stock/,
      "preorder" => /pre[\s_-]*order|pre[\s_-]*sale|back[\s_-]*order/,
      "in_stock" => /in[\s_-]*stock|ready\s+to\s+ship|available/
    }.freeze

    module_function

    def normalize(value)
      text = Text.matchable(value)
      return "unknown" if text.empty?

      PATTERNS.each { |status, pattern| return status if text.match?(pattern) }
      "unknown"
    end
  end
end
