require "rails_helper"

RSpec.describe Imports::ScaleEstimate do
  it "follows the owner's example: 40 cm is about 1:4" do
    expect(described_class.call(40)).to eq("1:4")
  end

  {
    180 => "1:1", 90 => "1:2", 60 => "1:3", 45 => "1:4", 30 => "1:6", 24.2 => "1:7", 22 => "1:8", 18 => "1:10", 15 => "1:12",
    27.5 => "1:7", 33 => "1:6", 50 => "1:4"
  }.each do |height, scale|
    it "estimates #{scale} for a height of #{height} cm" do
      expect(described_class.call(height)).to eq(scale)
    end
  end

  it "takes the larger statue between two scales" do
    # 180 / 36 = 5, as far from 1:4 as from 1:6.
    expect(described_class.call(36)).to eq("1:4")
  end

  it "chooses only among the given scales" do
    expect(described_class.call(27.5, scales: %w[1:4 1:6])).to eq("1:6")
    expect(described_class.call(40, scales: %w[1:6])).to eq("1:6")
  end

  it "reads the heights the feed stores, whatever their number type" do
    expect(described_class.call("24.2")).to eq("1:7")
    expect(described_class.call(BigDecimal("30"))).to eq("1:6")
  end

  it "estimates nothing without a usable height" do
    expect([ nil, 0, -5, "tall", "" ].map { |height| described_class.call(height) }).to all(be_nil)
  end

  it "estimates nothing far outside the scales" do
    expect(described_class.call(5)).to be_nil      # 1:36
    expect(described_class.call(500)).to be_nil    # 1:0.36
    expect(described_class.call(40, scales: [])).to be_nil
  end
end
