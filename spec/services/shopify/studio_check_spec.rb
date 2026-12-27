require "rails_helper"

# What the shop has of a studio, read anew before the scheduled run creates its entry (#159).
RSpec.describe Shopify::StudioCheck do
  let(:type) { "vendor_manufacturer" }
  let(:shop) { WritableShop.new(self) }

  before do
    shop
    Shopify::ReferenceSync.call(client: shopify_client)
    shopify_requests.clear
  end

  def check(name) = described_class.call(client: shopify_client, type: type, name: name)
  def stored = Shopify::References.latest.entries(type).map(&:name)

  it "finds nothing for a new studio, stores nothing, and sends one query" do
    before = stored

    expect(check("Wonder Moon Studio")).to eq([])
    expect(stored).to eq(before)
    expect(shopify_operations).to eq(%w[PushEntries])
  end

  it "finds the studio, and one that may be it, and the next plan knows them" do
    shop.add_entry(type, "Wonder-Moon Studio")
    shop.add_entry(type, "Wonder Mon Studio")
    shop.add_entry(type, "Silver Otter Studio")

    expect(check("Wonder Moon Studio")).to eq([ "Wonder-Moon Studio", "Wonder Mon Studio" ])
    expect(stored).to include("Wonder-Moon Studio", "Wonder Mon Studio").and(satisfy { |names| names.exclude?("Silver Otter Studio") })
    # Asked again, it stores nothing twice.
    expect { check("Wonder Moon Studio") }.not_to change(ShopReference, :count)
  end

  it "takes an entry another process stored in between as known" do
    shop.add_entry(type, "Wonder-Moon Studio")
    described_class.call(client: shopify_client, type: type, name: "Wonder Moon Studio")
    allow(ShopReference).to receive(:find_by).and_return(nil)

    expect { expect(check("Wonder Moon Studio")).to eq([ "Wonder-Moon Studio" ]) }.not_to change(ShopReference, :count)
  end

  it "calls a stored entry what the shop calls it now" do
    row = ShopReference.find_by!(reference_type: type, name: "Dragon Studio")
    entry = ShopifyHelpers.entry(row.shop_id.split("/").last, "silver-otter", "Silver Otter")
    shop.respond("PushEntries", shopify_ok({ "metaobjects" => ShopifyHelpers.page([ entry ]) }))

    expect(check("Silver Otter Studio")).to eq([ "Silver Otter" ])
    expect(row.reload).to have_attributes(name: "Silver Otter", name_key: "silverotter", handle: "silver-otter")
    expect(Shopify::References.latest.studios_alike("Silver Otters").map { |found, why| [ found.name, why ] }).to eq([ [ "Silver Otter", "one letter is different" ] ])
  end

  it "reads every page, and is no answer where the list does not end" do
    pages = { nil => [ "Dragon Studio", true ], "c1" => [ "Wonder Moon", false ] }
    shop.respond("PushEntries") do |variables|
      name, more = pages.fetch(variables["after"])
      shopify_ok({ "metaobjects" => ShopifyHelpers.page([ ShopifyHelpers.entry(name.size + 9000, name.parameterize, name) ], more: more, cursor: "c1") })
    end
    expect(check("Wonder Moon Studio")).to eq([ "Wonder Moon" ])

    shop.respond("PushEntries", shopify_ok({ "metaobjects" => { "nodes" => [ ShopifyHelpers.entry(1, "a", "Wonder Moon") ], "pageInfo" => nil } }))
    expect { check("Wonder Moon Studio") }.to raise_error(Shopify::EntryReading::Incomplete, "came without its end")
  end
end
