require "rails_helper"

# The question about a listing's option values (docs/AI.md, "The variant
# options"): text only, except for an option that mixes an edition with
# another value, where the approved photos follow with a paragraph of the
# instructions about them.
RSpec.describe Ai::Prompts::VariantOptions do
  let(:reading) { Imports::VariantReading::Value.new(edition: nil, color: nil, letter: nil) }
  let(:options) do
    values = [ "Regular", "Pink" ].each_with_index.map { |text, index| Imports::VariantProposal::Value.new(number: index + 1, text: text, reading: reading) }
    [ Imports::VariantProposal::Option.new(number: 1, name: "Version", values: values) ]
  end
  let(:photo) { Ai::ImagePart.new(identity: "image:only:abc", path: File::NULL, width: 10, height: 10) }

  def request(photos: []) = described_class.request(title: "Ruri & Hiyoko", options: options, editions: %w[Regular], colours: %w[Pink White], model: "gpt-6.1-terra", photos: photos)

  it "says what the photos are for only where photos follow, and asks the two apart in the cache" do
    without = request
    with = request(photos: [ photo ])

    expect(without.instructions).to eq(described_class::INSTRUCTIONS)
    expect(without.instructions).not_to include("Approved photos of the listing follow the text")
    expect(with.instructions).to eq(described_class::INSTRUCTIONS + described_class::PHOTOS)
    expect(with.images).to eq([ photo ])
    expect(with.fingerprint).not_to eq(without.fingerprint)
  end

  it "puts the supplier's words into the data block, never into the instructions" do
    text = request.texts.sole.text

    expect(text).to include("<listing>", "Option 1: Version", "Value 1.1: Regular", "Value 1.2: Pink", "<shop_editions>\nRegular\n</shop_editions>", "<shop_colours>\nPink\nWhite\n</shop_colours>")
    expect(described_class::INSTRUCTIONS).not_to include("Ruri")
  end
end
