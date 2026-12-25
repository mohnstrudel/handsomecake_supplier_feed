require "rails_helper"

# The title, the first evidence of a successor pair (#68; owner,
# 2026-12-13: "first compare the title, and where there is doubt, the
# photos in a second step"). A pure function: listings as plain values.
RSpec.describe Imports::Successors::Titles do
  def listing(title, studio = nil, character = nil) = Struct.new(:original_title, :studio, :character).new(title, studio, character)

  def compare(old, new, studio: "Singularity Studio", character: "Messmer")
    described_class.call(listing(old), listing(new, studio, character))
  end

  def carries?(old, new, **names) = compare(old, new, **names).carries?

  describe "titles that carry" do
    it "are the owner's two titles" do
      result = compare("(PRE-ORDER) Singularity Studio Messmer", "(IN STOCK) Messmer Singularity")

      expect(result).to be_carries
      expect(result.to_h).to eq("version" => "1", "carries" => true, "left" => { "old" => [], "new" => [] }, "named" => { "old" => true, "new" => true })
    end

    it "are titles with the same words left, a scale written either way among them" do
      expect(carries?("【PRE-ORDER】Singularity Studio Messmer with LED", "【IN-STOCK】Singularity Studio Messmer with LED")).to be(true)
      expect(compare("【PRE-ORDER】Singularity Studio Messmer with LED", "【IN-STOCK】Singularity Studio Messmer with LED").left).to eq("old" => [ "led" ], "new" => [ "led" ])
      expect(carries?("【PRE-ORDER】FWS Studio 1:6 Roxy Migurdia", "【IN STOCK】FWS Studio Migurdia Roxy 1/6 Scale Statue", studio: "FWS Studio", character: "Roxy Migurdia")).to be(true)
    end

    it "lose every marker of the listing's state, in any bracket or none" do
      [
        "【PRE-ORDER】", "(Pre-order)", "[PREORDER]", "pre order", "Pre-Orders", "【IN STOCK】", "(IN-STOCK)", "InStock", "sold out", "SOLD-OUT", "(Out of stock)", "{out-of-stock}"
      ].each do |marker|
        expect(carries?("#{marker} Singularity Studio Messmer", "Singularity Studio Messmer")).to be(true), marker
        expect(carries?("Singularity Studio Messmer", "Messmer Singularity Studio #{marker}")).to be(true), marker
      end
    end

    it "name the studio and the character in any order, with or without the studio's generic words and spaces" do
      expect(carries?("Singularity Studio Messmer", "Messmer Singularity")).to be(true)
      expect(carries?("Ling Yue Studio Hu Tao", "LingYue HuTao", studio: "LingYue", character: "Hu Tao")).to be(true)
      expect(carries?("LingYueStudio Hu Tao", "Ling Yue Studio Hu Tao", studio: "Ling Yue Studio", character: "Hu Tao")).to be(true)
      expect(carries?("LingYue Studio HuTao", "Ling-Yue Toys Hu Tao", studio: "Ling Yue Studio", character: "HuTao")).to be(true)
      expect(carries?("Rocket Toys Uzumaki Naruto", "Naruto Uzumaki Rocket", studio: "Rocket Toys", character: "Uzumaki Naruto")).to be(true)
    end

    it "take each glue word for no difference" do
      described_class::GLUE.each do |word|
        expect(carries?("Singularity Studio Messmer #{word}", "Singularity Studio Messmer")).to be(true), word
      end
    end

    it "take two spellings of one word for one (EQUAL)" do
      expect(carries?("Singularity Studio Messmer DX", "Singularity Studio Messmer Deluxe")).to be(true)
      expect(carries?("Singularity Studio Messmer EX ver", "Singularity Studio Messmer Exclusive Version")).to be(true)
    end
  end

  # A word one title has and the other lacks: a person decides (owner, 2026-12-13).
  describe "doubt" do
    {
      "an edition: Deluxe" => [ "Singularity Studio Messmer Deluxe", "Singularity Studio Messmer" ],
      "a grade: Elite" => [ "Singularity Studio Messmer Elite", "Singularity Studio Messmer" ],
      "EX" => [ "Singularity Studio Messmer EX", "Singularity Studio Messmer" ],
      "Elite against EX" => [ "Singularity Studio Messmer Elite", "Singularity Studio Messmer EX" ],
      "a colour against another" => [ "Singularity Studio Messmer Black", "Singularity Studio Messmer White" ],
      "a colour on one side" => [ "Singularity Studio Messmer Black", "Singularity Studio Messmer" ],
      "a word of the studio's name again" => [ "Singularity Studio Messmer Singularity", "Singularity Studio Messmer" ],
      "Exclusive against Deluxe" => [ "Singularity Studio Messmer Exclusive", "Singularity Studio Messmer DX" ],
      "Limited" => [ "Singularity Studio Messmer Limited Edition", "Singularity Studio Messmer" ],
      "an edition's name" => [ "Singularity Studio Messmer Flame of the Impaler Edition", "Singularity Studio Messmer Edition" ],
      "1/4 against 1/6" => [ "Singularity Studio 1/4 Messmer", "Singularity Studio 1/6 Messmer" ],
      "1:4 against 1/6" => [ "Singularity Studio 1:4 Messmer", "Singularity Studio Messmer 1/6 Scale" ],
      "a scale on one side" => [ "Singularity Studio 1/6 Messmer", "Singularity Studio Messmer" ],
      "2.0" => [ "Singularity Studio Messmer 2.0", "Singularity Studio Messmer" ],
      "V2" => [ "Singularity Studio Messmer V2", "Singularity Studio Messmer" ],
      "Version A" => [ "Singularity Studio Messmer Version A", "Singularity Studio Messmer Version B" ],
      "Version A against nothing" => [ "Singularity Studio Messmer Version A", "Singularity Studio Messmer" ],
      "a theme" => [ "Singularity Studio Messmer Train Conductor", "Singularity Studio Messmer" ],
      "a feature: LED" => [ "Singularity Studio Messmer with LED", "Singularity Studio Messmer" ],
      "a part: bust" => [ "Singularity Studio Messmer Bust", "Singularity Studio Messmer" ],
      "a kind: figure" => [ "Singularity Studio Messmer action figure", "Singularity Studio Messmer" ],
      "a franchise" => [ "Singularity Studio Elden Ring Messmer", "Singularity Studio Messmer" ],
      "a tag in brackets that is no state" => [ "【Licensed】Singularity Studio Messmer", "【IN STOCK】Singularity Studio Messmer" ],
      "a number" => [ "Singularity Studio Messmer 2", "Singularity Studio Messmer 3" ],
      "a number on one side" => [ "Singularity Studio Messmer 2", "Singularity Studio Messmer" ]
    }.each do |what, (old, new)|
      it "is #{what}, on either side" do
        expect(compare(old, new)).to have_attributes(carries?: false, differs?: true)
        expect(compare(new, old)).to have_attributes(carries?: false, differs?: true)
      end
    end

    it "names what is left on each side" do
      result = compare(
        "【IN-STOCK】Rocket Toys 1:6 Naruto Uzumaki Sage Mode action figure with LED Licensed EX ver", "【IN-STOCK】Rocket Toys 1:6 Uzumaki Naruto Licensed",
        studio: "Rocket Toys", character: "Uzumaki Naruto"
      )

      expect(result.to_h).to include(
        "carries" => false,
        "left" => { "old" => %w[1:6 action exclusive figure led licensed mode sage], "new" => %w[1:6 licensed] }, "named" => { "old" => true, "new" => true }
      )
    end

    it "keeps a letter or a word of a name that comes again" do
      expect(compare("DREAM Studio Monkey D. Luffy Ver.D", "DREAM Studio Monkey D. Luffy", studio: "DREAM Studio", character: "Monkey D. Luffy").left)
        .to eq("old" => [ "d" ], "new" => [])
      expect(compare("DREAM Studio Luffy Monkey D. Ver.D", "DREAM Studio Monkey D. Luffy", studio: "DREAM Studio", character: "Monkey D. Luffy")).not_to be_carries
      expect(compare("Dragon Studio Messmer Dragon", "Dragon Studio Messmer", studio: "Dragon Studio")).to have_attributes(carries?: false, differs?: true)
      expect(carries?("DREAM Studio Luffy Monkey D.", "DREAM Studio Monkey D. Luffy", studio: "DREAM Studio", character: "Monkey D. Luffy")).to be(true)
    end

    it "keeps a word only the old listing's own names have" do
      # The old listing's "Product name" was "Messmer Deluxe"; the new listing's is "Messmer".
      old = listing("Singularity Studio Messmer Deluxe", "Singularity Studio", "Messmer Deluxe")
      result = described_class.call(old, listing("Singularity Studio Messmer", "Singularity Studio", "Messmer"))

      expect(result.left).to eq("old" => [ "deluxe" ], "new" => [])
      expect(result).not_to be_carries
    end
  end

  describe "a title that does not name the character" do
    it "never carries, also where the same words are left" do
      result = compare("【PRE-ORDER】Singularity Studio Messmer with LED", "【IN STOCK】Singularity Studio with LED")

      expect(result).to have_attributes(carries?: false, differs?: false, named: { "old" => true, "new" => false })
      expect(compare("DREAM Studio Gear 4 Tankman Luffy", "DREAM Studio Gear 4 Tankman Luffy", studio: "DREAM Studio", character: "Monkey D. Luffy")).not_to be_carries
    end

    it "never carries without Latin letters, in the title or in the name" do
      expect(compare("【予約】メスメル", "【在庫】メスメル")).to have_attributes(carries?: false, named: { "old" => false, "new" => false })
      expect(compare("Singularity Studio Messmer", "Singularity Studio Messmer", character: "メスメル")).not_to be_carries
    end

    it "still differs where a word is left on one side" do
      expect(compare("DREAM Studio Gear 4 Tankman Luffy", "DREAM Studio Gear 5 Luffy", studio: "DREAM Studio", character: "Monkey D. Luffy").to_h)
        .to include("carries" => false, "left" => { "old" => %w[4 gear tankman], "new" => %w[5 gear] }, "named" => { "old" => false, "new" => false })
    end
  end
end
