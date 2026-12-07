require "rails_helper"

RSpec.describe Imports::VariantReading do
  subject(:reading) { described_class.new }

  let(:product) { build(:product, :published, scale: nil, dimensions: nil) }

  def variant(options = {}, attributes = {})
    build(:product_variant, { product: product, options: options, scale: nil, dimensions: nil }.merge(attributes))
  end

  def read(options = {}, attributes = {}) = reading.call(product, variant(options, attributes))

  describe "the edition" do
    it "is Regular for a listing without options" do
      expect(read).to have_attributes(edition: "Regular", color: nil, unresolved: [])
    end

    it "is read from an option that names an edition of the shop" do
      expect(read("Version" => "Regular").edition).to eq("Regular")
      expect(read("Version" => "Naughty Version").edition).to eq("Naughty")
      expect(read("Edition" => "Deluxe Edition").edition).to eq("Deluxe")
      expect(read("Version" => "Version A").edition).to eq("A")
      expect(read("Version" => "b ver.").edition).to eq("B")
      expect(read("Version" => "Combo").edition).to eq("Combo")
    end

    it "knows the suppliers' other words for these editions" do
      expect(read("Version" => "Standard").edition).to eq("Regular")
      expect(read("Version" => "Normal ver").edition).to eq("Regular")
      expect(read("Version" => "DX Version").edition).to eq("Deluxe")
      expect(read("Version" => "EX ver").edition).to eq("Exclusive")
    end

    it "accepts only editions the shop has" do
      result = described_class.new(editions: %w[Regular Naughty]).call(product, variant("Version" => "Deluxe"))

      expect(result.edition).to be_nil
      expect(result.unresolved).to eq([ { "name" => "Version", "value" => "Deluxe" } ])
    end

    it "is not known when an option could not be read" do
      result = read("Version" => "A+B Set")

      expect(result.edition).to be_nil
      expect(result.unresolved).to eq([ { "name" => "Version", "value" => "A+B Set" } ])
    end

    it "stays known next to an option that could not be read" do
      result = read("Version" => "Regular", "DLC" => "With extra head")

      expect(result.edition).to eq("Regular")
      expect(result.unresolved).to eq([ { "name" => "DLC", "value" => "With extra head" } ])
    end

    it "is not known when two options name different editions" do
      result = read("Version" => "Regular", "Type" => "Deluxe")

      expect(result.edition).to be_nil
      expect(result.unresolved).to include("name" => "edition", "value" => "Regular / Deluxe")
    end
  end

  describe "the colour" do
    it "is a colour, not an edition: the edition stays Regular" do
      expect(read("Version" => "Pink")).to have_attributes(edition: "Regular", color: "Pink", unresolved: [])
    end

    it "is read in the suppliers' spellings" do
      expect(read("Color" => "black colour").color).to eq("Black")
      expect(read("Color" => "Gray").color).to eq("Grey")
      expect(read("Color" => "Golden ver").color).to eq("Gold")
      expect(read("Color" => "Dark Blue").color).to eq("Dark Blue")
    end

    it "stands next to an edition" do
      expect(read("Version" => "Naughty", "Color" => "White")).to have_attributes(edition: "Naughty", color: "White")
    end

    it "is not read from a word that merely contains a colour" do
      result = read("Version" => "Red Dragon Armor")

      expect(result.color).to be_nil
      expect(result.unresolved).to eq([ { "name" => "Version", "value" => "Red Dragon Armor" } ])
    end
  end

  describe "the scale" do
    it "is the variant's own" do
      expect(read({ "figure scale" => "1:4" }, scale: "1:4")).to have_attributes(scale: "1:4", scale_basis: "stated", edition: "Regular", unresolved: [])
    end

    it "is read from an option that is nothing but a scale" do
      expect(read("figure scale" => "1/6 Scale")).to have_attributes(scale: "1:6", scale_basis: "stated", unresolved: [])
    end

    it "is the listing's when the listing states exactly one" do
      product.scale = "1:6"

      expect(read).to have_attributes(scale: "1:6", scale_basis: "stated")
    end

    it "is estimated from the height when the listing states none" do
      product.dimensions = { "height" => 24.2, "width" => 15.8, "unit" => "cm" }

      expect(read).to have_attributes(scale: "1:7", scale_basis: "estimated")
    end

    it "prefers the variant's own height for the estimate" do
      product.dimensions = { "height" => 60, "unit" => "cm" }

      expect(read({}, dimensions: { "height" => 30, "unit" => "cm" })).to have_attributes(scale: "1:6", scale_basis: "estimated")
    end

    it "is not estimated from the listing's height when the listing has several scales" do
      product.scale = "1:6/1:4"
      product.dimensions = { "height" => 30, "unit" => "cm" }

      expect(read).to have_attributes(scale: nil, scale_basis: nil)
    end

    it "stays empty without a height in centimetres" do
      product.dimensions = { "unlabeled" => [ 30, 20, 20 ], "unit" => "cm" }
      expect(read).to have_attributes(scale: nil, scale_basis: nil)

      product.dimensions = nil
      expect(read).to have_attributes(scale: nil, scale_basis: nil)
    end

    it "does not take a value with more than a scale in it for a scale" do
      result = read("Version" => "1:6 with LED")

      expect(result.scale).to be_nil
      expect(result.unresolved).to eq([ { "name" => "Version", "value" => "1:6 with LED" } ])
    end
  end

  it "names the variant by what distinguishes it" do
    expect(read({ "Version" => "Pink" }, scale: "1:6").name).to eq("Regular / Pink / 1:6")
    expect(read.name).to eq("Regular")
  end

  it "takes the variant's measurements, else the listing's" do
    product.dimensions = { "height" => 60, "unit" => "cm" }

    expect(read.dimensions).to eq("height" => 60, "unit" => "cm")
    expect(read({}, dimensions: { "height" => 33, "unit" => "cm" }).dimensions).to eq("height" => 33, "unit" => "cm")
  end
end
