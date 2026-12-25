require "rails_helper"

# Reading the shop's stock of every variant the import knows, recording it,
# and what follows from the records (Stock::Status). Queries only.
RSpec.describe Stock::Reconciliation do
  include ShopifyHelpers

  let(:now) { Time.current.change(usec: 0) }
  let(:managed) { stocked_product(skus: %w[messmer-regular messmer-deluxe], origin: "created", managed: true, now: now) }
  let(:observed) { stocked_product(skus: [ "light-yagami" ], now: now) }
  let(:variants) { managed.shop_variants.order(:id).to_a }

  before do
    read_shop_references
    variants.each { |variant| started_with(variant) }
    observed
  end

  # The shop's answer: item ID => available number, :none where it keeps no stock at the location.
  def shop_has(levels)
    stub_shopify_with do |body|
      nodes = body.dig("variables", "ids").map do |item|
        next nil unless levels.key?(item)

        level = levels[item] == :none ? nil : { "updatedAt" => now.utc.iso8601, "quantities" => [ { "name" => "available", "quantity" => levels[item], "updatedAt" => now.utc.iso8601 } ] }
        { "id" => item, "inventoryLevel" => level }
      end
      shopify_ok({ "nodes" => nodes })
    end
  end

  it "records what the shop has of every variant, at the import's location, with queries only" do
    yagami = observed.shop_variants.sole
    shop_has(variants.first.inventory_item_id => 0, variants.last.inventory_item_id => 2, yagami.inventory_item_id => 7)

    result = described_class.new(client: shopify_client, now: now).call

    expect(result).to have_attributes(read: 3, recorded: 3, unknown: [], not_stocked: [])
    expect(variants.map { |variant| variant.reload.shop_available }).to eq([ 0, 2 ])
    expect(yagami.reload).to have_attributes(shop_available: 7, shop_read_via: "reading", location_id: StockHelpers::STOCK_LOCATION)
    expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq([ "query" ])
    expect(shopify_requests.select { |body| Shopify::Document.name(body["query"]) == "StockLevels" }.map { |body| body.dig("variables", "location") }.uniq).to eq([ StockHelpers::STOCK_LOCATION ])

    rows = Stock::Status.rows(now: now)
    expect(rows.map { |row| [ row.sku, row.due?, row.decision&.target, row.decision&.reason ] }).to eq(
      [ [ "messmer-regular", true, 2, "refill" ], [ "messmer-deluxe", false, 2, "on_offer" ], [ "light-yagami", false, nil, nil ] ]
    )
    expect(Stock::Status.counts(rows)).to eq("variants" => 3, "managed" => 2, "not_at_target" => 1, "not_read" => 0, "listings_closed" => 0, "raised_elsewhere" => 0, "dropped" => 0, "unanswered" => 0)
    expect(Stock::Status.line(rows.first)).to include("messmer-regular", "shop 0", "offered 2, bought 0", "supplier can_deliver", "WRITE 0 -> 2 (refill)")
    expect(Stock::Status.line(rows.last)).to include("light-yagami", "shop 7", "the shop's stock: not taken over")
  end

  it "says which variants the shop does not know or keeps no stock of, and records nothing for them" do
    shop_has(variants.first.inventory_item_id => :none)

    result = described_class.new(client: shopify_client, now: now).call

    expect(result.not_stocked).to eq([ variants.first ])
    expect(result.unknown).to contain_exactly(variants.last, observed.shop_variants.sole)
    expect(ShopVariant.where.not(shop_available: nil)).to be_empty
  end

  it "reads nothing while the shop has not exactly one location of its own" do
    ShopReference.where(kind: "location").find_each { |row| row.update_columns(data: row.data.merge("active" => false)) }

    expect { described_class.new(client: shopify_client, now: now).call }.to raise_error(Shopify::Error, /exactly one active location/)
    expect(shopify_requests.map { |body| Shopify::Document.name(body["query"]) }).not_to include("StockLevels")
  end

  it "counts the products whose listing is closed or gone" do
    managed.supplier_product.update_columns(availability: "discontinued")

    expect(Stock::Status.counts(Stock::Status.rows(now: now))).to include("listings_closed" => 1, "not_read" => 2, "not_at_target" => 0)
  end

  it "is a job the admin interface queues, which reads nothing while the shop is not configured" do
    shop_has(variants.first.inventory_item_id => 1)

    StockReconciliationJob.perform_now
    expect(ShopVariant.where.not(shop_read_at: nil)).to be_empty

    with_env("SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN) { StockReconciliationJob.perform_now }
    expect(variants.first.reload.shop_available).to eq(1)
    expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq([ "query" ])
  end
end
