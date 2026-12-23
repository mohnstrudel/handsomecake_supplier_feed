require "rails_helper"

# When an answer "not found" counts towards NOT_FOUND_THRESHOLD (AGENTS.md,
# rule 9; #110): only where the answer counted before it came at least four
# hours earlier, whoever asked. One outage of the supplier, asked about
# several times, is one answer.
RSpec.describe Synchronization::NotFoundCount do
  let!(:supplier) { create(:fnc_supplier) }
  let(:fixtures) { %w[ruri naruto_in_stock yagami messmer] }
  let(:start) { Time.utc(2027, 1, 15, 6, 0) }

  before do
    travel_to(start - 1.day)
    stub_fnc_robots
    stub_fnc_catalog_pages([ fixtures ])
    fixtures.each { |name| stub_fnc_product(name) }
    sync!
    WebMock::RequestRegistry.instance.reset!
    travel_to(start)
  end

  after { travel_back }

  def sync!(mode: "incremental", **options) = Synchronization::Runner.new(supplier, mode: mode, trigger: "spec", options: options).call
  def product(name) = supplier.products.find_by!(external_id: fnc_id(name))
  def reads(name) = a_request(:get, fnc_url(name))
  def gone!(name, status: 404) = stub_request(:get, fnc_url(name)).to_return(status: status, body: "Not found")
  def later(duration) = travel_to(start + duration)

  # One reading of the listing, as a person's button and every run make it.
  def read(name) = Synchronization::ProductSync.new(supplier: supplier).call(product(name))

  it "is four hours" do
    expect(described_class::GAP).to eq(4.hours)
  end

  it "counts the first answer, and the next only four hours after it, not a minute earlier" do
    gone!("yagami")

    read("yagami")
    expect(product("yagami")).to have_attributes(consecutive_not_found: 1, not_found_counted_at: start, delisted_at: nil)

    later(3.hours + 59.minutes)
    read("yagami")
    expect(product("yagami")).to have_attributes(consecutive_not_found: 1, not_found_counted_at: start, delisted_at: nil)

    later(4.hours)
    read("yagami")
    expect(product("yagami")).to have_attributes(consecutive_not_found: 2, not_found_counted_at: start + 4.hours, delisted_at: nil)
  end

  it "takes a listing for gone only after the threshold of answers that count: eight hours with three, however often it was asked" do
    gone!("yagami")

    (0..15).each do |half_hours|
      later(half_hours * 30.minutes)
      read("yagami")
    end

    expect(reads("yagami")).to have_been_made.times(16)
    expect(product("yagami")).to have_attributes(consecutive_not_found: 2, delisted_at: nil, availability: "preorder")

    later(8.hours)
    read("yagami")

    expect(product("yagami")).to have_attributes(consecutive_not_found: 3, delisted_at: start + 8.hours, availability: "discontinued")
    expect(product("yagami").changes_log.where(change_type: "delisted").count).to eq(1)
  end

  it "holds with the smallest threshold too: with two, four hours lie between the first answer and gone" do
    gone!("yagami")

    with_env("NOT_FOUND_THRESHOLD" => "2") do
      read("yagami")
      later(3.hours + 59.minutes)
      read("yagami")
      expect(product("yagami").delisted_at).to be_nil

      later(4.hours)
      read("yagami")
      expect(product("yagami")).to have_attributes(consecutive_not_found: 2, delisted_at: start + 4.hours)
    end
  end

  it "takes no listing for gone on an answer that does not count, also where the threshold was lowered to its count since" do
    gone!("yagami")
    read("yagami")
    later(4.hours)
    read("yagami")
    expect(product("yagami")).to have_attributes(consecutive_not_found: 2, delisted_at: nil)

    with_env("NOT_FOUND_THRESHOLD" => "2") do
      later(5.hours)
      read("yagami")
      expect(product("yagami")).to have_attributes(consecutive_not_found: 2, delisted_at: nil, availability: "preorder")

      later(8.hours)
      read("yagami")
      expect(product("yagami")).to have_attributes(consecutive_not_found: 3, delisted_at: start + 8.hours)
    end
  end

  it "does not let an answer that does not count push the next one away: the hours run from the answer counted last" do
    gone!("yagami")
    read("yagami")
    later(2.hours)
    read("yagami")

    later(4.hours)
    read("yagami")

    expect(product("yagami")).to have_attributes(consecutive_not_found: 2, not_found_counted_at: start + 4.hours)
  end

  it "records an answer that does not count as the failed reading it is, and logs that it was not counted" do
    gone!("yagami")
    read("yagami")
    later(1.hour)
    events = []
    allow(EventLog).to receive(:warn) { |name, **fields| events << [ name, fields ] }

    result = read("yagami")

    expect(result.outcome).to eq(:failed)
    expect(product("yagami")).to have_attributes(
      consecutive_not_found: 1, consecutive_failures: 2, last_attempted_at: start + 1.hour,
      last_error: include("class" => "Http::NotFoundError", "status" => 404, "at" => (start + 1.hour).utc.iso8601)
    )
    expect(events).to eq([ [ "product.not_found", { supplier: supplier.slug, product: product("yagami").id, consecutive: 1, counted: false } ] ])
  end

  it "begins anew when the listing is found: the moment is gone with the count, and the next answer counts at once" do
    gone!("yagami")
    read("yagami")
    stub_fnc_product("yagami")
    later(1.hour)
    read("yagami")

    expect(product("yagami")).to have_attributes(consecutive_not_found: 0, not_found_counted_at: nil, last_error: nil)

    gone!("yagami")
    later(2.hours)
    read("yagami")

    expect(product("yagami")).to have_attributes(consecutive_not_found: 1, not_found_counted_at: start + 2.hours)
  end

  it "begins anew when the catalog shows the listing" do
    gone!("yagami")
    read("yagami")
    later(1.hour)

    sync!

    expect(product("yagami")).to have_attributes(consecutive_not_found: 0, not_found_counted_at: nil)
    expect(reads("yagami")).to have_been_made.once
  end

  # The case of the review: every page of the supplier answers "not found"
  # for some hours, and a fetch of a listing was asked for.
  describe "an outage in which every page answers \"not found\"" do
    before do
      stub_request(:get, /fanaticanimestore\.com/).to_return(status: 404, body: "Not found")
      stub_fnc_robots
    end

    def press_refetch(name)
      product(name).update!(refetch_requested_at: Time.current)
      ProductFetchJob.perform_now(product(name).id)
    end

    it "counts one answer for a fetch a person asked for, however often the hourly synchronisation runs: the request stays queued" do
      press_refetch("yagami")
      expect(product("yagami")).to have_attributes(consecutive_not_found: 1, refetch_requested_at: start)

      [ 1, 2, 3 ].each do |hours|
        later(hours.hours)
        sync!
      end

      # Before: 2 after one hour, gone after two.
      expect(product("yagami")).to have_attributes(consecutive_not_found: 1, delisted_at: nil, refetch_requested_at: start, not_found_counted_at: start)
      expect(reads("yagami")).to have_been_made.once
    end

    it "takes the queued request once the four hours are over, and again four hours later" do
      press_refetch("yagami")

      (1..8).each do |hours|
        later(hours.hours)
        sync!
      end

      expect(reads("yagami")).to have_been_made.times(3)
      expect(product("yagami")).to have_attributes(consecutive_not_found: 3, delisted_at: start + 8.hours, not_found_counted_at: start + 8.hours)
    end

    it "lets a person ask at once again, and does not count that answer" do
      press_refetch("yagami")
      later(1.hour)
      press_refetch("yagami")
      later(2.hours)
      press_refetch("yagami")

      expect(reads("yagami")).to have_been_made.times(3)
      expect(product("yagami")).to have_attributes(consecutive_not_found: 1, delisted_at: nil, not_found_counted_at: start)
    end

    it "queues nothing by a card that changed either: a catalog that cannot be read changes no card" do
      later(1.hour)
      run = sync!

      expect(run.status).to eq("failed")
      expect(supplier.products.where.not(refetch_requested_at: nil)).to be_empty
      expect(supplier.products.sum(:consecutive_not_found)).to eq(0)
    end
  end

  describe "the entries that read listings in a batch" do
    before do
      gone!("yagami")
      read("yagami")
      WebMock::RequestRegistry.instance.reset!
    end

    it "leaves the listing out of a retry of the failed ones until its answer would count, forced or not" do
      later(3.hours + 59.minutes)
      expect(sync!(mode: "retry")).to have_attributes(products_failed: 0, requests_count: 0)
      expect(sync!(mode: "retry", force: true)).to have_attributes(products_failed: 0, requests_count: 0)
      expect(reads("yagami")).not_to have_been_made

      later(4.hours)
      expect(sync!(mode: "retry")).to have_attributes(products_failed: 1)
      expect(product("yagami").consecutive_not_found).to eq(2)
    end

    it "leaves it out of a refresh, of all listings and of listings named" do
      later(3.hours + 59.minutes)
      sync!(mode: "refresh", detail_limit: 10)
      sync!(mode: "refresh", product_ids: [ product("yagami").id ], detail_limit: 1)
      expect(reads("yagami")).not_to have_been_made
      expect(reads("ruri")).to have_been_made.once

      later(4.hours)
      sync!(mode: "refresh", product_ids: [ product("yagami").id ], detail_limit: 1)
      expect(product("yagami").consecutive_not_found).to eq(2)
    end

    it "leaves it out of the hourly run's own retries of a listing that failed, while the catalog does not show it" do
      product("yagami").update_columns(extraction_status: "failed")
      stub_fnc_catalog_pages([ fixtures - %w[yagami] ])

      later(3.hours)
      sync!
      expect(reads("yagami")).not_to have_been_made
      expect(product("yagami").consecutive_not_found).to eq(1)

      later(4.hours)
      sync!
      expect(reads("yagami")).to have_been_made.once
      expect(product("yagami").consecutive_not_found).to eq(2)
    end

    it "keeps no other listing back: one that failed otherwise is retried as before" do
      stub_request(:get, fnc_url("ruri")).to_return(status: 500, body: "boom")
      read("ruri")
      later(10.minutes)

      expect(sync!(mode: "retry")).to have_attributes(products_failed: 1)
      expect(product("ruri")).to have_attributes(consecutive_failures: 2, consecutive_not_found: 0, last_attempted_at: start + 10.minutes)
    end
  end

  describe ".countable" do
    it "is the scope of the listings whose answer would count, the same as counts? says of each" do
      rows = {
        "ruri" => { consecutive_not_found: 0, not_found_counted_at: nil },
        "naruto_in_stock" => { consecutive_not_found: 1, not_found_counted_at: start - 4.hours },
        "yagami" => { consecutive_not_found: 1, not_found_counted_at: start - 4.hours + 1.second },
        "messmer" => { consecutive_not_found: 2, not_found_counted_at: nil }
      }
      rows.each { |name, attributes| product(name).update_columns(attributes) }

      countable = described_class.countable(supplier.products, start).order(:id).to_a

      expect(countable).to eq(%w[ruri naruto_in_stock messmer].map { |name| product(name) }.sort_by(&:id))
      expect(supplier.products.select { |row| described_class.counts?(row, start) }).to match_array(countable)
    end

    it "takes a count of 0 for a new beginning whatever moment the row still has" do
      product("yagami").update_columns(consecutive_not_found: 0, not_found_counted_at: start - 1.minute)

      expect(described_class.counts?(product("yagami"), start)).to be(true)
      expect(described_class.countable(supplier.products, start).count).to eq(4)
    end
  end
end
