require "rails_helper"

# Which variant of a listing a shop's variant is (#51): only the one
# possibility is a pair, everything else a person's, because a wrong pair
# later writes a wrong stock. Every value is made up.
RSpec.describe OlderProducts::Pairing do
  # listed: { variant_key => [ options, its scale ] }
  def pairing(shop, listed, scale: nil)
    variants = listed.map { |key, (options, own)| build(:product_variant, variant_key: key, options: options, scale: own) }
    described_class.new(shop, variants, scale: scale)
  end

  def pairs(...) = pairing(...).pairs
  def only = { "Title" => "Default Title" }

  describe "one variant on each side" do
    it "is a pair where neither says anything of itself, or both the same" do
      expect(pairs({ 1 => only }, { "x" => [ {}, nil ] })).to eq(1 => "x")
      expect(pairs({ 1 => only }, { "x" => [ {}, "1:6" ] })).to eq(1 => "x")
      expect(pairs({ 1 => { "Scale" => "1:6" } }, { "x" => [ {}, nil ] }, scale: "1:6")).to eq(1 => "x")
      expect(pairs({ 1 => { "Edition" => "Regular" } }, { "x" => [ {}, nil ] })).to eq(1 => "x")
    end

    it "is none where the listing has several scales and its variant names none" do
      expect(pairs({ 1 => only }, { "x" => [ {}, nil ] }, scale: "1:6/1:4")).to eq({})
    end

    it "is none where the scales or the words disagree" do
      expect(pairs({ 1 => { "Scale" => "1:4" } }, { "x" => [ {}, "1:6" ] })).to eq({})
      expect(pairs({ 1 => { "Scale" => "1:4" } }, { "x" => [ {}, nil ] }, scale: "1:6")).to eq({})
      expect(pairs({ 1 => { "Edition" => "Deluxe" } }, { "x" => [ {}, nil ] })).to eq({})
      expect(pairs({ 1 => only }, { "x" => [ { "Version" => "Deluxe" }, nil ] })).to eq({})
    end
  end

  it "pairs by the scale and by the words of an option, whatever the option is called and however it is written" do
    shop = { 1 => { "Scale" => "1/6" }, 2 => { "Scale" => "1:4" } }
    expect(pairing(shop, { "s" => [ { "size" => "1:6" }, "1:6" ], "l" => [ { "size" => "1:4" }, "1:4" ] })).to have_attributes(pairs: { 1 => "s", 2 => "l" }, complete?: true)

    shop = { 1 => { "Edition" => "deluxe" }, 2 => { "Edition" => "Regular" } }
    expect(pairs(shop, { "r" => [ { "Version" => "Regular" }, nil ], "d" => [ { "Version" => "DELUXE" }, nil ] })).to eq(1 => "d", 2 => "r")
  end

  it "needs every value of a shop's variant: one of two is not enough" do
    listed = { "a" => [ { "v" => "Regular", "s" => "1:6" }, "1:6" ], "b" => [ { "v" => "Deluxe", "s" => "1:6" }, "1:6" ] }
    expect(pairs({ 1 => { "Edition" => "Regular", "Scale" => "1:6" }, 2 => { "Edition" => "Deluxe", "Scale" => "1:4" } }, listed)).to eq(1 => "a")
  end

  it "gives no pair where a variant can be two, or two can be one" do
    listed = { "a" => [ { "v" => "Regular" }, "1:6" ], "b" => [ { "v" => "Deluxe" }, "1:6" ] }
    expect(pairs({ 1 => { "Scale" => "1:6" }, 2 => { "Edition" => "Deluxe" } }, listed)).to eq({})
    expect(pairs({ 1 => { "Edition" => "Deluxe" }, 2 => { "Edition" => "Deluxe", "Scale" => "1:6" } }, listed)).to eq({})
  end

  it "translates nothing: a letter is no edition, and a feature is not its absence" do
    listed = { "a" => [ { "v" => "A" }, nil ], "b" => [ { "v" => "B" }, nil ] }
    expect(pairs({ 1 => { "Edition" => "Regular" }, 2 => { "Edition" => "Deluxe" } }, listed)).to eq({})
    expect(pairs({ 1 => { "Edition" => "LED" }, 2 => { "Edition" => "Regular" } }, { "a" => [ { "v" => "With LED" }, nil ], "b" => [ { "v" => "No LED" }, nil ] })).to eq({})
  end

  it "says nothing where the listing has several scales and the variant names none" do
    listed = { "a" => [ { "v" => "Regular" }, nil ], "b" => [ { "v" => "Deluxe" }, nil ] }
    shop = { 1 => { "Edition" => "Regular" }, 2 => { "Edition" => "Deluxe" } }
    expect(pairs(shop, listed, scale: "1:6")).to eq(1 => "a", 2 => "b")
    expect(pairs({ 1 => { "Edition" => "Regular", "Scale" => "1:6" }, 2 => { "Edition" => "Deluxe", "Scale" => "1:4" } }, listed, scale: "1:6/1:4")).to eq({})
  end

  it "is not complete while one variant is open, or where there is none" do
    expect(pairing({ 1 => { "Edition" => "Regular" }, 2 => { "Edition" => "Blush" } }, { "a" => [ { "v" => "Regular" }, nil ], "b" => [ { "v" => "Pink" }, nil ] })).to have_attributes(pairs: { 1 => "a" }, complete?: false)
    expect(pairing({}, { "a" => [ {}, nil ] })).to have_attributes(pairs: {}, complete?: false)
  end
end
