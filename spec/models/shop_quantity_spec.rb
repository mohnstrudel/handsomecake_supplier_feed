require "rails_helper"

# The log of the shop's numbers of a variant (#21), as
# ShopVariant#record_shop_quantity! writes it: what was sold by each, and
# since when the shop has it.
RSpec.describe ShopQuantity do
  let!(:supplier) { create(:fnc_supplier) }

  before { travel_to(clock("9:00")) }

  def logged(variant) = variant.shop_quantities.reload.map { |row| [ row.available, row.sold, row.held_since.strftime("%H:%M") ] }
  # What the count takes off where StoreMate knew the sales until then; nil where it cannot be said.
  def sold_since(variant, time) = ShopVariant.where(id: variant.id).pick(Arel.sql(described_class.sold_since(ShopVariant.connection.quote(clock(time)))))

  it "has one row per number and time with what was sold by it, and none for the same again" do
    variant = storemate_variant
    shop_says(variant, 3, since: clock("7:30"))
    travel 1.hour
    shop_says(variant, 3, since: clock("7:30"))
    # The shop touched the entry, and the number is the same.
    shop_says(variant, 3, since: clock("9:40"), via: "webhook")
    shop_says(variant, 1, since: clock("9:50"), via: "webhook")
    shop_says(variant, 4, since: clock("9:55"), via: "webhook")

    expect(logged(variant)).to eq([ [ 3, 0, "07:30" ], [ 3, 0, "09:40" ], [ 1, 2, "09:50" ], [ 4, -1, "09:55" ] ])
    expect([ "7:00", "8:00", "9:52", "9:59" ].map { |time| sold_since(variant, time) }).to eq([ nil, 0, 0, 0 ])
  end

  it "has none of a variant the import does not keep, or gives back" do
    variant = stocked_product.shop_product.shop_variants.sole
    shop_says(variant, 3, since: clock("7:30"))
    kept = storemate_variant(sku: "made-up-tavi")
    kept.update!(giving_back_since: Time.current, giving_back_by: "owner@example.com")
    kept.stock_entries.create!(reason: "own_goods", quantity_before: 3, quantity_after: 5, change: 2, location_id: StockHelpers::STOCK_LOCATION, recorded_by: "owner@example.com", created_at: clock("8:20"))
    shop_says(kept, 5, since: clock("8:30"))
    expect(kept.giving_back?).to be(true)
    expect(described_class.count).to eq(0)
  end

  # An older number is no word on what the shop has. It is one on what was sold by then.
  it "has a number that comes late at its own time, and never takes it for the one of now" do
    variant = storemate_variant
    shop_says(variant, 1, since: clock("8:40"))
    expect(shop_says(variant, 3, since: clock("8:20"), via: "webhook")).to be(false)
    expect(shop_says(variant, 2, since: clock("8:30"))).to be(false)
    expect(variant.shop_available).to eq(1)
    expect(logged(variant)).to eq([ [ 3, 0, "08:20" ], [ 2, 1, "08:30" ], [ 1, 2, "08:40" ] ])
    expect([ "8:25", "8:35", "8:45" ].map { |time| sold_since(variant, time) }).to eq([ 2, 1, 0 ])

    # Again, or one from before the take-over: nothing new.
    2.times { shop_says(variant, 3, since: clock("8:20"), via: "webhook") }
    shop_says(variant, 5, since: clock("7:50"), via: "webhook")
    expect(logged(variant).size).to eq(3)
  end

  it "says the same whichever of three webhooks comes first: sold, put back, sold again" do
    numbers = [ [ 2, "8:30" ], [ 3, "8:40" ], [ 2, "8:50" ] ]
    found = numbers.permutation.each_with_index.map do |order, index|
      variant = storemate_variant(sku: "made-up-#{index}")
      shop_says(variant, 3, since: clock("8:10"))
      order.each { |number, time| shop_says(variant, number, since: clock(time), via: "webhook") }
      [ "8:35", "8:45", "8:55" ].map { |time| sold_since(variant, time) }
    end
    expect(found.uniq).to eq([ [ 1, 1, 0 ] ])
  end

  it "keeps a number that says the same as the one before it: a late one may belong between them" do
    variant = storemate_variant
    [ [ 3, "8:10" ], [ 3, "8:40" ], [ 2, "8:50" ], [ 2, "8:30" ] ].each { |number, time| shop_says(variant, number, since: clock(time), via: "webhook") }
    expect(sold_since(variant, "8:45")).to eq(1)
  end

  describe "around a write of the import" do
    let(:variant) { storemate_variant.tap { |one| shop_says(one, 2, since: clock("8:40")) } }

    it "writes both sides of it with the same number of units sold" do
      variant
      travel 1.minute
      import_writes(variant, 5)
      travel 1.minute
      import_writes(variant, 0, reason: "cut_back")
      expect(logged(variant)).to eq([ [ 2, 1, "08:40" ], [ 5, 1, "09:01" ], [ 0, 1, "09:02" ] ])
    end

    it "writes no number of now while a write has no answer, and once a reading settled it the number with what it makes sold" do
      variant
      travel 1.minute
      variant.stock_sent!(from: 2, to: 5, reason: "own_goods", run_id: SecureRandom.uuid, by: "owner@example.com", now: Time.current)
      # The shop took it, and one was sold at once. The ledger does not have the 5 yet: 4 would read as "nothing sold".
      shop_says(variant, 4, since: clock("9:01") + 10, via: "webhook")
      shop_says(variant, 4, since: clock("9:01") + 10)
      expect(variant.shop_quantities.reject(&:lowest_only).map(&:sold)).to eq([ 1 ])

      travel 2.minutes
      shop_says(variant, 4, since: clock("9:01") + 10)
      expect(variant.stock_unanswered?).to be(false)
      expect(logged(variant)).to eq([ [ 2, 1, "08:40" ], [ 4, 2, "09:01" ] ])
    end

    # Which of the two the shop had is not known: the lowest "sold" that is possible counts, and what is sold now stays.
    it "has a number that came while a write had no answer for the lowest alone" do
      variant
      travel 1.minute
      variant.stock_sent!(from: 2, to: 0, reason: "cut_back", run_id: SecureRandom.uuid, by: "owner@example.com", now: Time.current)
      shop_says(variant, 3, since: clock("9:01") + 10, via: "webhook")
      expect(variant.shop_quantities.map { |row| [ row.available, row.sold, row.lowest_only ] }).to eq([ [ 2, 1, false ], [ 3, -2, true ] ])
      expect([ sold_since(variant, "8:50"), sold_since(variant, "9:02") ]).to eq([ 3, 3 ])

      # Back at 2 by another sale, which the reading that settles the write finds. The unit that came back in between is not lost.
      shop_says(variant, 2, since: clock("9:01") + 40, via: "webhook")
      travel 2.minutes
      shop_says(variant, 2, since: clock("9:01") + 40)
      expect(logged(variant).last).to eq([ 2, 1, "09:01" ])
      expect(sold_since(variant, "9:03")).to eq(0)
      expect(ShopVariant.where(id: variant.id).pick(Arel.sql(described_class.sold_since("TIMESTAMP '2026-12-21 09:01:20'")))).to be >= 1
    end

    # 3 to 2 is sent, and the shop sold one just before: it refuses, and 2 are there of the 3.
    it "has a number that came while a write was sent for what is sold now, once the shop refused the write" do
      [ [ 3, 2, 2 ], [ 5, 4, 4 ], [ 5, 3, 3 ] ].each_with_index do |(had, sent, left), index|
        refused = storemate_variant(sku: "made-up-refused-#{index}", had: had, bought: had)
        shop_says(refused, had, since: clock("8:30"))
        refused.stock_sent!(from: had, to: sent, reason: "cut_back", run_id: SecureRandom.uuid, by: "owner@example.com", now: Time.current)
        shop_says(refused, left, since: Time.current, via: "webhook")
        expect(sold_since(refused, "8:40")).to be < had - left
        refused.stock_refused!(now: Time.current)
        expect(refused.stock_unanswered?).to be(false)
        expect(sold_since(refused, "8:40")).to eq(had - left)
      end
    end

    it "counts a late number from before it by the ledger of then, and the lowest where the write was close" do
      variant = storemate_variant
      shop_says(variant, 2, since: clock("8:30"))
      variant.stock_entries.create!(reason: "own_goods", quantity_before: 2, quantity_after: 5, change: 3, location_id: StockHelpers::STOCK_LOCATION, recorded_by: "owner@example.com", created_at: clock("8:50"))
      shop_says(variant, 5, since: clock("8:50"), via: "push")
      shop_says(variant, 3, since: clock("8:40"), via: "webhook")
      expect(logged(variant)).to eq([ [ 2, 1, "08:30" ], [ 3, 0, "08:40" ], [ 5, 1, "08:50" ] ])

      # One minute before the ledger has it: the 6 may be from before the write or from after it.
      shop_says(variant, 6, since: clock("8:49"), via: "webhook")
      expect(logged(variant)[2]).to eq([ 6, -3, "08:49" ])
      expect(sold_since(variant, "8:55")).to eq(0)

      # A cut, and the shop's clock is behind ours: the 1 is what the cut made, and nothing was sold.
      cut = storemate_variant(sku: "made-up-cut")
      shop_says(cut, 3, since: clock("8:30"))
      cut.stock_entries.create!(reason: "cut_back", quantity_before: 3, quantity_after: 1, change: -2, location_id: StockHelpers::STOCK_LOCATION, recorded_by: "owner@example.com", created_at: clock("8:50"))
      shop_says(cut, 1, since: clock("8:52"))
      shop_says(cut, 1, since: clock("8:49"), via: "webhook")
      expect(logged(cut)).to eq([ [ 3, 0, "08:30" ], [ 1, 0, "08:49" ], [ 1, 0, "08:52" ] ])
    end

    # Whether the 5 are in it or not: with 1 left, two are sold at least.
    it "takes a sale off while a write has no answer as far as the number shows it either way" do
      variant
      travel 1.minute
      variant.stock_sent!(from: 2, to: 5, reason: "own_goods", run_id: SecureRandom.uuid, by: "owner@example.com", now: Time.current)
      shop_says(variant, 1, since: clock("9:01") + 10, via: "webhook")
      expect(sold_since(variant, "8:50")).to eq(1)
    end

    it "does not take the number from before it for one after it: a webhook that comes late, a reading that began before" do
      variant
      travel 1.minute
      variant.stock_entries.create!(reason: "own_goods", quantity_before: 2, quantity_after: 5, change: 3, location_id: StockHelpers::STOCK_LOCATION, recorded_by: "owner@example.com", created_at: Time.current)
      shop_says(variant, 2, since: clock("8:40"), via: "webhook")
      shop_says(variant, 2, since: clock("8:40"), at: 30.seconds.ago)
      expect(logged(variant)).to eq([ [ 2, 1, "08:40" ] ])

      shop_says(variant, 5, since: clock("9:01"), via: "webhook")
      expect(logged(variant)).to eq([ [ 2, 1, "08:40" ], [ 5, 1, "09:01" ] ])
    end

    it "takes the number of a reading after it also where the shop's second is the one of the number before" do
      variant
      variant.stock_entries.create!(reason: "own_goods", quantity_before: 2, quantity_after: 5, change: 3, location_id: StockHelpers::STOCK_LOCATION, recorded_by: "owner@example.com", created_at: Time.current)
      shop_says(variant, 5, since: clock("8:40"), via: "push")
      expect(logged(variant)).to eq([ [ 5, 1, "08:40" ] ])
    end
  end

  describe "two numbers of one second" do
    let(:variant) { storemate_variant.tap { |one| shop_says(one, 3, since: clock("7:30")) } }

    [ [ 2, 1 ], [ 1, 2 ] ].each do |order|
      it "has both while their order is not known (#{order.join(' then ')}), and takes off the most; a reading leaves the last" do
        order.each { |number| shop_says(variant, number, since: clock("8:50"), via: "webhook") }
        expect(logged(variant)).to contain_exactly([ 3, 0, "07:30" ], [ 2, 1, "08:50" ], [ 1, 2, "08:50" ])
        expect([ sold_since(variant, "8:00"), sold_since(variant, "8:55") ]).to eq([ 2, 1 ])

        shop_says(variant, 1, since: clock("8:50"))
        expect(logged(variant)).to eq([ [ 3, 0, "07:30" ], [ 1, 2, "08:50" ] ])
        expect([ sold_since(variant, "8:00"), sold_since(variant, "8:55") ]).to eq([ 2, 0 ])
      end
    end
  end

  describe "how many rows stay" do
    # One unit sold and put back, every hour.
    def hours(variant, count, from: 0)
      count.times do |hour|
        travel_to(clock("9:00") + (from + hour + 1).hours)
        shop_says(variant, 3 - ((from + hour + 1) % 3), since: Time.current - 5.minutes)
      end
    end

    it "are two days of a variant StoreMate says nothing of, and the lowest of the older ones" do
      variant = storemate_variant
      hours(variant, 100)
      rows = variant.shop_quantities.reload
      expect(rows.size).to be_between(48, 51)
      expect(rows.map(&:held_since).min).to be < 2.days.ago
    end

    it "are those since StoreMate knew the sales last, and that goes on to the right number after weeks without StoreMate" do
      variant = storemate_variant
      hours(variant, 10)
      counted(storemate_has(variant, free: 3), s: Time.current - 3.hours)
      as_of = variant.storemate_counts.sole.as_of
      hours(variant, 1, from: 10)
      expect(variant.shop_quantities.reload.size).to eq(5)
      expect(variant.shop_quantities.first.held_since).to be <= as_of

      all = variant.shop_quantities.map(&:sold)
      allow(described_class).to receive(:outdated).and_wrap_original { |original, rows, **options| all << rows.last.sold && original.call(rows, **options) }
      hours(variant, 200, from: 11)
      expect(variant.shop_quantities.reload.size).to be_between(48, 52)
      # What is taken off is what the whole log would say.
      expect(own_by_storemate(variant)).to eq(3 - (all.last - all.min))
    end

    # Thinned out, the log may say more was sold since a time than the whole log says, and never less.
    it "never make less sold than all rows would, whatever is asked for later" do
      random = Random.new(7)
      200.times do
        now = clock("9:00")
        rows = Array.new(random.rand(2..12)) { |index| described_class.new(id: index + 1, sold: random.rand(-2..5), held_since: now - random.rand(1..120).hours, created_at: now - 1.hour, lowest_only: random.rand(3).zero?) }.sort_by(&:held_since)
        as_of = [ nil, now - random.rand(1..130).hours ].sample(random: random)
        kept = rows - described_class.outdated(rows, managed_since: now - 1.year, as_of: as_of, now: now)
        base = ->(list, time) { list.select { |row| row.held_since <= time }.map(&:held_since).max&.then { |held| list.select { |row| row.held_since >= held }.map(&:sold).min } }

        expect(kept.last).to eq(rows.last)
        # What is sold now is known by it.
        expect(kept.reject(&:lowest_only).last).to eq(rows.reject(&:lowest_only).last)
        expect(base.(kept, as_of)).to eq(base.(rows, as_of)) if as_of
        (1..125).each do |hours|
          later = now - hours.hours
          next if as_of && later < as_of

          expect(base.(kept, later) || -99).to be <= base.(rows, later) if base.(rows, later)
        end
      end
    end
  end

  it "says nothing of what was sold by a number from before a second take-over" do
    variant = storemate_variant
    shop_says(variant, 1, since: clock("8:30"))
    expect(sold_since(variant, "8:40")).to eq(0)
    variant.given_back!
    variant.update!(managed_since: 1.minute.from_now, managed_by: "owner@example.com", purchases_count_from: Date.new(2027, 1, 1))
    expect(sold_since(variant, "9:30")).to be_nil
  end

  it "goes with its variant, and does not keep it from being deleted" do
    variant = storemate_variant
    shop_says(variant, 3, since: clock("7:30"))
    counted(storemate_has(variant, free: 3), s: clock("8:00"))
    [ StockEntry, Purchase ].each(&:delete_all)
    ShopVariant.find(variant.id).destroy!
    expect([ described_class.count, StoremateCount.count ]).to eq([ 0, 0 ])
  end
end
