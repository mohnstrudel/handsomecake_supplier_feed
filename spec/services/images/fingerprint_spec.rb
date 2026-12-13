require "rails_helper"

# The value object alone; Images::Processor#fingerprint, which makes it from
# a picture, is specified in processor_spec.rb.
RSpec.describe Images::Fingerprint do
  let(:tone) { Array.new(48) { |index| (index * 5) % 256 } }
  # 32 of 64 bits set: a picture that says enough.
  let(:bits) { 0xF0F0_F0F0_F0F0_F0F0 }
  let(:fingerprint) { described_class.new(version: "1", bits: bits, tone: tone) }

  def with(bits: self.bits, tone: self.tone, version: "1") = described_class.new(version: version, bits: bits, tone: tone)

  it "is stored as text and read back" do
    expect(fingerprint.to_s).to eq("1:f0f0f0f0f0f0f0f0:#{tone.pack('C*').unpack1('H*')}")
    expect(described_class.parse(fingerprint.to_s)).to eq(fingerprint)
  end

  it "reads nothing from something that is not one" do
    [ nil, "", "1:f0f0", "1:f0f0f0f0f0f0f0f0:00", "x:f0f0f0f0f0f0f0f0:#{'00' * 48}", "1:f0f0f0f0f0f0f0fg:#{'00' * 48}" ].each do |text|
      expect(described_class.parse(text)).to be_nil
    end
  end

  it "makes the dHash from the grey pixels, row by row: a bit where a pixel is brighter than its right neighbour" do
    falling = (0...8).flat_map { (0...9).map { |column| 200 - (column * 10) } }
    rising = (0...8).flat_map { (0...9).map { |column| 20 + (column * 10) } }
    first_row = [ 90, 80, 80, 80, 80, 80, 80, 80, 80 ] + Array.new(63, 80)

    expect(described_class.from(grey: falling, tone: tone).bits).to eq(2**64 - 1)
    expect(described_class.from(grey: rising, tone: tone).bits).to eq(0)
    expect(described_class.from(grey: first_row, tone: tone).bits).to eq(1 << 63)
    expect { described_class.from(grey: falling.first(70), tone: tone) }.to raise_error(ArgumentError)
    expect { described_class.from(grey: falling, tone: tone.first(47)) }.to raise_error(ArgumentError)
  end

  describe "#alike?" do
    it "takes at most four of the 64 bits apart" do
      expect(fingerprint.alike?(with(bits: bits ^ 0b1111))).to be(true)
      expect(fingerprint.alike?(with(bits: bits ^ 0b11111))).to be(false)
      expect(fingerprint.distance(with(bits: bits ^ 0b11111))).to eq(5)
    end

    it "takes no colour value more than 16 apart" do
      expect(fingerprint.alike?(with(tone: tone.each_with_index.map { |value, index| index == 7 ? value + 16 : value }))).to be(true)
      expect(fingerprint.alike?(with(tone: tone.each_with_index.map { |value, index| index == 7 ? value + 17 : value }))).to be(false)
    end

    it "finds a fingerprint that says too little or too much alike to nothing, itself included" do
      flat = with(bits: 0b1111_1111_111) # 11 bits
      busy = with(bits: (2**64 - 1) ^ 0b1111_1111_111) # 53 bits

      expect([ flat, busy ].map(&:informative?)).to eq([ false, false ])
      expect(flat.alike?(flat)).to be(false)
      expect(busy.alike?(busy)).to be(false)
      expect(with(bits: 0b1111_1111_1111).alike?(with(bits: 0b1111_1111_1111))).to be(true)
    end

    it "finds a fingerprint of another version alike to nothing" do
      expect(fingerprint.alike?(with(version: "2"))).to be(false)
      expect(with(version: "2").alike?(with(version: "2"))).to be(false)
      expect(fingerprint.alike?(nil)).to be(false)
      expect(fingerprint.alike?(fingerprint)).to be(true)
    end
  end
end
