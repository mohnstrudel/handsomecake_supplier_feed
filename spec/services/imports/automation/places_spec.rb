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
    expect(check(at(10)).summary).to eq("due" => 0, "waiting" => {}, "unread" => 1, "entries" => true, "given_up" => [])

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

  it "comes after every stock write, also where they used the run's or the day's limit up, and takes nothing of either" do
    waiting, sold = product(0), product(1, arrived: false)
    supplier_says(sold, at: at(9), availability: "out_of_stock")

    run = automate(at(10), "IMPORT_AUTOMATION_STOCK_PER_RUN" => "1")

    expect(shop.mutations.map(&:first)).to eq(%w[SetStock SetMetafields])
    expect(shop.stock_of(sku_of(1))).to eq(0)
    expect(counts(run)).to eq([ 1, 1, 0, 0 ])
    expect(released?(waiting)).to be(true)

    # Two whose stock is due, and one of the warehouse location alone: the limits hold the stock back, and nothing else.
    third, = 2.times.map { |number| product(number + 2) }
    shop.sell(sku_of(0), 2)
    shop.sell(sku_of(1), 0)
    shop.sell(sku_of(3), 2)
    limits = { "IMPORT_AUTOMATION_STOCK_PER_RUN" => "1", "IMPORT_AUTOMATION_STOCK_PER_DAY" => "1" }
    run = automate(at(11), limits)
    expect(run.number(:stock_written)).to eq(1)
    expect(codes(run)).to include("stock_run_limit")
    expect(released?(third)).to be(true)
  end

  it "has no limit of the day, and takes none of the stock's" do
    products = 3.times.map { |number| product(number) }
    env = { "IMPORT_AUTOMATION_STOCK_PER_DAY" => "1", "IMPORT_AUTOMATION_STOCK_PER_RUN" => "1" }

    expect(counts(automate(at(10), env))).to eq([ 3, 3, 0, 0 ])
    expect(products.map { |prepared| released?(prepared) }).to all(be(true))
    expect(with_env(env) { ScheduledMaintenance.day_limit_used_up?(Date.new(2026, 12, 16)) }).to be(false)

    shop.sell(sku_of(1), 2)
    expect(automate(at(11), env).number(:stock_written)).to eq(1)
  end

  it "begins none once the run's time is over" do
    p = product
    allow_any_instance_of(described_class).to receive(:over_time?).and_wrap_original { |_original| p.reload.shop_product.warehouse_location_read_at.present? }

    run = automate(at(10))

    expect(counts(run)).to eq([ 1, 0, 0, 1 ])
    expect(codes(run)).to include("time_box")
    expect(released?(p)).to be(false)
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

  # What happens between the dry run of a product and its write.
  def between_dry_run_and_write
    allow(Imports::Automation::Writer).to receive(:new).and_wrap_original do |original, **options|
      original.call(**options).tap do |writer|
        allow(writer).to receive(:stock).and_wrap_original do |write, *arguments|
          yield
          write.call(*arguments)
        end
      end
    end
  end

  it "writes nothing where the shop changed between the dry run and the write" do
    p = product
    between_dry_run_and_write { set_place(p, WarehousePlaceHelpers::GERMANY) }

    run = automate(at(10))

    expect(counts(run)).to eq([ 1, 0, 0, 1 ])
    expect(shop.mutations).to eq([])
    expect(p.reload.shop_product.warehouse_location).to eq(WarehousePlaceHelpers::GERMANY)
  end

  it "never holds a stock write back: where only the warehouse location is not what the dry run showed, the stock goes" do
    p = product
    { "another value" => -> { set_place(p, WarehousePlaceHelpers::GERMANY) }, "a reading that failed" => -> { p.supplier_product.update_columns(last_error: { "class" => "Timeout" }) },
      "goods that arrived just now" => -> { set_place(p, WarehousePlaceHelpers::IN_PRODUCTION) } }.each.with_index(16) do |(name, change), day|
      supplier_says(p, at: at(9, 50, day: day))
      p.supplier_product.update_columns(last_error: nil)
      # Units of the owner's own: what is written does not hang on the supplier.
      ShopVariant.sole.purchases.create!(quantity: 1, purchased_on: Date.new(2026, 12, day), source: "manual", entered_by: "p@example.com") if day == 16
      set_place(p, name == "goods that arrived just now" ? WarehousePlaceHelpers::GERMANY : WarehousePlaceHelpers::IN_PRODUCTION)
      p.shop_product.update!(warehouse_location_released_at: nil, warehouse_location_tried_at: nil)
      shop.stock!(sku_of(0), 5)
      shop.mutations.clear
      between_dry_run_and_write(&change)

      run = automate(at(10, day: day))

      # What is due only now is set after the stock, on a dry run of its own.
      after = name == "goods that arrived just now" ? [ "SetMetafields" ] : []
      expect(shop.mutations.map(&:first)).to eq([ "SetStock", *after ]), name
      expect([ run.number(:stock_written), run.number(:stock_blocked), run.stock_stop ]).to eq([ 1, 0, nil ]), name
      expect(ScheduledMaintenance.of_stock.last).to have_attributes(status: "done", place_failed?: false), name
    end
  end

  it "holds the write back where the stock itself is not what the dry run showed" do
    p = product
    shop.sell(sku_of(0), 2)
    between_dry_run_and_write do
      set_place(p, WarehousePlaceHelpers::GERMANY)
      shop.stock!(sku_of(0), 1)
    end

    expect(automate(at(10)).number(:stock_blocked)).to eq(1)
    expect(shop.mutations).to eq([])
  end

  it "counts a value set right before the write as no failure and no try, alone and beside a stock write" do
    p = product
    shop.respond("SetMetafields") { |variables| set_place(p, WarehousePlaceHelpers::GERMANY) && shopify_ok(shop.set_metafields(variables)) }

    run = automate(at(10))

    expect(counts(run)).to eq([ 1, 0, 0, 1 ])
    expect(codes(run)).not_to include("place_failed")
    expect(attempts.last).to have_attributes(status: "incomplete", place_failed?: false, doubt?: false)
    expect(p.reload.shop_product.warehouse_location_tries).to eq(0)

    set_place(p, WarehousePlaceHelpers::IN_PRODUCTION)
    p.shop_product.update!(warehouse_location: WarehousePlaceHelpers::IN_PRODUCTION)
    # Not kept back: the next run takes it.
    expect(check(at(11)).summary).to include("due" => 1, "waiting" => {})
    shop.sell(sku_of(0), 2)
    run = automate(at(11))
    expect([ run.number(:stock_written), run.number(:stock_incomplete), run.number(:places_failed) ]).to eq([ 1, 0, 0 ])
    expect(place_of(p)).to eq(WarehousePlaceHelpers::GERMANY)
  end

  # Decision D of #30: what the shop does not show waits for a person.
  it "leaves a stock write the shop did not show in doubt, whatever became of the warehouse location beside it" do
    { "refused" => -> { shop.refuse("SetMetafields", "Value is invalid") }, "not answered" => -> { shop.respond("SetMetafields", status: 500, body: "") } }.each_with_index do |(name, breaks), number|
      p = product(number)
      shop.sell(sku_of(number), 2)
      shop.forget("SetStock")
      breaks.call
      sent = shop.sent("SetStock").size

      run = automate(at(10, day: 16 + number))
      expect([ run.number(:stock_incomplete), run.number(:stock_failed), run.stock_stop ]).to eq([ 1, 0, "write_differs" ]), name
      expect(attempts.last).to have_attributes(doubt?: true, place_failed?: true), name
      expect(codes(run)).to include("place_failed")

      # The next readings show the number the write started from, and it is not written again.
      2.times { |hour| automate(at(11 + hour, day: 16 + number)) }
      expect(shop.sent("SetStock").size).to eq(sent + 1), name
      expect(Imports::Automation::MaintenanceCheck.new(now: at(14, day: 16 + number)).in_doubt).to include(p.id), name
    end
  end

  it "leaves a paused or excluded product alone, keeps its stock, and says why it waits" do
    products = 3.times.map { |number| product(number) }
    products.each { |prepared| prepared.shop_product.update!(warehouse_location: WarehousePlaceHelpers::IN_PRODUCTION, warehouse_location_read_at: at(8)) }
    travel_to(at(8, 30)) do
      Imports::Decisions.new(products[0], by: "p@example.com").pause("checking")
      Imports::Decisions.new(products[1], by: "p@example.com").exclude("not ours")
    end
    products[2].update_columns(state: "excluded", eligibility: "excluded")
    shop.sell(sku_of(0), 2)
    supplier_says(products[0], at: at(9), availability: "in_stock", stock_quantity: 1)
    shop.stock!(sku_of(0), 2)

    expect(check(at(10)).summary).to include("due" => 0, "waiting" => { "paused" => 1, "excluded" => 2 })
    run = automate(at(10))

    expect(counts(run)[1]).to eq(0)
    expect(shop.sent("SetMetafields")).to eq([])
    expect(shop.mutations.map(&:first).uniq).to eq([ "SetStock" ])
  end

  # The summary asks only the products something is known of; whoever is left out must have no refusal.
  it "counts as due what the run would take, and names for the others the reason the run has" do
    products = 8.times.map { |number| product(number) }
    products.each { |prepared| prepared.shop_product.update!(warehouse_location: WarehousePlaceHelpers::IN_PRODUCTION, warehouse_location_read_at: at(8)) }
    # Their creation is long ago: no push says anything of them today.
    ShopPush.update_all(created_at: at(8, day: 10), finished_at: at(8, day: 10))
    _due, asked, pushed, doubted, errored, tried, set_back, waiting = products
    travel_to(at(9, 55)) do
      asked.update_columns(run_requested_at: Time.current)
      waiting.shop_push_requests.create!(dry_run: true, requested_by: "p@example.com")
      pushed.shop_pushes.create!(dry_run: true, status: "planned", action: "maintain", started_by: "p@example.com")
      stock_attempt(doubted, status: "incomplete", at: at(9, day: 13), push: doubted.shop_pushes.create!(created_at: at(9, day: 13), finished_at: at(9, day: 13), dry_run: false, status: "incomplete", action: "maintain", started_by: Imports::Automation::BY,
                                                                                     problems: [ { "code" => "differs_after_write", "detail" => "x", "blocks" => false } ]))
      ImportRun.create!(stage: "dry_run", status: "done", trigger: "cli", started_at: Time.current, finished_at: Time.current, batch_limit: 1, keeps_stock: true, stock_errors: [ errored.id ])
      tried.shop_product.update!(warehouse_location_tried_at: Time.current, warehouse_location_tries: 1)
      set_back.shop_product.update!(warehouse_location_released_at: Time.current)
    end
    check = check(at(10))

    expect(check.summary).to include("due" => 1, "waiting" => { "set_back" => 1, "tried_today" => 1, "person_at" => 3, "stock_in_doubt" => 1, "stock_error" => 1 })
    expect(check.due.map(&:prepared_id).count { |id| check.refusal(PreparedProduct.find(id)).nil? }).to eq(1)
    expect(check.summary["waiting"].keys - Imports::Automation::PlaceCheck::LABELS.keys).to eq([])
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
