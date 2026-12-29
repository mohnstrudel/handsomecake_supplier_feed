require "rails_helper"

# The scheduled run sets goods that arrived from "In Production" to
# "Released in China" (owner, 2026-12-29, #168): with the stock where the
# stock is due, after it where it is not, within its limits, and without a
# word about the stock when it goes wrong. Against the stand-in shop only.
#
# P is a product the import created with a stock of 2 and "In Production";
# the supplier has it in stock, nothing of its stock is due, and no run read
# its warehouse location yet, as after the deploy or a take-over.
RSpec.describe Imports::Automation::Maintenances, "the warehouse location" do
  let(:supplier) { create(:fnc_supplier) }
  let(:berlin) { Time.find_zone("Europe/Berlin") }

  attr_reader :shop

  before do
    stub_stock_pipeline
    open_stock_shop
  end

  def at(hour, minute = 0, day: 16) = berlin.local(2026, 12, day, hour, minute)

  # The hourly run at that time, with what the supplier answers when a refill asks.
  def automate(time, env = {})
    allow(Shopify::Maintenance).to receive(:read_listings, &fresh_listings)
    travel_to(time) { with_env(stock_released.merge(env)) { Imports::Automation::Run.new(workspaces: import_workspaces).call.run } }
  end

  def product(number = 0, arrived: true)
    prepared = travel_to(at(8)) { kept_product(number, supplier: supplier) }
    goods_arrive(prepared, at: at(9)) if arrived
    prepared.shop_product.update!(warehouse_location: nil, warehouse_location_read_at: nil, warehouse_location_released_at: nil)
    prepared
  end

  def counts(run) = %i[places_read places_written places_failed places_waiting].map { |name| run.number(name) }
  def codes(run) = run.notes.map { |note| note["code"] }
  def maintenances(prepared) = prepared.shop_pushes.where(action: "maintain").order(:id)
  def attempts = ScheduledMaintenance.order(:id)
  def released?(prepared) = place_of(prepared) == WarehousePlaceHelpers::RELEASED
  def asked(name) = shopify_requests.count { |body| Shopify::Document.name(body["query"]) == name }
  def check(time = Time.current) = Imports::Automation::PlaceCheck.new(now: time)

  it "reads what no run read since the goods arrived, sets it where no stock is due, and never again" do
    p = product
    expect(check(at(10)).summary).to eq("due" => 0, "unread" => 1, "entries" => true, "given_up" => [])

    run = automate(at(10))

    expect(counts(run)).to eq([ 1, 1, 0, 0 ])
    expect(released?(p)).to be(true)
    expect(shop.mutations.map(&:first)).to eq([ "SetMetafields" ])
    expect(attempts.sole).to have_attributes(status: "done", place_only: true, lowers: false, cuts_to_zero: false)
    expect(maintenances(p).pluck(:dry_run, :status, :started_by)).to eq([ [ true, "planned", Imports::Automation::BY ], [ false, "done", Imports::Automation::BY ] ])

    shopify_requests.clear
    later = automate(at(11))
    expect(counts(later)).to eq([ 0, 0, 0, 0 ])
    expect(asked("WarehousePlaces")).to eq(0)
    expect(maintenances(p).count).to eq(2)
  end

  it "does nothing where the stock is not released, the stage is off, the shop is not named, or an administrator stopped it" do
    p = product
    [ { "IMPORT_AUTOMATION_STOCK" => "false" }, { "IMPORT_AUTOMATION" => "off" }, { "IMPORT_AUTOMATION_SHOP" => "other.myshopify.com" } ].each { |env| automate(at(10), env) }
    AutomationStop.create!(stopped_by: "owner@example.com")
    automate(at(11))

    expect(shop.mutations).to eq([])
    expect(released?(p)).to be(false)
  end

  it "takes it along where the stock is due, in one write, as one attempt of the stock" do
    p = product
    shop.sell(sku_of(0), 2)

    run = automate(at(10))

    expect(shop.mutations.map(&:first)).to eq(%w[SetStock SetMetafields])
    expect(run.number(:stock_written)).to eq(1)
    expect(counts(run)).to eq([ 0, 1, 0, 0 ])
    expect(attempts.sole).to have_attributes(place_only: false, status: "done")
    expect(released?(p)).to be(true)
  end

  it "does not hold the stock back, whatever the step comes to, and tries it on another day" do
    p = product
    { "refused" => -> { shop.refuse("SetMetafields", "Value is invalid") }, "not answered" => -> { shop.respond("SetMetafields", status: 500, body: "") },
      "not shown" => -> { shop.forget("SetMetafields") } }.each.with_index(16) do |(name, breaks), day|
      shop.sell(sku_of(0), 2)
      breaks.call
      # The supplier's listing is read anew, as every hour.
      supplier_says(p, at: at(9, 50, day: day))
      run = automate(at(10, day: day))

      expect(run.number(:stock_written)).to eq(1), name
      expect([ run.number(:stock_failed), run.stock_stop ]).to eq([ 0, nil ]), name
      expect(counts(run)[2]).to eq(1), name
      expect(codes(run)).to include("place_failed")
      expect(attempts.last.doubt?).to be(false), name
      expect(Imports::Automation::MaintenanceCheck.new(now: at(11, day: day)).in_doubt).to eq([]), name
      expect(ScheduledMaintenance.doubts_on(Date.new(2026, 12, day))).to eq(0)

      # The same day it is not sent again, and a sale is refilled.
      shop.accept("SetMetafields")
      shop.respond("SetMetafields")
      sent = shop.sent("SetMetafields").size
      shop.sell(sku_of(0), 2)
      expect(automate(at(12, day: day)).number(:stock_written)).to eq(1), name
      expect(shop.sent("SetMetafields").size).to eq(sent), name
    end

    # Three tries: given up, and said.
    expect(counts(automate(at(10, day: 20)))).to eq([ 0, 0, 0, 0 ])
    expect(check(at(11, day: 20)).summary["given_up"]).to eq([ p.id ])
  end

  it "ends its own writes and no stock write where one alone fails; the unknown outcome of a run that died blocks nothing" do
    first, second = product(0), product(1)
    shop.respond("SetMetafields", status: 500, body: "")

    run = automate(at(10))

    expect(counts(run)).to eq([ 2, 0, 1, 1 ])
    expect(run).to have_attributes(status: "done", stock_stop: nil)
    expect(attempts.sole).to have_attributes(place_only: true, status: "failed", doubt?: false)

    shop.respond("SetMetafields")
    died = automate(at(11)) && attempts.last
    ScheduledMaintenance.where(id: died.id).update_all(status: nil, finished_at: nil, shop_push_id: nil)
    shop.sell(sku_of(0), 2)
    run = automate(at(12))
    expect(attempts.find(died.id)).to have_attributes(status: "unknown", doubt?: false)
    expect(run.number(:stock_written)).to eq(1)
    expect(run.status).to eq("done")
    expect([ first, second ].map { |prepared| released?(prepared) }).to eq([ false, true ])
  end

  it "comes after every stock write, within what they left of the run's limit" do
    waiting, sold = product(0), product(1, arrived: false)
    supplier_says(sold, at: at(9), availability: "out_of_stock")

    run = automate(at(10), "IMPORT_AUTOMATION_STOCK_PER_RUN" => "1")

    expect(shop.mutations.map(&:first)).to eq([ "SetStock" ])
    expect(shop.stock_of(sku_of(1))).to eq(0)
    expect(counts(run)).to eq([ 1, 0, 0, 1 ])
    expect(released?(waiting)).to be(false)
    expect(counts(automate(at(11), "IMPORT_AUTOMATION_STOCK_PER_RUN" => "1"))).to eq([ 0, 1, 0, 0 ])
  end

  it "has a day's limit of its own, which takes none of the stock's" do
    products = 2.times.map { |number| product(number) }
    env = { "IMPORT_AUTOMATION_STOCK_PER_DAY" => "1" }

    run = automate(at(10), env)
    expect(counts(run)).to eq([ 2, 1, 0, 1 ])
    expect(codes(run)).to include("place_day_limit")
    expect(ScheduledMaintenance.day_limit_used_up?(Date.new(2026, 12, 16))).to be(false)

    shop.sell(sku_of(1), 2)
    run = with_env(env) { automate(at(11), env) }
    expect(run.number(:stock_written)).to eq(1)
    expect(products.map { |prepared| released?(prepared) }).to eq([ true, true ])
  end

  it "sets at most a few a run where no stock is due, the one looked at longest ago first" do
    stub_const("#{described_class}::PLACES_A_RUN", 2)
    products = 3.times.map { |number| product(number) }

    expect(counts(automate(at(10)))).to eq([ 3, 2, 0, 1 ])
    expect(products.map { |prepared| released?(prepared) }).to eq([ true, true, false ])
    expect(counts(automate(at(11)))).to eq([ 0, 1, 0, 0 ])
  end

  it "reads a part of many a run, by one request" do
    stub_const("#{described_class}::PLACES_READ", 2)
    3.times { |number| product(number) }

    # Each write is read back by the same query; the run's other dry runs read the third product on their way.
    expect(counts(automate(at(10)))).to eq([ 2, 2, 0, 0 ])
    expect(shopify_requests.filter_map { |body| body.dig("variables", "ids")&.size if Shopify::Document.name(body["query"]) == "WarehousePlaces" }).to eq([ 2, 1, 1 ])
    expect(counts(automate(at(11)))).to eq([ 0, 1, 0, 0 ])
  end

  it "needs no reading first of a product a run last read with \"In Production\"" do
    p = product
    p.shop_product.update!(warehouse_location: WarehousePlaceHelpers::IN_PRODUCTION, warehouse_location_read_at: at(8))

    expect(check(at(10)).summary).to include("due" => 1, "unread" => 0)
    expect(counts(automate(at(10)))).to eq([ 0, 1, 0, 0 ])
  end

  it "goes on with the run where the reading fails, and reads again the next hour" do
    p = product
    shop.respond("WarehousePlaces", shopify_ok({ "nodes" => nil }))

    run = automate(at(10))

    expect(codes(run)).to include("places_not_read")
    expect(run).to have_attributes(status: "done", shop_stop: nil, stock_stop: nil)
    expect(shop.mutations).to eq([])
    shop.respond("WarehousePlaces")
    automate(at(11))
    expect(released?(p)).to be(true)
  end

  it "leaves \"In Production\" alone that a person set back, and another value" do
    p = product
    automate(at(10))
    shop.mutations.clear
    set_place(p, WarehousePlaceHelpers::IN_PRODUCTION)
    [ 11, 12, 13 ].each { |hour| automate(at(hour)) }
    shop.sell(sku_of(0), 2)
    automate(at(14))

    expect(place_of(p)).to eq(WarehousePlaceHelpers::IN_PRODUCTION)
    expect(shop.mutations.map(&:first)).to eq([ "SetStock" ])
  end

  it "leaves a product alone whose stock is in doubt, or that a person is at, and one whose stock nobody took over" do
    p = product
    travel_to(at(9, 30)) { stock_attempt(p, status: "incomplete", push: p.shop_pushes.create!(dry_run: false, status: "incomplete", action: "maintain", started_by: Imports::Automation::BY,
                                                                                                                 problems: [ { "code" => "differs_after_write", "detail" => "x", "blocks" => false } ])) }
    expect(counts(automate(at(10)))).to eq([ 1, 0, 0, 1 ])

    other = product(1)
    other.shop_product.update!(origin: "existing")
    ShopVariant.where(shop_product: other.shop_product).update_all(managed_since: nil, managed_by: nil, location_id: nil, purchases_count_from: nil)
    expect(counts(automate(at(11)))).to eq([ 0, 0, 0, 1 ])
    expect(shop.mutations).to eq([])
  end

  it "asks the supplier nothing for it, and makes no dry run again and again of a product something is in the way of" do
    p = product
    supplier_says(p, at: at(9).ago(5.days))
    p.supplier_product.update_columns(availability: "in_stock")
    shop.products.delete(p.shop_product.shopify_product_id)
    ShopVariant.update_all(shop_available: 2)
    automate(at(10))
    runs = maintenances(p).count
    automate(at(11))

    expect(maintenances(p).count).to eq(runs)
    expect(Shopify::Maintenance).not_to have_received(:read_listings)
  end

  it "writes nothing where the shop changed between the dry run and the write" do
    p = product
    allow(Imports::Automation::Writer).to receive(:new).and_wrap_original do |original, **options|
      original.call(**options).tap do |writer|
        allow(writer).to receive(:stock).and_wrap_original do |write, *arguments|
          set_place(p, WarehousePlaceHelpers::GERMANY)
          write.call(*arguments)
        end
      end
    end

    run = automate(at(10))

    expect(counts(run)).to eq([ 1, 0, 0, 1 ])
    expect(shop.mutations).to eq([])
    expect(p.reload.shop_product.warehouse_location).to eq(WarehousePlaceHelpers::GERMANY)
  end

  it "notes an error of a product, counts it as a try, and goes on with the next" do
    first, second = product(0), product(1)
    allow_any_instance_of(Imports::Automation::DryRuns).to receive(:maintenance_for).and_wrap_original do |original, prepared, **options|
      raise "odd" if prepared.id == first.id

      original.call(prepared, **options)
    end

    run = automate(at(10))

    expect(counts(run)).to eq([ 2, 1, 1, 0 ])
    expect(codes(run)).to include("place_error")
    expect(run).to have_attributes(stock_errors: [], stock_stop: nil)
    expect(released?(second)).to be(true)
    expect(first.reload.shop_product.warehouse_location_tries).to eq(1)
    expect(check(at(11)).summary["due"]).to eq(0)
  end
end
