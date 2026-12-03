require "rails_helper"

# Inputs that once produced a confident but wrong value. Each of them must now
# yield the right value or nothing at all: a missing field is reported, a wrong
# one is silently trusted.
RSpec.describe "Normalisation edge cases" do
  describe Normalization::Currency do
    it "does not read a negative number as a price" do
      [ "-609", "-609USD", "$-609.00", "-$609.00", "USD -609", "−609" ].each do |text|
        expect(described_class.parse(text)).to be_nil, "expected #{text.inspect} to be rejected"
      end
    end

    it "still reads an amount that follows a separating dash" do
      amount = described_class.parse("Full price - 609USD")

      expect(amount.amount).to eq(BigDecimal("609"))
      expect(amount.currency).to eq("USD")
    end

    it "does not replace an unsupported currency with the default one" do
      amount = described_class.parse("609USDT", default_currency: "USD")

      expect(amount.amount).to eq(BigDecimal("609"))
      expect(amount.currency).to be_nil
    end

    it "uses the default currency only when the text names none" do
      expect(described_class.parse("609", default_currency: "USD").currency).to eq("USD")
      expect(described_class.parse("609EUR", default_currency: "USD").currency).to eq("EUR")
    end
  end

  describe Normalization::Scale do
    it "does not read a date as a scale" do
      [ "1/12/2026", "2026/1/12", "12/1/2026", "Released 1/6/2027" ].each do |text|
        expect(described_class.parse_all(text)).to eq([]), "expected #{text.inspect} to contain no scale"
      end
    end

    it "still reads slash and colon scales, also side by side" do
      expect(described_class.parse_all("1/6")).to eq([ "1:6" ])
      expect(described_class.parse_all("Scale 1/4 & 1/6")).to eq([ "1:4", "1:6" ])
      expect(described_class.parse_all("1:6/1:4")).to eq([ "1:6", "1:4" ])
    end
  end

  describe Normalization::Availability do
    {
      "Not available" => "out_of_stock",
      "Not currently available" => "out_of_stock",
      "Not yet available" => "out_of_stock",
      "Not in stock" => "out_of_stock",
      "Currently unavailable" => "out_of_stock",
      "out_of_stock" => "out_of_stock",
      "sold_out" => "out_of_stock",
      "in_stock" => "in_stock",
      "Available" => "in_stock",
      "pre_order" => "preorder",
      "No longer available" => "discontinued"
    }.each do |text, expected|
      it "maps #{text.inspect} to #{expected}" do
        expect(described_class.normalize(text)).to eq(expected)
      end
    end
  end

  describe Normalization::ReleaseDate do
    def parse(text)
      described_class.parse(text)
    end

    it "reads a month name followed by day 1 or 2 as a day, not as a half-year" do
      [ [ "March 2, 2027", Date.new(2027, 3, 2) ], [ "March 1 2027", Date.new(2027, 3, 1) ] ].each do |text, date|
        expect(parse(text)).to have_attributes(precision: "day", earliest: date, latest: date)
      end
    end

    it "still reads genuine half-years" do
      expect(parse("H2 2027")).to have_attributes(precision: "half", earliest: Date.new(2027, 7, 1), latest: Date.new(2027, 12, 31))
      expect(parse("2027 H1")).to have_attributes(precision: "half", earliest: Date.new(2027, 1, 1), latest: Date.new(2027, 6, 30))
    end

    it "accepts a slash between the quarters of a range" do
      expect(parse("Q3 2027 / Q4 2027")).to have_attributes(precision: "range", earliest: Date.new(2027, 7, 1), latest: Date.new(2027, 12, 31))
      expect(parse("Q1/Q2 2027")).to have_attributes(precision: "range", earliest: Date.new(2027, 1, 1), latest: Date.new(2027, 6, 30))
    end

    it "does not guess the month of an ambiguous numeric date" do
      expect(parse("05/06/2026")).to be_nil
      expect(parse("1.2.2027")).to be_nil
    end

    it "reads a numeric date whose day cannot be a month" do
      expect(parse("15/12/2026")).to have_attributes(precision: "day", latest: Date.new(2026, 12, 15))
      expect(parse("12/15/2026")).to have_attributes(precision: "day", latest: Date.new(2026, 12, 15))
      expect(parse("06.06.2026")).to have_attributes(precision: "day", latest: Date.new(2026, 6, 6))
    end

    it "returns nothing for a numeric date that does not exist" do
      expect(parse("31/02/2026")).to be_nil
    end

    it "still reads an ISO date" do
      expect(parse("2026-12-15")).to have_attributes(precision: "day", latest: Date.new(2026, 12, 15))
    end
  end
end
