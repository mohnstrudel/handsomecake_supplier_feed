require "rails_helper"

# What the shop already has of a product that would be created.
RSpec.describe Shopify::ExistingProducts do
  include ShopifyHelpers

  subject(:existing) { described_class.new(client: shopify_client) }

  def queries = shopify_requests.map { |body| body.dig("variables", "query") }
  def shop_with(*products) = stub_shop_references("ShopCatalogue" => shopify_ok(shop_catalogue(products)))
  def variant(sku, id: 1, status: "ACTIVE") = { "id" => "gid://shopify/ProductVariant/#{id}", "sku" => sku, "product" => { "id" => "gid://shopify/Product/#{id}", "title" => "Product #{id}", "status" => status } }

  it "asks for all SKUs at once and counts only the same SKU, whatever its case" do
    stub_shop_references("ExistingVariants" => shopify_ok({ "productVariants" => page([ variant("A-B-regular", id: 1, status: "DRAFT"), variant("a-b-regular-1-to-6", id: 2), variant(nil, id: 3) ]) }))

    expect(existing.with_skus([ "a-b-regular", " ", "a-b-naughty", "a-b-regular" ])).to eq([
      { "sku" => "A-B-regular", "product_id" => "gid://shopify/Product/1", "title" => "Product 1", "status" => "DRAFT" }
    ])
    expect(queries).to eq([ "sku:\"a-b-regular\" OR sku:\"a-b-naughty\"" ])
  end

  it "asks nothing without a SKU, a title or a studio" do
    stub_shop_references

    expect(existing.with_skus([ nil, "" ])).to eq([])
    expect(existing.with_title(" ")).to eq([])
    expect(existing.alike(studio: nil, character: "Messmer")).to eq([])
    expect(existing.alike(studio: "Dragon Studio", character: "?")).to eq([])
    expect(shopify_requests).to be_empty
  end

  it "finds a product with the same title only" do
    shop_with(catalogue_product(1, "Re:Zero - Rem  | 1:6 resin statue"), catalogue_product(2, "Re:Zero - Rem | 1:6 Resin Statue | by X"))

    expect(existing.with_title("Re:Zero - Rem | 1:6 Resin Statue").map { |found| found["product_id"] }).to eq([ "gid://shopify/Product/1" ])
  end

  it "quotes what it searches for" do
    stub_shop_references

    existing.with_skus([ %(the-"best"-\\-statue) ])

    expect(queries).to eq([ %(sku:"the-\\"best\\"-\\\\-statue") ])
  end

  it "finds the products of a studio whose title has every word of the character's name" do
    shop_with(
      catalogue_product(1, "Chainsaw Man - Bomb Girl Reze | Resin Statue | by ANE Studio"), catalogue_product(2, "Chainsaw Man - Power | 1:6 Resin Statue | by ANE Studio"),
      catalogue_product(3, "Smoking Behind the Supermarket with You - Sasaki & Tayama (Chibi) | by ANE Studio", status: "DRAFT"), catalogue_product(4, "Sasaki alone | by ANE Studio")
    )

    expect(existing.alike(studio: "ANE Studio", character: "Reze").map { |found| found["product_id"] }).to eq([ "gid://shopify/Product/1" ])
    expect(existing.alike(studio: "ANE Studio", character: "Sasaki & Tayama").sole).to include(
      "product_id" => "gid://shopify/Product/3", "title" => "Smoking Behind the Supermarket with You - Sasaki & Tayama (Chibi) | by ANE Studio", "status" => "DRAFT",
      "agreed" => a_hash_including("how" => "contains", "words" => %w[sasaki tayama], "whole" => true)
    )
    expect(shopify_requests.map { |body| body["variables"] }).to eq([ { "after" => nil } ])
  end

  # The search before #104 answered with its first ten.
  # The keys of a studio's name are kept for one comparison (#151): the next one, of another studio, starts anew.
  it "works out the shop's studios once per comparison, and compares every product all the same" do
    shop_with(*Array.new(12) { |index| catalogue_product(index + 1, "Saga - #{index.even? ? 'Reze' : 'Power'} | 1:4 Resin Statue | by #{%w[ANE PiJi Hao\ Bo][index % 3]} Studio") })
    worked_out = Hash.new(0)
    allow(Shopify::Likeness).to receive(:studio_keys).and_wrap_original { |original, names| worked_out[names] += 1; original.call(names) }

    expect(existing.alike(studio: "HaoBo", character: "Reze").map { |row| row["product_id"][/\d+/].to_i }).to eq([ 3, 9 ])
    expect(worked_out).to eq([ "HaoBo" ] => 1, [ "ANE Studio" ] => 1, [ "PiJi Studio" ] => 1, [ "Hao Bo Studio" ] => 1)
    expect(existing.alike(studio: "Pi Ji", character: "Power").map { |row| row["product_id"][/\d+/].to_i }).to eq([ 2, 8 ])
    expect(worked_out[[ "PiJi Studio" ]]).to eq(2)
  end

  it "finds every product with the title, however many there are" do
    shop_with(*(1..12).map { |id| catalogue_product(id, "Re:Zero - Rem | 1:6 Resin Statue | by X") })

    expect(existing.with_title("RE:ZERO - Rem | 1:6  Resin Statue | by X").size).to eq(12)
  end

  it "finds a similar product on the second page of the shop's products" do
    pages = {
      nil => shop_catalogue([ catalogue_product(1, "Chainsaw Man - Power | by ANE Studio") ], more: true, cursor: "c1", count: 2),
      "c1" => shop_catalogue([ catalogue_product(2, "Chainsaw Man - Reze | by ANE Studio") ], count: 2)
    }
    stub_shop_references("ShopCatalogue" => ->(variables) { shopify_ok(pages.fetch(variables["after"])) })

    expect(existing.alike(studio: "ANE Studio", character: "Reze").map { |found| found["product_id"] }).to eq([ "gid://shopify/Product/2" ])
  end

  it "gives a product found by its title and as similar once, with both reasons and what agreed, from one reading" do
    shop_with(catalogue_product(1, "Chainsaw Man - Reze | by ANE Studio"), catalogue_product(2, "Chainsaw Man - Bomb Girl Reze | by ANE Studio"))

    found = existing.matches(skus: %w[ane-studio-reze], title: "Chainsaw Man - Reze | by ANE Studio", studio: "ANE Studio", character: "Reze")

    expect(found.map { |match| [ match.product_id, match.basis, match.bases, match.whole?, match.wider? ] }).to eq([
      [ "gid://shopify/Product/1", "title", %w[title similar], true, false ], [ "gid://shopify/Product/2", "similar", %w[similar], true, false ]
    ])
    expect(found.map(&:agreed)).to all(include("studio" => "ANE Studio", "words" => %w[reze]))
    expect(shopify_operations).to eq(%w[ExistingVariants ShopCatalogue])
  end

  it "marks what only the wider rule finds" do
    shop_with(catalogue_product(1, "Spy x Family - Yor | 1:4 Resin Statue | by AstralSpirit Studio"))

    found = existing.matches(skus: [], title: "Spy x Family - Yor Forger", studio: "AstralSpirit Studio", character: "Yor Forger").sole

    expect(found).to have_attributes(basis: "similar", whole?: false, wider?: true, titled?: false)
  end

  it "raises where the shop has more variants with the SKUs than one answer holds" do
    stub_shop_references("ExistingVariants" => shopify_ok({ "productVariants" => page([ variant("a") ], more: true, cursor: "c") }))

    expect { existing.with_skus([ "a" ]) }.to raise_error(Shopify::NotReadError, "The shop has more variants with these SKUs than one answer holds: they were not read.") { |error|
      expect(error.code).to eq("skus_not_read")
    }
  end

  it "raises for an answer that has no list, or does not say whether there are more" do
    [ nil, { "pageInfo" => { "hasNextPage" => false } }, { "nodes" => [] }, { "nodes" => [], "pageInfo" => {} } ].each do |answer|
      stub_shop_references("ExistingVariants" => shopify_ok({ "productVariants" => answer }))

      expect { existing.with_skus([ "a" ]) }.to raise_error(Shopify::NotReadError, "The shop's answer does not say completely which variants have these SKUs: they were not read.")
    end
  end

  it "raises where the shop's products were not read completely: never an empty answer" do
    stub_shop_references("ShopCatalogue" => shopify_ok(shop_catalogue([ catalogue_product(1, "Chainsaw Man - Power | by ANE Studio") ], count: 2)))

    expect { existing.with_title("Any") }.to raise_error(Shopify::NotReadError, /not read completely/)
    expect { existing.alike(studio: "ANE Studio", character: "Reze") }.to raise_error(Shopify::NotReadError, /not read completely/)
  end

  it "asks with the studio and the character of the listings beside the prepared ones" do
    listing = create(:product, studio: "LingYue Studio", character: "Gear 4 Tankman Luffy")
    prepared = create(:prepared_product, title: "One Piece - Monkey D. Luffy", studio: "LingYue", character: "Monkey D. Luffy", supplier_product: listing)

    asked = described_class.asked(prepared.reload, skus: %w[a], vendor: "Ling Yue Studio")
    expect(asked).to eq(
      skus: %w[a], title: "One Piece - Monkey D. Luffy", studio: "Ling Yue Studio", character: "Monkey D. Luffy",
      studios: [ "LingYue", "LingYue Studio" ], names: [ [ "Gear 4 Tankman Luffy", "listing" ] ], own: nil
    )
    expect(described_class.asked(prepared, skus: [], vendor: nil)).to include(studio: "LingYue")

    prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7", origin: "existing", linked_by: "owner@example.com")
    expect(described_class.asked(prepared.reload, skus: [], vendor: nil)).to include(own: "gid://shopify/Product/7")
  end

  # That a new product is listed at once is assumed: what the import knows it created is looked for.
  describe "a product the import created a moment ago" do
    def created(id, origin: "created", at: 59.minutes.ago)
      create(:prepared_product).create_shop_product!(shopify_product_id: "gid://shopify/Product/#{id}", origin: origin, linked_by: "scheduled run", created_at: at)
    end
    def asked(own: nil) = existing.matches(skus: [], title: "Any", studio: "ANE Studio", character: "Reze", own: own)

    before { shop_with(catalogue_product(1, "Chainsaw Man - Power | by ANE Studio")) }

    it "makes the reading incomplete where the list lacks it, and names it" do
      created(1)
      created(8)

      message = "The shop's products were not read completely: gid://shopify/Product/8, which the import created within the last hour, is not in the list. " \
                "If it was deleted in the shop, this ends an hour after the creation."
      expect { asked }.to raise_error(Shopify::NotReadError, message) { |error| expect(error.code).to eq("shop_not_read") }
      expect { existing.with_title("Any") }.to raise_error(Shopify::NotReadError)
      expect { existing.alike(studio: "ANE Studio", character: "Reze") }.to raise_error(Shopify::NotReadError)

      created(9)
      expect { described_class.new(client: shopify_client).with_title("Any") }.to raise_error(Shopify::NotReadError, %r{Product/8, gid://shopify/Product/9, which .* are not in the list\. If they were})
    end

    it "is not missed where it is the product's own, is older than an hour, was the shop's before, or is created while the list is read" do
      created(8)
      stub_shop_references("ShopCatalogue" => ->(_) { created(9) && shopify_ok(shop_catalogue([ catalogue_product(1, "Chainsaw Man - Power | by ANE Studio") ])) })
      expect(asked(own: "gid://shopify/Product/8")).to eq([])
      expect { asked }.to raise_error(Shopify::NotReadError, %r{: gid://shopify/Product/8, which})
      shop_with(catalogue_product(1, "Chainsaw Man - Power | by ANE Studio"))

      ShopProduct.where(shopify_product_id: %w[gid://shopify/Product/8 gid://shopify/Product/9]).update_all(created_at: 61.minutes.ago)
      created(10, origin: "existing")
      expect(described_class.new(client: shopify_client).with_title("Any")).to eq([])
    end
  end

  it "reads a match recorded before #104 as one the rule of then found" do
    row = { "product_id" => "gid://shopify/Product/1", "title" => "A", "status" => "ACTIVE", "basis" => "similar", "sku" => nil, "bases" => %w[similar], "skus" => [] }

    expect(described_class::Match.recorded(row)).to have_attributes(agreed: nil, whole?: true, wider?: false)
    expect(described_class::Match.recorded(row.merge("agreed" => { "whole" => false }))).to have_attributes(whole?: false, wider?: true)
    expect(described_class::Match.recorded(row.merge("basis" => "title", "agreed" => { "whole" => false }))).to have_attributes(wider?: false)
  end

  it "only reads" do
    stub_shop_references
    existing.with_skus([ "a" ])
    existing.with_title("A")
    existing.alike(studio: "S", character: "Rem Ram")

    expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq(%w[query])
  end
end
