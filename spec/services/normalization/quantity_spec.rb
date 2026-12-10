require "rails_helper"

RSpec.describe Normalization::Quantity do
  it "keeps a whole number, zero included" do
    expect(described_class.parse(1)).to eq(1)
    expect(described_class.parse(250)).to eq(250)
    expect(described_class.parse(0)).to eq(0)
  end

  it "reads a number written as text" do
    expect(described_class.parse("12")).to eq(12)
    expect(described_class.parse(" 0 ")).to eq(0)
  end

  it "treats everything else as not stated, never as zero" do
    [ nil, "", "many", "10+", "-1", -1, 2.5, BigDecimal("3"), true, false, [], {}, 10_000_000 ].each do |value|
      expect(described_class.parse(value)).to be_nil, "expected #{value.inspect} to be nil"
    end
  end
end
