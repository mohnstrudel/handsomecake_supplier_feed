require "rails_helper"

# The shop's franchises in the directory.
RSpec.describe Franchises::ShopSync do
  include ShopifyHelpers

  let(:directory) { Franchises::Directory.new }

  def entries
    stub_shop_references
    Shopify::References.refresh!(client: shopify_client)
    Shopify::References.new.entries("franchise")
  end

  it "takes the shop's franchises in as confirmed, with the shop's entry" do
    result = described_class.new.call(entries)

    expect(result).to have_attributes(linked: 3, created: 3, duplicates: [])
    expect(Franchise.order(:name).map { |franchise| [ franchise.name, franchise.status, franchise.origin, franchise.shopify_metaobject_id ] }).to eq([
      [ "Deathnote", "confirmed", "shop", "gid://shopify/Metaobject/103" ],
      [ "Elden Ring", "confirmed", "shop", "gid://shopify/Metaobject/101" ],
      [ "Re:Zero", "confirmed", "shop", "gid://shopify/Metaobject/102" ]
    ])
  end

  it "confirms a proposal that names a franchise of the shop, keeps its spelling and learns the shop's" do
    proposal = directory.register(name: "Death Note", origin: "model", status: "proposed")

    result = described_class.new.call(entries)

    expect(proposal.reload).to have_attributes(name: "Death Note", status: "confirmed", origin: "model", shopify_metaobject_id: "gid://shopify/Metaobject/103")
    expect(result.changed_ids).to include(proposal.id)
    expect(directory.find("Deathnote")).to eq(proposal)
    expect(Franchise.count).to eq(3)
  end

  it "changes nothing the second time" do
    described_class.new.call(entries)

    expect(described_class.new.call(entries)).to have_attributes(linked: 0, created: 0, changed_ids: [])
  end

  it "uses the first of two entries with one name and reports the other" do
    rows = entries + [ ShopReference.new(kind: "entry", reference_type: "franchise", shop_id: "gid://shopify/Metaobject/999", handle: "elden-ring-1", name: "Elden Ring", name_key: "eldenring") ]

    result = described_class.new.call(rows)

    expect(result.duplicates).to eq([ "Elden Ring" ])
    expect(directory.find("Elden Ring").shopify_metaobject_id).to eq("gid://shopify/Metaobject/101")
  end

  describe Shopify::ReferenceSync do
    let(:supplier) { create(:fnc_supplier) }

    before do
      seed_ai_prices
      store_rate
      stub_openai_pipeline
    end

    it "lets a product go on that waited for its franchise to be confirmed" do
      listing = supplier_listing(supplier: supplier, original_title: "Elden Ring Messmer 1/6 Scale Statue", franchise: "Elden Ring", character: "Messmer", studio: "Dragon Studio", scale: "1:6")
      prepared = prepare(listing).prepared
      expect(codes(prepared.open_review_reasons)).to eq(%w[franchise_unconfirmed])
      WebMock.reset!

      result = read_shop_references

      expect(result.products_refreshed).to eq(1)
      expect(prepared.reload).to have_attributes(state: "ready", eligibility: "eligible")
      expect(prepared.franchise).to have_attributes(status: "confirmed", shopify_metaobject_id: "gid://shopify/Metaobject/101")
    end
  end
end
