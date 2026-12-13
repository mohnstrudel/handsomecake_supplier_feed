require "rails_helper"

# The owner's stock rule (2026-12-08; a closed or gone listing like sold
# out, 2026-12-11, confirmed 2026-12-13) as numbers: what the shop should
# offer of a variant, from what was bought, offered, is there now and what
# the supplier says.
RSpec.describe Stock::Policy do
  def supplier(kind = :can_deliver, quantity: nil, successor_proposed: false)
    Stock::SupplierState.new(kind: kind, quantity: quantity, read_at: Time.current, detail: nil, successor_proposed: successor_proposed)
  end
  def decide(purchased: 0, offered: 2, available: 2, state: supplier, may_refill: true)
    described_class.call(purchased: purchased, offered: offered, available: available, supplier: state, may_refill: may_refill)
  end

  def outcome(**options) = decide(**options).then { |decision| [ decision.target, decision.reason ] }

  describe "the owner's examples" do
    it "keeps 2 on offer while nothing is bought and the supplier delivers" do
      expect(outcome(offered: 2, available: 2)).to eq([ 2, "on_offer" ])
    end

    it "refills to 2 once both are sold and the supplier delivers, not earlier" do
      expect(outcome(offered: 2, available: 1)).to eq([ 1, "on_offer" ])
      expect(decide(offered: 2, available: 1).write?(1)).to be(false)
      expect(outcome(offered: 2, available: 0)).to eq([ 2, "refill" ])
    end

    it "counts a sale before a purchase against it: one sold, three bought, two left" do
      decision = decide(purchased: 3, offered: 2, available: 1)
      expect([ decision.target, decision.reason, decision.sold, decision.own ]).to eq([ 2, "own_goods", 1, 2 ])
      expect(decision.raises?(1)).to be(true)
    end

    it "stays with the own units once they are on offer, and refills 2 after the last is sold" do
      # three bought, one sold before; raised to 2 (offered 2 + 1 = 3)
      expect(outcome(purchased: 3, offered: 3, available: 2)).to eq([ 2, "own_goods" ])
      expect(outcome(purchased: 3, offered: 3, available: 1)).to eq([ 1, "own_goods" ])
      expect(outcome(purchased: 3, offered: 3, available: 0)).to eq([ 2, "refill" ])
    end

    it "makes the bought units the new two" do
      expect(outcome(purchased: 5, offered: 2, available: 2)).to eq([ 5, "own_goods" ])
      expect(outcome(purchased: 1, offered: 2, available: 2)).to eq([ 1, "own_goods" ])
    end

    it "offers the bought units when the supplier sold out, and nothing after them" do
      sold_out = supplier(:sold_out)
      expect(outcome(purchased: 3, offered: 2, available: 2, state: sold_out)).to eq([ 3, "own_goods" ])
      expect(outcome(purchased: 3, offered: 3, available: 0, state: sold_out)).to eq([ 0, "sold_out" ])
      expect(decide(purchased: 3, offered: 3, available: 0, state: sold_out).write?(0)).to be(false)
    end

    it "takes the offer to 0 when the supplier sold out and nothing was bought" do
      expect(outcome(offered: 2, available: 2, state: supplier(:sold_out))).to eq([ 0, "sold_out" ])
      expect(outcome(offered: 2, available: 1, state: supplier(:sold_out))).to eq([ 0, "sold_out" ])
    end

    it "offers no more than the supplier states: \"1 left\" is 1, not 2" do
      one_left = supplier(quantity: 1)
      expect(outcome(offered: 2, available: 0, state: one_left)).to eq([ 1, "refill" ])
      expect(outcome(offered: 2, available: 2, state: one_left)).to eq([ 1, "cut_back" ])
      expect(outcome(offered: 2, available: 1, state: one_left)).to eq([ 1, "on_offer" ])
    end

    it "does not take an unknown supplier state for sold out" do
      expect(outcome(offered: 2, available: 2, state: supplier(:unknown))).to eq([ nil, "supplier_unknown" ])
      expect(outcome(offered: 2, available: 0, state: supplier(:unknown))).to eq([ nil, "supplier_unknown" ])
    end

    # The owner's rule changed (2026-12-11, confirmed 2026-12-13): a closed
    # or gone listing no longer keeps its stock; it is treated like sold out.
    it "takes the offer of a closed or gone listing to 0, like sold out, and has nothing to write at 0" do
      expect(outcome(offered: 2, available: 2, state: supplier(:closed))).to eq([ 0, "listing_closed" ])
      expect(outcome(offered: 2, available: 1, state: supplier(:closed))).to eq([ 0, "listing_closed" ])
      expect(decide(offered: 2, available: 2, state: supplier(:closed)).lowers?(2)).to be(true)
      expect(outcome(offered: 2, available: 0, state: supplier(:closed))).to eq([ 0, "listing_closed" ])
      expect(decide(offered: 2, available: 0, state: supplier(:closed)).write?(0)).to be(false)
      expect(decide(offered: 2, available: -1, state: supplier(:closed)).write?(-1)).to be(false)
    end

    it "offers the owner's own units at a closed or gone listing, and nothing after them" do
      closed = supplier(:closed)
      expect(outcome(purchased: 3, offered: 2, available: 2, state: closed)).to eq([ 3, "own_goods" ])
      expect(outcome(purchased: 3, offered: 2, available: 1, state: closed)).to eq([ 2, "own_goods" ])
      expect(outcome(purchased: 3, offered: 3, available: 0, state: closed)).to eq([ 0, "listing_closed" ])
    end

    it "lowers a closed listing also where a refill may not be written now" do
      expect(outcome(offered: 2, available: 2, state: supplier(:closed), may_refill: false)).to eq([ 0, "listing_closed" ])
    end

    describe "while a successor listing is proposed" do
      it "leaves the stock of a closed or sold-out listing alone and does not refill it" do
        %i[closed sold_out].each do |kind|
          held = supplier(kind, successor_proposed: true)
          expect(outcome(offered: 2, available: 2, state: held)).to eq([ nil, "successor_proposed" ])
          expect(outcome(offered: 2, available: 0, state: held)).to eq([ nil, "successor_proposed" ])
          expect(decide(offered: 2, available: 2, state: held).write?(2)).to be(false)
        end
      end

      it "offers the owner's own units all the same" do
        expect(outcome(purchased: 3, offered: 2, available: 2, state: supplier(:closed, successor_proposed: true))).to eq([ 3, "own_goods" ])
        expect(outcome(purchased: 3, offered: 2, available: 1, state: supplier(:sold_out, successor_proposed: true))).to eq([ 2, "own_goods" ])
      end

      it "holds nothing that delivers or is not known" do
        expect(outcome(offered: 2, available: 0, state: supplier(successor_proposed: true))).to eq([ 2, "refill" ])
        expect(outcome(offered: 2, available: 2, state: supplier(:unknown, successor_proposed: true))).to eq([ nil, "supplier_unknown" ])
      end
    end

    it "applies the rule again once the supplier delivers again" do
      expect(outcome(offered: 2, available: 0, state: supplier(:sold_out))).to eq([ 0, "sold_out" ])
      expect(outcome(offered: 2, available: 0)).to eq([ 2, "refill" ])
    end
  end

  describe "boundaries" do
    it "leaves the shop's number alone when it is not known" do
      decision = decide(available: nil)
      expect([ decision.target, decision.reason, decision.write?(nil) ]).to eq([ nil, "not_read", false ])
    end

    it "keeps a sale without a change at the supplier as it is" do
      expect(outcome(offered: 4, available: 1)).to eq([ 1, "on_offer" ])
    end

    it "cuts back when the supplier states fewer units than are on offer" do
      expect(outcome(offered: 2, available: 2, state: supplier(quantity: 1))).to eq([ 1, "cut_back" ])
    end

    it "takes a stated 0 for nothing to offer" do
      expect(outcome(offered: 2, available: 2, state: supplier(quantity: 0))).to eq([ 0, "cut_back" ])
      expect(outcome(offered: 2, available: 0, state: supplier(quantity: 0))).to eq([ 0, "nothing_to_offer" ])
    end

    it "cuts an offer above the cap back that nobody bought (a number raised by hand)" do
      expect(outcome(offered: 2, available: 5)).to eq([ 2, "cut_back" ])
    end

    it "makes nothing bought out of a unit that came back" do
      # offered 2, the shop has 3: one came back or was added by hand
      decision = decide(purchased: 0, offered: 2, available: 3)
      expect([ decision.sold, decision.own, decision.target ]).to eq([ 0, 0, 2 ])
    end

    it "counts a purchase after several sales against them" do
      # 4 offered (start and one refill), 3 sold, then 3 bought: nothing of them left
      expect(outcome(purchased: 3, offered: 4, available: 1)).to eq([ 1, "on_offer" ])
      # 5 bought: two of them left
      expect(outcome(purchased: 5, offered: 4, available: 1)).to eq([ 2, "own_goods" ])
    end

    it "waits with a refill that may not be written now" do
      decision = decide(offered: 2, available: 0, may_refill: false)
      expect([ decision.target, decision.reason ]).to eq([ nil, "refill_waits" ])
      # lowering and the own units need no fresh reading
      expect(outcome(offered: 2, available: 2, state: supplier(:sold_out), may_refill: false)).to eq([ 0, "sold_out" ])
      expect(outcome(purchased: 3, offered: 2, available: 2, may_refill: false)).to eq([ 3, "own_goods" ])
    end

    it "leaves an oversold variant of a sold-out supplier as it is" do
      expect(decide(offered: 2, available: -1, state: supplier(:sold_out)).write?(-1)).to be(false)
    end

    it "gives the starting stock by the same rule" do
      expect(described_class.starting(supplier).target).to eq(2)
      expect(described_class.starting(supplier(quantity: 1)).target).to eq(1)
      expect(described_class.starting(supplier(:sold_out)).target).to eq(0)
      expect(described_class.starting(supplier(:unknown)).target).to be_nil
      expect(described_class.starting(supplier(:closed)).target).to be_nil
    end

    # A product is not created for a listing that closed (decision 4 of
    # #51's plan): where the rule gives a product the shop has 0, a new one
    # gets no starting stock and stops (stock_undecided).
    it "gives no starting stock for a closed or gone listing, although the rule gives 0 for one the shop has" do
      decision = described_class.starting(supplier(:closed))
      expect([ decision.target, decision.reason ]).to eq([ nil, "listing_closed" ])
      expect(outcome(offered: 0, available: 0, state: supplier(:closed))).to eq([ 0, "listing_closed" ])
    end

    it "takes integers only" do
      expect { decide(available: 1.0) }.to raise_error(ArgumentError, /Integer/)
      expect { decide(purchased: BigDecimal("1")) }.to raise_error(ArgumentError, /Integer/)
    end
  end
end
