require "rails_helper"

# The scheduled run keeps the stock by itself (#30, part 1; owner,
# 2026-12-16, decisions A to D): maintenance runs of the stock alone, on its
# own dry runs, within its limits, and nothing else. Against the stand-in
# shop only, with IMPORT_AUTOMATION=dry_run, the switch on and the shop
# named, as the owner would set them on the app; no key, no shop, no
# supplier (the synchronisation that reads a listing is answered by a
# stand-in).
#
# P is a product the import created with one variant and a starting stock
# of 2 (offered 2), a pre-order without a stated number, nothing bought.
RSpec.describe Imports::Automation::Maintenances do
  let(:supplier) { create(:fnc_supplier) }
  let(:berlin) { Time.find_zone("Europe/Berlin") }
  let(:logged) { [] }

  attr_reader :shop

  before do
    stub_stock_pipeline
    open_stock_shop
    allow(EventLog).to receive(:write).and_wrap_original do |original, level, event, context|
      logged << [ level, event, context ]
      original.call(level, event, context)
    end
  end

  # 2026-12-16, a local time of the business day.
  def at(hour, minute = 0) = berlin.local(2026, 12, 16, hour, minute)

  def automate(env = {}, time: nil)
    run = -> { with_env(stock_released.merge(env)) { Imports::Automation::Run.new(workspaces: import_workspaces).call.run } }
    time ? travel_to(time) { run.call } : run.call
  end

  # P, created at 10:00 of the day; its listing last read at the time given.
  def product(number = 0, read: at(10), **attributes)
    prepared = travel_to(at(10)) { kept_product(number, supplier: supplier, **attributes) }
    supplier_says(prepared, at: read)
    prepared
  end

  # The synchronisation as the dry run's reader sees it: the listings read
  # (with what the supplier then says), a refusal, or the lock held.
  def supplier_answers(answer = :read, **says)
    asked = []
    allow(Shopify::Maintenance).to receive(:read_listings) do |ids|
      asked << ids.sort
      now = Time.current
      case answer
      when :read
        Product.where(id: ids).update_all(last_scraped_at: now, last_attempted_at: now, **says)
        []
      when :refused
        Product.where(id: ids.first).update_all(last_attempted_at: now)
        [ supplier.sync_runs.create!(mode: "refresh", trigger: "shop_push", status: "blocked", started_at: now, finished_at: now,
                                     error_summary: [ { "scope" => "product", "type" => "Http::BlockedError", "status" => 403, "message" => "refused", "product_id" => ids.first } ]) ]
      when :locked
        [ supplier.sync_runs.create!(mode: "refresh", trigger: "shop_push", status: "skipped", started_at: now, finished_at: now) ]
      end
    end
    asked
  end

  def stock_writes = shop.sent("SetStock").map { |variables| variables.dig("input", "quantities").sole.slice("changeFromQuantity", "quantity") }
  def maintenances(prepared = nil) = ShopPush.where(action: "maintain").then { |scope| prepared ? scope.where(prepared_product: prepared) : scope }.order(:id)
  def attempts = ScheduledMaintenance.order(:id)
  def entries(prepared) = kept_variant(prepared).stock_entries.order(:id).map { |entry| [ entry.reason, entry.change, entry.recorded_by ] }
  def codes(run) = run.notes.map { |note| note["code"] }
  def events(name) = logged.select { |_level, event, _context| event == name }.map(&:last)
  def numbers(run, *names) = names.map { |name| run.number(name) }
  def sold_out(prepared, at: Time.current) = supplier_says(prepared, at: at, availability: "out_of_stock")

  describe "scenario 1: a sale followed by an unchanged supplier stock" do
    it "replaces no unit one by one, refills once both are sold, and has nothing to do after its own write" do
      p1 = product(0, read: at(3, 40))
      asked = supplier_answers(:read)

      travel_to(at(10, 5)) { shop.sell(sku_of(0)) }
      run = automate(time: at(10, 30))
      expect(run).to have_attributes(status: "done", keeps_stock: true, stock_stop: nil)
      expect(kept_variant(p1)).to have_attributes(shop_available: 1)
      expect(maintenances).to be_empty
      expect(shop.mutations).to be_empty
      expect(asked).to be_empty

      travel_to(at(11, 10)) { shop.sell(sku_of(0)) }
      run = automate(time: at(11, 30))

      expect(asked).to eq([ [ listing_of(p1).id ] ])
      expect(run.number(:listings_read)).to eq(1)
      expect(stock_writes).to eq([ { "changeFromQuantity" => 0, "quantity" => 2 } ])
      expect(shop.mutations.map(&:first)).to eq(%w[SetStock])
      expect(entries(p1).last).to eq([ "refill", 2, Imports::Automation::BY ])
      expect(kept_variant(p1)).to have_attributes(shop_available: 2)
      expect(shop.stock_of(sku_of(0))).to eq(2)
      expect(maintenances.map { |push| [ push.started_by, push.dry_run, push.status ] }).to eq([ [ Imports::Automation::BY, true, "planned" ], [ Imports::Automation::BY, false, "done" ] ])
      expect(attempts.sole).to have_attributes(prepared_product_id: p1.id, lowers: false, status: "done", shop_push: maintenances.last, preview: maintenances.first, import_run: run)
      expect(numbers(run, :stock_written, :stock_failed, :stock_waiting)).to eq([ 1, 0, 0 ])
      expect(events("import.automation_stock").sole).to include(prepared_product: p1.id, status: "done", steps: [ "stock:ok" ])

      shop.mutations.clear
      run = automate(time: at(12, 30))
      expect(run.status).to eq("done")
      expect(maintenances.count).to eq(2)
      expect(shop.mutations).to be_empty
    end

    it "waits an hour where the hourly synchronisation holds the supplier's lock, and refills then" do
      p1 = product(0, read: at(3, 40))
      travel_to(at(11, 10)) { 2.times { shop.sell(sku_of(0)) } }
      supplier_answers(:locked)

      run = automate(time: at(11, 30))

      expect(shop.mutations).to be_empty
      expect(maintenances(p1).sole.notes.map { |note| note["code"] }).to include("refill_waits")
      expect(codes(run)).to include("reading_busy")
      expect(numbers(run, :stock_nothing, :stock_written)).to eq([ 1, 0 ])
      expect(attempts).to be_empty

      supplier_answers(:read)
      automate(time: at(12, 30))
      expect(stock_writes).to eq([ { "changeFromQuantity" => 0, "quantity" => 2 } ])
    end

    it "refills no more than the supplier states" do
      p1 = product(0, read: at(3, 40))
      travel_to(at(11, 10)) { 2.times { shop.sell(sku_of(0)) } }
      supplier_answers(:read)
      listing_of(p1).variants.update_all(stock_quantity: 1)

      automate(time: at(11, 30))

      expect(stock_writes).to eq([ { "changeFromQuantity" => 0, "quantity" => 1 } ])
    end
  end

  describe "scenario 2: the supplier's quantity drops" do
    # Q: in stock at the supplier, which states 5; 2 on offer.
    def in_stock(number = 1)
      prepared = product(number, availability: "in_stock")
      listing_of(prepared).variants.update_all(stock_quantity: 5)
      prepared
    end

    def states(prepared, quantity, read:) = travel_to(read) { listing_of(prepared).variants.update_all(stock_quantity: quantity) && supplier_says(prepared, at: read) }

    it "cuts first and asks the supplier nothing: 2 to 1, then 1 to 0" do
      q = in_stock
      asked = supplier_answers(:read)

      states(q, 1, read: at(14))
      run = automate(time: at(14, 30))
      expect(stock_writes).to eq([ { "changeFromQuantity" => 2, "quantity" => 1 } ])
      expect(entries(q).last).to eq([ "cut_back", -1, Imports::Automation::BY ])
      expect(kept_variant(q).shop_available).to eq(1)
      expect(attempts.last).to have_attributes(lowers: true, status: "done")
      expect(run.number(:stock_written)).to eq(1)

      travel_to(at(15)) { sold_out(q) }
      automate(time: at(15, 30))
      expect(stock_writes.last).to eq({ "changeFromQuantity" => 1, "quantity" => 0 })
      expect(entries(q).last).to eq([ "sold_out", -1, Imports::Automation::BY ])
      expect(shop.stock_of(sku_of(1))).to eq(0)

      expect(asked).to be_empty
    end

    it "has nothing to write where a unit was sold before its reading" do
      q = in_stock
      states(q, 1, read: at(14))
      travel_to(at(14, 29)) { shop.sell(sku_of(1)) }

      automate(time: at(14, 30))

      expect(kept_variant(q).shop_available).to eq(1)
      expect(shop.mutations).to be_empty
      expect(maintenances).to be_empty
    end

    it "sends nothing where a unit was sold between its dry run and its write, and takes the next product" do
      q = in_stock(1)
      other = in_stock(2)
      [ q, other ].each { |prepared| states(prepared, 1, read: at(14)) }
      sold = false
      allow_any_instance_of(Imports::Automation::Writer).to receive(:stock).and_wrap_original do |original, prepared, preview|
        (shop.sell(sku_of(1)) && sold = true) if prepared.id == q.id && !sold
        original.call(prepared, preview)
      end

      run = automate(time: at(14, 30))

      expect(maintenances(q).written.sole).to have_attributes(status: "blocked")
      expect(maintenances(q).written.sole.blockers.map { |problem| problem["code"] }).to eq([ "preview_outdated" ])
      expect(stock_writes).to eq([ { "changeFromQuantity" => 2, "quantity" => 1 } ])
      expect(shop.stock_of(sku_of(2))).to eq(1)
      expect(run).to have_attributes(status: "done", stock_stop: nil)
      expect(numbers(run, :stock_blocked, :stock_written)).to eq([ 1, 1 ])
      expect(Imports::Automation::MaintenanceCheck.new(now: at(14, 30)).refusal(q.reload)).to be_nil
    end

    it "overwrites nothing where a unit was sold during the write itself, and takes the next product" do
      q = in_stock(1)
      other = in_stock(2)
      [ q, other ].each { |prepared| states(prepared, 1, read: at(14)) }
      shop.sell_before_write(sku_of(1))

      run = automate(time: at(14, 30))

      expect(maintenances(q).written.sole).to have_attributes(status: "incomplete")
      expect(maintenances(q).written.sole.notes.map { |note| note["code"] }).to include("stock_changed_meanwhile")
      expect(entries(q).map(&:first)).to eq([ "starting_stock" ])
      expect(shop.stock_of(sku_of(1))).to eq(1)
      expect(shop.stock_of(sku_of(2))).to eq(1)
      expect(run).to have_attributes(status: "done", stock_stop: nil)
      expect(numbers(run, :stock_incomplete, :stock_written)).to eq([ 1, 1 ])
    end

    it "offers the owner's own units: 2 to 3 once, then nothing" do
      q = in_stock
      Imports::Decisions.new(q, by: ScheduledStockHelpers::PERSON).record_purchase(kept_variant(q), quantity: 3, purchased_on: Date.new(2026, 12, 16))
      q.decisions.update_all(created_at: at(9))

      automate(time: at(14, 30))
      expect(stock_writes).to eq([ { "changeFromQuantity" => 2, "quantity" => 3 } ])
      expect(entries(q).last.first).to eq("own_goods")

      automate(time: at(15, 30))
      expect(stock_writes.size).to eq(1)
    end

    # "A cut to 0 does not count against the day" (decision A of #30): a cut to
    # a number above 0, and a product that lowers one variant and raises
    # another, count like any write.
    it "writes a cut to 0 beyond the day's limit, and does not count it" do
      q = in_stock
      stock_attempt(create(:prepared_product), at: at(9), lowers: false)
      travel_to(at(14)) { sold_out(q) }

      run = automate({ "IMPORT_AUTOMATION_STOCK_PER_DAY" => "1" }, time: at(14, 30))

      expect(stock_writes).to eq([ { "changeFromQuantity" => 2, "quantity" => 0 } ])
      expect(attempts.last).to have_attributes(prepared_product_id: q.id, lowers: true, cuts_to_zero: true, status: "done")
      expect(ScheduledMaintenance.today(at(14, 30)).counted.count).to eq(1)
      expect(codes(run)).not_to include("stock_day_limit")
    end

    it "counts a cut to a number above 0 against the day: 2 to 1 waits for the day's limit" do
      q = in_stock
      stock_attempt(create(:prepared_product), at: at(9), lowers: false)
      states(q, 1, read: at(14))

      run = automate({ "IMPORT_AUTOMATION_STOCK_PER_DAY" => "1" }, time: at(14, 30))
      expect(shop.mutations).to be_empty
      expect(codes(run)).to include("stock_day_limit")
      expect(run.number(:stock_waiting)).to eq(1)

      automate({ "IMPORT_AUTOMATION_STOCK_PER_DAY" => "2" }, time: at(14, 40))
      expect(stock_writes).to eq([ { "changeFromQuantity" => 2, "quantity" => 1 } ])
      expect(attempts.last).to have_attributes(prepared_product_id: q.id, lowers: true, cuts_to_zero: false)
      expect(ScheduledMaintenance.today(at(14, 40)).counted.count).to eq(2)
    end

    it "counts a product that lowers one variant and raises another against the day" do
      q = in_stock
      stock_attempt(create(:prepared_product), at: at(9), lowers: false)
      travel_to(at(14)) { sold_out(q) }
      # As MaintenanceCheck#due reads such a product: it lowers, and is no cut to 0 alone.
      allow_any_instance_of(Imports::Automation::MaintenanceCheck).to receive(:due).and_wrap_original do |original|
        original.call.map { |item| item.with(lowers: true, cuts_to_zero: false) }
      end

      run = automate({ "IMPORT_AUTOMATION_STOCK_PER_DAY" => "1" }, time: at(14, 30))

      expect(shop.mutations).to be_empty
      expect(codes(run)).to include("stock_day_limit")
      expect(run.number(:stock_waiting)).to eq(1)
    end
  end

  describe "scenario 3: a sold-out product is available again" do
    # R stands at 0 after the supplier sold out (offered 0, shop 0).
    def at_zero
      r = product(2)
      travel_to(at(12)) { sold_out(r) }
      automate(time: at(12, 30))
      expect(shop.stock_of(sku_of(2))).to eq(0)
      shop.mutations.clear
      travel_to(at(13, 50)) { supplier_says(r, availability: "in_stock") }
      r
    end

    it "reads the listing again and refills: 0 to 2" do
      r = at_zero
      asked = supplier_answers(:read)

      automate(time: at(14, 30))

      expect(asked).to eq([ [ listing_of(r).id ] ])
      expect(stock_writes).to eq([ { "changeFromQuantity" => 0, "quantity" => 2 } ])
      expect(entries(r).last).to eq([ "refill", 2, Imports::Automation::BY ])
      expect(kept_variant(r).shop_available).to eq(2)
    end

    it "refills nothing while a person paused it, and refills once it is released" do
      r = at_zero
      supplier_answers(:read)
      travel_to(at(14)) { Imports::Decisions.new(r, by: ScheduledStockHelpers::PERSON).pause("checking") }
      before = maintenances(r).count

      # "Released in China" alone is set: a pause does not hold it back (#168).
      run = automate(time: at(14, 30))
      expect(shop.mutations.map(&:first)).to eq([ "SetMetafields" ])
      expect(maintenances(r).count).to eq(before + 2)
      expect(run.number(:stock_waiting)).to eq(0)

      travel_to(at(14, 40)) { Imports::Decisions.new(r.reload, by: ScheduledStockHelpers::PERSON).release }
      automate(time: at(15, 30))
      expect(stock_writes).to eq([ { "changeFromQuantity" => 0, "quantity" => 2 } ])
    end

    it "asks a supplier nothing that refused its last synchronisation, and lists the product as waiting" do
      r = at_zero
      asked = supplier_answers(:read)
      travel_to(at(14)) { create(:sync_run, supplier: supplier, status: "blocked", started_at: at(14), finished_at: at(14)) }
      before = maintenances(r).count

      run = automate(time: at(14, 30))

      expect(asked).to be_empty
      expect(stock_writes).to be_empty
      # "Released in China" alone, which asks the supplier nothing (#168).
      expect(maintenances(r).count).to eq(before + 2)
      expect(run.number(:stock_waiting)).to eq(1)
      expect(Imports::Automation::MaintenanceCheck.new(now: at(14, 30)).summary["waiting"]).to eq("supplier_refused" => 1)
    end
  end

  describe "scenario 4: a webhook about the import's own write" do
    it "starts nothing" do
      p1 = product(0, read: at(3, 40))
      supplier_answers(:read)
      travel_to(at(11, 10)) { 2.times { shop.sell(sku_of(0)) } }
      automate(time: at(11, 30))
      variant = kept_variant(p1)
      written_at = variant.shop_available_at
      shop.mutations.clear

      event = ->(available, updated) do
        StockWebhookEvent.create!(webhook_id: SecureRandom.uuid, inventory_item_id: variant.inventory_item_id, location_id: StockHelpers::STOCK_LOCATION,
                                  available: available, shop_updated_at: updated, received_at: at(11, 31))
      end
      outcomes = travel_to(at(11, 31)) do
        [ event.call(2, written_at), event.call(0, written_at - 1.minute) ].map { |delivered| StockWebhookJob.perform_now(delivered.id) && delivered.reload.outcome }
      end

      expect(outcomes).to eq(%w[recorded older])
      expect(ActiveJob::Base.queue_adapter.enqueued_jobs.map { |job| job["job_class"] }.uniq - %w[StockWebhookJob]).to eq([])
      expect(variant.reload.shop_available).to eq(2)
      travel_to(at(11, 32)) { expect(Imports::Automation::MaintenanceCheck.new.due).to eq([]) }

      pushes = maintenances(p1).count
      automate(time: at(12, 30))
      expect(maintenances(p1).count).to eq(pushes)
      expect(shop.mutations).to be_empty
    end
  end

  describe "the switch and the shop" do
    it "writes only where the switch says true" do
      p1 = product
      sold_out(p1, at: at(10, 10))

      [ "yes", "1", "on", "false", nil ].each do |value|
        run = automate({ "IMPORT_AUTOMATION_STOCK" => value }, time: at(10, 30))
        expect(run.keeps_stock).to be(false)
        expect(shopify_operations).not_to include("StockLevels")
      end
      expect(shop.mutations).to be_empty
      expect(maintenances).to be_empty

      automate({ "IMPORT_AUTOMATION_STOCK" => " TRUE " }, time: at(11, 30))
      expect(stock_writes).to eq([ { "changeFromQuantity" => 2, "quantity" => 0 } ])
    end

    it "does nothing in the stage off, the switch on" do
      p1 = product
      sold_out(p1, at: at(10, 10))

      expect(automate({ "IMPORT_AUTOMATION" => "off" }, time: at(10, 30))).to be_nil
      expect(ImportRun.count).to eq(0)
      expect(shopify_requests).to be_empty
    end

    it "sends nothing where IMPORT_AUTOMATION_SHOP is unset or another shop" do
      p1 = product
      sold_out(p1, at: at(10, 10))

      [ nil, "other-shop.myshopify.com" ].each do |domain|
        run = automate({ "IMPORT_AUTOMATION_SHOP" => domain }, time: at(10, 30))
        expect(run.stock_stop).to eq("shop_not_named")
        expect(codes(run)).to include("shop_not_named")
      end
      expect(shop.mutations).to be_empty
      expect(maintenances).to be_empty
    end

    %w[dry_run drafts].each do |stage|
      it "leaves a run in the stage #{stage} as it was with the switch off: no stock reading, no maintenance, no stock writer" do
        p1 = product
        sold_out(p1, at: at(10, 10))
        expect(described_class).not_to receive(:new)
        expect_any_instance_of(Imports::Automation::Writer).not_to receive(:stock)
        expect(Shopify::Client).not_to receive(:new).with(hash_including(allow_mutations: true)) if stage == "dry_run"

        run = automate({ "IMPORT_AUTOMATION" => stage, "IMPORT_AUTOMATION_STOCK" => nil }, time: at(10, 30))

        expect(run).to have_attributes(keeps_stock: false, stock_stop: nil)
        expect(shopify_operations).not_to include("StockLevels")
        expect(maintenances).to be_empty
        expect(ScheduledMaintenance.count).to eq(0)
        expect(run.counts.slice(*ImportRun::STOCK).values).to all(eq(0))
      end
    end
  end

  describe "what it writes" do
    it "sends SetStock and nothing else, also where a person's run would write a discount and prices" do
      p1 = product
      variant = kept_variant(p1)
      travel_to(at(10, 5)) do
        Imports::Decisions.new(p1, by: ScheduledStockHelpers::PERSON).set_discount(variant, amount: "50", ends_on: Date.new(2026, 12, 31))
      end
      sold_out(p1, at: at(10, 10))

      automate(time: at(10, 50))

      expect(shop.mutations.map(&:first)).to eq(%w[SetStock])
      expect(maintenances(p1).first.notes.map { |note| note["code"] }).to include("values_left")
      expect(maintenances(p1).map { |push| push.steps.map { |step| step["name"] } }).to all(eq(%w[stock]))
      expect(attempts.sole.status).to eq("done")

      person = travel_to(at(11, 30)) { with_env(stock_released) { Shopify::Push.new(by: ScheduledStockHelpers::PERSON, maintain: true).call(p1.reload) } }
      expect(person.steps.map { |step| step["name"] }).to include("prices")
    end

    it "never looks at the stock of a product the shop had that nobody took over" do
      had = stocked_product(origin: "existing", managed: false, listing: { availability: "out_of_stock" })
      shop_stated(had.shop_variants.sole, 5)

      run = automate(time: at(10, 30))

      expect(maintenances).to be_empty
      expect(shop.mutations).to be_empty
      expect(run.number(:stock_waiting)).to eq(0)
    end

    it "reads the shop's levels of the variants the import keeps and of no other" do
      kept = product
      had = stocked_product(skus: [ "other-studio-statue" ], origin: "existing", managed: false)

      automate(time: at(10, 30))

      asked = shopify_requests.select { |body| Shopify::Document.name(body["query"]) == "StockLevels" }.flat_map { |body| body.dig("variables", "ids") }
      expect(asked).to eq([ kept_variant(kept).inventory_item_id ])
      expect(asked).not_to include(had.shop_variants.sole.inventory_item_id)
    end

    it "writes what lowers first, also where the limit is 2 and the third was due longest, and asks the supplier nothing for a cut" do
      raised = product(0)
      Imports::Decisions.new(raised, by: ScheduledStockHelpers::PERSON).record_purchase(kept_variant(raised), quantity: 4, purchased_on: Date.new(2026, 12, 16))
      raised.shop_pushes.create!(dry_run: true, status: "planned", action: "maintain", started_by: Imports::Automation::BY, created_at: at(4), finished_at: at(4))
      first = product(1)
      second = product(2)
      [ first, second ].each { |prepared| sold_out(prepared, at: at(10, 10)) }
      asked = supplier_answers(:read)

      run = automate({ "IMPORT_AUTOMATION_STOCK_PER_RUN" => "2" }, time: at(10, 30))

      expect(attempts.map { |attempt| [ attempt.prepared_product_id, attempt.lowers ] }).to eq([ [ first.id, true ], [ second.id, true ] ])
      expect(codes(run)).to include("stock_run_limit")
      expect(run.number(:stock_waiting)).to eq(1)
      expect(asked).to be_empty
    end
  end

  describe "a product that waits" do
    let(:p1) { product.tap { |prepared| sold_out(prepared, at: at(10, 10)) } }

    {
      "person_at" => ->(prepared) { prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "maintain", started_by: ScheduledStockHelpers::PERSON, created_at: at(10, 15), finished_at: at(10, 15)) },
      # The shop shows neither the number the write started from nor the one it wrote.
      "stock_in_doubt" => ->(prepared) { stock_attempt(prepared, steps: [ [ kept_variant(prepared).inventory_item_id, 2, 0 ] ], status: "unknown", at: at(10, 20)) && shop.stock!(sku_of(0), 1) },
      "restless" => ->(prepared) { 6.times { |index| stock_attempt(prepared, at: at(8, index)) } },
      "looked_at" => ->(prepared) { prepared.shop_pushes.create!(dry_run: true, status: "blocked", action: "maintain", started_by: Imports::Automation::BY, problems: [ { "code" => "stock_location_unclear", "blocks" => true } ], created_at: at(10, 15), finished_at: at(10, 15)) }
    }.each do |code, setup|
      it "is skipped without a write or an attempt: #{code}" do
        instance_exec(p1, &setup)
        attempts_before = attempts.count
        pushes_before = maintenances(p1).count

        run = automate(time: at(10, 30))

        expect(shop.mutations).to be_empty
        expect(attempts.count).to eq(attempts_before)
        expect(maintenances(p1).count).to eq(pushes_before)
        expect(run.number(:stock_waiting)).to eq(1)
      end
    end
  end

  # #104: the shop's products are read to see whether one of them is this
  # statue. The stock of a linked product does not wait for that.
  describe "a reading of the shop's products that is not complete" do
    def readings = shopify_operations.count("ShopCatalogue")

    it "keeps no sold-out product on sale: the run cuts to 0, notes it once and reads them no further" do
      products = [ product(0), product(1), product(2) ]
      products.first(2).each { |prepared| sold_out(prepared, at: at(10)) }
      travel_to(at(10, 10)) { 2.times { shop.sell(sku_of(2)) } }
      supplier_answers(:read)
      shop.uncounted = 1

      run = automate({ "IMPORT_AUTOMATION_STOCK_PER_RUN" => "5" }, time: at(10, 30))

      expect(run).to have_attributes(status: "done", stock_stop: nil, shop_stop: nil)
      expect(stock_writes).to eq([ { "changeFromQuantity" => 2, "quantity" => 0 } ] * 2)
      expect(numbers(run, :stock_written, :stock_nothing, :stock_failed)).to eq([ 2, 1, 0 ])
      expect(run.notes.select { |note| note["code"] == "shop_not_read" }.sole["detail"]).to include("the shop counts 4, and 3 were read", "of the stock only the refills do")
      expect(readings).to eq(1)
      expect(events("import.automation_shop_not_read").sole).to eq(run: run.id, prepared_product: products.first.id)

      # The refill is due again at the next run, which reads them anew.
      shop.uncounted = 0
      expect(automate(time: at(11, 30)).number(:stock_written)).to eq(1)
      expect(shop.stock_of(sku_of(2))).to eq(2)
    end

    it "is the same where the request for them failed: no doubt, no stop" do
      sold_out(product(0), at: at(10))
      shop.on("ShopCatalogue") { raise Faraday::ConnectionFailed, "reset" }

      run = automate(time: at(10, 30))

      expect(run).to have_attributes(status: "done", stock_stop: nil, shop_stop: nil)
      expect(codes(run)).to include("shop_not_read")
      expect(attempts.sole.status).to eq("done")
      expect(shop.stock_of(sku_of(0))).to eq(0)
    end

    it "in the write alone fails nothing: the shop's client met no error of the write" do
      sold_out(product(0), at: at(10))
      asked = 0
      shop.on("ShopCatalogue") { raise Faraday::ConnectionFailed, "reset" if (asked += 1) > 1 && shop.sent("SetStock").empty? }

      run = automate(time: at(10, 30))

      expect(asked).to be > 1
      expect(run).to have_attributes(status: "done", stock_stop: nil)
      expect(attempts.sole.status).to eq("done")
      expect(shop.stock_of(sku_of(0))).to eq(0)
    end
  end

  describe "the gates" do
    it "begins nothing while an administrator stopped the scheduled run's writes" do
      p1 = product
      sold_out(p1, at: at(10, 10))
      travel_to(at(10, 20)) { AutomationStop.create!(stopped_by: ScheduledStockHelpers::PERSON) }

      run = automate(time: at(10, 30))

      expect(run.stock_stop).to eq("stopped_by_person")
      expect(shop.mutations).to be_empty
      expect(maintenances).to be_empty
    end

    {
      "stopped_by_person" => -> { AutomationStop.create!(stopped_by: ScheduledStockHelpers::PERSON) },
      "stock_not_released" => -> { save_setting("IMPORT_AUTOMATION_STOCK", "false") }
    }.each do |code, between|
      it "ends between two products: #{code}" do
        first = product(1)
        second = product(2)
        [ first, second ].each { |prepared| sold_out(prepared, at: at(10, 10)) }
        allow_any_instance_of(Imports::Automation::Writer).to receive(:stock).and_wrap_original do |original, *arguments|
          original.call(*arguments).tap { instance_exec(&between) }
        end

        run = automate(time: at(10, 30))

        expect(stock_writes.size).to eq(1)
        expect(run.stock_stop).to eq(code)
        expect(run.number(:stock_waiting)).to eq(1)
      end
    end

    it "ends between two products where the stage was switched off, and the run with it" do
      first = product(1)
      second = product(2)
      [ first, second ].each { |prepared| sold_out(prepared, at: at(10, 10)) }
      allow_any_instance_of(Imports::Automation::Writer).to receive(:stock).and_wrap_original do |original, *arguments|
        original.call(*arguments).tap { save_setting("IMPORT_AUTOMATION", "off") }
      end

      run = automate(time: at(10, 30))

      expect(stock_writes.size).to eq(1)
      expect(run.stock_stop).to eq("stock_not_released")
      expect(codes(run)).to include("stage_off")
    end

    it "sends the shop nothing further where it refused the reading of the levels: no write, no dry run, no draft" do
      p1 = product
      sold_out(p1, at: at(10, 10))
      allow(shop).to receive(:answer).and_wrap_original do |original, body|
        Shopify::Document.name(body["query"]) == "StockLevels" ? shopify_denied("inventoryItems", "read_inventory") : original.call(body)
      end
      # The product's latest push is a person's write: without the refusal its dry run would be due.
      expect(Imports::Automation::DryRuns.new(run: ImportRun.new, now: -> { at(10, 30) }, over_time: -> { false }).due_ids).to eq([ p1.id ])

      run = automate(stock_released(stage: "drafts"), time: at(10, 30))

      expect(run).to have_attributes(status: "blocked", stock_stop: "shop_stopped", shop_stop: "shop_refused")
      expect(shopify_operations.last).to eq("StockLevels")
      expect(shopify_operations.count("StockLevels")).to eq(1)
      expect(run.dry_runs).to eq(0)
      expect(maintenances).to be_empty
      expect(ScheduledDraft.count).to eq(0)
      expect(shop.mutations).to be_empty
    end

    { "the run's time box" => { "IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS" => "2400", elapsed: 2401 },
      "the latest start" => { "IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS" => "3300", elapsed: 45.minutes.to_i + 1 } }.each do |name, setting|
      it "begins no further product once #{name} is past" do
        first = product(1)
        second = product(2)
        [ first, second ].each { |prepared| sold_out(prepared, at: at(10, 10)) }
        seconds = 0
        allow_any_instance_of(Imports::Automation::Writer).to receive(:stock).and_wrap_original do |original, *arguments|
          original.call(*arguments).tap { seconds = setting[:elapsed] }
        end
        env = stock_released.merge(setting.except(:elapsed))

        run = travel_to(at(10, 30)) { with_env(env) { Imports::Automation::Run.new(workspaces: import_workspaces, clock: -> { seconds }).call.run } }

        expect(stock_writes.size).to eq(1)
        expect(attempts.sole.prepared_product_id).to eq(first.id)
        expect(run).to have_attributes(status: "time_box", stock_stop: nil)
        expect(codes(run).count("time_box")).to eq(1)
        expect(run.number(:stock_waiting)).to eq(1)
      end
    end

    it "begins no further product after the supplier refused a refill's reading, also one that needs no reading" do
      refill = product(0, read: at(3, 40))
      raised = product(1, availability: "in_stock")
      Imports::Decisions.new(raised, by: ScheduledStockHelpers::PERSON).record_purchase(kept_variant(raised), quantity: 3, purchased_on: Date.new(2026, 12, 16))
      raised.decisions.update_all(created_at: at(9))
      travel_to(at(11, 10)) { 2.times { shop.sell(sku_of(0)) } }
      asked = supplier_answers(:refused)
      # Both raise, and neither was looked at: the refill, the older product, comes first.
      expect(refill.id).to be < raised.id

      run = automate(time: at(11, 30))

      expect(asked).to eq([ [ listing_of(refill).id ] ])
      expect(shop.mutations).to be_empty
      expect(attempts).to be_empty
      expect(run).to have_attributes(status: "blocked", stock_stop: "supplier_refused")
      expect(run.number(:stock_waiting)).to eq(1)
    end

    it "writes nothing where the shop is not configured" do
      p1 = product
      sold_out(p1, at: at(10, 10))

      run = automate({ "SHOPIFY_ADMIN_TOKEN" => nil }, time: at(10, 30))

      expect(run.stock_stop).to eq("shop_stopped")
      expect(shop.mutations).to be_empty
    end
  end

  describe "the dry run a write rests on" do
    # Outdated, as a sale in between makes it: nothing is sent, and the next run looks again.
    it "is a decision after it that blocks the write" do
      p1 = product
      sold_out(p1, at: at(10, 10))
      allow_any_instance_of(Imports::Automation::Writer).to receive(:stock).and_wrap_original do |original, prepared, preview|
        Imports::Decisions.new(prepared, by: ScheduledStockHelpers::PERSON).record_purchase(kept_variant(prepared), quantity: 1, purchased_on: Date.new(2026, 12, 16))
        original.call(prepared.reload, preview)
      end

      run = automate(time: at(10, 30))

      expect(shop.mutations).to be_empty
      write = p1.shop_pushes.written.where(started_by: Imports::Automation::BY).sole
      expect(write).to have_attributes(status: "blocked")
      expect(write.blockers.map { |problem| problem["code"] }).to eq([ "preview_outdated" ])
      expect(run).to have_attributes(stock_stop: nil, status: "done")
      expect(run.number(:stock_blocked)).to eq(1)
      expect(attempts.sole.status).to eq("blocked")
    end
  end

  describe "an error outside a write" do
    it "leaves the product to the next business day and goes on with the next product, the preparation and the dry runs" do
      first = product(1)
      second = product(2)
      [ first, second ].each { |prepared| sold_out(prepared, at: at(10, 10)) }
      allow(Shopify::ProductPlan).to receive(:call).and_wrap_original do |original, prepared, **options|
        raise ArgumentError, "secret detail" if prepared.id == first.id

        original.call(prepared, **options)
      end
      selections = 0
      allow_any_instance_of(Imports::Automation::Selection).to receive(:call).and_wrap_original do |original|
        selections += 1
        original.call
      end

      run = automate(time: at(10, 30))

      expect(stock_writes).to eq([ { "changeFromQuantity" => 2, "quantity" => 0 } ])
      expect(attempts.sole).to have_attributes(prepared_product_id: second.id, status: "done")
      expect(run).to have_attributes(status: "failed", stock_stop: nil, stock_errors: [ first.id ])
      expect(codes(run)).to include("stock_error")
      expect(run.notes.to_s).not_to include("secret detail")
      expect(events("import.automation_stock_error").sole).to eq(run: run.id, prepared_product: first.id, error: "ArgumentError")
      expect(selections).to eq(1)
      expect(run.dry_runs).to be_positive

      run = automate(time: at(11, 30))
      expect(stock_writes.size).to eq(1)
      expect(run.stock_errors).to eq([])
      expect(run.number(:stock_waiting)).to eq(1)
      expect(Imports::Automation::MaintenanceCheck.new(now: at(11, 30)).refusal(first.reload)&.code).to eq("stock_error")

      allow(Shopify::ProductPlan).to receive(:call).and_call_original
      automate(time: berlin.local(2026, 12, 17, 0, 30))
      expect(stock_writes.size).to eq(2)
      expect(attempts.last).to have_attributes(prepared_product_id: first.id, status: "done")
    end

    it "lets the run go on where the stock work as a whole broke off" do
      p1 = product
      sold_out(p1, at: at(10, 10))
      allow_any_instance_of(Imports::Automation::MaintenanceCheck).to receive(:due).and_raise(ArgumentError, "secret detail")
      selections = 0
      allow_any_instance_of(Imports::Automation::Selection).to receive(:call).and_wrap_original do |original|
        selections += 1
        original.call
      end

      run = automate(time: at(10, 30))

      expect(run).to have_attributes(status: "failed", stock_stop: "stock_error")
      expect(codes(run)).to include("stock_error")
      expect(run.notes.to_s).not_to include("secret detail")
      expect(events("import.automation_stock_failed").sole).to eq(run: run.id, error: "ArgumentError")
      expect(shop.mutations).to be_empty
      expect(selections).to eq(1)
      expect(run.dry_runs).to be_positive
    end
  end

  describe "a write that does not go through" do
    it "ends the run's stock writes where it was blocked for anything but a change in between" do
      first = product(1)
      second = product(2)
      [ first, second ].each { |prepared| sold_out(prepared, at: at(10, 10)) }
      allow_any_instance_of(Imports::Automation::Writer).to receive(:stock).and_wrap_original do |original, prepared, preview|
        shop.products.delete(prepared.shop_product.shopify_product_id) if prepared.id == first.id
        original.call(prepared, preview)
      end

      run = automate(time: at(10, 30))

      expect(shop.mutations).to be_empty
      expect(run).to have_attributes(stock_stop: "write_blocked", status: "done")
      expect(attempts.sole).to have_attributes(prepared_product_id: first.id, status: "blocked")
      expect(run.number(:stock_waiting)).to eq(1)
    end

    it "leaves the product in doubt and ends the run's stock writes where the shop does not show what it wrote" do
      first = product(0)
      second = product(1)
      [ first, second ].each { |prepared| sold_out(prepared, at: at(10, 10)) }
      shop.on("SetStock") { shop.stock!(sku_of(0), 1) }

      run = automate(time: at(10, 30))

      expect(shop.sent("SetStock").size).to eq(1)
      expect(attempts.sole).to have_attributes(prepared_product_id: first.id, status: "incomplete")
      expect(run.stock_stop).to eq("write_differs")
      expect(Imports::Automation::MaintenanceCheck.new.in_doubt).to eq([ first.id ])
    end
  end

  describe "the limits" do
    it "counts attempts, a failed one included, by the business day and not the UTC day" do
      p1 = product(0, read: at(3, 40))
      travel_to(at(11, 10)) { 2.times { shop.sell(sku_of(0)) } }
      supplier_answers(:read)
      # 00:30 in Berlin is the day before in UTC; 23:30 the day before in Berlin is not today.
      stock_attempt(create(:prepared_product), at: at(0, 30), lowers: false, status: "failed")
      stock_attempt(create(:prepared_product), at: at(0, 30) - 1.hour, lowers: false)
      at(0, 30).utc.to_date.then { |utc_day| expect(utc_day).to eq(Date.new(2026, 12, 15)) }

      run = automate({ "IMPORT_AUTOMATION_STOCK_PER_DAY" => "1" }, time: at(11, 30))
      expect(shop.mutations).to be_empty
      expect(codes(run)).to include("stock_day_limit")
      expect(run.number(:stock_waiting)).to eq(1)

      run = automate({ "IMPORT_AUTOMATION_STOCK_PER_DAY" => "2" }, time: at(11, 40))
      expect(stock_writes).to eq([ { "changeFromQuantity" => 0, "quantity" => 2 } ])
      expect(attempts.last.prepared_product_id).to eq(p1.id)
    end

    it "lets a product rest after six writes in a business day (restless at the seventh)" do
      p1 = product
      sold_out(p1, at: at(10, 10))
      6.times { |index| stock_attempt(p1, at: at(9, index), lowers: true) }

      run = automate(time: at(10, 30))

      expect(shop.mutations).to be_empty
      expect(Imports::Automation::MaintenanceCheck.new(now: at(10, 30)).refusal(p1.reload)&.code).to eq("restless")
      expect(run.number(:stock_waiting)).to eq(1)
    end
  end

  describe "a write that fails" do
    def timeout_on_stock(keep:)
      shop.on("SetStock") do
        shop.stock!(sku_of(0), 2) if keep
        raise Faraday::TimeoutError, "execution expired"
      end
    end

    it "is sent once, ends the run's stock writes, enters nothing, and is written again by the next run where the shop shows the number it started from" do
      p1 = product
      sold_out(p1, at: at(10, 10))
      timeout_on_stock(keep: true)

      run = automate(time: at(10, 30))
      expect(shop.sent("SetStock").size).to eq(1)
      expect(run).to have_attributes(status: "blocked", stock_stop: "write_failed")
      expect(attempts.sole.status).to eq("failed")
      expect(entries(p1).map(&:first)).to eq([ "starting_stock" ])

      shop.on("SetStock") { }
      automate(time: at(11, 30))
      expect(shop.sent("SetStock").size).to eq(2)
      expect(attempts.last.status).to eq("done")
      expect(shop.stock_of(sku_of(0))).to eq(0)
    end

    it "leaves the product in doubt where the shop no longer shows the number it started from, and the report names it" do
      p1 = product
      sold_out(p1, at: at(10, 10))
      shop.on("SetStock") do
        shop.stock!(sku_of(0), 1)
        raise Faraday::TimeoutError, "execution expired"
      end

      automate(time: at(10, 30))
      shop.on("SetStock") { }
      run = automate(time: at(11, 30))

      expect(shop.sent("SetStock").size).to eq(1)
      expect(run.number(:stock_waiting)).to eq(1)
      expect(Imports::Automation::MaintenanceCheck.new.in_doubt).to eq([ p1.id ])
    end

    it "ends the business day's stock writes at the third" do
      p1 = product
      sold_out(p1, at: at(10, 10))
      2.times { |index| stock_attempt(create(:prepared_product), at: at(9, index), status: "failed") }
      timeout_on_stock(keep: true)

      automate(time: at(10, 30))
      shop.on("SetStock") { }
      run = automate(time: at(11, 30))

      expect(run.stock_stop).to eq("doubts_today")
      expect(shop.sent("SetStock").size).to eq(1)

      run = automate(time: berlin.local(2026, 12, 17, 0, 30))
      expect(run.stock_stop).to be_nil
      expect(shop.sent("SetStock").size).to eq(2)
    end

    it "ends the business day's stock writes at the third, a write the shop did not show as written counted" do
      p1 = product
      sold_out(p1, at: at(10, 10))
      differed = lambda do |index|
        other = create(:prepared_product)
        push = other.shop_pushes.create!(dry_run: false, status: "incomplete", action: "maintain", started_by: Imports::Automation::BY, finished_at: at(9, index),
                                         problems: [ { "code" => "differs_after_write", "detail" => "x" } ])
        stock_attempt(other, at: at(9, index), status: "incomplete", push: push)
      end
      stock_attempt(create(:prepared_product), at: at(8), status: "incomplete")
      2.times { |index| differed.call(index) }

      run = automate(time: at(10, 30))
      expect(run.stock_stop).to be_nil
      expect(shop.sent("SetStock").size).to eq(1)

      differed.call(2)
      travel_to(at(11)) { listing_of(p1).update_columns(availability: "in_stock") }
      run = automate(time: at(11, 30))
      expect(run.stock_stop).to eq("doubts_today")
      expect(ScheduledMaintenance.doubts_on(Date.new(2026, 12, 16))).to eq(3)
    end

    it "is failed where the shop's client met an error, whatever the push says, and leaves the product in doubt (#88)" do
      p1 = product
      sold_out(p1, at: at(10, 10))
      allow_any_instance_of(Imports::Automation::Writer).to receive(:stock).and_wrap_original do |original, *arguments|
        original.call(*arguments).tap { original.receiver.client.instance_variable_set(:@error, Shopify::RequestError.new("The request to Shopify failed: ConnectionFailed.")) }
      end

      run = automate(time: at(10, 30))

      # The shop took the number; the client's error makes the outcome a doubt all the same (decision D of #30).
      expect(shop.stock_of(sku_of(0))).to eq(0)
      expect(maintenances(p1).where(dry_run: false).sole.status).to eq("done")
      expect(attempts.sole.status).to eq("failed")
      expect(run).to have_attributes(status: "blocked", stock_stop: "write_failed")
      expect(ScheduledMaintenance.doubts_on(Date.new(2026, 12, 16))).to eq(1)
      expect(Imports::Automation::MaintenanceCheck.new.in_doubt).to eq([ p1.id ])
    end

    it "is failed where the write raised after its push was recorded (#88)" do
      p1 = product
      sold_out(p1, at: at(10, 10))
      allow_any_instance_of(Imports::Automation::Writer).to receive(:stock).and_wrap_original do |original, *arguments|
        original.call(*arguments)
        raise ArgumentError, "after the write"
      end

      run = automate(time: at(10, 30))

      expect(attempts.sole).to have_attributes(status: "failed", shop_push_id: maintenances(p1).where(dry_run: false).sole.id)
      expect(run).to have_attributes(status: "blocked", stock_stop: "write_failed")
      expect(Imports::Automation::MaintenanceCheck.new.in_doubt).to eq([ p1.id ])
    end

    it "is closed as unknown where its process died, and nothing is written twice" do
      p1 = product
      sold_out(p1, at: at(10, 10))
      shop.on("SetStock") { raise SignalException, "TERM" }

      expect { automate(time: at(10, 30)) }.to raise_error(SignalException)
      expect(attempts.sole).to have_attributes(status: nil, finished_at: nil)

      shop.on("SetStock") { }
      run = automate(time: at(11, 30))

      expect(attempts.sole.status).to eq("unknown")
      expect(run.status).to eq("blocked")
      expect(codes(run)).to include("stock_unknown")
      expect(events("import.automation_stock_unknown").sole).to include(prepared_product: p1.id)
      expect(shop.sent("SetStock").size).to eq(1)
    end
  end

  it "reads no listing for a product that lowers, also where another variant of it waits for a refill" do
    p1 = product(0, read: at(3, 40))
    travel_to(at(11, 10)) { 2.times { shop.sell(sku_of(0)) } }
    asked = supplier_answers(:read)
    # As if another variant of the product were lowered: the product counts as one that lowers.
    allow_any_instance_of(Imports::Automation::MaintenanceCheck).to receive(:due).and_wrap_original do |original|
      original.call.map { |item| item.with(lowers: true) }
    end

    run = automate(time: at(11, 30))

    expect(asked).to be_empty
    expect(shop.mutations).to be_empty
    expect(maintenances(p1).sole.notes.map { |note| note["code"] }).to include("refill_waits")
    expect(run.number(:stock_nothing)).to eq(1)
  end

  describe "the reading for a refill" do
    def dry_runs(limit: 10)
      run = ImportRun.create!(stage: "dry_run", status: "running", trigger: "cli", started_at: Time.current, batch_limit: limit, counts: ImportRun::COUNTS.index_with(0))
      Imports::Automation::DryRuns.new(run: run, now: -> { Time.current }, over_time: -> { false })
    end

    it "reads no more listings than the run's limit" do
      p1 = product(0)
      p2 = product(1)
      asked = supplier_answers(:read)
      reading = dry_runs(limit: 1)

      reading.read_for_refill([ listing_of(p1).id ])
      reading.read_for_refill([ listing_of(p2).id ])

      expect(asked).to eq([ [ listing_of(p1).id ] ])
    end

    it "reads nothing of a supplier that refused its latest synchronisation, and nothing further after a refusal" do
      p1 = product(0)
      p2 = product(1)
      asked = supplier_answers(:refused)
      reading = dry_runs

      reading.read_for_refill([ listing_of(p1).id ])
      expect(reading.reading_refused?).to be(true)
      reading.read_for_refill([ listing_of(p2).id ])
      expect(asked).to eq([ [ listing_of(p1).id ] ])

      fresh = dry_runs
      fresh.read_for_refill([ listing_of(p2).id ])
      expect(asked.size).to eq(1)
    end
  end

  it "ends the run where the supplier refused a refill's reading: blocked, nothing prepared, nothing further written" do
    p1 = product(0, read: at(3, 40))
    travel_to(at(11, 10)) { 2.times { shop.sell(sku_of(0)) } }
    supplier_answers(:refused)

    run = automate(time: at(11, 30))

    expect(run).to have_attributes(status: "blocked")
    expect(codes(run)).to include("reading_refused", "supplier_refused")
    expect(numbers(run, :steps_run, :products_again, :listings_new)).to eq([ 0, 0, 0 ])
    expect(shop.mutations).to be_empty
    expect(maintenances(p1).sole.notes.map { |note| note["code"] }).to include("refill_waits")
  end

  it "keeps off a product a person pushed less than half an hour ago, and outdates a person's maintenance dry run it wrote after" do
    p1 = product
    sold_out(p1, at: at(10, 10))
    preview = travel_to(at(10, 20)) { with_env(stock_released) { Shopify::Push.new(by: ScheduledStockHelpers::PERSON, maintain: true).call(p1.reload) } }
    expect(preview).to have_attributes(dry_run: true, status: "planned")

    automate(time: at(10, 30))
    expect(shop.mutations).to be_empty

    automate(time: at(10, 55))
    expect(stock_writes).to eq([ { "changeFromQuantity" => 2, "quantity" => 0 } ])

    create(:admin_user, email: ScheduledStockHelpers::PERSON)
    request = p1.shop_push_requests.create!(dry_run: false, confirms: preview, shop_domain: ShopifyHelpers::SHOP, requested_by: ScheduledStockHelpers::PERSON, created_at: at(10, 56))
    travel_to(at(10, 56)) { with_env(stock_released.merge("SHOPIFY_ADMIN_PUSH_ENABLED" => "true")) { ShopPushJob.perform_now(request.id) } }

    expect(p1.shop_pushes.written.where(started_by: ScheduledStockHelpers::PERSON).order(:id).last.blockers.map { |problem| problem["code"] }).to include("preview_outdated")
    expect(shop.sent("SetStock").size).to eq(1)
  end
end
