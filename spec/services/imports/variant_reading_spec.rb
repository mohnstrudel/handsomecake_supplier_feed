require "rails_helper"

# What code reads in one option value, against the shop's entries (#73).
RSpec.describe Imports::VariantReading do
  subject(:reading) { described_class.new(values) }

  let(:values) { Imports::ShopValues.new }

  before do
    store_shop_values(
      editions: [ "Regular", "Deluxe", "Exclusive", "Ex", "Naughty", "A", "B", "Combo", "Combo (both)", "Regular A", "With LED" ],
      colours: [ "Pink", "Black", "Red", "Gray", "Grey", "Dark red" ], scales: [ "1:6", "1:4", "POP", "S plus" ]
    )
  end

  def read(text) = reading.call(text)

  describe "an edition" do
    it "is an edition of the shop by its exact name, however it is spaced, punctuated or cased" do
      expect(read("Regular").edition).to eq("Regular")
      expect(read("naughty").edition).to eq("Naughty")
      expect(read("Combo (both)").edition).to eq("Combo (both)")
      expect(read("Regular-A").edition).to eq("Regular A")
      expect(read("with LED").edition).to eq("With LED")
    end

    it "is read without the words around it that say nothing" do
      expect(read("Naughty Version").edition).to eq("Naughty")
      expect(read("Deluxe Edition").edition).to eq("Deluxe")
      expect(read("Version A").edition).to eq("A")
      expect(read("b ver.").edition).to eq("B")
    end

    it "knows the suppliers' other spellings, only for editions the shop has" do
      expect(read("Standard").edition).to eq("Regular")
      expect(read("Normal ver").edition).to eq("Regular")
      expect(read("Standard").color).to be_nil
    end

    # The owner, 2026-12-14: "EX" is always Exclusive; the shop's "Ex" is a mistake.
    it "reads EX as Exclusive, never as the shop's edition Ex" do
      expect(read("EX").edition).to eq("Exclusive")
      expect(read("Ex ver").edition).to eq("Exclusive")
      expect(values.names("edition")).not_to include("Ex")
    end

    # The plan of #73: "DX" is no spelling any more; what it means is read from the listing.
    it "does not read DX, nor a value that merely contains an edition" do
      expect(read("DX").edition).to be_nil
      expect(read("DX: EX A+Reg B").read?).to be(false)
      expect(read("Regular A (red)").read?).to be(false)
      expect(read("Maid").read?).to be(false)
    end
  end

  describe "a colour" do
    it "is a colour of the shop by its exact name, and no edition" do
      expect(read("Pink")).to have_attributes(edition: nil, color: "Pink")
      expect(read("black colour").color).to eq("Black")
      expect(read("Dark Red").color).to eq("Dark red")
      expect(read("Grey").color).to eq("Grey")
    end

    it "is not read from a word that merely contains a colour" do
      expect(read("Red Dragon Armor").read?).to be(false)
      expect(read("A: Red apple").read?).to be(false)
    end
  end

  # The owner, 2026-12-21 (on #96): a supplier's letter before a value is
  # filler; the rest is read as a plain value is, and the letter is noted.
  describe "a value after a supplier's letter" do
    it "reads the rest as an edition, in each form of the label: \"A: …\", \"B. …\", \"C) …\", \"D - …\"" do
      expect(read("A: Regular")).to have_attributes(edition: "Regular", color: nil, letter: "A")
      expect(read("B. Deluxe ver.")).to have_attributes(edition: "Deluxe", letter: "B")
      expect(read("C) EX")).to have_attributes(edition: "Exclusive", letter: "C")
      expect(read("D - with LED")).to have_attributes(edition: "With LED", letter: "D")
      expect(read("a: standard").edition).to eq("Regular")
    end

    it "reads the rest as a colour of the shop by its exact name" do
      expect(read("A: Pink")).to have_attributes(edition: nil, color: "Pink", letter: "A")
      expect(read("B. Dark red").color).to eq("Dark red")
    end

    it "reads nothing where the rest is no entry: the letter stays" do
      expect(read("A: Tokomaki")).to have_attributes(edition: nil, color: nil, letter: "A")
      expect(read("B: Sufolaki").read?).to be(false)
      expect(read("A: Red apple").read?).to be(false)
      expect(read("A: Regular with LED base").read?).to be(false)
      expect(read("A: Collector").read?).to be(false)
    end

    it "takes no single letter after the label for an edition, and no label without a separator" do
      expect(read("A-B").read?).to be(false)
      expect(read("A. B").read?).to be(false)
      expect(read("A Regular").read?).to be(false)
      expect(read("DX: Regular").read?).to be(false)
    end
  end

  it "notes a letter the supplier put before a value" do
    expect(read("A: Red apple").letter).to eq("A")
    expect(read("b. Blue apple").letter).to eq("B")
    expect(read("C) Gold").letter).to eq("C")
    expect(read("Regular A (red)").letter).to be_nil
    expect(read("Black pantyhose").letter).to be_nil
  end

  it "reads nothing without a reading of the shop's entries" do
    ShopReference.delete_all
    blank = described_class.new(Imports::ShopValues.new)

    expect(blank.call("Regular").read?).to be(false)
    expect(blank.call("Pink").read?).to be(false)
  end

  describe ".scale" do
    it "takes a value that is nothing but a scale" do
      expect(described_class.scale("1/6 Scale", values)).to eq([ "1:6", "" ])
      expect(described_class.scale("1:4")).to eq([ "1:4", "" ])
    end

    it "takes the one scale of a value with other words, and leaves the rest to read" do
      expect(described_class.scale("1:4 Deluxe", values)).to eq([ "1:4", "Deluxe" ])
      expect(described_class.scale("1/6 - with LED")).to eq([ "1:6", "with LED" ])
    end

    it "takes no scale from a value that states several" do
      expect(described_class.scale("1:6 or 1:4", values)).to eq([ nil, "1:6 or 1:4" ])
    end

    # The owner, 2026-12-14: POP, S, S plus, S minus are offered; read only by the entry's exact name.
    it "takes a scale of the shop that is not 1:N only by the entry's exact name" do
      expect(described_class.scale("S Plus", values)).to eq([ "S plus", "" ])
      expect(described_class.scale("POP", values)).to eq([ "POP", "" ])
      expect(described_class.scale("POP", nil)).to eq([ nil, "POP" ])
      expect(described_class.scale("Super POP", values)).to eq([ nil, "Super POP" ])
    end
  end

  # #99: what is left of a value code does not read, for the count.
  describe ".word" do
    it "is the value without the supplier's letter and the filler words" do
      expect([ "Anime ver.", "Version Anime", "A: Anime", "B) Anime edition", "Anime (ver.)", "Anime" ].map { |text| described_class.word(text) }).to all(eq("Anime"))
      expect(described_class.word("  Black   pantyhose ")).to eq("Black pantyhose")
      expect(described_class.word("裸足")).to eq("裸足")
    end

    it "keeps a word whole, without what the filler words leave behind" do
      {
        "X-Mas ver." => "X-Mas", "T-Shirt" => "T-Shirt", "K-pop version" => "K-pop", "D.Va" => "D.Va", "D - Silver" => "Silver", "Color: Black" => "Black",
        "Limited-Edition" => "Limited", "Full-color ver." => "Full-color", "Pink colour" => "Pink", "Anime (Deluxe ver.)" => "Anime (Deluxe)"
      }.each { |text, word| expect(described_class.word(text)).to eq(word), text }
    end

    it "is nothing for a letter, a number or no word at all" do
      [ "A", "Version B", "A: B", "2", "Version 2", "ver.", "", nil ].each { |text| expect(described_class.word(text)).to be_nil, text.inspect }
    end
  end
end
