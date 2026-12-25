require "rails_helper"

# Taken-over products over days of made-up events (#51): sales, a supplier
# who delivers, sells out, closes, comes back, states numbers or cannot be
# read, purchases, a sale in the middle of a write, and the scheduled run
# every four hours, against the stand-in shop. After every run the number the shop
# offers is what the owner's rule says.
#
# What it should be is worked out here from the events alone (what was sold,
# what the owner has, what the app was last told by the supplier), without
# the ledger, the policy or the status the application uses.
RSpec.describe "The stock of taken-over products over many runs" do
  let(:supplier) { create(:fnc_supplier) }
  let(:start) { Time.utc(2026, 12, 14, 7, 30) }

  attr_reader :shop

  # What the simulation knows of a variant: the units the shop had, the owner's own, what was sold since, and what became of it.
  Item = Struct.new(:sku, :prepared, :had, :own, :sold, :told, :read_at, keyword_init: true) unless const_defined?(:Item)

  KINDS = {
    delivers: { availability: "in_stock", stock_quantity: nil }, states_five: { availability: "preorder", stock_quantity: 5 }, states_one: { availability: "in_stock", stock_quantity: 1 },
    sold_out: { availability: "out_of_stock", stock_quantity: nil }, closed: { availability: "discontinued", stock_quantity: nil }
  }.freeze
  LIMIT = { delivers: 2, states_five: 2, states_one: 1, sold_out: 0, closed: 0 }.freeze

  # What the supplier's listing says once the app reads it. unreadable: the reading fails.
  def told!(item, kind, at)
    listing = item.prepared.supplier_product
    if kind == :unreadable
      listing.update_columns(last_attempted_at: at, last_error: { "class" => "Timeout" })
    else
      listing.update_columns(last_scraped_at: at, last_attempted_at: at, last_error: nil, **KINDS.fetch(kind))
    end
    item.told = kind
    item.read_at = at unless kind == :unreadable
  end

  # The units the shop should offer, from the number before the run.
  def wanted(item, before, now)
    mine = item.own - item.sold
    return mine if mine.positive?
    # Not known: the last reading failed, or is more than 72 hours old (a closed listing stays closed).
    return before if item.told == :unreadable || (item.told != :closed && item.read_at < now - 72.hours)

    limit = LIMIT.fetch(item.told)
    before.between?(1, limit) ? before : limit
  end

  def automate
    with_env(stock_released.merge("IMPORT_AUTOMATION_STOCK_PER_RUN" => "50", "IMPORT_AUTOMATION_STOCK_PER_DAY" => "500", "IMPORT_AUTOMATION_LIMIT" => "50")) do
      Imports::Automation::Run.new(workspaces: import_workspaces).call.run
    end
  end

  [ 3, 17, 42, 81, 256 ].each do |seed|
    it "offers after every run what the rule says (world #{seed})" do
      random = Random.new(seed)
      truth = {}
      refuses = false
      items = {}
      travel_to(start) do
        names = Array.new(6) { |index| "Hero#{index}" }
        had = names.to_h { |name| [ name, { "#{name.downcase}-a" => random.rand(0..7) } ] }
        products = waiting_products(had, supplier: supplier)
        products.each { |name, prepared| had[name].each { |sku, units| items[sku] = Item.new(sku: sku, prepared: prepared, had: units, own: [ 0, 0, 1, 3, 8 ].sample(random: random), sold: 0, told: :delivers, read_at: start - 1.hour) } }
        items.each_value { |item| truth[item.sku] = :delivers }
        read_waiting
        expect(take_over(*products.values, own: items.transform_values(&:own)).saved.size).to eq(6)
      end
      allow(Shopify::Maintenance).to receive(:read_listings) do |ids|
        items.each_value do |item|
          next unless ids.include?(item.prepared.supplier_product.id)

          told!(item, refuses ? :unreadable : truth[item.sku], Time.current)
        end
        []
      end

      checked = 0
      60.times do |hour| # 10 days; a product gets at most 6 writes of the run a day (PER_PRODUCT)
        now = start + ((hour + 1) * 4).hours
        travel_to(now - 20.minutes) do
          items.each_value do |item|
            # The shop sells what it offers, and nothing at 0.
            if random.rand(3).zero? && (offered = shop.stock_of(item.sku)).positive?
              units = random.rand(1..offered)
              shop.sell(item.sku, units)
              item.sold += units
            end
            truth[item.sku] = KINDS.keys.sample(random: random) if random.rand(8).zero?
            # The daily reading of the listing, or one that failed.
            told!(item, random.rand(6).zero? ? :unreadable : truth[item.sku], Time.current) if random.rand(4).zero?
            next unless random.rand(20).zero? && FeedSettings.business_day >= variant_of(item.sku).purchases_count_from

            Imports::Decisions.new(item.prepared.reload, by: "owner@example.com").record_purchase(variant_of(item.sku), quantity: 2, purchased_on: FeedSettings.business_day)
            item.own += 2
          end
        end
        travel_to(now) do
          refuses = random.rand(5).zero?
          before = items.transform_values { |item| shop.stock_of(item.sku) }
          run = automate
          expect(run.stock_stop).to be_nil

          items.each_value do |item|
            should = wanted(item, before[item.sku], now)
            # A refill waits where its listing could not be read in this very run: told is unreadable by then.
            expect(shop.stock_of(item.sku)).to eq(should), "run #{hour}, #{item.to_h.except(:prepared)}, before #{before[item.sku]}: #{shop.stock_of(item.sku)} instead of #{should}"
            expect(variant_of(item.sku).shop_available).to eq(should)
            checked += 1
          end
        end
      end
      expect(checked).to eq(360)
      expect(shop.mutations.map(&:first).uniq).to eq([ "SetStock" ])
      expect(StockEntry.distinct.pluck(:reason)).to include("take_over", "refill", "own_goods")

      # The undo: every shop number is what it was, less what was sold, never below 0.
      travel_to(start + 243.hours) { items.each_value { |item| give_back(item.prepared) } }
      travel_to(start + 244.hours) do
        automate
        items.each_value { |item| expect(shop.stock_of(item.sku)).to eq([ item.had - item.sold, 0 ].max) }
        expect(ShopVariant.managed.count).to eq(0)
      end
    end
  end

  # One write in three gets no answer: the shop took it, or it never arrived. Units are sold at once
  # afterwards, so that the next reading may show the number the write started from. Whatever is raised by
  # then never puts a unit on sale again that was sold, and the shop takes a put-back once at most.
  [ 5, 23, 77, 104, 311 ].each do |seed|
    it "never offers a sold unit again where answers are lost (world #{seed})" do
      random = Random.new(seed)
      items = {}
      products = nil
      lost = Hash.new(0)
      wrong = []
      put_backs = Hash.new(0)
      undoing = false
      travel_to(start) do
        had = Array.new(6) { |index| [ "Hero#{index}", { "hero#{index}" => random.rand(0..5) } ] }.to_h
        products = waiting_products(had, supplier: supplier)
        products.each { |name, prepared| had[name].each { |sku, units| items[sku] = Item.new(sku: sku, prepared: prepared, had: units, own: random.rand(0..6), sold: 0, told: :delivers) } }
        read_waiting
        take_over(*products.values, own: items.transform_values(&:own))
      end
      original = shop.method(:set_stock)
      sell = lambda do |item, chance|
        next if random.rand(chance).positive? || !(offered = shop.stock_of(item.sku)).positive?

        units = random.rand(3).zero? ? random.rand(1..offered) : offered
        shop.sell(item.sku, units)
        item.sold += units
      end
      shop.define_singleton_method(:set_stock) do |variables|
        sent = variables.dig("input", "quantities").sole
        item = items.values.detect { |one| ShopVariant.find_by!(sku: one.sku).inventory_item_id == sent["inventoryItemId"] }
        from, to = sent.values_at("changeFromQuantity", "quantity")
        fate = random.rand(6)
        lost[fate.zero? ? :never_arrived : :arrived] += 1 if fate < 2
        raise Faraday::ConnectionFailed, "never arrived" if fate.zero?

        mine = item.own - item.sold
        # The owner's units that are left; or, from 0 and while the supplier delivers, two of the supplier's.
        most = undoing ? item.had - item.sold : [ mine, (2 if from.zero? && item.told == :delivers) ].compact.max
        wrong << [ item.to_h.except(:prepared), from, to ] if to > from && to > most
        put_backs[item.sku] += 1 if undoing
        answer = original.call(variables)
        raise Faraday::ConnectionFailed, "lost" if fate == 1

        answer
      end
      reader = ->(ids) { Product.where(id: ids).update_all(last_scraped_at: Time.current) && [] }
      keep = lambda do |at|
        travel_to(at) do
          items.each_value do |item|
            maintain(item.prepared, reader: reader)
            sell.call(item, 2)
          end
        end
      end

      50.times do |round|
        travel_to(start + ((round + 1) * 4).hours - 20.minutes) do
          items.each_value do |item|
            sell.call(item, 3)
            item.told = %i[delivers sold_out].sample(random: random) if random.rand(6).zero?
            item.prepared.supplier_product.update_columns(last_scraped_at: Time.current, **KINDS.fetch(item.told))
            next unless random.rand(10).zero? && FeedSettings.business_day >= variant_of(item.sku).purchases_count_from

            Imports::Decisions.new(item.prepared.reload, by: "owner@example.com").record_purchase(variant_of(item.sku), quantity: 3, purchased_on: FeedSettings.business_day)
            item.own += 3
          end
        end
        keep.call(start + ((round + 1) * 4).hours)
      end
      expect(lost.values_at(:arrived, :never_arrived)).to all(be > 5)

      undoing = true
      travel_to(start + 204.hours) { items.each_value { |item| give_back(item.prepared) } }
      10.times { |round| keep.call(start + (205 + round).hours) }
      expect(wrong).to eq([])
      expect(put_backs.values).to all(be <= 1)
      expect(ShopVariant.managed.count).to eq(0)
    end
  end

  it "overwrites no sale that comes between its reading and its write, and is right again once a person or the next run looked" do
    products = travel_to(start) do
      waiting_products({ "Mira" => { "mira" => 6 } }, supplier: supplier).tap do |made|
        read_waiting
        take_over(*made.values)
      end
    end
    travel_to(start + 1.hour) do
      shop.sell_before_write("mira", 2)
      automate
      expect(shop.stock_of("mira")).to eq(4)
    end
    travel_to(start + 2.hours) { automate }
    expect(shop.stock_of("mira")).to eq(2)
    expect(products["Mira"].shop_product.shop_variants.sole.stock_entries.pluck(:reason, :quantity_before, :quantity_after)).to eq([ [ "take_over", nil, 6 ], [ "cut_back", 4, 2 ] ])
  end

  # What the first runs after 50 take-overs do with the limits as they are by default (10 products a run, 40 a day, 10 listings a run).
  it "works through 50 take-overs hour by hour within the default limits: what no longer delivers first" do
    sizes = { "Gone" => 14, "Much" => 20, "Empty" => 16 }
    units = { "Gone" => 3, "Much" => 6, "Empty" => 0 }
    travel_to(start) do
      names = sizes.flat_map { |kind, count| Array.new(count) { |index| "#{kind}#{index}" } }
      made = waiting_products(names.to_h { |name| [ name, { name.downcase => units.fetch(name[/\D+/]) } ] }, supplier: supplier,
                              says: names.grep(/Gone/).index_with { { availability: "out_of_stock" } })
      read_waiting
      expect(take_over(*made.values).saved.size).to eq(50)
      expect(shop.mutations).to be_empty
    end
    read = []
    allow(Shopify::Maintenance).to receive(:read_listings) do |ids|
      read << ids.size
      Product.where(id: ids).update_all(last_scraped_at: Time.current)
      []
    end

    runs = Array.new(6) do |hour|
      travel_to(start + (hour + 1).hours) do
        shop.mutations.clear
        read.clear
        with_env(stock_released) { Imports::Automation::Run.new(workspaces: import_workspaces).call }
        numbers = shop.sent("SetStock").map { |sent| sent.dig("input", "quantities").sole }.group_by { |entry| [ entry["changeFromQuantity"], entry["quantity"] ] }.transform_values(&:size)
        [ numbers, read.sum ]
      end
    end

    expect(runs).to eq([
      [ { [ 3, 0 ] => 10 }, 0 ],
      [ { [ 3, 0 ] => 4, [ 6, 2 ] => 6 }, 0 ],
      [ { [ 6, 2 ] => 10 }, 0 ],
      [ { [ 6, 2 ] => 4, [ 0, 2 ] => 6 }, 6 ],
      [ { [ 0, 2 ] => 10 }, 10 ],
      [ {}, 0 ]
    ])
  end

  # A supplier's site that fails lowers nothing (rules 7 and 9; #110).
  it "cuts nothing while the supplier's site fails: errors, refusals and fewer than the counted answers \"not found\"" do
    travel_to(start) do
      made = waiting_products(Array.new(8) { |index| [ "Hero#{index}", { "hero#{index}" => 2 } ] }.to_h, supplier: supplier)
      read_waiting
      take_over(*made.values)
      failures = [ { "class" => "Http::ServerError" }, { "class" => "Http::BlockedError" }, { "class" => "Http::NotFoundError" }, { "class" => "Timeout" } ]
      made.values.each_with_index { |one, index| one.supplier_product.update_columns(last_error: failures[index % 4], consecutive_not_found: FeedSettings.not_found_threshold - 1) }
      automate
      expect(shop.mutations).to be_empty
    end
  end
end
