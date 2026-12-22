require "rails_helper"

# Every product of the shop, read completely or not at all (#104).
RSpec.describe Shopify::Catalogue do
  include ShopifyHelpers

  subject(:catalogue) { described_class.new(client: shopify_client) }

  let(:messmer) { catalogue_product(1, "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio") }
  let(:malenia) { catalogue_product(2, "Elden Ring - Malenia | 1:6 Resin Statue | by Dragon Studio", status: "DRAFT") }

  def answer(...) = stub_shopify(shopify_ok(shop_catalogue(...)))
  def incomplete(why) = raise_error(Shopify::NotReadError, /\AThe shop's products were not read completely: #{why}/)

  it "follows the pages to the last one and joins them, drafts included" do
    stub_shopify(shopify_ok(shop_catalogue([ messmer ], more: true, cursor: "c1", count: 2)), shopify_ok(shop_catalogue([ malenia ], count: 2)))

    expect(catalogue.products.map(&:to_h)).to eq([
      { id: "gid://shopify/Product/1", title: messmer["title"], vendor: "Dragon Studio", status: "ACTIVE" },
      { id: "gid://shopify/Product/2", title: malenia["title"], vendor: "Dragon Studio", status: "DRAFT" }
    ])
    expect(shopify_requests.map { |body| body["variables"] }).to eq([ { "after" => nil }, { "after" => "c1" } ])
  end

  it "reads once: a second call sends nothing" do
    answer([ messmer ])

    expect(catalogue.products).to be(catalogue.products).and be_frozen
    expect(shopify_operations).to eq(%w[ShopCatalogue])
  end

  it "asks a query, in a fixed order, and searches for nothing" do
    expect(Shopify::Document.operations(described_class::QUERY)).to eq(%w[query])
    expect(described_class::QUERY).to include("sortKey: ID", "first: 250", "productsCount(limit: null)")
    expect(described_class::QUERY).not_to include("query:")
  end

  it "is empty for a shop that has no product" do
    answer([])
    expect(catalogue.products).to eq([])
  end

  it "raises for an answer without a list of products, or that does not say whether there are more" do
    [ {}, { "products" => nil }, { "products" => { "pageInfo" => { "hasNextPage" => false } } } ].each do |data|
      stub_shopify(shopify_ok(data))
      expect { described_class.new(client: shopify_client).products }.to incomplete("an answer has no list of products")
    end

    [ {}, { "pageInfo" => nil }, { "pageInfo" => {} }, { "pageInfo" => { "hasNextPage" => nil } }, { "pageInfo" => { "hasNextPage" => "true", "endCursor" => "c" } } ].each do |info|
      stub_shopify(shopify_ok({ "productsCount" => { "count" => 0, "precision" => "EXACT" }, "products" => { "nodes" => [] }.merge(info) }))
      expect { described_class.new(client: shopify_client).products }.to incomplete("an answer does not say whether there are more")
    end
  end

  it "raises for a product without an ID, a title, a vendor or a status" do
    [ messmer.merge("id" => nil), messmer.merge("id" => "7"), messmer.merge("title" => nil), messmer.merge("vendor" => nil), messmer.merge("status" => nil), nil ].each do |node|
      answer([ node ])
      expect { described_class.new(client: shopify_client).products }.to incomplete("a product has no ID, title, vendor or status")
    end
  end

  it "takes a blank vendor: the title may name the studio" do
    answer([ messmer.merge("vendor" => "") ])
    expect(catalogue.products.sole.vendor).to eq("")
  end

  it "raises where there are more products and no way to them" do
    answer([ messmer ], more: true, cursor: nil)
    expect { catalogue.products }.to incomplete("an answer does not say where the next page starts")
  end

  it "raises for a list that does not end" do
    stub_const("Shopify::Catalogue::MAX_PAGES", 2)
    answer([ messmer ], more: true, cursor: "again")

    expect { catalogue.products }.to incomplete("the list did not end after 2 pages")
    expect(shopify_requests.size).to eq(2)
  end

  it "raises for a count above the products read, each counted once" do
    answer([ messmer, malenia ], count: 3)
    expect { catalogue.products }.to incomplete("the shop counts 3, and 2 were read")

    answer([ messmer, messmer ], count: 2)
    expect { described_class.new(client: shopify_client).products }.to incomplete("the shop counts 2, and 1 were read")
  end

  it "raises for a count that is not exact, or missing" do
    answer([ messmer ], precision: "AT_LEAST")
    expect { catalogue.products }.to incomplete("the shop did not count them exactly")

    stub_shopify(shopify_ok({ "products" => page([ messmer ]) }))
    expect { catalogue.products }.to incomplete("the shop did not count them exactly")
  end

  # The list may be more than the shop answers with, while it answers other requests.
  it "raises alike where the request for a page failed or the API refused the query" do
    stub_shopify(shopify_ok(shop_catalogue([ messmer ], more: true, cursor: "c1", count: 2)), { status: 200, body: "<html>" })
    expect { catalogue.products }.to incomplete("Shopify answered with something that is not a JSON object")

    stub_shopify(shopify_failure({ "message" => "Internal error" }))
    expect { catalogue.products }.to incomplete("Internal error")
  end

  it "lets a refusal of the shop be what it is: no reading of anything goes on after it" do
    stub_shopify({ status: 401, body: "{}" })
    expect { catalogue.products }.to raise_error(Shopify::AuthenticationError)
  end

  it "takes more products than the count: one was deleted while the shop was read" do
    answer([ messmer, malenia ], count: 1)
    expect(catalogue.products.size).to eq(2)
  end

  it "reads again after a reading that failed" do
    stub_shopify(shopify_ok(shop_catalogue([ messmer ], count: 5)), shopify_ok(shop_catalogue([ messmer ])))

    expect { catalogue.products }.to raise_error(Shopify::Error)
    expect(catalogue.products.size).to eq(1)
  end
end
