# The shop's price calculation: deterministic, in exact arithmetic, from the
# supplier's full price in USD and the ECB reference rate. No model is
# involved, and no Float (AGENTS.md, rule 3).
module Pricing
  class Error < StandardError; end
  # The rate publisher's file could not be read as expected.
  class RateFeedError < Error; end
  # There is no reference rate recent enough to calculate with.
  class NoRateError < Error; end

  module_function

  # An exact fraction as a decimal with the given number of places, rounded
  # half up. Used only where a result is stored or shown.
  def decimal(rational, places)
    scaled = (rational.to_r * (10**places)).round(half: :up)
    BigDecimal("#{scaled}e-#{places}")
  end
end
