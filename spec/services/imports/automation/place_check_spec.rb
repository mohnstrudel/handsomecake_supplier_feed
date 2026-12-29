require "rails_helper"

# What the pages say about "Released in China" (#168): why the shop's product
# still says "In Production" though the supplier has it in stock. From the
# database alone. How the run takes the products: places_spec.rb.
RSpec.describe Imports::Automation::PlaceCheck do
  let(:supplier) { create(:fnc_supplier) }
  let(:now) { Time.zone.local(2026, 12, 16, 12) }
  let(:p) { travel_to(now - 3.days) { kept_product(0, supplier: supplier) } }
  let(:link) { p.reload.shop_product }
  let(:person) { ScheduledStockHelpers::PERSON }

  attr_reader :shop

  before do
    stub_stock_pipeline
    open_stock_shop
    goods_arrive(p, at: now - 1.day)
    link.update!(warehouse_location: WarehousePlaceHelpers::IN_PRODUCTION, warehouse_location_read_at: now - 1.hour)
  end

  def outlook(env = stock_released) = with_env(env) { described_class.new(now: now).outlook(p.reload) }
  def reason(env = stock_released) = outlook(env)&.code

  def leave(shop_product)
    shop_product.update!(origin: "existing")
    ShopVariant.where(shop_product: shop_product).update_all(managed_since: nil, managed_by: nil, location_id: nil, purchases_count_from: nil)
  end

  it "says that one of the next runs sets it, or reads the shop first" do
    expect(outlook).to have_attributes(code: "next_run", detail: "One of the next scheduled runs sets \"Released in China\".")

    link.update!(warehouse_location: nil, warehouse_location_read_at: nil)
    expect(reason).to eq("next_reading")
  end

  it "says nothing where there is nothing to say: another value, no stock at the supplier, no product in the shop" do
    [ WarehousePlaceHelpers::RELEASED, WarehousePlaceHelpers::GERMANY, nil ].each do |value|
      link.update!(warehouse_location: value)
      expect(outlook).to be_nil, value.inspect
    end
    link.update!(warehouse_location: WarehousePlaceHelpers::IN_PRODUCTION)
    p.supplier_product.update_columns(availability: "preorder")
    expect(outlook).to be_nil
    expect(described_class.new(now: now).outlook(Imports::Intake.call(supplier_listing(supplier: supplier, original_title: "Another", availability: "in_stock")))).to be_nil
  end

  it "names what keeps the run from it" do
    {
      "not_taken_over" => -> { leave(link) },
      "paused" => -> { p.update_columns(hold: "paused") },
      "excluded" => -> { p.update_columns(state: "excluded") },
      "place_locked" => -> { p.correct(warehouse_location: "In Production") && p.save! },
      "set_back" => -> { link.update!(warehouse_location_released_at: now - 2.hours) },
      "tried_today" => -> { link.update!(warehouse_location_tried_at: now - 1.hour, warehouse_location_tries: 1) },
      "given_up" => -> { link.update!(warehouse_location_tried_at: now - 1.day + 1.hour, warehouse_location_tries: 3) },
      "not_arrived" => -> { p.supplier_product.update_columns(last_error: { "class" => "Timeout" }) },
      "person_at" => -> { p.update_columns(run_requested_at: now) },
      "entries_missing" => -> { ShopReference.where(handle: "warehouse-china").delete_all },
      "stopped" => -> { AutomationStop.create!(stopped_by: person) }
    }.each do |code, change|
      ApplicationRecord.transaction do
        change.call
        found = outlook
        expect(found&.code).to eq(code)
        expect(found.detail).to match(/\A[A-Z].*\.\z/)
        raise ActiveRecord::Rollback
      end
      p.reload
    end
    expect(reason(stock_released.merge("IMPORT_AUTOMATION_STOCK" => "false"))).to eq("not_released")
  end

  it "asks the same queries for one product and for many of which nothing is known" do
    products = [ p, *3.times.map { |number| travel_to(now - 3.days) { kept_product(number + 1, supplier: supplier) } } ]
    products.drop(1).each do |prepared|
      goods_arrive(prepared, at: now - 1.day)
      prepared.shop_product.update!(warehouse_location: WarehousePlaceHelpers::IN_PRODUCTION, warehouse_location_read_at: now - 1.hour)
    end
    count = lambda do |ids|
      queries = 0
      counter = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" }
      ShopProduct.where.not(prepared_product_id: ids).update_all(warehouse_location: WarehousePlaceHelpers::GERMANY)
      ShopProduct.where(prepared_product_id: ids).update_all(warehouse_location: WarehousePlaceHelpers::IN_PRODUCTION)
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { expect(described_class.new(now: now).summary["due"]).to eq(ids.size) }
      queries
    end

    expect(count.call([ p.id ])).to eq(count.call(products.map(&:id)))
  end
end
