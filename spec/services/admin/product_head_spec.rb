require "rails_helper"

# What the head of a product's page shows on every tab (#77, PR 4): read from
# the database alone, the model work counted as the tab "History" counts it.
RSpec.describe Admin::ProductHead do
  let(:supplier) { create(:fnc_supplier) }
  let(:listing) { create(:product, :published, supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring", studio: "Dragon Studio") }
  let(:franchise) { create(:franchise, name: "Elden Ring") }

  def prepared_with(**attributes) = create(:prepared_product, supplier_product: listing, **attributes)

  describe "#name" do
    it "is the character where the prepared product names one" do
      prepared_with(character: "Messmer", title: "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio")

      expect(described_class.new(listing).name).to eq(described_class::Name.new(text: "Messmer", kind: :character))
    end

    it "is the shop's title where no character is named" do
      prepared_with(title: "Elden Ring - Statue | 1:6 Resin Statue | by Dragon Studio")

      expect(described_class.new(listing).name).to eq(described_class::Name.new(text: "Elden Ring - Statue | 1:6 Resin Statue | by Dragon Studio", kind: :shop_title))
    end

    it "is the supplier's title for a listing nobody prepared, or one prepared without a title" do
      expect(described_class.new(listing).name).to eq(described_class::Name.new(text: listing.title, kind: :supplier_title))

      prepared_with(character: " ", title: nil)
      expect(described_class.new(listing).name.kind).to eq(:supplier_title)
    end
  end

  it "names the prepared product's franchise and studio and its key, else the supplier's words and no key" do
    expect(described_class.new(listing)).to have_attributes(franchise: "Elden Ring", studio: "Dragon Studio", key: nil, prepared?: false, steps: [])

    prepared = prepared_with(franchise: create(:franchise, name: "Shadow of the Erdtree"), studio: "Dragon")
    expect(described_class.new(listing)).to have_attributes(franchise: "Shadow of the Erdtree", studio: "Dragon", key: prepared.import_key, prepared?: true)
    expect(described_class.new(listing, prepared: nil)).to have_attributes(prepared?: false, key: nil)
  end

  # For the label under the name (#111): what is not stated is nil or empty, and never guessed.
  it "names the scales the shop is offered and the edition size, else the supplier's" do
    listing.update!(scale: "1:6", edition_size: 199)
    expect(described_class.new(listing)).to have_attributes(scales: [ "1:6" ], edition_size: 199)

    prepared = prepared_with(edition_size: nil)
    expect(described_class.new(listing)).to have_attributes(scales: [], edition_size: nil)
    [ "1:4", "1:6", "1:4", nil ].each_with_index { |scale, index| create(:prepared_variant, prepared_product: prepared, scale: scale, position: index) }
    create(:prepared_variant, prepared_product: prepared, scale: "1:3", position: 9, status: "excluded")
    prepared.update_columns(edition_size: 300)
    expect(described_class.new(listing)).to have_attributes(scales: [ "1:4", "1:6" ], edition_size: 300)
  end

  it "counts the images by what counts, from the database or from the images handed in" do
    prepared = prepared_with
    create_list(:prepared_image, 3, prepared_product: prepared)
    create(:prepared_image, prepared_product: prepared, status: "manual_review", reviewed_status: "manual_review")
    create_list(:prepared_image, 2, prepared_product: prepared, status: "excluded", reviewed_status: "excluded")

    counts = described_class::ImageCounts.new(approved: 3, to_decide: 1, excluded: 2, total: 6)
    expect(described_class.new(listing).image_counts).to eq(counts)
    expect(described_class.new(listing, prepared: prepared, images: prepared.images.to_a).image_counts).to eq(counts)
    expect(described_class.new(create(:product, :published, supplier: supplier)).image_counts).to eq(described_class::ImageCounts.new(approved: 0, to_decide: 0, excluded: 0, total: 0))
  end

  # The numbers the tab "History" showed before it read them here.
  it "counts the model work of the listing: the paid calls, those from the cache, their cost as a BigDecimal and their tokens" do
    create(:ai_request, product: listing, estimated_cost: BigDecimal("0.0123"), input_tokens: 1_200, output_tokens: 300)
    create(:ai_request, product: listing, status: "refused", estimated_cost: BigDecimal("0.004"), input_tokens: 800, output_tokens: 20)
    create(:ai_request, product: listing, status: "failed", estimated_cost: nil, input_tokens: nil, output_tokens: nil)
    create_list(:ai_request, 2, product: listing, status: "cached", estimated_cost: BigDecimal("0.5"), input_tokens: 9_000, output_tokens: 9_000)
    create(:ai_request, :reserved, product: listing)
    create(:ai_request, product: create(:product, :published, supplier: supplier), estimated_cost: BigDecimal("7"))

    requests = AiRequest.where(product_id: listing.id)
    usage = described_class.new(listing).usage

    expect(usage).to have_attributes(calls: requests.paid.count, cached: requests.where(status: "cached").count, cost: requests.paid.sum(:estimated_cost),
                                     input: requests.paid.sum(:input_tokens), output: requests.paid.sum(:output_tokens))
    expect(usage).to have_attributes(calls: 3, cached: 2, input: 2_000, output: 320)
    expect(usage.cost).to be_a(BigDecimal)
    expect(usage.cost).to eq(BigDecimal("0.0163"))
  end

  it "says no call where the model was never asked about the listing" do
    expect(described_class.new(listing).usage).to eq(described_class::Usage.new(calls: 0, cached: 0, cost: BigDecimal("0"), input: 0, output: 0))
    expect(described_class.new(listing).usage.cost).to be_a(BigDecimal)
  end

  it "asks the database a fixed number of times, and nothing for what was handed in" do
    prepared = prepared_with(character: "Messmer", franchise: franchise)
    create_list(:prepared_image, 4, prepared_product: prepared)
    create_list(:ai_request, 3, product: listing)

    head = described_class.new(listing)
    expect(count_queries { [ head.name, head.franchise, head.studio, head.scales, head.edition_size, head.key, head.steps, head.image_counts, head.usage ] }).to be <= 7

    loaded = described_class.new(listing, prepared: prepared, steps: [], images: prepared.images.to_a)
    expect(count_queries { [ loaded.name, loaded.steps, loaded.image_counts ] }).to eq(0)
    expect(count_queries { loaded.usage }).to eq(1)
  end

  it "writes nothing" do
    prepared_with(character: "Messmer")
    head = described_class.new(listing)

    expect { [ head.name, head.franchise, head.studio, head.scales, head.edition_size, head.steps, head.image_counts, head.usage ] }.not_to change { [ PreparedProduct.maximum(:updated_at), AiRequest.count, ImportStep.count ] }
  end
end
