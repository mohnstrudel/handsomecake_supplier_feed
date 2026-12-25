require "rails_helper"

# Which listings a scheduled run takes: new ones from the start date on,
# prepared ones whose steps are due again, at most the limit.
RSpec.describe Imports::Automation::Selection do
  let(:supplier) { create(:fnc_supplier) }
  let(:since) { Date.new(2026, 12, 10) }
  # The start of that day in the business time zone (Europe/Berlin): 23:00 UTC the day before.
  let(:midnight) { Time.utc(2026, 12, 9, 23) }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  def listing(number, **attributes)
    supplier_listing(
      supplier: supplier, original_title: "Elden Ring Statue #{number}", franchise: "Elden Ring", studio: "Studio #{number}",
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", **attributes
    )
  end

  def select(since: self.since, limit: 10, ai_blocker: nil) = described_class.new(since: since, limit: limit, ai_blocker: ai_blocker).call

  # Prepared completely, with the model stand-in.
  def ready(number, **attributes) = prepare(listing(number, **attributes)).prepared.tap { |prepared| expect(prepared.state).to eq("ready") }
  def step(prepared, name) = prepared.steps.find_by!(name: name)

  describe "new listings" do
    it "are those the feed first saw on or after the start date, newest first, that are extracted, listed and not taken in" do
      at_midnight = listing(1, first_seen_at: midnight)
      listing(2, first_seen_at: midnight - 1.second)
      later_second = listing(3, first_seen_at: midnight + 2.hours, discovery_position: 1)
      later_first = listing(4, first_seen_at: midnight + 2.hours, discovery_position: 0)
      listing(5, first_seen_at: midnight + 1.hour, delisted_at: Time.current)
      create(:product, supplier: supplier, first_seen_at: midnight + 1.hour)
      ready(6, first_seen_at: midnight + 3.hours)

      batch = select

      expect(batch.listings).to eq([ later_first, later_second, at_midnight ])
      expect(batch).to have_attributes(listings_waiting: 0, prepared: [], prepared_waiting: 0, left_to_person: 0, since: since)
    end

    # #114: one a person imported, or an older one the synchronisation met late, is a person's to prepare.
    it "are not those that were old at first sight; one without a date, or of exactly seven days, is new" do
      seen = midnight + 1.hour
      listing(1, first_seen_at: seen, first_picture_at: seen - 7.days - 1.second)
      week = listing(2, first_seen_at: seen, first_picture_at: seen - 7.days)
      undated = listing(3, first_seen_at: seen)

      expect(select.listings).to contain_exactly(week, undated)
      expect(described_class.new(since: since).new_listings.count).to eq(2)
    end

    it "are none without a start date: what is due is still taken up" do
      listing(1, first_seen_at: 1.minute.ago)
      taken_in = Imports::Intake.call(listing(2))

      batch = select(since: nil)

      expect(batch).to have_attributes(listings: [], listings_waiting: 0, prepared: [ taken_in ], since: nil)
    end
  end

  describe "prepared products" do
    it "are taken up when a run would do something for them, as the pipeline says, and only then" do
      untouched = ready(1)
      interrupted = ready(2).tap { |prepared| step(prepared, "copy").update!(status: "running") }
      changed = ready(3).tap { |prepared| prepared.supplier_product.update!(studio: "Another Studio") }
      repriced = ready(4).tap { |prepared| prepared.supplier_product.variants.sole.update!(full_price: BigDecimal("629.00")) }
      failing = ready(5).tap { |prepared| step(prepared, "translation").update!(status: "failed", attempts: 1) }
      given_up = ready(6).tap { |prepared| step(prepared, "analysis").update!(status: "failed", attempts: FeedSettings.import_step_max_attempts) }
      without_rate = ready(7).tap { |prepared| step(prepared, "pricing").update!(status: "blocked", blocked_reason: "no_exchange_rate") }
      delisted = ready(8).tap { |prepared| prepared.supplier_product.update!(delisted_at: Time.current) }
      waiting_for_model = prepare(listing(9), model: false).prepared
      own_budget = ready(10).tap { |prepared| step(prepared, "copy").update!(status: "blocked", blocked_reason: Imports::Pipeline::PRODUCT_BUDGET) }
      paused = ready(11).tap { |prepared| prepared.update!(hold: "paused") && step(prepared, "copy").update!(status: "running") }
      queued = ready(12).tap { |prepared| prepared.update!(run_requested_at: 1.minute.ago) && step(prepared, "copy").update!(status: "running") }

      with_model = select(since: nil, limit: 20)
      without_model = select(since: nil, limit: 20, ai_blocker: "ai_disabled")

      due = [ interrupted, changed, repriced, failing, without_rate, delisted ]
      expect(with_model.prepared).to match_array(due + [ waiting_for_model ])
      expect(without_model.prepared).to match_array(due)
      expect([ with_model.left_to_person, without_model.left_to_person ]).to eq([ 1, 1 ])
      [ untouched, given_up, own_budget, paused, queued ].each { |prepared| expect(with_model.prepared).not_to include(prepared) }
      expect(ImportStep.where(status: "running").count).to eq(3)
    end

    # The deploy of #98: a record of the analysis in the shape of version 2 holds, and only a product not in the shop
    # that waits for a person because of a concern is asked again.
    it "are taken up after the deploy of #98 only where an open concern of the analysis keeps them back" do
      concerns = openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge("concerns" => [ "The photos do not clarify which variant is shown." ])))
      ready = ready(1, description: "EX: extra ship parts")
      stub_openai_pipeline("product_analysis" => concerns)
      waiting, accepted, in_shop, excluded = [ 2, 3, 4, 5 ].map { |number| prepare(listing(number, description: "EX: extra ship parts")).prepared }
      in_shop.create_shop_product!(shopify_product_id: "gid://shopify/Product/7101", origin: "created", linked_by: "owner@example.com")
      prepare(in_shop.reload)
      Imports::Decisions.new(accepted, by: "owner@example.com").finish_review
      excluded.update_columns(state: "excluded")
      [ ready, waiting, accepted, in_shop, excluded ].each do |prepared|
        product = prepared.supplier_product
        before = { "listing" => Ai::Prompts::ProductAnalysis.listing_v2(product), "images" => Ai::Photos.chosen(prepared.images.reload).map(&:sha256) }
        step(prepared, "analysis").update_columns(input_fingerprint: Imports::Fingerprint.digest(before))
      end

      expect(select(since: nil, limit: 20).prepared).to eq([ waiting ])
    end

    it "are taken up least recently worked on first" do
      first, second, third = [ 1, 2, 3 ].map { |number| Imports::Intake.call(listing(number)) }
      prepare(first, model: false)
      prepare(second, model: false)
      first.steps.update_all(updated_at: 2.hours.ago)
      second.steps.update_all(updated_at: 3.hours.ago)

      expect(select(since: nil).prepared).to eq([ third, second, first ])
    end
  end

  describe "the limit" do
    def new_listings(count) = Array.new(count) { |index| listing(100 + index, first_seen_at: midnight + index.hours) }
    def due_products(count) = Array.new(count) { |index| Imports::Intake.call(listing(200 + index)) }

    it "is shared while both kinds wait: each gets at least half, the newest listings and the longest waiting products" do
      fresh = new_listings(3)
      due = due_products(3)

      batch = select(limit: 4)

      expect(batch.listings).to eq(fresh.last(2).reverse)
      expect(batch.prepared).to eq(due.first(2))
      expect(batch).to have_attributes(listings_waiting: 1, prepared_waiting: 1)
    end

    it "goes to the other kind where one kind has less" do
      fresh = new_listings(1)
      due = due_products(5)

      expect(select(limit: 4)).to have_attributes(listings: fresh, prepared: due.first(3), listings_waiting: 0, prepared_waiting: 2)
      expect(select(limit: 1)).to have_attributes(listings: fresh, prepared: [], listings_waiting: 0, prepared_waiting: 5)
    end

    it "takes only new listings when nothing else waits" do
      fresh = new_listings(5)

      expect(select(limit: 4)).to have_attributes(listings: fresh.last(4).reverse, prepared: [], listings_waiting: 1, prepared_waiting: 0)
    end
  end

  # The walk loads a slice of the products at a time and lets it go (#151).
  describe "more products than one slice" do
    def answer(batch) = [ batch.prepared.map(&:id), batch.prepared_waiting, batch.left_to_person ]

    # What happens to other products while the first one is asked about.
    def during_the_walk
      happened = false
      allow(Imports::Pipeline).to receive(:new).and_wrap_original do |original, *arguments, **options|
        yield unless happened
        happened = true
        original.call(*arguments, **options)
      end
    end

    it "are taken as in one: the same products in the same order, and the same counts" do
      touched = [ 3, 7, 5, 1, 6, 2, 4 ].map.with_index { |number, index| ready(number).tap { |prepared| prepared.steps.update_all(updated_at: (20 - index).hours.ago) } }
      due = touched.values_at(0, 2, 3, 5, 6)
      due.each { |prepared| prepared.steps.where(name: "copy").update_all(status: "running") }
      touched[5].update_columns(run_requested_at: 1.minute.ago)
      never = Imports::Intake.call(listing(8))
      whole = answer(select(since: nil, limit: 3))

      expect(whole).to eq([ [ never.id, touched[0].id, touched[2].id ], 2, 1 ])
      [ 1, 2, 3 ].each do |size|
        stub_const("#{described_class}::SLICE", size)
        expect(answer(select(since: nil, limit: 3))).to eq(whole)
      end
    end

    it "are read as they are when their slice is loaded: one that is gone is left out, one a person queued is theirs" do
      stub_const("#{described_class}::SLICE", 1)
      first, gone, queued, last = Array.new(4) { |index| Imports::Intake.call(listing(index)) }
      during_the_walk do
        gone.destroy!
        queued.update_columns(run_requested_at: Time.current)
      end

      expect(answer(select(since: nil))).to eq([ [ first.id, last.id ], 0, 1 ])
    end

    it "costs no statement per product and step, however many there are" do
      ready(1)
      select(since: nil)
      one = statements { select(since: nil) }
      [ 2, 3, 4 ].each { |number| ready(number) }

      expect(statements { select(since: nil) }.size).to eq(one.size)
    end
  end

  it "changes nothing" do
    listing(1, first_seen_at: midnight + 1.hour)
    prepared = ready(2).tap { |ready| step(ready, "copy").update!(status: "running") }
    before = [ Product.order(:id).map(&:attributes), PreparedProduct.order(:id).map(&:attributes), ImportStep.order(:id).map(&:attributes) ]
    asked_before = openai_requests.size

    expect(select.prepared).to eq([ prepared ])
    expect([ Product.order(:id).map(&:attributes), PreparedProduct.order(:id).map(&:attributes), ImportStep.order(:id).map(&:attributes) ]).to eq(before)
    expect(openai_requests.size).to eq(asked_before)
    expect(a_request(:any, /cdn\.example\.com|fanaticanimestore|myshopify/)).not_to have_been_made
  end
end
