require "rails_helper"

# When a product of the shop may be the statue a prepared product is (#104):
# the studio agrees and one name agrees.
RSpec.describe Shopify::Likeness do
  let(:shop_product) { Data.define(:title, :vendor) }

  def product(title, vendor) = shop_product.new(title: title, vendor: vendor)

  # The studio a title names at its end is its vendor, where a row names no other.
  def alike(studio, character, title, vendor: nil, listing: nil)
    described_class.call(product(title, vendor || described_class.title_studio(title)), studio: studio, character: character, names: [ [ listing, "listing" ] ])
  end

  # The table of the plan (docs/SHOPIFY.md, "How the shop is asked"). whole:
  # the rule before #104 found it too.
  table = [
    [ 1, "the shorter name of 652", "Aries Force Studio", "Leon S. Kennedy & Grace Ashcroft & T-501 Tyrant",
      "Resident Evil Requiem - Leon & Grace | 1:4 Resin Statue | by Aries Force Studio", {}, { how: "contained", words: %w[leon grace] } ],
    [ 2, "another studio", "Aries Force Studio", "Leon S. Kennedy & Grace Ashcroft & T-501 Tyrant",
      "Resident Evil Requiem - Leon & Grace | 1:4 Resin Statue | by HP Studio", {}, nil ],
    [ 3, "a first name alone in the shop", "AstralSpirit Studio", "Yor Forger",
      "Spy x Family - Yor | 1:4 Resin Statue | by AstralSpirit Studio", {}, { how: "contained", words: %w[yor] } ],
    [ 4, "a theme in the shop's title", "ANE Studio", "Reze",
      "Chainsaw Man - Bomb Girl Reze | Resin Statue | by ANE Studio", {}, { how: "contains", words: %w[reze], whole: true } ],
    [ 5, "the listing's name", "DREAM Studio", "Monkey D. Luffy",
      "One Piece - Gear 4 Tankman | 1:6 Resin Statue | by Dream Studio", { listing: "Gear 4 Tankman Luffy" }, { how: "contained", words: %w[gear tankman], name_from: "listing" } ],
    [ 6, "the studio by its key", "HaoBo Studio", "Chun Li",
      "Street Fighter - Chun Li | 1:4 Resin Statue | von Hao Bo Studio", {}, { how: "contains", words: %w[chun li] } ],
    [ 7, "a name written in one", "LingYue", "HuTao",
      "Genshin Impact - Hu Tao | 1:4 Resin Statue | by Ling Yue Studio", {}, { how: "letters", words: %w[hutao] } ],
    [ 8, "the studio from the title", "Iron Curtain Studio", "Garp",
      "One Piece - Monkey D. Garp | 1:4 Resin Statue | von Iron Curtain Studio", { vendor: "HandsomeCake Goodies" }, { how: "contains", words: %w[garp], studio_from: "title" } ],
    [ 9, "a part of a collaboration", "LX Studio", "Portgas D. Ace",
      "One Piece - Portgas D Ace | 1:4 Resin Statue | by HX & LX Studio", {}, { how: "contains", words: %w[portgas ace] } ],
    [ 10, "a hyphen in the name", "27Abyss Studio", "Spider-Man",
      "Marvel – Spiderman | 1:1 Resin Bust | von 27abyss Studio", {}, { how: "letters", words: %w[spiderman] } ],
    [ 11, "a name of single letters", "HanYue Studio", "C.C.",
      "Code Geass - C.C. | 1:4 Resin Statue | by HanYue Studio", {}, { how: "contained", words: %w[c] } ],
    [ 12, "one letter in the shop", "X Studio", "L Lawliet",
      "Death Note - L | 1:4 Resin Statue | by X Studio", {}, { how: "contained", words: %w[l] } ],
    [ 13, "a name without Latin letters", "X Studio", "胡桃",
      "原神 - 胡桃 | 1:4 Resin Statue | by X Studio", {}, { how: "written", words: %w[胡桃] } ],
    [ 14, "one figure of ours is the shop's whole name", "Prime 1 Studio", "Guts & Casca",
      "Berserk - Guts | 1:4 Resin Statue | by Prime 1 Studio", {}, { how: "contained", words: %w[guts] } ],
    [ 15, "a theme in our name", "Fantasy Studio", "Satoru Gojo (Jujutsu High)",
      "Jujutsu Kaisen - Satoru Gojo | 1:6 Resin Statue | by Fantasy Studio", {}, { how: "contained", words: %w[satoru gojo] } ],
    [ 16, "a studio word is all that differs", "Jimei Palace Studio", "Kuzan",
      "One Piece - Kuzan | 1:4 Resin Statue | von Jimei Palace", {}, { how: "contains", words: %w[kuzan] } ],
    [ 17, "a number in our name", "HunDian Studio", "Lady Maria 3.0",
      "Bloodborne - Lady Maria | 1:4 Resin Statue | by HunDian Studio", {}, { how: "contains", words: %w[lady maria], whole: true } ],
    [ 18, "the words in another order", "Floating Light Studio", "Hayato Gokudera",
      "Katekyo Hitman Reborn - Gokudera Hayato | 1:6 Resin Statue | by Floating light Studio", {}, { how: "contains", words: %w[hayato gokudera], whole: true } ],
    [ 19, "a character the franchise is named after", "ANE Studio", "Frieren",
      "Frieren: Beyond Journey's End - Stark | 1:6 Resin Statue | by ANE Studio", {}, { how: "contains", words: %w[frieren], whole: true } ],
    [ 20, "glue words in our name", "X Studio", "The Statue of Goku",
      "Dragon Ball - Goku | 1:4 Resin Statue | by X Studio", {}, { how: "contained", words: %w[goku] } ],
    [ 21, "a studio whose own name has an &: what the parts cost", "Wing Studio", "Malenia",
      "Elden Ring - Malenia | 1:4 Resin Statue | by Sword & Wing Studio", {}, { how: "contains", words: %w[malenia] } ],
    [ 22, "a family name alone", "PG Studio", "Illumi Zoldyck", "Hunter x Hunter - Killua Zoldyck | 1:6 Resin Statue | by PG Studio", {}, nil ],
    [ 23, "two members of a family", "X Studio", "Monkey D. Luffy", "One Piece - Monkey D. Garp | 1:4 Resin Statue | by X Studio", {}, nil ],
    [ 24, "one figure of two", "X Studio", "Luffy & Zoro", "One Piece - Luffy & Shanks | 1:4 Resin Statue | by X Studio", {}, nil ],
    [ 25, "a word missing on either side", "PG Studio", "Killua Zoldyck", "Hunter x Hunter - Killua & Gon | 1:6 Resin Statue | by PG Studio", {}, nil ],
    [ 26, "the franchise's words in the shop's name", "X Studio", "Leon S. Kennedy", "Resident Evil - Requiem Leon | 1:4 Resin Statue | by X Studio", {}, nil ],
    [ 27, "a studio whose name shares a word", "Dragon Studio", "Itachi", "Naruto - Itachi | 1:4 Resin Statue | by Dragon Frontier Studio", {}, nil ],
    [ 28, "a studio word is no studio", "Studio", "Itachi", "Naruto - Itachi | 1:4 Resin Statue | by X Studio", {}, nil ],
    [ 29, "a listing without a character", "X Studio", "Nico Robin", "One Piece - Nami | 1:4 Resin Statue | by X Studio", { listing: " " }, nil ]
  ]

  # Every question of the table against every product of it (#151).
  it "says the same of every product with the studios' keys kept between them as without, and works out each name once" do
    products = table.map { |_, _, _, _, title, more, _| product(title, more[:vendor] || described_class.title_studio(title)) }
    asked = table.map { |_, _, studio, character, _, more, _| { studio: studio, character: character, studios: [ nil, "#{studio} Toys" ], names: [ [ more[:listing], "listing" ] ] } }
    alone = asked.map { |question| products.map { |row| described_class.call(row, **question) } }
    worked_out = Hash.new(0)
    allow(described_class).to receive(:studio_keys).and_wrap_original { |original, names| worked_out[names] += 1; original.call(names) }

    kept = asked.map do |question|
      worked_out.clear
      keys = {}
      products.map { |row| described_class.call(row, **question, keys: keys) }.tap do
        expect(worked_out.values.uniq - [ 1 ]).to eq([])
        # What is kept is what the names alone give.
        keys.each { |names, found| expect(found).to eq(described_class.studio_keys(names)) }
      end
    end

    expect(kept).to eq(alone)
    expect(alone.flatten.compact.size).to be > table.count { |row| row.last }
  end

  table.each do |number, what, studio, character, title, more, expected|
    it "row #{number}, #{what}: #{expected ? expected[:how] : 'nothing agrees'}" do
      agreed = alike(studio, character, title, **more)
      next expect(agreed).to(be_nil) unless expected

      expect(agreed).to include(
        "how" => expected[:how], "words" => expected[:words], "whole" => expected.fetch(:whole, false),
        "studio_from" => expected.fetch(:studio_from, "vendor"), "name_from" => expected.fetch(:name_from, "character"),
        "name" => expected[:name_from] == "listing" ? more[:listing] : character
      )
    end
  end

  # The owner, 2026-12-22: these two of the shop are the same article.
  describe "the shop's two Yor Forgers of AstralSpirit Studio" do
    let(:draft) { "Spy x Family - Yor Forger | 1:4 Resin Statue | by AstralSpirit Studio" }
    let(:active) { "Spy x Family - Yor | 1:4 Resin Statue | by AstralSpirit Studio" }

    it "are alike in both directions: the longer name finds the shorter, which the rule before did not" do
      expect(alike("AstralSpirit Studio", described_class.title_name(draft), active)).to include("how" => "contained", "words" => %w[yor], "whole" => false)
      expect(alike("AstralSpirit Studio", described_class.title_name(active), draft)).to include("how" => "contains", "words" => %w[yor], "whole" => true)
    end
  end

  it "still finds what the rule before found, and says so" do
    reze = "Chainsaw Man - Bomb Girl Reze | Resin Statue | by ANE Studio"
    sasaki = "Smoking Behind the Supermarket with You - Sasaki & Tayama (Chibi) | by ANE Studio"

    expect(alike("ANE Studio", "Reze", reze)).to include("whole" => true)
    expect(alike("ANE Studio", "Sasaki & Tayama", sasaki)).to include("whole" => true)
    expect(alike("ane studio", "Sasaki & Tayama", sasaki)).to include("whole" => true)
    expect(alike("ANE Studio", "Reze", "Chainsaw Man - Power | 1:6 Resin Statue | by ANE Studio")).to be_nil
    expect(alike("ANE Studio", "Sasaki & Tayama", "Sasaki alone | by ANE Studio")).to be_nil
  end

  it "takes the prepared character before the listing's name" do
    expect(alike("X Studio", "Luffy", "One Piece - Luffy | by X Studio", listing: "Luffy Gear 4")).to include("name" => "Luffy", "name_from" => "character")
  end

  it "compares the listings' studio where ours differs, or is missing" do
    shop = product("One Piece - Nami | by Ling Yue Studio", "Ling Yue Studio")

    expect(described_class.call(shop, studio: "Another", character: "Nami", studios: [ nil, "LingYue" ])).to include("studio" => "Ling Yue Studio", "whole" => false)
    expect(described_class.call(shop, studio: nil, character: "Nami", studios: [ "LingYue" ])).to include("studio" => "Ling Yue Studio")
    expect(described_class.call(shop, studio: nil, character: "Nami")).to be_nil
    expect(described_class.call(shop, studio: "LingYue", character: nil)).to be_nil
  end

  it "compares a name as written only where it has no Latin letter or digit, and whatever the width of its signs" do
    expect(alike("X Studio", "Rem", "Touhou - Remilia Scarlet | by X Studio")).to be_nil
    expect(alike("X Studio", "ｷﾞｱ", "ワンピース - ルフィ ギア | by X Studio")).to include("how" => "written", "words" => %w[ギア])
  end

  # Not the name that agreed: the rule before #104 knew the prepared character alone.
  it "calls a match whole by the prepared character, not by the listing's name that agrees" do
    snakeman = "One Piece - Gear 4 Snakeman | 1:4 Resin Statue | by X Studio"

    expect(alike("X Studio", "Monkey D. Luffy", snakeman, listing: "Gear 4")).to include("how" => "contains", "name_from" => "listing", "whole" => false)
    expect(alike("X Studio", "Gear 4", snakeman)).to include("how" => "contains", "name_from" => "character", "whole" => true)
  end

  it "compares no name of punctuation alone" do
    expect(alike("X Studio", "?", "One Piece - Who? | by X Studio")).to be_nil
  end

  it "leaves glue words out of the shop's name, unless there is nothing else" do
    expect(alike("X Studio", "Son Goku", "Dragon Ball - The Statue of Goku | by X Studio")).to include("how" => "contained", "words" => %w[goku])
    expect(alike("X Studio", "Goku", "The Edition | by X Studio")).to be_nil
  end

  it "reads the name a title of the shop carries" do
    {
      "Resident Evil Requiem - Leon & Grace | 1:4 Resin Statue | by X" => "Leon & Grace",
      "Marvel – Spiderman | 1:1 Resin Bust | von X" => "Spiderman",
      "Batman— The Joker | by X" => "The Joker",
      "Batman -Joker | by X" => "Joker",
      "Spider-Man | by X" => "Spider-Man",
      "Frieren: Beyond Journey's End - Stark | by X" => "Stark",
      "Fate: Stay Night - Saber - Alter | by X" => "Saber - Alter",
      "Messmer" => "Messmer", "Elden Ring - " => "Elden Ring -", "" => "", nil => ""
    }.each { |title, name| expect(described_class.title_name(title)).to eq(name) }
  end

  it "reads the studio a title of the shop names" do
    {
      "One Piece - Nami | 1:4 Resin Statue | by HP Studio" => "HP Studio", "One Piece - Nami | von Jimei Palace" => "Jimei Palace",
      "One Piece - Nami | 1:4 Resin Statue" => nil, "One Piece - Nami | by " => nil, "Bybit | Bygone" => nil, nil => nil
    }.each { |title, studio| expect(described_class.title_studio(title)).to eq(studio) }
  end

  it "gives a collaboration the key of each part, and no key to a studio word alone or a single letter" do
    {
      "X Studio" => %w[x], "Sword & Wing Studio" => %w[swordwing sword wing], "HX & LX Studio" => %w[hxlx hx lx],
      "More Fun Studio×Monkey D. Studio" => %w[morefunstudioxmonkeyd morefun monkeyd], "One More x YQY Studio" => %w[onemorexyqy onemore yqy],
      "PiJi ft. LouLL AroLL Studios" => %w[pijiftloullaroll piji loullaroll], "PiJi feat. LouLL Studio" => %w[pijifeatloull piji loull],
      "Toys & Studio" => %w[toysstudio], "Max Studio" => %w[max], " " => [],
      "D & Wing Studio" => %w[dwing wing], "X-Men Studio" => %w[xmen], "Studio 4x4" => %w[4x4], "HX X LX" => %w[hxxlx hx lx]
    }.each { |name, keys| expect(described_class.studio_keys([ name ])).to eq(keys) }
  end

  it "says in one sentence what agreed" do
    expect(described_class.sentence(alike(*table[0][2..4]))).to eq(
      "Agreed: the studio \"Aries Force Studio\" (the shop's vendor); every word of the shop's name is in the character " \
      "\"Leon S. Kennedy & Grace Ashcroft & T-501 Tyrant\" (\"leon\", \"grace\")."
    )
    expect(described_class.sentence(alike(*table[7][2..4], vendor: "HandsomeCake Goodies"))).to eq(
      "Agreed: the studio \"Iron Curtain Studio\" (named in the shop's title); every word of the character \"Garp\" is in the shop's title (\"garp\")."
    )
    expect(described_class.sentence(alike(*table[4][2..4], listing: "Gear 4 Tankman Luffy"))).to end_with(
      "every word of the shop's name is in the supplier's name \"Gear 4 Tankman Luffy\" (\"gear\", \"tankman\")."
    )
    expect(described_class.sentence(alike(*table[9][2..4]))).to end_with("the character \"Spider-Man\" and the shop's name are the same letters (\"spiderman\").")
    expect(described_class.sentence(alike(*table[12][2..4]))).to end_with("the shop's title has the character \"胡桃\" as written.")
  end
end
