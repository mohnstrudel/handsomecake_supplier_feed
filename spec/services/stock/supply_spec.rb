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

    # Decision 7 of #51's plan (2026-12-13): a listing that could not be
    # read is unknown, never closed and so never 0. Gone comes first: it is
    # made of failed readings, and nothing reads it again.
    it "is unknown, not closed, when it was shown as closed and its last reading failed" do
      failed = listing(availability: "discontinued", last_error: { "class" => "Http::NotFoundError" })
      expect(state(drawing(offer(failed)))).to have_attributes(kind: :unknown, detail: "The last reading of the listing failed.")
    end

    it "is closed when it is gone, although its last readings failed" do
      gone = listing(availability: "discontinued", delisted_at: now - 1.day, last_error: { "class" => "Http::NotFoundError" })
      expect(state(drawing(offer(gone)))).to have_attributes(kind: :closed, detail: "The listing is gone (since 2026-12-09).")
      shown_as_preorder = listing(availability: "preorder", delisted_at: now - 1.day, last_error: { "class" => "Http::NotFoundError" })
      expect(state(drawing(offer(shown_as_preorder)))).to be_closed
    end

    it "is closed whatever the age of its reading" do
      expect(state(drawing(offer(listing(availability: "discontinued", last_scraped_at: now - 30.days))))).to be_closed
      expect(state(drawing(offer(listing(availability: "discontinued", last_scraped_at: now - 30.days, delisted_at: now - 20.days))))).to be_closed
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

  # Decisions 1 and 2 of #51's plan (2026-12-13): an open proposal of a
  # successor listing holds the stock of a closed and of a sold-out listing.
  describe "a successor listing proposed for the product" do
    let(:prepared) { create(:prepared_product) }
    let(:successor) { create(:prepared_product) }

    def propose(status: "open", **attributes) = SuccessorCandidate.create!(prepared_product: prepared, successor: successor, status: status, **attributes)

    it "marks a closed, a gone and a sold-out state, and says so" do
      propose
      closed = state(drawing(offer(listing(availability: "discontinued")), prepared: prepared))
      expect(closed).to have_attributes(kind: :closed, successor_proposed: true)
      expect(closed.detail).to eq("The listing is closed. A successor listing is proposed for the product: the stock stays until that is decided.")
      expect(state(drawing(offer(listing(availability: "discontinued", delisted_at: now - 1.day)), prepared: prepared))).to have_attributes(kind: :closed, successor_proposed: true)
      expect(state(drawing(offer(listing(availability: "out_of_stock")), prepared: prepared))).to have_attributes(kind: :sold_out, successor_proposed: true)
    end

    it "never marks a state that delivers or is not known" do
      propose
      expect(state(drawing(offer(listing(availability: "in_stock")), prepared: prepared))).to have_attributes(kind: :can_deliver, successor_proposed: false)
      failed = listing(availability: "discontinued", last_error: { "class" => "Http::NotFoundError" })
      expect(state(drawing(offer(failed), prepared: prepared))).to have_attributes(kind: :unknown, successor_proposed: false)
    end

    it "marks nothing once the proposal was refused, lapsed or joined" do
      decided = { decided_by: "owner@example.com", decided_at: now }
      [ [ "refused", decided ], [ "lapsed", {} ], [ "joined", decided.merge(carried_by: "person") ] ].each do |status, attributes|
        candidate = propose(status: status, **attributes)
        expect(state(drawing(offer(listing(availability: "discontinued")), prepared: prepared))).to have_attributes(kind: :closed, successor_proposed: false)
        candidate.destroy!
      end
    end

    # #71 (owner, 2026-12-14): a pause of the new listing ends the proposal,
    # and with it the hold; a proposal the step opens again holds again.
    it "marks nothing once the proposal lapsed through a person's pause, and marks again once it is open again" do
      prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{70_000 + prepared.id}", origin: "created", linked_by: "owner@example.com")
      candidate = propose
      variant = drawing(offer(listing(availability: "discontinued")), prepared: prepared)
      expect(state(variant)).to have_attributes(kind: :closed, successor_proposed: true)

      Imports::Decisions.new(successor, by: "owner@example.com").pause

      expect(candidate.reload).to have_attributes(status: "lapsed", lapse_reason: "listing_paused")
      expect(state(variant)).to have_attributes(kind: :closed, successor_proposed: false)

      # As the step "successor" opens it again.
      candidate.update!(status: "open", lapse_reason: nil, lapsed_at: nil)
      expect(state(variant)).to have_attributes(kind: :closed, successor_proposed: true)
    end

    it "marks only the product the successor is proposed for, not the new listing's" do
      propose
      expect(state(drawing(offer(listing(availability: "discontinued")), prepared: successor))).to have_attributes(kind: :closed, successor_proposed: false)
      expect(state(drawing(offer(listing(availability: "discontinued"))))).to have_attributes(successor_proposed: false)
    end

    # #68 (owner, 2026-12-13: "if a photo matches, it is the same figure"):
    # a proposal for a listing that was no pre-order holds the stock only
    # where the step stored an identical or a similar pair of photos.
    describe "for a listing that was no pre-order" do
      def replaced(known_as, identical: [], similar: [])
        propose(
          basis: { "former_listing" => { "id" => 1, "known_as" => known_as, "pre_order" => nil } },
          evidence: { "identical" => identical, "similar" => similar, "title" => { "version" => "1", "carries" => true, "left" => { "old" => [], "new" => [] } } }
        )
      end

      it "marks nothing without a pair of photos, also where the title carries, and says so" do
        %w[gone discontinued].each do |known_as|
          candidate = replaced(known_as)
          closed = state(drawing(offer(listing(availability: "discontinued", delisted_at: now - 1.day)), prepared: prepared))

          expect(closed).to have_attributes(kind: :closed, successor_proposed: false)
          expect(closed.detail).to eq("The listing is gone (since #{(now - 1.day).to_date.iso8601}). A successor listing is proposed, but no photo of the two agrees: the stock follows the rule.")
          expect(state(drawing(offer(listing(availability: "out_of_stock")), prepared: prepared))).to have_attributes(kind: :sold_out, successor_proposed: false)
          candidate.destroy!
        end
      end

      it "marks with one identical pair, or one similar pair" do
        [ { identical: [ [ 1, 2 ] ] }, { similar: [ [ 1, 2, 3 ] ] } ].each do |pairs|
          candidate = replaced("gone", **pairs)
          expect(state(drawing(offer(listing(availability: "discontinued")), prepared: prepared))).to have_attributes(kind: :closed, successor_proposed: true)
          candidate.destroy!
        end
        candidate = replaced("discontinued", identical: [ [ 1, 2 ] ])
        expect(state(drawing(offer(listing(availability: "discontinued")), prepared: prepared))).to have_attributes(successor_proposed: true)
        candidate.destroy!
      end

      it "marks a pre-order's without a pair of variants only with a photo or the same title, and says so" do
        title = ->(carries) { { "title" => { "carries" => carries, "left" => { "old" => [], "new" => [] } } } }
        { title.call(false) => false, title.call(true) => true, { "similar" => [ [ 1, 2, 3 ] ] } => true }.each do |evidence, holds|
          candidate = propose(basis: { "former_listing" => { "known_as" => "pre_order" }, "pairs" => [] }, evidence: evidence)
          closed = state(drawing(offer(listing(availability: "discontinued")), prepared: prepared))
          expect(closed).to have_attributes(kind: :closed, successor_proposed: holds), evidence.inspect
          expect(closed.detail.include?("neither the title nor a photo of the two agrees")).to be(!holds)
          candidate.destroy!
        end
      end

      it "marks a row without how the listing is known, and without photos, as a pre-order's" do
        propose(basis: {}, evidence: {})
        expect(state(drawing(offer(listing(availability: "discontinued")), prepared: prepared))).to have_attributes(kind: :closed, successor_proposed: true)
      end

      it "marks where one of two open rows holds" do
        replaced("gone")
        SuccessorCandidate.create!(prepared_product: prepared, successor: create(:prepared_product), status: "open",
                                   basis: { "former_listing" => { "known_as" => "gone" } }, evidence: { "similar" => [ [ 1, 2, 3 ] ] })

        closed = state(drawing(offer(listing(availability: "discontinued")), prepared: prepared))
        expect(closed).to have_attributes(successor_proposed: true)
        expect(closed.detail).not_to include("no photo of the two agrees")
      end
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
