require "rails_helper"

RSpec.describe Imports::Names do
  describe ".slug" do
    {
      "WeArtDoing Studio" => "weartdoing-studio",
      "Ruri & Hiyoko" => "ruri-hiyoko",
      "Lana's mother & Tangela" => "lanas-mother-tangela",
      "Lana`s mother" => "lanas-mother",
      "Lana’s mother" => "lanas-mother",
      "Pokémon's Lana`s mother" => "pokemons-lanas-mother",
      "  QY  Studio " => "qy-studio",
      "Mikasa Ackermann" => "mikasa-ackermann",
      "Pokémon" => "pokemon",
      "Re:Zero – Starting Life" => "re-zero-starting-life",
      "ＷＱ Studio" => "wq-studio",
      "1:6" => "1-6",
      "呪術廻戦" => "",
      nil => ""
    }.each do |text, slug|
      it "turns #{text.inspect} into #{slug.inspect}" do
        expect(described_class.slug(text)).to eq(slug)
      end
    end

    it "never produces double or outer hyphens" do
      expect(described_class.slug("--A  --  B--")).to eq("a-b")
    end
  end

  it "gives a person's name one key in either order" do
    expect(described_class.person_key("Gojo Satoru")).to eq(described_class.person_key("Satoru Gojo"))
    expect(described_class.person_key("Uzumaki Naruto")).to eq("naruto uzumaki")
    expect(described_class.person_key("Naruto")).not_to eq(described_class.person_key("Naruto Uzumaki"))
  end

  it "gives a studio one key without its generic words, spaces and case, and keeps its digits" do
    expect([ "Ling Yue Studio", "LingYue", "LING-YUE Toys" ].map { |name| described_class.studio_key(name) }.uniq).to eq([ "lingyue" ])
    expect(described_class.studio_key("Studio 7")).not_to eq(described_class.studio_key("Studio 8"))
    expect(described_class.studio_key("Studio")).to eq("studio")
  end

  it "gives a title one key however it is spaced or punctuated" do
    expect([ "Re:Zero", "Re Zero", "ReZero", "re-zero" ].map { |title| described_class.title_key(title) }.uniq).to eq([ "rezero" ])
    expect(described_class.title_key("One Piece")).not_to eq(described_class.title_key("One Punch Man"))
    expect(described_class.title_key("呪術廻戦")).to eq("呪術廻戦")
  end

  it "takes the shop's Gray and Grey for one colour, as a word of its own only" do
    expect(described_class.colour_words("Dark Grey ver.")).to eq(%w[dark gray ver])
    expect(described_class.colour_words("Grey")).to eq(described_class.colour_words("Gray"))
    expect(described_class.colour_words("Greyhound")).to eq([ "greyhound" ])
    expect(described_class.colour_words(nil)).to eq([])
  end
end
