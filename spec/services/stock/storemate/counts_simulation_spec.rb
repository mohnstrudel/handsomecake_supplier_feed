require "rails_helper"

# Days of made-up events between the shop and StoreMate (#21): sales, orders
# cancelled with and without the unit put back, units freed in StoreMate later,
# purchases, moves, sales outside the shop, hourly loads that fail, hours
# without an answer, writes of the import whose answer is lost, webhooks that come twice, late and
# in the wrong order, and a stock given back and taken over again.
#
# What really exists is worked out here from the events alone. The units
# StoreMate's count comes to are never more, right after every reading and
# right before every write; and where StoreMate knows everything they are the
# same.
#
# Left out is what the plan names as not seen: a cancelled order and a new one
# between two looks at the shop where no webhook tells of them, and what
# happens outside the shop between a reading and the write that follows it.
RSpec.describe "The own units by StoreMate over many hours" do
  let!(:supplier) { create(:fnc_supplier) }
  let(:start) { Time.utc(2026, 12, 21, 8) }

  # shelf, undecided: the units there are, sold or not. orders: of the shop. number, since: what the shop has.
  item = Struct.new(:variant, :shelf, :undecided, :orders, :number, :since, :blocked, :deliveries, keyword_init: true) do
    # Units that are there and promised to nobody. One of a cancelled order is back once the shop put it back or StoreMate freed it.
    def exist = shelf + undecided - orders.count { |order| !order[:back] && !order[:freed] }
    # Those StoreMate knows of and has not freed.
    def known = orders.count { |order| order[:known] && !order[:freed] }
  end
  order = ->(**values) { { known: false, cancelled: false, cancel_known: false, back: false, freed: false }.merge(values) }

  { 11 => true, 29 => true, 64 => true, 150 => true, 5 => false, 38 => false, 97 => false, 210 => false }.each do |seed, webhooks|
    it "never has more than there is, and where all is known the same (world #{seed}, #{webhooks ? 'with' : 'without'} webhooks)" do
      random = Random.new(seed)
      checked = Hash.new(0)
      once_in = ->(times) { random.rand(times).zero? }
      travel_to(start)
      decide_warehouses
      items = Array.new(4) do |index|
        units = random.rand(0..6)
        item.new(variant: storemate_variant(had: units, bought: units, sku: "made-up-#{index}", at: start), shelf: units, undecided: 0, orders: [], number: units, since: start - 1.hour, blocked: false, deliveries: [])
      end

      # The shop's number changes, and a webhook may tell of it: at once, twice, or together with the next one and before it.
      change = lambda do |one, by, at|
        one.number += by
        one.since = at
        next unless webhooks

        one.deliveries << [ one.number, at ]
        next if once_in.(4)

        one.deliveries.reverse_each { |number, since| shop_says(one.variant, number, since: since, via: "webhook") }
        number, since = one.deliveries.sample(random: random)
        shop_says(one.variant, number, since: since, via: "webhook") if once_in.(3)
        one.deliveries = one.deliveries.last(1) if once_in.(3)
      end
      look = lambda do |one|
        shop_says(one.variant, one.number, since: one.since)
        one.blocked = false
        one.deliveries.clear
      end
      in_the_shop = lambda do |one, at|
        travel_to(at)
        case random.rand(5)
        when 0, 1
          next if one.number < 1 || one.blocked

          one.orders << order.()
          change.(one, -1, at)
          # Another one within the same second.
          next unless one.number.positive? && once_in.(4)

          one.orders << order.()
          change.(one, -1, at)
        when 2
          found = one.orders.reject { |entry| entry[:cancelled] }.sample(random: random) or next
          found[:cancelled] = true
          next if once_in.(3)

          found[:back] = true
          change.(one, 1, at)
          # Without a webhook the next order would not be seen: the gap the plan names. The same where a webhook is still on its way.
          one.blocked = !webhooks || one.deliveries.size > 1
        end
      end
      elsewhere = lambda do |one|
        case random.rand(10)
        when 0 then one.shelf += random.rand(1..3)
        when 1 then one.shelf -= 1 if one.shelf.positive?
        when 2 then one.undecided += 1
        when 3, 7 then one.shelf, one.undecided = one.shelf + one.undecided, 0
        when 4..6 then one.orders.select { |entry| entry[:cancel_known] }.sample(random: random)&.store(:freed, true)
        end
      end
      sales_known = start - 5.minutes
      load = lambda do |at|
        items.each { |one| one.orders.each { |entry| entry.merge!(known: true, cancel_known: entry[:cancelled]) } }
        sales_known = at
      end
      read = lambda do
        all = items.map { |one| storemate_has(one.variant, **split(one)) }
        counted({ units: all.flat_map { |has| has[:units] }, sales: all.flat_map { |has| has[:sales] } }, s: sales_known - 5.minutes)
      end
      never_more = lambda do |when_|
        items.each do |one|
          own = own_by_storemate(one.variant) or next checked[:none] += 1
          expect(own).to be <= one.exist, "#{when_}, #{one.variant.sku}: #{own} counted, #{one.exist} there; #{one.to_h.except(:variant)}, #{one.variant.shop_quantities.reload.last(4).map { |row| [ row.available, row.sold, row.held_since.strftime('%d %H:%M') ] }}"
          checked[own == one.exist ? :right : :fewer] += 1
        end
      end
      silent = 0

      60.times do |hour|
        at = start + (hour + 1).hours
        travel_to(at)
        load.(at) unless once_in.(6)
        items.each { |one| in_the_shop.(one, at + random.rand(1..18).minutes) if once_in.(5) }
        # StoreMate may have an order already that came after its last load.
        items.each { |one| one.orders.each { |entry| entry[:known] = true if once_in.(5) } }
        items.each { |one| elsewhere.(one) if once_in.(4) }

        travel_to(at + 20.minutes)
        items.each(&look)
        silent = silent.positive? ? silent - 1 : (random.rand(3..8) if once_in.(15)).to_i
        read.() if silent.zero?
        never_more.("#{hour}:20") if silent.zero?
        # Where StoreMate knows all there is to know of a variant and is in no doubt, the number is the right one.
        items.each do |one|
          next unless silent.zero? && one.undecided.zero? && one.since <= sales_known - 5.minutes && one.known == one.orders.count { |entry| !entry[:back] && !entry[:freed] } && !one.variant.reload.stock_unanswered?

          expect(own_by_storemate(one.variant)).to eq(one.exist).or(be_nil), "#{hour}:20, #{one.to_h.except(:variant)}"
          checked[:exact] += 1
        end

        # From here on a sale is seen by the look before the write alone.
        items.each { |one| in_the_shop.(one, at + random.rand(21..29).minutes) if once_in.(6) }
        travel_to(at + 30.minutes)
        items.each(&look)
        never_more.("#{hour}:30") if silent.zero?
        items.each { |one| write(one, random) }

        items.each do |one|
          in_the_shop.(one, at + random.rand(32..58).minutes) if once_in.(5)
          elsewhere.(one) if once_in.(4)
          next unless once_in.(60) && !one.variant.reload.stock_unanswered?

          # Given back and taken over again, with the number the shop has.
          look.(one)
          travel 1.second
          one.variant.given_back!
          one.variant.update!(managed_since: Time.current, managed_by: "owner@example.com", purchases_count_from: Date.new(2027, 1, 1))
          one.variant.stock_entries.create!(reason: "take_over", quantity_after: one.number, change: one.number, location_id: StockHelpers::STOCK_LOCATION, recorded_by: "owner@example.com", created_at: Time.current)
          checked[:again] += 1
        end
      end

      # Nothing happens any more: the undecided units are decided about, and StoreMate gets what it lacks.
      2.times do |hour|
        at = start + (62 + hour).hours
        travel_to(at)
        items.each { |one| one.shelf, one.undecided = one.shelf + one.undecided, 0 }
        items.each { |one| one.orders.each { |entry| entry[:freed] = true if entry[:cancelled] } }
        load.(at)
        travel_to(at + 20.minutes)
        items.each(&look)
        read.()
      end
      items.each { |one| expect(own_by_storemate(one.variant)).to eq(one.exist), one.to_h.except(:variant).inspect }
      expect(checked[:right]).to be > 60
      expect(checked[:fewer]).to be > 50
      expect(checked[:exact]).to be > 30
      expect(ShopQuantity.group(:shop_variant_id).count.values).to all(be < 60)
      expect(StoremateCount.group(:shop_variant_id).count.values).to all(be <= StoremateCount::KEPT)
    end
  end

  # As StoreMate has it: a sale linked to a unit, or open where no unit is left for it.
  def split(one)
    linked = [ one.known, one.shelf ].min
    { free: one.shelf - linked, linked: linked, unlinked: one.known - linked, undecided: one.undecided }
  end

  # What a later part would write: the own units, or two of the supplier's once nothing is left. One answer in five is lost.
  def write(one, random)
    own = own_by_storemate(one.variant) or return
    return if one.variant.reload.stock_unanswered?

    target = own.positive? ? own : [ one.number, 2 ].min
    target = 2 if own <= 0 && one.number.zero? && random.rand(3).zero?
    return if target == one.number

    from = one.number
    fate = random.rand(10)
    one.variant.stock_sent!(from: from, to: target, reason: "own_goods", run_id: SecureRandom.uuid, by: "owner@example.com", now: Time.current)
    one.number, one.since = target, Time.current unless fate.zero?
    return if fate < 2

    one.variant.stock_entries.create!(reason: "own_goods", quantity_before: from, quantity_after: target, change: target - from, location_id: StockHelpers::STOCK_LOCATION, recorded_by: "owner@example.com", created_at: Time.current)
    one.variant.stock_answered!
    shop_says(one.variant, one.number, since: one.since, via: "push")
  end
end
