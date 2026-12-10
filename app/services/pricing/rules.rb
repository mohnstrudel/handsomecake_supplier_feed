module Pricing
  # The owner's price rules as numbers. A change here is a change of the
  # business rule: bump VERSION with it, so that every stored calculation
  # says which rules produced it.
  module Rules
    VERSION = "2026-12-07.1".freeze

    # The supplier's full price is the basis, in this currency.
    BASIS_CURRENCY = "USD".freeze
    # A variant below this full price is not imported.
    MINIMUM_USD = 50
    # From this full price on a person sets the price.
    MANUAL_FROM_USD = 1_000

    # Added to the goods price in EUR, once per variant sold.
    GOODS_FLAT_EUR = 30
    # The goods price is 69 % of its net sales share: 31 % go to freelancer
    # (8), advertising (3), fees (5), cancellations (5) and profit (10).
    GOODS_SHARE = Rational(69, 100)
    SHIPPING_SHARE = Rational(62, 100)
    # German VAT, applied to the whole net sum.
    VAT = Rational(119, 100)

    # Shipping cost in EUR by full price in USD: [ from, below, cost ].
    SHIPPING_TIERS = [
      [ 50, 200, 50 ],
      [ 200, 300, 100 ],
      [ 300, 500, 150 ],
      [ 500, 700, 250 ],
      [ 700, 1_000, 350 ]
    ].freeze

    # The gross price is rounded up to a multiple of ROUND_TO, then one of
    # SURCHARGES is added. Which one is drawn once per variant and kept.
    ROUND_TO = 10
    SURCHARGES = [ 0, 5, 15, 20 ].freeze

    module_function

    # nil when no tier covers the price.
    def shipping_cost_eur(full_price_usd)
      tier = SHIPPING_TIERS.find { |from, below, _cost| full_price_usd >= from && full_price_usd < below }
      tier&.last
    end
  end
end
