require "rails_helper"

# The distance of side products (#121): whether the scheduled run may create
# a side product now, read from the database alone. Every time here is told
# from a fixed "now": nothing depends on the hour the spec runs at.
RSpec.describe Imports::Automation::Spacing do
  let(:now) { Time.utc(2026, 12, 15, 12) }
  let(:directory) { Franchises::Directory.new }
  let!(:main) { create(:franchise, name: "Main Saga").tap { |franchise| directory.set_standing(franchise, "main", by: "anna@example.com") } }
  let!(:side) { create(:franchise, name: "Side Story").tap { |franchise| directory.set_standing(franchise, "side", by: "anna@example.com") } }
  let(:run) { ImportRun.create!(stage: "drafts", status: "done", trigger: "cli", started_at: now - 2.days, finished_at: now - 2.days, batch_limit: 1) }

  def gate = described_class.new(now: now).gate
  def state = gate.then { |found| [ found.open?, found.last_side_at, found.mains_since ] }

  # A product the import created so long ago, by the scheduled run or a person.
  def created(franchise, ago, by: Imports::Automation::BY, origin: "created", **attributes)
    prepared = create(:prepared_product, franchise: franchise, **attributes)
    ShopProduct.create!(prepared_product: prepared, shopify_product_id: "gid://shopify/Product/#{9000 + prepared.id}", origin: origin, linked_by: by,
                        basis: (origin == "existing" ? "manual" : nil), created_at: now - ago, updated_at: now - ago)
  end

  # An attempt of the scheduled run so long ago, with its outcome.
  def attempted(franchise, ago, status:)
    prepared = create(:prepared_product, franchise: franchise)
    preview = prepared.shop_pushes.create!(dry_run: true, status: "planned", started_by: Imports::Automation::BY, finished_at: now - ago)
    ScheduledDraft.create!(prepared_product: prepared, import_run: run, preview: preview, shop_domain: "test-shop.myshopify.com", started_at: now - ago,
                           status: status, finished_at: (now - ago if status))
    prepared
  end

  it "has the owner's numbers: 3 main products between, one side product a day, 14 days" do
    expect([ described_class::MAINS_BETWEEN, described_class::SIDE_EVERY, described_class::WAIT_LIMIT ]).to eq([ 3, 24.hours, 14.days ])
  end

  it "is open while nothing was created" do
    expect(gate).to have_attributes(in_force?: true, open?: true, last_side_at: nil, mains_since: 0)
  end

  it "does not hold until a person sorted a franchise as main, whatever went out" do
    Franchise.update_all(standing: "side")
    created(side, 5.minutes)
    created(nil, 1.minute, standing: "main")

    expect(gate).to have_attributes(in_force?: false, open?: true)
  end

  it "closes after a side product, stays closed with two main products after it, and opens with the third" do
    created(side, 5.hours)
    expect(state).to eq([ false, now - 5.hours, 0 ])
    expect(gate).to have_attributes(mains_missing: 3, open_at: now + 19.hours, ahead?: false)

    created(main, 4.hours)
    created(main, 3.hours)
    expect(state).to eq([ false, now - 5.hours, 2 ])
    expect(gate.mains_missing).to eq(1)

    created(main, 2.hours)
    expect(state).to eq([ true, now - 5.hours, 3 ])
  end

  it "counts only the main products created after the last side one, by the time of creation and then by ID" do
    created(main, 9.hours)
    created(main, 8.hours)
    created(main, 7.hours)
    created(side, 6.hours)
    expect(state).to eq([ false, now - 6.hours, 0 ])

    # The time of creation decides, not the ID: a row written later for a product created earlier.
    later_row = created(side, 5.hours)
    expect(later_row.id).to be > ShopProduct.where(prepared_product: PreparedProduct.where(franchise: main)).maximum(:id)
    expect(state).to eq([ false, now - 5.hours, 0 ])
    created(main, 4.hours)
    created(side, 4.hours + 30.minutes)
    expect(state).to eq([ false, now - 4.hours - 30.minutes, 1 ])

    # Created in the same moment as a later side product: the one with the lower ID was before it.
    before = created(main, 2.hours)
    last = created(side, 2.hours)
    after = created(main, 2.hours)
    expect([ before.id, last.id, after.id ]).to eq([ before.id, last.id, after.id ].sort)
    expect(state).to eq([ false, now - 2.hours, 1 ])
  end

  it "opens a day after the last side product: closed at 23 hours 59 minutes, open at 24 hours" do
    row = created(side, 23.hours + 59.minutes)
    expect(gate.open?).to be(false)

    row.update_columns(created_at: now - 24.hours)
    expect(gate).to have_attributes(open?: true, last_side_at: nil)
  end

  it "counts 24 hours, not a calendar day: a side product before midnight still closes the gate after it" do
    zone = ActiveSupport::TimeZone["Europe/Berlin"]
    after_midnight = zone.local(2026, 12, 16, 0, 30)
    created(side, now - zone.local(2026, 12, 15, 23, 30))

    expect(described_class.new(now: after_midnight).gate.open?).to be(false)
    expect(described_class.new(now: zone.local(2026, 12, 16, 23, 30)).gate.open?).to be(true)
  end

  it "counts what a person pushed like what the scheduled run created" do
    created(side, 3.hours, by: "owner@example.com")
    expect(gate.open?).to be(false)

    3.times { |index| created(main, (2.hours - index.minutes), by: "owner@example.com") }
    expect(state).to eq([ true, now - 3.hours, 3 ])
  end

  it "does not count a product the shop had before: neither as the last side one nor as a main one" do
    created(side, 1.hour, origin: "existing", by: "owner@example.com")
    expect(gate).to have_attributes(open?: true, last_side_at: nil)

    created(side, 3.hours)
    3.times { |index| created(main, (2.hours - index.minutes), origin: "existing", by: "owner@example.com") }
    expect(state).to eq([ false, now - 3.hours, 0 ])
  end

  it "reads main or side now: the product's own word, and a franchise a person sorts anew" do
    created(main, 3.hours, standing: "side")
    3.times { |index| created(side, (2.hours - index.minutes), standing: "main") }
    expect(state).to eq([ true, now - 3.hours, 3 ])

    Franchise.where(id: side.id).update_all(standing: "main")
    PreparedProduct.update_all(standing: nil)
    expect(gate).to have_attributes(open?: true, last_side_at: nil)

    # The franchise of the first product is side now; the three after it are of a franchise that is main now.
    directory.set_standing(main, "side", by: "ben@example.com")
    expect(state).to eq([ true, now - 3.hours, 3 ])
    # Every franchise side again: nothing is main, so there is nothing to keep a distance to.
    Franchise.where(id: side.id).update_all(standing: "side")
    expect(gate).to have_attributes(in_force?: false, open?: true)
  end

  it "counts a franchise nobody sorted, and a product without a franchise, as side" do
    created(create(:franchise, name: "New Arrival"), 2.hours)
    expect(state).to eq([ false, now - 2.hours, 0 ])

    created(nil, 1.hour)
    expect(state).to eq([ false, now - 1.hour, 0 ])
  end

  # In doubt, more distance.
  describe "an attempt of the scheduled run without a known outcome" do
    it "counts as the last side product where it was a side product: failed, unknown or still open" do
      [ "failed", "unknown", nil ].each_with_index do |status, index|
        attempted(side, (5 - index).hours, status: status)
        expect(state).to eq([ false, now - (5 - index).hours, 0 ]), status.inspect
      end
    end

    it "does not count where nothing was sent, or once a day is over" do
      attempted(side, 2.hours, status: "blocked")
      attempted(side, 24.hours, status: "unknown")

      expect(gate).to have_attributes(open?: true, last_side_at: nil)
    end

    it "does not count as a main product, whatever its outcome" do
      created(side, 6.hours)
      [ "failed", "unknown", nil, "blocked" ].each_with_index { |status, index| attempted(main, (5 - index).hours, status: status) }

      expect(state).to eq([ false, now - 6.hours, 0 ])
    end

    it "counts the main products created after it, from its time" do
      attempted(side, 5.hours, status: "failed")
      created(main, 6.hours)
      created(main, 4.hours)
      created(main, 3.hours)

      expect(state).to eq([ false, now - 5.hours, 2 ])
      expect(gate).to have_attributes(attempt?: true, last_side: :attempt, mains_created: 2, mains_ahead: 0)
    end

    it "goes on counting once a person found the draft in the shop and linked it: the product is in the shop since the attempt" do
      doubt = attempted(side, 5.hours, status: "failed")
      ShopProduct.create!(prepared_product: doubt, shopify_product_id: "gid://shopify/Product/1", origin: "existing", basis: "manual", linked_by: "owner@example.com",
                          created_at: now - 1.hour)

      expect(state).to eq([ false, now - 5.hours, 0 ])
    end

    it "counts once where the import linked the product as created: that row is the product's" do
      doubt = attempted(side, 5.hours, status: "failed")
      ShopProduct.create!(prepared_product: doubt, shopify_product_id: "gid://shopify/Product/2", origin: "created", linked_by: "owner@example.com", created_at: now - 2.hours)

      expect(state).to eq([ false, now - 2.hours, 0 ])
      expect(gate).to have_attributes(attempt?: false, last_side: :created)
    end

    it "is the last side product where it came after the last side product created" do
      created(side, 6.hours)
      3.times { |index| created(main, (5.hours - index.minutes)) }
      expect(gate.open?).to be(true)

      attempted(side, 1.hour, status: "unknown")
      expect(state).to eq([ false, now - 1.hour, 0 ])
    end
  end

  describe "a walk over the candidates" do
    let(:reading) { ->(value) { Imports::Standing::Reading.new(value: value, basis: "franchise") } }

    it "lets one side product through and holds the next, until three main products passed" do
      walk = gate
      expect(walk.open?).to be(true)

      walk.pass(reading.call("side"))
      expect(walk).to have_attributes(open?: false, ahead?: true, last_side_at: now, mains_since: 0)
      2.times { walk.pass(reading.call("main")) }
      expect(walk.open?).to be(false)
      walk.pass(reading.call("main"))
      expect(walk.open?).to be(true)
    end

    it "starts counting anew at each side product: three main products before it do not open the gate after it" do
      created(side, 5.hours)
      created(main, 4.hours)
      walk = gate
      2.times { walk.pass(reading.call("main")) }
      expect(walk).to have_attributes(open?: true, mains_created: 1, mains_ahead: 2)

      walk.pass(reading.call("side"))

      expect(walk).to have_attributes(open?: false, mains_since: 0, mains_created: 0, mains_ahead: 0)
    end

    it "keeps apart what was created and what stands in line" do
      created(side, 2.hours)
      created(main, 1.hour)
      walk = gate
      expect(walk).to have_attributes(last_side: :created, ahead?: false, attempt?: false, mains_created: 1, mains_ahead: 0, mains_missing: 2)

      walk.pass(reading.call("main"))

      expect(walk).to have_attributes(last_side: :created, last_side_at: now - 2.hours, mains_created: 1, mains_ahead: 1, mains_since: 2, mains_missing: 1)
    end

    it "counts the main products it lets through towards a side product that was created" do
      created(side, 2.hours)
      created(main, 1.hour)
      walk = gate

      2.times { walk.pass(reading.call("main")) }
      expect(walk).to have_attributes(open?: true, ahead?: false, mains_since: 3)
    end

    it "changes nothing while the rule does not hold" do
      Franchise.update_all(standing: "side")
      walk = gate

      3.times { walk.pass(reading.call("side")) }
      expect(walk).to have_attributes(open?: true, ahead?: false, last_side_at: nil)
    end
  end

  it "reads the database and writes nothing" do
    created(side, 2.hours)
    attempted(side, 1.hour, status: "unknown")
    before = [ ShopProduct, ScheduledDraft, PreparedProduct, Franchise, DraftWait ].map { |model| model.order(:id).map(&:attributes) }

    gate

    expect([ ShopProduct, ScheduledDraft, PreparedProduct, Franchise, DraftWait ].map { |model| model.order(:id).map(&:attributes) }).to eq(before)
    expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
  end
end
