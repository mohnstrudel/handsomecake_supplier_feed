require "rails_helper"

RSpec.describe "the import layer's naming rules" do
  describe Imports::Title do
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

    it "adds the theme only when it is given" do
      title = described_class.build(franchise: "Jujutsu Kaisen", character: "Gojo Satoru", theme: "Train Conductor", scales: [ "1:6" ], studio: "X Studio")

      expect(title).to eq("Jujutsu Kaisen - Gojo Satoru (Train Conductor) | 1:6 Resin Statue | by X Studio")
    end
  end

  describe Imports::Sku do
    it "builds the owner's examples" do
      expect(described_class.build(studio: "WQ Studio", character: "Mikasa Ackermann", edition: "Regular", scale: "1:4")).to eq("wq-studio-mikasa-ackermann-regular-1-to-4")
      expect(described_class.build(studio: "BIHS Studio", character: "King Wesley", edition: "Naughty", scale: "1:6")).to eq("bihs-studio-king-wesley-naughty-1-to-6")
    end

    it "puts a colour before the edition, so that two variants never share a SKU" do
      regular = described_class.build(studio: "WeArtDoing Studio", character: "Ruri & Hiyoko", edition: "Regular")
      pink = described_class.build(studio: "WeArtDoing Studio", character: "Ruri & Hiyoko", edition: "Regular", color: "Pink")

      expect(regular).to eq("weartdoing-studio-ruri-hiyoko-regular")
      expect(pink).to eq("weartdoing-studio-ruri-hiyoko-pink-regular")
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

    it "has no scale part without a scale" do
      expect(described_class.build(studio: "ANE Studio", character: "Reze", edition: "Regular", scale: nil)).to eq("ane-studio-reze-regular")
    end

    it "is not built from a guess" do
      expect(described_class.build(studio: nil, character: "Reze", edition: "Regular")).to be_nil
      expect(described_class.build(studio: "ANE Studio", character: "", edition: "Regular")).to be_nil
      expect(described_class.build(studio: "ANE Studio", character: "Reze", edition: nil)).to be_nil
      expect(described_class.build(studio: "ANE Studio", character: "呪術", edition: "Regular")).to be_nil
      expect(described_class.build(studio: "ANE Studio", character: "Reze", edition: "Regular", scale: "large")).to be_nil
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
