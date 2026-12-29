require "rails_helper"

# Whether a card of the supplier's catalogue is a product of the shop, by
# their titles alone (#51): of the studio, near the name, or fitting the
# whole title. Pure functions; every name here is made up.
RSpec.describe OlderProducts::Fit do
  def subject_of(title, vendor = "Nimbus Studio") = described_class.subject(title: title, vendor: vendor)

  # :fits, :near (of the studio and near the name, not fitting), :studio (of the studio, not near), or :other.
  def relation(title, vendor, card)
    subject = subject_of(title, vendor)
    reading = described_class.read(card)
    return :other unless subject.keys.any? { |key| described_class.of?(reading, key) }
    return :fits if described_class.fits?(reading, subject)

    described_class.near?(reading, subject) ? :near : :studio
  end

  mira = "Made-up Saga - Mira | 1:6 Resin Statue | by Nimbus Studio"
  [
    [ "the studio and the whole name", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira", :fits ],
    [ "the listing's state is no word", mira, "Nimbus Studio", "【IN-STOCK】Nimbus Studio 1:6 Mira", :fits ],
    [ "a sold-out marker in brackets is no word", mira, "Nimbus Studio", "[Sold out] Nimbus Studio 1:6 Mira", :fits ],
    [ "no scale on the card", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio Mira", :fits ],
    [ "no scale in the shop's title", "Made-up Saga - Mira | Resin Statue | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:4 Mira", :fits ],
    [ "the scale written with a slash", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1/6 Mira", :fits ],
    [ "another scale", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:4 Mira", :near ],
    [ "two scales against one", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:4/1:6 Mira", :near ],
    [ "the same two scales in another order", "Made-up Saga - Mira | 1:4/1:6 Resin Statues | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6/1:4 Mira", :fits ],
    [ "glue words", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira statue ver", :fits ],
    [ "a 2.0 on the card", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira 2.0", :near ],
    [ "a 2.0 in the shop", "Made-up Saga - Mira 2.0 | 1:6 Resin Statue | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira", :near ],
    [ "a 2.0 on both", "Made-up Saga - Mira 2.0 | 1:6 Resin Statue | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira 2.0", :fits ],
    [ "an edition on the card", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira Deluxe", :near ],
    [ "a theme on the card", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio Beach Mira", :near ],
    [ "the theme in the shop's title too", "Made-up Saga - Mira (Beach) | 1:6 Resin Statue | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio Beach Mira", :fits ],
    [ "a part on the card", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira with Sword", :near ],
    # What a card says of the listing, not of the statue (LISTING_WORDS), and what looks like it.
    [ "with LED on the card", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira with LED", :fits ],
    [ "Licensed on the card", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira Licensed", :fits ],
    [ "with LED and Licensed on the card", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira with LED Licensed", :fits ],
    [ "a theme beside with LED", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Beach Mira with LED", :near ],
    [ "a 2.0 beside Licensed", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira 2.0 Licensed", :near ],
    [ "another scale beside with LED", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:4 Mira with LED", :near ],
    [ "a bust", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira Bust", :near ],
    [ "a set", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira Set", :near ],
    [ "a colour", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira Blue", :near ],
    [ "with LED in another part of the shop's title only", "Made-up Saga - Mira | 1:6 Resin Statue | with LED | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira", :fits ],
    [ "Licensed in another part of the shop's title only", "Made-up Saga - Mira | Licensed Statue | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira", :fits ],
    [ "a theme beside with LED in another part of the shop's title", "Made-up Saga - Mira | Beach with LED | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira", :near ],
    [ "the listing's word in the shop's title still makes a card near", "Made-up Saga - Mira | with LED | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Tavi with LED", :near ],
    # A material on the card counts for nothing only where the shop's title names it too.
    [ "the same material on both", "Made-up Saga - Mira | 1:7 PVC Statue | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:7 Mira PVC", :fits ],
    [ "one of the shop's two materials on the card", "Made-up Saga - Mira | 1:7 PVC & ABS Statue | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:7 Mira ABS", :fits ],
    [ "another material on the card", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira PVC", :near ],
    [ "a second material on the card", "Made-up Saga - Mira | 1:7 PVC Statue | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:7 Mira PVC Resin", :near ],
    [ "a material on the card only", "Made-up Saga - Mira | 1:7 | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:7 Mira PVC", :near ],
    # A part both titles name leaves nothing over on either side, "PU" is a material, and "Lifesize" says no more than the 1:1 beside it (#165).
    [ "the same part on both", "Made-up Saga - Mira | 1:1 Resin Bust | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:1 Mira Bust", :fits ],
    [ "the same part on both, with LED", "Made-up Saga - Mira | 1:1 Resin Bust | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:1 Mira Bust with LED", :fits ],
    [ "a part in the shop's title only", "Made-up Saga - Mira | 1:1 Resin Bust | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:1 Mira", :near ],
    [ "the same part, and a number on the card", "Made-up Saga - Mira | 1:1 Resin Bust | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:1 Mira 2.0 Bust", :near ],
    [ "the same part, and a theme in the shop's title", "Made-up Saga - Mira | Beach Bust | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:1 Mira Bust", :near ],
    [ "the same part, and another scale", "Made-up Saga - Mira | 1:2 Resin Bust | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:1 Mira Bust", :near ],
    [ "a size that is no scale, on both", "Made-up Saga - Mira | POP/1:6 Resin Statue | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6/POP Mira", :fits ],
    [ "an edition written out on one, short on the other", "Made-up Saga - Mira | Deluxe | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira DX", :fits ],
    [ "two editions", "Made-up Saga - Mira | Deluxe | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira EX", :near ],
    [ "PU as the material", "Made-up Saga - Mira | 1:6 PU Statue | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira", :fits ],
    [ "PU on the card only", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira PU", :near ],
    [ "Lifesize beside 1:1 in the shop's title", "Made-up Saga - Mira | 1:1 Lifesize Resin Statue | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:1 Mira", :fits ],
    [ "Life size as two words, beside 1:1 on the card", "Made-up Saga - Mira | 1:1 Resin Statue | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:1 Mira Life Size", :fits ],
    [ "Lifesize without a scale", "Made-up Saga - Mira | Lifesize Statue | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira", :near ],
    [ "Lifesize on a card that states another scale", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira Lifesize", :near ],
    # The tag a card begins with is its state, whatever it says.
    [ "a misspelt state", mira, "Nimbus Studio", "【PRE-ODRER】Nimbus Studio 1:6 Mira", :fits ],
    [ "a state the code does not know", mira, "Nimbus Studio", "【Early Bird】Nimbus Studio 1:6 Mira", :fits ],
    [ "a warehouse", mira, "Nimbus Studio", "【Warehouse EU】Nimbus Studio 1:6 Mira", :fits ],
    [ "such a tag in square brackets", mira, "Nimbus Studio", " [Early Bird] Nimbus Studio 1:6 Mira", :fits ],
    [ "such a tag and another figure", mira, "Nimbus Studio", "【Early Bird】Nimbus Studio 1:6 Tavi", :studio ],
    [ "such a tag and another studio", mira, "Nimbus Studio", "【Early Bird】Other Works 1:6 Mira", :other ],
    [ "a tag at the end", mira, "Nimbus Studio", "Nimbus Studio 1:6 Mira 【Blue】", :near ],
    [ "a second tag", mira, "Nimbus Studio", "【Early Bird】Nimbus Studio 1:6 Mira 【Blue】", :near ],
    [ "the scale in such a tag", mira, "Nimbus Studio", "【Early Bird 1:4】Nimbus Studio Mira", :near ],
    [ "a word of the name in such a tag", mira, "Nimbus Studio", "【Mira Week】Nimbus Studio 1:6 Tavi", :near ],
    # A word there that can tell two statues apart (APART), and a number.
    [ "a bust in such a tag", mira, "Nimbus Studio", "【Bust】Nimbus Studio 1:6 Mira", :near ],
    [ "an edition in such a tag", mira, "Nimbus Studio", "【EX Version】Nimbus Studio 1:6 Mira", :near ],
    [ "an edition written out in such a tag", mira, "Nimbus Studio", "【Exclusive】Nimbus Studio 1:6 Mira", :near ],
    [ "another edition in such a tag", mira, "Nimbus Studio", "【DX】Nimbus Studio 1:6 Mira", :near ],
    [ "that edition written out in such a tag", mira, "Nimbus Studio", "【Deluxe】Nimbus Studio 1:6 Mira", :near ],
    [ "a combo in such a tag", mira, "Nimbus Studio", "【Combo】Nimbus Studio 1:6 Mira", :near ],
    [ "a set in such a tag", mira, "Nimbus Studio", "【Set】Nimbus Studio 1:6 Mira", :near ],
    [ "a number in such a tag", mira, "Nimbus Studio", "【2.0】 Nimbus Studio 1:6 Mira", :near ],
    [ "a studio in the first tag", mira, "Nimbus Studio", "【Nimbus Studio】1:6 Mira", :fits ],
    [ "nothing but a tag", mira, "Nimbus Studio", "【Nimbus 1:6 Mira】", :fits ],
    # The title's last part names the vendor without "by".
    [ "the vendor as the last part", "Made-up Saga - Mira | 1:6 Resin Statue | Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira", :fits ],
    [ "the vendor after vom", "Made-up Saga - Mira | 1:6 Resin Statue | vom Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira", :fits ],
    [ "a second figure on the card", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira & Tavi", :near ],
    [ "half of the shop's name", "Made-up Saga - Mira Vale | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio Mira", :near ],
    [ "the name's words in another order", "Made-up Saga - Tavi Orn | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio Orn Tavi", :fits ],
    [ "the name as one word on the card", "Made-up Saga - Tavi Orn | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio TaviOrn", :fits ],
    [ "the name as two words on the card", "Made-up Saga - TaviOrn | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio Tavi Orn", :fits ],
    [ "the name inside a longer word of the card", "Made-up Saga - Orrin | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio KalOrrin", :near ],
    [ "a word of the card inside the name", "Made-up Saga - KalOrrin | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio Orrin", :near ],
    [ "two letters inside a word say nothing", "Made-up Saga - Io | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio Violet", :studio ],
    [ "another figure of the studio", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Tavi", :studio ],
    [ "the studio spaced differently", "Made-up Saga - Mira | by Ling Vale Studio", "Ling Vale Studio", "【PRE-ORDER】LingVale Studio 1:6 Mira", :fits ],
    [ "the studio without its generic word", "Made-up Saga - Mira | by Rocket Tinker Toys", "Rocket Tinker Toys", "【IN-STOCK】Rocket Tinker 1:6 Mira", :fits ],
    [ "the studio and its generic word as one word", mira, "Nimbus Studio", "【PRE-ORDER】NimbusStudio Mira", :near ],
    [ "a studio that only begins alike", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Works Studio Mira", :near ],
    [ "a studio spelled alike", "Made-up Saga - Mira | by Cloudislet Studio", "Cloudislet Studio", "【PRE-ORDER】Cloudlslet Studio 1:6 Mira", :other ],
    [ "another studio", mira, "Nimbus Studio", "【PRE-ORDER】Other Works 1:6 Mira", :other ],
    [ "a collaboration, written the same", "Made-up Saga - Mira | by Nimbus × Vale Studio", "Nimbus × Vale Studio", "【PRE-ORDER】Nimbus × Vale Studio 1:6 Mira", :fits ],
    [ "one studio of a collaboration", "Made-up Saga - Mira | by Nimbus × Vale Studio", "Nimbus × Vale Studio", "【PRE-ORDER】Vale Studio 1:6 Mira", :near ],
    [ "a collaboration for one studio's product", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus × Vale Studio 1:6 Mira", :near ],
    [ "a name that is the studio's word", "Made-up Saga - Nimbus | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6", :studio ],
    [ "the studio's word a second time as the name", "Made-up Saga - Nimbus | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Nimbus", :fits ],
    [ "a name of one letter", "Made-up Saga - Q | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Q", :fits ],
    [ "a title without its studio never fits", "Made-up Saga - Mira | 1:6 Resin Statue", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira", :near ],
    [ "a vendor that is not the title's studio never fits", mira, "Our Own Shop", "【PRE-ORDER】Nimbus Studio 1:6 Mira", :near ],
    [ "a theme in another part of the shop's title only", "Made-up Saga - Mira | Beach | 1:6 Resin Statue | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira", :near ],
    [ "an edition in another part of the shop's title only", "Made-up Saga - Mira | Deluxe Version | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira", :near ],
    [ "a single letter in another part of the shop's title only", "Made-up Saga - Mira | B | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira", :near ],
    [ "the material and the kind in another part say nothing", "Made-up Saga - Mira | 1:6 Scale PVC Statue | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira", :fits ],
    [ "polystone, vinyl and ABS say nothing either", "Made-up Saga - Mira | Polystone Vinyl ABS Statue | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira", :fits ],
    [ "the card names only the theme", "Made-up Saga - Mira | Tidal Form | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio Tidal Form", :near ],
    [ "one letter of another part is no shared word", "Made-up Saga - Mira | Version B | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio Tavi B", :studio ],
    [ "a short name written apart", "Made-up Saga - 2B | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 2 B", :fits ],
    [ "initials written together", "Made-up Saga - C.C. | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 CC", :fits ],
    [ "the initials of a longer name written together", "Made-up Saga - C.C. Vale | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 CC", :near ],
    [ "a name of two letters at the end of a word", "Made-up Saga - Ai | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio HoshiAi", :near ],
    [ "a name of two letters at the beginning of a word", "Made-up Saga - Ai | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio AiHoshi", :near ],
    [ "a single digit of the name", "Made-up Saga - No. 9 | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio Number 9", :near ],
    [ "the digits of a 2.0 are no shared word", "Made-up Saga - Mira 2.0 | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio Tavi 2.0", :studio ],
    [ "a scale beside the name is no shared word", "Made-up Saga - Mira 1/6 | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio Unit 6", :studio ],
    [ "a name that is a studio's generic word", "Made-up Saga - Toy | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Toy", :fits ],
    [ "a name that is a studio's generic word, and another card", "Made-up Saga - Toy | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Tavi", :studio ],
    [ "a generic word in a longer name", "Made-up Saga - Toy Warden | by Nimbus Studio", "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Toy Vale", :near ]
  ].each do |what, title, vendor, card, expected|
    it "#{what}: #{expected}" do
      expect(relation(title, vendor, card)).to eq(expected)
    end
  end

  it "says the same of every card with the name's words in another order: what one card used of them is there for the next" do
    cards = %w[PRE-ORDER IN-STOCK].map { |state| "【#{state}】Nimbus Studio Orn Tavi" }

    expect(cards.map { |card| relation("Made-up Saga - Tavi Orn | by Nimbus Studio", "Nimbus Studio", card) }).to eq(%i[fits fits])
  end

  # What speaks against a card that shows the product's picture (#165): as the phrases the titles say, "scales", "material", "figures: card" "figures: shop" or "script".
  # The words of one title only, which a model's yes does not pass (#165).
  describe ".one_sided" do
    def one_sided(title, card, vendor: "Nimbus Studio") = described_class.one_sided(described_class.read(card), subject_of(title, vendor))

    saga = ->(name, parts = "1:6 Resin Statue") { "Made-up Saga - #{name} | #{parts} | by Nimbus Studio" }
    [
      [ "nothing beside the studio, the franchise, the state, the scale and the filler", saga["Mira"], "【PRE-ORDER】Nimbus Studio 1:4 Made-up Saga Mira PVC Statue with LED Licensed", [], [] ],
      [ "one word of the franchise", saga["Mira"], "【IN-STOCK】Nimbus Studio Saga Mira", [], [] ],
      [ "a state nobody knows", saga["Mira"], "【Early Bird】Nimbus Studio Mira", [], [] ],
      [ "less of the name on the listing", saga["Mira Vale"], "【PRE-ORDER】Nimbus Studio Mira", [], [] ],
      [ "a name written with other gaps or long vowels", saga["Hanako Toushirou"], "【PRE-ORDER】Nimbus Studio Hana ko Toshirou", %w[hana ko], [] ],
      [ "a name in one word", saga["Mira Vale"], "【PRE-ORDER】Nimbus Studio MiraVale", [], [] ],
      [ "a long vowel", saga["Toushirou"], "【PRE-ORDER】Nimbus Studio Toshiro", [], [] ],
      [ "two words that say the same", saga["Mira", "Gold"], "【PRE-ORDER】Nimbus Studio Golden Mira", [], [] ],
      [ "a theme on the listing", saga["Mira"], "【PRE-ORDER】Nimbus Studio Harbour Mira", %w[harbour], [] ],
      [ "a theme the listing has in its first brackets", saga["Mira", "Harbour"], "【PRE-ORDER Harbour】Nimbus Studio Mira", [], [] ],
      [ "a studio's word that stands on the listing as a theme", "Made-up Saga - Mira | 1:6 | by Harbour Studio", "【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", %w[harbour], [] ],
      [ "a partner studio the listing names as a word", "Made-up Saga - Mira | 1:6 | by Nimbus Studio × Vale Works", "【PRE-ORDER】Nimbus Studio Vale Works Mira", [], [] ],
      [ "a theme on both", saga["Mira", "Harbour"], "【PRE-ORDER】Nimbus Studio Harbour Mira", [], [] ],
      [ "more of a name on the listing", saga["Mira"], "【PRE-ORDER】Nimbus Studio Mira Vale", %w[vale], [] ],
      [ "a word between the shop's bars", saga["Mira", "Harbour | 1:6"], "【PRE-ORDER】Nimbus Studio Mira", [], %w[harbour] ],
      [ "a word in the brackets of the shop's name", saga["Mira (Harbour)"], "【PRE-ORDER】Nimbus Studio Mira", [], %w[harbour] ],
      [ "a word in the square brackets of the name", saga["Mira [Harbour]"], "【PRE-ORDER】Nimbus Studio Mira", [], %w[harbour] ],
      [ "a word in the wide brackets of the name", saga["Mira 【Harbour】"], "【PRE-ORDER】Nimbus Studio Mira", [], %w[harbour] ],
      [ "a word in corner brackets", saga["Mira 「Harbour」"], "【PRE-ORDER】Nimbus Studio Mira", [], %w[harbour] ],
      [ "a word in quotes", saga['Mira "Harbour"'], "【PRE-ORDER】Nimbus Studio Mira", [], %w[harbour] ],
      [ "a word in curly quotes", saga["Mira “Harbour”"], "【PRE-ORDER】Nimbus Studio Mira", [], %w[harbour] ],
      [ "a word in single quotes", saga["Mira 'Harbour'"], "【PRE-ORDER】Nimbus Studio Mira", [], %w[harbour] ],
      [ "an apostrophe inside a word", saga["Mir'a Va'le"], "【PRE-ORDER】Nimbus Studio Mir'a", [], [] ],
      [ "a word in single quotes after a genitive", saga["Mira's Vale 'Harbour'"], "【PRE-ORDER】Nimbus Studio Mira's", [], %w[harbour] ],
      [ "two genitives, which quote nothing", saga["Mira's Kesh' Vale"], "【PRE-ORDER】Nimbus Studio Mira's", [], [] ],
      [ "a word after a colon", saga["Mira: Harbour"], "【PRE-ORDER】Nimbus Studio Mira", [], %w[harbour] ],
      [ "such a word on both", saga["Mira: Harbour"], "【PRE-ORDER】Nimbus Studio Harbour Mira", [], [] ],
      [ "a plain word more of the name", saga["Harbour Mira"], "【PRE-ORDER】Nimbus Studio Mira", [], [] ],
      [ "a word beside the studio", "Made-up Saga - Mira | 1:6 | by Nimbus Studio (Spoken Version)", "【PRE-ORDER】Nimbus Studio Mira", [], %w[spoken] ],
      [ "a partner studio both name", "Made-up Saga - Mira | 1:6 | by Nimbus Studio × Vale Works", "【PRE-ORDER】Nimbus Studio × Vale Works Mira", [], [] ],
      [ "a figure of its own on the listing", saga["Mira"], "【PRE-ORDER】Nimbus Studio Mira x Tavi", %w[tavi], [] ],
      [ "a partner studio the listing names alone", saga["Mira"], "【PRE-ORDER】Nimbus Studio × Orrin Works Mira", %w[orrin works], [] ]
    ].each do |what, title, card, theirs, ours|
      it "is #{[ *theirs, *ours ].empty? ? 'nothing' : [ *theirs, *ours ].join(', ')} for #{what}" do
        expect(one_sided(title, card)).to eq([ theirs, ours ])
      end
    end
  end

  describe ".name_beyond" do
    def beyond(name, card) = described_class.name_beyond(described_class.read(card), subject_of("Made-up Saga - #{name} | 1:6 Resin Statue | by Nimbus Studio", "Nimbus Studio"))

    it "is the words of the shop's name the listing does not have, however it writes the others" do
      expect(beyond("Harbour Mira", "【PRE-ORDER】Nimbus Studio 1:6 Mira")).to eq(%w[harbour])
      expect(beyond("Mira Vale", "【PRE-ORDER】Nimbus Studio 1:6 Mira")).to eq(%w[vale])
      expect(beyond("Mira Vale", "【PRE-ORDER】Nimbus Studio 1:6 MiraVale")).to eq([])
      expect(beyond("Toushirou Vale", "【PRE-ORDER】Nimbus Studio Toshiro")).to eq(%w[vale])
      expect(beyond("Mira", "【PRE-ORDER】Nimbus Studio 1:6 Mira")).to eq([])
    end
  end

  describe ".against" do
    def against(title, card, vendor: "Nimbus Studio")
      found = described_class.against(described_class.read(card), subject_of(title, vendor), title: card)
      said = found.card.map { |phrase| described_class.as_written(phrase, found.title) } + found.shop.map { |phrase| "shop: #{described_class.as_written(phrase, title)}" }
      said + [ ("scales" if found.scales), ("material" if found.material), ("figures: #{found.figures}" if found.figures), ("script" if found.script) ].compact
    end

    saga = ->(name, parts = "Resin Statue") { "Made-up Saga - #{name} | #{parts} | by Nimbus Studio" }

    it "has the words of a dearer, a plainer and an adult version, and those of a collector's" do
      expect(described_class::TELLING).to include(*%w[basic lite luxury elite sp collector collectors nsfw sfw])
      expect(against(saga["Mira"], "【PRE-ORDER】Nimbus Studio 1:6 Mira Collector's Edition")).to be_present
    end

    # Every word of TELLING, each beside the name on the card alone and in the shop's title alone.
    OlderProducts::Fit::TELLING.uniq.each do |word|
      letter = word.size == 1
      it "says that “#{word}” stands in one title only#{', beside “version”' if letter}" do
        phrase = letter ? "#{word} version" : word
        expect(against(saga["Mira"], "【PRE-ORDER】Nimbus Studio 1:6 Mira #{phrase}")).to eq([ phrase ])
        expect(against(saga["Mira", phrase], "【PRE-ORDER】Nimbus Studio 1:6 Mira")).to eq([ "shop: #{phrase}" ])
        expect(against(saga["Mira", phrase], "【PRE-ORDER】Nimbus Studio 1:6 Mira #{phrase}")).to eq([])
      end
    end

    %w[V2 v3 Ver2 Version2 R2 MK2 Gen3 Type2 DLC1 SS3 SSJ2 R18].each do |word|
      it "says that “#{word}” stands in one title only" do
        expect(against(saga["Mira"], "【PRE-ORDER】Nimbus Studio 1:6 Mira #{word}")).to eq([ word ])
        expect(against(saga["Mira #{word}"], "【PRE-ORDER】Nimbus Studio 1:6 Mira")).to eq([ "shop: #{word}" ])
        expect(against(saga["Mira #{word}"], "【PRE-ORDER】Nimbus Studio 1:6 Mira #{word}")).to eq([])
      end
    end

    # What joins a second figure on one side only.
    [ "x Tavi", "× Tavi", "ft Tavi", "ft. Tavi", "feat. Tavi", "featuring Tavi", "with Tavi", "vs Tavi", "- Tavi", "– Tavi", "/ Tavi" ].each do |beside|
      it "says that one title only names a second figure: “Mira #{beside}”" do
        expect(against(saga["Mira"], "【PRE-ORDER】Nimbus Studio Mira #{beside}")).to eq([ "figures: card" ])
        expect(against(saga["Mira #{beside}"], "【PRE-ORDER】Nimbus Studio Mira")).to eq([ "figures: shop" ])
        expect(against(saga["Mira #{beside}"], "【PRE-ORDER】Nimbus Studio Mira & Tavi")).to eq([])
      end
    end

    [
      [ "a letter beside type", saga["Mira"], "【PRE-ORDER】Nimbus Studio Mira Type E", [ "Type E" ] ],
      [ "another letter beside type", saga["Mira Type E"], "【PRE-ORDER】Nimbus Studio Mira Type F", [ "Type F", "shop: Type E" ] ],
      [ "type beside any other word", saga["Mira"], "【PRE-ORDER】Nimbus Studio Harbour Type Mira", [] ],
      [ "two words for one", saga["Mira cast off"], "【PRE-ORDER】Nimbus Studio Mira castoff", [] ],
      [ "a genitive is no S version", saga["Mira"], "【PRE-ORDER】Nimbus Studio Mira's Harbour", [] ],
      [ "a number in Roman letters after the filler", saga["Mira"], "【PRE-ORDER】Nimbus Studio Mira Statue V", [ "V" ] ],
      [ "a figure whose whole name is such a letter", saga["X"], "【PRE-ORDER】Nimbus Studio X", [] ],
      [ "such a letter between the shop's bars", saga["Mira", "X | 1:6"], "【PRE-ORDER】Nimbus Studio Mira", [ "shop: X" ] ],
      [ "a number in Roman letters at the end", saga["Mira"], "【PRE-ORDER】Nimbus Studio Mira X with LED", [ "X" ] ],
      [ "one beside version", saga["Mira VI version"], "【PRE-ORDER】Nimbus Studio Version VII Mira", [ "Version VII", "shop: VI version" ] ],
      [ "one that ends a part of the shop's title", saga["Mira", "Harbour IX | 1:6"], "【PRE-ORDER】Nimbus Studio Mira", [ "shop: IX" ] ],
      [ "one that a word of the figure follows", saga["Mira"], "【PRE-ORDER】Nimbus Studio V Mira", [] ],
      [ "an x that joins two studios", saga["Mira"], "【PRE-ORDER】Nimbus Studio X Vale Studio Mira", [] ],
      [ "a dash before the figure", saga["Mira"], "【PRE-ORDER】Nimbus Studio - Mira", [] ],
      [ "a franchise with an x in it", "Lantern x Lantern - Mira | by Nimbus Studio", "【PRE-ORDER】Nimbus Studio Lantern x Lantern Mira", [] ],
      [ "a word in another script", saga["Mira"], "【PRE-ORDER】Nimbus Studio Mira 豪华版", %w[script] ],
      [ "a word in another script in the card's tag", saga["Mira"], "【PRE-ORDER 豪华版】Nimbus Studio Mira", %w[script] ],
      [ "a word in another script in the shop's title", saga["Mira 豪华版"], "【PRE-ORDER】Nimbus Studio Mira", %w[script] ],
      [ "the same word in another script", saga["Mira 豪华版"], "【PRE-ORDER】Nimbus Studio Mira 豪华版", [] ],
      [ "a number", saga["Mira"], "【PRE-ORDER】Nimbus Studio Mira 2.0", [ "2.0" ] ],
      [ "a number in the shop's title", saga["Mira 2.0"], "【PRE-ORDER】Nimbus Studio Mira", [ "shop: 2.0" ] ],
      [ "the same number", saga["Mira 2.0"], "【PRE-ORDER】Nimbus Studio Mira 2.0", [] ],
      [ "a season", saga["Mira"], "【PRE-ORDER】Nimbus Studio Mira Season 3", [ "3" ] ],
      [ "an edition with its word", saga["Mira"], "【PRE-ORDER】Nimbus Studio Mira EX Version", [ "EX Version" ] ],
      [ "the same edition written out", saga["Mira Deluxe"], "【PRE-ORDER】Nimbus Studio Mira DX version", [] ],
      [ "another edition", saga["Mira Deluxe"], "【PRE-ORDER】Nimbus Studio Mira EX", [ "EX", "shop: Deluxe" ] ],
      [ "standard and regular", saga["Mira Standard"], "【PRE-ORDER】Nimbus Studio Mira Regular version", [] ],
      [ "a version by any other word", saga["Mira"], "【PRE-ORDER】Nimbus Studio Mira Beach Version", [ "Version" ] ],
      [ "Edition by itself", saga["Mira"], "【PRE-ORDER】Nimbus Studio Mira Harbour Edition", [ "Edition" ] ],
      [ "ver. by itself, on both", saga["Mira Beach Ver."], "【PRE-ORDER】Nimbus Studio Mira Beach version", [] ],
      [ "a letter that is no version", saga["Mira"], "【PRE-ORDER】Nimbus Studio Mira D Vale", [] ],
      [ "an edition in the card's tag", saga["Mira"], "【EX】Nimbus Studio Mira", [ "EX" ] ],
      [ "a theme", saga["Mira"], "【PRE-ORDER】Nimbus Studio Harbour Mira", [] ],
      [ "a theme in the shop's title", saga["Mira", "Harbour"], "【PRE-ORDER】Nimbus Studio Mira", [] ],
      [ "with LED and Licensed", saga["Mira"], "【PRE-ORDER】Nimbus Studio Mira with LED Licensed", [] ],
      [ "a word of the studio", "Made-up Saga - Mira | by Black Nimbus Studio", "【PRE-ORDER】Black Nimbus Studio Mira", [] ],
      [ "a word of the franchise the shop's title names", "Red Harbour 3 - Mira | by Nimbus Studio", "【PRE-ORDER】Nimbus Studio Red Harbour 3 Mira", [] ],
      [ "another scale", saga["Mira", "1:4 Resin Statue"], "【PRE-ORDER】Nimbus Studio 1:6 Mira", %w[scales] ],
      [ "a scale among the card's two", saga["Mira", "1:4 Resin Statue"], "【PRE-ORDER】Nimbus Studio 1:6/1:4 Mira", [] ],
      [ "one of the shop's two scales", saga["Mira", "1:4/1:6 Resin Statue"], "【PRE-ORDER】Nimbus Studio 1:6 Mira", %w[scales] ],
      [ "a scale on the card only", saga["Mira"], "【PRE-ORDER】Nimbus Studio 1:6 Mira", [] ],
      [ "a scale in the shop's title only", saga["Mira", "1:4 Resin Statue"], "【PRE-ORDER】Nimbus Studio Mira", [] ],
      [ "another material", saga["Mira"], "【PRE-ORDER】Nimbus Studio Mira PVC", %w[material] ],
      [ "the same material", saga["Mira", "PVC Statue"], "【PRE-ORDER】Nimbus Studio Mira PVC", [] ],
      [ "a second figure", saga["Mira"], "【PRE-ORDER】Nimbus Studio Mira & Tavi", [ "figures: card" ] ],
      [ "a second figure in the shop's title", saga["Mira & Tavi"], "【PRE-ORDER】Nimbus Studio Mira", [ "figures: shop" ] ],
      [ "two figures in both", saga["Mira & Tavi"], "【PRE-ORDER】Nimbus Studio Mira and Tavi", [] ]
    ].each do |what, title, card, expected|
      it "#{what}: #{expected.presence&.join(', ') || 'nothing'}" do
        expect(against(title, card)).to eq(expected)
      end
    end

    it "reads a studio written another way than the shop's as the words before its “Studio”" do
      expect(against("Made-up Saga - Mira | by Black Vale", "【PRE-ORDER】Red Vale Studio Mira", vendor: "Black Vale")).to eq([])
    end

    it "keeps what joins two figures apart from what joins two names, whichever is asked first" do
      reading = described_class.read("【PRE-ORDER】Nimbus Studio Mira feat Tavi")

      expect(described_class.send(:joins, reading, described_class::BESIDE)).not_to be_empty
      expect(described_class.send(:joins, reading)).to be_empty
    end

    it "takes a collaboration's sign for no second figure" do
      expect(against("Made-up Saga - Mira | by Nimbus × Vale Studio", "【PRE-ORDER】Nimbus × Vale Studio Mira", vendor: "Nimbus × Vale Studio")).to eq([])
    end
  end

  # Whether two titles may name one figure, where a picture is on both sides (#165): a picture may show several.
  describe ".same_name?" do
    [
      [ "the whole name", "Tavi Orn", "Tavi Orn", true ],
      [ "the whole name and a theme", "Mira", "Harbour Mira", true ],
      [ "the whole name and a family name", "Mira", "Mira Vale", true ],
      [ "less, and nothing else", "Captain Mira Vale", "Mira", true ],
      [ "a part of the name written apart", "Orrin TaviVale", "Tavi Vale", true ],
      [ "less, beside the listing's words", "Mira Vale", "Mira statue with LED Licensed Resin", true ],
      [ "less, beside the franchise", "Mira Vale", "Made-up Saga Mira", true ],
      [ "less, beside a theme both name", "Mira Vale | Harbour", "Harbour Mira", true ],
      [ "a name with long vowels", "Toushiro Vale", "Harbour Toshirou Vale", true ],
      [ "two figures joined another way", "Mira vs Tavi", "Mira & Tavi Harbour", true ],
      [ "another figure with the same rank", "Captain Mira", "Captain Tavi", false ],
      [ "another figure of the same crew", "Straw Lantern Mira", "Straw Lantern Tavi", false ],
      [ "another figure of the family", "Mira Vale", "Tavi Vale", false ],
      [ "less, and a theme", "Mira Vale", "Harbour Mira", false ],
      [ "a name written with another letter", "Orrin Vale", "Orin Vale", false ]
    ].each do |what, name, shown, expected|
      it "#{what}: #{expected}" do
        subject = subject_of("Made-up Saga - #{name} | 1:6 Resin Statue | by Nimbus Studio", "Nimbus Studio")
        expect(described_class.same_name?(described_class.read("【PRE-ORDER】Nimbus Studio 1:6 #{shown}"), subject, repeats: true)).to be(expected)
      end
    end

    it "takes the franchise for a word of its own where it may be a figure's name, and never the studio for a name" do
      subject = subject_of("Tavi - Mira Vale | by Nimbus Studio", "Nimbus Studio")
      card = described_class.read("【PRE-ORDER】Nimbus Studio Tavi Vale")
      expect([ true, false ].map { |repeats| described_class.same_name?(card, subject, repeats: repeats) }).to eq([ true, false ])

      studio = subject_of("Made-up Saga - Mira Vale | by Vale Studio", "Vale Studio")
      expect(described_class.same_name?(described_class.read("【PRE-ORDER】Vale Studio Mira Harbour"), studio)).to be(false)
    end
  end

  describe ".subject" do
    it "reads the studio's key, the name and the scales of a title that has the form" do
      subject = subject_of("Made-up Saga - Tavi Orn 2.0 | 1:4/1:6 Resin Statues | by Ling Vale Studio", "Ling Vale Studio")

      expect(subject).to have_attributes(problem: nil, key: "lingvale", name: "Tavi Orn 2.0", words: %w[tavi orn], letters: "taviorn20", scales: %w[1:4 1:6], parts: [], franchise: "Made-up Saga",
                                         before: %w[made up saga], studios: [ %w[ling vale] ])
      expect(subject.keys).to eq(%w[lingvale lingvalestudio])
    end

    it "takes a title without a franchise by its whole first part" do
      expect(subject_of("Mira | by Nimbus Studio")).to have_attributes(problem: nil, name: "Mira", franchise: nil, before: [])
    end

    it "has no form where the title's last part names no studio, or the name has no Latin letter or digit" do
      [ "Made-up Saga - Mira | 1:6 Resin Statue", "Made-up Saga - Mira", "胡桃 | by Nimbus Studio" ].each do |title|
        expect(subject_of(title)).to have_attributes(problem: :title_form, key: nil), title
      end
    end

    it "reads the vendor in the title's last part after \"by\", \"von\", \"vom\" or nothing, by its key, and nothing else there" do
      [ "by Nimbus Studio", "von Nimbus Studio", "vom Nimbus Studio", "Nimbus Studio", "NIMBUS", "Vom NIMBUS-STUDIO" ].each do |last|
        expect(subject_of("Made-up Saga - Mira | Beach | #{last}")).to have_attributes(problem: nil, key: "nimbus", studio: "Nimbus Studio", parts: %w[beach], scales: []), last
      end
      [ "Limited", "Nimbus Studio Limited", "vom Vale Studio", "vomNimbus Studio", "for Nimbus Studio" ].each do |last|
        expect(subject_of("Made-up Saga - Mira | #{last}")).to have_attributes(problem: :title_form, key: nil, studio: nil), last
      end
      expect(subject_of("Nimbus Studio")).to have_attributes(problem: :title_form)
      expect(subject_of("Made-up Saga - Mira | ", "")).to have_attributes(problem: :title_form)
      expect(subject_of("Made-up Saga - Mira | 工作室", "工作室")).to have_attributes(problem: :title_form)
    end

    it "does not pick a studio where the vendor and the title's studio differ, or the product has no vendor" do
      title = "Made-up Saga - Mira | by Nimbus Studio"

      expect(subject_of(title, "Our Own Shop")).to have_attributes(problem: :studio_differs, key: nil, keys: %w[ourownshop nimbus nimbusstudio])
      expect(subject_of(title, "")).to have_attributes(problem: :studio_differs, keys: %w[nimbus nimbusstudio])
      expect(subject_of(title, "Nimbus Studios")).to have_attributes(problem: nil, key: "nimbus")
      expect(subject_of(title, "NIMBUS-STUDIO")).to have_attributes(problem: nil, key: "nimbus")
      expect(subject_of(title, "Nimbvs Studio")).to have_attributes(problem: :studio_differs)
      expect(subject_of("Made-up Saga - Mira | by 工作室", "工作室")).to have_attributes(problem: :studio_differs, key: nil)
    end

    it "is of the studio the caller names where the two differ, and shows the cards of both as before" do
      title = "Made-up Saga - Mira | 1:6 Resin Statue | by Nimbus Studio"
      named = described_class.subject(title: title, vendor: "Our Own Shop", studio: "Nimbus Studio")

      expect(named).to have_attributes(problem: nil, studio: "Nimbus Studio", key: "nimbus", vendor: "Our Own Shop", keys: subject_of(title, "Our Own Shop").keys)
      expect(described_class.fits?(described_class.read("【PRE-ORDER】Nimbus Studio 1:6 Mira"), named)).to be(true)
      expect(described_class.fits?(described_class.read("【PRE-ORDER】Our Own Shop 1:6 Mira"), named)).to be(false)
      expect(described_class.subject(title: "Made-up Saga - Mira", vendor: "Our Own Shop", studio: "Our Own Shop")).to have_attributes(problem: :title_form, key: nil)
    end

    it "reads what the title's last part and the vendor say beside the studio it is compared as, and finds no more cards by it" do
      parts = ->(last, vendor, studio = "Nimbus Studio") { described_class.subject(title: "Made-up Saga - Mira | #{last}", vendor: vendor, studio: studio).then { |found| [ found.parts, found.materials, found.tokens ] } }

      expect(parts.("by Nimbus Studio (EX Version)", "Nimbus Studio")).to eq([ %w[ex], [], %w[mira] ])
      expect(parts.("by Nimbus Studio 1:6 PVC 2.0 with LED", "Nimbus Studio")).to eq([ %w[2 0], %w[pvc], %w[mira] ])
      expect(parts.("Beach | by Nimbus Studio Beach", "Nimbus Studio")).to eq([ %w[beach], [], %w[mira beach] ])
      expect(parts.("by Nimbus Studio", "Vale × Nimbus Studio EX")).to eq([ %w[vale x ex], [], %w[mira] ])
      expect(parts.("by Nimbus Studio × Vale EX", "Nimbus × Vale", "Nimbus × Vale")).to eq([ %w[ex], [], %w[mira] ])
      expect(parts.("by Nimbus Studio", "Our Own Shop")).to eq([ [], [], %w[mira] ])
    end

    it "gives a collaboration the key of each of its studios as well, for the cards a person is shown" do
      expect(subject_of("Made-up Saga - Mira | by Nimbus × Vale Studio", "Nimbus × Vale Studio").keys).to eq(%w[nimbusxvale nimbus vale nimbusxvalestudio])
    end
  end

  describe ".fits? where the franchise of the shop's title may stand on the card" do
    def fits(card, title, **options) = described_class.fits?(described_class.read(card), subject_of(title), **options)

    # [ what, the shop's title without its studio, the card without its studio, whether it fits ]
    [
      [ "the franchise before the name", "Hollow Kingdoms - Mira", "Hollow Kingdoms Mira", true ],
      [ "the franchise after the name", "Hollow Kingdoms - Mira", "Mira Hollow Kingdoms", true ],
      [ "the franchise as one word", "Hollow:Kingdoms - Mira", "HollowKingdoms Mira", true ],
      [ "single letters of the franchise", "D.Vale-saga - Mira", "D.Vale-saga Mira", true ],
      [ "beside two scales", "Hollow Kingdoms - Mira", "1:6/1:4 Hollow Kingdoms Mira", true ],
      [ "another figure of the franchise", "Hollow Kingdoms - Mira", "Hollow Kingdoms Tavi", false ],
      [ "a second figure", "Hollow Kingdoms - Mira", "Hollow Kingdoms Mira Tavi", false ],
      [ "a theme", "Hollow Kingdoms - Mira", "Hollow Kingdoms Beach Mira", false ],
      [ "another number", "Hollow Kingdoms - Mira", "Hollow Kingdoms Mira 2.0", false ],
      [ "a part of the franchise", "Hollow Kingdoms - Mira", "Hollow Mira", false ],
      [ "the franchise's words apart", "Hollow Kingdoms - Mira", "Hollow Mira Kingdoms", false ],
      [ "the franchise twice", "Hollow Kingdoms - Mira", "Hollow Kingdoms Hollow Kingdoms Mira", false ],
      [ "the franchise alone", "Hollow Kingdoms - Mira", "Hollow Kingdoms", false ],
      [ "a word of the franchise that is a word of the name", "Mira - Mira Vale", "Mira Mira Vale", false ],
      [ "a card that joins two", "Tavi - Mira", "Tavi & Mira", false ],
      [ "a card that joins two with a word", "Tavi - Mira", "Tavi with Mira", false ],
      [ "a card that joins two with a slash", "Tavi - Mira", "Tavi/Mira", false ],
      [ "a card that joins two with a comma", "Tavi - Mira", "Tavi, Mira", false ],
      [ "the franchise joined to what stands before it", "Hollow Kingdoms - Mira", "Mira & Hollow Kingdoms", false ],
      [ "the franchise joined by a word to what stands before it", "Hollow Kingdoms - Mira", "Mira and Hollow Kingdoms", false ],
      [ "the franchise joined across a glue word after it", "Tavi - Mira", "Tavi the & Mira", false ],
      [ "the franchise joined across a glue word", "Tavi - Mira", "Mira & the Tavi", false ],
      [ "the franchise joined to the studio", "Hollow Kingdoms - Mira", "+ Hollow Kingdoms Mira", false ],
      [ "a joining word inside the franchise", "Light and Shade - Mira", "Light and Shade Mira", true ],
      [ "a joining sign inside the franchise", "Light & Shade - Mira", "Light & Shade Mira", true ],
      [ "a joining word inside the franchise and a sign after it", "Light and Shade - Mira", "Light and Shade & Mira", false ],
      [ "a joining sign inside the name", "Hollow Kingdoms - Mira & Tavi", "Hollow Kingdoms Mira & Tavi", true ],
      [ "a second figure joined to the name", "Hollow Kingdoms - Mira", "Hollow Kingdoms Mira & Tavi", false ],
      [ "what the card says of the listing", "Hollow Kingdoms - Mira", "Hollow Kingdoms Mira with LED Licensed", true ]
    ].each do |what, title, card, expected|
      it "#{what}: #{expected ? 'fits' : 'does not fit'}, and never without the caller's word" do
        expect(fits("【PRE-ORDER】Nimbus Studio #{card}", "#{title} | by Nimbus Studio", repeats: true)).to be(expected)
        expect(fits("【PRE-ORDER】Nimbus Studio #{card}", "#{title} | by Nimbus Studio")).to be(false)
      end
    end
  end

  it "fits a card whose studio is a collaboration and that repeats the franchise: the sign is the studio's" do
    subject = subject_of("Made-up Saga - Mira | by Nimbus × Zephyr Studio", "Nimbus × Zephyr Studio")
    fits = ->(card) { described_class.fits?(described_class.read(card), subject, repeats: true) }

    expect(fits.("【PRE-ORDER】Nimbus × Zephyr Studio Made-up Saga Mira")).to be(true)
    expect(fits.("【PRE-ORDER】Nimbus × Zephyr Studio Made-up Saga × Mira")).to be(false)
  end

  describe ".doubt" do
    # What keeps a product from "no longer listed" though no card of its studio is near.
    def doubt(card, title: "Made-up Saga - Mirabel | by Nimbus Studio", vendor: "Nimbus Studio", **options) = described_class.doubt(described_class.read(card), subject_of(title, vendor), **options)

    [
      [ "another figure of the studio", "Nimbus Studio 1:6 Tavi", nil ],
      [ "a name with one letter more", "Nimbus Studio 1:6 Mirabell", :name_alike ],
      [ "a name with one letter less", "Nimbus Studio 1:6 Mirabl", :name_alike ],
      [ "a name with another letter", "Nimbus Studio 1:6 Mirobel", :name_alike ],
      [ "a name with two letters changed round", "Nimbus Studio 1:6 Miarbel", :name_alike ],
      [ "a name with two other letters", "Nimbus Studio 1:6 Morobel", nil ],
      [ "a name with two letters more", "Nimbus Studio 1:6 Mirobella", nil ],
      [ "a name with one letter more beside another one", "Nimbus Studio 1:6 Miroybel", nil ],
      [ "the name under another studio", "Other Works 1:6 Mirabel", nil ],
      [ "the studio behind another word", "Licensed Nimbus Studio 1:6 Mirabel", :studio_alike ],
      [ "the studio at the end", "1:6 Mirabel by Nimbus Studio", :studio_alike ],
      [ "the studio behind its partner", "Vale × Nimbus Studio 1:6 Mirabel", :studio_alike ],
      [ "a studio whose later word is the first of ours", "Black Nimbus Studio 1:6 Mirabel", :studio_alike ],
      [ "a studio that is ours in one letter", "Nimbvs Studio 1:6 Mirabel", :studio_alike ],
      [ "a studio that is ours written as one word with more", "NimbusArt Studio 1:6 Mirabel", :studio_alike ],
      [ "a studio spelled alike, and another figure", "Nimbvs Studio 1:6 Tavi", nil ],
      [ "a studio spelled alike, and a name only spelled alike", "Nimbvs Studio 1:6 Mirobel", nil ],
      [ "a name in other letters", "Nimbus Studio 1:6 米拉", :unnamed_card ],
      [ "a name in other letters beside words that say nothing", "Nimbus Studio 1:6 米拉 with LED", :unnamed_card ],
      [ "no name at all", "Nimbus Studio 1:6", :unnamed_card ],
      [ "a number for a name", "Nimbus Studio 1:6 002", :unnamed_card ],
      [ "no title", nil, nil ],
      [ "neither a studio nor a figure in Latin letters", "【PRE-ORDER】米拉", nil ],
      [ "a name that is written with a short vowel", "Nimbus Studio 1:6 Toshiro", nil ],
      [ "another studio's figure in other letters", "Other Works 1:6 米拉", nil ],
      [ "what the title has before the name", "Nimbus Studio 1:6 Made-up Saga", :title_order ],
      [ "a part of what the title has before the name", "Nimbus Studio 1:6 Saga", :franchise_card ],
      [ "the franchise as one word", "Nimbus Studio 1:6 MadeupSaga", :franchise_card ],
      [ "a part of the franchise beside what a card says of the listing", "Nimbus Studio 1:6 Saga PVC with LED Licensed", :franchise_card ],
      [ "nothing but what a card says of the listing", "Nimbus Studio 1:6 with LED Licensed", nil ],
      [ "a part of the franchise and another word", "Nimbus Studio 1:6 Saga Tavi", nil ],
      [ "a part of the franchise under another studio", "Other Works 1:6 Saga", nil ],
      [ "a part of the franchise beside other letters", "Nimbus Studio 1:6 Saga 米拉", :unnamed_card ],
      [ "other letters in a tag before the studio", "【预定】Nimbus Studio 1:6 Tavi", :unnamed_card ],
      [ "other letters beside a word in a tag before the studio", "【Early 预定】Nimbus Studio 1:6 Tavi", :unnamed_card ],
      [ "a name spelled alike behind a tag that is no state the code knows", "【Early Bird】Nimbus Studio 1:6 Mirabell", :name_alike ]
    ].each do |what, card, expected|
      it("#{what}: #{expected || 'none'}") { expect(doubt(card)).to eq(expected) }
    end

    # [ the name in the shop's title, the name on the card, the doubt ]
    [
      [ "Toshiro", "Toushirou", :name_alike ], [ "Toushirou", "Toshiro", :name_alike ], [ "Toushiro", "Toshirou", :name_alike ], [ "Jotaro Kujo", "Joutarou Kuujou", :name_alike ],
      [ "Joutarou Kuujou", "Jotaro", :name_alike ], [ "Toshiro", "HitsugayaToushirou", :name_alike ], [ "HitsugayaToushirou", "Toshiro", :name_alike ], [ "Yuu", "Yu", :name_alike ],
      [ "Kooji", "Koji", :name_alike ], [ "Toojooro", "Tojoro", :name_alike ], [ "Toushirou", "Tavi", nil ], [ "Joutarou", "Jutaru", nil ], [ "Yuu Tavi", "Yo", nil ]
    ].each do |name, card, expected|
      it "compares names with their long vowels short: #{name} and #{card}: #{expected || 'none'}" do
        expect(doubt("Nimbus Studio 1:6 #{card}", title: "Made-up Saga - #{name} | by Nimbus Studio")).to eq(expected)
        expect(relation("Made-up Saga - #{name} | by Nimbus Studio", "Nimbus Studio", "Nimbus Studio 1:6 #{card}")).to eq(:studio)
      end
    end

    it "takes a card with what stands before the name for one of the series alone where the caller knows that as a franchise, and for nothing where the title has nothing there" do
      expect(doubt("Nimbus Studio 1:6 Made-up Saga", franchise: true)).to eq(:franchise_card)
      expect(doubt("Nimbus Studio 1:6 Tavi", title: "Mirabel | by Nimbus Studio")).to be_nil
    end

    it "takes two studios for alike where the first word of one is a word of the other, or one begins with the other, and not for a word further back" do
      expect(doubt("Nimbus Studio Mirabel", vendor: "Black Nimbus Studio", title: "Saga - Mirabel | by Black Nimbus Studio")).to eq(:studio_alike)
      expect(doubt("Nimbus Studio Mirabel", vendor: "NimbusArt Studio", title: "Saga - Mirabel | by NimbusArt Studio")).to eq(:studio_alike)
      expect(doubt("Vale Art Studio Mirabel", vendor: "Nimbus Art Studio", title: "Saga - Mirabel | by Nimbus Art Studio")).to be_nil
      expect(doubt("AB Studio Mirabel", vendor: "ABC Studio", title: "Saga - Mirabel | by ABC Studio")).to be_nil
      expect(doubt("ABC Studio Mirabel", vendor: "AB Studio", title: "Saga - Mirabel | by AB Studio")).to be_nil
    end

    it "takes two words with other digits for two" do
      expect(described_class.one_letter?("unit18", "unit19")).to be(false)
      expect(described_class.one_letter?("unit18", "unt18")).to be(true)
      expect(described_class.one_letter?("abc", "abd")).to be(false)
      expect(described_class.one_letter?("abcd", "abce")).to be(true)
    end

    it "uses what the caller read of the card beyond its studio" do
      reading = described_class.read("Nimbus Studio 1:6 Tavi")

      expect(described_class.doubt(reading, subject_of(mira), described_class.beyond(described_class.read("Nimbus Studio"), %w[nimbus]))).to eq(:unnamed_card)
    end
  end

  describe ".subject of a vendor a person said to be another studio" do
    # [ the title's last part, the vendor, the studio it is at the supplier => what the title says beside it ]
    {
      [ "by Nimbuz Studio", "Nimbuz Studio", "Nimbus Studio" ] => [], [ "by Nimbus Collectibles", "Nimbus Collectibles", "Nimbus Studio" ] => [],
      [ "by Nimbus × Vale Studio", "Nimbus × Vale Studio", "Nimbus Studio" ] => [], [ "Nimbuz Studio", "Nimbuz Studio", "Nimbus Studio" ] => [],
      [ "by Nimbus Studio", "Nimbuz Studio", "Nimbus Studio" ] => [],
      [ "by Nimbuz Studio (EX Version)", "Nimbuz Studio", "Nimbus Studio" ] => %w[ex], [ "by Nimbus Studio (EX Version)", "Nimbuz Studio", "Nimbus Studio" ] => %w[ex],
      [ "by Nimbus Studio 2.0", "Nimbuz Studio", "Nimbus Studio" ] => %w[2 0], [ "by Nimbus EX", "Nimbus EX", "Nimbus Studio" ] => %w[ex], [ "by Nimbus Studio", "Nimbuz EX", "Nimbus Studio" ] => %w[ex], [ "by Nimbuz Bust Studio", "Nimbuz Bust Studio", "Nimbus Studio" ] => %w[bust],
      [ "by Bust Work", "Bust Work", "Bust Works" ] => [], [ "by Nimbuz Studio with LED", "Nimbuz Studio", "Nimbus Studio" ] => []
    }.each do |(last, vendor, known_as), beside|
      it "compares “… | #{last}” of the vendor “#{vendor}” as #{known_as}, with #{beside.inspect} beside it" do
        # As the comparison asks for it where the last part says more than either name (OlderProducts::Classes).
        subject = described_class.subject(title: "Made-up Saga - Mira | #{last}", vendor: vendor, known_as: known_as, studio: known_as)

        expect(subject).to have_attributes(studio: known_as, key: Imports::Names.studio_key(known_as), parts: beside, problem: nil)
        expect(subject.keys).to include(Imports::Names.studio_key(vendor), Imports::Names.studio_key(known_as))
        expect(described_class.fits?(described_class.read("【PRE-ORDER】#{known_as} Mira"), subject)).to be(beside.empty?)
      end
    end

    it "is compared as nothing where the title names a third studio or none, until the caller says which it is" do
      title = "Made-up Saga - Mira | by Vale Studio EX"
      expect(described_class.subject(title: title, vendor: "Nimbuz", known_as: "Nimbus Studio")).to have_attributes(studio: nil, problem: :studio_differs)
      expect(described_class.subject(title: title, vendor: "Nimbuz", known_as: "Nimbus Studio", studio: "Nimbus Studio")).to have_attributes(studio: "Nimbus Studio", parts: %w[ex])
      expect(described_class.subject(title: title, vendor: "Nimbuz EX", known_as: "Nimbus Studio", studio: "Vale Studio")).to have_attributes(studio: "Vale Studio", parts: %w[ex])
      expect(described_class.subject(title: "Made-up Saga - Mira | Limited", vendor: "Nimbuz", known_as: "Nimbus Studio")).to have_attributes(studio: nil, problem: :title_form)
    end
  end

  describe ".studio_name" do
    {
      "【PRE-ORDER】Nimbus Studio 1:6 Mira" => "Nimbus Studio", "【PRE-ORDER】Nimbus 1:6 Mira" => "Nimbus", "[Sold out] Ling Vale STUDIOS Tavi" => "Ling Vale STUDIOS", "Nimbus Studio 1/6 Mira" => "Nimbus Studio",
      "【Early Bird】Nimbus × Vale Studio 1:4 Mira" => "Nimbus × Vale Studio", "Nimbus Works 1:6 Mira of Studio Vale" => "Nimbus Works", "【Ling Vale Studio】Tavi" => nil,
      "【PRE-ORDER】Bell Toys Mira" => "Bell Toys", "【PRE-ORDER】Nimbustudio 1:6 Mira" => "Nimbustudio",
      "【PRE-ORDER】Nimbus Mira" => nil, "【PRE-ORDER】1:6 Mira" => nil, "【PRE-ORDER】米拉 Studio 1:6" => nil, "" => nil, nil => nil
    }.each do |title, name|
      it("reads #{name.inspect} in #{title.inspect}") { expect(described_class.studio_name(title)).to eq(name) }
    end
  end

  describe ".read" do
    it "reads a card's words without the listing's state and the scales, and what its first words spell without the words of a studio's name" do
      reading = described_class.read("【PRE-ORDER】Ling Vale Studio 1:6/1:4 Tavi Orn")

      expect(reading).to have_attributes(words: %w[ling vale studio tavi orn], scales: %w[1:6 1:4], prefixes: %w[ling lingvale lingvaletavi lingvaletaviorn],
                                         studio: %w[ling vale], openings: %w[lingvale], letters: "lingvalestudiotaviorn", foreign: false)
      expect(described_class.read("Ling Vale Tavi")).to have_attributes(studio: %w[ling vale tavi], openings: %w[ling lingvale lingvaletavi])
      expect([ described_class.read("Nimbus 米拉").foreign, described_class.read("Nimbus × Müra 1:6").foreign ]).to eq([ true, false ])
    end

    it "takes the tag a card begins with out as a whole, and keeps the words of one that is no state the code knows apart" do
      state, tag = [ "【PRE-ORDER】", "【Early Bird】" ].map { |first| described_class.read("#{first}Ling Vale Studio 1:6 Tavi 【Blue】") }

      expect(state).to have_attributes(tag: [], words: %w[ling vale studio tavi blue], scales: %w[1:6], studio: %w[ling vale])
      expect(tag).to eq(state.with(tag: %w[early bird], state: nil, title: tag.title))
      expect(described_class.read("【Early Bird 1:4】Ling Vale Studio Tavi")).to have_attributes(tag: %w[early bird], scales: %w[1:4], words: %w[ling vale studio tavi])
      expect(described_class.read("【Ling Vale Studio】Tavi")).to have_attributes(tag: [], words: %w[ling vale studio tavi])
      expect(described_class.read("【Early Bird】")).to have_attributes(tag: [], words: %w[early bird])
    end

    it "reads whether the first tag says pre-order or in stock, and nothing where it says anything else or more" do
      state = ->(title) { described_class.read(title).state }

      expect([ "【PRE-ORDER】", "[pre order]", " 【Preorders】 " ].map { |tag| state["#{tag}Nimbus Studio Mira"] }).to all(eq(:pre_order))
      expect([ "【IN-STOCK】", "[In Stock]", "【ＩＮ－ＳＴＯＣＫ】" ].map { |tag| state["#{tag}Nimbus Studio Mira"] }).to all(eq(:in_stock))
      expect([ "", "【Sold out】", "【OUT OF STOCK】", "【PRE-ODRER】", "【IN-STOC】", "【IN-STOCK 1:4】", "【PRE-ORDER / IN-STOCK】", "【EX IN-STOCK】", "【Nimbus Studio】【IN-STOCK】" ].map { |tag| state["#{tag}Nimbus Studio Mira"] }).to all(be_nil)
      expect(state["Nimbus Studio Mira 【IN-STOCK】"]).to be_nil
    end

    it "says whether a studio can be read: not where the title begins with another script, or has no Latin letter or digit" do
      unreadable = ->(title) { described_class.read(title).unreadable }

      expect([ nil, "米拉", "【PRE-ORDER】米拉 1:6", "【PRE-ORDER】米拉 Mira", "【预定】米拉" ].map(&unreadable)).to all(be(true))
      expect([ "【预定】Nimbus Studio 米拉", "Nimbus Studio 1:6 米拉", "[预定] 2B", "Müra" ].map(&unreadable)).to all(be(false))
    end

    it "looks for a studio in the first six words only" do
      reading = described_class.read("One Two Three Four Five Six Seven")

      expect(reading.prefixes.last).to eq("onetwothreefourfivesix")
      expect(described_class.of?(reading, "onetwothreefourfivesixseven")).to be(false)
      expect(described_class.of?(reading, nil)).to be(false)
    end

    it "reads a title without words as nothing" do
      expect(described_class.read(nil)).to have_attributes(words: [], scales: [], prefixes: [])
    end
  end

  describe ".beyond" do
    it "is what the card says beyond its studio, the words of a studio's name and the glue words" do
      rest = described_class.beyond(described_class.read("【PRE-ORDER】Nimbus Studio 1:6 Mira with the LED statue"), %w[nimbus])

      expect(rest).to have_attributes(words: %w[mira led], joined: "miraled", long: %w[mira led], all: %w[studio mira with the led statue])
    end

    it "keeps the studio's word where it comes a second time" do
      expect(described_class.beyond(described_class.read("Nimbus Studio Nimbus Io"), %w[nimbus])).to have_attributes(words: %w[nimbus io], long: %w[nimbus])
    end
  end

  it "remembers what it read of a title, and reads the same from a title read before" do
    first = described_class.read("【PRE-ORDER】Nimbus Studio 1:6 Mira")

    expect(described_class.read("【PRE-ORDER】Nimbus Studio 1:6 Mira")).to equal(first)
    expect(subject_of("Made-up Saga - Mira | by Nimbus Studio")).to equal(subject_of("Made-up Saga - Mira | by Nimbus Studio"))
    expect(subject_of("Made-up Saga - Mira | by Nimbus Studio", "Our Own Shop")).not_to eq(subject_of("Made-up Saga - Mira | by Nimbus Studio"))
  end

  it "forgets everything once it has read more titles than it keeps" do
    stub_const("#{described_class}::KEPT", 2)
    described_class::MEMORY.clear
    first = described_class.read("Nimbus Studio One")
    described_class.read("Nimbus Studio Two")
    described_class.read("Nimbus Studio Three")
    described_class.read("Nimbus Studio Four")

    expect(described_class::MEMORY.size).to be <= 3
    expect(described_class.read("Nimbus Studio One")).to eq(first)
  end
end
