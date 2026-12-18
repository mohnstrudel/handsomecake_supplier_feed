require "rails_helper"

# The dashboard's status line (#77, decision N): the last synchronisation,
# the last scheduled run and the last reading of the shop's stock, each
# ok, partly done, failed, out of date, unknown or off. Out of date is the
# rule of ops:check: twice the interval and a quarter of an hour.
RSpec.describe Admin::StatusLine do
  let(:now) { Time.utc(2026, 12, 13, 12, 0) }
  let(:limit) { 2.hours + 15.minutes }

  around { |example| travel_to(now) { example.run } }

  def line = described_class.new(now: now)

  it "takes its limit from ops:check, for the hourly entries and the daily one" do
    expect(Ops::Check.too_old_after(described_class::SYNC)).to eq(2.hours + 15.minutes)
    expect(Ops::Check.too_old_after(described_class::RUN)).to eq(2.hours + 15.minutes)
    expect(Ops::Check.too_old_after(described_class::SHOP)).to eq(2.days + 15.minutes)
  end

  describe "#sync" do
    let!(:fnc) { create(:fnc_supplier, name: "FNC", last_successful_sync_at: now - 20.minutes) }

    def run(status, mode: "incremental", at: now - 20.minutes, supplier: fnc)
      create(:sync_run, supplier: supplier, mode: mode, status: status, started_at: at, finished_at: status == "running" ? nil : at + 1.minute)
    end

    it "is ok after a fresh, successful synchronisation, with its time and the run" do
      latest = run("succeeded")

      expect(line.sync).to have_attributes(state: "ok", at: now - 20.minutes, run: latest)
    end

    it "is ok where no run is recorded and the supplier's time is fresh" do
      expect(line.sync).to have_attributes(state: "ok", run: nil)
    end

    it "is partly successful where the latest run that scanned the catalog was partial" do
      run("succeeded", at: now - 80.minutes)
      latest = run("partial")

      expect(line.sync).to have_attributes(state: "partial", at: now - 20.minutes, run: latest)
    end

    %w[failed blocked interrupted].each do |status|
      it "is failed where the latest run is #{status}, with that run" do
        run("succeeded", at: now - 80.minutes)
        latest = run(status)

        expect(line.sync).to have_attributes(state: "failed", run: latest)
      end
    end

    it "is failed before it is out of date: the run says why the feed is old" do
      fnc.update!(last_successful_sync_at: now - 5.hours)
      latest = run("blocked")

      expect(line.sync).to have_attributes(state: "failed", at: now - 5.hours, run: latest)
    end

    it "is not out of date at two hours and a quarter, and is one second later" do
      fnc.update!(last_successful_sync_at: now - limit)
      expect(line.sync.state).to eq("ok")

      fnc.update!(last_successful_sync_at: now - limit - 1.second)
      expect(line.sync).to have_attributes(state: "stale", at: now - limit - 1.second)
    end

    it "is out of date before it is partly successful" do
      fnc.update!(last_successful_sync_at: now - 3.hours)
      run("partial", at: now - 3.hours)

      expect(line.sync.state).to eq("stale")
    end

    it "is unknown where an active supplier was never synchronised, or none is active" do
      create(:supplier, slug: "second", name: "Second", last_successful_sync_at: nil)
      expect(line.sync).to have_attributes(state: "unknown", at: nil)

      Supplier.update_all(active: false)
      expect(line.sync).to have_attributes(state: "unknown", at: nil)
    end

    it "is unknown, not failed, where nothing was ever synchronised and a run failed" do
      fnc.update!(last_successful_sync_at: nil)
      run("failed")

      expect(line.sync.state).to eq("unknown")
    end

    it "takes the older of two suppliers, and leaves an inactive one out" do
      create(:supplier, slug: "second", name: "Second", last_successful_sync_at: now - 90.minutes)
      create(:supplier, slug: "retired", name: "Retired", active: false, last_successful_sync_at: now - 30.days)

      expect(line.sync).to have_attributes(state: "ok", at: now - 90.minutes)
    end

    it "does not take a skipped or a running run for the latest" do
      failed = run("failed", at: now - 50.minutes)
      run("skipped", at: now - 10.minutes)
      run("running", at: now - 5.minutes)

      expect(line.sync).to have_attributes(state: "failed", run: failed)
    end

    it "does not call the feed failed for a failed run that scanned no catalog" do
      scanned = run("succeeded", at: now - 50.minutes)
      %w[refresh retry manual].each { |mode| run("failed", mode: mode, at: now - 10.minutes) }

      expect(line.sync).to have_attributes(state: "ok", run: scanned)
    end

    it "says whether a synchronisation is running" do
      expect(line.syncing?).to be(false)

      run("running", mode: "refresh", at: now - 1.minute)

      expect(line.syncing?).to be(true)
    end
  end

  describe ".stale_suppliers" do
    it "names the active suppliers never synchronised or synchronised before the limit, by name" do
      create(:supplier, slug: "fresh", name: "Fresh", last_successful_sync_at: now - limit)
      old = create(:supplier, slug: "old", name: "Old", last_successful_sync_at: now - limit - 1.second)
      never = create(:supplier, slug: "never", name: "Never", last_successful_sync_at: nil)
      create(:supplier, slug: "retired", name: "Retired", active: false, last_successful_sync_at: nil)

      expect(described_class.stale_suppliers(now)).to eq([ never, old ])
      expect(described_class.stale_suppliers(now - 1.second)).to eq([ never ])
    end

    # The report's own example (spec/services/reports/daily/content_spec.rb): three hours old.
    it "names what the daily report's content names" do
      create(:fnc_supplier, name: "FNC", last_successful_sync_at: now - 3.hours)
      create(:supplier, slug: "second", name: "Second", last_successful_sync_at: now - 1.hour)

      report = Reports::Daily::Content.new(period_start: now - 1.day, period_end: now).call.dig("problems", "feeds_out_of_date")

      expect(report).to eq([ { "name" => "FNC", "last_successful_sync_at" => (now - 3.hours).iso8601 } ])
      expect(report.map { |feed| feed["name"] }).to eq(described_class.stale_suppliers(now).map(&:name))
    end
  end

  describe "#run" do
    def run(status, at: now - 20.minutes, **attributes)
      ImportRun.create!(stage: "dry_run", status: status, trigger: "scheduler", started_at: at, finished_at: (at + 5.minutes unless status == "running"), batch_limit: 10, **attributes)
    end

    def entry(stage: "dry_run") = with_environment("IMPORT_AUTOMATION" => stage) { line.run }

    it "is off where the stage is off or no stage, with the time of the last run where one is recorded" do
      expect(entry(stage: nil)).to have_attributes(state: "off", at: nil, run: nil)

      latest = run("failed")

      expect(entry(stage: "off")).to have_attributes(state: "off", at: now - 20.minutes, run: latest)
      expect(entry(stage: "publish")).to have_attributes(state: "off")
    end

    it "is unknown where no run is recorded, or only skipped ones" do
      expect(entry).to have_attributes(state: "unknown", at: nil, run: nil)

      run("skipped")

      expect(entry).to have_attributes(state: "unknown", at: nil, run: nil)
    end

    it "is ok after a run that did what was due, and while one is running, with its start" do
      done = run("done", at: now - 80.minutes)
      expect(entry).to have_attributes(state: "ok", at: now - 80.minutes, run: done)

      going = run("running", at: now - 2.minutes)
      expect(entry).to have_attributes(state: "ok", at: now - 2.minutes, run: going)
    end

    %w[failed blocked interrupted].each do |status|
      it "is failed where the latest run is #{status}" do
        run("done", at: now - 80.minutes)
        latest = run(status)

        expect(entry).to have_attributes(state: "failed", run: latest)
      end
    end

    it "is partly done where the run stopped at its time box, or a product failed" do
      boxed = run("time_box", at: now - 80.minutes)
      expect(entry).to have_attributes(state: "partial", run: boxed)

      failed_one = run("done", counts: { "products_failed" => 1, "listings_new" => 4 })
      expect(entry).to have_attributes(state: "partial", run: failed_one)
    end

    it "is not out of date at two hours and a quarter, and is one second later" do
      run("done", at: now - limit)
      expect(entry.state).to eq("ok")

      ImportRun.update_all(started_at: now - limit - 1.second)
      expect(entry).to have_attributes(state: "stale", at: now - limit - 1.second)
    end

    it "is failed before it is out of date, and out of date before it is partly done" do
      run("time_box", at: now - 5.hours)
      expect(entry.state).to eq("stale")

      run("failed", at: now - 4.hours)
      expect(entry.state).to eq("failed")
    end

    it "does not take a skipped run for the latest, though it shows that the Scheduler still starts runs" do
      latest = run("time_box", at: now - 3.hours)
      run("skipped", at: now - 10.minutes)

      expect(entry).to have_attributes(state: "partial", at: now - 3.hours, run: latest)
    end
  end

  describe "#shop" do
    def entry(configured: true)
      settings = configured ? { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN } : { "SHOPIFY_SHOP_DOMAIN" => nil, "SHOPIFY_ADMIN_TOKEN" => nil }
      with_environment(settings) { line.shop }
    end

    def read(at)
      prepared = stocked_product(managed: true, now: now)
      shop_stated(prepared.shop_variants.first, 2, at: at)
    end

    it "is off where the shop is not connected, whatever was read" do
      read(now - 1.hour)

      expect(entry(configured: false)).to have_attributes(state: "off")
    end

    it "is unknown where the stock was never read" do
      expect(entry).to have_attributes(state: "unknown", at: nil)
    end

    it "is ok with a reading of the last two days and a quarter of an hour, and out of date one second later" do
      variant = read(now - 2.days - 15.minutes)
      expect(entry).to have_attributes(state: "ok", at: now - 2.days - 15.minutes)

      variant.update_columns(shop_read_at: now - 2.days - 15.minutes - 1.second)
      expect(entry).to have_attributes(state: "stale", at: now - 2.days - 15.minutes - 1.second)
    end

    it "takes the reading from the numbers it is given: one reader for both pages" do
      numbers = instance_double(Admin::ShopNumbers, stock_read_at: now - 1.hour)

      entry = with_environment("SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN) { described_class.new(now: now, numbers: numbers).shop }

      expect(entry).to have_attributes(state: "ok", at: now - 1.hour)
    end
  end

  it "reads only: no request, no row, no job" do
    create(:fnc_supplier, last_successful_sync_at: now - 1.hour)
    writes = []
    counter = ->(*, payload) { writes << payload[:sql] if payload[:sql].match?(/\A\s*(INSERT|UPDATE|DELETE)/i) }

    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { line.entries.each(&:state) }

    expect(writes).to eq([])
    expect(a_request(:any, //)).not_to have_been_made
    expect(ActiveJob::Base.queue_adapter.enqueued_jobs).to eq([])
  end
end
