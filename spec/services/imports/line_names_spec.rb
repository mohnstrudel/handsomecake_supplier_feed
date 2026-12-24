require "rails_helper"

# Which lines of "What the letters stand for" are names and stay as they are
# in every language, and whether a translated line kept its names (#117,
# the plan's part 3).
RSpec.describe Imports::LineNames do
  def names(title: "【PRE-ORDER】Some Studio 1:6 Omniscient Reader Kim Dokja & Yoo Joonghyuk Red Dress with LED Android 18", characters: "Kim Dokja & Yoo Joonghyuk", franchises: [ "ORV", "Omniscient Reader's Viewpoint" ])
    described_class.new(title: title, characters: characters, franchises: franchises, values: Imports::ShopValues.new)
  end

  before { store_shop_values(editions: [ "Regular", "Maid", "With LED" ], colours: [ "Red", "Black and Gold" ]) }

  it "takes the whole name of a character or the franchise for a name, however it is written, also where its words are common ones" do
    [ "Kim Dokja", "KIM DOKJA", "Kim-Dokja", "Yoo Joonghyuk", "ORV", "Omniscient Reader’s Viewpoint" ].each { |text| expect(names.name?(text)).to be(true), text }

    black = names(title: "Statue", characters: "Black Maid", franchises: [ nil, nil ])
    expect(black.name?("Black Maid")).to be(true)
    expect(black.name?("Black")).to be(false)
    expect(black.name?("Maid")).to be(false)
  end

  it "finds a name in a phrase, however it is written, and none in the words of a look, a colour or the shop" do
    [ "dokja in a coat", "Yoo outfit", "joonghyuk", "omniscient dress", "android armour" ].each { |text| expect(names.any_in?(text)).to be(true), text }
    [ "red dress", "with LED", "black and gold coat", "maid outfit", "calm face", "crimson gown" ].each { |text| expect(names.any_in?(text)).to be(false), text }
    expect(names(title: "Tokomaki School Outfit Maid").any_in?("maid outfit")).to be(false)
    described_class::LOOKS.each { |word| expect(names(title: "Statue #{word}").any_in?("#{word} gown")).to be(false), word }
  end

  it "takes a line whose words all stand in the title, a character or the franchise for a name" do
    [ "Kim", "Joonghyuk Yoo", "Android 18", "Omniscient Reader Kim Dokja" ].each { |text| expect(names.name?(text)).to be(true), text }
    expect(names(title: nil, characters: nil, franchises: []).name?("Kim Dokja")).to be(false)
  end

  it "takes no line for a name that has a word the names lack, or one that is no name though the title has it" do
    [
      "Extra Kim Dokja Bust", "Tokomaki", "Kim Dokja in a coat", "Android 17",
      # The title has every word of these.
      "with LED", "Red Dress", "LED",
      "", nil, "!!", "王"
    ].each { |text| expect(names.name?(text)).to be(false), text.inspect }
    # A word of a list each: what is no figure, an extra, a negation, the sale, a size, a set, a group, a tier, "with", "yes".
    %w[statue bonus without only sale large set trio deluxe with yes].each { |word| expect(names(title: "Kim #{word}").name?("Kim #{word}")).to be(false), word }
    # The shop's own words, but for what joins them.
    expect(names(title: "Kim Gold and Maid").name?("Kim Gold")).to be(false)
    expect(names(title: "Kim and Yoo").name?("Kim and Yoo")).to be(true)
  end

  it "finds the whole names of the line again in the translation, with an ending or a hyphen" do
    line = "Extra Kim Dokja Bust"
    [ "Zusätzliche Büste von Kim Dokja", "Zusätzliche Kim-Dokja-Büste", "Kim Dokjas Extra-Büste", "Buste supplémentaire de Kim Dokja", "Buste d'KIM DOKJA" ].each do |text|
      expect(names.kept?(line, text)).to be(true), text
    end
    [ "Zusätzliche Büste", "Zusätzliche Büste von Kim", "Zusätzliche Büste von Dokja Kim", "Zusätzliche Büste von Yoo Joonghyuk", "Akim Dokja" ].each do |text|
      expect(names.kept?(line, text)).to be(false), text
    end
  end

  it "asks for no name the line does not have whole, and reads a name behind an apostrophe" do
    expect(names.kept?("Kim with a sword", "Mit Schwert")).to be(true)
    expect(names.kept?("with LED", "mit LED")).to be(true)
    ace = names(characters: "Ace")
    expect(ace.kept?("Ace bust", "Buste d'Ace")).to be(true)
    expect(ace.kept?("base with Ace", "Un socle")).to be(false)
    expect(ace.kept?("Space suit", "Raumanzug")).to be(true)
  end

  # A name of ordinary words (#117, review of 2026-12-24): demanded only
  # where it surely stands as a name, else a right translation would be lost.
  it "asks for no name that may be the words themselves" do
    piece = names(title: "One Piece Nami Red", characters: "Nami & Red", franchises: [ "One Piece" ])
    expect(piece.kept?("one piece swimsuit", "Einteiliger Badeanzug")).to be(true)
    expect(piece.kept?("One Piece Swimsuit", "Einteiliger Badeanzug")).to be(true)
    expect(piece.kept?("Red dress", "Rotes Kleid")).to be(true)
    expect(piece.kept?("with Red dress", "mit rotem Kleid")).to be(true)
    expect(piece.kept?("head of Nami", "Kopf")).to be(false)

    angel = names(title: "Angel", characters: "Angel & Dark Angel", franchises: [])
    { "Angel wings" => "Engelsflügel", "with angel wings" => "mit Engelsflügeln", "Extra Angel Wings" => "Zusätzliche Engelsflügel", "dark angel wings" => "dunkle Engelsflügel" }
      .each { |line, text| expect(angel.kept?(line, text)).to be(true), line }
    expect(angel.kept?("wings of Angel", "Flügel")).to be(false)
    expect(angel.kept?("Dark Angel wings", "Flügel")).to be(false)
    expect(angel.kept?("Dark Angel wings", "Dark-Angel-Flügel")).to be(true)
    # A word of the trade in a name, and a single name written small.
    expect(names(characters: "Sword Maiden").kept?("Extra Sword Maiden figure", "Zusätzliche Figur")).to be(true)
    expect(names(characters: "miu").kept?("bust with miu", "Büste")).to be(true)
    # A name written small in the title is one as it is written there.
    expect(names(characters: "miHoYo Kiana").kept?("bust of miHoYo Kiana", "Büste")).to be(false)
  end

  it "reads a prepared product: its listing's title, its character and both names of its franchise" do
    franchise = create(:franchise, name: "Tensura", official_name: "That Time I Got Reincarnated")
    product = create(:product, :published, original_title: "Some Studio Rimuru")
    prepared = create(:prepared_product, supplier_product: product, character: "Milim Nava", franchise: franchise)
    read = described_class.for(prepared, product)

    expect([ "Rimuru", "Milim", "Tensura", "Reincarnated" ].map { |text| read.name?(text) }).to all(be(true))
    expect(read.name?("Shion")).to be(false)
    expect(described_class.for(prepared, nil).name?("Rimuru")).to be(false)
  end
end
