module Stock
  # How many units of a variant the shop should offer: the owner's stock
  # rule (2026-12-08) as arithmetic, and nothing else. Integers in, a
  # decision out; no database, no shop, no supplier, no time.
  #
  #   Stock::Policy.call(purchased: 3, offered: 2, available: 1, supplier: state)
  #   # => #<data Decision target=2, reason="own_goods", ...>
  #
  # purchased: the units the owner bought for the variant and that count
  #   (Stock::Ledger); offered: what the import offered (the sum of
  #   stock_entries); available: what the shop has now, nil when unknown;
  #   supplier: a Stock::SupplierState; may_refill: whether a refill from the
  #   supplier may be written now (a fresh reading of the listing, a plan
  #   nothing blocks).
  #
  # What was sold is what the import offered less what the shop has. A sale
  # counts against the owner's own units first: after one sale, three bought
  # units leave two. A unit that came back into the shop (a return, or a
  # person who raised the number) makes nothing sold, never something bought.
  #
  # * Own units left: they are what the shop offers, whatever the supplier
  #   says ("X is the new two").
  # * None left, the supplier delivers: up to the cap (2, or fewer where the
  #   supplier states fewer). A refill only once nothing is on offer, and
  #   more than the cap is cut back.
  # * None left, the supplier sold out: 0.
  # * A listing that closed or is gone is not sold out: the stock stays and
  #   is not refilled until a person says it is sold out or the listing
  #   shows again. An unknown supplier state changes nothing either.
  #
  # target nil: leave the shop's number alone.
  module Policy
    CAP = 2

    Decision = Data.define(:target, :reason, :own, :sold) do
      def leaves? = target.nil?
      # Whether reaching the target needs a write, from what the shop has.
      def write?(available) = !target.nil? && !available.nil? && target != available
      def raises?(available) = write?(available) && target > available
      def lowers?(available) = write?(available) && target < available
    end

    # reason => what it means, for a person (docs/SHOPIFY.md).
    REASONS = {
      "own_goods" => "the owner's own units",
      "refill" => "nothing on offer and the supplier delivers: refilled",
      "refill_waits" => "a refill is due and waits for a fresh reading of the listing or a plan nothing blocks",
      "on_offer" => "on offer, and the supplier delivers",
      "cut_back" => "more on offer than the supplier's units allow",
      "nothing_to_offer" => "the supplier's units are not enough to offer this variant",
      "sold_out" => "the supplier sold out",
      "listing_closed" => "the listing closed or is gone: the stock stays and is not refilled",
      "supplier_unknown" => "what the supplier has is not known",
      "not_read" => "what the shop has is not known"
    }.freeze

    module_function

    def call(purchased:, offered:, available:, supplier:, cap: CAP, may_refill: true)
      integers!(purchased: purchased, offered: offered, cap: cap)
      integers!(available: available) unless available.nil?
      return decision(nil, "not_read") if available.nil?

      sold = [ offered - available, 0 ].max
      own = purchased - sold
      return decision(own, "own_goods", own, sold) if own.positive?

      case supplier.kind
      when :sold_out then decision(available.positive? ? 0 : available, "sold_out", own, sold)
      when :closed then decision(nil, "listing_closed", own, sold)
      when :can_deliver then delivering(available, limit(cap, supplier.quantity), may_refill, own, sold)
      else decision(nil, "supplier_unknown", own, sold)
      end
    end

    # The starting stock of a variant the shop does not have yet: what the
    # same rule gives for nothing bought, nothing offered and nothing there.
    def starting(supplier, cap: CAP) = call(purchased: 0, offered: 0, available: 0, supplier: supplier, cap: cap)

    def delivering(available, limit, may_refill, own, sold)
      if available > limit then decision(limit, "cut_back", own, sold)
      elsif available.positive? then decision(available, "on_offer", own, sold)
      elsif limit.zero? then decision(available, "nothing_to_offer", own, sold)
      elsif may_refill then decision(limit, "refill", own, sold)
      else decision(nil, "refill_waits", own, sold)
      end
    end

    def limit(cap, stated) = stated.nil? ? cap : [ cap, [ stated, 0 ].max ].min

    def decision(target, reason, own = nil, sold = nil) = Decision.new(target: target, reason: reason, own: own, sold: sold)

    def integers!(**values)
      values.each { |name, value| raise ArgumentError, "#{name} must be an Integer, not #{value.class}" unless value.is_a?(Integer) }
    end
  end
end
