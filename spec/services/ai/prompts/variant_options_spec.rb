require "rails_helper"

# The question about a listing's option values (docs/AI.md, "The variant
# options"): text only, except for an option that mixes an edition with
# another value, where the approved photos follow with a paragraph of the
# instructions about them, and an option of versions, whose contents the
# photos are described for (#79).
RSpec.describe Ai::Prompts::VariantOptions do
  let(:reading) { Imports::VariantReading::Value.new(edition: nil, color: nil, letter: nil) }
  let(:options) do
    values = [ "Regular", "Pink" ].each_with_index.map { |text, index| Imports::VariantProposal::Value.new(number: index + 1, text: text, reading: reading) }
    [ Imports::VariantProposal::Option.new(number: 1, name: "Version", values: values) ]
  end
  let(:photo) { Ai::ImagePart.new(identity: "image:only:abc", path: File::NULL, width: 10, height: 10) }

  def request(photos: [], compare: []) = described_class.request(title: "Ruri & Hiyoko", options: options, editions: %w[Regular], colours: %w[Pink White], model: "gpt-6.1-terra", photos: photos, compare: compare)

  it "says what the photos are for only where photos follow, and asks the two apart in the cache" do
    without = request
    with = request(photos: [ photo ])

    expect(without.instructions).to eq(described_class::INSTRUCTIONS)
    expect(without.instructions).not_to include("Approved photos of the listing follow the text")
    expect(with.instructions).to eq(described_class::INSTRUCTIONS + described_class::PHOTOS)
    expect(with.images).to eq([ photo ])
    expect(with.fingerprint).not_to eq(without.fingerprint)
  end

  it "is version 2, with a strict schema: values as before, and versions" do
    expect(described_class::VERSION).to eq("2")
    schema = described_class::SCHEMA
    objects = [ schema, schema.dig("properties", "values", "items"), schema.dig("properties", "versions", "items") ]
    objects.each do |object|
      expect(object).to include("type" => "object", "additionalProperties" => false)
      expect(object["required"]).to match_array(object["properties"].keys)
    end
    expect(schema.dig("properties", "versions", "items", "properties").keys).to eq(
      %w[option value photos identified_by base backdrop extra_figures extra_parts lighting exceeds certainty]
    )
    expect(schema.dig("properties", "versions", "items", "properties", "identified_by", "enum")).to eq(%w[label words remaining unclear])
    expect(schema.dig("properties", "versions", "items", "properties", "base", "enum")).to eq(%w[none plain scenic unclear])
    expect(request.max_output_tokens).to eq(2_500)
  end

  it "asks to compare the versions of an option only where photos follow, and never which version is Regular, Deluxe or Exclusive" do
    compared = request(photos: [ photo ], compare: [ 1 ])
    without_photos = request(compare: [ 1 ])

    expect(compared.instructions).to eq(described_class::INSTRUCTIONS + described_class::COMPARE)
    expect(compared.texts.sole.text).to end_with("</shop_colours>\n\nCompare the versions of option 1.\nThe 1 photos that follow are numbered 1 to 1.")
    expect(compared.fingerprint).not_to eq(request(photos: [ photo ]).fingerprint)
    expect(without_photos.instructions).to eq(described_class::INSTRUCTIONS)
    expect(without_photos.texts.sole.text).not_to include("Compare the versions")
    expect(described_class::COMPARE).to include("Do not decide which version is a regular, a deluxe or an exclusive edition")
    expect(described_class::COMPARE).not_to include("Regular", "Deluxe", "Exclusive")
  end

  it "keeps the paragraph about colours where a compared option names an edition beside a value that does not" do
    mixed = [ Imports::VariantProposal::Option.new(number: 1, name: "Version", values: [
      Imports::VariantProposal::Value.new(number: 1, text: "A", reading: Imports::VariantReading::Value.new(edition: "A", color: nil, letter: nil)),
      Imports::VariantProposal::Value.new(number: 2, text: "B (with LED)", reading: reading)
    ]) ]
    compared = described_class.request(title: "Caleb", options: mixed, editions: %w[A Regular], colours: %w[Pink], model: "gpt-6.1-terra", photos: [ photo ], compare: [ 1 ])

    expect(compared.instructions).to eq(described_class::INSTRUCTIONS + described_class::PHOTOS + described_class::COMPARE)
  end

  it "puts the supplier's words into the data block, never into the instructions" do
    text = request.texts.sole.text

    expect(text).to include("<listing>", "Option 1: Version", "Value 1.1: Regular", "Value 1.2: Pink", "<shop_editions>\nRegular\n</shop_editions>", "<shop_colours>\nPink\nWhite\n</shop_colours>")
    expect(described_class::INSTRUCTIONS).not_to include("Ruri")
  end
end
