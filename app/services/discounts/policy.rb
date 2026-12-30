module Discounts
  # The owner's rule for a discount (2026-12-10; docs/SHOPIFY.md,
  # "Discounts"): what the maintenance run writes for one variant of the
  # shop. Numbers in, a decision out; no database, no request.
  #
  # amount: what a person entered. on: whether the discount holds today
  # (Discount#on?). written_regular, written_sale: what a run wrote and
  # recorded, nil where no run wrote it yet. shop_price, shop_compare_at:
  # what the shop has now (a compare-at price of nil: none). plan_price:
  # the plan's price, given only for a product the import created whose
  # plan nothing blocks and has a row for the variant.
  #
  # The regular price of a product the import created follows the plan
  # upward and never falls, and the same amount comes off it; where the plan
  # rose meanwhile, the end puts the plan's price in place. That of a
  # product the shop had is the shop's price when the discount starts; the
  # run records it and puts it back. What the run did not write is never
  # overwritten, and a compare-at price the shop had is not replaced: the
  # run stops for that variant and says so.
  module Policy
    module_function

    # intent: "start", "follow" or "end" where the discount wants a write,
    # nil where it wants none. stop: the code of the note where the run
    # leaves the variant's price alone instead, nil where it may write.
    # regular: the regular price the decision rests on, where one is
    # known. price, compare_at: what to write; a compare_at of nil removes
    # the compare-at price.
    Decision = Data.define(:intent, :stop, :regular, :price, :compare_at) do
      def write? = !intent.nil? && stop.nil?
    end

    STOPS = %w[compare_at_in_shop discount_changed_in_shop discount_not_below_price].freeze

    def call(amount:, on:, shop_price:, shop_compare_at:, written_regular: nil, written_sale: nil, plan_price: nil)
      amount, shop_price, shop_compare_at, written_regular, written_sale, plan_price = decimals!(amount, shop_price, shop_compare_at, written_regular, written_sale, plan_price)
      raise ArgumentError, "a discount is an amount above 0 with at most two decimals" unless amount&.positive? && (amount * 100).frac.zero?
      raise ArgumentError, "the shop's price is needed" if shop_price.nil?
      raise ArgumentError, "a run records both prices or neither" unless written_regular.nil? == written_sale.nil?

      return first(amount, on, shop_price, shop_compare_at, plan_price) if written_regular.nil?
      return stopped(on ? "follow" : "end", "discount_changed_in_shop", written_regular) unless shop_price == written_sale && shop_compare_at == written_regular

      regular = [ plan_price, written_regular ].compact.max
      return Decision.new(intent: "end", stop: nil, regular: regular, price: regular, compare_at: nil) unless on
      return stopped("follow", "discount_not_below_price", regular) if amount >= regular
      return none if regular == written_regular && regular - amount == written_sale

      sale("follow", regular, amount)
    end

    # What the shop's prices say of a write whose answer was lost
    # (Discount#sent): "arrived" where they are exactly what was sent,
    # "not_arrived" where they are exactly what the shop had before, and
    # "unclear" for anything else.
    def answer(sent, shop_price:, shop_compare_at:)
      has = decimals!(shop_price, shop_compare_at)
      amounts = ->(*keys) { sent.values_at(*keys).map { |amount| amount && BigDecimal(amount) } }
      return "arrived" if has == amounts.call("price", "compare_at")

      has == amounts.call("from_price", "from_compare_at") ? "not_arrived" : "unclear"
    end

    # A discount no run wrote yet.
    def first(amount, on, shop_price, shop_compare_at, plan_price)
      return none unless on
      return stopped("start", "compare_at_in_shop", nil) unless shop_compare_at.nil?

      regular = [ plan_price, shop_price ].compact.max
      return stopped("start", "discount_not_below_price", regular) if amount >= regular

      sale("start", regular, amount)
    end

    def sale(intent, regular, amount) = Decision.new(intent: intent, stop: nil, regular: regular, price: regular - amount, compare_at: regular)
    def stopped(intent, code, regular) = Decision.new(intent: intent, stop: code, regular: regular, price: nil, compare_at: nil)
    def none = Decision.new(intent: nil, stop: nil, regular: nil, price: nil, compare_at: nil)

    # Money is BigDecimal (rule 3): an Integer is taken as one, a Float is refused.
    def decimals!(*values)
      values.map do |value|
        case value
        when nil, BigDecimal then value
        when Integer then BigDecimal(value)
        else raise ArgumentError, "money is a BigDecimal, not #{value.class}"
        end
      end
    end
  end
end
