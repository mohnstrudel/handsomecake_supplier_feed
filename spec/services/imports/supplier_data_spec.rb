require "rails_helper"

# The import layer stands beside the supplier feed, never in it: the
# synchronisation knows nothing of prepared products, and nothing a model
# said reaches the supplier data. Shown with the real pages of the fixtures.
RSpec.describe "The import layer and the supplier data" do
  let(:supplier) { create(:fnc_supplier) }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  def synchronise(name, product: nil)
    data = parse_fnc_product(name)
    yield data if block_given?
    product ||= supplier.products.create!(external_id: fnc_id(name), source_url: fnc_url(name), original_title: data.title, first_seen_at: Time.current, last_seen_at: Time.current)
    Synchronization::ProductPersister.new(product, data).save!
  end

  # The hash of an image file is a fact about the supplier's file and is
  # recorded with it (Images::Download); everything else must stay as it is.
  def supplier_rows(product)
    product.reload
    {
      product: product.attributes, variants: product.variants.order(:id).map(&:attributes),
      images: product.images.order(:id).map { |image| image.attributes.except("sha256", "sha256_at", "updated_at") },
      changes: product.changes_log.order(:id).map(&:attributes), api: Api::V1::ProductSerializer.new(product).as_json
    }
  end

  it "prepares the Messmer listing from what the supplier stated" do
    product = synchronise("messmer").product

    prepared = prepare(product, random: fixed_random(3)).prepared

    expect(prepared.import_key).to eq("fnc:21577")
    expect(prepared.variants.sole).to have_attributes(
      supplier_price_usd: BigDecimal("609"), price_eur: BigDecimal("1520"), cost_per_item_eur: BigDecimal("840.52"), shipping_cost_eur: BigDecimal("250")
    )
    expect(prepared).to have_attributes(
      title: "Elden Ring - Messmer | 1:6 Resin Statue | by Singularity Studio", state: "ready", review_reasons: [], notes: [],
      release_date: (product.release_date >> 3).end_of_month, release_date_basis: "supplier_period", warehouse_location: "In Production"
    )
    expect(prepared.variants.sole).to have_attributes(sku: "singularity-studio-messmer-regular-1-to-6", scale: "1:6", scale_basis: "stated", edition: "Regular")
    expect(prepared.images.count).to eq(product.images.count)
  end

  it "writes nothing into the supplier data, whatever a model says" do
    product = synchronise("messmer").product
    before = supplier_rows(product)

    prepare(product)

    expect(supplier_rows(product)).to eq(before)
  end

  it "does not stand in the way of the next synchronisation" do
    product = synchronise("messmer").product
    prepared = prepare(product).prepared
    removed = product.images.order(:position).last

    result = synchronise("messmer", product: product) do |data|
      data.variants.first.full_price = BigDecimal("649")
      data.images.pop
    end

    expect(result.outcome).to eq(:updated)
    expect(result.changes.map(&:change_type)).to include("price_change")
    expect(ProductImage.where(id: removed.id)).to be_empty
    expect(prepared.reload.title).to be_present
    expect(prepared.images.where(product_image_id: removed.id)).to be_empty

    expect(prepare(prepared).ran).to include("variants", "pricing", "image_review")
    expect(prepared.variants.reload.sole.supplier_price_usd).to eq(BigDecimal("649"))
    expect(prepared.images.reload.count).to eq(product.reload.images.count)
  end

  it "keeps the prepared product when the supplier replaces all variants" do
    product = synchronise("messmer").product
    prepared = prepare(product).prepared
    price = prepared.variants.sole.price_eur

    synchronise("messmer", product: product) { |data| data.variants.first.key = "relisted" }

    expect(prepared.variants.reload.sole.sources).to be_empty
    prepare(prepared)

    expect(prepared.variants.reload.map { |variant| [ variant.variant_key, variant.status ] }).to contain_exactly([ "default", "withdrawn" ], [ "relisted", "active" ])
    expect(prepared.variants.detect(&:withdrawn?).price_eur).to eq(price)
  end

  it "excludes what the listing itself calls an action figure, without asking a model" do
    product = synchronise("naruto_in_stock").product

    prepared = prepare(product).prepared

    expect(prepared.state).to eq("excluded")
    expect(codes(prepared.exclusion_reasons)).to eq(%w[action_figure])
    expect(openai_requests).to be_empty
  end
end
