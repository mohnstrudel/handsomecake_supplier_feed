require "rails_helper"

# The statistics of a table whose rows were replaced belong to the same
# transaction as the rows: PostgreSQL would refresh them minutes later, and
# the pages would be planned for a table without the new rows until then.
RSpec.describe TableStatistics do
  include ShopifyHelpers

  around { |example| with_env("SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN) { example.run } }

  # The IDs of readings the planner knows of the stored variants.
  def known_readings
    ActiveRecord::Base.connection.select_value(<<~SQL.squish).to_s.scan(/\d+/).map(&:to_i)
      SELECT most_common_vals::text FROM pg_stats WHERE tablename = 'shop_inventory_items' AND attname = 'shop_inventory_reading_id'
    SQL
  end

  def read(*ids)
    stub_shopify(shopify_ok(shop_inventory(ids.map { |id| inventory_variant(id) })))
    found = Shopify::Inventory.new(client: shopify_client, location: ShopifyHelpers::STOCK_PLACE["id"]).call
    ShopInventoryReading.request!(by: "owner@example.com").tap { |reading| reading.claim! && reading.complete!(found) }
  end

  it "knows the variants of a reading as soon as it is kept, and those of the reading before no more" do
    first = read(1, 2, 3)
    expect(known_readings).to eq([ first.id ])

    second = read(1, 2, 3)
    expect(known_readings).to eq([ second.id ])
  end

  # insert_all! is what fills a table in bulk here: a new place refreshes its table too.
  it "is refreshed in every file that fills a table in bulk" do
    filling = Rails.root.glob("app/**/*.rb").select { |path| path.read.include?("insert_all!(") }

    expect(filling.size).to eq(5)
    expect(filling.reject { |path| path.read.include?("TableStatistics.refresh!(") }).to be_empty
  end
end
