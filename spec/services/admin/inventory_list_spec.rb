require "rails_helper"

# The list of the page "Shop inventory" (#51): the shop's products as the
# complete reading found them, the numbers of its tabs within the other
# filters, and the reading's figures, from the database alone.
RSpec.describe Admin::InventoryList do
  let(:kept) { stocked_product(skus: %w[made-up-kept-a made-up-kept-b], managed: true) }
  let(:linked) { stocked_product(skus: %w[made-up-linked]) }
  let(:rows) do
    [
      inventory_row(1, title: "Made-up Saga - Alpha | by Example Studio", sku: "ALPHA-1", level: [ 3, 5, 2 ]),
      inventory_row(2, product: 2, title: "Made-up Saga - Beta | by Other Works", vendor: "Other Works", handle: "made-up-beta", status: "DRAFT", policy: "CONTINUE", level: [ 0, 0, 0 ]),
      inventory_row(3, product: 3, title: "Made-up Saga - Gamma | by Other Works", vendor: "Other Works", status: "ARCHIVED", tracked: false, level: nil),
      inventory_row(4, product: 4, title: "Made-up Saga - Delta | by Example Studio", options: { "Edition" => "Regular" }, level: [ 0, 1, 1 ]),
      inventory_row(5, product: 4, title: "Made-up Saga - Delta | by Example Studio", options: { "Edition" => "Deluxe" }, position: 2, sku: "DELTA-DX", policy: "CONTINUE", level: [ 7, 7, 0 ]),
      inventory_row_of(kept.shop_variants.first, title: "Made-up Saga - Kept | by Example Studio", level: [ 2, 2, 0 ]),
      inventory_row_of(kept.shop_variants.last, title: "Made-up Saga - Kept | by Example Studio", position: 2, level: [ 1, 1, 0 ]),
      inventory_row_of(linked.shop_variants.sole, title: "Made-up Saga - Linked | by Example Studio", level: [ 4, 4, 0 ])
    ]
  end
  let!(:reading) { store_inventory(rows) }

  around { |example| with_env("SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN) { example.run } }

  def list(**params) = described_class.new(params)
  def names(list, page: nil) = list.page(page).map { |group| group.title[/- (\w+) \|/, 1] }

  it "lists every product of the reading by its title, each with all its variants in the shop's order" do
    all = list

    expect(names(all)).to eq(%w[Alpha Beta Delta Gamma Kept Linked])
    expect(all.pagination).to eq(page: 1, pages: 1, total: 6, per_page: 50)
    delta = all.page(nil)[2]
    expect(delta.items.map(&:option_values)).to eq(%w[Regular Deluxe])
    expect([ delta.product_id, delta.handle, delta.vendor, delta.status, delta.link ]).to eq([ "gid://shopify/Product/4", "made-up-hero-4", "Example Studio", "ACTIVE", nil ])
  end

  it "numbers each tab by what a click on it lists" do
    counts = list.tab_counts

    # No catalogue is compared with here: every older product the import does not know is "not clear" (spec/services/older_products/classes_spec.rb has the classes).
    expect([ list.total, counts ]).to eq([ 6, { "older" => 5, "still_listed" => 0, "no_longer_listed" => 0, "not_clear" => 4, "left_out" => 0, "not_suppliers" => 0, "kept" => 1, "without_stock" => 3 } ])
    described_class::TAB_WORDS.each_key do |tab|
      chosen = list(tab: tab)
      expect([ tab, names(chosen).size, chosen.size ]).to eq([ tab, counts.fetch(tab), counts.fetch(tab) ])
    end
    expect(names(list(tab: "older"))).to eq(%w[Alpha Beta Delta Gamma Linked])
    expect(names(list(tab: "kept"))).to eq(%w[Kept])
    expect(names(list(tab: "without_stock"))).to eq(%w[Beta Delta Gamma])
  end

  it "counts a tab within every other filter that is set" do
    filtered = list(vendor: "other works", tab: "kept")

    expect([ filtered.total, filtered.tab_counts.slice("older", "not_clear", "kept", "without_stock") ]).to eq([ 2, { "older" => 2, "not_clear" => 2, "kept" => 0, "without_stock" => 2 } ])
    expect(names(filtered)).to eq([])
    expect(list(offer: "yes").tab_counts.slice("older", "not_clear", "kept", "without_stock")).to eq("older" => 3, "not_clear" => 2, "kept" => 1, "without_stock" => 1)
  end

  it "marks the variants whose stock the import keeps, and tells them from those it only knows" do
    group = list(tab: "kept").page(nil).sole

    expect(group.items.map { |item| [ group.kept?(item), group.paired?(item) ] }).to eq([ [ true, true ], [ true, true ] ])
    expect(group.link).to eq(kept.shop_product)

    known = list(q: "Linked").page(nil).sole
    expect(known.items.map { |item| [ known.kept?(item), known.paired?(item) ] }).to eq([ [ false, true ] ])
    expect(known.link).to eq(linked.shop_product)

    alpha = list(q: "Alpha").page(nil).sole
    expect(alpha.items.map { |item| [ alpha.kept?(item), alpha.paired?(item) ] }).to eq([ [ false, false ] ])
  end

  it "takes a product for kept as soon as one of its variants is, and for older only where none is" do
    kept.shop_variants.last.update_columns(managed_since: nil, managed_by: nil, purchases_count_from: nil)

    expect(names(list(tab: "kept"))).to eq(%w[Kept])
    group = list(tab: "kept").page(nil).sole
    expect(group.items.map { |item| group.kept?(item) }).to eq([ true, false ])

    kept.shop_variants.first.update_columns(managed_since: nil, managed_by: nil, purchases_count_from: nil)
    expect(list.tab_counts).to include("older" => 6, "kept" => 0)
  end

  it "finds a product by its title, handle, vendor or the SKU of one of its variants, and lists all its variants" do
    expect(names(list(q: "delta-dx"))).to eq(%w[Delta])
    expect(list(q: "DELTA-DX").page(nil).sole.items.size).to eq(2)
    expect(names(list(q: "up-beta"))).to eq(%w[Beta])
    expect(names(list(q: "other works"))).to eq(%w[Beta Gamma])
    expect(names(list(q: "saga - g"))).to eq(%w[Gamma])
    expect(names(list(q: "100%"))).to eq([])
    expect(names(list(q: "_"))).to eq([])
  end

  it "filters by the vendor, the status in the shop and whether a unit is available" do
    expect(names(list(vendor: "Example"))).to eq(%w[Alpha Delta Kept Linked])
    expect(list.statuses).to eq(%w[ACTIVE ARCHIVED DRAFT])
    expect(names(list(status: "DRAFT"))).to eq(%w[Beta])
    expect(names(list(offer: "yes"))).to eq(%w[Alpha Delta Kept Linked])
    expect(names(list(offer: "no"))).to eq(%w[Beta Gamma])
    expect(names(list(offer: "no", tab: "without_stock", status: "ARCHIVED"))).to eq(%w[Gamma])
  end

  it "sorts by the title, by the vendor, or by what is available, most first" do
    expect(names(list(sort: "vendor"))).to eq(%w[Alpha Delta Kept Linked Beta Gamma])
    expect(names(list(sort: "available"))).to eq(%w[Delta Linked Alpha Kept Beta Gamma])
    expect(names(list(sort: "title; DROP TABLE"))).to eq(%w[Alpha Beta Delta Gamma Kept Linked])
  end

  it "sorts a product by what all its variants have available together, and products that tie by their title" do
    store_inventory([
      inventory_row(1, product: 1, title: "Made-up Saga - Solo | by Example Studio", level: [ 4, 4, 0 ]),
      inventory_row(2, product: 2, title: "Made-up Saga - Pair | by Example Studio", options: { "Edition" => "Regular" }, level: [ 3, 3, 0 ]),
      inventory_row(3, product: 2, title: "Made-up Saga - Pair | by Example Studio", options: { "Edition" => "Deluxe" }, position: 2, level: [ 3, 3, 0 ]),
      inventory_row(4, product: 4, title: "Made-up Saga - Zeta | by Example Studio", level: [ 4, 4, 0 ]),
      inventory_row(5, product: 5, title: "Made-up Saga - None | by Example Studio", level: nil)
    ])

    # Pair has 6 together, though none of its variants has as many as Solo.
    expect(names(list(sort: "available"))).to eq(%w[Pair Solo Zeta None])
  end

  it "keeps products of the same title in one order, by the shop's ID, from page to page" do
    stub_const("Admin::InventoryList::PER_PAGE", 1)
    twins = [ 7, 3, 5 ].map { |id| inventory_row(id, product: id, title: "Made-up Saga - Twin | by Example Studio", vendor: "Example Studio", level: [ 1, 1, 0 ]) }
    store_inventory(twins)

    described_class::SORTS.each_key do |sort|
      paged = list(sort: sort)
      expect([ sort, (1..3).map { |page| paged.page(page).sole.product_id[/\d+\z/].to_i } ]).to eq([ sort, [ 3, 5, 7 ] ])
    end
  end

  it "ignores a value it does not know, an array and a hash" do
    odd = described_class.new({ "tab" => "gone", "status" => "SOLD", "offer" => "maybe", "sort" => [ "title" ], "q" => { "a" => "b" }, "vendor" => [ "x" ] })

    expect([ odd.tab, odd.status, odd.offer, odd.sort, odd.q, odd.vendor ]).to eq([ nil, nil, nil, "title", nil, nil ])
    expect([ odd.query, odd.active, odd.filtered?, odd.total ]).to eq([ {}, {}, false, 6 ])
  end

  it "says which filters are set, and builds its address from the values it took" do
    chosen = list(q: " delta ", vendor: "Example", status: "ACTIVE", offer: "yes", tab: "without_stock", sort: "available", page: "3", host: "evil.example")

    expect(chosen.active).to eq("q" => "delta", "vendor" => "Example", "status" => "ACTIVE", "offer" => "yes")
    expect(chosen.query).to eq("q" => "delta", "vendor" => "Example", "status" => "ACTIVE", "offer" => "yes", "tab" => "without_stock", "sort" => "available")
    expect(chosen).to be_filtered
    expect(list(sort: "title").query).to eq({})
  end

  it "pages the products, fifty a page, and keeps a page number within what there is" do
    stub_const("Admin::InventoryList::PER_PAGE", 4)
    paged = list

    expect(names(paged, page: "2")).to eq(%w[Kept Linked])
    expect(paged.pagination).to eq(page: 2, pages: 2, total: 6, per_page: 4)
    expect(names(paged, page: "9")).to eq(%w[Kept Linked])
    expect(names(paged, page: "-1")).to eq(%w[Alpha Beta Delta Gamma])
    expect(names(list(tab: "kept"), page: "2")).to eq(%w[Kept])
  end

  it "gives the reading's figures, whatever the filters" do
    figures = list(q: "nothing", tab: "kept").figures

    expect(figures.to_h).to eq(products: 6, variants: 8, kept: 2, continuing: 2, untracked: 1, without_stock: 3, not_stocked: 1)
  end

  it "counts the variants that sell when out of stock, not their products, and apart from those that are not tracked" do
    store_inventory([
      inventory_row(1, product: 1, options: { "Edition" => "Regular" }, policy: "CONTINUE"),
      inventory_row(2, product: 1, options: { "Edition" => "Deluxe" }, position: 2, policy: "CONTINUE"),
      inventory_row(3, product: 1, options: { "Edition" => "Exclusive" }, position: 3, policy: "CONTINUE", tracked: false),
      inventory_row(4, product: 4, policy: "CONTINUE"),
      inventory_row(5, product: 5, tracked: false),
      inventory_row(6, product: 6)
    ])

    expect(list.figures.to_h).to eq(products: 4, variants: 6, kept: 0, continuing: 4, untracked: 2, without_stock: 3, not_stocked: 0)
  end

  it "reads the complete reading alone: a later one that failed or is under way changes nothing, the next complete one replaces it" do
    ShopInventoryReading.request!(by: "owner@example.com").tap(&:claim!).fail!("no")
    ShopInventoryReading.request!(by: "owner@example.com")
    expect([ list.reading, list.total ]).to eq([ reading, 6 ])

    ShopInventoryReading.open.fail!("no")
    later = store_inventory([ inventory_row(9, title: "Made-up Saga - Omega | by Example Studio") ])
    expect([ list.reading, names(list), list.figures.variants ]).to eq([ later, %w[Omega], 1 ])
  end

  it "is empty without a complete reading, and without one of the configured shop" do
    ENV["SHOPIFY_SHOP_DOMAIN"] = "another-shop.myshopify.com"
    none = list(tab: "older")

    expect([ none.reading, none.total, none.tab_counts.values.uniq, none.page(nil), none.figures, none.statuses ]).to eq([ nil, 0, [ 0 ], [], nil, [] ])
    expect(none.pagination).to eq(page: 1, pages: 1, total: 0, per_page: 50)
  end

  it "asks nobody: no request leaves, and nothing is written" do
    before = [ ShopInventoryReading, ShopInventoryItem, ShopVariant, ShopProduct ].map { |model| model.order(:id).map(&:attributes) }

    full = list(q: "a", tab: "older", offer: "yes")
    full.page(nil)
    full.figures
    full.tab_counts

    expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
    expect([ ShopInventoryReading, ShopInventoryItem, ShopVariant, ShopProduct ].map { |model| model.order(:id).map(&:attributes) }).to eq(before)
  end

  it "needs the same few queries for a page, however many products it lists and however many of them the import knows" do
    count = lambda do
      queries = 0
      counter = ->(*, payload) { queries += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) || payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        chosen = list
        groups = chosen.page(nil)
        # What the page asks of each product and variant: the marks, and the link to the listing's page.
        groups.each { |group| group.items.each { |item| [ group.kept?(item), group.paired?(item), group.link&.prepared_product&.sources&.first&.product_id ] } }
        chosen.tab_counts
        chosen.total
        chosen.figures
        chosen.statuses
      end
      queries
    end
    known = Array.new(6) { |i| stocked_product(skus: [ "made-up-known-#{i}" ], managed: i.even?) }
    row = ->(prepared) { inventory_row_of(prepared.shop_variants.sole, title: "Made-up Saga - Known | by Example Studio") }

    store_inventory([ row.call(known.first), inventory_row(900) ])
    few = count.call
    store_inventory(known.map(&row) + Array.new(20) { |i| inventory_row(901 + i) })
    many = count.call

    expect(list.page(nil).count { |group| group.link }).to eq(6)
    expect([ many, few ]).to eq([ few, few ])
    # 20 for the list as it was, and what the comparison reads once for all products: the products, the links, the first readings, the supplier and its walks, the words of people.
    expect(few).to be <= 28
  end
end
