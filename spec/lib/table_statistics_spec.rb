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

  # A table filled in bulk in a new place gets its line here.
  it "is refreshed wherever a table's rows are replaced in bulk" do
    callers = Rails.root.glob("app/**/*.rb").filter_map { |path| path.read[/TableStatistics\.refresh!\((\w+)\)/, 1]&.then { |of| [ path.relative_path_from(Rails.root).to_s, of ] } }

    expect(callers).to contain_exactly(
      [ "app/models/shop_inventory_reading.rb", "ShopInventoryItem" ], [ "app/models/shop_picture.rb", "self" ],
      [ "app/services/stock/storemate/intake.rb", "StorematePurchase" ], [ "app/services/inventory_files/maker.rb", "InventoryFileRow" ]
    )
  end
end
