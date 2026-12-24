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
    [ "a part on the card", mira, "Nimbus Studio", "【PRE-ORDER】Nimbus Studio 1:6 Mira with LED", :near ],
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
    [ "a vendor that is not the title's studio never fits", mira, "Our Own Shop", "【PRE-ORDER】Nimbus Studio 1:6 Mira", :near ]
  ].each do |what, title, vendor, card, expected|
    it "#{what}: #{expected}" do
      expect(relation(title, vendor, card)).to eq(expected)
    end
  end

  describe ".subject" do
    it "reads the studio's key, the name and the scales of a title that has the form" do
      subject = subject_of("Made-up Saga - Tavi Orn 2.0 | 1:4/1:6 Resin Statues | by Ling Vale Studio", "Ling Vale Studio")

      expect(subject).to have_attributes(problem: nil, key: "lingvale", name: "Tavi Orn 2.0", words: %w[tavi orn], letters: "taviorn20", scales: %w[1:4 1:6])
      expect(subject.keys).to eq(%w[lingvale lingvalestudio])
      expect(subject.form?).to be(true)
    end

    it "takes a title without a franchise by its whole first part" do
      expect(subject_of("Mira | by Nimbus Studio")).to have_attributes(problem: nil, name: "Mira")
    end

    it "has no form where the title's last part names no studio, or the name has no Latin letter or digit" do
      [ "Made-up Saga - Mira | 1:6 Resin Statue", "Made-up Saga - Mira", "胡桃 | by Nimbus Studio" ].each do |title|
        expect(subject_of(title)).to have_attributes(problem: :title_form, key: nil), title
      end
    end

    it "does not pick a studio where the vendor and the title's studio differ, or the product has no vendor" do
      title = "Made-up Saga - Mira | by Nimbus Studio"

      expect(subject_of(title, "Our Own Shop")).to have_attributes(problem: :studio_differs, key: nil, keys: %w[ourownshop nimbus nimbusstudio])
      expect(subject_of(title, "")).to have_attributes(problem: :studio_differs, keys: %w[nimbus nimbusstudio])
      expect(subject_of(title, "Nimbus Studios")).to have_attributes(problem: nil, key: "nimbus")
      expect(subject_of(title, "NIMBUS-STUDIO")).to have_attributes(problem: nil, key: "nimbus")
      expect(subject_of(title, "Nimbvs Studio")).to have_attributes(problem: :studio_differs)
    end

    it "gives a collaboration the key of each of its studios as well, for the cards a person is shown" do
      expect(subject_of("Made-up Saga - Mira | by Nimbus × Vale Studio", "Nimbus × Vale Studio").keys).to eq(%w[nimbusxvale nimbus vale nimbusxvalestudio])
    end
  end

  describe ".read" do
    it "reads a card's words without the listing's state and the scales, and what its first words spell without the words of a studio's name" do
      reading = described_class.read("【PRE-ORDER】Ling Vale Studio 1:6/1:4 Tavi Orn")

      expect(reading).to have_attributes(words: %w[ling vale studio tavi orn], scales: %w[1:6 1:4], prefixes: %w[ling lingvale lingvaletavi lingvaletaviorn])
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

      expect(rest).to have_attributes(words: %w[mira led], joined: "miraled", long: %w[mira led])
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
