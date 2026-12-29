require "rails_helper"

# Whose goods lie in stock at the supplier, from the database alone (#168).
RSpec.describe Imports::GoodsArrived do
  let(:supplier) { create(:fnc_supplier) }
  let(:variants) { [ { name: "Regular", options: { "Edition" => "Regular" } }, { name: "Deluxe", options: { "Edition" => "Deluxe" } } ] }
  let(:listing) { supplier_listing(supplier: supplier, original_title: "【IN-STOCK】Dragon Studio Messmer", availability: "in_stock", last_scraped_at: Time.current, variants: variants) }
  let(:prepared) { Imports::Intake.call(listing).tap { |found| pair(found) } }

  # The import's variants, as the step that reads them leaves them.
  def pair(prepared)
    prepared.supplier_product.variants.order(:position).each_with_index do |variant, index|
      own = prepared.variants.create!(position: index, status: "active", variant_key: "v#{index}")
      own.sources.create!(product_variant: variant, role: "base")
    end
  end

  def arrival(at: prepared) = described_class.of([ at.id ])[at.id]
  def change(value, at) = create(:product_change, product: listing, change_type: "availability_change", field_name: "availability", previous_value: "x", new_value: value, detected_at: at)

  before { prepared }

  it "says so of a listing in stock, and since when the feed knows it" do
    expect(arrival).to have_attributes(since: nil)

    change("in_stock", 3.days.ago)
    change("preorder", 2.days.ago)
    last = change("in_stock", 1.day.ago)
    change("in_stock", 5.days.ago)

    expect(arrival.since).to be_within(1.second).of(last.detected_at)
    expect(arrival.after?(2.days.ago)).to be(false)
    expect(arrival.after?(Time.current)).to be(true)
    expect(arrival.after?(nil)).to be(false)
  end

  it "says nothing of a listing that is no more in stock, gone, never read, or was not read the last time" do
    [ { availability: "preorder" }, { availability: "out_of_stock" }, { availability: "discontinued" }, { availability: "unknown" }, { delisted_at: Time.current }, { last_scraped_at: nil },
      { last_error: { "class" => "Timeout" } }, { original_title: "【PRE-ORDER】Dragon Studio Messmer" } ].each do |attributes|
      ApplicationRecord.transaction do
        listing.update_columns(attributes)
        expect(arrival).to be_nil, attributes.inspect
        raise ActiveRecord::Rollback
      end
    end
  end

  it "says nothing while an add-on's own listing was a pre-order, also once that one closed: the version was never complete" do
    addon = supplier_listing(supplier: supplier, original_title: "【PRE-ORDER】Dragon Studio Messmer Base", availability: "preorder", last_scraped_at: Time.current, variants: [ { name: "Base (Pre-Order)" } ])
    prepared.variants.order(:position).first.sources.create!(product_variant: addon.variants.sole, role: "addon")
    expect(arrival).to be_nil
    addon.update!(availability: "discontinued")
    expect(arrival).to be_nil
  end

  it "says nothing where a version is offered as a pre-order, and does where that version is left out" do
    second = listing.variants.order(:position).last
    [ { availability: "preorder" }, { options: { "Edition" => "Deluxe (Pre-Order)" } }, { name: "Deluxe Preorder" } ].each do |attributes|
      ApplicationRecord.transaction do
        second.update_columns(attributes)
        expect(arrival).to be_nil, attributes.inspect
        prepared.variants.order(:position).last.update_columns(status: "excluded")
        expect(arrival).to be_present, attributes.inspect
        raise ActiveRecord::Rollback
      end
    end
  end

  it "says nothing where a version left out that is a pre-order has a variant in the shop" do
    listing.variants.order(:position).last.update_columns(availability: "preorder")
    left_out = prepared.variants.order(:position).last
    link = ShopProduct.create!(prepared_product: prepared, shopify_product_id: "gid://shopify/Product/7001", origin: "existing", linked_by: "p@example.com")
    %w[excluded withdrawn].each do |status|
      left_out.update_columns(status: status)
      expect(arrival).to be_present
      own = ShopVariant.create!(prepared_variant: left_out, shop_product: link, shopify_variant_id: "gid://shopify/ProductVariant/7101", inventory_item_id: "gid://shopify/InventoryItem/7201", basis: "paired")
      expect(described_class.of([ prepared.id ])).to eq({}), status
      own.destroy!
    end
  end

  it "says nothing where an add-on behind a version is a pre-order of its own" do
    addon = supplier_listing(supplier: supplier, original_title: "Dragon Studio Base", availability: "preorder")
    prepared.variants.first.sources.create!(product_variant: addon.variants.sole, role: "addon")

    expect(arrival).to be_nil
    addon.update_columns(availability: "in_stock")
    expect(arrival).to be_present
  end

  it "takes a sold-out version of a listing in stock for no doubt" do
    listing.variants.order(:position).last.update_columns(availability: "out_of_stock")
    expect(arrival).to be_present
  end

  it "asks the same few queries for one product and for many" do
    others = 3.times.map { |index| Imports::Intake.call(supplier_listing(supplier: supplier, original_title: "【IN-STOCK】Other #{index}", availability: "in_stock", last_scraped_at: Time.current)) }
    count = lambda do |ids|
      queries = 0
      counter = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { expect(described_class.of(ids).size).to eq(ids.size) }
      queries
    end
    expect(count.call([ prepared, *others ].map(&:id))).to eq(count.call([ prepared.id ])).and eq(3)
    expect(described_class.of([])).to eq({})
  end
end
