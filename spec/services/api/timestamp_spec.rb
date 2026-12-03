require "rails_helper"

RSpec.describe Api::Timestamp do
  it "parses ISO 8601 timestamps with a zone" do
    expect(described_class.parse("2026-12-01T10:30:00Z")).to eq(Time.utc(2026, 12, 1, 10, 30))
    expect(described_class.parse(" 2026-12-01T10:30:00+01:00 ")).to eq(Time.utc(2026, 12, 1, 9, 30))
    expect(described_class.parse("2026-12-01T10:30:00.250Z")).to eq(Time.utc(2026, 12, 1, 10, 30, 0.25r))
  end

  it "reads a date as midnight UTC and a timestamp without a zone as UTC" do
    expect(described_class.parse("2026-12-01")).to eq(Time.utc(2026, 12, 1))
    expect(described_class.parse("2026-12-01T10:30:00")).to eq(Time.utc(2026, 12, 1, 10, 30))
  end

  it "raises ArgumentError for anything else" do
    [ "yesterday", "", nil, "2026-13-40", "1764583200", "2026-12-01 10:30" ].each do |value|
      expect { described_class.parse(value) }.to raise_error(ArgumentError), "#{value.inspect} was parsed"
    end
  end
end
