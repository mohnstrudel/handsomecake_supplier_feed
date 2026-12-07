module Normalization
  # A stock quantity as a supplier states it: a whole number, zero included.
  # Everything else (nothing, "many", a negative number, a fraction) is nil,
  # which means "not stated". It is never turned into zero.
  module Quantity
    MAX = 1_000_000

    module_function

    def parse(value)
      number =
        case value
        when Integer then value
        when String then value.strip.match?(/\A\d{1,7}\z/) ? value.strip.to_i : nil
        end
      number if number && number.between?(0, MAX)
    end
  end
end
