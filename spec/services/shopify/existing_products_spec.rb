require "rails_helper"

# What the shop already has of a product that would be created.
RSpec.describe Shopify::ExistingProducts do
  include ShopifyHelpers

  subject(:existing) { described_class.new(client: shopify_client) }

  def queries = shopify_requests.map { |body| body.dig("variables", "query") }
  def variant(sku, id: 1, status: "ACTIVE") = { "id" => "gid://shopify/ProductVariant/#{id}", "sku" => sku, "product" => { "id" => "gid://shopify/Product/#{id}", "title" => "Product #{id}", "status" => status } }
  def product(id, title, status: "ACTIVE") = { "id" => "gid://shopify/Product/#{id}", "title" => title, "status" => status }

  it "asks for all SKUs at once and counts only the same SKU, whatever its case" do
    stub_shop_references("ExistingVariants" => shopify_ok({ "productVariants" => { "nodes" => [ variant("A-B-regular", id: 1, status: "DRAFT"), variant("a-b-regular-1-to-6", id: 2), variant(nil, id: 3) ] } }))

    expect(existing.with_skus([ "a-b-regular", " ", "a-b-naughty", "a-b-regular" ])).to eq([
      { "sku" => "A-B-regular", "product_id" => "gid://shopify/Product/1", "title" => "Product 1", "status" => "DRAFT" }
    ])
    expect(queries).to eq([ "sku:\"a-b-regular\" OR sku:\"a-b-naughty\"" ])
  end

  it "asks nothing without a SKU, a title or a studio" do
    stub_shop_references

    expect(existing.with_skus([ nil, "" ])).to eq([])
    expect(existing.with_title(" ")).to eq([])
    expect(existing.of_studio_with(studio: nil, character: "Messmer")).to eq([])
    expect(existing.of_studio_with(studio: "Dragon Studio", character: "?")).to eq([])
    expect(shopify_requests).to be_empty
  end

  it "finds a product with the same title only" do
    stub_shop_references("ExistingProducts" => shopify_ok({ "products" => { "nodes" => [ product(1, "Re:Zero - Rem  | 1:6 resin statue"), product(2, "Re:Zero - Rem | 1:6 Resin Statue | by X") ] } }))

    expect(existing.with_title("Re:Zero - Rem | 1:6 Resin Statue").map { |found| found["product_id"] }).to eq([ "gid://shopify/Product/1" ])
  end

  it "quotes what it searches for" do
    stub_shop_references

    existing.with_title(%(The "Best" \\ Statue))

    expect(queries).to eq([ %(title:"The \\"Best\\" \\\\ Statue") ])
  end

  it "finds the products of a studio whose title has every word of the character's name" do
    stub_shop_references("ExistingProducts" => shopify_ok({ "products" => { "nodes" => [
      product(1, "Chainsaw Man - Bomb Girl Reze | Resin Statue | by ANE Studio"), product(2, "Chainsaw Man - Power | 1:6 Resin Statue | by ANE Studio"),
      product(3, "Smoking Behind the Supermarket with You - Sasaki & Tayama (Chibi) | by ANE Studio", status: "DRAFT"), product(4, "Sasaki alone | by ANE Studio")
    ] } }))

    expect(existing.of_studio_with(studio: "ANE Studio", character: "Reze").map { |found| found["product_id"] }).to eq([ "gid://shopify/Product/1" ])
    expect(existing.of_studio_with(studio: "ANE Studio", character: "Sasaki & Tayama")).to eq([
      { "product_id" => "gid://shopify/Product/3", "title" => "Smoking Behind the Supermarket with You - Sasaki & Tayama (Chibi) | by ANE Studio", "status" => "DRAFT" }
    ])
    expect(queries).to eq([ "vendor:\"ANE Studio\" AND \"reze\"", "vendor:\"ANE Studio\" AND \"sasaki\"" ])
  end

  it "only reads" do
    stub_shop_references
    existing.with_skus([ "a" ])
    existing.with_title("A")
    existing.of_studio_with(studio: "S", character: "Rem Ram")

    expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq(%w[query])
  end
end
