require "rails_helper"

RSpec.describe Normalization::Availability do
  it "exposes the fixed set of normalised values" do
    expect(described_class::VALUES).to eq(%w[preorder in_stock out_of_stock discontinued unknown])
  end

  describe ".normalize" do
    {
      "preorder" => [
        "Pre-Order", "PreOrder", "pre order", "PRE-ORDER", "Presale", "Pre-sale", "Backorder",
        "https://schema.org/PreOrder", "https://schema.org/PreSale", "https://schema.org/BackOrder"
      ],
      "in_stock" => [
        "In Stock", "in-stock", "InStock", "IN STOCK", "Ready to ship", "Available",
        "https://schema.org/InStock", "http://schema.org/InStock"
      ],
      "out_of_stock" => [
        "Out of stock", "Out-of-stock", "OutOfStock", "Sold Out", "soldout", "Unavailable", "Currently unavailable",
        "https://schema.org/OutOfStock", "https://schema.org/SoldOut"
      ],
      "discontinued" => [
        "Discontinued", "This item has been discontinued", "No longer available", "https://schema.org/Discontinued"
      ],
      "unknown" => [
        "Coming soon", "whatever", "https://schema.org/LimitedAvailability"
      ]
    }.each do |expected, inputs|
      inputs.each do |input|
        it "maps #{input.inspect} to #{expected}" do
          expect(described_class.normalize(input)).to eq(expected)
        end
      end
    end

    it "maps nil and blank text to unknown" do
      expect(described_class.normalize(nil)).to eq("unknown")
      expect(described_class.normalize("")).to eq("unknown")
      expect(described_class.normalize("   ")).to eq("unknown")
    end

    it "tolerates full-width characters and irregular whitespace" do
      expect(described_class.normalize("ＩＮ ＳＴＯＣＫ")).to eq("in_stock")
      expect(described_class.normalize("  SOLD   OUT ")).to eq("out_of_stock")
    end

    it "prefers the more restrictive status when several words are present" do
      expect(described_class.normalize("Pre-Order (Sold Out)")).to eq("out_of_stock")
      expect(described_class.normalize("Discontinued - out of stock")).to eq("discontinued")
      expect(described_class.normalize("Pre-order now, in stock soon")).to eq("preorder")
    end

    it "only ever returns one of the fixed values" do
      [ "Pre-Order", "In Stock", "Sold Out", "Discontinued", "???", nil, "12345" ].each do |input|
        expect(described_class::VALUES).to include(described_class.normalize(input))
      end
    end

    # Suspected application bug: the in_stock pattern matches the bare word
    # "available", and only "unavailable" (one word) is recognised as a negation.
    it "does not report \"Not available\" as in stock" do
      expect(described_class.normalize("Not available")).not_to eq("in_stock")
    end
  end
end
