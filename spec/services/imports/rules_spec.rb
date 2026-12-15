require "rails_helper"

RSpec.describe "the import layer's naming rules" do
  # The version is part of the identity step's input: it changes with every
  # change of the SKU rule, so that prepared products get their SKUs again.
  # Change this line with the rule, never alone.
  it "names the version of the SKU rule" do
    expect(Imports::Sku::VERSION).to eq("2026-12-14.1")
  end

  describe Imports::Title do
    describe ".localize" do
      it "writes the title as the shop's German and French products have it, and translates no name" do
        title = "Attack on Titan - Mikasa Ackerman | 1:6 Resin Statue | by QY Studio"

        expect(described_class.localize(title, "de")).to eq("Attack on Titan - Mikasa Ackerman | 1:6 Resin-Statue | von QY Studio")
        expect(described_class.localize(title, "fr")).to eq("Attack on Titan - Mikasa Ackerman | Statue en résine 1:6 | par QY Studio")
      end

      it "knows several scales, another material and a title without scale or studio" do
        expect(described_class.localize("Death Note - Light Yagami | 1:4/1:6 Resin Statues | by Studio", "de")).to eq("Death Note - Light Yagami | 1:4/1:6 Resin-Statuen | von Studio")
        expect(described_class.localize("Death Note - Light Yagami | 1:4/1:6 Resin Statues | by Studio", "fr")).to eq("Death Note - Light Yagami | Statues en résine 1:4/1:6 | par Studio")
        expect(described_class.localize("Rem | PVC Statue", "de")).to eq("Rem | PVC-Statue")
        expect(described_class.localize("Rem | PVC Statue", "fr")).to eq("Rem | Statue en PVC")
      end

      it "translates every title that build makes" do
        built = described_class.build(franchise: "Re:Zero", character: "Rem", theme: "Bunny", scales: [ "1:6", "1:4" ], material: "Resin", studio: "By Chance Studio")

        expect(described_class.localize(built, "de")).to eq("Re:Zero - Rem (Bunny) | 1:4/1:6 Resin-Statuen | von By Chance Studio")
      end

      it "leaves a title alone that a person wrote, and one for a language without a rule" do
        expect(described_class.localize("Messmer, the big one", "de")).to eq("Messmer, the big one")
        expect(described_class.localize("Rem | 1:6 Resin Statue | by Studio", "ja")).to eq("Rem | 1:6 Resin Statue | by Studio")
      end
    end

    it "builds the standard title" do
      title = described_class.build(franchise: "Attack on Titan", character: "Mikasa Ackerman", scales: [ "1:6" ], material: "Resin", studio: "QY Studio")

      expect(title).to eq("Attack on Titan - Mikasa Ackerman | 1:6 Resin Statue | by QY Studio")
    end

    it "lists several scales, the largest statue first, in the plural" do
      title = described_class.build(franchise: "Death Note", character: "Yagami Light", scales: [ "1:6", "1:4", "1:6" ], studio: "Cloudlslet Studio")

      expect(title).to eq("Death Note - Yagami Light | 1:4/1:6 Resin Statues | by Cloudlslet Studio")
    end

    it "leaves out what is not known instead of inventing it" do
      expect(described_class.build(character: "Ruri & Hiyoko", studio: "WeArtDoing Studio")).to eq("Ruri & Hiyoko | Resin Statue | by WeArtDoing Studio")
      expect(described_class.build(franchise: "Naruto", character: "Naruto Uzumaki", scales: [ "1:6" ])).to eq("Naruto - Naruto Uzumaki | 1:6 Resin Statue")
      expect(described_class.build(franchise: "Naruto", character: " ", studio: "Rocket Toys")).to be_nil
    end

    it "names another material when the supplier does" do
      expect(described_class.build(character: "Rem", franchise: "Re:Zero", scales: [ "1:7" ], material: "PVC", studio: "F Studio")).to eq("Re:Zero - Rem | 1:7 PVC Statue | by F Studio")
    end

    # The owner, 2026-12-09: the number of another statue of the character
    # stands in the title as it does in the SKU.
    it "numbers another statue of the character after its name, and after a theme" do
      expect(described_class.build(franchise: "Jujutsu Kaisen", character: "Satoru Gojo", sequel: 2, scales: [ "1:6" ], studio: "Mind Studio")).to eq(
        "Jujutsu Kaisen - Satoru Gojo 2.0 | 1:6 Resin Statue | by Mind Studio"
      )
      expect(described_class.build(character: "Satoru Gojo", theme: "Train Conductor", sequel: 3)).to eq("Satoru Gojo (Train Conductor) 3.0 | Resin Statue")
      expect(described_class.localize("Jujutsu Kaisen - Satoru Gojo 2.0 | 1:6 Resin Statue | by Mind Studio", "de")).to eq(
        "Jujutsu Kaisen - Satoru Gojo 2.0 | 1:6 Resin-Statue | von Mind Studio"
      )
    end

    it "adds the theme only when it is given" do
      title = described_class.build(franchise: "Jujutsu Kaisen", character: "Gojo Satoru", theme: "Train Conductor", scales: [ "1:6" ], studio: "X Studio")

      expect(title).to eq("Jujutsu Kaisen - Gojo Satoru (Train Conductor) | 1:6 Resin Statue | by X Studio")
    end
  end

  describe Imports::Sku do
    # The owner's examples (2026-12-09).
    it "is studio and character, and nothing else unless it is given" do
      expect(described_class.build(studio: "ANE Studio", character: "Reze")).to eq("ane-studio-reze")
    end

    it "names edition and scale where they are given, the edition directly before the scale" do
      expect(described_class.build(studio: "ANE Studio", character: "Reze", edition: "Regular", scale: "1:8")).to eq("ane-studio-reze-regular-1-to-8")
      expect(described_class.build(studio: "ANE Studio", character: "Reze", edition: "Deluxe", scale: "1:4")).to eq("ane-studio-reze-deluxe-1-to-4")
      expect(described_class.build(studio: "ANE Studio", character: "Reze", edition: "Deluxe")).to eq("ane-studio-reze-deluxe")
      expect(described_class.build(studio: "ANE Studio", character: "Reze", scale: "1:4")).to eq("ane-studio-reze-1-to-4")
    end

    it "puts a colour before the edition" do
      expect(described_class.build(studio: "WeArtDoing Studio", character: "Ruri & Hiyoko", color: "Pink")).to eq("weartdoing-studio-ruri-hiyoko-pink")
      expect(described_class.build(studio: "WeArtDoing Studio", character: "Ruri & Hiyoko", edition: "Regular", color: "Pink")).to eq("weartdoing-studio-ruri-hiyoko-pink-regular")
    end

    it "puts a theme after the character" do
      sku = described_class.build(studio: "X Studio", character: "Gojo Satoru", theme: "Train Conductor", edition: "Regular", scale: "1:6")

      expect(sku).to eq("x-studio-gojo-satoru-train-conductor-regular-1-to-6")
    end

    it "is lower case with single hyphens, the scale last" do
      sku = described_class.build(studio: "MMS × QZ  Studio", character: "Eve & Tachy", edition: "A", scale: "1:6")

      expect(sku).to match(/\A[a-z0-9]+(-[a-z0-9]+)*\z/)
      expect(sku).to end_with("-a-1-to-6")
    end

    # The owner, 2026-12-09: another statue of the same character by the same studio.
    it "numbers another statue of the character after its name" do
      expect(described_class.build(studio: "ANE Studio", character: "Reze", sequel: 2)).to eq("ane-studio-reze-2.0")
      expect(described_class.build(studio: "ANE Studio", character: "Reze", sequel: 3, edition: "Deluxe", scale: "1:4")).to eq("ane-studio-reze-3.0-deluxe-1-to-4")
    end

    # The owner, 2026-12-14 (#73, decision 3): a combo beside coloured variants.
    it "writes the colour Combo (both) of a combination as combo, and the word once" do
      sku = ->(**parts) { described_class.build(studio: "BanXiao Studio", character: "Phrolova", **parts) }

      expect(sku.call(color: "Combo (both)", edition: "Combo")).to eq("banxiao-studio-phrolova-combo")
      expect(sku.call(color: "Combo (both)", edition: "Combo (both)")).to eq("banxiao-studio-phrolova-combo")
      expect(sku.call(color: "Combo (both)", edition: "Deluxe")).to eq("banxiao-studio-phrolova-combo-deluxe")
      expect(sku.call(color: "Combo (both)")).to eq("banxiao-studio-phrolova-combo")
      expect(sku.call(color: "Red", edition: "Combo")).to eq("banxiao-studio-phrolova-red-combo")
    end

    # The owner, 2026-12-14 (#73): "some-studio-some-statue-s-plus works, doesn't it?"
    it "writes a scale of the shop that is not 1:N as its slug at the scale's place" do
      shop = [ "1:6", "POP", "S", "S plus", "S minus" ]
      sku = ->(scale) { described_class.build(studio: "Some Studio", character: "Some Statue", edition: "A", scale: scale, shop_scales: shop) }

      expect([ "POP", "S", "S plus", "S minus", "1:6" ].map(&sku)).to eq(%w[
        some-studio-some-statue-a-pop some-studio-some-statue-a-s some-studio-some-statue-a-s-plus some-studio-some-statue-a-s-minus some-studio-some-statue-a-1-to-6
      ])
      expect(described_class.build(studio: "Some Studio", character: "Some Statue", scale: "S plus")).to be_nil
      expect(described_class.build(studio: "Some Studio", character: "Some Statue", scale: "1:4.5", shop_scales: shop)).to be_nil
    end

    it "is not built from a guess, and not without a part it was given" do
      expect(described_class.build(studio: nil, character: "Reze")).to be_nil
      expect(described_class.build(studio: "ANE Studio", character: "")).to be_nil
      expect(described_class.build(studio: "ANE Studio", character: "呪術")).to be_nil
      expect(described_class.build(studio: "ANE Studio", character: "Reze", edition: "呪術")).to be_nil
      expect(described_class.build(studio: "ANE Studio", character: "Reze", scale: "large")).to be_nil
    end
  end

  describe Imports::Material do
    def material(stated, title: "【PRE-ORDER】X Studio 1:6 Someone")
      described_class.call(build(:product, material: stated, original_title: title))
    end

    it "is resin when the supplier says so, in any of its words" do
      [ "PU+Resin", "Resin", "PU+Polystone", "Polystone", "resin, PU" ].each do |stated|
        expect(material(stated)).to have_attributes(name: "Resin", basis: "supplier")
      end
    end

    it "is resin by rule when the supplier names no material" do
      expect(material(nil)).to have_attributes(name: "Resin", basis: "default")
      expect(material("Mixed media")).to have_attributes(name: "Resin", basis: "default")
    end

    it "is another material only when the supplier names it explicitly" do
      expect(material("PVC")).to have_attributes(name: "PVC", basis: "supplier")
      expect(material("PVC, ABS")).to have_attributes(name: "PVC", basis: "supplier")
      expect(material("Soft vinyl")).to have_attributes(name: "Vinyl", basis: "supplier")
      expect(material(nil, title: "【PRE-ORDER】X Studio 1:7 Rem PVC Statue")).to have_attributes(name: "PVC", basis: "supplier")
    end

    it "stays resin when resin is named along with something else" do
      expect(material("Resin + PVC parts")).to have_attributes(name: "Resin", basis: "supplier")
    end
  end

  describe Imports::ReleaseDate do
    let(:today) { Date.new(2026, 12, 7) }

    def release(current: nil, **attributes)
      described_class.call(build(:product, availability: "preorder", **attributes), today: today, current: current)
    end

    it "adds three calendar months to a day" do
      expect(release(release_date: Date.new(2027, 3, 15), release_date_precision: "day")).to have_attributes(date: Date.new(2027, 6, 15), basis: "supplier_date")
      expect(release(release_date: Date.new(2026, 11, 30), release_date_precision: "day")).to have_attributes(date: Date.new(2027, 2, 28), basis: "supplier_date")
    end

    it "takes the end of the month three months after a month" do
      expect(release(release_date: Date.new(2026, 12, 31), release_date_precision: "month")).to have_attributes(date: Date.new(2027, 3, 31), basis: "supplier_period")
      expect(release(release_date: Date.new(2026, 11, 30), release_date_precision: "month")).to have_attributes(date: Date.new(2027, 2, 28))
    end

    it "takes the end of the month three months after a quarter" do
      expect(release(release_date: Date.new(2027, 9, 30), release_date_precision: "quarter").date).to eq(Date.new(2027, 12, 31))
      expect(release(release_date: Date.new(2027, 3, 31), release_date_precision: "quarter").date).to eq(Date.new(2027, 6, 30))
      expect(release(release_date: Date.new(2027, 12, 31), release_date_precision: "quarter").date).to eq(Date.new(2028, 3, 31))
    end

    it "treats a half, a year and a range like a quarter: from their last day" do
      expect(release(release_date: Date.new(2027, 6, 30), release_date_precision: "range").date).to eq(Date.new(2027, 9, 30))
      expect(release(release_date: Date.new(2027, 6, 30), release_date_precision: "half").date).to eq(Date.new(2027, 9, 30))
      expect(release(release_date: Date.new(2027, 12, 31), release_date_precision: "year").date).to eq(Date.new(2028, 3, 31))
    end

    it "sets the day of the import plus one year when the supplier names no date" do
      expect(release(release_date: nil)).to have_attributes(date: Date.new(2027, 12, 7), basis: "fallback")
    end

    it "does not move that date on a later run" do
      later = described_class.call(build(:product, availability: "preorder"), today: Date.new(2027, 2, 1), current: [ Date.new(2027, 12, 7), "fallback" ])

      expect(later).to have_attributes(date: Date.new(2027, 12, 7), basis: "fallback")
    end

    it "replaces the stand-in when the supplier names a date after all" do
      result = release(release_date: Date.new(2027, 9, 30), release_date_precision: "quarter", current: [ Date.new(2027, 12, 7), "fallback" ])

      expect(result).to have_attributes(date: Date.new(2027, 12, 31), basis: "supplier_period")
    end

    it "does not carry a date over that was not a stand-in" do
      result = release(release_date: nil, current: [ Date.new(2027, 12, 31), "supplier_period" ])

      expect(result).to have_attributes(date: Date.new(2027, 12, 7), basis: "fallback")
    end

    it "gives goods in stock no date" do
      expect(release(availability: "in_stock", release_date: nil)).to have_attributes(date: nil, basis: "in_stock")
    end
  end

  describe Imports::WarehouseLocation do
    it "follows the availability" do
      expect(described_class.call(build(:product, availability: "preorder"))).to eq("In Production")
      expect(described_class.call(build(:product, availability: "in_stock"))).to eq("Warehouse China")
    end

    it "reads a pre-order from the title when the availability is not known" do
      expect(described_class.call(build(:product, availability: "unknown", original_title: "【PRE-ORDER】FWS Studio 1:6 Roxy Migurdia"))).to eq("In Production")
      expect(described_class.call(build(:product, availability: "unknown", original_title: "PREORDER X Studio Someone"))).to eq("In Production")
    end

    it "says nothing otherwise" do
      expect(described_class.call(build(:product, availability: "out_of_stock", original_title: "X Studio Someone"))).to be_nil
      expect(described_class.call(build(:product, availability: "unknown", original_title: "X Studio Someone"))).to be_nil
    end
  end
end
