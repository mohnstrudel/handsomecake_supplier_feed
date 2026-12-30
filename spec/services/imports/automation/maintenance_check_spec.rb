require "rails_helper"

# What calls for a maintenance run of the scheduled run, and why a product
# waits (#30): read from the database alone. No request, no write.
RSpec.describe Imports::Automation::MaintenanceCheck do
  let(:supplier) { create(:fnc_supplier) }
  let(:check) { described_class.new(now: Time.current) }

  attr_reader :shop

  def ids = check.due.map(&:prepared_id)
  def bought(prepared, units) = Imports::Decisions.new(prepared, by: "owner@example.com").record_purchase(prepared.shop_variants.sole, quantity: units, purchased_on: Date.current)

  # A product of the shop the import keeps the stock of, without a
  # preparation: its plan is blocked, so a refill of it is never due.
  def kept(sku = "dragon-studio-messmer", available: 2, stated_at: Time.current, **listing)
    prepared = stocked_product(skus: [ sku ], origin: "created", managed: true, listing: listing)
    variant = prepared.shop_variants.sole
    started_with(variant)
    shop_stated(variant, available, at: stated_at)
    prepared
  end

  describe "what is due" do
    it "is nothing while the shop states what the rule wants" do
      kept

      expect(check.due).to eq([])
    end

    it "is a product the rule lowers, whatever blocks its plan" do
      prepared = kept(availability: "out_of_stock")

      expect(check.due.sole).to have_attributes(prepared_id: prepared.id, lowers: true, cuts_to_zero: true, reasons: [ "sold_out" ], skus: [ "dragon-studio-messmer" ])
    end

    it "is a cut to 0 only where every variant due goes to 0 and none is raised" do
      cut = kept("b-1", available: 3)
      # One variant sold out at the supplier goes to 0, the other is raised to the owner's own units.
      mixed = stocked_product(skus: %w[b-2 b-3], origin: "created", managed: true, listing: { availability: "out_of_stock" })
      lowered, raised = mixed.shop_variants.order(:id).to_a
      [ lowered, raised ].each { |variant| started_with(variant) }
      shop_stated(lowered, 2)
      shop_stated(raised, 0)
      Imports::Decisions.new(mixed, by: "owner@example.com").record_purchase(raised, quantity: 3, purchased_on: Date.current)

      due = check.due.index_by(&:prepared_id)
      expect(due[cut.id]).to have_attributes(lowers: true, cuts_to_zero: false, reasons: [ "cut_back" ])
      expect(due[mixed.id]).to have_attributes(lowers: true, cuts_to_zero: false)
      expect(due[mixed.id].reasons).to contain_exactly("sold_out", "own_goods")
    end

    it "is never a variant the import does not keep: the shop's stock of a product it had stays the shop's" do
      prepared = stocked_product(origin: "existing", managed: false, listing: { availability: "out_of_stock" })
      shop_stated(prepared.shop_variants.sole, 5)

      expect(check.due).to eq([])
      expect(Stock::Status.rows.sole.decision).to be_nil
    end

    it "is a product the shop had once a person took its stock over, cut back to what the rule allows" do
      prepared = stocked_product(origin: "existing", managed: true)
      variant = prepared.shop_variants.sole
      variant.stock_entries.create!(reason: "take_over", quantity_before: nil, quantity_after: 5, change: 5, location_id: StockHelpers::STOCK_LOCATION,
                                    recorded_by: "owner@example.com", created_at: 1.day.ago)
      shop_stated(variant, 5)

      expect(check.due.sole).to have_attributes(prepared_id: prepared.id, lowers: true, cuts_to_zero: false, reasons: [ "cut_back" ])
    end

    describe "a refill" do
      before do
        stub_stock_pipeline
        open_stock_shop
      end

      it "is due where both units are sold and the plan is not blocked, and is no lowering" do
        prepared = kept_product(0, supplier: supplier)
        shop_stated(kept_variant(prepared), 0)

        expect(check.due.sole).to have_attributes(prepared_id: prepared.id, lowers: false, cuts_to_zero: false, reasons: [ "refill" ], listings: [ listing_of(prepared).id ])
      end

      it "is not due while something blocks the plan: a paused product gets no dry run for it" do
        prepared = kept_product(0, supplier: supplier)
        shop_stated(kept_variant(prepared), 0)
        Imports::Decisions.new(prepared, by: "owner@example.com").pause("checking")

        expect(check.due).to eq([])

        Imports::Decisions.new(prepared.reload, by: "owner@example.com").release
        expect(described_class.new.due.map(&:prepared_id)).to eq([ prepared.id ])
      end

      it "is not due after one sale: the other unit is on offer" do
        prepared = kept_product(0, supplier: supplier)
        shop_stated(kept_variant(prepared), 1)

        expect(check.due).to eq([])
      end
    end

    it "puts a cut to 0 first, then what else lowers, then the product the scheduled run looked at longest ago, then by ID" do
      first = kept("a-1", available: 3)
      second = kept("a-2", available: 3)
      cut = kept("a-5", available: 3)
      lowered = kept("a-3", availability: "out_of_stock")
      lowered_too = kept("a-4", availability: "out_of_stock")
      # Raised by the owner's own units: no plan needed.
      [ first, second ].each { |prepared| bought(prepared, 4) }
      looked = ->(prepared, at) { prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "maintain", started_by: Imports::Automation::BY, created_at: at, finished_at: at) }
      looked.call(first, 1.hour.ago)
      looked.call(lowered, 2.hours.ago)
      looked.call(cut, 3.hours.ago)

      expect(check.due.map { |item| [ item.prepared_id, item.lowers, item.cuts_to_zero ] }).to eq(
        [ [ lowered_too.id, true, true ], [ lowered.id, true, true ], [ cut.id, true, false ], [ second.id, false, false ], [ first.id, false, false ] ]
      )
    end
  end

  # What the dashboard shows as "On offer, though the supplier no longer delivers" (#111).
  describe "what is still on offer though the supplier no longer delivers" do
    it "is a product whose listing sold out, closed or is gone, with units on offer, the most units first" do
      sold_out = kept("a-1", available: 1, availability: "out_of_stock")
      closed = kept("a-2", available: 3, availability: "discontinued")
      gone = kept("a-3", available: 2, delisted_at: 2.days.ago)
      kept("a-4", available: 0, availability: "out_of_stock")
      kept("a-5", available: 2)

      expect(check.to_zero.map { |entry| [ entry.prepared_id, entry.offered, entry.kinds ] }).to eq([ [ closed.id, 3, [ :closed ] ], [ gone.id, 2, [ :closed ] ], [ sold_out.id, 1, [ :sold_out ] ] ])
      expect(check.to_zero.flat_map(&:details)).to all(be_present)
      expect(described_class.filters).to include("to_zero")
      expect(described_class::LABELS).to include("to_zero")
      expect(check.ids_with("to_zero")).to eq([ closed.id, gone.id, sold_out.id ])
    end

    it "counts the variants that go to 0 alone, one entry a product" do
      prepared = stocked_product(skus: %w[c-1 c-2 c-3], origin: "created", managed: true, listing: { availability: "out_of_stock" })
      own, *others = prepared.shop_variants.order(:id).to_a
      [ own, *others ].each { |variant| started_with(variant) }
      shop_stated(own, 1)
      others.each { |variant| shop_stated(variant, 2) }
      Imports::Decisions.new(prepared, by: "owner@example.com").record_purchase(own, quantity: 3, purchased_on: Date.current)

      expect(check.to_zero.sole).to have_attributes(prepared_id: prepared.id, offered: 4, kinds: [ :sold_out ])
      expect(check.to_zero.sole.rows.map(&:sku)).to eq(%w[c-2 c-3])
    end

    it "is not a unit of the owner's own, a product the import does not keep, a supplier nothing is known of or a cut above 0" do
      bought(kept("d-1", available: 2, availability: "out_of_stock"), 2)
      shop_stated(stocked_product(skus: %w[d-2], origin: "existing", managed: false, listing: { availability: "out_of_stock" }).shop_variants.sole, 5)
      kept("d-3", available: 2, availability: "unknown")
      kept("d-4", available: 5)

      expect(check.to_zero).to eq([])
      expect(check.ids_with("to_zero")).to eq([])
    end

    it "says why the scheduled run does not take it, in the words of the refusal, and nil where it does" do
      prepared = kept(availability: "out_of_stock")
      entry = check.to_zero.sole

      expect(check.to_zero_refusal(prepared.reload, entry)).to be_nil

      prepared.update_columns(run_requested_at: Time.current)
      expect(check.to_zero_refusal(prepared.reload, entry)).to eq(check.refusal(prepared)).and have_attributes(code: "person_at")
      # It is listed all the same: the shop still offers it.
      expect(check.ids_with("to_zero")).to eq([ prepared.id ])
      expect(check.ids_with("lowers")).to eq([])
    end

    it "is read with the same number of queries for two products and for twelve" do
      fill = ->(name, count) { count.times { |index| kept("#{name}-#{index}", availability: "out_of_stock") } }
      fill.call("e", 2)
      few = count_queries { described_class.new.to_zero }
      fill.call("f", 10)

      expect(count_queries { expect(described_class.new.to_zero.size).to eq(12) }).to eq(few)
    end

    # When the scheduled run comes to it, by its own order and limits.
    describe "its turn" do
      def turn(prepared) = check.to_zero.detect { |entry| entry.prepared_id == prepared.id }.then { |entry| check.to_zero_turn(prepared.reload, entry) }

      # A variant that sold out goes to 0, and another is cut back to the owner's one unit.
      def mixed(name)
        prepared = stocked_product(skus: %W[#{name}-1 #{name}-2], origin: "created", managed: true, listing: { availability: "out_of_stock" })
        gone, own = prepared.shop_variants.order(:id).to_a
        [ gone, own ].each { |variant| started_with(variant) && shop_stated(variant, 2) }
        Imports::Decisions.new(prepared, by: "owner@example.com").record_purchase(own, quantity: 1, purchased_on: Date.current)
        prepared
      end

      it "is the next run for as many as a run takes, in the run's order, and a coming one for the rest" do
        first, second, third = %w[t-1 t-2 t-3].map { |sku| kept(sku, availability: "out_of_stock") }
        first.shop_pushes.create!(dry_run: true, status: "planned", action: "maintain", started_by: Imports::Automation::BY, created_at: 1.hour.ago, finished_at: 1.hour.ago)

        with_environment("IMPORT_AUTOMATION_STOCK_PER_RUN" => "2") do
          expect([ first, second, third ].map { |prepared| turn(prepared) }).to eq(%i[coming next next])
          expect(check.summary["first"]).to eq([ second.id, third.id ])
        end
        with_environment("IMPORT_AUTOMATION_STOCK_PER_RUN" => "3") { expect(turn(first)).to eq(:next) }
      end

      it "counts a cut above 0 of another product before one that changes more than cuts to 0, not before one that is only cut to 0" do
        cut = kept("u-1", available: 5)
        both = mixed("u-2")
        only = kept("u-3", availability: "out_of_stock")

        with_environment("IMPORT_AUTOMATION_STOCK_PER_RUN" => "1") { expect([ turn(only), turn(both) ]).to eq(%i[next coming]) }
        with_environment("IMPORT_AUTOMATION_STOCK_PER_RUN" => "2") { expect(turn(both)).to eq(:coming) }
        with_environment("IMPORT_AUTOMATION_STOCK_PER_RUN" => "3") { expect(turn(both)).to eq(:next) }
        expect(check.due.map(&:prepared_id)).to eq([ only.id, cut.id, both.id ])
      end

      it "is not today where the day's limit is used up, but for a product that is only cut to 0; and not certain where others may use it up first" do
        only, both = kept("v-1", availability: "out_of_stock"), mixed("v-2")
        stock_attempt(kept("v-3"), at: 1.minute.ago)

        with_environment("IMPORT_AUTOMATION_STOCK_PER_DAY" => "1") { expect([ turn(only), turn(both) ]).to eq(%i[next tomorrow]) }
        with_environment("IMPORT_AUTOMATION_STOCK_PER_DAY" => "2") { expect([ turn(only), turn(both) ]).to eq(%i[next coming]) }
        with_environment("IMPORT_AUTOMATION_STOCK_PER_DAY" => "3") { expect(turn(both)).to eq(:next) }
      end
    end

    # The dashboard loads the variants the rule may lower (Stock::Status.may_lower) and not all of them. Against the way
    # that asks the rule about every variant, over made-up worlds of every kind of listing, number and purchase.
    describe "against the rule asked about every variant" do
      def group(rows) = rows.select(&:due?).group_by { |row| row.variant.prepared_variant.prepared_product_id }

      def to_zero_of_all(rows)
        found = group(rows).filter_map do |id, own|
          gone = own.select { |row| row.decision.target.zero? && %i[sold_out closed].include?(row.supplier.kind) }
          [ id, gone.sum(&:available), gone.map { |row| row.variant.id }, own.map { |row| row.variant.id } ] if gone.any?
        end
        found.sort_by { |id, offered, *| [ -offered, id ] }
      end

      def due_of_all(rows, now)
        looked = ShopPush.where(started_by: Imports::Automation::BY, action: "maintain").group(:prepared_product_id).maximum(:created_at)
        found = group(rows).filter_map do |id, own|
          refills = own.select { |row| row.decision.reason == "refill" }
          own -= refills if refills.any? && Shopify::ProductPlan.call(PreparedProduct.find(id), now: now).blocked?
          next if own.empty?

          lowers = own.any? { |row| row.decision.target < row.available }
          [ id, lowers, own.all? { |row| row.decision.target.zero? && row.available.positive? }, own.map { |row| row.decision.reason }.uniq ]
        end
        found.sort_by { |id, lowers, zero, _| [ zero ? 0 : (lowers ? 1 : 2), looked[id] || Time.at(0), id ] }
      end

      def random_product(random, index, now)
        pick = ->(*values) { values[random.rand(values.size)] }
        listing = { availability: pick.("preorder", "preorder", "in_stock", "out_of_stock", "discontinued", "unknown"), stock_quantity: pick.(nil, nil, nil, 0, 1, 2, 5),
                    delisted_at: pick.(nil, nil, nil, nil, 2.days.ago), last_error: pick.(nil, nil, nil, nil, { "class" => "Timeout" }), last_scraped_at: pick.(now - 1.hour, now - 1.hour, now - 1.hour, now - 90.days, nil) }
        skus = Array.new(1 + random.rand(3)) { |variant| "r-#{index}-#{variant}" }
        prepared = stocked_product(skus: skus, origin: "created", managed: random.rand(8).positive?, listing: listing, now: now)
        prepared.shop_variants.order(:id).each do |variant|
          variant.prepared_variant.sources.sole.product_variant.update_columns(availability: pick.(nil, nil, nil, "in_stock", "out_of_stock"), stock_quantity: pick.(nil, nil, nil, 0, 1, 3))
          started_with(variant, 2) if variant.managed? && random.rand(4).positive?
          available = pick.(nil, 0, 1, 2, 2, 3, 6)
          shop_stated(variant, available, at: now) if available
          # Being given back (#51): put back what the shop had, whatever the supplier says.
          if variant.managed? && random.rand(6).zero?
            variant.stock_entries.create!(reason: "take_over", quantity_after: had = random.rand(5), change: had, location_id: StockHelpers::STOCK_LOCATION, recorded_by: "owner@example.com")
            variant.stock_entries.create!(reason: "own_goods", quantity_before: had, quantity_after: had + 1, change: 1, location_id: StockHelpers::STOCK_LOCATION, recorded_by: "owner@example.com")
            variant.update!(giving_back_since: now, giving_back_by: "owner@example.com")
          end
          next unless variant.managed? && random.rand(4).zero?

          units, voided = 1 + random.rand(3), random.rand(3).zero?
          variant.purchases.create!(quantity: units, purchased_on: Date.current, source: "manual", entered_by: "owner@example.com", **(voided ? { voided_at: now, voided_by: "owner@example.com" } : {}))
        end
        # The listing no longer has any of its variants (#51).
        ProductVariant.where(product_id: prepared.supplier_product.id).destroy_all if random.rand(6).zero?
        at = now - random.rand(100).minutes
        prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "maintain", started_by: Imports::Automation::BY, created_at: at, finished_at: at) if random.rand(3).zero?
        prepared
      end

      [ 11, 23, 58 ].each do |seed|
        it "finds the same products, variants and order, and what the scheduled run takes is what it was (world #{seed})" do
          now, random = Time.current, Random.new(seed)
          products = Array.new(70) { |index| random_product(random, index, now) }
          # A variant made of two listings, and a proposed successor that holds the stock or does not.
          products.each_slice(9) { |one, other| (drawn = other&.variants&.first&.sources&.first) && one.variants.first.sources.create!(product_variant: drawn.product_variant, role: "addon") }
          products.each_slice(7) do |old, successor|
            next unless successor

            SuccessorCandidate.create!(prepared_product: old, successor: successor, basis: { "former_listing" => { "known_as" => random.rand(2).zero? ? "pre_order" : "gone" } })
          end

          check = described_class.new(now: now)
          rows = Stock::Status.rows(ShopVariant.managed, now: now)
          lowered = rows.select { |row| row.decision.lowers?(row.available) }.map { |row| row.variant.id }

          expect(lowered - Stock::Status.may_lower(ShopVariant.managed).ids).to eq([])
          expect(lowered.size).to be > 10
          found = check.to_zero
          expect(found.map { |entry| [ entry.prepared_id, entry.offered, entry.rows.map { |row| row.variant.id }, entry.due.map { |row| row.variant.id } ] }).to eq(to_zero_of_all(rows))
          expect(found.flat_map(&:kinds).uniq).to contain_exactly(:sold_out, :closed)
          expect(check.due.map { |item| [ item.prepared_id, item.lowers, item.cuts_to_zero, item.reasons ] }).to eq(due_of_all(rows, now))

          # Where the page says "the next run", the run's own order and limit have it among the first.
          with_environment("IMPORT_AUTOMATION_STOCK_PER_RUN" => "4") do
            first = check.summary["first"]
            said = found.group_by { |entry| check.to_zero_turn(PreparedProduct.find(entry.prepared_id), entry) }
            expect(said[:next].map(&:prepared_id) - first).to eq([])
            expect(said[:next].size).to be_between(1, 4)
          end
        end
      end
    end
  end

  describe "a product that waits" do
    def refusal(prepared) = check.refusal(prepared.reload)&.code

    it "waits while a person is at it: a push of theirs younger than half an hour" do
      prepared = kept(availability: "out_of_stock")
      prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "maintain", started_by: "owner@example.com", finished_at: Time.current)

      expect(refusal(prepared)).to eq("person_at")
    end

    describe "in doubt (decision D)" do
      # The shop's number was read before the write.
      let(:prepared) { kept(availability: "out_of_stock", stated_at: 1.hour.ago) }
      let(:variant) { prepared.shop_variants.sole }

      it "waits where a write failed and the shop no longer shows the number it started from" do
        stock_attempt(prepared, steps: [ [ variant.inventory_item_id, 2, 0 ] ], status: "failed", at: 10.minutes.ago)
        shop_stated(variant, 1)

        expect(refusal(prepared)).to eq("stock_in_doubt")
        expect(check.in_doubt).to eq([ prepared.id ])
      end

      it "is taken again where a reading after the failure shows the number the write started from" do
        stock_attempt(prepared, steps: [ [ variant.inventory_item_id, 2, 0 ] ], status: "failed", at: 10.minutes.ago)
        expect(refusal(prepared)).to eq("stock_in_doubt")

        shop_stated(variant, 2)
        expect(refusal(prepared)).to be_nil
      end

      it "waits where the outcome is not known, or the shop did not show what the write wrote, until a person's maintenance run" do
        stock_attempt(prepared, steps: [ [ variant.inventory_item_id, 2, 0 ] ], status: "unknown", at: 20.minutes.ago)
        shop_stated(variant, 1)
        expect(refusal(prepared)).to eq("stock_in_doubt")

        write = prepared.shop_pushes.create!(dry_run: false, status: "incomplete", action: "maintain", started_by: Imports::Automation::BY,
                                             problems: [ { "code" => "differs_after_write", "blocks" => false } ], finished_at: 5.minutes.ago)
        stock_attempt(prepared, steps: [ [ variant.inventory_item_id, 1, 0 ] ], status: "incomplete", at: 5.minutes.ago, push: write)
        shop_stated(variant, 1)
        expect(refusal(prepared)).to eq("stock_in_doubt")

        prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "maintain", started_by: "owner@example.com", created_at: 2.hours.from_now, finished_at: 2.hours.from_now)
        expect(described_class.new(now: 3.hours.from_now).refusal(prepared.reload)).to be_nil
      end

      it "does not count a write that was done, blocked, or refused because a unit was sold meanwhile" do
        stock_attempt(prepared, steps: [ [ variant.inventory_item_id, 2, 0 ] ], status: "blocked", at: 10.minutes.ago)
        expect(refusal(prepared)).to be_nil

        write = prepared.shop_pushes.create!(dry_run: false, status: "incomplete", action: "maintain", started_by: Imports::Automation::BY,
                                             problems: [ { "code" => "stock_changed_meanwhile", "blocks" => false } ], finished_at: Time.current)
        stock_attempt(prepared, steps: [ [ variant.inventory_item_id, 2, 0 ] ], status: "incomplete", push: write)
        expect(refusal(prepared)).to be_nil
      end
    end

    it "waits once the scheduled run wrote its stock six times this business day (restless)" do
      # At noon: the example's rows are minutes and hours old, and at night that is another business day.
      travel_to(Time.current.noon)
      prepared = kept(availability: "out_of_stock")
      5.times { |index| stock_attempt(prepared, at: (index + 1).minutes.ago) }
      expect(refusal(prepared)).to be_nil

      stock_attempt(prepared, at: 30.seconds.ago)
      expect(refusal(prepared)).to eq("restless")

      travel_to(1.day.from_now.in_time_zone(FeedSettings.business_time_zone).beginning_of_day + 1.hour) do
        expect(described_class.new.refusal(prepared.reload)&.code).to be_nil
      end
    end

    it "waits for a day where its latest dry run found what only a person settles" do
      prepared = kept(availability: "out_of_stock")
      looked = ->(status, problem) { prepared.shop_pushes.create!(dry_run: true, status: status, action: "maintain", started_by: Imports::Automation::BY, problems: [ problem ], finished_at: Time.current) }
      looked.call("blocked", { "code" => "stock_location_unclear", "blocks" => true })
      expect(refusal(prepared)).to eq("looked_at")

      travel_to(25.hours.from_now) { expect(described_class.new.refusal(prepared.reload)&.code).to be_nil }
      looked.call("planned", { "code" => "stock_not_at_location", "detail" => "dragon-studio-messmer: the shop keeps no stock of it at the location.", "blocks" => false })
      expect(refusal(prepared)).to eq("looked_at")
      looked.call("planned", { "code" => "stock_not_at_location", "detail" => "another-sku: the shop keeps no stock of it at the location.", "blocks" => false })
      expect(refusal(prepared)).to be_nil
      looked.call("planned", { "code" => "scopes_missing", "detail" => "The shop has not granted the app write_inventory.", "blocks" => false })
      expect(refusal(prepared)).to eq("looked_at")
    end

    it "waits where only a refill is due and the supplier refused its latest synchronisation" do
      stub_stock_pipeline
      @shop = open_stock_shop
      prepared = kept_product(0, supplier: supplier)
      shop_stated(kept_variant(prepared), 0)
      expect(refusal(prepared)).to be_nil

      create(:sync_run, supplier: supplier, status: "blocked", started_at: 1.minute.ago, finished_at: 1.minute.ago)
      expect(refusal(prepared)).to eq("supplier_refused")
    end
  end

  describe "the dry run a write rests on" do
    let(:started) { 5.minutes.ago }
    let(:prepared) { kept(availability: "out_of_stock") }

    def preview(**attributes)
      variant = prepared.shop_variants.sole
      step = { "name" => "stock", "status" => "planned", "operation" => "SetStock", "about" => { "from" => 2, "to" => 0 },
               "variables" => { "input" => { "quantities" => [ { "inventoryItemId" => variant.inventory_item_id } ] } } }
      prepared.shop_pushes.create!({ dry_run: true, status: "planned", action: "maintain", started_by: Imports::Automation::BY, steps: [ step ], finished_at: Time.current }.merge(attributes))
    end

    def refused(push) = check.write_refusal(prepared.reload, push, since: started)&.code

    it "is the scheduled run's own maintenance dry run of this run, minutes old, that plans stock steps alone and notes only what passes" do
      expect(refused(preview(problems: [ { "code" => "plan_blocked", "blocks" => false }, { "code" => "values_left", "blocks" => false } ]))).to be_nil
    end

    it "is refused otherwise" do
      expect(refused(preview(created_at: 11.minutes.ago))).to eq("not_own_dry_run")
      expect(refused(preview(created_at: 6.minutes.ago))).to eq("not_own_dry_run")
      expect(refused(preview(dry_run: false))).to eq("not_own_dry_run")
      expect(refused(preview(action: "complete"))).to eq("not_a_maintenance")
      expect(refused(preview(status: "blocked"))).to eq("dry_run_blocked")
      expect(refused(preview(steps: []))).to eq("nothing_to_send")
      expect(refused(preview(steps: [ { "name" => "prices", "status" => "planned" } ]))).to eq("not_stock_alone")
      expect(refused(preview(problems: [ { "code" => "price_kept", "blocks" => false } ]))).to eq("notes_wait")
      expect(refused(preview(problems: [ { "code" => "scopes_missing", "blocks" => false } ]))).to eq("notes_wait")
      other = kept("another-sku", availability: "out_of_stock")
      expect(check.write_refusal(prepared.reload, other.shop_pushes.create!(dry_run: true, status: "planned", action: "maintain", started_by: Imports::Automation::BY,
                                                                            finished_at: Time.current), since: started)&.code).to eq("not_own_dry_run")
      expect(refused(preview(started_by: "owner@example.com"))).to eq("person_at")
    end
  end

  # Every note a maintenance run can make is decided: it passes or it waits.
  # A note added later fails here until somebody decided about it.
  it "knows every note a maintenance run can make, each in exactly one list" do
    sources = %w[maintenance push].map { |name| File.read(Rails.root.join("app/services/shopify/#{name}.rb")) }
    made = sources.flat_map { |source| source.scan(/\bnote\("(\w+)"/).flatten }.uniq + Discounts::Policy::STOPS
    # And what a push says of the lines of the letters, which a maintenance run neither reads nor writes (#117).
    activation_only = %w[already_active channels_pending still_missing description_rewritten]

    expect(made - activation_only).to match_array(described_class::NOTES_THAT_PASS + described_class::NOTES_THAT_WAIT)
    expect(described_class::NOTES_THAT_PASS & described_class::NOTES_THAT_WAIT).to eq([])
  end

  it "lets a write of the prices pass with the notes that leave one value alone, and with no other" do
    expect(Imports::Automation::PriceCheck::NOTES_THAT_PASS).to match_array(
      %w[stock_left prices_wait price_kept cost_kept place_kept discount_variant_missing still_in_instalment_plan compare_at_in_shop discount_not_below_price discount_changed_in_shop]
    )
    expect(Imports::Automation::PriceCheck::NOTES_THAT_PASS - described_class::NOTES_THAT_PASS - described_class::NOTES_THAT_WAIT).to eq([])
  end

  it "counts what the run would lower and raise, and what waits for which reason, and filters by it" do
    lowered = kept("a-1", availability: "out_of_stock")
    raised = kept("a-2", available: 1)
    bought(raised, 4)
    waiting = kept("a-3", availability: "out_of_stock")
    waiting.shop_pushes.create!(dry_run: true, status: "planned", action: "maintain", started_by: "owner@example.com", finished_at: Time.current)

    expect(check.summary).to eq("lowers" => 1, "raises" => 1, "waiting" => { "person_at" => 1 }, "first" => [ lowered.id, raised.id ])
    expect([ check.ids_with("lowers"), check.ids_with("raises"), check.ids_with("person_at"), check.ids_with("restless") ]).to eq([ [ lowered.id ], [ raised.id ], [ waiting.id ], [] ])
  end

  it "reads the database alone: no request, no row written" do
    kept(availability: "out_of_stock")
    tables = %w[shop_pushes scheduled_maintenances stock_entries shop_variants import_runs]
    counts = -> { tables.map { |table| ActiveRecord::Base.connection.select_value("SELECT count(*) FROM #{table}") } }
    before = counts.call
    updated = ShopVariant.maximum(:updated_at)

    check.summary
    check.in_doubt

    expect(counts.call).to eq(before)
    expect(ShopVariant.maximum(:updated_at)).to eq(updated)
    expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
  end
end
