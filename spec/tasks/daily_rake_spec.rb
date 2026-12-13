require "rails_helper"
require "rake"
# The transport is stubbed before Action Mailer may have loaded it.
require "mail"

# daily:run does what is due and open of the business day's jobs and prints
# one line per job, in local time; a job that failed or was refused in this
# tick ends it with status 1.
RSpec.describe "rake daily:run" do
  let(:berlin) { ActiveSupport::TimeZone["Europe/Berlin"] }
  let!(:supplier) { create(:fnc_supplier) }

  before(:all) do
    Rake.application = Rake::Application.new
    Rails.application.load_tasks
  end

  after { travel_back }

  # The output, and the SystemExit the task raised, if any.
  def run_task(local, env = {}, day: "2027-01-15")
    travel_to(berlin.parse("#{day} #{local}"))
    output = StringIO.new
    original_stdout = $stdout
    $stdout = output
    exit_status = nil
    with_env(env) do
      Rake::Task["daily:run"].reenable
      Rake::Task["daily:run"].invoke
    rescue SystemExit => e
      exit_status = e.status
    end
    [ output.string, exit_status ]
  ensure
    $stdout = original_stdout
  end

  it "prints one line per job of the day, in local time with the zone's name" do
    output, status = run_task("03:29")

    expect(output).to eq(<<~TEXT)
      Daily run of 15.01.2027, report at 06:30 (Europe/Berlin):
        stock_listings 03:30  not due
        listings       03:30  not due
        shop_stock     05:30  not due
        report         06:30  not due
    TEXT
    expect(status).to be_nil

    output, = run_task("06:30", { "SMTP_ADDRESS" => "smtp.example.com", "REPORT_TO" => "owner@example.com" })

    expect(output).to eq(<<~TEXT)
      Daily run of 15.01.2027, report at 06:30 (Europe/Berlin):
        stock_listings 03:30  done           read=0 updated=0 unchanged=0 failed=0 requests=0
        listings       03:30  done           read=0 updated=0 unchanged=0 failed=0 requests=0
        shop_stock     05:30  not configured the shop's settings are missing (docs/SHOPIFY.md)
        report         06:30  done           sent to 1 recipient
    TEXT
    expect(output).not_to include("@")
  end

  it "says in summer and on another REPORT_TIME what the times are on the shop's clock" do
    output, = run_task("08:00", { "REPORT_TIME" => "07:15" }, day: "2027-07-15")

    expect(output.lines.first).to eq("Daily run of 15.07.2027, report at 07:15 (Europe/Berlin):\n")
    expect(output).to include("  stock_listings 04:15  done", "  shop_stock     06:15  not configured", "  report         07:15  done           stored; not sent: no valid address in REPORT_TO")
  end

  it "ends with status 1 when a job failed or was refused in this tick, and not at the next tick" do
    listing = create(:product, :published, supplier: supplier, source_url: "https://www.fanaticanimestore.com/product-1/", last_scraped_at: 2.days.ago)
    stub_fnc_robots
    stub_request(:get, listing.source_url).to_return(status: 403, body: "Forbidden")

    output, status = run_task("03:30")

    expect(status).to eq(1)
    expect(output).to include(
      "  stock_listings 03:30  done           read=0 updated=0 unchanged=0 failed=0 requests=0",
      "  listings       03:30  blocked        Http::BlockedError: The supplier refused (HTTP 403): the daily run reads nothing more today."
    )

    output, status = run_task("04:30")
    expect(status).to be_nil
    expect(output).to include("  listings       03:30  blocked")
  end

  it "says how far a job got that goes on at the next tick, and why" do
    DailyJobRun.create!(day: Date.new(2027, 1, 15), job: "stock_listings", status: "done", due_at: berlin.parse("2027-01-15 03:30"), attempts: 1,
                        started_at: berlin.parse("2027-01-15 03:30"), finished_at: berlin.parse("2027-01-15 03:40"))
    create(:product, :published, supplier: supplier, last_scraped_at: 2.days.ago)
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    connection = PG.connect({ dbname: config[:database], host: config[:host], port: config[:port], user: config[:username], password: config[:password] }.compact)
    connection.exec("SELECT pg_advisory_lock(#{Synchronization::Lock::NAMESPACE}, #{supplier.id})")

    output, status = run_task("03:30")

    expect(status).to be_nil
    expect(output).to include("  listings       03:30  waiting        read=0 updated=0 unchanged=0 failed=0 requests=0; the supplier's lock was taken (another synchronisation): the next tick goes on")
  ensure
    connection&.close
  end

  it "does nothing while another tick runs, and says so" do
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    connection = PG.connect({ dbname: config[:database], host: config[:host], port: config[:port], user: config[:username], password: config[:password] }.compact)
    connection.exec("SELECT pg_advisory_lock(#{Daily::Lock::NAMESPACE}, #{Daily::Lock::KEY})")

    output, status = run_task("06:30")

    expect(output).to eq("Another tick of the daily run is running: nothing was done.\n")
    expect(status).to be_nil
    expect(DailyJobRun.count).to eq(0)
  ensure
    connection&.close
  end
end
