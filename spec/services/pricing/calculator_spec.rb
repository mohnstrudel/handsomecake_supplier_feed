require "rails_helper"

RSpec.describe Pricing::Calculator do
  def quote(full_price, rate: "1.10", surcharge: 0)
    full_price = BigDecimal(full_price) if full_price.is_a?(String)
    described_class.call(full_price_usd: full_price, usd_per_eur: BigDecimal(rate), surcharge_eur: surcharge)
  end

  describe "the formula" do
    it "converts with the reference rate, adds the flat amount and the shipping tier, and applies the shares and VAT" do
      result = quote("609", rate: "1.0865", surcharge: 15)

      expect(result).to be_priced
      expect(result.purchase_price_eur).to eq(BigDecimal("590.5154"))
      expect(result.shipping_cost_eur).to eq(BigDecimal("250"))
      expect(result.gross_price_eur).to eq(BigDecimal("1498.2638"))
      expect(result.price_eur).to eq(BigDecimal("1515"))
      expect(result.cost_per_item_eur).to eq(BigDecimal("840.52"))
      expect(result.rules_version).to eq(Pricing::Rules::VERSION)
    end

    it "matches a calculation by hand: 220 USD at 1.10" do
      # 220 / 1.10 + 30 = 230; (230 / 0.69 + 100 / 0.62) * 1.19 = 588.602...
      result = quote("220")

      expect(result.purchase_price_eur).to eq(BigDecimal("230"))
      expect(result.gross_price_eur).to eq(BigDecimal("588.6022"))
      expect(result.price_eur).to eq(BigDecimal("590"))
      expect(result.cost_per_item_eur).to eq(BigDecimal("330.00"))
    end

    it "returns decimals, never floats" do
      result = quote("249", rate: "1.0865", surcharge: 5)

      expect(result.to_h.values_at(:purchase_price_eur, :shipping_cost_eur, :gross_price_eur, :price_eur, :cost_per_item_eur)).to all(be_a(BigDecimal))
      expect(result.price_eur).to eq(BigDecimal("645"))
      expect(result.cost_per_item_eur).to eq(BigDecimal("359.18"))
    end

    it "does not round on the way: the cost is rounded once, at the end" do
      # 195 / 1.10 = 177.2727...; + 30 + 50 = 257.2727... -> 257.27
      expect(quote("195").cost_per_item_eur).to eq(BigDecimal("257.27"))
      # 100.01 / 1.10 = 90.91818...; + 30 + 50 = 170.91818... -> 170.92
      expect(quote("100.01").cost_per_item_eur).to eq(BigDecimal("170.92"))
    end

    it "applies no margin, VAT or price rounding to the cost" do
      result = quote("220")

      expect(result.cost_per_item_eur).to eq(result.purchase_price_eur + result.shipping_cost_eur)
    end

    it "refuses floats for money and rates" do
      expect { described_class.call(full_price_usd: 609.0, usd_per_eur: BigDecimal("1.1"), surcharge_eur: 0) }.to raise_error(ArgumentError, /full_price_usd must be a BigDecimal/)
      expect { described_class.call(full_price_usd: BigDecimal("609"), usd_per_eur: 1.1, surcharge_eur: 0) }.to raise_error(ArgumentError, /usd_per_eur must be a BigDecimal/)
    end

    it "refuses a rate that is not positive, a negative price and an unknown surcharge" do
      expect { quote("609", rate: "0") }.to raise_error(ArgumentError, /usd_per_eur must be positive/)
      expect { quote("-1") }.to raise_error(ArgumentError, /must not be negative/)
      expect { quote("609", surcharge: 10) }.to raise_error(ArgumentError, /surcharge_eur must be one of 0, 5, 15, 20/)
    end
  end

  describe "shipping tiers" do
    {
      "50" => 50, "199.99" => 50,
      "200" => 100, "299.99" => 100,
      "300" => 150, "499.99" => 150,
      "500" => 250, "699.99" => 250,
      "700" => 350, "999.99" => 350
    }.each do |full_price, shipping|
      it "charges #{shipping} EUR shipping for a full price of #{full_price} USD" do
        expect(quote(full_price).shipping_cost_eur).to eq(BigDecimal(shipping))
      end
    end

    it "moves to the next tier when an addon raises the full price" do
      statue = BigDecimal("195")
      addon = BigDecimal("25")

      expect(quote(statue).shipping_cost_eur).to eq(50)
      expect(quote(statue + addon).shipping_cost_eur).to eq(100)
      # The flat 30 EUR are part of the purchase price once, not once per part.
      expect(quote(statue + addon).purchase_price_eur).to eq(BigDecimal("230"))
    end
  end

  describe "the limits" do
    it "does not price a variant under 50 USD" do
      result = quote("49.99")

      expect(result.status).to eq(:below_minimum)
      expect(result.to_h.values_at(:price_eur, :cost_per_item_eur, :shipping_cost_eur, :purchase_price_eur)).to all(be_nil)
    end

    it "prices a variant of exactly 50 USD" do
      expect(quote("50")).to be_priced
    end

    it "prices the last cent under 1000 USD" do
      result = quote("999.99", rate: "1.0865")

      expect(result).to be_priced
      expect(result.price_eur).to eq(BigDecimal("2320"))
      expect(result.cost_per_item_eur).to eq(BigDecimal("1300.38"))
    end

    it "leaves a variant of 1000 USD or more to a person" do
      [ "1000", "1000.01", "2499" ].each do |full_price|
        result = quote(full_price)

        expect(result.status).to eq(:manual_price)
        expect(result.to_h.values_at(:price_eur, :cost_per_item_eur, :shipping_cost_eur, :gross_price_eur)).to all(be_nil)
        expect(result.purchase_price_eur).to be_a(BigDecimal)
      end
    end

    it "has no price without a full price, and never falls back to anything else" do
      result = described_class.call(full_price_usd: nil, usd_per_eur: BigDecimal("1.1"), surcharge_eur: 0)

      expect(result.status).to eq(:no_price)
      expect(result.price_eur).to be_nil
    end
  end

  # From 1000 USD on the rules name no shipping; a person enters it (owner, 2026-12-11, #48).
  describe "a shipping a person entered" do
    def entered(full_price, shipping, rate: "1.0865", surcharge: 5)
      full_price = BigDecimal(full_price) if full_price.is_a?(String)
      described_class.call(full_price_usd: full_price, usd_per_eur: rate.is_a?(String) ? BigDecimal(rate) : rate, surcharge_eur: surcharge, manual_shipping_cost_eur: shipping)
    end

    it "makes the cost the purchase price plus that shipping from 1000 USD on, and calculates no price" do
      # 1395 / 1.0865 + 30 = 1313.939254...; + 400 = 1713.939254... -> 1713.94
      result = entered("1395", BigDecimal("400"))

      expect(result.status).to eq(:manual_price)
      expect(result).not_to be_priced
      expect(result).to have_attributes(
        purchase_price_eur: BigDecimal("1313.9393"), shipping_cost_eur: BigDecimal("400"), shipping_cost_basis: "manual", cost_per_item_eur: BigDecimal("1713.94"),
        price_eur: nil, gross_price_eur: nil, rounded_up: nil, surcharge_eur: nil, rules_version: Pricing::Rules::VERSION
      )
      expect(result.to_h.values_at(:purchase_price_eur, :shipping_cost_eur, :cost_per_item_eur)).to all(be_a(BigDecimal))
    end

    it "takes it from exactly 1000 USD on, and a shipping of 0 too" do
      expect(entered("1000", BigDecimal("250.50"), rate: "1.10")).to have_attributes(cost_per_item_eur: BigDecimal("1189.59"), shipping_cost_eur: BigDecimal("250.5"))
      expect(entered("1000", 0, rate: "1.10")).to have_attributes(cost_per_item_eur: BigDecimal("939.09"), shipping_cost_eur: BigDecimal("0"), shipping_cost_basis: "manual")
    end

    it "does not round on the way: the cost is rounded once, at the end" do
      # 1970.0049501 / 1 + 30 = 2000.0049501, recorded as 2000.0050; + 100 = 2100.0049501 -> 2100.00, not 2100.01
      result = entered(Rational(19_700_049_501, 10_000_000), BigDecimal("100"), rate: 1)

      expect(result.purchase_price_eur).to eq(BigDecimal("2000.005"))
      expect(result.cost_per_item_eur).to eq(BigDecimal("2100.00"))
    end

    it "counts nowhere a tier names the shipping: under 1000 USD the quote is what it is without it" do
      [ "50", "220", "609", "999.99" ].each do |full_price|
        without = quote(full_price, rate: "1.0865", surcharge: 5)
        with = entered(full_price, BigDecimal("400"))

        expect(with).to eq(without)
        expect(with).to have_attributes(status: :priced, shipping_cost_basis: "rules")
      end
    end

    it "gives no cost without a full price or under 50 USD" do
      expect(entered(nil, BigDecimal("400"))).to have_attributes(status: :no_price, cost_per_item_eur: nil, shipping_cost_eur: nil, shipping_cost_basis: nil)
      expect(entered("49.99", BigDecimal("400"))).to have_attributes(status: :below_minimum, cost_per_item_eur: nil, shipping_cost_eur: nil, shipping_cost_basis: nil)
    end

    it "refuses a float, a negative amount and a fraction of a cent" do
      expect { entered("1395", 400.0) }.to raise_error(ArgumentError, /manual_shipping_cost_eur must be a BigDecimal/)
      expect { entered("1395", BigDecimal("-1")) }.to raise_error(ArgumentError, /whole cents, 0 or more/)
      expect { entered("1395", BigDecimal("400.005")) }.to raise_error(ArgumentError, /whole cents, 0 or more/)
    end

    it "says which shipping a quote rests on" do
      expect(quote("609").shipping_cost_basis).to eq("rules")
      expect(quote("1395").shipping_cost_basis).to be_nil
      expect(described_class.manual_shipping?(BigDecimal("999.99"))).to be(false)
      expect(described_class.manual_shipping?(BigDecimal("1000"))).to be(true)
      expect(described_class.manual_shipping?(nil)).to be(false)
    end
  end

  describe "the final rounding" do
    it "rounds up to the next ten and adds the variant's surcharge" do
      expect(Pricing::Rules::SURCHARGES.map { |surcharge| described_class.final_price(Rational(602), surcharge).first }).to eq([ 610, 615, 625, 630 ])
      expect(Pricing::Rules::SURCHARGES.map { |surcharge| described_class.final_price(Rational(633), surcharge).first }).to eq([ 640, 645, 655, 660 ])
    end

    it "rounds up from the smallest fraction above a ten" do
      expect(described_class.final_price(Rational(60_001, 100), 0)).to eq([ 610, true ])
      expect(described_class.final_price(Rational(600) + Rational(1, 10**12), 20)).to eq([ 630, true ])
      expect(described_class.final_price(Rational(60_999, 100), 5)).to eq([ 615, true ])
    end

    it "keeps a gross price that is exactly a multiple of ten, without a surcharge" do
      Pricing::Rules::SURCHARGES.each do |surcharge|
        expect(described_class.final_price(Rational(600), surcharge)).to eq([ 600, false ])
      end
    end

    it "recognises an exact ten in a whole calculation" do
      # Constructed so that the gross price is exactly 300:
      # ((325755/3689 + 30) / 0.69 + 50 / 0.62) * 1.19 = 300
      result = described_class.call(full_price_usd: Rational(325_755, 3_689), usd_per_eur: 1, surcharge_eur: 20)

      expect(result.gross_price_eur).to eq(BigDecimal("300"))
      expect(result.price_eur).to eq(BigDecimal("300"))
      expect(result.rounded_up).to be(false)
      expect(result.surcharge_eur).to eq(0)
    end

    it "does not mistake a value a hair under a ten for the ten" do
      under = described_class.call(full_price_usd: Rational(325_755, 3_689) - Rational(1, 10**9), usd_per_eur: 1, surcharge_eur: 5)
      over = described_class.call(full_price_usd: Rational(325_755, 3_689) + Rational(1, 10**9), usd_per_eur: 1, surcharge_eur: 5)

      expect(under.price_eur).to eq(BigDecimal("305"))
      expect(over.price_eur).to eq(BigDecimal("315"))
    end

    it "gives the same price for the same inputs, every time" do
      prices = Array.new(5) { quote("609", rate: "1.0865", surcharge: 5).price_eur }

      expect(prices.uniq).to eq([ BigDecimal("1505") ])
    end

    it "reports the surcharge that was applied" do
      expect(quote("609", rate: "1.0865", surcharge: 20).surcharge_eur).to eq(20)
      expect(quote("609", rate: "1.0865", surcharge: 20).rounded_up).to be(true)
    end
  end
end

RSpec.describe Pricing::Surcharge do
  it "draws one of the four amounts" do
    drawn = Array.new(200) { described_class.draw }

    expect(drawn.uniq).to match_array(Pricing::Rules::SURCHARGES)
  end

  it "maps the random number to the amounts with equal chances" do
    numbers = (0..3).to_a
    random = Object.new
    random.define_singleton_method(:random_number) { |size| size == 4 ? numbers.shift : raise("unexpected range") }

    expect(Array.new(4) { described_class.draw(random: random) }).to eq([ 0, 5, 15, 20 ])
  end
end

RSpec.describe Pricing do
  it "turns an exact fraction into a decimal, rounding half up" do
    expect(described_class.decimal(Rational(1, 3), 4)).to eq(BigDecimal("0.3333"))
    expect(described_class.decimal(Rational(2, 3), 2)).to eq(BigDecimal("0.67"))
    expect(described_class.decimal(Rational(1005, 1000), 2)).to eq(BigDecimal("1.01"))
    expect(described_class.decimal(Rational(125, 1000), 2)).to eq(BigDecimal("0.13"))
    expect(described_class.decimal(300, 2)).to eq(BigDecimal("300"))
  end
end
