require "rails_helper"

# The portion of an hour in which the synchronisation reads the pages a
# person asked for on "Take in for the stock" (#51): after its own work, in
# its lock, for a bounded time, never past a refusal, and only listings
# whose picture shows that they are old. Against the recorded pages.
RSpec.describe Synchronization::StockListings do
  let(:supplier) { create(:fnc_supplier) }
  let(:started) { Time.utc(2026, 12, 24, 10, 5) }

  around { |example| travel_to(started) { with_env(TakeInHelpers::SHOP_ENV) { example.run } } }

  def pages = a_request(:get, %r{\A#{FncHelpers::FNC_BASE}/(?!robots)})
  def page_of(name) = a_request(:get, fnc_url(name))
  it "asks the supplier nothing where nobody asked for a listing" do
    older_products("messmer", supplier: supplier)
    expect(read_portion(supplier)).to be_nil
    expect(a_request(:any, /fanaticanimestore/)).not_to have_been_made
  end

  it "makes the listing from its card, dated by its picture and last seen when the card was, and reads its page in a run of its own" do
    older_products("messmer", supplier: supplier)
    ask_for(supplier, "messmer")
    stub_fnc_product("messmer")
    expect(Product.count).to eq(0)

    expect(read_portion(supplier)).to have_attributes(outcome: :read, read: 1, failed: 0, refused: 0, left: 0)
    listing = Product.sole
    expect(listing).to have_attributes(external_id: fnc_id("messmer"), published?: true, first_seen_at: started, last_seen_at: CatalogCard.sole.last_seen_at, old_at_first_sight?: true)
    expect(listing.published_at).to eq(listing.first_picture_at)
    expect(SyncRun.last).to have_attributes(mode: "refresh", trigger: "stock_take_in", status: "succeeded")
    expect(ask_of("messmer")).to have_attributes(state: "read", finished_at: started)
  end

  it "reads what sells now first, and leaves what the portion has no time for in the queue" do
    older_products("messmer", "ruri", supplier: supplier)
    ask_for(supplier, "messmer", "ruri")
    ask_of("ruri").update!(units: 9)
    ask_of("messmer").update!(units: 0)
    stub_const("#{described_class}::MOST", 1)
    stub_fnc_product("ruri")

    expect(read_portion(supplier)).to have_attributes(read: 1, left: 1)
    expect(page_of("messmer")).not_to have_been_made
    expect(ask_of("messmer")).to be_asked
  end

  it "takes ten minutes at most, ends at minute 25 whenever it starts, and reads nothing from then on" do
    older_products("messmer", supplier: supplier)
    ask_for(supplier, "messmer")
    stub_fnc_product("messmer")
    allow(Synchronization::Runner).to receive(:new).and_return(instance_double(Synchronization::Runner, call: create(:sync_run, supplier: supplier, status: "succeeded")))

    { 5 => 600, 15 => 600, 20 => 300 }.each do |minute, seconds|
      read_portion(supplier, clock: -> { started.change(min: minute) })
      expect(Synchronization::Runner).to have_received(:new).with(supplier, hash_including(options: hash_including(max_runtime: seconds))).at_least(:once)
    end
    [ 25, 40 ].each { |minute| expect(read_portion(supplier, clock: -> { started.change(min: minute) })).to have_attributes(outcome: :too_late, left: 1) }
    expect(Synchronization::Runner).to have_received(:new).exactly(3).times
  end

  it "begins nothing in the last seconds before minute 25: a limit of 0 would be none" do
    older_products("messmer", supplier: supplier)
    ask_for(supplier, "messmer")
    stub_fnc_product("messmer")
    [ 0.4, 1, 39 ].each { |left| expect(read_portion(supplier, clock: -> { started.change(min: 25) - left })).to have_attributes(outcome: :too_late, left: 1) }
    expect(pages).not_to have_been_made
    expect(read_portion(supplier, clock: -> { started.change(min: 25) - 41 })).to have_attributes(outcome: :read)
  end

  describe "a listing made from its card and not read yet" do
    before do
      older_products("messmer", supplier: supplier)
      ask_for(supplier, "messmer")
      @stub = create(:product, supplier: supplier, external_id: fnc_id("messmer"), source_url: fnc_url("messmer"), extraction_status: "pending", published_at: nil, first_picture_at: 2.years.ago)
    end

    def queue(mode) = Synchronization::Runner.new(supplier, mode: mode).send(:detail_queue)

    it "is left to this portion by the hourly synchronisation and by its retries, also after it was given up" do
      expect(queue("incremental")).to eq([ [], 0 ])
      @stub.update!(extraction_status: "failed", consecutive_failures: 1, last_attempted_at: 1.day.ago)
      expect([ queue("incremental"), queue("retry") ]).to all(eq([ [], 0 ]))
      ask_of("messmer").finish!("refused", problem: "not_read")
      expect([ queue("incremental"), queue("retry") ]).to all(eq([ [], 0 ]))

      stub_fnc_product("messmer")
      ask_of("messmer").update!(state: "asked", problem: nil, finished_at: nil)
      expect(read_portion(supplier)).to have_attributes(outcome: :read, read: 1)
    end

    it "is the synchronisation's where the row was refused as one that may be new, where nobody asked, and once it was read" do
      ask_of("messmer").finish!("refused", problem: "may_be_new")
      expect(queue("incremental").first).to eq([ @stub ])
      ask_of("messmer").update!(state: "asked", problem: nil, finished_at: nil)
      @stub.update!(published_at: 1.year.ago, extraction_status: "failed", consecutive_failures: 1, last_attempted_at: 1.day.ago)
      expect(queue("incremental").first).to eq([ @stub ])
      StockTakeIn.delete_all
      @stub.update!(published_at: nil)
      expect(queue("retry").first).to eq([ @stub ])
    end
  end

  describe "a refusal" do
    before do
      older_products("messmer", "ruri", supplier: supplier)
      ask_for(supplier, "messmer", "ruri")
      ask_of("messmer").update!(units: 99)
    end

    it "of the hour's synchronisation or of the walk leaves the listings unread" do
      %w[failed blocked interrupted skipped].each do |status|
        expect(read_portion(supplier, run: create(:sync_run, supplier: supplier, status: status))).to have_attributes(outcome: :held_back, left: 2)
      end
      %i[blocked rate_limited].each { |outcome| expect(read_portion(supplier, walk: instance_double(Synchronization::CatalogueWalk::Result, outcome: outcome))).to have_attributes(outcome: :held_back) }
      expect(pages).not_to have_been_made
    end

    it "in the portion ends it at once, and nothing is read until a synchronisation went through" do
      stub_request(:get, fnc_url("messmer")).to_return(status: 403)
      expect(read_portion(supplier)).to have_attributes(outcome: :blocked, read: 0, left: 2)
      expect(page_of("ruri")).not_to have_been_made

      travel(1.hour)
      earlier = create(:sync_run, supplier: supplier, status: "succeeded", started_at: 2.hours.ago, finished_at: 2.hours.ago)
      expect(read_portion(supplier, run: earlier)).to have_attributes(outcome: :held_back)
      expect(page_of("messmer")).to have_been_made.once
    end
  end

  it "reads nothing while another synchronisation has the lock, and counts no failure" do
    older_products("messmer", supplier: supplier)
    ask_for(supplier, "messmer")
    allow(Synchronization::Lock).to receive(:with_supplier_lock).and_yield(false)

    expect(read_portion(supplier)).to have_attributes(outcome: :skipped, read: 0, failed: 0, left: 1)
    expect(pages).not_to have_been_made
    expect(ask_of("messmer")).to have_attributes(state: "asked", failures: 0)
  end

  it "gives a listing up after #{StockTakeIn::FAILURES} readings that failed" do
    older_products("messmer", supplier: supplier)
    ask_for(supplier, "messmer")
    stub_fnc_product("messmer", body: "<html><body>Nothing here</body></html>")
    allow(Shopify::ListingReading).to receive(:held_back).and_return(false)

    2.times { read_portion(supplier) }
    expect(ask_of("messmer")).to have_attributes(state: "asked", failures: 2)
    read_portion(supplier)
    expect(ask_of("messmer")).to have_attributes(state: "refused", problem: "not_read", failures: 3)
  end

  it "makes no listing of a card nothing shows to be old, and says so" do
    { "no date" => nil, "recent" => 3.days.ago }.each_value do |picture_at|
      older_products("messmer", supplier: supplier)
      ask_for(supplier, "messmer")
      CatalogCard.sole.update!(thumbnail_url: picture_of(fnc_id("messmer"), picture_at))

      expect(read_portion(supplier)).to have_attributes(outcome: :nothing_to_read, refused: 1, left: 0)
      expect(ask_of("messmer")).to have_attributes(state: "refused", problem: "may_be_new")
      expect(Product.count).to eq(0)
      [ StockTakeIn, CatalogCard, CatalogWalk, ShopInventoryItem, ShopInventoryReading ].each(&:delete_all)
    end
    expect(pages).not_to have_been_made
  end

  it "asks for no page the app has read by then, and drops a listing that is gone" do
    older_products("messmer", "ruri", supplier: supplier)
    ask_for(supplier, "messmer", "ruri")
    create(:product, :published, supplier: supplier, external_id: fnc_id("messmer"))
    create(:product, supplier: supplier, external_id: fnc_id("ruri"), delisted_at: 1.day.ago)

    expect(read_portion(supplier)).to have_attributes(outcome: :nothing_to_read, left: 0)
    expect([ ask_of("messmer").state, ask_of("ruri").problem ]).to eq([ "read", "listing_gone" ])
    expect(pages).not_to have_been_made
  end

  it "says how long a number of listings takes: a page and a price or two for each variant, as far apart as the supplier's requests are" do
    expect([ 1, 20, 100 ].map { |count| described_class.hours(count, supplier) }).to eq([ [ 1, 1 ], [ 2, 2 ], [ 7, 10 ] ])
    allow(supplier).to receive(:min_request_interval).and_return(20.0)
    expect(described_class.hours(20, supplier)).to eq([ 3, 4 ])
  end
end
