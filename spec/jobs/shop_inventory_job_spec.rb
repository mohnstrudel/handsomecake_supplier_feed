require "rails_helper"

# The button "Read the shop's inventory" (#51): the job reads the shop by
# queries, with a client built to read, keeps a reading that was complete
# and nothing of one that was not, and writes its own two tables and, with
# a complete reading, when a product was first found (shop_product_sightings)
# and what the reading says about the latest stock file (InventoryFiles::Check).
RSpec.describe ShopInventoryJob do
  include ShopifyHelpers

  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:configured) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN } }
  let(:kept) { stocked_product(skus: %w[made-up-regular], managed: true) }
  let(:variants) { [ inventory_variant(1, level: [ 3, 5, 2 ]), inventory_variant(2, product: 2, policy: "CONTINUE") ] }

  around { |example| with_env(configured) { example.run } }

  def request = ShopInventoryReading.request!(by: "owner@example.com")

  # Every table but the reading's two and the one that says when a product was first found, row by row.
  def everything_else
    ApplicationRecord.connection.tables.sort.without("shop_inventory_readings", "shop_inventory_items", "shop_product_sightings", "schema_migrations", "ar_internal_metadata").to_h do |table|
      [ table, ApplicationRecord.connection.select_all("SELECT * FROM #{ApplicationRecord.connection.quote_table_name(table)} ORDER BY 1").to_a ]
    end
  end

  it "reads the shop by queries alone and keeps what it found" do
    read_shop_references("ShopInventory" => shopify_ok(shop_inventory(variants)))
    shopify_requests.clear
    reading = request

    described_class.perform_now(reading.id)

    expect(shopify_operations).to eq(%w[ShopInventory])
    expect(shopify_requests.map { |body| Shopify::Document.read_only?(body["query"]) }).to all(be(true))
    expect(reading.reload).to have_attributes(state: "complete", products_count: 2, variants_count: 2, location_name: "Main Warehouse")
    expect(reading.items.order(:id).pluck(:shopify_variant_id, :available, :on_hand, :committed, :inventory_policy))
      .to eq([ [ "gid://shopify/ProductVariant/1", 3, 5, 2, "DENY" ], [ "gid://shopify/ProductVariant/2", 2, 2, 0, "CONTINUE" ] ])
  end

  it "reads with a client built to read" do
    read_shop_references("ShopInventory" => shopify_ok(shop_inventory(variants)))
    expect(Shopify::Inventory).to receive(:new).and_wrap_original do |original, client:, **options|
      expect(client).to be_read_only
      original.call(client: client, **options)
    end

    described_class.perform_now(request.id)
  end

  it "writes its own two tables, when each product was first found, and nothing else, queues nothing and asks nobody but the shop" do
    kept
    read_shop_references("ShopInventory" => shopify_ok(shop_inventory(variants + [ inventory_variant(kept.shop_variants.sole.number, product: kept.shop_product.number, level: [ 9, 9, 0 ]) ])))
    reading = request
    before = everything_else

    expect { described_class.perform_now(reading.id) }.not_to have_enqueued_job

    expect(reading.reload).to be_complete
    expect(everything_else).to eq(before)
    expect(ShopProductSighting.times).to eq(%W[gid://shopify/Product/1 gid://shopify/Product/2 #{kept.shop_product.shopify_product_id}].index_with { reading.finished_at })
    # The number the import knows of its variant is the reconciliation's, not this reading's.
    expect(kept.shop_variants.sole.reload.shop_available).to be_nil
    expect(WebMock::RequestRegistry.instance.requested_signatures.hash.keys.map { |signature| signature.uri.host }.uniq).to eq([ ShopifyHelpers::SHOP ])
  end

  # The check itself: spec/services/inventory_files/check_spec.rb.
  it "notes what a complete reading says about the latest stock file, and leaves the file alone where the reading failed" do
    before = store_inventory([ inventory_row(1, level: [ 3, 5, 2 ]), inventory_row(2) ], at: 1.hour.ago)
    file = InventoryFile.create!(kind: "one_product", made_by: "owner@example.com", shop_domain: before.shop_domain, format: InventoryFiles::Csv::FORMAT, reading: before, header: export_header, created_at: 1.hour.ago,
                                 storemate_upload: StoremateUpload.create!(uploaded_by: "owner@example.com"), location_id: before.location_id, location_name: before.location_name, rows_count: 1, others: { "2" => 2 })
    file.rows.create!(shopify_product_id: "gid://shopify/Product/1", shopify_variant_id: "gid://shopify/ProductVariant/1", handle: "made-up", product_title: "Made-up", free_units: 0,
                      available: 3, committed: 2, unavailable: 0, on_hand_current: 5, on_hand_new: 2)
    read_shop_references("ShopInventory" => shopify_ok(shop_inventory([ inventory_variant(1, level: [ 0, 2, 2 ]) ], variants: 2)))
    described_class.perform_now(request.id)
    expect(file.reload).not_to be_checked

    stub_shop_references("ShopInventory" => shopify_ok(shop_inventory([ inventory_variant(1, level: [ 0, 2, 2 ]), inventory_variant(2, product: 2) ])))
    reading = request
    described_class.perform_now(reading.id)

    expect(file.reload).to have_attributes(worked?: true, checked_reading: reading, others_changed_count: 0)
  end

  it "says nothing about a stock file where the reading was closed while it read" do
    read_shop_references("ShopInventory" => shopify_ok(shop_inventory([ inventory_variant(1) ])))
    allow(InventoryFiles::Check).to receive(:note!)
    reading = request
    allow(ShopInventoryReading).to receive(:find_by).with(id: reading.id).and_return(reading)
    allow(reading).to receive(:complete!).and_return(false)
    described_class.perform_now(reading.id)

    expect(reading).to have_received(:complete!)
    expect(InventoryFiles::Check).not_to have_received(:note!)
  end

  it "keeps nothing of a reading that was not complete, says why, and leaves the complete one" do
    read_shop_references("ShopInventory" => shopify_ok(shop_inventory(variants)))
    first = request
    described_class.perform_now(first.id)
    stub_shop_references("ShopInventory" => shopify_ok(shop_inventory(variants, variants: 3)))
    second = request

    described_class.perform_now(second.id)

    expect(second.reload).to have_attributes(state: "failed", error_class: "Shopify::NotReadError",
                                             failure: "The shop's inventory was not read completely: the shop counts 3 variants, and 2 were read.")
    expect(second.items.count).to eq(0)
    expect(first.reload).to be_complete
    expect(first.items.count).to eq(2)
  end

  it "is taken up once, and never sent again after a failure" do
    read_shop_references("ShopInventory" => shopify_failure({ "message" => "Internal error" }))
    shopify_requests.clear
    reading = request

    2.times { described_class.perform_now(reading.id) }

    expect(shopify_operations).to eq(%w[ShopInventory])
    expect(reading.reload).to have_attributes(state: "failed", failure: "The shop's inventory was not read completely: Internal error")
  end

  it "fails without a request where the shop is not configured" do
    stub_shopify(shopify_ok(shop_inventory(variants)))
    reading = request
    ENV.delete("SHOPIFY_ADMIN_TOKEN")

    described_class.perform_now(reading.id)

    expect(reading.reload).to have_attributes(state: "failed", failure: described_class::NOT_CONFIGURED, error_class: nil)
    expect(shopify_requests).to be_empty
  end

  it "fails without a request where the shop is another one by now" do
    stub_request(:post, %r{another-shop}).to_return { |sent| shopify_requests << sent && shopify_ok(shop_inventory(variants)) }
    reading = request
    ENV["SHOPIFY_SHOP_DOMAIN"] = "another-shop.myshopify.com"

    described_class.perform_now(reading.id)

    expect(reading.reload).to have_attributes(state: "failed", failure: described_class::OTHER_SHOP)
    expect(shopify_requests).to be_empty
  end

  it "fails without a request where the stored reading of the shop's entries names no stock location" do
    stub_shopify(shopify_ok(shop_inventory(variants)))
    reading = request

    described_class.perform_now(reading.id)

    expect(reading.reload.failure).to start_with("The shop's inventory was not read completely: the stored reading of the shop's entries names not exactly one active location")
    expect(shopify_requests).to be_empty
  end

  it "closes the reading where the application broke, and passes the error on" do
    read_shop_references("ShopInventory" => shopify_ok(shop_inventory(variants)))
    reading = request
    allow(Shopify::Inventory).to receive(:new).and_raise(ArgumentError, "a secret detail")

    expect { described_class.perform_now(reading.id) }.to raise_error(ArgumentError)

    expect(reading.reload).to have_attributes(state: "failed", failure: described_class::BROKE, error_class: "ArgumentError")
  end

  it "does nothing for a reading that is gone or was closed" do
    stub_shopify(shopify_ok(shop_inventory(variants)))
    closed = request.tap { |reading| reading.fail!("no") }

    expect { described_class.perform_now(-1) }.not_to raise_error
    described_class.perform_now(closed.id)

    expect(shopify_requests).to be_empty
    expect(closed.reload.failure).to eq("no")
  end

  it "logs counts and an error's class, never a title, a SKU or a message" do
    read_shop_references("ShopInventory" => shopify_ok(shop_inventory([ inventory_variant(1, title: "Confidential Statue", sku: "CONFIDENTIAL-SKU") ])))
    lines = []
    allow(EventLog).to receive(:write) { |_level, event, context| lines << [ event, context ] }

    described_class.perform_now(request.id)
    stub_shop_references("ShopInventory" => shopify_failure({ "message" => "Confidential detail" }))
    described_class.perform_now(request.id)

    own = lines.select { |event, _| event.start_with?("shopify.inventory") }
    expect(own.map(&:first)).to eq(%w[shopify.inventory_read shopify.inventory_failed])
    expect(own.first.last).to include(kept: true, products: 1, variants: 1)
    expect(own.last.last).to include(error: "Shopify::NotReadError")
    expect(lines.to_s).not_to match(/Confidential/)
  end
end
