require "rails_helper"

# Every variant of the shop with its numbers at the stock location, read
# completely or not at all (#51).
RSpec.describe Shopify::Inventory do
  include ShopifyHelpers

  subject(:inventory) { described_class.new(client: shopify_client, location: place) }

  let(:place) { ShopifyHelpers::STOCK_PLACE["id"] }
  let(:hero) { inventory_variant(1, sku: "made-up-hero", level: [ 3, 5, 2 ]) }
  let(:rival) { inventory_variant(2, product: 2, status: "DRAFT", policy: "CONTINUE", tracked: false, level: nil) }

  def answer(...) = stub_shopify(shopify_ok(shop_inventory(...)))
  def incomplete(why) = raise_error(Shopify::NotReadError, /\AThe shop's inventory was not read completely: #{Regexp.escape(why)}/)
  def read = described_class.new(client: shopify_client, location: place).call

  it "follows the pages to the last one and joins them, drafts included" do
    stub_shopify(shopify_ok(shop_inventory([ hero ], more: true, cursor: "c1", variants: 2, products: 2)), shopify_ok(shop_inventory([ rival ], variants: 2, products: 2)))

    found = inventory.call

    expect([ found.location_id, found.location_name ]).to eq([ place, "Main Warehouse" ])
    expect(found.variants.map(&:to_h)).to eq([
      { product_id: "gid://shopify/Product/1", handle: "made-up-hero-1", title: hero.dig("product", "title"), vendor: "Example Studio", status: "ACTIVE",
        variant_id: "gid://shopify/ProductVariant/1", position: 1, sku: "made-up-hero", options: [ { "name" => "Title", "value" => "Default Title" } ],
        policy: "DENY", tracked: true, inventory_item_id: "gid://shopify/InventoryItem/1", stocked: true, available: 3, on_hand: 5, committed: 2 },
      { product_id: "gid://shopify/Product/2", handle: "made-up-hero-2", title: rival.dig("product", "title"), vendor: "Example Studio", status: "DRAFT",
        variant_id: "gid://shopify/ProductVariant/2", position: 1, sku: nil, options: [ { "name" => "Title", "value" => "Default Title" } ],
        policy: "CONTINUE", tracked: false, inventory_item_id: "gid://shopify/InventoryItem/2", stocked: false, available: nil, on_hand: nil, committed: nil }
    ])
    expect(found.variants).to be_frozen
    expect(shopify_requests.map { |body| body["variables"] }).to eq([ { "after" => nil, "location" => place }, { "after" => "c1", "location" => place } ])
  end

  it "says where the shop's entries are read again, wherever the stored location does not carry" do
    where = %(Read the shop's entries again, with the button of that name on a product's page (tab "Prepared data", at the variants).)
    button = Rails.root.join("app/views/admin/preparations/_variants.html.erb").read

    expect(button).to include(%(button_to "Read the shop's entries again", references_admin_product_preparation_path))
    expect { described_class.new(client: shopify_client).call }.to raise_error(Shopify::NotReadError, /names not exactly one active location of the shop's own\. #{Regexp.escape(where)}\z/)
    [ nil, ShopifyHelpers::STOCK_PLACE.merge("isActive" => false) ].each do |location|
      answer([ hero ], location: location)
      expect { read }.to raise_error(Shopify::NotReadError, /any more\. #{Regexp.escape(where)}\z/)
    end
  end

  it "keeps a SKU the shop left empty as none, never as an empty text" do
    answer([ inventory_variant(1, sku: ""), inventory_variant(2, product: 2, sku: "   "), inventory_variant(3, product: 3, sku: "made-up-hero") ], variants: 3, products: 3)

    expect(read.variants.map(&:sku)).to eq([ nil, nil, "made-up-hero" ])
  end

  it "asks one query, in a fixed order, searches for nothing, and asks for no order and nothing of a customer" do
    expect(Shopify::Document.operations(described_class::QUERY)).to eq(%w[query])
    expect(Shopify::Document.name(described_class::QUERY)).to eq(described_class::OPERATION)
    expect(described_class::QUERY).to include("sortKey: ID", "first: 50", "productsCount(limit: null)", "productVariantsCount(limit: null)", %(names: ["available", "on_hand", "committed"]))
    expect(described_class::QUERY).not_to include("query:")
    expect(described_class::QUERY).not_to match(/order|customer|email|address|fulfillment|price|cost/i)
  end

  it "needs no scope the app lacks" do
    expect(Shopify::Scopes.missing(%w[read_products read_inventory read_locations], Shopify::Scopes::INSPECTION)).to eq([])
  end

  it "takes the stock location of the stored reading of the shop's entries" do
    read_shop_references("ShopInventory" => shopify_ok(shop_inventory([ hero ])))

    found = described_class.new(client: shopify_client).call

    expect(found.location_id).to eq("gid://shopify/Location/11")
    expect(shopify_requests.last["variables"]).to eq("after" => nil, "location" => "gid://shopify/Location/11")
  end

  it "asks nothing without exactly one stock location in the stored reading" do
    stub_shopify(shopify_ok(shop_inventory([ hero ])))

    expect { described_class.new(client: shopify_client).call }.to incomplete("the stored reading of the shop's entries names not exactly one active location")
    expect(shopify_requests).to be_empty
  end

  it "raises where the shop no longer knows the location, no longer uses it, or answers for another" do
    [ [ nil, "the shop does not know the stock location any more" ],
      [ ShopifyHelpers::STOCK_PLACE.merge("id" => "gid://shopify/Location/12"), "the shop does not know the stock location any more" ],
      [ ShopifyHelpers::STOCK_PLACE.merge("isActive" => false), "the stock location is not active in the shop any more" ],
      [ ShopifyHelpers::STOCK_PLACE.merge("isActive" => nil), "the stock location is not active in the shop any more" ],
      [ ShopifyHelpers::STOCK_PLACE.merge("name" => ""), "the stock location has no name" ] ].each do |location, why|
      answer([ hero ], location: location)
      expect { read }.to incomplete(why)
    end
  end

  it "is empty for a shop that has no product" do
    answer([])
    expect(inventory.call.variants).to eq([])
  end

  it "raises for an answer without a list of variants, or that does not say whether there are more" do
    [ { "productVariants" => nil }, { "productVariants" => { "pageInfo" => { "hasNextPage" => false } } } ].each do |part|
      stub_shopify(shopify_ok(shop_inventory([]).merge(part)))
      expect { read }.to incomplete("an answer has no list of variants")
    end

    [ {}, { "pageInfo" => nil }, { "pageInfo" => {} }, { "pageInfo" => { "hasNextPage" => nil } }, { "pageInfo" => { "hasNextPage" => "true", "endCursor" => "c" } } ].each do |info|
      stub_shopify(shopify_ok(shop_inventory([]).merge("productVariants" => { "nodes" => [] }.merge(info))))
      expect { read }.to incomplete("an answer does not say whether there are more")
    end
  end

  it "raises where there are more variants and no way to them, and for a list that does not end" do
    answer([ hero ], more: true, cursor: nil)
    expect { read }.to incomplete("an answer does not say where the next page starts")

    stub_const("Shopify::Inventory::MAX_PAGES", 2)
    shopify_requests.clear
    answer([ hero ], more: true, cursor: "again")
    expect { read }.to incomplete("the list did not end after 2 pages")
    expect(shopify_requests.size).to eq(2)
  end

  it "raises for a variant without an ID, a position or an inventory item" do
    [ nil, hero.merge("id" => nil), hero.merge("id" => "7"), hero.merge("position" => nil), hero.merge("inventoryItem" => nil),
      hero.merge("inventoryItem" => hero["inventoryItem"].merge("id" => "gid://shopify/ProductVariant/1")) ].each do |node|
      answer([ node ], variants: 1, products: 1)
      expect { read }.to incomplete("a variant has no ID, position or inventory item")
    end
  end

  it "raises for a variant whose product has no ID, handle, title, vendor or status, and takes a blank vendor" do
    %w[id handle title vendor status].each do |field|
      answer([ hero.merge("product" => hero["product"].merge(field => nil)) ], products: 1)
      expect { read }.to incomplete("a variant's product has no ID, handle, title, vendor or status")
    end
    answer([ hero.merge("product" => nil) ], products: 1)
    expect { read }.to incomplete("a variant's product has no ID, handle, title, vendor or status")

    answer([ hero.merge("product" => hero["product"].merge("vendor" => "")) ])
    expect(read.variants.sole.vendor).to eq("")
  end

  it "never guesses whether a variant sells without stock" do
    [ nil, "", "MAYBE", "deny" ].each do |policy|
      answer([ hero.merge("inventoryPolicy" => policy) ])
      expect { read }.to incomplete("a variant does not say whether it sells when it is out of stock")
    end
    [ nil, "true", 1 ].each do |tracked|
      answer([ hero.merge("inventoryItem" => hero["inventoryItem"].merge("tracked" => tracked)) ])
      expect { read }.to incomplete("a variant does not say whether its stock is counted")
    end
  end

  it "raises for a variant without option values" do
    [ nil, [ { "name" => "Edition" } ], [ "Regular" ] ].each do |selected|
      answer([ hero.merge("selectedOptions" => selected) ])
      expect { read }.to incomplete("a variant has no option values")
    end
  end

  it "takes a variant the location does not stock without a number, and never a level that states less than three" do
    answer([ hero.merge("inventoryItem" => hero["inventoryItem"].except("inventoryLevel")) ])
    expect { read }.to incomplete("a variant does not say what the location has of it")

    [ {}, { "quantities" => nil }, { "quantities" => [ { "name" => "available", "quantity" => 1 }, { "name" => "on_hand", "quantity" => 1 } ] },
      { "quantities" => [ { "name" => "available", "quantity" => nil }, { "name" => "on_hand", "quantity" => 1 }, { "name" => "committed", "quantity" => 0 } ] },
      { "quantities" => [ { "name" => "available", "quantity" => "1" }, { "name" => "on_hand", "quantity" => 1 }, { "name" => "committed", "quantity" => 0 } ] } ].each do |level|
      answer([ hero.merge("inventoryItem" => hero["inventoryItem"].merge("inventoryLevel" => level)) ])
      expect { read }.to incomplete("a level does not state what is available, on hand and committed")
    end

    answer([ inventory_variant(1, level: [ -1, 0, 1 ]) ])
    expect(read.variants.sole).to have_attributes(stocked: true, available: -1, on_hand: 0, committed: 1)
  end

  it "raises for a count above what was read, of variants or of products, each counted once" do
    twin = inventory_variant(3, product: 1, position: 2)

    answer([ hero, twin ], variants: 3)
    expect { read }.to incomplete("the shop counts 3 variants, and 2 were read.")
    answer([ hero, twin ], products: 2)
    expect { read }.to incomplete("the shop counts 2 products, and 1 were read.")
    stub_shopify(shopify_ok(shop_inventory([ hero ], more: true, cursor: "c1", variants: 2, products: 1)), shopify_ok(shop_inventory([ hero ], variants: 2, products: 1)))
    expect { read }.to incomplete("the shop counts 2 variants, and 1 were read.")

    # One was deleted while the shop was read: more than it counts is fine.
    answer([ hero, twin ], variants: 1, products: 0)
    expect(read.variants.size).to eq(2)
  end

  it "raises for a count that is not exact, or missing" do
    answer([ hero ], precision: "AT_LEAST")
    expect { read }.to incomplete("the shop did not count its variants exactly")
    stub_shopify(shopify_ok(shop_inventory([ hero ]).merge("productsCount" => nil)))
    expect { read }.to incomplete("the shop did not count its products exactly")
    stub_shopify(shopify_ok(shop_inventory([ hero ]).merge("productVariantsCount" => { "count" => "1", "precision" => "EXACT" })))
    expect { read }.to incomplete("the shop did not count its variants exactly")
  end

  it "is not complete where a request failed, also on a later page, and passes on what holds for every request" do
    stub_shopify(shopify_ok(shop_inventory([ hero ], more: true, cursor: "c1", variants: 2)), shopify_failure({ "message" => "Internal error" }))
    expect { read }.to incomplete("Internal error")

    stub_request(:post, shopify_url).to_return(status: 500, body: "")
    expect { read }.to incomplete("Shopify answered HTTP 500.")

    stub_shopify(shopify_denied("productVariants", "read_products"))
    expect { read }.to raise_error(Shopify::AccessDeniedError)
  end

  it "refuses to be read with anything but queries" do
    answer([ hero ])
    inventory.call

    expect(shopify_requests.map { |body| Shopify::Document.read_only?(body["query"]) }).to eq([ true ])
    expect(shopify_client).to be_read_only
  end
end
