require "rails_helper"

# How a product the shop already has comes to the import: found by a query,
# linked by a decision.
RSpec.describe Shopify::ProductLinks do
  include ShopifyHelpers

  let(:supplier) { create(:fnc_supplier) }
  let(:title) { "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio" }
  let(:by) { "owner@example.com" }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  def prepared_product(**changes)
    listing = supplier_listing(
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6", **changes
    )
    prepared = prepare(listing).prepared
    read_shop_references
    prepared.reload
  end

  def product(id, name = title, status: "ACTIVE") = catalogue_product(id, name, vendor: "Dragon Studio", status: status)

  # A shop with these products under the title, and these of the studio.
  def links(same: [], of_studio: same, skus: [], one: nil)
    stub_shop_references(
      "ExistingVariants" => shopify_ok({ "productVariants" => { "nodes" => skus } }),
      "ShopCatalogue" => shopify_ok(shop_catalogue((same + of_studio).uniq)),
      "ExistingProduct" => shopify_ok({ "product" => one })
    )
    shopify_requests.clear
    described_class.new(existing: Shopify::ExistingProducts.new(client: shopify_client))
  end

  describe "a proposal" do
    # Prepared before the stand-in shop of an example is set up.
    let!(:prepared) { prepared_product }

    it "is empty when the shop has nothing like the product" do
      expect(links.proposal(prepared)).to have_attributes(matches: [], taken: [], certain: nil)
      expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq(%w[query])
    end

    it "is certain when exactly one product of the shop has the whole title" do
      similar = product(8, "Elden Ring - Messmer the Impaler | Resin Statue | by Dragon Studio")
      proposal = links(same: [ product(7) ], of_studio: [ product(7), similar ]).proposal(prepared)

      expect(proposal.matches.map { |match| [ match.product_id, match.basis ] }).to eq([ [ "gid://shopify/Product/7", "title" ], [ "gid://shopify/Product/8", "similar" ] ])
      expect(proposal.certain).to have_attributes(product_id: "gid://shopify/Product/7", basis: "title", title: title, status: "ACTIVE")
    end

    # The owner, 2026-12-09: a SKU names studio and character, and a studio
    # makes more than one statue of a character.
    it "is not certain when a product of the shop has the SKU and another title: a person decides" do
      variant = { "id" => "gid://shopify/ProductVariant/1", "sku" => "DRAGON-STUDIO-MESSMER", "product" => product(5, "Messmer, the big one", status: "DRAFT") }
      proposal = links(skus: [ variant ]).proposal(prepared)

      expect(proposal.matches.sole).to have_attributes(product_id: "gid://shopify/Product/5", basis: "sku", sku: "DRAGON-STUDIO-MESSMER", bases: %w[sku])
      expect(proposal.certain).to be_nil
    end

    it "is certain when the product with the SKU has the whole title as well" do
      variant = { "id" => "gid://shopify/ProductVariant/1", "sku" => "dragon-studio-messmer", "product" => product(7) }
      proposal = links(same: [ product(7) ], skus: [ variant ]).proposal(prepared)

      expect(proposal.matches.sole).to have_attributes(basis: "sku", bases: %w[sku title similar])
      expect(proposal.certain).to have_attributes(product_id: "gid://shopify/Product/7", basis: "sku")
    end

    it "is not certain when the shop has the title twice, or the SKU on one product and the title on another" do
      expect(links(same: [ product(7), product(8) ]).proposal(prepared).certain).to be_nil

      variant = { "id" => "gid://shopify/ProductVariant/1", "sku" => "dragon-studio-messmer", "product" => product(5, "Another") }
      proposal = links(same: [ product(7) ], skus: [ variant ]).proposal(prepared)
      expect(proposal.matches.map(&:basis)).to eq(%w[sku title])
      expect(proposal.certain).to be_nil
    end

    it "is never certain for a product that only names the same character: a person decides" do
      proposal = links(of_studio: [ product(8, "Elden Ring - Messmer the Impaler | Resin Statue | by Dragon Studio") ]).proposal(prepared)

      expect(proposal.matches.sole).to have_attributes(basis: "similar", titled?: false)
      expect(proposal.certain).to be_nil
    end

    # #104: only the wider rule finds it.
    it "is never certain for a product whose shorter or longer name agrees: a person decides" do
      prepared.update_columns(character: "Messmer the Impaler of the Shadow")
      proposal = links(of_studio: [ product(8, "Elden Ring - Messmer | Resin Bust | by Dragon Studio") ]).proposal(prepared.reload)

      expect(proposal.matches.sole).to have_attributes(basis: "similar", wider?: true, titled?: false)
      expect(proposal.certain).to be_nil
    end

    it "does not offer a product another prepared product is linked to" do
      other = prepare(supplier_listing(supplier: supplier, original_title: "Elden Ring Malenia 1/4 Scale Statue", franchise: "Elden Ring", character: "Malenia", studio: "Dragon Studio", scale: "1:4")).prepared
      Imports::Decisions.new(other, by: by).link_shop_product("7")
      proposal = links(same: [ product(7) ]).proposal(prepared)

      expect(proposal).to have_attributes(taken: [ "gid://shopify/Product/7" ], certain: nil)
    end

    it "does not offer a product a person said is another statue" do
      Imports::Decisions.new(prepared, by: by).declare_other_statue("7", basis: "title")
      proposal = links(same: [ product(7) ]).proposal(prepared)

      expect(proposal).to have_attributes(others: [ "gid://shopify/Product/7" ], taken: [], certain: nil)
    end
  end

  describe "another statue" do
    let!(:prepared) { prepared_product }

    it "is said of a product the shop finds for this one, with what it was found by and its SKUs, and changes nothing in the shop" do
      variant = { "id" => "gid://shopify/ProductVariant/1", "sku" => "DRAGON-STUDIO-MESSMER", "product" => product(5, "Messmer, the big one", status: "DRAFT") }

      expect(links(skus: [ variant ]).declare_other_statue(prepared, "5", by: by)).to be(true)

      expect(prepared.reload.other_statues.sole).to have_attributes(
        shopify_product_id: "gid://shopify/Product/5", title: "Messmer, the big one", basis: "sku", skus: %w[DRAGON-STUDIO-MESSMER], decided_by: by
      )
      expect(prepared.decisions.sole.action).to eq("declare_other_statue")
      expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq(%w[query])
    end

    it "is not said of a product the shop does not find for this one: it stands in nobody's way" do
      expect { links(one: product(9, "Something else")).declare_other_statue(prepared, "9", by: by) }.to raise_error(
        Imports::Error, "The shop finds no product gid://shopify/Product/9 for this one: there is nothing to tell apart."
      )
      expect(OtherStatue.count).to eq(0)
    end

    it "is said of a match that was read before without asking the shop again" do
      match = Shopify::ExistingProducts::Match.recorded(
        "product_id" => "gid://shopify/Product/8", "title" => "Messmer", "status" => "ACTIVE", "basis" => "similar", "sku" => nil, "bases" => %w[similar], "skus" => []
      )
      shopify_requests.clear

      expect(described_class.declare_other_statue(prepared, match, by: by)).to be(true)
      expect(prepared.reload.other_statues.sole).to have_attributes(shopify_product_id: "gid://shopify/Product/8", basis: "similar", skus: [])
      expect(shopify_requests).to be_empty
    end
  end

  describe "a link" do
    # Prepared before the stand-in shop of an example is set up.
    let!(:prepared) { prepared_product }

    it "is made for what is certain, as a logged decision, and changes nothing in the shop" do
      service = links(same: [ product(7) ])

      expect(service.link_certain(service.proposal(prepared), by: by)).to be(true)

      expect(prepared.reload.shop_product).to have_attributes(shopify_product_id: "gid://shopify/Product/7", origin: "existing", basis: "title", title: title, linked_by: by)
      expect(prepared.decisions.sole).to have_attributes(action: "link_shop_product", decided_by: by)
      expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq(%w[query])
    end

    it "is not made for what is not certain" do
      service = links(of_studio: [ product(8, "Elden Ring - Messmer the Impaler | Resin Statue | by Dragon Studio") ])

      expect(service.link_certain(service.proposal(prepared), by: by)).to be(false)
      expect(ShopProduct.count).to eq(0)
    end

    it "is made by a person's word for a product the shop has, with the reason it was found for" do
      similar = product(8, "Elden Ring - Messmer the Impaler | Resin Statue | by Dragon Studio")
      service = links(of_studio: [ similar ], one: similar)

      expect(service.link(prepared, "8", by: by)).to be(true)
      expect(prepared.reload.shop_product).to have_attributes(shopify_product_id: "gid://shopify/Product/8", basis: "similar", title: similar["title"])
      expect(shopify_requests.first["variables"]).to eq("id" => "gid://shopify/Product/8")
    end

    it "is made by a person's word also for a product nothing pointed at" do
      service = links(one: product(9, "Something else entirely"))

      service.link(prepared, "gid://shopify/Product/9", by: by)

      expect(prepared.reload.shop_product).to have_attributes(basis: "manual", title: "Something else entirely")
    end

    it "is not made to a product the shop does not have" do
      expect { links.link(prepared, "9", by: by) }.to raise_error(Imports::Error, "The shop has no product gid://shopify/Product/9.")
      expect(ShopProduct.count).to eq(0)
    end
  end
end
