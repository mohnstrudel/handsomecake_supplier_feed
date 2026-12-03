require "rails_helper"

RSpec.describe Normalization::Scale do
  describe ".parse" do
    it "keeps the canonical colon form" do
      expect(described_class.parse("1:6")).to eq("1:6")
    end

    it "canonicalises the slash form" do
      expect(described_class.parse("1/4")).to eq("1:4")
      expect(described_class.parse("1/6")).to eq("1:6")
    end

    it "returns the first scale when several are listed" do
      expect(described_class.parse("1:6/1:4")).to eq("1:6")
    end

    it "accepts full-width and ratio colons" do
      expect(described_class.parse("1：4 scale")).to eq("1:4")
      expect(described_class.parse("1∶6")).to eq("1:6")
    end

    it "tolerates whitespace around the separator" do
      expect(described_class.parse("1 : 6")).to eq("1:6")
      expect(described_class.parse("1 / 4 Scale")).to eq("1:4")
    end

    it "finds the scale inside a product title" do
      expect(described_class.parse("Rocket Toys 1/6 Naruto Uzumaki Sage Mode Action Figure")).to eq("1:6")
    end

    it "supports multi-digit denominators" do
      expect(described_class.parse("1/12 scale")).to eq("1:12")
      expect(described_class.parse("1:144")).to eq("1:144")
    end

    it "returns nil when the text contains no scale" do
      expect(described_class.parse("no scale here")).to be_nil
      expect(described_class.parse("Life size bust")).to be_nil
    end

    it "returns nil for nil and blank text" do
      expect(described_class.parse(nil)).to be_nil
      expect(described_class.parse("")).to be_nil
    end
  end

  describe ".parse_all" do
    it "returns both scales of a two-scale product" do
      expect(described_class.parse_all("1:6/1:4")).to eq([ "1:6", "1:4" ])
    end

    it "returns the scales in the order they appear" do
      expect(described_class.parse_all("1:4 & 1:6")).to eq([ "1:4", "1:6" ])
      expect(described_class.parse_all("Cloudlslet Studio 1/6 1/4 Yagami Light")).to eq([ "1:6", "1:4" ])
    end

    it "removes duplicates" do
      expect(described_class.parse_all("Scale 1:6 and 1/6")).to eq([ "1:6" ])
    end

    it "returns an empty array when the text contains no scale" do
      expect(described_class.parse_all("no scale here")).to eq([])
      expect(described_class.parse_all(nil)).to eq([])
      expect(described_class.parse_all("")).to eq([])
    end
  end

  describe "text that must not be read as a scale" do
    it "ignores ISO dates" do
      expect(described_class.parse_all("2026-11-12")).to eq([])
    end

    it "ignores slash dates whose day does not start the match" do
      expect(described_class.parse_all("21/12/2026")).to eq([])
      expect(described_class.parse_all("11/6/2026")).to eq([])
    end

    # Suspected application bug: Scale::PATTERN only guards against digits and
    # dots around the match, so the leading "1/12" of a slash date is a scale.
    it "ignores slash dates that start with 1/" do
      expect(described_class.parse_all("1/12/2026")).to eq([])
    end

    it "ignores decimals" do
      expect(described_class.parse_all("1.6")).to eq([])
      expect(described_class.parse_all("1:6.5")).to eq([])
      expect(described_class.parse_all("1.1:6")).to eq([])
      expect(described_class.parse_all("v1.1/6")).to eq([])
    end

    it "ignores ratios that are part of a longer number" do
      expect(described_class.parse_all("11:60")).to eq([])
      expect(described_class.parse_all("31:6")).to eq([])
      expect(described_class.parse_all("11/6")).to eq([])
    end

    it "ignores ratios whose numerator is not 1" do
      expect(described_class.parse_all("2:1")).to eq([])
      expect(described_class.parse_all("3/4")).to eq([])
    end

    it "ignores a zero denominator and denominators longer than three digits" do
      expect(described_class.parse_all("1:0")).to eq([])
      expect(described_class.parse_all("1:1000")).to eq([])
    end
  end
end
