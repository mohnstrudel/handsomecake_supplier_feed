require "rails_helper"

# The shop's editions, colours and scales, from the latest reading of its
# references (#73): the only values a variant takes.
RSpec.describe Imports::ShopValues do
  subject(:values) { described_class.new }

  it "reads the entries of the types the shop's definitions point to, each name once, sorted" do
    read_shop_references

    expect(values.names("edition")).to eq(%w[Naughty Regular])
    # The shop has "Purple" twice.
    expect(values.names("color")).to eq(%w[Pink Purple])
    expect(values.names("scale")).to eq(%w[1:4 1:6])
    expect(values).to be_read
    expect(values.read_at).to be_present
  end

  it "lists scales of the form 1:N by their denominator, then the others" do
    store_shop_values(scales: [ "S plus", "1:12", "POP", "1:4", "S", "1:6", "S minus" ])

    expect(values.names("scale")).to eq([ "1:4", "1:6", "1:12", "POP", "S", "S minus", "S plus" ])
  end

  it "finds an entry by its exact name, however it is spaced, punctuated or cased, and gives the entry's own name" do
    store_shop_values(editions: [ "Regular", "Combo (both)" ], colours: [ "Dark red" ])

    expect(values.name("edition", "regular")).to eq("Regular")
    expect(values.name("edition", "combo both")).to eq("Combo (both)")
    expect(values.name("color", "Dark-Red")).to eq("Dark red")
    expect(values.name("edition", "Regular A")).to be_nil
    expect(values.name("color", "Regular")).to be_nil
    expect(values.name("edition", "")).to be_nil
  end

  # The owner, 2026-12-14: "'Ex' in the shop is rather a mistake; every 'ex' should be called 'Exclusive' with us."
  it "never offers or names the shop's edition Ex, and reads ex as Exclusive" do
    store_shop_values(editions: [ "Exclusive", "Ex", "Regular" ])

    expect(values.names("edition")).to eq(%w[Exclusive Regular])
    expect(values.name("edition", "Ex")).to eq("Exclusive")
    expect(values.name("edition", "EX")).to eq("Exclusive")
    expect(values.name("edition", "Standard")).to eq("Regular")
  end

  it "names no Exclusive for ex where the shop has none" do
    store_shop_values(editions: [ "Ex", "Regular" ])

    expect(values.name("edition", "Ex")).to be_nil
    expect(values.names("edition")).to eq(%w[Regular])
  end

  it "has nothing without a reading, and nothing of a definition that is no list of entries" do
    expect(values).not_to be_read
    expect(values.names("edition")).to eq([])

    store_shop_values(editions: %w[Regular])
    ShopReference.find_by(handle: "hsmc_meta.edition").update!(data: { "type" => "metaobject_reference", "points_to" => "edition" })

    expect(described_class.new.names("edition")).to eq([])
    expect(described_class.new).not_to be_read
  end

  it "knows a scale of the form 1:N" do
    expect(described_class.ratio?("1:6")).to be(true)
    expect(described_class.ratio?("S plus")).to be(false)
    expect(described_class.ratio?("1:4.5")).to be(false)
  end
end
