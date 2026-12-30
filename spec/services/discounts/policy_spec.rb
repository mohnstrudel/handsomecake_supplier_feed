require "rails_helper"

# The owner's rule for a discount (2026-12-10) as numbers: what the
# maintenance run writes for one variant, from the amount, what a run
# wrote, what the shop has and, for a product the import created, the
# plan's price.
RSpec.describe Discounts::Policy do
  def d(value) = BigDecimal(value)

  def decide(amount: d("50"), on: true, shop_price: d("1520"), shop_compare_at: nil, written: nil, plan_price: nil)
    described_class.call(amount: amount, on: on, shop_price: shop_price, shop_compare_at: shop_compare_at,
                         written_regular: written&.first, written_sale: written&.last, plan_price: plan_price)
  end

  def outcome(**options) = decide(**options).then { |decision| [ decision.intent, decision.stop, decision.price, decision.compare_at ] }

  describe "a discount no run wrote yet" do
    it "writes nothing while it is not on, whatever the shop has" do
      expect(outcome(on: false)).to eq([ nil, nil, nil, nil ])
      expect(outcome(on: false, shop_compare_at: d("1600"))).to eq([ nil, nil, nil, nil ])
      expect(decide(on: false).write?).to be(false)
    end

    it "does not replace a compare-at price the shop has" do
      expect(outcome(shop_compare_at: d("1600"))).to eq([ "start", "compare_at_in_shop", nil, nil ])
      expect(decide(shop_compare_at: d("1600")).write?).to be(false)
    end

    it "starts from the shop's price without a plan's price: a product the shop had" do
      decision = decide(shop_price: d("455"), amount: d("55.50"))

      expect([ decision.intent, decision.regular, decision.price, decision.compare_at ]).to eq([ "start", d("455"), d("399.50"), d("455") ])
      expect(decision.write?).to be(true)
    end

    it "starts from the plan's price where it is above the shop's, from the shop's otherwise" do
      expect(outcome(plan_price: d("1600"), shop_price: d("1520"))).to eq([ "start", nil, d("1550"), d("1600") ])
      expect(outcome(plan_price: d("1520"), shop_price: d("1520"))).to eq([ "start", nil, d("1470"), d("1520") ])
      expect(outcome(plan_price: d("1400"), shop_price: d("1520"))).to eq([ "start", nil, d("1470"), d("1520") ])
    end

    it "stops where the amount is not below the regular price" do
      expect(outcome(amount: d("1520"))).to eq([ "start", "discount_not_below_price", nil, nil ])
      expect(outcome(amount: d("2000"))).to eq([ "start", "discount_not_below_price", nil, nil ])
      expect(decide(amount: d("1520")).regular).to eq(d("1520"))
      expect(outcome(amount: d("1519.99"))).to eq([ "start", nil, d("0.01"), d("1520") ])
      expect(outcome(amount: d("1520"), plan_price: d("1600"))).to eq([ "start", nil, d("80"), d("1600") ])
    end
  end

  describe "a discount a run wrote" do
    let(:written) { [ d("1520"), d("1470") ] }
    let(:as_written) { { shop_price: d("1470"), shop_compare_at: d("1520"), written: written } }

    it "stops where the shop's price or compare-at price is not what the run wrote, whether on or over" do
      expect(outcome(shop_price: d("1450"), shop_compare_at: d("1520"), written: written)).to eq([ "follow", "discount_changed_in_shop", nil, nil ])
      expect(outcome(shop_price: d("1470"), shop_compare_at: d("1600"), written: written)).to eq([ "follow", "discount_changed_in_shop", nil, nil ])
      expect(outcome(shop_price: d("1470"), shop_compare_at: nil, written: written)).to eq([ "follow", "discount_changed_in_shop", nil, nil ])
      expect(outcome(shop_price: d("1520"), shop_compare_at: nil, written: written, on: false)).to eq([ "end", "discount_changed_in_shop", nil, nil ])
      expect(decide(shop_price: d("1450"), shop_compare_at: d("1520"), written: written).regular).to eq(d("1520"))
    end

    it "writes nothing more while the regular price and the amount are the same" do
      expect(outcome(**as_written)).to eq([ nil, nil, nil, nil ])
      expect(outcome(**as_written, plan_price: d("1520"))).to eq([ nil, nil, nil, nil ])
    end

    it "follows a regular price that rose, with the same amount off it" do
      decision = decide(**as_written, plan_price: d("1600"))

      expect([ decision.intent, decision.regular, decision.price, decision.compare_at ]).to eq([ "follow", d("1600"), d("1550"), d("1600") ])
    end

    it "keeps the recorded regular price where the plan's fell below it" do
      expect(outcome(**as_written, plan_price: d("1400"))).to eq([ nil, nil, nil, nil ])
      expect(outcome(**as_written, plan_price: d("1400"), amount: d("70"))).to eq([ "follow", nil, d("1450"), d("1520") ])
    end

    it "writes another amount off the same regular price" do
      expect(outcome(**as_written, amount: d("70"))).to eq([ "follow", nil, d("1450"), d("1520") ])
    end

    it "stops where a changed amount is not below the regular price" do
      expect(outcome(**as_written, amount: d("1520"))).to eq([ "follow", "discount_not_below_price", nil, nil ])
      expect(outcome(**as_written, amount: d("1520"), plan_price: d("1600"))).to eq([ "follow", nil, d("80"), d("1600") ])
    end

    it "ends once it is not on: the higher of the recorded regular price and the plan's back, the compare-at price removed" do
      { nil => "1520", d("1400") => "1520", d("1600") => "1600" }.each do |plan_price, back|
        decision = decide(**as_written, on: false, plan_price: plan_price)
        expect([ decision.intent, decision.stop, decision.regular, decision.price, decision.compare_at ]).to eq([ "end", nil, d(back), d(back), nil ])
      end
      decision = decide(**as_written, on: false)
      expect(decision.write?).to be(true)
    end
  end

  describe "a write without an answer" do
    def answer(price, compare_at) = described_class.answer({ "price" => "1470.0", "compare_at" => "1520.0", "from_price" => "1520.0", "from_compare_at" => nil }, shop_price: d(price), shop_compare_at: compare_at && d(compare_at))

    it "arrived where the shop has exactly what was sent, did not where it has exactly what it had, and is a person's where it has anything else" do
      expect(answer("1470.00", "1520")).to eq("arrived")
      expect(answer("1520.00", nil)).to eq("not_arrived")
      expect([ answer("1470", nil), answer("1520", "1520"), answer("1470", "1521"), answer("1469.99", "1520") ].uniq).to eq([ "unclear" ])
    end
  end

  describe "its numbers" do
    it "refuses a Float anywhere, and takes an Integer as a decimal" do
      expect { decide(amount: 50.0) }.to raise_error(ArgumentError, /BigDecimal/)
      expect { decide(shop_price: 1520.0) }.to raise_error(ArgumentError, /BigDecimal/)
      expect { decide(plan_price: 1600.0) }.to raise_error(ArgumentError, /BigDecimal/)
      expect { decide(shop_compare_at: 1600.0) }.to raise_error(ArgumentError, /BigDecimal/)
      expect { decide(written: [ 1520.0, d("1470") ]) }.to raise_error(ArgumentError, /BigDecimal/)
      expect { decide(amount: "50") }.to raise_error(ArgumentError, /BigDecimal/)
      expect(outcome(amount: 50, shop_price: 1520)).to eq([ "start", nil, d("1470"), d("1520") ])
      expect(decide(amount: 50, shop_price: 1520).price).to be_a(BigDecimal)
    end

    it "takes an amount above 0 with at most two decimals, and needs the shop's price" do
      expect { decide(amount: d("0")) }.to raise_error(ArgumentError)
      expect { decide(amount: d("-5")) }.to raise_error(ArgumentError)
      expect { decide(amount: d("49.999")) }.to raise_error(ArgumentError)
      expect { decide(shop_price: nil) }.to raise_error(ArgumentError)
      expect { decide(written: [ d("1520"), nil ]) }.to raise_error(ArgumentError)
    end
  end
end
