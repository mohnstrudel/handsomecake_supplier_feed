require "rails_helper"

RSpec.describe PreparedFields do
  let(:prepared) { create(:prepared_product) }

  it "records where an automatic value comes from" do
    prepared.prepare("model", character: "Gojo Satoru")
    prepared.prepare("supplier", studio: "X Studio")

    expect(prepared).to have_attributes(character: "Gojo Satoru", studio: "X Studio")
    expect(prepared.field_origins).to eq("character" => "model", "studio" => "supplier")
    expect(prepared.origin_of(:character)).to eq("model")
  end

  it "locks what a person set, against every later automatic value" do
    prepared.prepare("model", character: "Satoru")
    prepared.correct(character: "Gojo Satoru")

    skipped = prepared.prepare("model", character: "Somebody Else", theme: "Train Conductor")

    expect(skipped).to eq([ "character" ])
    expect(prepared).to have_attributes(character: "Gojo Satoru", theme: "Train Conductor")
    expect(prepared.locked?(:character)).to be(true)
    expect(prepared.origin_of(:character)).to eq("manual")
  end

  it "keeps a lock across a reload" do
    prepared.correct(title: "My title")
    prepared.save!

    reloaded = PreparedProduct.find(prepared.id)
    reloaded.prepare("derived", title: "Generated title")

    expect(reloaded.title).to eq("My title")
  end

  it "lets a person empty a field, and keeps it empty" do
    prepared.prepare("model", theme: "Train Conductor")
    prepared.correct(theme: nil)
    prepared.prepare("model", theme: "Train Conductor")

    expect(prepared.theme).to be_nil
    expect(prepared.locked?(:theme)).to be(true)
  end

  it "hands a field back to the automatic preparation when it is unlocked" do
    prepared.correct(character: "Gojo Satoru")
    prepared.unlock(:character)

    expect(prepared.prepare("model", character: "Satoru Gojo")).to be_empty
    expect(prepared).to have_attributes(character: "Satoru Gojo")
    expect(prepared.origin_of(:character)).to eq("model")
  end

  it "forgets the origin of a value that is gone" do
    prepared.prepare("model", theme: "Train Conductor")
    prepared.prepare("model", theme: nil)

    expect(prepared.field_origins).not_to have_key("theme")
  end

  it "accepts only prepared fields and only automatic origins" do
    expect { prepared.prepare("model", state: "ready") }.to raise_error(ArgumentError, /not a prepared field: state/)
    expect { prepared.correct(import_key: "other") }.to raise_error(ArgumentError, /not a prepared field/)
    expect { prepared.prepare("manual", character: "X") }.to raise_error(ArgumentError, /unknown origin/)
    expect { prepared.prepare("guess", character: "X") }.to raise_error(ArgumentError, /unknown origin/)
  end

  it "works the same way for a variant" do
    variant = create(:prepared_variant, prepared_product: prepared)
    variant.correct(sku: "my-own-sku", price_eur: BigDecimal("999"))

    expect(variant.prepare("derived", sku: "generated-sku", edition: "Deluxe")).to eq([ "sku" ])
    expect(variant).to have_attributes(sku: "my-own-sku", edition: "Deluxe", price_eur: BigDecimal("999"))
    expect(variant.locked_fields).to contain_exactly("sku", "price_eur")
  end
end
