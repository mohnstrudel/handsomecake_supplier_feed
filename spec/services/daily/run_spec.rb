require "rails_helper"
# The transport is stubbed before Action Mailer may have loaded it.
require "mail"

# One tick of the daily run, as Heroku Scheduler starts it every hour at :30:
# each job of a business day once, from its local time on; what a tick could
# not do is made up at the next one; the report goes on time. It reads and
# reports, and writes nothing to a shop.
RSpec.describe Daily::Run do
  let(:berlin) { ActiveSupport::TimeZone["Europe/Berlin"] }
  let!(:supplier) { create(:fnc_supplier) }
  let(:fixtures) { %w[ruri naruto_in_stock yagami messmer] }
  let(:mail_on) { { "SMTP_ADDRESS" => "smtp.example.com", "REPORT_TO" => "owner@example.com" } }
  let(:shop_on) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN } }
  let(:today) { Date.new(2027, 1, 15) }

  before do
    travel_to(at("01:00", day: "2027-01-13"))
    stub_fnc_robots
    stub_fnc_catalog_pages([ fixtures ])
    fixtures.each { |name| stub_fnc_product(name) }
    Synchronization::Runner.new(supplier, mode: "incremental", trigger: "spec").call
    WebMock::RequestRegistry.instance.reset!
  end

  after { travel_back }

  # A moment on the shop's clock: 15 January 2027 (CET) unless another day is given.
  def at(local, day: today.iso8601) = berlin.parse("#{day} #{local}")

  def tick(local, day: today.iso8601, env: {})
    travel_to(at(local, day: day))
    with_env(env) { described_class.new.call }
  end

  def product(name) = supplier.products.find_by!(external_id: fnc_id(name))
  def reads(name) = a_request(:get, fnc_url(name))
  def supplier_requests = a_request(:any, /fanaticanimestore\.com/)
  def row(job, day: today) = DailyJobRun.find_by!(day: day, job: job)
  def states(rows) = rows.map { |row| [ row.job, row.status ] }
  def deliveries = ActionMailer::Base.deliveries
  def prepared!(*names) = names.each { |name| Imports::Intake.call(product(name)) }
  def daily_runs = SyncRun.where(trigger: "daily").order(:id)

  # Jobs of the day the daily run has already finished.
  def finished!(*jobs)
    jobs.each { |job| DailyJobRun.create!(day: today, job: job, status: "done", attempts: 1, due_at: at("03:30"), started_at: at("03:30"), finished_at: at("03:40")) }
  end

  def other_session
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    connection = PG.connect({ dbname: config[:database], host: config[:host], port: config[:port], user: config[:username], password: config[:password] }.compact)
    yield connection
  ensure
    connection&.close
  end

  # The monotonic clock the time boxes read, moved on by every request for
  # a product page: a reading that takes that long. missing: the fixtures
  # whose page answers 404.
  def reading_takes(seconds, missing: [])
    clock = [ 1_000.0 ]
    allow(Process).to receive(:clock_gettime).and_wrap_original do |original, *arguments|
      arguments == [ Process::CLOCK_MONOTONIC ] ? clock.first : original.call(*arguments)
    end
    fixtures.each do |name|
      stub_request(:get, fnc_url(name)).to_return do
        clock[0] += seconds
        next { status: 404, body: "Not found" } if missing.include?(name)

        { status: 200, body: fnc_fixture("#{name}.html"), headers: { "Content-Type" => "text/html; charset=UTF-8" } }
      end
    end
  end

  # The stand-in shop with one variant the import keeps stock of.
  def shop_with_stock(available)
    variant = stocked_product(skus: %w[messmer-regular], origin: "created", managed: true, now: at("01:00", day: "2027-01-14")).shop_variants.sole
    started_with(variant)
    # The factory's listing belongs to a supplier of its own, which the daily run does not read.
    Supplier.where.not(id: supplier.id).update_all(active: false)
    read_shop_references
    stub_shopify_with do |body|
      shopify_ok({ "nodes" => body.dig("variables", "ids").map do |item|
        { "id" => item, "inventoryLevel" => { "updatedAt" => Time.current.utc.iso8601, "quantities" => [ { "name" => "available", "quantity" => available, "updatedAt" => Time.current.utc.iso8601 } ] } }
      end })
    end
    shopify_requests.clear
    variant
  end

  it "does each job once a business day from its local time on: the listings behind the stock, the other listings, the shop's stock, the report" do
    prepared!("ruri", "yagami")

    expect(tick("03:29").rows).to eq([])
    expect(DailyJobRun.count).to eq(0)

    result = tick("03:30")

    expect(states(result.rows)).to eq([ %w[stock_listings done], %w[listings done] ])
    expect(row("stock_listings")).to have_attributes(attempts: 1, due_at: at("03:30"), started_at: at("03:30"), finished_at: at("03:30"))
    expect(row("stock_listings").summary).to include("runs" => 1, "read" => 2, "unchanged" => 2, "failed" => 0, "deferred" => 0)
    expect(row("listings").summary).to include("runs" => 1, "read" => 2)
    # The listings behind the stock first, then the others; each read once.
    expect(daily_runs.map { |run| [ run.mode, run.options["product_ids"].sort ] }).to eq([
      [ "refresh", [ product("ruri").id, product("yagami").id ].sort ], [ "refresh", [ product("naruto_in_stock").id, product("messmer").id ].sort ]
    ])
    fixtures.each { |name| expect(reads(name)).to have_been_made.once }
    WebMock::RequestRegistry.instance.reset!

    expect(tick("04:30").ran).to eq([])
    expect(tick("05:29").ran).to eq([])
    tick("05:30")
    expect(row("shop_stock")).to have_attributes(status: "not_configured", attempts: 1)
    tick("06:29", env: mail_on)
    expect(deliveries).to be_empty
    expect(DailyJobRun.exists?(job: "report")).to be(false)

    tick("06:30", env: mail_on)

    expect(row("report")).to have_attributes(status: "done", attempts: 1, due_at: at("06:30"), summary: { "outcome" => "sent", "recipients" => 1 })
    expect(DailyReport.sole).to have_attributes(day: today, status: "sent", period_end: at("06:30"))
    expect(DailyReport.sole.content["problems"]["daily_jobs"]).to eq([])
    expect(deliveries.size).to eq(1)

    %w[07:30 12:30 23:30].each { |time| expect(tick(time, env: mail_on).ran).to eq([]) }
    expect(deliveries.size).to eq(1)
    expect(a_request(:any, //)).not_to have_been_made
    expect(DailyJobRun.where(day: today).order(:id).pluck(:job, :attempts)).to eq([ [ "stock_listings", 1 ], [ "listings", 1 ], [ "shop_stock", 1 ], [ "report", 1 ] ])
  end

  it "makes up at the next tick what a tick missed, and never a job of an earlier day" do
    yesterday = today - 1
    DailyJobRun.create!(day: yesterday, job: "listings", status: "waiting", due_at: at("03:30", day: yesterday.iso8601))
    DailyJobRun.create!(day: yesterday, job: "report", status: "failed", attempts: 1, due_at: at("06:30", day: yesterday.iso8601),
                        started_at: at("06:30", day: yesterday.iso8601), finished_at: at("06:30", day: yesterday.iso8601))

    # Shortly after midnight on the shop's clock (23:30 UTC the day before): a new business day, nothing due yet.
    expect(tick("00:30").rows).to eq([])
    expect(at("00:30").utc.to_date).to eq(yesterday)

    # The ticks of 03:30 and 04:30 did not run: the one of 05:30 does what was due.
    result = tick("05:30")

    expect(states(result.rows)).to eq([ %w[stock_listings done], %w[listings done], %w[shop_stock not_configured] ])
    fixtures.each { |name| expect(reads(name)).to have_been_made.once }
    expect(row("listings", day: yesterday)).to have_attributes(status: "waiting", attempts: 0)
    expect(row("report", day: yesterday)).to have_attributes(status: "failed", attempts: 1)
    expect(DailyReport.count).to eq(0)
  end

  # 2026-12-13: suppliers:refresh_existing started with the hourly
  # synchronisation at 08:00 UTC, found the supplier's lock taken, was
  # recorded as skipped, and nothing tried again that day.
  it "waits while another synchronisation holds the supplier's lock, and reads the listings at the next tick" do
    prepared!("yagami")

    other_session do |connection|
      connection.exec("SELECT pg_advisory_lock(#{Synchronization::Lock::NAMESPACE}, #{supplier.id})")
      tick("03:30")
    end

    expect(daily_runs.pluck(:status)).to eq(%w[skipped skipped])
    expect(row("stock_listings")).to have_attributes(status: "waiting", attempts: 0, finished_at: nil)
    expect(row("listings")).to have_attributes(status: "waiting", attempts: 0)
    expect(row("listings").summary).to include("skipped" => 1, "read" => 0, "runs" => 1)
    expect(supplier_requests).not_to have_been_made

    tick("04:30")

    expect(row("stock_listings")).to have_attributes(status: "done", attempts: 1)
    expect(row("listings")).to have_attributes(status: "done", attempts: 1)
    expect(row("listings").summary).to include("skipped" => 0, "read" => 3, "runs" => 2)
    fixtures.each { |name| expect(reads(name)).to have_been_made.once }
  end

  it "shares the time box among the supplier jobs of a tick, goes on at the next, and reads no listing twice and no more than the day's batch" do
    prepared!(*fixtures)
    order = supplier.products.order(:last_scraped_at, :id).to_a
    reading_takes(200)
    env = { "DAILY_MAX_RUNTIME_SECONDS" => "300", "STOCK_CHECK_BATCH_SIZE" => "3" }

    tick("03:30", env: env)

    # 0 s, 200 s: read; 400 s is over the 300 s, and the other job is not begun.
    expect(row("stock_listings")).to have_attributes(status: "waiting", attempts: 0)
    expect(row("stock_listings").summary).to include("read" => 2, "deferred" => 1)
    expect(row("listings")).to have_attributes(status: "waiting", attempts: 0, started_at: nil)
    expect(a_request(:get, order[0].source_url)).to have_been_made.once
    expect(a_request(:get, order[1].source_url)).to have_been_made.once
    expect(a_request(:get, order[2].source_url)).not_to have_been_made

    tick("04:30", env: env)

    expect(row("stock_listings")).to have_attributes(status: "done", attempts: 1)
    expect(row("stock_listings").summary).to include("read" => 3, "runs" => 2, "deferred" => 0)
    expect(daily_runs.first(2).map { |run| run.options["product_ids"] }).to eq([ order.first(3).map(&:id), [ order[2].id ] ])
    # The batch of the listings behind the stock was three; the fourth is the refresh's.
    expect(row("listings")).to have_attributes(status: "done", attempts: 1)
    expect(daily_runs.last.options["product_ids"]).to eq([ order[3].id ])
    order.each { |listing| expect(a_request(:get, listing.source_url)).to have_been_made.once }
  end

  # A failed reading keeps its place at the front of the rotation: the
  # listing a job that goes on would otherwise read again.
  it "does not read a listing again on the same day whose reading failed" do
    order = supplier.products.order(:last_scraped_at, :id).to_a
    failing = fixtures.find { |name| fnc_url(name) == order[1].source_url }
    reading_takes(200, missing: [ failing ])
    env = { "DAILY_MAX_RUNTIME_SECONDS" => "300" }

    tick("03:30", env: env)

    expect(row("listings")).to have_attributes(status: "waiting")
    expect(row("listings").summary).to include("read" => 2, "failed" => 1, "deferred" => 2)
    expect(order[1].reload).to have_attributes(consecutive_not_found: 1, last_scraped_at: at("01:00", day: "2027-01-13"))

    tick("04:30", env: env)
    tick("05:30", env: env)

    expect(row("listings")).to have_attributes(status: "done", attempts: 1)
    expect(row("listings").summary).to include("read" => 4, "failed" => 1, "runs" => 2)
    order.each { |listing| expect(a_request(:get, listing.source_url)).to have_been_made.once }
    expect(order[1].reload.consecutive_not_found).to eq(1)
  end

  it "does not begin a supplier job with less than a minute of the tick left, and gives a job what is left" do
    prepared!("yagami")
    reading_takes(250)

    tick("03:30", env: { "DAILY_MAX_RUNTIME_SECONDS" => "300" })

    expect(row("stock_listings").status).to eq("done")
    expect(daily_runs.sole.options["max_runtime"]).to be_within(0.01).of(300)
    expect(row("listings")).to have_attributes(status: "waiting", started_at: nil)

    tick("04:30", env: { "DAILY_MAX_RUNTIME_SECONDS" => "300" })

    expect(row("listings").status).to eq("waiting")
    expect(daily_runs.last.options).to include("detail_limit" => 3, "max_runtime" => be_within(0.01).of(300))
    expect(row("listings").summary).to include("read" => 2, "deferred" => 1)
  end

  it "reads a listing behind the stock again that was read 23 hours ago, where the task by hand waits 24 hours" do
    prepared!("yagami", "ruri")
    product("yagami").update_columns(last_scraped_at: at("04:30", day: "2027-01-14"))
    product("ruri").update_columns(last_scraped_at: at("07:31", day: "2027-01-14"))
    travel_to(at("03:30"))
    expect(Stock::SupplierCheck.new.due).to eq([])

    tick("03:30")

    expect(daily_runs.first.options["product_ids"]).to eq([ product("yagami").id ])
    expect(row("stock_listings").summary).to include("read" => 1)
  end

  it "takes STOCK_CHECK_AFTER_HOURS where it is less than 20 hours" do
    prepared!("yagami")
    product("yagami").update_columns(last_scraped_at: at("17:00", day: "2027-01-14"))

    tick("03:30", env: { "STOCK_CHECK_AFTER_HOURS" => "6" })

    expect(daily_runs.first.options["product_ids"]).to eq([ product("yagami").id ])
  end

  it "ends every supplier job of the day after a refusal, and sends nothing to the supplier again that day" do
    prepared!("yagami")
    stub_request(:get, fnc_url("yagami")).to_return(status: 403, body: "Forbidden")

    result = tick("03:30")

    expect(result).to be_trouble
    expect(row("stock_listings")).to have_attributes(status: "blocked", attempts: 1)
    expect(row("stock_listings").error).to eq("class" => "Http::BlockedError", "message" => "The supplier refused (HTTP 403): the daily run reads nothing more today.")
    expect(row("listings")).to have_attributes(status: "blocked", attempts: 0, started_at: nil)
    expect(row("listings").error["class"]).to eq("refused")
    expect(result.ran.map(&:job)).to eq(%w[stock_listings listings])
    expect(reads("yagami")).to have_been_made.once
    WebMock::RequestRegistry.instance.reset!

    %w[04:30 05:30 06:30 07:30].each { |time| expect(tick(time)).not_to be_trouble }

    expect(supplier_requests).not_to have_been_made
    expect(states(DailyJobRun.where(day: today).order(:id))).to eq([ %w[stock_listings blocked], %w[listings blocked], %w[shop_stock not_configured], %w[report done] ])
    expect(DailyReport.sole.content["problems"]["daily_jobs"]).to eq([
      { "job" => "stock_listings", "status" => "blocked", "error_class" => "Http::BlockedError" },
      { "job" => "listings", "status" => "blocked", "error_class" => "refused" }
    ])
  end

  it "begins a job that failed again at the next tick, three times in all and no more" do
    finished!("stock_listings", "listings")

    tick("05:30", env: shop_on)
    expect(row("shop_stock")).to have_attributes(status: "failed", attempts: 1)
    expect(row("shop_stock").error).to eq("class" => "Shopify::Error", "message" => "The shop has not exactly one active location of its own: the stock was not read.")

    tick("06:30", env: shop_on)
    expect(row("shop_stock")).to have_attributes(status: "failed", attempts: 2)
    expect(tick("07:30", env: shop_on)).to be_trouble
    expect(row("shop_stock")).to have_attributes(status: "failed", attempts: 3)

    expect(Stock::Reconciliation).not_to receive(:new)
    expect(tick("08:30", env: shop_on).ran).to eq([])
    expect(row("shop_stock")).to have_attributes(status: "failed", attempts: 3)
    expect(row("report").status).to eq("done")
  end

  it "counts a row left running by a process that died as a failed attempt" do
    earlier = DailyJobRun.create!(day: today - 1, job: "shop_stock", status: "running", attempts: 1, due_at: at("05:30", day: "2027-01-14"), started_at: at("05:30", day: "2027-01-14"))
    DailyJobRun.create!(day: today, job: "stock_listings", status: "running", attempts: 1, due_at: at("03:30"), started_at: at("03:30"))
    DailyJobRun.create!(day: today, job: "listings", status: "running", attempts: 3, due_at: at("03:30"), started_at: at("03:30"))

    result = tick("04:30")

    expect(earlier.reload).to have_attributes(status: "failed", attempts: 1)
    expect(earlier.error).to eq("class" => "interrupted", "message" => "The process running it stopped before it finished.")
    # Begun again, as its first attempt broke off.
    expect(row("stock_listings")).to have_attributes(status: "done", attempts: 2, error: nil)
    # Its third attempt broke off: no further one today.
    expect(row("listings")).to have_attributes(status: "failed", attempts: 3)
    expect(row("listings").error["class"]).to eq("interrupted")
    expect(result.ran.map(&:job)).to eq(%w[stock_listings])
    expect(supplier_requests).not_to have_been_made
  end

  it "follows REPORT_TIME: the listings three hours and the shop's stock one hour before the report" do
    env = { "REPORT_TIME" => "09:00" }

    expect(tick("05:30", env: env).rows).to eq([])
    expect(states(tick("06:30", env: env).rows)).to eq([ %w[stock_listings done], %w[listings done] ])
    expect(tick("07:30", env: env).ran).to eq([])
    expect(states(tick("08:30", env: env).rows).last).to eq(%w[shop_stock not_configured])
    expect(DailyJobRun.exists?(job: "report")).to be(false)
    expect(states(tick("09:30", env: env).rows).last).to eq(%w[report done])
    expect(row("report").due_at).to eq(at("09:00"))
  end

  it "does it all at 06:30 on the shop's clock on the days the clock changes, from ticks every hour at :30" do
    [ [ Date.new(2027, 3, 28), 23 ], [ Date.new(2027, 10, 31), 25 ] ].each do |day, hours|
      first = berlin.local(day.year, day.month, day.day, 0, 30)
      begun = Hash.new { |hash, job| hash[job] = [] }
      hours.times do |hour|
        travel_to(first + hour.hours)
        with_env(mail_on) { described_class.new.call }.ran.each { |ran| begun[ran.job] << Time.current.utc }
      end

      expected =
        if day.month == 3 then { "stock_listings" => [ Time.utc(2027, 3, 28, 1, 30) ], "listings" => [ Time.utc(2027, 3, 28, 1, 30) ], "shop_stock" => [ Time.utc(2027, 3, 28, 3, 30) ], "report" => [ Time.utc(2027, 3, 28, 4, 30) ] }
        else { "stock_listings" => [ Time.utc(2027, 10, 31, 2, 30) ], "listings" => [ Time.utc(2027, 10, 31, 2, 30) ], "shop_stock" => [ Time.utc(2027, 10, 31, 4, 30) ], "report" => [ Time.utc(2027, 10, 31, 5, 30) ] }
        end
      expect(begun).to eq(expected)
      expect(DailyReport.find_by!(day: day).sent_at.in_time_zone(berlin).strftime("%H:%M")).to eq("06:30")
    end
  end

  describe "the report" do
    it "goes at its time and does not wait for the supplier jobs: they run after it, and it names them" do
      prepared!("yagami")
      sent_before_reading = nil
      stub_request(:get, fnc_url("yagami")).to_return do
        sent_before_reading = deliveries.size
        { status: 200, body: fnc_fixture("yagami.html"), headers: { "Content-Type" => "text/html; charset=UTF-8" } }
      end

      # The ticks of 03:30 to 05:30 did not run.
      result = tick("06:30", env: mail_on)

      expect(sent_before_reading).to eq(1)
      expect(DailyReport.sole.content["problems"]["daily_jobs"]).to eq([
        { "job" => "stock_listings", "status" => "waiting", "error_class" => nil }, { "job" => "listings", "status" => "waiting", "error_class" => nil }
      ])
      expect(deliveries.sole.text_part.body.to_s).to include("the listings behind the stock: not finished yet", "the other known listings: not finished yet")
      expect(states(result.rows)).to eq([ %w[stock_listings done], %w[listings done], %w[shop_stock not_configured], %w[report done] ])
      expect(result.ran.map(&:job)).to eq(%w[shop_stock report stock_listings listings])
      expect(reads("yagami")).to have_been_made.once
    end

    it "is stored without a recipient, and the job is done" do
      finished!("stock_listings", "listings", "shop_stock")

      tick("06:30")

      expect(row("report")).to have_attributes(status: "done", summary: { "outcome" => "not_sent", "reason" => "no_recipient" })
      expect(DailyReport.sole).to have_attributes(status: "built", not_sent_reason: "no_recipient")
    end

    it "is tried again at the next tick after the server refused it, and the row holds no address" do
      finished!("stock_listings", "listings", "shop_stock")
      allow_any_instance_of(Mail::TestMailer).to receive(:deliver!)
        .and_raise(Net::SMTPAuthenticationError.new(Net::SMTP::Response.new("535", "535 5.7.8 Authentication failed for owner@example.com")))

      expect(tick("06:30", env: mail_on)).to be_trouble

      expect(row("report")).to have_attributes(status: "failed", attempts: 1, summary: { "outcome" => "failed" },
                                               error: { "class" => "Net::SMTPAuthenticationError", "message" => described_class::REPORT_ERRORS[:failed] })
      expect(row("report").attributes.to_json).not_to include("@")

      allow_any_instance_of(Mail::TestMailer).to receive(:deliver!).and_call_original
      tick("07:30", env: mail_on)

      expect(row("report")).to have_attributes(status: "done", attempts: 2, error: nil)
      expect(deliveries.size).to eq(1)
    end

    it "is never sent again by the daily run once a delivery broke off after it began" do
      finished!("stock_listings", "listings", "shop_stock")
      allow_any_instance_of(Mail::TestMailer).to receive(:deliver!).and_raise(Net::ReadTimeout)

      tick("06:30", env: mail_on)

      expect(row("report")).to have_attributes(status: "failed", attempts: DailyJobRun::MAX_ATTEMPTS, summary: { "outcome" => "unknown" })
      expect(row("report").error).to eq("class" => "Net::ReadTimeout", "message" => described_class::REPORT_ERRORS[:unknown])
      expect(DailyReport.sole).to have_attributes(status: "unknown", attempts: 1)

      allow_any_instance_of(Mail::TestMailer).to receive(:deliver!).and_call_original
      expect(Reports::Daily::Delivery).not_to receive(:new)
      tick("07:30", env: mail_on)

      expect(deliveries).to be_empty
      expect(DailyReport.sole).to have_attributes(status: "unknown", attempts: 1)
    end

    it "waits while another delivery holds the report's lock" do
      finished!("stock_listings", "listings", "shop_stock")

      other_session do |connection|
        connection.exec("SELECT pg_advisory_lock(#{Reports::Daily::Lock::NAMESPACE}, #{Reports::Daily::Lock::KEY})")
        expect(tick("06:30", env: mail_on)).not_to be_trouble
      end
      expect(row("report")).to have_attributes(status: "waiting", attempts: 0, summary: { "outcome" => "locked" })

      tick("07:30", env: mail_on)

      expect(row("report")).to have_attributes(status: "done", attempts: 1)
      expect(deliveries.size).to eq(1)
    end

    it "says that it was sent already when the old Scheduler entry sent it first" do
      finished!("stock_listings", "listings", "shop_stock")
      travel_to(at("06:30"))
      with_env(mail_on) { Reports::Daily::Delivery.new.call }

      tick("07:30", env: mail_on)

      expect(row("report")).to have_attributes(status: "done", summary: { "outcome" => "already_sent", "recipients" => 1 })
      expect(deliveries.size).to eq(1)
    end
  end

  describe "the shop's stock" do
    it "is read by queries only and recorded" do
      finished!("stock_listings", "listings")
      variant = shop_with_stock(1)

      tick("05:30", env: shop_on)

      expect(row("shop_stock")).to have_attributes(status: "done", summary: { "read" => 1, "recorded" => 1, "unknown" => 0, "not_stocked" => 0 })
      expect(variant.reload).to have_attributes(shop_available: 1, shop_read_via: "reading")
      expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq([ "query" ])
    end

    it "is not read without the shop's settings, and the report is still sent" do
      finished!("stock_listings", "listings")

      tick("05:30", env: mail_on)
      tick("06:30", env: mail_on)

      expect(row("shop_stock")).to have_attributes(status: "not_configured", attempts: 1, summary: {})
      expect(row("report").status).to eq("done")
      expect(deliveries.size).to eq(1)
      expect(a_request(:any, //)).not_to have_been_made
    end
  end

  # #110: a listing behind the kept stock that was not found is the one
  # thing the daily run reads more than once a day.
  describe "a listing behind the kept stock that was not found" do
    let(:check) { Stock::NotFoundCheck }

    def kept!(name)
      prepared = Imports::Intake.call(product(name))
      variant = create(:prepared_variant, prepared_product: prepared)
      variant.sources.create!(product_variant: product(name).variants.first, role: "base")
      link = prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{prepared.id}", origin: "created", linked_by: "owner@example.com")
      link.shop_variants.create!(
        prepared_variant: variant, shopify_variant_id: "gid://shopify/ProductVariant/#{variant.id}", inventory_item_id: "gid://shopify/InventoryItem/#{variant.id}",
        basis: "created", location_id: "gid://shopify/Location/11", managed_since: 1.week.ago, managed_by: "owner@example.com", purchases_count_from: 1.week.ago.to_date
      )
      variant
    end

    def gone!(name, status: 404) = stub_request(:get, fnc_url(name)).to_return(status: status, body: "Not found")
    def reread_runs = SyncRun.where(trigger: "daily_not_found").order(:id)

    # A run of another kind asked for the listing at that moment.
    def asked(name, time, day: today.iso8601)
      travel_to(at(time, day: day))
      Synchronization::Runner.new(supplier, mode: "refresh", trigger: "spec", options: { product_ids: [ product(name).id ], detail_limit: 1 }).call
      WebMock::RequestRegistry.instance.reset!
    end

    it "is read again every four hours, counts as gone the same day, and no job of the day is begun again for it" do
      variant = kept!("yagami")
      gone!("yagami")

      first = tick("03:30")

      expect(row("stock_listings").summary).to include("read" => 1, "failed" => 1)
      expect(first.not_found).to have_attributes(runs: [], open: 1)
      expect(product("yagami").consecutive_not_found).to eq(1)
      %w[04:30 05:30 06:30].each { |time| expect(tick(time).not_found.runs).to eq([]) }
      expect(reads("yagami")).to have_been_made.once

      second = tick("07:30")

      expect(second.ran).to eq([])
      expect(second).not_to be_trouble
      expect(second.not_found).to have_attributes(read: 1, back: 0, gone: 0)
      expect(product("yagami")).to have_attributes(consecutive_not_found: 2, delisted_at: nil)
      expect(Stock::Supply.new.of(variant)).to be_unknown
      %w[08:30 09:30 10:30].each { |time| tick(time) }
      expect(reads("yagami")).to have_been_made.twice

      third = tick("11:30")

      expect(third.not_found).to have_attributes(read: 1, gone: 1)
      expect(product("yagami")).to have_attributes(consecutive_not_found: 3, delisted_at: at("11:30"))
      expect(Stock::Supply.new.of(variant)).to be_closed
      %w[12:30 15:30 19:30 23:30].each { |time| expect(tick(time).not_found).to have_attributes(runs: [], open: 0) }
      expect(reads("yagami")).to have_been_made.times(3)
      expect(reread_runs.map { |run| [ run.mode, run.status, run.options["product_ids"] ] }).to eq([ [ "refresh", "partial", [ product("yagami").id ] ] ] * 2)
      expect(DailyJobRun.where(day: today).order(:id).pluck(:job, :attempts)).to eq([ [ "stock_listings", 1 ], [ "listings", 1 ], [ "shop_stock", 1 ], [ "report", 1 ] ])
      # It reads; the 0 is the scheduled run's to write.
      expect([ ShopPush.count, StockEntry.count, ActiveJob::Base.queue_adapter.enqueued_jobs.size ]).to eq([ 0, 0, 0 ])
    end

    it "is read at a tick at which no job is due yet, and at one after every job of the day ended" do
      kept!("yagami")
      gone!("yagami")
      asked("yagami", "20:30", day: (today - 1).iso8601)

      early = tick("00:30")

      expect(early).to have_attributes(rows: [], ran: [])
      expect(early.not_found).to have_attributes(read: 1)
      expect(DailyJobRun.count).to eq(0)
      expect(product("yagami").consecutive_not_found).to eq(2)

      finished!("stock_listings", "listings", "shop_stock", "report")

      expect(tick("04:30").not_found).to have_attributes(read: 1, gone: 1)
    end

    it "keeps the morning's jobs from a listing whose answer counted less than four hours ago" do
      kept!("yagami")
      Imports::Intake.call(product("ruri"))
      %w[yagami ruri messmer].each { |name| gone!(name) }
      asked("yagami", "21:30", day: (today - 1).iso8601)

      tick("01:30")
      expect(product("yagami")).to have_attributes(consecutive_not_found: 2, last_attempted_at: at("01:30"))
      asked("ruri", "02:00")
      asked("messmer", "02:00")

      tick("03:30")

      # The stock's job leaves yagami and ruri, the other listings' job messmer; ruri and messmer are no kept stock's.
      expect(states([ row("stock_listings"), row("listings") ])).to eq([ %w[stock_listings done], %w[listings done] ])
      expect(row("stock_listings").summary).to include("read" => 0)
      expect(row("listings").summary).to include("read" => 1)
      expect(reads("naruto_in_stock")).to have_been_made.once
      %w[yagami ruri messmer].each { |name| expect(reads(name)).not_to have_been_made }

      tick("04:30")
      expect(reads("yagami")).not_to have_been_made

      tick("05:30")
      expect(reads("yagami")).to have_been_made.once
      expect(product("yagami")).to have_attributes(consecutive_not_found: 3, delisted_at: at("05:30"))
      %w[ruri messmer].each { |name| expect(product(name).consecutive_not_found).to eq(1) }
      (6..23).each { |hour| tick(format("%02d:30", hour)) }
      %w[ruri messmer].each { |name| expect(reads(name)).not_to have_been_made }
    end

    it "does not spend the listings' batch on a listing whose answer would not count: the next in the rotation is read" do
      gone!("messmer")
      asked("messmer", "01:00")
      # First in the rotation: read longest ago.
      product("messmer").update_columns(last_scraped_at: at("01:00", day: "2027-01-12"))

      tick("03:30", env: { "REFRESH_BATCH_SIZE" => "1" })

      expect(row("listings").summary).to include("read" => 1)
      expect(reads("messmer")).not_to have_been_made
      expect(reads("ruri")).to have_been_made.once
      %w[naruto_in_stock yagami].each { |name| expect(reads(name)).not_to have_been_made }
    end

    it "is not read after a job of the day was refused" do
      kept!("yagami")
      prepared!("ruri")
      gone!("yagami")
      asked("yagami", "23:45", day: (today - 1).iso8601)
      stub_request(:get, fnc_url("ruri")).to_return(status: 403, body: "Forbidden")

      tick("03:30")

      expect(row("stock_listings")).to have_attributes(status: "blocked")
      WebMock::RequestRegistry.instance.reset!
      (4..23).each { |hour| expect(tick(format("%02d:30", hour)).not_found).to be_nil }
      expect(supplier_requests).not_to have_been_made
      expect(product("yagami").consecutive_not_found).to eq(1)
    end

    it "ends the day's supplier jobs with a refusal it meets, and the daily run sends the supplier nothing more that day" do
      kept!("yagami")
      gone!("yagami")
      asked("yagami", "20:30", day: (today - 1).iso8601)
      gone!("yagami", status: 403)

      refused = tick("00:30")

      expect(refused).to be_trouble
      expect(refused.not_found).to be_refused
      expect(reread_runs.sole.status).to eq("blocked")
      WebMock::RequestRegistry.instance.reset!
      gone!("yagami")

      expect(tick("01:30")).not_to be_trouble
      result = tick("03:30")

      expect(states(result.rows)).to eq([ %w[stock_listings blocked], %w[listings blocked] ])
      expect(row("stock_listings")).to have_attributes(attempts: 0, started_at: nil)
      expect(row("stock_listings").error["class"]).to eq("refused")
      (4..23).each { |hour| tick(format("%02d:30", hour)) }
      expect(supplier_requests).not_to have_been_made
      expect(reread_runs.count).to eq(1)

      # The next business day begins anew, once a synchronisation went through.
      create(:sync_run, supplier: supplier, mode: "incremental", trigger: "scheduler", status: "succeeded", started_at: at("00:00", day: (today + 1).iso8601))
      expect(tick("00:30", day: (today + 1).iso8601).not_found).to have_attributes(read: 1)
    end

    it "gets what is left of the tick's time, and is not begun with less than a minute of it" do
      finished!("stock_listings", "listings", "shop_stock", "report")
      travel_to(at("09:30"))
      given = []
      allow(check).to receive(:new).and_wrap_original { |original, **arguments| given << arguments[:max_runtime] && original.call(**arguments) }
      seconds = [ 1_000.0, 1_100.0 ]

      with_env("DAILY_MAX_RUNTIME_SECONDS" => "300") { described_class.new(clock: -> { seconds.length > 1 ? seconds.shift : seconds.first }).call }
      expect(given).to eq([ 200.0 ])

      seconds = [ 1_000.0, 1_240.0 ]
      with_env("DAILY_MAX_RUNTIME_SECONDS" => "300") { described_class.new(clock: -> { seconds.length > 1 ? seconds.shift : seconds.first }).call }
      expect(given).to eq([ 200.0, 60.0 ])

      seconds = [ 1_000.0, 1_241.0 ]
      result = with_env("DAILY_MAX_RUNTIME_SECONDS" => "300") { described_class.new(clock: -> { seconds.length > 1 ? seconds.shift : seconds.first }).call }
      expect(given).to eq([ 200.0, 60.0 ])
      expect(result.not_found).to be_nil
    end

    it "breaks no job when it crashes: the jobs are done, the error is logged by its class, and the tick is in trouble like one with a failed job" do
      allow(check).to receive(:new).and_raise(ActiveRecord::StatementInvalid, "a statement with a listing's address")
      events = []
      allow(EventLog).to receive(:error) { |event, **payload| events << [ event, payload ] }

      result = tick("03:30")

      expect(states(result.rows)).to eq([ %w[stock_listings done], %w[listings done] ])
      expect(result).to have_attributes(not_found: nil, not_found_error: "ActiveRecord::StatementInvalid")
      expect(result).to be_trouble
      expect(events).to eq([ [ "daily.crashed", { day: today.iso8601, job: "not_found", error: "ActiveRecord::StatementInvalid" } ] ])
      allow(check).to receive(:new).and_call_original
      expect(tick("04:30")).to have_attributes(not_found_error: nil, trouble?: false)
    end

    it "logs counts, and nothing while no such listing is open" do
      events = []
      allow(EventLog).to receive(:info) { |event, **payload| events << [ event, payload ] if event == "daily.not_found" }
      tick("03:30")
      expect(events).to eq([])

      kept!("yagami")
      gone!("yagami")
      asked("yagami", "04:00")
      tick("08:30")

      expect(events).to eq([ [ "daily.not_found", { day: today.iso8601, open: 1, asked: 1, read: 1, back: 0, gone: 0, requests: 1, holds: [], refused: false } ] ])
    end
  end

  it "does nothing while another tick holds the lock" do
    other_session do |connection|
      connection.exec("SELECT pg_advisory_lock(#{Daily::Lock::NAMESPACE}, #{Daily::Lock::KEY})")
      expect(tick("06:30", env: mail_on)).to have_attributes(locked: true, rows: [], ran: [], day: nil, not_found: nil)
    end

    expect(DailyJobRun.count).to eq(0)
    expect(a_request(:any, //)).not_to have_been_made
    expect(deliveries).to be_empty
  end

  it "writes nothing to a shop or to Seal, prepares nothing, asks no model and queues no job" do
    prepared!("yagami")
    shop_with_stock(2)
    count = -> { [ PreparedProduct, PreparedVariant, PreparedImage, ImportStep, ImportDecision, ImportRun, ShopPush, ShopPushRequest, StockEntry, AiRequest ].to_h { |model| [ model.name, model.count ] } }
    before = count.call
    clients = []
    allow(Shopify::Client).to receive(:new).and_wrap_original { |original, **options| clients << options.keys && original.call(**options) }
    expect(Seal::Client).not_to receive(:new)
    expect(Ai::Client).not_to receive(:new)
    expect(Imports::Pipeline).not_to receive(:new)

    %w[03:30 04:30 05:30 06:30 07:30].each { |time| tick(time, env: mail_on.merge(shop_on)) }

    expect(states(DailyJobRun.where(day: today).order(:id))).to eq([ %w[stock_listings done], %w[listings done], %w[shop_stock done], %w[report done] ])
    expect(count.call).to eq(before)
    expect(clients).to eq([ [] ])
    expect(ActiveJob::Base.queue_adapter.enqueued_jobs).to be_empty
    expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq([ "query" ])
    expect(a_request(:any, /openai\.com/)).not_to have_been_made
  end

  it "is started by its task alone: no job, no recurring task and no other class calls it" do
    callers = Rails.root.glob("{app,config,lib}/**/*.{rb,rake,yml}").select { |path| File.read(path).match?(/Daily::Run\s*\.\s*new/) }
    expect(callers.map { |path| path.relative_path_from(Rails.root).to_s }).to eq([ "lib/tasks/daily.rake" ])
    expect(Rails.root.glob("app/jobs/**/*.rb").select { |path| File.read(path).match?(/Daily::|Reports::Daily::Delivery/) }).to eq([])
    expect(File.read(Rails.root.join("config/recurring.yml"))).not_to match(/daily|report|stock|refresh/i)
  end
end
