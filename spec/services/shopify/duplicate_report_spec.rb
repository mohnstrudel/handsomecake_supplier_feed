require "rails_helper"

# Which products of the import the shop may have twice (#104): one reading
# of the shop, three lists, and nothing written.
RSpec.describe Shopify::DuplicateReport do
  include ShopifyHelpers

  let(:by) { "owner@example.com" }
  let(:yor) { catalogue_product(10_220_666_159_433, "Spy x Family - Yor | 1:4 Resin Statue | by AstralSpirit Studio") }
  let(:yor_forger) { catalogue_product(10_621_512_515_913, "Spy x Family - Yor Forger | 1:4 Resin Statue | by AstralSpirit Studio", status: "DRAFT") }
  let(:reze) { catalogue_product(3, "Chainsaw Man - Reze | 1:4 Resin Statue | by ANE Studio") }
  let(:bomb_girl) { catalogue_product(4, "Chainsaw Man - Bomb Girl Reze | Resin Statue | by ANE Studio") }
  let(:leon) { catalogue_product(5, "Resident Evil Requiem - Leon & Grace | 1:4 Resin Statue | by Aries Force Studio") }

  def prepared(studio, character, title, state: "ready")
    create(:prepared_product, state: state, studio: studio, character: character, title: title, supplier_product: create(:product, studio: studio, character: character))
  end

  def linked(product, origin, prepared)
    prepared.create_shop_product!(shopify_product_id: product["id"], title: product["title"], origin: origin, linked_by: origin == "created" ? Imports::Automation::BY : by,
                                  created_at: Time.utc(2026, 12, 21, 23, 30))
    prepared
  end

  def report(*products)
    stub_shop_references("ShopCatalogue" => shopify_ok(shop_catalogue(products)))
    described_class.new(client: shopify_client).call
  end

  def pairs(result, list) = result.in_list(list).map { |row| [ row.prepared.id, row.match.product_id, row.new? ] }

  it "names the created, the linked and the ready products the shop has another one of, without their own, from one reading" do
    created = linked(yor_forger, "created", prepared("AstralSpirit Studio", "Yor Forger", yor_forger["title"]))
    existing = linked(reze, "existing", prepared("ANE Studio", "Reze", reze["title"], state: "review"))
    ready = prepared("Aries Force Studio", "Leon S. Kennedy & Grace Ashcroft", "Resident Evil - Leon S. Kennedy & Grace Ashcroft | by Aries Force Studio")
    prepared("ANE Studio", "Power", "Chainsaw Man - Power | by ANE Studio")
    prepared("ANE Studio", "Reze", "Chainsaw Man - Reze | by ANE Studio", state: "review")

    result = report(yor, yor_forger, reze, bomb_girl, leon)

    expect(pairs(result, "created")).to eq([ [ created.id, yor["id"], true ] ])
    expect(pairs(result, "existing")).to eq([ [ existing.id, bomb_girl["id"], false ] ])
    expect(pairs(result, "unlinked")).to eq([ [ ready.id, leon["id"], true ] ])
    expect(result.looked_at).to eq(4)
    expect(shopify_operations).to eq(%w[ShopCatalogue])
  end

  it "sends queries only and writes no row" do
    linked(yor_forger, "created", prepared("AstralSpirit Studio", "Yor Forger", yor_forger["title"]))
    rows = -> { [ ShopProduct, OtherStatue, ShopPush, ImportDecision, PreparedProduct ].map { |model| model.order(:id).map(&:attributes) } }

    expect { report(yor, yor_forger) }.not_to change(&rows)
    expect(shopify_requests.flat_map { |body| Shopify::Document.operations(body["query"]) }.uniq).to eq(%w[query])
  end

  it "says what agreed, whether the rule before found it, who linked it and what a person said" do
    created = linked(yor_forger, "created", prepared("AstralSpirit Studio", "Yor Forger", yor_forger["title"]))
    existing = linked(reze, "existing", prepared("ANE Studio", "Reze", reze["title"]))
    Imports::Decisions.new(existing, by: by).declare_other_statue(bomb_girl["id"], title: bomb_girl["title"], basis: "similar")

    text = described_class.text(report(yor, yor_forger, bomb_girl))

    expect(text).to include(
      "Created by the import, and the shop has another product like it (1):",
      "Prepared product #{created.id} (supplier product #{created.supplier_product.id}), ready: #{yor_forger['title']}",
      "its product:  #{yor_forger['id']} (draft), linked by scheduled run on 2026-12-22",
      "another:      #{yor['id']} (active) \"#{yor['title']}\"",
      "new: Agreed: the studio \"AstralSpirit Studio\" (the shop's vendor); every word of the shop's name is in the character \"Yor Forger\" (\"yor\").",
      "its product:  #{reze['id']} (not in the shop any more), linked by #{by} on 2026-12-22",
      "as before: Agreed: the studio \"ANE Studio\"", "#{by} said it is another statue",
      "Without a link, and the shop has a product like it: its creation stops unless a person said that one is another statue (0):\n  none",
      "2 prepared products looked at. Pairs: 1 created, 1 existing, 0 unlinked; of these 1 new (only the rule of #104 finds them) and 1 said to be another statue.\nNothing was written."
    )
  end

  it "takes the vendor from the shop's entry, as a plan does: what the rule before found is not called new" do
    read_shop_references
    type = ShopReference.find_by!(kind: "entry", name: "Dragon Studio").reference_type
    Shopify::References.add_entry(type: type, shop_id: "gid://shopify/Metaobject/209", handle: "hao-bo-studio", name: "HaoBo Studio")
    ours = prepared("Hao Bo Studio", "Chun Li", "Street Fighter - Chun Li | by Hao Bo Studio")
    theirs = catalogue_product(7, "Street Fighter - Chun Li | 1:4 Resin Statue | by HaoBo Studio")

    expect(pairs(report(theirs), "unlinked")).to eq([ [ ours.id, theirs["id"], false ] ])
  end

  it "names a product with the same title, whatever its studio" do
    prepared("AstralSpirit Studio", "Yor Forger", yor_forger["title"])

    text = described_class.text(report(yor_forger.merge("vendor" => "HandsomeCake Goodies", "title" => yor_forger["title"].upcase), leon))

    expect(text).to include("in the shop:  #{yor_forger['id']} (draft)", "as before: The same title. Agreed: the studio")
  end

  it "raises where the shop was not read completely: no list is shorter than it should be" do
    stub_shop_references("ShopCatalogue" => shopify_ok(shop_catalogue([ yor ], count: 2)))

    expect { described_class.new(client: shopify_client).call }.to raise_error(Shopify::Error, /not read completely/)
  end
end
