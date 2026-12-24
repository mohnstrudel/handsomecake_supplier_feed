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
  # * None left, a successor listing is proposed for the product while its
  #   listing is sold out or closed (Stock::SupplierState#successor_proposed):
  #   the stock stays and is not refilled until the proposal is decided
  #   (owner, 2026-12-13: nothing is lowered while a successor is proposed).
  # * None left, the supplier sold out: 0.
  # * None left, the listing closed or is gone: 0, like sold out (owner,
  #   2026-12-11, confirmed 2026-12-13; it replaces the decision of
  #   2026-12-10, under which such a listing kept its stock until a person
  #   said it was sold out). Nobody has to say so.
  # * An unknown supplier state (a reading that failed among them) changes
  #   nothing.
  #
  # target nil: leave the shop's number alone.
  module Policy
    CAP = 2
    # Which states a proposed successor holds: a listing sold out or closed
    # (decision 1 of #51's plan, 2026-12-13). One that delivers or is not
    # known is never held: the rule for it lowers nothing anyway.
    HELD = %i[sold_out closed].freeze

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
      "listing_closed" => "the listing closed or is gone: like sold out",
      "successor_proposed" => "a successor listing is proposed: the stock stays and is not refilled until that is decided",
      "put_back" => "the stock is given back: what the app had changed is undone",
      "answer_open" => "the shop did not answer the last write: its number has to be read first",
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

      return decision(nil, "successor_proposed", own, sold) if held?(supplier)

      case supplier.kind
      when :sold_out then decision(available.positive? ? 0 : available, "sold_out", own, sold)
      when :closed then decision(available.positive? ? 0 : available, "listing_closed", own, sold)
      when :can_deliver then delivering(available, limit(cap, supplier.quantity), may_refill, own, sold)
      else decision(nil, "supplier_unknown", own, sold)
      end
    end

    # The starting stock of a variant the shop does not have yet: what the
    # same rule gives for nothing bought, nothing offered and nothing there.
    # Not for a listing that closed or is gone: the rule would give 0 there,
    # and no product is created for a listing that closed (decision 4 of
    # #51's plan, 2026-12-13): there is no starting stock, and the plan stops
    # (stock_undecided).
    def starting(supplier, cap: CAP)
      return decision(nil, "listing_closed") if supplier.closed?

      call(purchased: 0, offered: 0, available: 0, supplier: supplier, cap: cap)
    end

    # The undo of a take-over (Imports::Decisions#give_stock_back): what the
    # shop had when the stock was taken over less what was sold since. No
    # rule of the supplier's and no own unit counts any more. Never more than
    # the shop had, also where somebody raised the number meanwhile: a sale
    # behind such a number is not seen, and one unit too few harms less than
    # one sold that nobody has.
    def put_back(had:, offered:, available:)
      integers!(had: had, offered: offered)
      return decision(nil, "not_read") if available.nil?

      integers!(available: available)
      sold = [ offered - available, 0 ].max
      decision([ had - sold, 0 ].max, "put_back", nil, sold)
    end

    # A write was sent and the shop's answer is not known: nothing is written
    # before a reading said more (ShopVariant#stock_unanswered?).
    def unanswered = decision(nil, "answer_open")

    def held?(supplier) = supplier.successor_proposed && HELD.include?(supplier.kind)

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
