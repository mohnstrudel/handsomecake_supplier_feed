require "rails_helper"

# Which questions there are for a model about the products that need
# clarification (#165; OlderProducts::ModelQuestions). Made-up titles.
RSpec.describe OlderProducts::ModelQuestions do
  let!(:supplier) { create(:fnc_supplier) }
  let(:now) { Time.utc(2026, 12, 29, 10) }
  let(:walk) { catalogue_walks(supplier).last }
  let(:mira) { older_product(1, title("Mira")) }
  let(:tavi) { older_product(2, title("Tavi")) }
  let(:products) { [ mira, tavi ] }

  around { |example| travel_to(now) { example.run } }

  before do
    walk
    [ 1, 2 ].each { |id| shop_picture(id, 1, seed: id) }
  end

  def title(name) = "Made-up Saga - #{name} | 1:6 Resin Statue | by Nimbus Studio"

  def listing(name, read: true, **attributes)
    id = (@id = (@id || 99) + 1)
    catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 #{name}", id: id, walk: walk, **{ thumbnail_url: card_picture_url(id) }.merge(attributes)).tap { |card| card_picture(card, seed: id) if read && card.thumbnail_url }
  end

  def questions(ids: products.map(&:id), on_offer: [], **options)
    described_class.new(OlderProducts::Classes.new(products, catalogue: OlderProducts::Catalogue.new(supplier), **options), ids: ids, on_offer: on_offer.to_set)
  end

  def pairs(...) = questions(...).products.flat_map { |product| product.questions.map { |question| [ question.shopify_product_id[/\d+\z/].to_i, question.external_id.to_i ] } }

  it "asks about each listing beside a product, in the order the products are given" do
    [ "Harbour Mira", "Winter Mira", "Harbour Tavi" ].each { |name| listing(name) }
    expect(pairs).to eq([ [ 1, 100 ], [ 1, 101 ], [ 2, 102 ] ])
    expect(pairs(ids: [ tavi.id, mira.id ])).to eq([ [ 2, 102 ], [ 1, 100 ], [ 1, 101 ] ])
    found = questions(on_offer: [ tavi.id ])
    expect(found).to have_attributes(size: 3, size_on_offer: 1)
    expect(found.estimate).to eq((3 * described_class::PAIR_COST) + (2 * described_class::REVIEW_COST)).and be_a(BigDecimal)
    expect(found.products.first.questions.first).to have_attributes(product_title: mira.title, card_title: "【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", product_pictures: [ shop_picture_url("1-1") ], card_picture: card_picture_url(100))
  end

  it "takes the CARDS nearest listings, those that fit the title first, and the product's first three pictures" do
    names = %w[Amber Birch Cedar Dune Ember Frost Grove]
    names.each { |name| listing("#{name} Mira") }
    listing("Mira")
    listing("Mira") # A second one that fits, or the product would be clear.
    2.upto(4) { |place| shop_picture(1, place, seed: 10 + place) }
    expect(pairs.map(&:last)).to eq([ 107, 108, 100, 101, 102, 103 ])
    expect(questions.products.first.questions.map(&:product_pictures).uniq).to eq([ [ 1, 2, 3 ].map { |place| shop_picture_url("1-#{place}") } ])
  end

  it "asks nothing about a product that was taken in, or that follows another listing since (#170)" do
    [ "Harbour Mira", "Harbour Tavi" ].each { |name| listing(name) }
    expect(pairs(linked: { "999" => mira.id })).to eq([ [ 2, 101 ] ])
    expect(pairs(linked: { "999" => mira.id }, followed: { mira.id => OlderProducts::Classes::Followed.new(external_id: "999", at: 1.hour.ago) })).to eq([ [ 2, 101 ] ])
  end

  it "asks nothing about a product that is clear, or that a person decided about" do
    listing("Mira")
    listing("Harbour Tavi")
    expect(pairs).to eq([ [ 2, 101 ] ])
    OlderProductDecision.create!(shopify_product_id: tavi.id, product_title: "Another title", vendor: tavi.vendor, kind: "none", decided_by: "anna@example.com", candidates: [])
    expect(pairs).to be_empty
  end

  it "asks nothing without two walks of the catalogue" do
    listing("Harbour Mira")
    CatalogWalk.update_all(completed_at: 60.days.ago)
    expect(pairs).to be_empty
  end

  it "asks only where pictures were read" do
    listing("Harbour Mira", read: false)
    listing("Winter Mira", thumbnail_url: nil)
    listing("Autumn Mira").then { |card| card.update!(thumbnail_url: card_picture_url("new")) }
    expect(pairs).to be_empty
    listing("Spring Mira")
    expect(pairs).to eq([ [ 1, 103 ] ])
    # None of the first three pictures was read; and then there is none at the shop's own server.
    ShopPicture.where(position: 1).update_all(fingerprint: nil, failure: "Http::NotFoundError")
    expect(pairs).to be_empty
    ShopPicture.update_all(fingerprint: print_of(1).to_s, failure: nil, url: "https://pictures.example.com/1.jpg")
    expect(pairs).to be_empty
  end

  it "asks no question twice, and asks again where something it was asked about changed" do
    card = listing("Harbour Mira")
    model_said(mira, card, "no")
    expect(pairs).to be_empty
    card.update!(title: "【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira Licensed")
    expect(pairs).to eq([ [ 1, 100 ] ])
    model_said(mira, card, result: "refused")
    expect(pairs).to be_empty
    stub_const("Ai::Prompts::StatueComparison::VERSION", "2")
    expect(pairs).to eq([ [ 1, 100 ] ])
  end
end
