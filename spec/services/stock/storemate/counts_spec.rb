require "rails_helper"

# How many own units a variant has by StoreMate (#21): the worked examples of
# the plan with their numbers, and what a reading that is not sure, a write
# without an answer, a late webhook and a second take-over make of it.
RSpec.describe Stock::Storemate::Counts do
  let!(:supplier) { create(:fnc_supplier) }

  before do
    travel_to(clock("9:20"))
    decide_warehouses
  end

  def last_count(variant) = variant.storemate_counts.reload.last
  # F, sold / base as their difference, and own.
  def numbers(variant) = last_count(variant).then { |count| [ count.free, count.sold_since, count.own ] }

  # 3 units free, 3 on offer, counted at 9:20.
  def usual(**options)
    storemate_variant(**options).tap do |variant|
      shop_says(variant, 3, since: clock("7:30"))
      counted(storemate_has(variant, free: 3), s: clock("8:55"))
      expect(numbers(variant)).to eq([ 3, 0, 3 ])
    end
  end

  describe "the worked examples of the plan" do
    it "1: takes a sale off that StoreMate does not have yet, and does not take it off twice" do
      variant = usual
      travel_to(clock("10:20"))
      shop_says(variant, 2, since: clock("10:10"))
      counted(storemate_has(variant, free: 3), s: clock("9:55"))
      expect(numbers(variant)).to eq([ 3, 1, 2 ])

      travel_to(clock("11:20"))
      shop_says(variant, 2, since: clock("10:10"))
      counted(storemate_has(variant, free: 2, linked: 1), s: clock("10:55"))
      expect(numbers(variant)).to eq([ 2, 0, 2 ])
      expect(compared(variant)).to have_attributes(app: 2, storemate: 2, differs?: false)
    end

    it "2: offers one too few for an hour where two sales lie on either side of S and the app saw nothing between" do
      variant = usual
      travel_to(clock("11:20"))
      shop_says(variant, 1, since: clock("11:05"))
      counted(storemate_has(variant, free: 2, linked: 1), s: clock("10:55"))
      expect(numbers(variant)).to eq([ 2, 2, 0 ])

      travel_to(clock("12:20"))
      shop_says(variant, 1, since: clock("11:05"))
      counted(storemate_has(variant, free: 1, linked: 2), s: clock("11:55"))
      expect(numbers(variant)).to eq([ 1, 0, 1 ])
    end

    it "2: is right at once where the shop's webhook brought the number in between" do
      variant = usual
      travel_to(clock("10:41"))
      shop_says(variant, 2, since: clock("10:40"), via: "webhook")
      travel_to(clock("11:20"))
      shop_says(variant, 1, since: clock("11:05"))
      counted(storemate_has(variant, free: 2, linked: 1), s: clock("10:55"))
      expect(numbers(variant)).to eq([ 2, 1, 1 ])
    end

    it "3: does not move when a unit is linked to its sale later" do
      variant = usual
      travel_to(clock("10:20"))
      shop_says(variant, 2, since: clock("9:30"))
      counted(storemate_has(variant, free: 3, unlinked: 1), s: clock("9:55"))
      expect(numbers(variant)).to eq([ 2, 0, 2 ])

      travel_to(clock("11:20"))
      counted(storemate_has(variant, free: 2, linked: 1), s: clock("10:55"))
      expect(numbers(variant)).to eq([ 2, 0, 2 ])
      expect(variant.storemate_counts.count).to eq(2)
    end

    it "4 and 5: follows a unit that moves to a warehouse that does not count, and one sold outside the shop" do
      variant = usual
      travel_to(clock("10:20"))
      counted(storemate_has(variant, free: 2, sent: 1), s: clock("9:55"))
      expect(numbers(variant)).to eq([ 2, 0, 2 ])
      expect(compared(variant)).to have_attributes(app: 3, storemate: 2, differs?: true, doubts: [], waits: nil)

      travel_to(clock("11:20"))
      counted(storemate_has(variant, free: 1, sent: 1, linked: 1), s: clock("10:55"))
      expect(compared(variant)).to have_attributes(app: 3, storemate: 1)
    end

    # A sale at 9:30 that StoreMate knows.
    def after_a_known_sale
      usual.tap do |variant|
        travel_to(clock("10:20"))
        shop_says(variant, 2, since: clock("9:30"))
        counted(storemate_has(variant, free: 2, linked: 1), s: clock("9:55"))
        expect(numbers(variant)).to eq([ 2, 0, 2 ])
      end
    end

    it "6a: gives a cancelled unit back once StoreMate frees it, not when the shop does" do
      variant = after_a_known_sale
      travel_to(clock("10:31"))
      shop_says(variant, 3, since: clock("10:30"), via: "webhook")
      expect(own_by_storemate(variant)).to eq(2)

      travel_to(clock("11:20"))
      shop_says(variant, 3, since: clock("10:30"))
      counted(storemate_has(variant, free: 2, linked: 1), s: clock("10:55"))
      expect(numbers(variant)).to eq([ 2, 0, 2 ])

      travel_to(clock("12:20"))
      counted(storemate_has(variant, free: 3), s: clock("11:55"))
      expect(numbers(variant)).to eq([ 3, 0, 3 ])
    end

    it "6b: gives it back also where the shop does not" do
      variant = after_a_known_sale
      travel_to(clock("11:20"))
      shop_says(variant, 2, since: clock("9:30"))
      counted(storemate_has(variant, free: 3), s: clock("10:55"))
      expect(numbers(variant)).to eq([ 3, 0, 3 ])
      expect(compared(variant)).to have_attributes(app: 2, storemate: 3)
    end

    it "6c: keeps a unit back that was cancelled and sold again, until StoreMate has both" do
      variant = after_a_known_sale
      travel_to(clock("11:01"))
      shop_says(variant, 3, since: clock("11:00"), via: "webhook")
      travel_to(clock("11:11"))
      shop_says(variant, 2, since: clock("11:10"), via: "webhook")
      expect(own_by_storemate(variant)).to eq(1)
      travel_to(clock("11:20"))
      shop_says(variant, 2, since: clock("11:10"))
      counted(storemate_has(variant, free: 2, linked: 1), s: clock("10:55"))
      expect(numbers(variant)).to eq([ 2, 1, 1 ])

      travel_to(clock("12:20"))
      counted(storemate_has(variant, free: 2, linked: 1), s: clock("11:55"))
      expect(numbers(variant)).to eq([ 2, 0, 2 ])
    end

    it "7: follows a purchase that is deleted, also the last one" do
      variant = usual
      travel_to(clock("10:20"))
      counted(storemate_has(variant, free: 2), s: clock("9:55"))
      expect(numbers(variant)).to eq([ 2, 0, 2 ])

      other = storemate_variant(sku: "made-up-tavi")
      shop_says(other, 3, since: clock("7:30"))
      travel_to(clock("11:20"))
      counted(storemate_has(other, free: 3), s: clock("10:55"))
      expect(numbers(variant)).to eq([ 0, 0, 0 ])
      expect(compared(variant)).to have_attributes(app: 3, storemate: 0, doubts: [])
    end

    it "8: has units owed before the take-over in F, which the ledger never learns" do
      variant = storemate_variant(had: 0, bought: 0)
      shop_says(variant, 0, since: clock("7:30"))
      counted(storemate_has(variant, linked: 1, unlinked: 2), s: clock("8:55"))
      expect(numbers(variant)).to eq([ -2, 0, -2 ])

      travel_to(clock("10:20"))
      variant.purchases.create!(quantity: 5, purchased_on: clock("9:00").to_date + 1, source: "manual", entered_by: "owner@example.com")
      counted(storemate_has(variant, free: 3, linked: 3), s: clock("9:55"))
      expect(numbers(variant)).to eq([ 3, 0, 3 ])
      expect(compared(variant)).to have_attributes(app: 5, storemate: 3)
    end

    it "9: is below 0 for a supplier's unit sold as a pre-order, and 1 once 2 are bought" do
      variant = storemate_variant(had: 2, bought: 0, origin: "created")
      shop_says(variant, 1, since: clock("8:30"))
      counted(storemate_has(variant, unlinked: 1), s: clock("8:55"))
      expect(numbers(variant)).to eq([ -1, 0, -1 ])
      expect(compared(variant)).to have_attributes(app: 0, storemate: 0, differs?: false)

      travel_to(clock("10:20"))
      variant.purchases.create!(quantity: 2, purchased_on: clock("9:00").to_date, source: "manual", entered_by: "owner@example.com")
      counted(storemate_has(variant, free: 1, linked: 1), s: clock("9:55"))
      expect(numbers(variant)).to eq([ 1, 0, 1 ])
      expect(compared(variant)).to have_attributes(app: 1, storemate: 1, differs?: false)
    end
  end

  describe "the units as they are now" do
    it "loses a sale the shop reports after the reading at once, without a new row" do
      variant = usual
      travel_to(clock("9:41"))
      shop_says(variant, 2, since: clock("9:40"), via: "webhook")
      expect(own_by_storemate(variant)).to eq(2)
      expect(compared(variant)).to have_attributes(app: 2, storemate: 2, sold_since: 1, differs?: false)
      expect(variant.storemate_counts.count).to eq(1)
    end

    it "sees a sale behind a number above what was offered" do
      variant = usual
      # An order from before the take-over is cancelled: the shop has 4 where 3 were offered. Then one is sold.
      travel_to(clock("9:31"))
      shop_says(variant, 4, since: clock("9:30"), via: "webhook")
      travel_to(clock("9:41"))
      shop_says(variant, 3, since: clock("9:40"), via: "webhook")
      expect(own_by_storemate(variant)).to eq(2)
    end

    it "is not moved by what the import writes" do
      variant = usual
      travel_to(clock("9:31"))
      shop_says(variant, 2, since: clock("9:30"))
      travel_to(clock("9:35"))
      import_writes(variant, 5)
      expect(own_by_storemate(variant)).to eq(2)
      travel_to(clock("9:36"))
      import_writes(variant, 0, reason: "cut_back")
      expect(own_by_storemate(variant)).to eq(2)
    end
  end

  describe "from when a variant is counted" do
    it "is the first reading whose S is at or after the take-over" do
      variant = storemate_variant(at: clock("9:00"))
      shop_says(variant, 3, since: clock("7:30"))
      counted(storemate_has(variant, free: 5), s: clock("8:59"))
      expect(last_count(variant)).to be_nil
      expect(compared(variant)).to have_attributes(app: 3, storemate: nil, waits: :kept_since)

      travel_to(clock("10:20"))
      counted(storemate_has(variant, free: 5), s: clock("9:00"))
      expect(numbers(variant)).to eq([ 5, 0, 5 ])
    end

    it "makes no new count where no number held at S, and keeps the one there was" do
      variant = storemate_variant
      shop_says(variant, 3, since: clock("9:10"))
      counted(storemate_has(variant, free: 3), s: clock("8:55"))
      expect(last_count(variant)).to be_nil
      expect(compared(variant)).to have_attributes(waits: :no_number, storemate: nil)

      travel_to(clock("10:20"))
      counted(storemate_has(variant, free: 3), s: clock("9:55"))
      ShopQuantity.where(shop_variant: variant).delete_all
      shop_says(variant, 2, since: clock("10:10"))
      travel_to(clock("11:20"))
      counted(storemate_has(variant, free: 9), s: clock("10:05"))
      expect(numbers(variant)).to eq([ 3, 0, 3 ])
      expect(compared(variant)).to have_attributes(storemate: 3, waits: :no_number)
    end

    it "counts nothing where StoreMate does not say until when it knows the sales" do
      variant = usual
      travel_to(clock("10:20"))
      counted(storemate_has(variant, free: 9), s: nil)
      expect(numbers(variant)).to eq([ 3, 0, 3 ])
      expect(compared(variant)).to have_attributes(storemate: 3, waits: :sales_unknown)
    end

    it "takes an S that went back for what it is: more is taken off, or nothing is counted" do
      variant = usual
      travel_to(clock("10:20"))
      shop_says(variant, 2, since: clock("9:30"))
      counted(storemate_has(variant, free: 2, linked: 1), s: clock("9:55"))
      travel_to(clock("11:20"))
      counted(storemate_has(variant, free: 2, linked: 1), s: clock("9:25"))
      expect(numbers(variant)).to eq([ 2, 1, 1 ])

      travel_to(clock("12:20"))
      counted(storemate_has(variant, free: 2, linked: 1), s: clock("7:10"))
      expect(numbers(variant)).to eq([ 2, 1, 1 ])
    end

    it "starts anew at a second take-over: no number and no count from before it is used" do
      variant = usual
      travel_to(clock("9:31"))
      shop_says(variant, 1, since: clock("9:30"), via: "webhook")
      travel_to(clock("9:40"))
      variant.reload.update!(giving_back_since: clock("9:40"), giving_back_by: "owner@example.com")
      expect(compared(variant)).to be_nil
      travel_to(clock("9:41"))
      expect { shop_says(variant, 1, since: clock("9:30")) }.not_to change(ShopQuantity, :count)
      travel_to(clock("9:42"))
      variant.given_back!
      # Taken over with the one unit that is there, and one sold right after.
      travel_to(clock("10:00"))
      variant.update!(managed_since: Time.current, managed_by: "owner@example.com", purchases_count_from: Date.new(2026, 12, 22))
      variant.stock_entries.create!(reason: "take_over", quantity_after: 1, change: 1, location_id: StockHelpers::STOCK_LOCATION, recorded_by: "owner@example.com", created_at: Time.current)
      expect(compared(variant)).to have_attributes(storemate: nil, waits: :kept_since)

      travel_to(clock("10:20"))
      shop_says(variant, 1, since: clock("9:30"))
      counted(storemate_has(variant, free: 1, linked: 2), s: clock("9:55"))
      expect(compared(variant)).to have_attributes(storemate: nil, waits: :kept_since)

      travel_to(clock("11:20"))
      counted(storemate_has(variant, free: 1, linked: 2), s: clock("10:55"))
      expect(numbers(variant)).to eq([ 1, 0, 1 ])
      expect(variant.shop_quantities.reload.map { |row| [ row.available, row.sold ] }).to eq([ [ 1, 0 ] ])
    end
  end

  describe "a doubt" do
    it "raises nothing, and is over once the reading is sure" do
      variant = usual
      travel_to(clock("10:20"))
      counted(storemate_has(variant, free: 4, undecided: 2), s: clock("9:55"))
      expect(last_count(variant)).to have_attributes(free: 4, doubts: [ "undecided" ], before: 3, most: 6, own: 3, units: 3)
      expect(compared(variant)).to have_attributes(storemate: 3, doubts: [ "undecided" ])

      travel_to(clock("11:20"))
      counted(storemate_has(variant, free: 6), s: clock("10:55"))
      expect(numbers(variant)).to eq([ 6, 0, 6 ])
      expect(last_count(variant)).to have_attributes(doubts: [], before: nil, most: nil)
    end

    it "hides no fall, with the undecided units taken as free" do
      variant = usual
      travel_to(clock("10:20"))
      counted(storemate_has(variant, free: 1, undecided: 1), s: clock("9:55"))
      expect(last_count(variant)).to have_attributes(before: 3, most: 2, own: 2)
      travel_to(clock("11:20"))
      counted(storemate_has(variant, free: 9, undecided: 1), s: clock("10:55"))
      expect(last_count(variant)).to have_attributes(before: 2, most: 10, own: 2)
    end

    it "goes on losing what the shop sells, and gains nothing by a unit that comes back" do
      variant = usual
      travel_to(clock("10:20"))
      shop_says(variant, 2, since: clock("9:30"))
      # StoreMate knows the sale: 2 at most, and 3 less 1 before.
      counted(storemate_has(variant, free: 1, linked: 1, undecided: 1), s: clock("9:55"))
      expect(last_count(variant)).to have_attributes(before: 2, most: 2, own: 2)
      travel_to(clock("10:31"))
      shop_says(variant, 3, since: clock("10:30"), via: "webhook")
      expect(own_by_storemate(variant)).to eq(2)
      travel_to(clock("10:41"))
      shop_says(variant, 1, since: clock("10:40"), via: "webhook")
      expect(own_by_storemate(variant)).to eq(0)
    end

    it "starts from what the import counts itself where there was no count" do
      variant = storemate_variant(had: 5, bought: 5)
      shop_says(variant, 4, since: clock("8:10"))
      counted(storemate_has(variant, free: 7, without_units: [ api_without_units(variant.id, **api_ids(variant).except(:purchase_id)) ]), s: clock("8:55"))
      expect(last_count(variant)).to have_attributes(doubts: [ "units_missing" ], before: 4, most: 7, own: 4)
    end

    it "is named also where no purchase names the variant, and every one of them" do
      variant = usual
      travel_to(clock("10:20"))
      stray = { purchase_id: 900, product_id: 900, variant_id: nil, shopify_product_id: api_shop(variant)[:shopify_product_id] }
      counted({ units: [ api_unit(1, **stray) ] }, s: clock("9:55"))
      expect(last_count(variant)).to have_attributes(free: 0, doubts: [ "units_unassigned" ], before: 3, most: 0, own: 0)

      travel_to(clock("11:20"))
      has = storemate_has(variant, free: 1, undecided: 1)
      counted({ units: [ *has[:units], api_unit(1, **stray) ], sales: [ api_sale(product_id: variant.shop_product_id, variant_id: nil) ] }, s: clock("10:55"))
      expect(last_count(variant).doubts).to eq(%w[undecided units_unassigned sales_unassigned])
    end
  end

  it "counts a variant no purchase names as none, less what was sold of it" do
    named, unnamed = storemate_variant, storemate_variant(sku: "made-up-tavi")
    [ named, unnamed ].each { |variant| shop_says(variant, 3, since: clock("7:30")) }
    has = storemate_has(named, free: 3)
    counted({ units: has[:units], sales: [ api_sale(product_id: 77, variant_id: 78, quantity: 2, shopify_variant_id: unnamed.shopify_variant_id) ] }, s: clock("8:55"))
    expect(numbers(unnamed)).to eq([ -2, 0, -2 ])
    expect(compared(unnamed)).to have_attributes(app: 3, storemate: 0, doubts: [])
  end

  it "keeps the row while nothing changes and moves its times, and a new one per change, a bounded number of them" do
    stub_const("StoremateCount::KEPT", 4)
    variant = usual
    first = last_count(variant)
    travel_to(clock("10:20"))
    counted(storemate_has(variant, free: 3), s: clock("9:55"))
    expect(last_count(variant)).to have_attributes(id: first.id, created_at: first.created_at, as_of: clock("9:55"), counted_at: clock("10:20"))

    9.times do |index|
      travel_to(clock("11:20") + index.hours)
      counted(storemate_has(variant, free: 4 + index), s: Time.current - 25.minutes)
    end
    expect(variant.storemate_counts.reload.map(&:own)).to eq([ 9, 10, 11, 12 ])
  end

  it "counts only the variants whose number was read, and only for the kept reading" do
    variant, other = storemate_variant, storemate_variant(sku: "made-up-tavi")
    [ variant, other ].each { |one| shop_says(one, 3, since: clock("7:30")) }
    counted(storemate_has(variant, free: 3), s: clock("8:55"), ids: [ variant.id ])
    expect(StoremateCount.pluck(:shop_variant_id)).to eq([ variant.id ])
    expect(compared(other).waits).to eq(:not_counted_yet)

    StoremateUpload.reading.pass!
    passed = StoremateUpload.readings.sole
    expect(described_class.new(passed, ids: [ variant.id, other.id ]).call).to have_attributes(counted: 0)
    expect(StoremateCount.count).to eq(1)
  end

  # Sold at 9:30, cancelled and put back at 11:00, sold again at 11:10. StoreMate loaded at 11:05 and has the first sale as cancelled.
  it "takes the second sale off, whichever of the shop's webhooks comes first" do
    [ [ [ 3, "11:00" ], [ 2, "11:10" ] ], [ [ 2, "11:10" ], [ 3, "11:00" ] ] ].each_with_index do |order, index|
      variant = storemate_variant(sku: "made-up-#{index}")
      travel_to(clock("9:20"))
      shop_says(variant, 3, since: clock("7:30"))
      travel_to(clock("9:31"))
      shop_says(variant, 2, since: clock("9:30"), via: "webhook")
      travel_to(clock("11:12"))
      order.each { |number, time| shop_says(variant, number, since: clock(time), via: "webhook") }
      travel_to(clock("11:20"))
      shop_says(variant, 2, since: clock("11:10"))
      counted(storemate_has(variant, free: 3), s: nil, stated: clock("11:05"))
      expect(own_by_storemate(variant)).to eq(2)
      # The next load has the sale, and it is taken off once.
      travel_to(clock("12:20"))
      shop_says(variant, 2, since: clock("11:10"))
      counted(storemate_has(variant, free: 2, linked: 1), s: nil, stated: clock("12:00"))
      expect(own_by_storemate(variant)).to eq(2)
      travel_to(clock("8:00"))
      StoremateUpload.readings.each(&:destroy!)
    end
  end

  it "takes off what was sold under another entry of StoreMate's that names the variant, once, and proposes nothing by it" do
    variant = storemate_variant
    shop_says(variant, 3, since: clock("7:30"))
    under = ->(number) { api_sale(quantity: 2, product_id: 90, variant_id: 91, shopify_variant_id: number) }
    has = storemate_has(variant, free: 3, unlinked: 1)
    counted(has.merge(sales: has[:sales] + [ under.(variant.shopify_variant_id) ]), s: clock("8:55"))
    holdings = Stock::Storemate::Holdings.new(StoremateUpload.reading)
    expect(variant.storemate_counts.sole).to have_attributes(free: 0, own: 0, most: 0, doubts: %w[sales_unassigned])
    expect(holdings.for(variant)).to have_attributes(free_now: 2, doubt: :sales_unassigned, proposal: nil)

    # The same sale under the entry the holding takes its sales from is in it already.
    travel 1.hour
    has = storemate_has(variant, free: 3)
    counted(has.merge(sales: [ api_sale(quantity: 2, **api_ids(variant).except(:sku, :shopify_product_id)) ]), s: clock("9:55"))
    expect(variant.storemate_counts.reload.last).to have_attributes(free: 1, own: 1, doubts: [])
  end

  it "shows for the app what the ledger and the shop's number give, whatever they are" do
    variants = [ [ 3, 3, 1 ], [ 0, 2, 0 ], [ 5, 2, 0 ], [ 2, 2, 4 ] ].each_with_index.map do |(bought, had, now), index|
      storemate_variant(had: had, bought: bought, sku: "made-up-#{index}").tap { |variant| shop_says(variant, now, since: clock("8:30")) }
    end
    variants.first.purchases.create!(quantity: 4, purchased_on: Date.new(2026, 12, 20), source: "manual", entered_by: "owner@example.com")
    expect(variants.map { |variant| compared(variant).app }).to eq([ 1, 0, 3, 2 ])
    expect(Stock::Status.rows.sort_by { |row| row.variant.id }.map { |row| [ row.decision.own, 0 ].max }).to eq([ 1, 0, 3, 2 ])
  end
end
