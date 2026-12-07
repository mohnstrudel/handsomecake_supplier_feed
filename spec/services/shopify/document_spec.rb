require "rails_helper"

RSpec.describe Shopify::Document do
  it "recognises a query, named or not" do
    expect(described_class.operations("query InspectShop { shop { name } }")).to eq(%w[query])
    expect(described_class.operations("{ shop { name } }")).to eq(%w[query])
    expect(described_class.operations("  query($id: ID!) {\n  product(id: $id) { title }\n}")).to eq(%w[query])
  end

  it "recognises a mutation and a subscription wherever they stand" do
    expect(described_class.operations("mutation { productDelete(input: { id: \"gid://shopify/Product/1\" }) { deletedProductId } }")).to eq(%w[mutation])
    expect(described_class.operations("query A { shop { name } }\nmutation B { tagsAdd(id: \"1\", tags: [\"x\"]) { node { id } } }")).to eq(%w[query mutation])
    expect(described_class.operations("fragment F on Shop { name }\nmutation M { x }")).to eq(%w[mutation])
    expect(described_class.operations("subscription { events }")).to eq(%w[subscription])
    expect(described_class.operations("#comment\n\tMUTATION { x }")).to eq(%w[query])
  end

  it "is not misled by the word inside the document" do
    document = <<~GRAPHQL
      # mutation { this is a comment }
      query Search($term: String = "mutation {") {
        products(query: "mutation subscription", first: 1) { nodes { mutation subscription } }
        metafield(key: """
          mutation { block string }
        """) { value }
      }
      fragment mutationFields on Product { id }
    GRAPHQL

    expect(described_class.operations(document)).to eq(%w[query])
    expect(described_class.read_only?(document)).to be(true)
  end

  it "calls only a document of queries read-only" do
    expect(described_class.read_only?("query { shop { name } }")).to be(true)
    expect(described_class.read_only?("query { a }\nquery B { b }")).to be(true)
    expect(described_class.read_only?("query { a }\nmutation { b }")).to be(false)
    expect(described_class.read_only?("mutation { b }")).to be(false)
    expect(described_class.read_only?("")).to be(false)
    expect(described_class.read_only?(nil)).to be(false)
    expect(described_class.read_only?("fragment F on Shop { name }")).to be(false)
  end

  it "reads the name of the operation" do
    expect(described_class.name("query InspectShop { shop { name } }")).to eq("InspectShop")
    expect(described_class.name("# first\n  mutation Publish($id: ID!) { x }")).to eq("Publish")
    expect(described_class.name("{ shop { name } }")).to be_nil
  end

  it "finds every inspection document to be a named query" do
    Shopify::Inspection::QUERIES.each do |key, document|
      expect(described_class.read_only?(document)).to be(true), "#{key} is not read-only"
      expect(described_class.name(document)).to start_with("Inspect")
    end
  end
end
