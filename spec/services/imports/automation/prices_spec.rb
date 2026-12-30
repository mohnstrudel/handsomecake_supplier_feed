require "rails_helper"

# The scheduled run writes the prices by itself (IMPORT_AUTOMATION_PRICES,
# #30, part 2; owner, 2026-12-16, decisions B and E): a price that rose, the
# cost, a warehouse location a person set and the discounts a person
# entered, after the stock and in runs of their own. Against the stand-in
# shop only.
#
# P is a product the import created with a stock of 2, whose stock the
# import keeps; its price in the shop is the plan's.
RSpec.describe Imports::Automation::Prices do
  let(:supplier) { create(:fnc_supplier) }
  let(:berlin) { Time.find_zone("Europe/Berlin") }

  attr_reader :shop

  before do
    stub_stock_pipeline
    open_stock_shop
  end

  RELEASED = { "IMPORT_AUTOMATION_PRICES" => "true" }.freeze

  def at(hour, minute = 0, day: 16) = berlin.local(2026, 12, day, hour, minute)

  # The hourly run at that time.
  def automate(time, env = {})
    allow(Shopify::Maintenance).to receive(:read_listings, &fresh_listings)
    travel_to(time) { with_env(stock_released.merge(RELEASED).merge(env)) { Imports::Automation::Run.new(workspaces: import_workspaces).call.run } }
  end

  # P, compared with the shop once, so that nothing of it is due.
  def product(number = 0, seen: true)
    prepared = travel_to(at(8)) { kept_product(number, supplier: supplier) }
    if seen
      digest = PreparedProduct.where(id: prepared.id).pick(Arel.sql(Imports::Automation::PriceCheck::WANTED))
      prepared.shop_product.update!(prices_seen: digest)
    end
    prepared
  end

  def raise_price(prepared, by) = prepared.active_variants.sole.then { |variant| variant.update_columns(price_eur: variant.price_eur + by) && variant.price_eur }
  def set_cost(prepared, cost) = prepared.active_variants.sole.update_columns(cost_per_item_eur: BigDecimal(cost))
  # A person's entry, made at that time.
  def discount!(prepared, amount, at: self.at(9), **options) = travel_to(at) { Imports::Decisions.new(prepared, by: ScheduledStockHelpers::PERSON).set_discount(kept_variant(prepared), amount: amount, **options) }
  def ends_yesterday(prepared) = kept_variant(prepared).discounts.last.update_columns(ends_on: at(12).to_date - 1)
  def check(time = Time.current) = Imports::Automation::PriceCheck.new(now: time)

  def in_shop(prepared) = shop.products.values.flat_map { |found| found["variants"]["nodes"] }.detect { |variant| variant["id"] == kept_variant(prepared).shopify_variant_id }
  def price_of(prepared) = BigDecimal(in_shop(prepared)["price"])
  def compare_at_of(prepared) = in_shop(prepared)["compareAtPrice"]&.then { |amount| BigDecimal(amount) }
  def cost_of(prepared) = in_shop(prepared).dig("inventoryItem", "unitCost", "amount")
  def attempts = ScheduledMaintenance.of_prices.order(:id)
  def runs_of(prepared) = prepared.shop_pushes.where(action: "maintain").order(:id)
  def codes(run) = run.notes.map { |note| note["code"] }
  def counts(run) = %i[prices_written prices_incomplete prices_failed prices_blocked prices_nothing prices_left prices_waiting].map { |name| run.number(name) }
  def writes = shop.mutations.map(&:first)
  def asked(name) = shopify_requests.count { |body| Shopify::Document.name(body["query"]) == name }

  describe "the release" do
    it "sends and asks the same as before while the switch is off, whatever is due of the prices" do
      p = product
      raise_price(p, 100)
      discount!(p, 50)
      shop.sell(sku_of(0), 2)
      automate(at(10), "IMPORT_AUTOMATION_PRICES" => "false")

      expect(writes).to eq([ "SetStock" ])
      expect(ScheduledMaintenance.sole).to have_attributes(prices_only: false, status: "done")
      expect(ImportRun.last).to have_attributes(keeps_prices: false, price_stop: nil)
      expect(runs_of(p).flat_map { |push| push.notes.map { |note| note["code"] } }).to include("values_left").and(satisfy { |found| found.exclude?("stock_left") })
      expect(p.shop_product.reload.prices_looked_at).to be_nil

      # Nothing of the prices is asked for on the next run either: it reads the shop for no product.
      shopify_requests.clear
      automate(at(11), "IMPORT_AUTOMATION_PRICES" => "false")
      expect(asked("ProductState")).to eq(0)
    end

    it "writes nothing without the stock's switch, in the stage off, without the named shop, or stopped by an administrator" do
      p = product
      raise_price(p, 100)
      [ { "IMPORT_AUTOMATION_STOCK" => "false" }, { "IMPORT_AUTOMATION" => "off" }, { "IMPORT_AUTOMATION_SHOP" => "other.myshopify.com" } ].each { |env| automate(at(10), env) }
      AutomationStop.create!(stopped_by: "owner@example.com")
      expect(automate(at(11)).price_stop).to be_present

      expect(writes).to eq([])
      expect(attempts).to be_empty
    end

    it "takes the release back during the run: the write is refused where the switch went off after its dry run" do
      p = product
      raise_price(p, 100)
      shop.on("ProductState") { ENV["IMPORT_AUTOMATION_PRICES"] = "false" }
      run = automate(at(10))
      expect(writes).to eq([])
      expect(run.price_stop).to eq("prices_not_released")
    end

    it "asks again between the dry run and the write whether an administrator stopped it and whether the shop is named" do
      p = product
      raise_price(p, 100)
      stop = nil
      shop.on("ProductState") { stop ||= AutomationStop.stop!(by: "owner@example.com") }
      expect(automate(at(10)).price_stop).to eq("stopped_by_person")
      stop.release!(by: "owner@example.com")
      shop.on("ProductState") { ENV["IMPORT_AUTOMATION_SHOP"] = "other.myshopify.com" }
      expect(automate(at(11)).price_stop).to eq("shop_not_named")
      expect([ writes, attempts.count ]).to eq([ [], 0 ])
    end
  end

  describe "the values of a product the import created" do
    it "raises a price that rose, on its own dry run, and does not look again" do
      p = product
      wanted = raise_price(p, 100)

      run = automate(at(10))

      expect(price_of(p)).to eq(wanted)
      expect(writes).to eq([ "UpdateVariants" ])
      expect(counts(run)).to eq([ 1, 0, 0, 0, 0, 0, 0 ])
      expect(run).to have_attributes(status: "done", keeps_prices: true, price_stop: nil)
      expect(attempts.sole).to have_attributes(status: "done", prices_only: true, ends_discount: false, lowers: false, place_only: false)
      expect(runs_of(p).pluck(:dry_run, :status, :started_by)).to eq([ [ true, "planned", Imports::Automation::BY ], [ false, "done", Imports::Automation::BY ] ])
      # The prepared price is what it was: nothing of the shop is written into it.
      expect(p.active_variants.sole.price_eur).to eq(wanted)

      shopify_requests.clear
      expect(counts(automate(at(11)))).to eq([ 0 ] * 7)
      expect(asked("ProductState")).to eq(0)
      expect(runs_of(p).count).to eq(2)
    end

    it "raises a price a person lowered in Shopify when it next writes that product's prices (decision E), and leaves a higher one" do
      p, q = product(0), product(1)
      in_shop(p)["price"] = "10.00"
      in_shop(q)["price"] = "9999.00"
      # Nothing of the plan changed: nothing calls for a run.
      expect(counts(automate(at(10)))).to eq([ 0 ] * 7)

      wanted = raise_price(p, 1)
      raise_price(q, 1)
      run = automate(at(11))

      expect(price_of(p)).to eq(wanted)
      expect(price_of(q)).to eq(9999)
      expect(counts(run)).to eq([ 1, 0, 0, 0, 1, 0, 0 ])
      expect(runs_of(q).sole.notes.map { |note| note["code"] }).to include("price_kept")
      expect(counts(automate(at(12)))).to eq([ 0 ] * 7)
    end

    it "looks at a product once after the switch-on, and finds the shop right" do
      p = product(seen: false)
      expect(counts(automate(at(10)))).to eq([ 0, 0, 0, 0, 1, 0, 0 ])
      expect(p.shop_product.reload).to have_attributes(prices_seen: be_present, prices_looked_at: be_present)
      expect(counts(automate(at(11)))).to eq([ 0 ] * 7)
      expect(writes).to eq([])
    end

    it "writes the cost over the one the import wrote, and leaves one a person set in Shopify" do
      p, q = product(0), product(1)
      [ p, q ].each { |prepared| set_cost(prepared, "111.11") }
      in_shop(q)["inventoryItem"]["unitCost"] = { "amount" => "77.00" }

      run = automate(at(10))

      expect(BigDecimal(cost_of(p))).to eq(BigDecimal("111.11"))
      expect(BigDecimal(cost_of(q))).to eq(77)
      expect(counts(run)).to eq([ 1, 0, 0, 0, 1, 0, 0 ])
      expect(runs_of(q).sole.notes.map { |note| note["code"] }).to include("cost_kept")

      # What it wrote itself it may write over again.
      set_cost(p, "122.22")
      automate(at(11))
      expect(BigDecimal(cost_of(p))).to eq(BigDecimal("122.22"))
    end

    it "keeps no price of a product whose stock the import does not keep, or whose preparation is not complete" do
      p, q = product(0), product(1)
      [ p, q ].each { |prepared| raise_price(prepared, 100) }
      p.shop_product.shop_variants.update_all(managed_since: nil, managed_by: nil, purchases_count_from: nil)
      q.update_columns(state: "review")
      expect(counts(automate(at(10)))).to eq([ 0 ] * 7)
      expect(writes).to eq([])
    end

    it "waits where the plan is blocked, without a dry run" do
      p = product
      raise_price(p, 100)
      allow(Shopify::ProductPlan).to receive(:call).and_wrap_original do |original, *arguments, **options|
        original.call(*arguments, **options).then { |plan| plan.with(problems: plan.problems + [ Shopify::ProductPlan::Problem.new(code: "scale_missing", detail: "x", blocks: true) ]) }
      end
      expect(counts(automate(at(10)))).to eq([ 0, 0, 0, 0, 0, 0, 1 ])
      expect(runs_of(p)).to be_empty
    end
  end

  describe "the warehouse location a person set" do
    def person_says(prepared, place)
      travel_to(at(9)) { prepared.reload.tap { |row| row.correct(warehouse_location: place) }.save! }
    end

    it "is written over the one the import wrote, and not over another" do
      p, q = product(0), product(1)
      [ p, q ].each { |prepared| person_says(prepared, "Warehouse China") }
      set_place(q, WarehousePlaceHelpers::GERMANY)

      run = automate(at(10))

      expect(place_of(p)).to eq(WarehousePlaceHelpers::RELEASED)
      expect(place_of(q)).to eq(WarehousePlaceHelpers::GERMANY)
      expect(counts(run)).to eq([ 1, 0, 0, 0, 1, 0, 0 ])
      expect(runs_of(q).sole.notes.map { |note| note["code"] }).to include("place_kept")

      # And set back on the page: over the one this run wrote.
      person_says(p, "In Production")
      automate(at(11))
      expect(place_of(p)).to eq(WarehousePlaceHelpers::IN_PRODUCTION)
    end

    it "is not written where nobody set it: what the listing says of the place is the stock run's (#168), once" do
      p = product
      p.shop_product.update!(warehouse_location: nil, warehouse_location_read_at: nil, warehouse_location_released_at: nil)
      goods_arrive(p, at: at(9))
      p.update_columns(warehouse_location: "Warehouse China")
      raise_price(p, 100)

      automate(at(10))
      automate(at(11))

      expect(place_of(p)).to eq(WarehousePlaceHelpers::RELEASED)
      expect(place_writes.size).to eq(1)
      expect(attempts.sole.shop_push.steps.map { |step| step["name"] }).to eq([ "prices" ])
    end

    it "is not written where the preparation read it and nobody set it, whatever the shop has" do
      p = product
      p.update_columns(warehouse_location: "Warehouse China")
      raise_price(p, 100)
      automate(at(10))
      expect(place_of(p)).to eq(WarehousePlaceHelpers::IN_PRODUCTION)
      expect(writes).to eq([ "UpdateVariants" ])
    end

    it "leaves \"Released in China\" to the stock run also where a person set it, so that it is never written twice" do
      p = product
      p.shop_product.update!(warehouse_location: nil, warehouse_location_read_at: nil, warehouse_location_released_at: nil)
      goods_arrive(p, at: at(9))
      person_says(p, "Warehouse China")
      # The stock run's write of it is refused; the run of the prices does not step in.
      shop.refuse("SetMetafields", "Value is invalid")
      automate(at(10))
      expect(shop.sent("SetMetafields").size).to eq(1)
      expect(attempts).to be_empty
    end
  end

  it "leaves a place a person set in Shopify after the run wrote theirs, and is not turned back by the stock run where they set \"In Production\"" do
    p = product
    goods_arrive(p, at: at(9))
    travel_to(at(9)) { p.reload.tap { |row| row.correct(warehouse_location: "In Production") }.save! }
    set_place(p, WarehousePlaceHelpers::RELEASED)
    3.times { |hour| automate(at(10 + hour)) }
    expect(shop.sent("SetMetafields")).to eq([])
    expect(place_of(p)).to eq(WarehousePlaceHelpers::RELEASED)
  end

  describe "a discount" do
    it "goes live at the next run, follows a price that rose and ends by itself after its last day" do
      p = product
      regular = price_of(p)
      discount!(p, 50)

      automate(at(10))
      expect([ price_of(p), compare_at_of(p) ]).to eq([ regular - 50, regular ])

      raise_price(p, 100)
      automate(at(11))
      expect([ price_of(p), compare_at_of(p) ]).to eq([ regular + 50, regular + 100 ])

      ends_yesterday(p)
      run = automate(at(12))
      expect([ price_of(p), compare_at_of(p) ]).to eq([ regular + 100, nil ])
      expect(run.number(:prices_written)).to eq(1)
      expect(attempts.last).to have_attributes(ends_discount: true, status: "done")
      expect(kept_variant(p).discounts.sole.closed_at).to be_present
      expect(counts(automate(at(13)))).to eq([ 0 ] * 7)
    end

    it "ends while something blocks the plan, and does not start" do
      p, q = product(0), product(1)
      regular = price_of(p)
      discount!(p, 50)
      automate(at(10))
      ends_yesterday(p)
      discount!(q, 50, at: at(10, 5))
      [ p, q ].each { |prepared| prepared.update_columns(state: "review") }

      run = automate(at(11))

      expect([ price_of(p), compare_at_of(p) ]).to eq([ regular, nil ])
      expect(kept_variant(q).discounts.sole.written_at).to be_nil
      expect(counts(run)).to eq([ 1, 0, 0, 0, 0, 0, 1 ])
      expect(check(at(11)).summary["waiting"]).to eq("plan_blocked" => 1)
    end

    it "is all a product the shop had before gets: no price, no cost, no location" do
      p = product
      p.shop_product.update_columns(origin: "existing")
      p.shop_product.shop_variants.update_all(managed_since: nil, managed_by: nil, purchases_count_from: nil)
      raise_price(p, 100)
      set_cost(p, "111.11")
      p.reload.tap { |row| row.correct(warehouse_location: "Warehouse China") }.save!
      regular, cost, place = price_of(p), cost_of(p), place_of(p)
      expect(counts(automate(at(9)))).to eq([ 0 ] * 7)

      discount!(p, 50)
      run = automate(at(10))

      expect([ price_of(p), compare_at_of(p) ]).to eq([ regular - 50, regular ])
      expect([ cost_of(p), place_of(p) ]).to eq([ cost, place ])
      expect(run.number(:prices_written)).to eq(1)
    end

    it "leaves a price a person changed during it, says so, and looks again only after a person did something" do
      p = product
      discount!(p, 50)
      automate(at(10))
      in_shop(p)["price"] = "1.00"
      ends_yesterday(p)

      expect(counts(automate(at(11)))).to eq([ 0, 0, 0, 0, 1, 0, 0 ])
      expect(price_of(p)).to eq(1)
      expect(runs_of(p).last.notes.map { |note| note["code"] }).to include("discount_changed_in_shop")
      expect(check(at(12)).summary["waiting"]).to eq("looked_at" => 1)
      looks = runs_of(p).count
      expect(counts(automate(at(12)))).to eq([ 0, 0, 0, 0, 0, 0, 1 ])
      expect(runs_of(p).count).to eq(looks)

      # A person decides about the product: it is looked at again.
      travel_to(at(12, 5)) { Imports::Decisions.new(p.reload, by: ScheduledStockHelpers::PERSON).end_discount(kept_variant(p)) }
      ImportDecision.create!(prepared_product: p, action: "end_discount", decided_by: ScheduledStockHelpers::PERSON, created_at: at(12, 6)) if ImportDecision.where(prepared_product: p, created_at: at(12)..).none?
      expect(counts(automate(at(13)))[4]).to eq(1)
    end
  end

  describe "a write of a discount without an answer" do
    # The shop takes the write, and the answer is lost.
    def lose_answers = shop.on("UpdateVariants") { raise Faraday::TimeoutError, "execution expired" }
    def answer_again = shop.on("UpdateVariants") { }

    it "is settled by the next run: a start is adopted, and the discount ends when it is over" do
      p = product
      regular = p.active_variants.sole.price_eur
      discount!(p, 50)
      lose_answers
      expect(automate(at(10)).price_stop).to eq("write_failed")
      expect([ price_of(p), compare_at_of(p) ]).to eq([ regular - 50, regular ])
      answer_again
      ends_yesterday(p)

      expect(check(at(10, 30)).summary).to include("ends" => 1)
      run = automate(at(11))

      expect(run.number(:prices_written)).to eq(1)
      expect([ price_of(p), compare_at_of(p) ]).to eq([ regular, nil ])
      expect(kept_variant(p).discounts.sole).to be_closed
    end

    it "is looked at although the same discount was looked at before it, and closes an end the shop took" do
      p = product
      discount!(p, 50)
      automate(at(10))
      ends_yesterday(p)
      lose_answers
      automate(at(11))
      answer_again
      p.shop_product.update_columns(prices_looked_at: at(11, 1), prices_looked_for: check(at(11)).due.sole.then { |item| Digest::SHA256.hexdigest(JSON.generate([ item.ends, [], item.values ])) })
      expect(counts(automate(at(12)))).to eq([ 0, 0, 0, 0, 1, 0, 0 ])
      expect(kept_variant(p).discounts.sole).to be_closed
      expect(counts(automate(at(13)))).to eq([ 0 ] * 7)
    end
  end

  describe "a price that rose around a discount" do
    it "is in the shop once the discount ended" do
      p = product
      discount!(p, 50)
      automate(at(10))
      wanted = raise_price(p, 100)
      ends_yesterday(p)
      automate(at(11))
      expect([ price_of(p), compare_at_of(p) ]).to eq([ wanted, nil ])
      expect(counts(automate(at(12)))).to eq([ 0 ] * 7)
    end

    it "is not taken for compared while a stop of the discount leaves the price out, and is written once that is settled" do
      p = product
      in_shop(p)["compareAtPrice"] = "9999.00"
      discount!(p, 50)
      wanted = raise_price(p, 100)
      seen = p.shop_product.reload.prices_seen
      expect(counts(automate(at(10)))).to eq([ 0, 0, 0, 0, 1, 0, 0 ])
      expect(p.shop_product.reload.prices_seen).to eq(seen)

      in_shop(p)["compareAtPrice"] = nil
      travel_to(at(10, 30)) { Imports::Decisions.new(p.reload, by: ScheduledStockHelpers::PERSON).end_discount(kept_variant(p)) }
      automate(at(11))
      expect(price_of(p)).to eq(wanted)
    end
  end

  # A cost or a warehouse location sent without an answer is the import's own where the shop has exactly it.
  describe "a value sent without an answer" do
    it "is the import's own cost where the shop has it, and no other is" do
      p, q = product(0), product(1)
      [ p, q ].each { |prepared| set_cost(prepared, "111.11") }
      shop.on("UpdateVariants") { raise Faraday::TimeoutError, "execution expired" }
      automate(at(10))
      automate(at(11))
      shop.on("UpdateVariants") { }
      expect([ cost_of(p), cost_of(q) ].map { |cost| BigDecimal(cost) }).to eq([ BigDecimal("111.11") ] * 2)
      in_shop(q)["inventoryItem"]["unitCost"] = { "amount" => "77.00" }

      [ p, q ].each { |prepared| set_cost(prepared, "122.22") }
      automate(at(12))
      automate(at(13))

      expect([ cost_of(p), cost_of(q) ].map { |cost| BigDecimal(cost) }).to eq([ BigDecimal("122.22"), 77 ])
    end

    it "is the import's own warehouse location where the shop has it, also where the process stopped during the write" do
      p = product
      says = ->(place) { travel_to(at(9)) { p.reload.tap { |row| row.correct(warehouse_location: place) }.save! } }
      says.call("Warehouse China")
      automate(at(10))
      # A process that stopped leaves the attempt with its dry run, and no push.
      written = attempts.sole.shop_push_id
      attempts.update_all(status: nil, finished_at: nil, shop_push_id: nil)
      ShopPush.where(id: written).delete_all
      expect(place_of(p)).to eq(WarehousePlaceHelpers::RELEASED)

      says.call("In Production")
      automate(at(11))
      expect(place_of(p)).to eq(WarehousePlaceHelpers::IN_PRODUCTION)
    end
  end

  describe "the stock beside it" do
    it "keeps the stock first, in a run of its own, and neither says anything of the other" do
      p = product
      raise_price(p, 100)
      shop.sell(sku_of(0), 2)
      # The price write is refused: the stock is written, and is not in doubt.
      shop.refuse("UpdateVariants", "Price is invalid")

      run = automate(at(10))

      expect(writes).to eq(%w[SetStock UpdateVariants])
      expect(run).to have_attributes(stock_stop: nil, price_stop: "write_failed", status: "blocked")
      expect(ScheduledMaintenance.order(:id).pluck(:prices_only, :status)).to eq([ [ false, "done" ], [ true, "failed" ] ])
      expect(Imports::Automation::MaintenanceCheck.new(now: at(11)).in_doubt).to eq([])
      expect(ScheduledMaintenance.doubts_on(at(10).to_date)).to eq(0)
      expect(ScheduledMaintenance.price_doubts_on(at(10).to_date)).to eq(1)

      # And a dry run of the prices is not taken for a look at the stock.
      supplier_says(p, at: at(10, 50))
      shop.sell(sku_of(0), 2)
      expect(automate(at(11)).number(:stock_written)).to eq(1)
    end

    # Owner, 2026-12-13: the end of a discount is always written.
    describe "after a stock write that left a doubt" do
      attr_reader :p, :q, :r

      # P is sold out and its stock write fails; Q's price rose; R's discount is over, and its price rose too.
      def after_a_doubt
        @p, @q, @r = product(0), product(1), product(2)
        discount!(r, 50)
        automate(at(9, 30))
        @regular = raise_price(r, 0)
        ends_yesterday(r)
        [ q, r ].each { |prepared| raise_price(prepared, 100) }
        set_cost(r, "111.11")
        shop.sell(sku_of(0), 2)
        shop.mutations.clear
      end

      def expect_the_end_alone(run, stock_stop)
        expect(run).to have_attributes(stock_stop: stock_stop, price_stop: "stock_ended", keeps_prices: true)
        expect([ price_of(r), compare_at_of(r), kept_variant(r).discounts.last.closed? ]).to eq([ @regular + 100, nil, true ])
        expect(attempts.last).to have_attributes(prepared_product_id: r.id, ends_discount: true, status: "done")
        # Nothing else, of the same variant either.
        expect(price_of(q)).to eq(q.active_variants.sole.price_eur - 100)
        expect(BigDecimal(cost_of(r))).not_to eq(BigDecimal("111.11"))
        expect(counts(run)).to eq([ 1, 0, 0, 0, 0, 0, 1 ])
      end

      it "still ends the discounts that are over, and writes nothing else of the prices" do
        after_a_doubt
        shop.refuse("SetStock", "no")
        expect_the_end_alone(automate(at(10)), "write_failed")
        expect(p.shop_pushes.where(dry_run: false).last.status).to eq("failed")

        # With the stock right again the rest is written.
        shop.accept("SetStock")
        travel_to(at(10, 30)) { with_env(stock_released) { Shopify::Push.new(by: ScheduledStockHelpers::PERSON, maintain: true, supplier_reader: ->(_ids) { [] }).call(p.reload) } }
        expect(automate(at(11, 5)).price_stop).to be_nil
        expect(price_of(q)).to eq(q.active_variants.sole.price_eur)
        expect(BigDecimal(cost_of(r))).to eq(BigDecimal("111.11"))
      end

      it "does so after a number of the stock the shop does not show" do
        after_a_doubt
        shop.forget("SetStock")
        expect_the_end_alone(automate(at(10)), "write_differs")
      end

      it "does so on a day of three doubts of the stock" do
        after_a_doubt
        allow(ScheduledMaintenance).to receive(:doubts_on).and_return(3)
        expect_the_end_alone(automate(at(10)), "doubts_today")
      end

      it "does so after the stock work broke off" do
        after_a_doubt
        allow_any_instance_of(Imports::Automation::Maintenances).to receive(:call).and_raise(ArgumentError)
        expect_the_end_alone(automate(at(10)), "stock_error")
      end

      it "writes no end where the shop refused, the time is over or a person stopped the run" do
        after_a_doubt
        shop.refuse("SetStock", "no")
        stops = [ ->(run) { run.stock_stop = "shop_stopped" }, ->(_run) { @over_time = true }, ->(_run) { AutomationStop.stop!(by: "owner@example.com") } ]
        allow_any_instance_of(described_class).to receive(:over_time?).and_wrap_original { |original| @over_time || original.call }
        allow_any_instance_of(Imports::Automation::Maintenances).to receive(:call).and_wrap_original do |original, *arguments|
          run = original.receiver.instance_variable_get(:@run)
          original.call(*arguments).tap { stops.first.call(run) }
        end

        found = [ 10, 11, 12 ].map { |hour| automate(at(hour)).price_stop.tap { stops.shift && @over_time = false } }

        expect(found).to eq(%w[stock_ended stock_ended stopped_by_person])
        expect(compare_at_of(r)).to be_present
        expect(attempts.where(ends_discount: true)).to be_empty
      end
    end

    it "closes the open attempt of a run that died, and lets the stock go on" do
      p = product
      raise_price(p, 100)
      automate(at(10))
      attempts.update_all(status: nil, finished_at: nil, shop_push_id: nil)
      shop.sell(sku_of(0), 2)

      run = automate(at(11))

      expect(attempts.first).to have_attributes(status: "unknown", price_doubt?: true, doubt?: false)
      expect(run.number(:stock_written)).to eq(1)
      expect(codes(run)).to include("prices_unknown")
    end
  end

  describe "the limits" do
    it "writes as many products a run and a day as the stock's limits say, counted apart, and an end beyond the day's" do
      p, q, r = product(0), product(1), product(2)
      discount!(r, 50)
      automate(at(10))
      [ p, q ].each { |prepared| raise_price(prepared, 100) }
      ends_yesterday(r)
      limits = { "IMPORT_AUTOMATION_STOCK_PER_RUN" => "1", "IMPORT_AUTOMATION_STOCK_PER_DAY" => "1" }

      # The day's one write was the start of the discount; its end comes first, and is taken all the same.
      run = automate(at(11), limits)
      expect(counts(run)).to eq([ 1, 0, 0, 0, 0, 0, 2 ])
      expect(attempts.last).to have_attributes(prepared_product_id: r.id, ends_discount: true)
      expect(codes(run)).to include("price_run_limit")

      run = automate(at(12), limits)
      expect(counts(run)).to eq([ 0, 0, 0, 0, 0, 0, 2 ])
      expect(codes(run)).to include("price_day_limit")
      expect(run.price_stop).to be_nil

      # The next day, one a run; and a stock write takes no place.
      shop.sell(sku_of(0), 2)
      supplier_says(p, at: at(9, 50, day: 17))
      run = automate(at(10, day: 17), limits)
      expect([ run.number(:stock_written), *counts(run) ]).to eq([ 1, 1, 0, 0, 0, 0, 0, 1 ])
    end

    it "makes at most LOOKS_A_RUN dry runs a run, whatever comes of them" do
      stub_const("#{described_class}::LOOKS_A_RUN", 1)
      product(0, seen: false)
      product(1, seen: false)
      expect(counts(automate(at(10)))).to eq([ 0, 0, 0, 0, 1, 0, 1 ])
      expect(counts(automate(at(11)))).to eq([ 0, 0, 0, 0, 1, 0, 0 ])
    end
  end

  describe "a write that goes wrong" do
    it "ends the prices of the run, is tried anew three times, and then waits for a person" do
      p, q = product(0), product(1)
      wanted = raise_price(p, 100)
      shop.refuse("UpdateVariants", "Price is invalid")

      expect(counts(automate(at(10)))).to eq([ 0, 0, 1, 0, 0, 0, 0 ])
      raise_price(q, 100)
      expect(counts(automate(at(10, day: 17)))[2, 1]).to eq([ 1 ])
      q.shop_product.update_columns(prices_seen: PreparedProduct.where(id: q.id).pick(Arel.sql(Imports::Automation::PriceCheck::WANTED)))
      automate(at(10, day: 18)) until attempts.where(prepared_product: p).count == 3
      expect(check(at(11, day: 18)).in_doubt).to eq([ p.id ])
      shop.accept("UpdateVariants")
      expect(counts(automate(at(10, day: 19)))).to eq([ 0, 0, 0, 0, 0, 0, 1 ])

      # A person's maintenance dry run lifts it.
      travel_to(at(11, day: 19)) { with_env(stock_released) { Shopify::Push.new(by: ScheduledStockHelpers::PERSON, maintain: true, supplier_reader: ->(_ids) { [] }).call(p.reload) } }
      expect(automate(at(12, day: 19)).number(:prices_written)).to eq(1)
      expect(price_of(p)).to eq(wanted)
    end

    it "waits for a person at once where the shop does not show what was written" do
      p = product
      raise_price(p, 100)
      shop.forget("UpdateVariants")
      run = automate(at(10))
      expect(run.price_stop).to eq("write_differs")
      expect(attempts.sole).to have_attributes(status: "incomplete", price_doubt?: true)
      expect(check(at(11)).in_doubt).to eq([ p.id ])
      expect(counts(automate(at(11)))).to eq([ 0, 0, 0, 0, 0, 0, 1 ])
    end

    it "writes no further price on a day of three doubts" do
      p = product
      raise_price(p, 100)
      allow(ScheduledMaintenance).to receive(:price_doubts_on).and_return(3)
      expect(automate(at(10)).price_stop).to eq("doubts_today")
      expect(writes).to eq([])
    end

    it "notes an error by its class, leaves the product for the hours of a look, and goes on with the next" do
      p, q = product(0), product(1)
      [ p, q ].each { |prepared| raise_price(prepared, 100) }
      allow_any_instance_of(Imports::Automation::DryRuns).to receive(:prices_for).and_wrap_original do |original, prepared|
        prepared.id == p.id ? raise(KeyError, "secret words") : original.call(prepared)
      end
      run = automate(at(10))
      expect(run.status).to eq("failed")
      expect(counts(run)).to eq([ 1, 0, 0, 0, 0, 1, 0 ])
      expect(run.notes.to_json).to include("KeyError").and(satisfy { |text| text.exclude?("secret words") })
      expect(check(at(11)).summary["waiting"]).to eq("looked_at" => 1)
    end
  end

  it "leaves a product alone that a person is at" do
    p = product
    raise_price(p, 100)
    p.update_columns(run_requested_at: at(9, 55))
    expect(counts(automate(at(10)))).to eq([ 0, 0, 0, 0, 0, 0, 1 ])
    expect(runs_of(p)).to be_empty
  end

  it "asks a fixed number of queries for the page, whatever the number of products" do
    count = lambda do
      queries = 0
      ActiveSupport::Notifications.subscribed(->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" }, "sql.active_record") { check(at(10)).summary }
      queries
    end
    product(0, seen: false)
    count.call
    one = count.call
    product(1, seen: false)
    product(2, seen: false)
    expect(count.call).to eq(one)

    # And none of the texts of the products it counts.
    read = []
    ActiveSupport::Notifications.subscribed(->(*, payload) { read << payload[:sql] }, "sql.active_record") { check(at(10)).summary }
    expect(read.grep(/"prepared_products"\.\*/)).to eq([])
  end
end
