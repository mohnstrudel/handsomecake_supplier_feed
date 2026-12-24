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

  it "keeps each value with its option: the same words the other way round are another variant" do
    listed = { "a" => [ { "Head" => "Red", "Body" => "Blue" }, nil ], "b" => [ { "Head" => "Blue", "Body" => "Red" }, nil ] }
    expect(pairs({ 1 => { "head" => "Blue", "body" => "red" }, 2 => { "head" => "Red", "body" => "blue" } }, listed)).to eq(1 => "b", 2 => "a")
    expect(pairs({ 1 => { "Head" => "Blue", "Body" => "Red" } }, listed.slice("a"))).to eq({})
    # Other names on each side: nobody says which is which.
    expect(pairs({ 1 => { "Hair" => "Red", "Dress" => "Blue" } }, listed.slice("a"))).to eq({})
  end

  it "drops no sign and no letter that tells two values apart" do
    [ [ "A", "A+" ], [ "Version 白", "Version 黑" ], [ "白", "黑" ], [ "1:6 A", "1:6 A-" ], [ "Mira", "Míra" ], [ "Set (2)", "Set 2" ] ].each do |one, other|
      expect(pairs({ 1 => { "Edition" => one } }, { "x" => [ { "Edition" => other }, nil ] })).to eq({}), "#{one} and #{other}"
      expect(pairs({ 1 => { "Edition" => one }, 2 => { "Edition" => other } }, { "x" => [ { "v" => other }, nil ], "y" => [ { "v" => one }, nil ] })).to eq(1 => "y", 2 => "x")
    end
  end

  # What a certain pair says is worked out here a second time, without the code's help: every option both sides name has the same value, and all values are the same but for the scales.
  it "never calls a pair certain whose values differ, whatever the two sides say" do
    random = Random.new(51)
    values = [ "Regular", "Deluxe", "A", "A+", "B", "白", "黑", "Red", "Blue", "1:6", "1:4", "1:6 A", "1/4 A+", "LED", "With LED" ]
    names = %w[Edition Head Body Size]
    plain = ->(value) { value.downcase.gsub(%r{1[:/]\d}, "").squish }
    scale = ->(value) { value[%r{1[:/](\d)}, 1] }
    certain = 0
    side = -> { Array.new(random.rand(1..3)) { names.sample(random.rand(1..3), random: random).to_h { |name| [ name, values.sample(random: random) ] } } }

    3_000.times do
      shop = side.call.each_with_index.to_h { |options, index| [ index, options ] }
      # Half of the listings are the shop's own variants with one thing changed, so that there is something to pair.
      others = random.rand(2).zero? ? side.call : shop.values.map { |options| random.rand(3).zero? ? options.merge(options.keys.sample(random: random) => values.sample(random: random)) : options }
      listed = others.each_with_index.to_h { |options, index| [ "k#{index}", [ options, nil ] ] }
      pairs(shop, listed).each do |id, key|
        certain += 1
        ours, theirs = shop[id], listed[key].first
        next if shop.one? && listed.one? && [ ours, theirs ].all? { |options| options.values.all? { |value| [ "", "regular" ].include?(plain.(value)) } }

        (ours.keys & theirs.keys).each { |name| expect([ plain.(ours[name]), scale.(ours[name]) ]).to eq([ plain.(theirs[name]), scale.(theirs[name]) ]), "#{ours} and #{theirs}" }
        expect(ours.values.map(&plain).reject(&:empty?).sort).to eq(theirs.values.map(&plain).reject(&:empty?).sort), "#{ours} and #{theirs}"
        expect(ours.values.filter_map(&scale) - theirs.values.filter_map(&scale)).to eq([]), "#{ours} and #{theirs}"
      end
    end
    expect(certain).to be > 500
  end

  it "is not complete while one variant is open, or where there is none" do
    expect(pairing({ 1 => { "Edition" => "Regular" }, 2 => { "Edition" => "Blush" } }, { "a" => [ { "v" => "Regular" }, nil ], "b" => [ { "v" => "Pink" }, nil ] })).to have_attributes(pairs: { 1 => "a" }, complete?: false)
    expect(pairing({}, { "a" => [ {}, nil ] })).to have_attributes(pairs: {}, complete?: false)
  end
end
