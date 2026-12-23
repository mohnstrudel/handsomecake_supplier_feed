require "rails_helper"

RSpec.describe Franchises::Directory do
  subject(:directory) { described_class.new }

  describe "#find" do
    it "finds a franchise under its name, however it is written" do
      franchise = create(:franchise, name: "Re:Zero", official_name: "Re:Zero - Starting Life in Another World")

      [ "Re:Zero", "re zero", "ReZero", "RE:ZERO – Starting Life in Another World" ].each do |spelling|
        expect(directory.find(spelling)).to eq(franchise)
      end
    end

    it "finds nothing for an unknown or empty name" do
      create(:franchise, name: "One Piece")

      expect(directory.find("One Punch Man")).to be_nil
      expect(directory.find(nil)).to be_nil
      expect(directory.find("  ")).to be_nil
    end
  end

  describe "#register" do
    it "creates a franchise with its names as aliases" do
      franchise = directory.register(name: "Tensura", official_name: "That Time I Got Reincarnated as a Slime", origin: "model", confidence: "high", evidence: { "product_id" => 1 })

      expect(franchise).to have_attributes(name: "Tensura", official_name: "That Time I Got Reincarnated as a Slime", status: "proposed", origin: "model", confidence: "high")
      expect(franchise.full_name).to eq("That Time I Got Reincarnated as a Slime")
      expect(franchise.aliases.pluck(:name)).to contain_exactly("Tensura", "That Time I Got Reincarnated as a Slime")
      expect(directory.find("that time i got reincarnated as a slime")).to eq(franchise)
    end

    it "never creates a franchise twice for another spelling" do
      first = directory.register(name: "Jujutsu Kaisen", origin: "model")

      expect(directory.register(name: "jujutsu-kaisen", origin: "model")).to eq(first)
      expect(directory.register(name: "JJK", official_name: "Jujutsu Kaisen", origin: "model")).to eq(first)
      expect(Franchise.count).to eq(1)
      expect(directory.find("JJK")).to eq(first)
    end

    it "does not turn a confirmed franchise back into a proposal" do
      confirmed = create(:franchise, name: "One Piece", status: "confirmed")

      expect(directory.register(name: "one piece", origin: "model", status: "proposed")).to eq(confirmed)
      expect(confirmed.reload.status).to eq("confirmed")
    end

    it "has no official name when it is the same as the name" do
      expect(directory.register(name: "Bleach", official_name: "bleach", origin: "model").official_name).to be_nil
    end
  end

  describe "#add_alias" do
    it "adds a spelling once" do
      franchise = create(:franchise, name: "Jujutsu Kaisen")

      expect(directory.add_alias(franchise, "JJK")).to be(true)
      expect(directory.add_alias(franchise, "jjk")).to be(true)
      expect(franchise.aliases.count).to eq(2)
    end

    it "does not move a spelling from one franchise to another" do
      naruto = create(:franchise, name: "Naruto")
      boruto = create(:franchise, name: "Boruto")

      expect(directory.add_alias(boruto, "Naruto")).to be(false)
      expect(directory.find("naruto")).to eq(naruto)
    end
  end

  # #115: the category is a person's value, and one of the shop's.
  describe "#set_category" do
    let(:franchise) { create(:franchise, name: "Sekiro", status: "proposed") }
    let(:shop) { [ "Anime and Manga", "Computer Games" ] }

    it "files the franchise under a category of the shop, with who and when, and changes nothing else of it" do
      now = Time.zone.local(2026, 12, 23, 10)

      expect(directory.set_category(franchise, " Computer  Games ", by: "anna@example.com", categories: shop, now: now)).to be(true)
      expect(franchise.reload).to have_attributes(category: "Computer Games", category_set_by: "anna@example.com", category_set_at: now, status: "proposed")
      expect(directory.set_category(franchise, "Computer Games", by: "ben@example.com", categories: shop)).to be(false)
      expect(franchise.reload.category_set_by).to eq("anna@example.com")
      expect(directory.set_category(franchise, "Anime and Manga", by: "ben@example.com", categories: shop)).to be(true)
      expect(franchise.reload).to have_attributes(category: "Anime and Manga", category_set_by: "ben@example.com")
    end

    it "refuses a category the shop does not have, a missing one, and every one while no category of the shop is known" do
      [ [ "Board Games", shop, "Category \"Board Games\" is not one of the shop's categories" ], [ " ", shop, "Category is missing: choose one of the shop's" ],
        [ nil, shop, "Category is missing: choose one of the shop's" ], [ "Computer Games", [], "Category \"Computer Games\" is not one of the shop's categories" ] ].each do |category, known, message|
        expect { directory.set_category(franchise, category, by: "anna@example.com", categories: known) }
          .to raise_error(ActiveRecord::RecordInvalid) { |error| expect(error.record.errors.full_messages).to eq([ message ]) }
      end
      expect(franchise.reload).to have_attributes(category: nil, category_set_by: nil, category_set_at: nil)
    end

    it "takes the categories from the latest reading of the shop's references where none are given" do
      expect { directory.set_category(franchise, "Computer Games", by: "anna@example.com") }.to raise_error(ActiveRecord::RecordInvalid)

      ShopReference.create!(kind: "metafield_definition", shop_id: "gid://shopify/MetafieldDefinition/10", handle: "hsmc_meta.category", name: "Category", name_key: "category",
                            data: { "type" => "single_line_text_field", "choices" => shop }, read_at: Time.current)
      expect(directory.set_category(franchise, "Computer Games", by: "anna@example.com")).to be(true)
    end
  end

  describe "characters" do
    it "finds the franchise of a character, whichever way round the name is written" do
      franchise = create(:franchise, name: "Jujutsu Kaisen")
      directory.add_character(franchise, "Gojo Satoru", origin: "model")
      directory.add_character(franchise, "Satoru Gojo", origin: "model")

      expect(franchise.characters.count).to eq(1)
      expect(directory.find_by_character("Satoru Gojo")).to eq(franchise)
      expect(directory.find_by_character("Sukuna")).to be_nil
    end

    it "says nothing when two franchises have a character of that name" do
      directory.add_character(create(:franchise, name: "Fate/stay night"), "Saber", origin: "model")
      directory.add_character(create(:franchise, name: "Sword Art Online"), "Saber", origin: "model")

      expect(directory.find_by_character("Saber")).to be_nil
    end
  end

  it "lists the names a title may carry" do
    create(:franchise, name: "One Piece")
    create(:franchise, name: "Bleach", status: "proposed")

    expect(directory.names).to eq([ "Bleach", "One Piece" ])
  end
end
