require "rails_helper"

RSpec.describe Normalization::Currency do
  describe ".parse" do
    it "parses an amount followed by its currency code" do
      amount = described_class.parse("609USD")

      expect(amount.amount).to eq(BigDecimal("609"))
      expect(amount.currency).to eq("USD")
      expect(amount.raw).to eq("609USD")
    end

    it "parses a dollar-prefixed amount with cents" do
      amount = described_class.parse("$609.00")

      expect(amount.amount).to eq(BigDecimal("609.00"))
      expect(amount.currency).to eq("USD")
      expect(amount.raw).to eq("$609.00")
    end

    it "returns the amount as a BigDecimal, never a Float" do
      [ "609USD", "$609.00", "USD 1,299.50", "609", "0.1" ].each do |text|
        amount = described_class.parse(text).amount

        expect(amount).to be_a(BigDecimal)
        expect(amount).not_to be_a(Float)
      end
    end

    it "keeps decimal amounts exact" do
      sum = described_class.parse("$0.10").amount + described_class.parse("$0.20").amount

      expect(sum).to eq(BigDecimal("0.30"))
      expect(described_class.parse("19.99 USD").amount * 3).to eq(BigDecimal("59.97"))
    end

    it "parses thousands separators" do
      expect(described_class.parse("USD 1,299.50").amount).to eq(BigDecimal("1299.50"))
      expect(described_class.parse("$1,299.50").amount).to eq(BigDecimal("1299.50"))
      expect(described_class.parse("HKD1,000").amount).to eq(BigDecimal("1000"))
    end

    it "parses the European notation" do
      amount = described_class.parse("€1.299,50")

      expect(amount.amount).to eq(BigDecimal("1299.50"))
      expect(amount.currency).to eq("EUR")
      expect(described_class.parse("1.299,50 EUR").amount).to eq(BigDecimal("1299.50"))
    end

    it "recognises currency symbols and aliases" do
      expect(described_class.parse("£45").currency).to eq("GBP")
      expect(described_class.parse("¥12000").currency).to eq("JPY")
      expect(described_class.parse("US$609").currency).to eq("USD")
      expect(described_class.parse("RMB 4500").currency).to eq("CNY")
    end

    it "recognises currency codes case-insensitively" do
      expect(described_class.parse("609 usd").currency).to eq("USD")
      expect(described_class.parse("CAD 10").currency).to eq("CAD")
    end

    it "normalises full-width digits and letters" do
      amount = described_class.parse("６０９ＵＳＤ")

      expect(amount.amount).to eq(BigDecimal("609"))
      expect(amount.currency).to eq("USD")
    end

    it "leaves the currency nil when the text has none" do
      amount = described_class.parse("609")

      expect(amount.amount).to eq(BigDecimal("609"))
      expect(amount.currency).to be_nil
    end

    it "does not mistake an unsupported code for a supported one" do
      expect(described_class.parse("609USDT").currency).to be_nil
      expect(described_class.parse("609 XYZ").currency).to be_nil
    end

    it "falls back to the default currency" do
      expect(described_class.parse("609", default_currency: "USD").currency).to eq("USD")
      expect(described_class.parse("609", default_currency: "usd").currency).to eq("USD")
    end

    it "prefers the currency in the text over the default" do
      expect(described_class.parse("609EUR", default_currency: "USD").currency).to eq("EUR")
    end

    it "ignores an unsupported default currency" do
      expect(described_class.parse("609", default_currency: "XYZ").currency).to be_nil
    end

    it "returns nil for nil and blank text" do
      expect(described_class.parse(nil)).to be_nil
      expect(described_class.parse("")).to be_nil
      expect(described_class.parse("   ")).to be_nil
    end

    it "returns nil for text without a number" do
      expect(described_class.parse("abc")).to be_nil
      expect(described_class.parse("USD")).to be_nil
    end

    it "returns nil when the text contains more than one number" do
      expect(described_class.parse("239USD/349USD")).to be_nil
      expect(described_class.parse("from $609 to $700")).to be_nil
    end

    it "returns nil for a number whose separators are ambiguous" do
      expect(described_class.parse("12.34.56")).to be_nil
      expect(described_class.parse("1,23,4")).to be_nil
    end

    it "renders the amount without exponent notation" do
      expect(described_class.parse("$609.50").to_s).to eq("609.5")
    end
  end

  describe ".parse_list" do
    it "parses the supplier's per-variant price list" do
      amounts = described_class.parse_list("239USD/349USD")

      expect(amounts.map(&:amount)).to eq([ BigDecimal("239"), BigDecimal("349") ])
      expect(amounts.map(&:currency)).to eq([ "USD", "USD" ])
      expect(amounts.map(&:raw)).to eq([ "239USD", "349USD" ])
    end

    it "returns BigDecimal amounts, never Floats" do
      amounts = described_class.parse_list("239.50USD/349.99USD").map(&:amount)

      expect(amounts).to all(be_a(BigDecimal))
      expect(amounts.grep(Float)).to be_empty
      expect(amounts).to eq([ BigDecimal("239.50"), BigDecimal("349.99") ])
    end

    it "accepts pipe and semicolon separators and surrounding spaces" do
      expect(described_class.parse_list("239USD | 349USD").map(&:amount)).to eq([ BigDecimal("239"), BigDecimal("349") ])
      expect(described_class.parse_list("239USD;349USD;459USD").map(&:amount)).to eq([ BigDecimal("239"), BigDecimal("349"), BigDecimal("459") ])
      expect(described_class.parse_list("$239 / $349").map(&:currency)).to eq([ "USD", "USD" ])
    end

    it "shares the one stated currency with elements that have none" do
      expect(described_class.parse_list("239/349USD").map(&:currency)).to eq([ "USD", "USD" ])
      expect(described_class.parse_list("239USD / 349").map(&:currency)).to eq([ "USD", "USD" ])
    end

    it "applies the default currency when no element states one" do
      expect(described_class.parse_list("239/349").map(&:currency)).to eq([ nil, nil ])
      expect(described_class.parse_list("239/349", default_currency: "USD").map(&:currency)).to eq([ "USD", "USD" ])
    end

    it "returns a single-element list for a single price" do
      amounts = described_class.parse_list("609USD")

      expect(amounts.size).to eq(1)
      expect(amounts.first.amount).to eq(BigDecimal("609"))
    end

    it "returns an empty list when any element is unreadable" do
      expect(described_class.parse_list("239USD/abc")).to eq([])
      expect(described_class.parse_list("239USD//349USD")).to eq([])
    end

    it "returns an empty list for nil and blank text" do
      expect(described_class.parse_list(nil)).to eq([])
      expect(described_class.parse_list("")).to eq([])
      expect(described_class.parse_list("  ")).to eq([])
    end
  end

  describe ".decimal" do
    it "returns nil for nil" do
      expect(described_class.decimal(nil)).to be_nil
    end

    it "returns a BigDecimal unchanged" do
      value = BigDecimal("609.10")

      expect(described_class.decimal(value)).to equal(value)
    end

    it "converts integers" do
      expect(described_class.decimal(609)).to be_a(BigDecimal).and eq(BigDecimal("609"))
    end

    it "converts floats through their shortest decimal representation" do
      expect(described_class.decimal(609.1)).to be_a(BigDecimal).and eq(BigDecimal("609.1"))
      expect(described_class.decimal(0.1) + described_class.decimal(0.2)).to eq(BigDecimal("0.3"))
    end

    it "returns nil for non-finite floats" do
      expect(described_class.decimal(Float::NAN)).to be_nil
      expect(described_class.decimal(Float::INFINITY)).to be_nil
    end

    it "parses numeric strings" do
      expect(described_class.decimal("609.10")).to be_a(BigDecimal).and eq(BigDecimal("609.10"))
      expect(described_class.decimal("1,299.50")).to eq(BigDecimal("1299.50"))
      expect(described_class.decimal(" 12 ")).to eq(BigDecimal("12"))
    end

    it "returns nil for strings that are not numbers" do
      expect(described_class.decimal("abc")).to be_nil
      expect(described_class.decimal("")).to be_nil
      expect(described_class.decimal("$609")).to be_nil
    end
  end

  describe ".code" do
    it "upcases supported ISO codes" do
      expect(described_class.code("usd")).to eq("USD")
      expect(described_class.code(" eur ")).to eq("EUR")
    end

    it "resolves symbols and aliases" do
      expect(described_class.code("$")).to eq("USD")
      expect(described_class.code("US$")).to eq("USD")
      expect(described_class.code("€")).to eq("EUR")
      expect(described_class.code("RMB")).to eq("CNY")
    end

    it "returns nil for unsupported codes" do
      expect(described_class.code("XYZ")).to be_nil
      expect(described_class.code("USDT")).to be_nil
    end

    it "returns nil for nil and blank text" do
      expect(described_class.code(nil)).to be_nil
      expect(described_class.code("")).to be_nil
    end
  end

  describe ".format" do
    it "renders two decimals" do
      expect(described_class.format(BigDecimal("609"))).to eq("609.00")
      expect(described_class.format(BigDecimal("0.1"))).to eq("0.10")
      expect(described_class.format(BigDecimal("1299.5"))).to eq("1299.50")
    end

    it "formats a parsed price" do
      expect(described_class.format(described_class.parse("609USD").amount)).to eq("609.00")
      expect(described_class.format(described_class.parse("$609.00").amount)).to eq("609.00")
    end

    it "rounds half up on the exact decimal value" do
      expect(described_class.format(BigDecimal("609.005"))).to eq("609.01")
      expect(described_class.format(BigDecimal("609.004"))).to eq("609.00")
    end

    it "returns nil for nil" do
      expect(described_class.format(nil)).to be_nil
    end
  end
end
