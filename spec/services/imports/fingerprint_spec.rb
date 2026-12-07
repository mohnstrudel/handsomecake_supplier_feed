require "rails_helper"

RSpec.describe Imports::Fingerprint do
  it "is the same for the same content, whatever the order of the keys" do
    first = described_class.digest("a" => 1, "b" => { "x" => [ 1, 2 ], "y" => nil })
    second = described_class.digest(b: { y: nil, x: [ 1, 2 ] }, a: 1)

    expect(first).to eq(second)
    expect(first).to match(/\A[0-9a-f]{64}\z/)
  end

  it "changes with the content and with the order of a list" do
    expect(described_class.digest("a" => [ 1, 2 ])).not_to eq(described_class.digest("a" => [ 2, 1 ]))
    expect(described_class.digest("a" => 1)).not_to eq(described_class.digest("a" => 2))
    expect(described_class.digest("a" => nil)).not_to eq(described_class.digest({}))
  end

  it "reads a price the same way however many zeros it carries" do
    expect(described_class.digest("price" => BigDecimal("249.00"))).to eq(described_class.digest("price" => BigDecimal("249")))
    expect(described_class.digest("price" => BigDecimal("249.00"))).not_to eq(described_class.digest("price" => BigDecimal("249.01")))
  end

  it "reads dates and times in one form" do
    expect(described_class.digest("day" => Date.new(2027, 9, 30))).to eq(described_class.digest("day" => "2027-09-30"))
  end
end
