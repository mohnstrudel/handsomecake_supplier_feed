require "rails_helper"

# The model's reading of a listing's option values, checked by code before
# anything follows from it (docs/AI.md, "The variant options"). What a
# variant gets is spec/services/imports/variant_values_spec.rb.
RSpec.describe Ai::Tasks::ReadVariantOptions do
  let(:product) { supplier_listing(supplier: create(:fnc_supplier), original_title: "【PRE-ORDER】Some Studio 1:6 Pair", images: 0) }
  let(:unread) { Imports::VariantReading::Value.new(edition: nil, color: nil, letter: nil) }
  let(:option) do
    values = %w[Tokomaki Sufolaki].each_with_index.map { |text, index| Imports::VariantProposal::Value.new(number: index + 1, text: text, reading: unread) }
    Imports::VariantProposal::Option.new(number: 1, name: "Version", values: values)
  end
  let(:photo) { Ai::ImagePart.new(identity: "image:only:abc", path: File::NULL, width: 10, height: 10) }

  before do
    seed_ai_prices
    store_shop_values(editions: %w[A B Regular Deluxe Naughty], colours: %w[Red Blue], scales: [ "1:6" ])
  end

  def read(versions = {}, compare: [ 1 ], &change)
    stub_openai_with do |body|
      answer = JSON.parse(JSON.parse(openai_variant_options(body, {}, versions)[:body])["output"].last["content"].first["text"])
      change&.call(answer)
      openai_http(openai_answer(answer))
    end
    described_class.new(client: model_client).call(product, title: product.original_title, options: [ option ], values: Imports::ShopValues.new, photos: [ photo ], compare: compare)
  end

  it "hands on what the photos name for each version, squished, and finds no fault in a name the shop lacks" do
    result = read({ "Tokomaki" => { "colour_only" => "yes", "colour" => " Dark  teal ", "edition" => "" }, "Sufolaki" => { "colour_only" => "unclear", "edition" => "Sparkly" } })

    expect(result.faults).to be_empty
    expect(result.doubts).to be_empty
    expect(result.versions[1].map { |version| version.slice("colour_only", "colour", "edition") }).to eq([
      { "colour_only" => "yes", "colour" => "Dark teal", "edition" => nil }, { "colour_only" => "unclear", "colour" => nil, "edition" => "Sparkly" }
    ])
  end

  it "reads none of it where no option was to be compared" do
    expect(read({}, compare: []) { |answer| answer["versions"] = [ AiHelpers::PLAIN_VERSION.merge("option" => 1, "value" => 1, "edition" => "Naughty") ] }.versions).to eq({})
  end
end
