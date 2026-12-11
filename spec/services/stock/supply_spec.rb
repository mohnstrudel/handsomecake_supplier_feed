require "rails_helper"

# What the supplier says about a prepared variant, from the listings behind it.
RSpec.describe Stock::Supply do
  let(:now) { Time.utc(2026, 12, 10, 12) }

  def listing(**attributes) = create(:product, :published, last_scraped_at: now - 1.hour, **attributes)
  def offer(product, **attributes) = create(:product_variant, product: product, **attributes)

  def drawing(*supplier_variants, prepared: create(:prepared_product), status: "active")
    variant = create(:prepared_variant, prepared_product: prepared, status: status)
    supplier_variants.each_with_index { |source, index| variant.sources.create!(product_variant: source, role: index.zero? ? "base" : "addon") }
    variant
  end

  def state(variant) = described_class.new(now: now, max_age: 72.hours).of(variant)
  def kind_and_quantity(variant) = state(variant).then { |found| [ found.kind, found.quantity ] }

  describe "one listing" do
    it "delivers while it takes pre-orders or has the statue in stock, with the units it states" do
      expect(kind_and_quantity(drawing(offer(listing(availability: "preorder"))))).to eq([ :can_deliver, nil ])
      expect(kind_and_quantity(drawing(offer(listing(availability: "in_stock", stock_quantity: 1))))).to eq([ :can_deliver, 1 ])
      expect(kind_and_quantity(drawing(offer(listing(availability: "in_stock"), stock_quantity: 3)))).to eq([ :can_deliver, 3 ])
    end

    it "is sold out when the listing or the variant is out of stock, or the supplier states 0" do
      expect(state(drawing(offer(listing(availability: "out_of_stock"))))).to be_sold_out
      expect(state(drawing(offer(listing(availability: "preorder"), availability: "out_of_stock")))).to be_sold_out
      expect(state(drawing(offer(listing(availability: "in_stock"), stock_quantity: 0)))).to be_sold_out
    end

    it "is closed, not sold out, when the listing closed or is gone" do
      expect(state(drawing(offer(listing(availability: "discontinued"))))).to be_closed
      gone = listing(availability: "discontinued", delisted_at: now - 1.day)
      expect(state(drawing(offer(gone)))).to have_attributes(kind: :closed, detail: "The listing is gone (since 2026-12-09).")
    end

    it "is sold out once a person said so about the closed listing" do
      prepared = create(:prepared_product, listing_sold_out_at: now - 1.hour, listing_sold_out_by: "owner@example.com")
      found = state(drawing(offer(listing(availability: "discontinued")), prepared: prepared))

      expect(found).to be_sold_out
      expect(found.detail).to include("owner@example.com said on 2026-12-10 that it is sold out")
    end

    it "takes a person's word for the closing it was said about, not for a later one" do
      prepared = create(:prepared_product, listing_sold_out_at: now - 2.days, listing_sold_out_by: "owner@example.com")
      product = listing(availability: "discontinued")
      variant = drawing(offer(product), prepared: prepared)
      reopened = ->(at, type = "availability_change") { ProductChange.create!(product: product, change_type: type, field_name: "availability", detected_at: at) }

      reopened.call(now - 3.days)
      expect(state(variant)).to be_sold_out
      expect(described_class.word_spent?(prepared)).to be(false)

      # It took pre-orders again after the word, and closed once more.
      reopened.call(now - 1.day)
      expect(state(variant)).to be_closed
      expect(described_class.word_spent?(prepared)).to be(true)

      relisted = create(:prepared_product, listing_sold_out_at: now - 2.days, listing_sold_out_by: "owner@example.com")
      gone = listing(availability: "discontinued", delisted_at: now - 1.hour)
      ProductChange.create!(product: gone, change_type: "relisted", field_name: "delisted_at", detected_at: now - 1.day)
      expect(state(drawing(offer(gone), prepared: relisted))).to be_closed
    end

    it "is not sold out by a person's word while the listing delivers again" do
      prepared = create(:prepared_product, listing_sold_out_at: now - 1.hour, listing_sold_out_by: "owner@example.com")
      expect(state(drawing(offer(listing(availability: "in_stock")), prepared: prepared))).to be_can_deliver
    end

    it "is unknown when its last reading failed, it was never read or not lately, or it says nothing usable" do
      expect(state(drawing(offer(listing(last_error: { "class" => "Http::StatusError" }))))).to be_unknown
      expect(state(drawing(offer(listing(last_scraped_at: nil))))).to be_unknown
      expect(state(drawing(offer(listing(last_scraped_at: now - 73.hours))))).to be_unknown
      expect(state(drawing(offer(listing(last_scraped_at: now - 71.hours))))).to be_can_deliver
      expect(state(drawing(offer(listing(availability: "unknown"))))).to be_unknown
    end

    it "is unknown for a variant without a listing" do
      expect(state(create(:prepared_variant))).to have_attributes(kind: :unknown, detail: "No listing of the supplier is behind the variant.")
    end

    it "names when it was read" do
      expect(state(drawing(offer(listing))).read_at).to eq(now - 1.hour)
    end
  end

  describe "several listings behind one variant (a base and add-ons)" do
    it "delivers only when every one of them does, and as many as the fewest stated" do
      base = offer(listing(availability: "in_stock", stock_quantity: 3))
      addon = offer(listing(availability: "in_stock", stock_quantity: 1))
      expect(kind_and_quantity(drawing(base, addon))).to eq([ :can_deliver, 1 ])
    end

    it "takes sold out over closed, closed over unknown, unknown over delivering" do
      delivering = -> { offer(listing) }
      expect(state(drawing(delivering.call, offer(listing(availability: "out_of_stock")), offer(listing(availability: "discontinued"))))).to be_sold_out
      expect(state(drawing(delivering.call, offer(listing(availability: "discontinued")), offer(listing(last_scraped_at: nil))))).to be_closed
      expect(state(drawing(delivering.call, offer(listing(last_scraped_at: nil))))).to be_unknown
    end

    it "is read as long ago as its oldest listing" do
      expect(state(drawing(offer(listing(last_scraped_at: now - 2.hours)), offer(listing(last_scraped_at: now - 5.hours)))).read_at).to eq(now - 5.hours)
    end
  end

  # What a run that would create the product reads again before it decides
  # the starting stock (Shopify::ListingReading): the listings that leave a
  # variant unknown only by the age of their reading.
  describe "the listings a reading would decide" do
    let(:old) { now - 73.hours }

    it "are those read longer ago than the maximum age, and only those" do
      stale = listing(last_scraped_at: old)
      expect(state(drawing(offer(stale)))).to have_attributes(kind: :unknown, listings: [ stale.id ], stale: [ stale.id ])

      failed = listing(last_scraped_at: old, last_error: { "class" => "Http::StatusError" })
      never = listing(last_scraped_at: nil)
      unusable = listing(availability: "unknown")
      [ failed, never, unusable ].each do |product|
        expect(state(drawing(offer(product)))).to have_attributes(kind: :unknown, listings: [ product.id ], stale: [])
      end
    end

    it "are not those of a listing that is closed, sold out or delivers, however old" do
      closed = listing(availability: "discontinued", last_scraped_at: old)
      expect(state(drawing(offer(closed)))).to have_attributes(kind: :closed, listings: [ closed.id ], stale: [])
      expect(state(drawing(offer(listing)))).to have_attributes(kind: :can_deliver, stale: [])
    end

    it "decide a variant of several listings only where nothing else leaves it unknown" do
      first = listing(last_scraped_at: old)
      second = listing(last_scraped_at: old)
      expect(state(drawing(offer(first), offer(second), offer(listing)))).to have_attributes(kind: :unknown, stale: contain_exactly(first.id, second.id))

      expect(state(drawing(offer(listing(last_scraped_at: old)), offer(listing(last_error: { "class" => "Http::StatusError" }))))).to have_attributes(kind: :unknown, stale: [])
      expect(state(drawing(offer(listing(last_scraped_at: old)), offer(listing(availability: "out_of_stock"))))).to have_attributes(kind: :sold_out, stale: [])
      expect(state(drawing(offer(listing(last_scraped_at: old)), offer(listing(availability: "discontinued"))))).to have_attributes(kind: :closed, stale: [])
    end
  end

  describe "units that several variants draw from" do
    it "are shared out, rounded down, so that together they are never more than the supplier states" do
      one_left = offer(listing(availability: "in_stock"), stock_quantity: 1)
      first = drawing(one_left)
      second = drawing(one_left)
      found = described_class.new(now: now, max_age: 72.hours).for([ first, second ])

      expect(found.values.map { |entry| [ entry.kind, entry.quantity ] }).to eq([ [ :can_deliver, 0 ], [ :can_deliver, 0 ] ])
      expect(found[first.id].detail).to include("states 1 for 2 variants")
    end

    it "count active variants only" do
      three = offer(listing(availability: "in_stock"), stock_quantity: 3)
      variant = drawing(three)
      drawing(three)
      drawing(three, status: "withdrawn")

      expect(state(variant).quantity).to eq(1)
    end

    it "are the listing's as a whole where the supplier states no number per variant" do
      product = listing(availability: "in_stock", stock_quantity: 2)
      first = drawing(offer(product))
      drawing(offer(product))

      expect(state(first).quantity).to eq(1)
    end
  end
end
