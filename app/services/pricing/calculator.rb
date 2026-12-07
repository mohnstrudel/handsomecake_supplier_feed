module Pricing
  # The sales price and the cost of one variant.
  #
  #   purchase_price_eur = full_price_usd / usd_per_eur + 30
  #   gross_price        = (purchase_price_eur / 0.69 + shipping_cost_eur / 0.62) * 1.19
  #   cost_per_item      = purchase_price_eur + shipping_cost_eur
  #
  # A gross price that is exactly a multiple of ten stays as it is. Any other
  # is rounded up to the next multiple of ten, and the variant's surcharge is
  # added. Everything is calculated in exact fractions: "exactly a multiple
  # of ten" has a meaning only without rounding on the way, and a division
  # by 0.69 does not end in decimals.
  module Calculator
    # status:
    #   :priced        price_eur and cost_per_item_eur are set
    #   :no_price      the supplier states no full price
    #   :below_minimum the full price is under Rules::MINIMUM_USD
    #   :manual_price  the full price is at or above Rules::MANUAL_FROM_USD
    #
    # purchase_price_eur and gross_price_eur are rounded to four places for
    # the record; the calculation itself used the exact values.
    Quote = Data.define(
      :status, :full_price_usd, :usd_per_eur, :purchase_price_eur, :shipping_cost_eur, :gross_price_eur,
      :rounded_up, :surcharge_eur, :price_eur, :cost_per_item_eur, :rules_version
    ) do
      def priced? = status == :priced
    end

    module_function

    # full_price_usd: BigDecimal or nil. usd_per_eur: BigDecimal, the USD one
    # EUR buys. surcharge_eur: the variant's own entry of Rules::SURCHARGES.
    def call(full_price_usd:, usd_per_eur:, surcharge_eur:)
      return quote(:no_price) if full_price_usd.nil?

      full_price = exact(full_price_usd, "full_price_usd")
      rate = exact(usd_per_eur, "usd_per_eur")
      raise ArgumentError, "full_price_usd must not be negative" if full_price.negative?
      raise ArgumentError, "usd_per_eur must be positive" unless rate.positive?
      raise ArgumentError, "surcharge_eur must be one of #{Rules::SURCHARGES.join(', ')}" unless Rules::SURCHARGES.include?(surcharge_eur)

      known = { full_price_usd: full_price_usd, usd_per_eur: usd_per_eur }
      return quote(:below_minimum, **known) if full_price < Rules::MINIMUM_USD

      purchase = full_price / rate + Rules::GOODS_FLAT_EUR
      return quote(:manual_price, **known, purchase_price_eur: Pricing.decimal(purchase, 4)) if full_price >= Rules::MANUAL_FROM_USD

      shipping = Rules.shipping_cost_eur(full_price)
      gross = (purchase / Rules::GOODS_SHARE + shipping / Rules::SHIPPING_SHARE) * Rules::VAT
      price, rounded_up = final_price(gross, surcharge_eur)

      quote(
        :priced, **known,
        purchase_price_eur: Pricing.decimal(purchase, 4), shipping_cost_eur: BigDecimal(shipping), gross_price_eur: Pricing.decimal(gross, 4),
        rounded_up: rounded_up, surcharge_eur: rounded_up ? surcharge_eur : 0, price_eur: BigDecimal(price),
        cost_per_item_eur: Pricing.decimal(purchase + shipping, 2)
      )
    end

    # [ price, whether it was rounded up ]
    def final_price(gross, surcharge_eur)
      return [ gross.to_i, false ] if (gross % Rules::ROUND_TO).zero?

      [ (gross / Rules::ROUND_TO).ceil * Rules::ROUND_TO + surcharge_eur, true ]
    end

    def quote(status, **values)
      Quote.new(**Quote.members.index_with { nil }.merge(values, status: status, rules_version: Rules::VERSION))
    end

    # Money and rates arrive as decimals. A Float would bring its binary
    # rounding into the price.
    def exact(value, name)
      raise ArgumentError, "#{name} must be a BigDecimal, an Integer or a Rational, not #{value.class}" unless [ BigDecimal, Integer, Rational ].any? { |type| value.is_a?(type) }

      value.to_r
    end
  end
end
