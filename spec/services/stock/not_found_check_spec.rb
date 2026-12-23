require "rails_helper"

# A listing behind the kept stock whose page was not found is read again the
# same day, hours apart, until it is found or counts as gone (#110). The
# threshold is the synchronisation's: this check only adds readings.
RSpec.describe Stock::NotFoundCheck do
  let(:zone) { FeedSettings.business_time_zone }
  let!(:supplier) { create(:fnc_supplier) }
  let(:fixtures) { %w[ruri naruto_in_stock yagami messmer] }

  before do
    travel_to(at("01:00", day: "2027-01-14"))
    stub_fnc_robots
    stub_fnc_catalog_pages([ fixtures ])
    fixtures.each { |name| stub_fnc_product(name) }
    Synchronization::Runner.new(supplier, mode: "incremental", trigger: "spec").call
    WebMock::RequestRegistry.instance.reset!
  end

  after { travel_back }

  # A moment on the shop's clock, 15 January 2027 unless another day is given.
  def at(local, day: "2027-01-15") = zone.parse("#{day} #{local}")
  def product(name) = supplier.products.find_by!(external_id: fnc_id(name))
  def reads(name) = a_request(:get, fnc_url(name))
  def supplier_requests = a_request(:any, /fanaticanimestore\.com/)
  def gone!(name, status: 404) = stub_request(:get, fnc_url(name)).to_return(status: status, body: "Not found")
  def own_runs = SyncRun.where(trigger: described_class::TRIGGER).order(:id)

  # A variant of the listing whose stock the import keeps.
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

  # Any other run of the synchronisation asks for the listings: the
  # morning's job, a refresh by hand.
  def asked(*names, time:, day: "2027-01-15")
    travel_to(at(time, day: day))
    Synchronization::Runner.new(supplier, mode: "refresh", trigger: "spec", options: { product_ids: names.map { |name| product(name).id }, detail_limit: names.size }).call
  end

  def check(time, day: "2027-01-15")
    travel_to(at(time, day: day))
    described_class.new.call
  end

  it "holds the numbers the plan chose: four hours, ten readings a day, more than five at once" do
    expect([ described_class::GAP, described_class::PER_DAY, described_class::MANY ]).to eq([ 4.hours, 10, 5 ])
    # No fewer answers than before: the threshold and its minimum are the synchronisation's.
    expect(FeedSettings.not_found_threshold).to eq(3)
    expect(FeedSettings::Registry["NOT_FOUND_THRESHOLD"].accepts).to eq(2..20)
  end

  it "reads the listing again four hours after its last request, not a minute earlier, through a refresh of the synchronisation" do
    kept!("yagami")
    gone!("yagami")
    asked("yagami", time: "03:30")
    WebMock::RequestRegistry.instance.reset!

    early = check("07:29")

    expect(early.runs).to eq([])
    expect(early.standings.sole).to have_attributes(open: [ product("yagami").id ], due: [], read: 0, hold: nil)
    expect(supplier_requests).not_to have_been_made

    result = check("07:30")

    expect(result.runs.sole).to have_attributes(mode: "refresh", trigger: "daily_not_found", status: "partial", products_failed: 1, requests_count: 1,
                                                options: { "product_ids" => [ product("yagami").id ], "detail_limit" => 1 })
    expect(result).to have_attributes(read: 1, back: 0, gone: 0, requests: 1, open: 1, holds: [])
    expect(result).not_to be_refused
    expect(reads("yagami")).to have_been_made.once
    expect(product("yagami")).to have_attributes(consecutive_not_found: 2, delisted_at: nil, last_attempted_at: at("07:30"))
    # The other listings are nobody's to read here.
    expect(supplier_requests).to have_been_made.once
  end

  it "brings a listing that is gone to the threshold on its first day, and the stock rule then says closed" do
    variant = kept!("yagami")
    gone!("yagami")
    asked("yagami", time: "03:30")

    expect(Stock::Supply.new.of(variant)).to be_unknown
    check("07:30")
    expect(Stock::Supply.new.of(variant)).to be_unknown
    expect(check("09:30").runs).to eq([])
    result = check("11:30")

    expect(result).to have_attributes(read: 1, gone: 1)
    expect(product("yagami")).to have_attributes(consecutive_not_found: 3, delisted_at: at("11:30"), availability: "discontinued")
    expect(Stock::Supply.new.of(variant)).to be_closed
    # Gone is not asked again: nothing reads a gone listing.
    expect(check("15:30")).to have_attributes(runs: [], standings: [])
    expect(reads("yagami")).to have_been_made.times(3)
  end

  it "takes the threshold as the synchronisation has it: with five, the fourth and fifth answer follow four hours apart" do
    kept!("yagami")
    gone!("yagami")

    with_env("NOT_FOUND_THRESHOLD" => "5") do
      asked("yagami", time: "03:30")
      %w[07:30 11:30 15:30].each { |time| check(time) }

      expect(product("yagami")).to have_attributes(consecutive_not_found: 4, delisted_at: nil)
      check("19:30")
      expect(product("yagami")).to have_attributes(consecutive_not_found: 5, delisted_at: at("19:30"))
    end
  end

  it "ends with a listing that is found again: its count begins anew" do
    variant = kept!("yagami")
    gone!("yagami")
    asked("yagami", time: "03:30")
    stub_fnc_product("yagami")

    result = check("07:30")

    expect(result).to have_attributes(read: 1, back: 1, gone: 0)
    expect(product("yagami")).to have_attributes(consecutive_not_found: 0, last_error: nil, last_scraped_at: at("07:30"))
    expect(Stock::Supply.new.of(variant)).not_to be_unknown
    expect(check("11:30")).to have_attributes(runs: [], standings: [])
  end

  it "asks again only after \"not found\": a timeout, a server error and a page that cannot be read wait for the morning's job" do
    %w[ruri yagami messmer].each { |name| kept!(name) }
    stub_request(:get, fnc_url("ruri")).to_timeout
    stub_request(:get, fnc_url("yagami")).to_return(status: 503, body: "Unavailable")
    # Not found first, and a server error at the latest reading: the last answer decides.
    gone!("messmer")
    asked("messmer", time: "01:00")
    stub_request(:get, fnc_url("messmer")).to_return(status: 500, body: "Error")
    asked("ruri", "yagami", "messmer", time: "03:30")
    WebMock::RequestRegistry.instance.reset!

    expect(supplier.products.where("consecutive_failures > 0").count).to eq(3)
    expect(product("messmer")).to have_attributes(consecutive_not_found: 1, last_error: include("class" => "Http::StatusError", "status" => 500))
    expect(check("09:30")).to have_attributes(runs: [], standings: [])
    expect(supplier_requests).not_to have_been_made
  end

  # The catalog scan sets the count back when it sees the listing (CatalogSync).
  it "does not ask again once the catalog showed the listing: its count is back at 0" do
    kept!("yagami")
    gone!("yagami")
    asked("yagami", time: "03:30")
    product("yagami").update_columns(consecutive_not_found: 0)
    WebMock::RequestRegistry.instance.reset!

    expect(check("09:30")).to have_attributes(runs: [], standings: [])
    expect(supplier_requests).not_to have_been_made
  end

  it "asks about 410 as about 404" do
    kept!("yagami")
    gone!("yagami", status: 410)
    asked("yagami", time: "03:30")

    expect(check("07:30")).to have_attributes(read: 1)
    expect(product("yagami").consecutive_not_found).to eq(2)
  end

  it "leaves a listing alone that no kept stock is behind: prepared only, or not prepared" do
    Imports::Intake.call(product("ruri"))
    %w[ruri naruto_in_stock].each { |name| gone!(name) }
    asked("ruri", "naruto_in_stock", time: "03:30")
    WebMock::RequestRegistry.instance.reset!

    expect(check("09:30")).to have_attributes(runs: [], standings: [])
    expect(supplier_requests).not_to have_been_made
    expect(product("ruri").consecutive_not_found).to eq(1)
  end

  it "counts the hours from the last request, whoever sent it" do
    kept!("yagami")
    gone!("yagami")
    asked("yagami", time: "03:30")
    asked("yagami", time: "06:00")

    expect(check("09:59").runs).to eq([])
    expect(check("10:00")).to have_attributes(read: 1)
    expect(reads("yagami")).to have_been_made.times(3)
  end

  it "reads at most ten listings a business day, those asked longest ago first, and goes on the next day" do
    fixtures.each do |name|
      kept!(name)
      gone!(name)
    end
    order = fixtures.map { |name| product(name).id }

    with_env("NOT_FOUND_THRESHOLD" => "20") do
      fixtures.each_with_index { |name, index| asked(name, time: "00:0#{index}") }
      expect(check("04:10")).to have_attributes(read: 4)
      expect(check("08:10")).to have_attributes(read: 4)

      third = check("12:10")

      expect(third.standings.sole).to have_attributes(read: 8, left: 2, hold: nil, due: order)
      expect(third.runs.sole.options["product_ids"]).to eq(order.first(2))
      expect(third).to have_attributes(read: 2)

      WebMock::RequestRegistry.instance.reset!
      fourth = check("16:10")

      expect(fourth.runs).to eq([])
      expect(fourth.standings.sole).to have_attributes(read: 10, left: 0, hold: :limit)
      expect(fourth.standings.sole.detail).to eq("4 listings behind the stock answered \"not found\"; the day's 10 further readings are used up: the next are tomorrow's")
      expect(check("23:59").runs).to eq([])
      expect(supplier_requests).not_to have_been_made
      expect(own_runs.sum(:products_failed)).to eq(10)

      # A new business day begins at midnight on the shop's clock.
      expect(check("00:00", day: "2027-01-16")).to have_attributes(read: 4)
    end
  end

  it "counts a reading towards the day's limit whatever it came to, and no run of another kind" do
    kept!("yagami")
    gone!("yagami")
    stub_const("#{described_class}::PER_DAY", 1)
    asked("yagami", time: "01:00")
    asked("yagami", time: "02:00")
    stub_fnc_product("yagami")

    expect(check("06:00")).to have_attributes(read: 1, back: 1)

    gone!("yagami")
    asked("yagami", time: "07:00")

    expect(check("11:00").standings.sole).to have_attributes(read: 1, hold: :limit)
  end

  it "reads none again while more than five are open at once, and reads them once fewer are" do
    stub_const("#{described_class}::MANY", 2)
    %w[ruri yagami messmer].each do |name|
      kept!(name)
      gone!(name)
    end
    asked("ruri", "yagami", "messmer", time: "03:30")
    WebMock::RequestRegistry.instance.reset!

    held = check("09:30")

    expect(held.runs).to eq([])
    expect(held).to have_attributes(open: 3, holds: [ :many ])
    expect(held.standings.sole).to have_attributes(hold: :many, to_read: [], due: %w[ruri yagami messmer].map { |name| product(name).id })
    expect(supplier_requests).not_to have_been_made
    expect(supplier.products.pluck(:consecutive_not_found).sort).to eq([ 0, 1, 1, 1 ])

    # The morning's job reads each once a day, as before, and finds one again.
    stub_fnc_product("ruri")
    asked("ruri", time: "03:30", day: "2027-01-16")

    expect(check("09:30", day: "2027-01-16")).to have_attributes(read: 2, open: 2, holds: [])
  end

  it "says of a hold why, in counts, and of no hold what stands" do
    stub_const("#{described_class}::MANY", 1)
    %w[ruri yagami].each do |name|
      kept!(name)
      gone!(name)
    end
    asked("ruri", time: "03:30")

    expect(check("04:00").standings.sole.detail).to eq("1 listing behind the stock answered \"not found\": read again 4 hours after the last request (0 due), 0 of 10 further readings today")

    asked("yagami", time: "04:30")

    expect(check("05:00").standings.sole.detail).to eq(
      "2 listings behind the stock answered \"not found\"; more than 5 at once, which points to an outage or a change at the supplier: " \
      "none is read again, each is read once a day as before"
    )
  end

  describe "after a refusal by the supplier" do
    before do
      kept!("yagami")
      gone!("yagami")
      asked("yagami", time: "01:00")
    end

    it "stops at a refusal it meets, says so, and asks nothing more that day" do
      gone!("yagami", status: 403)

      result = check("05:00")

      expect(result).to be_refused
      expect(result.runs.sole).to have_attributes(status: "blocked", trigger: "daily_not_found")
      expect(described_class.refused_since?(at("00:00"))).to be(true)
      expect(described_class.refused_since?(at("05:01"))).to be(false)
      expect(product("yagami").consecutive_not_found).to eq(1)
      WebMock::RequestRegistry.instance.reset!
      gone!("yagami")

      later = check("12:00")

      expect(later.runs).to eq([])
      expect(later.standings.sole).to have_attributes(hold: :refused)
      expect(later.standings.sole.detail).to end_with("the supplier refused a synchronisation: none is read again today, and none before a later one went through")
      expect(supplier_requests).not_to have_been_made
    end

    it "asks nothing on a day on which a run of another kind was refused, also where a later run went through" do
      travel_to(at("02:00"))
      refused = supplier.sync_runs.create!(mode: "incremental", trigger: "scheduler", status: "blocked", started_at: at("02:00"), finished_at: at("02:00"),
                                           error_summary: [ { "scope" => "catalog", "type" => "Http::BlockedError", "status" => 403, "message" => "refused" } ])
      supplier.sync_runs.create!(mode: "incremental", trigger: "scheduler", status: "succeeded", started_at: at("03:00"), finished_at: at("03:00"))
      WebMock::RequestRegistry.instance.reset!

      expect(check("06:00").standings.sole.hold).to eq(:refused)
      expect(supplier_requests).not_to have_been_made

      refused.update_columns(started_at: at("23:00", day: "2027-01-14"))

      expect(check("06:00")).to have_attributes(read: 1)
    end

    it "takes too many requests (429) for a refusal as well" do
      supplier.sync_runs.create!(mode: "refresh", trigger: "daily", status: "partial", started_at: at("03:30"), finished_at: at("03:30"),
                                 error_summary: [ { "scope" => "product", "type" => "Http::RateLimitedError", "status" => 429, "message" => "slow down" } ])

      expect(check("06:00").standings.sole.hold).to eq(:refused)
    end

    it "asks nothing while the supplier's last run was refused, on a new day too" do
      supplier.sync_runs.create!(mode: "incremental", trigger: "scheduler", status: "blocked", started_at: at("23:00"), finished_at: at("23:00"),
                                 error_summary: [ { "scope" => "catalog", "type" => "Http::BlockedError", "status" => 403, "message" => "refused" } ])
      WebMock::RequestRegistry.instance.reset!

      expect(check("00:30", day: "2027-01-16").standings.sole.hold).to eq(:refused)
      expect(supplier_requests).not_to have_been_made

      # A run that found the lock taken says nothing about the supplier.
      supplier.sync_runs.create!(mode: "incremental", trigger: "scheduler", status: "skipped", started_at: at("01:00", day: "2027-01-16"), finished_at: at("01:00", day: "2027-01-16"))
      expect(check("01:30", day: "2027-01-16").standings.sole.hold).to eq(:refused)

      supplier.sync_runs.create!(mode: "incremental", trigger: "scheduler", status: "succeeded", started_at: at("02:00", day: "2027-01-16"), finished_at: at("02:00", day: "2027-01-16"))
      expect(check("02:30", day: "2027-01-16")).to have_attributes(read: 1)
    end
  end

  it "reads nothing while another synchronisation holds the supplier's lock, and reads at the next call" do
    kept!("yagami")
    gone!("yagami")
    asked("yagami", time: "03:30")
    WebMock::RequestRegistry.instance.reset!
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    connection = PG.connect({ dbname: config[:database], host: config[:host], port: config[:port], user: config[:username], password: config[:password] }.compact)
    connection.exec("SELECT pg_advisory_lock(#{Synchronization::Lock::NAMESPACE}, #{supplier.id})")

    result = check("07:30")
    # Released by a statement: a closed connection lets go of its lock a moment later.
    connection.exec("SELECT pg_advisory_unlock(#{Synchronization::Lock::NAMESPACE}, #{supplier.id})")
    connection.close

    expect(result.runs.sole.status).to eq("skipped")
    expect(result).to have_attributes(read: 0, requests: 0)
    expect(supplier_requests).not_to have_been_made
    # A run that read nothing takes nothing of the day's limit.
    expect(check("08:30")).to have_attributes(read: 1)
    expect(check("08:30").standings.sole.read).to eq(1)
  end

  it "leaves the listings of a supplier that is switched off alone" do
    kept!("yagami")
    gone!("yagami")
    asked("yagami", time: "03:30")
    supplier.update!(active: false)
    WebMock::RequestRegistry.instance.reset!

    expect(check("09:30")).to have_attributes(runs: [], standings: [])
    expect(supplier_requests).not_to have_been_made
  end

  it "holds, limits and counts per supplier" do
    stub_const("#{described_class}::MANY", 1)
    kept!("yagami")
    kept!("ruri")
    other = create(:supplier)
    product("ruri").update_columns(supplier_id: other.id)
    travel_to(at("03:30"))
    error = { "class" => "Http::NotFoundError", "message" => "not found", "status" => 404 }
    Product.where(id: [ product_id = supplier.products.find_by!(external_id: fnc_id("yagami")).id, other.products.sole.id ])
           .update_all(consecutive_not_found: 1, consecutive_failures: 1, last_attempted_at: at("03:30"), last_error: error)

    standings = described_class.new(now: at("09:30")).standings

    expect(standings.map { |standing| [ standing.supplier, standing.open.size, standing.hold ] }).to contain_exactly([ supplier, 1, nil ], [ other, 1, nil ])
    expect(standings.find { |standing| standing.supplier == supplier }.to_read).to eq([ product_id ])
  end

  it "shares max_runtime among the runners, each given what is left, never no limit" do
    standing = ->(of) { described_class::Standing.new(supplier: of, open: [ 1 ], due: [ 1 ], read: 0, hold: nil) }
    allow_any_instance_of(described_class).to receive(:standings).and_return([ standing.call(supplier), standing.call(create(:supplier)) ])
    clock = [ 50.0 ]
    allow(Process).to receive(:clock_gettime).and_wrap_original do |original, *arguments|
      arguments == [ Process::CLOCK_MONOTONIC ] ? clock.first : original.call(*arguments)
    end
    given = []
    allow(Synchronization::Runner).to receive(:new) do |_supplier, **arguments|
      given << arguments[:options][:max_runtime]
      runner = double("runner")
      allow(runner).to receive(:call) { clock[0] += 400 }
      runner
    end

    described_class.new(max_runtime: 300).call

    expect(given).to eq([ 300, Stock::SupplierCheck::MIN_RUNTIME ])
  end

  it "writes nothing to the shop, asks no model, prepares nothing and queues no job, also when the listing counts as gone" do
    kept!("yagami")
    gone!("yagami")
    asked("yagami", time: "01:00")
    asked("yagami", time: "02:00")
    count = -> { [ PreparedProduct, PreparedVariant, ImportStep, ImportDecision, ShopPush, ShopPushRequest, StockEntry, AiRequest, ShopVariant ].to_h { |model| [ model.name, model.count ] } }
    before = count.call
    expect(Shopify::Client).not_to receive(:new)
    expect(Seal::Client).not_to receive(:new)
    expect(Ai::Client).not_to receive(:new)
    expect(Imports::Pipeline).not_to receive(:new)

    expect(check("06:00")).to have_attributes(gone: 1)

    expect(count.call).to eq(before)
    expect(ActiveJob::Base.queue_adapter.enqueued_jobs).to be_empty
  end

  it "is called by the daily run alone, and nothing else uses its trigger: no task, no job, no recurring task" do
    sources = Rails.root.glob("{app,config,lib}/**/*.{rb,rake,yml}").to_h { |path| [ path.relative_path_from(Rails.root).to_s, File.read(path) ] }

    users = sources.except("app/services/stock/not_found_check.rb").select { |_, text| text.match?(/NotFoundCheck\s*\.\s*new/) }

    # The daily run calls it; the status reads where it stands, from the database.
    expect(users.keys).to eq([ "app/services/daily/run.rb", "app/services/daily/status.rb" ])
    expect(users.values.flat_map { |text| text.scan(/NotFoundCheck\s*\.\s*new(?:\([^)]*\))?\s*\.\s*(\w+)/).flatten }).to eq(%w[call standings])
    expect(sources.select { |_, text| text.include?("daily_not_found") }.keys).to eq([ "app/services/stock/not_found_check.rb" ])
    expect(File.read(Rails.root.join("config/recurring.yml"))).not_to match(/not_found/i)
  end

  describe "what the other readings on a schedule leave alone" do
    it "keeps the stock's check from a listing that answered \"not found\" less than four hours ago, and from no other" do
      %w[ruri yagami messmer].each { |name| kept!(name) }
      gone!("yagami")
      stub_request(:get, fnc_url("messmer")).to_return(status: 500, body: "Error")
      asked("yagami", "messmer", time: "01:00")
      supplier.products.update_all(last_scraped_at: at("01:00", day: "2027-01-13"))

      travel_to(at("04:59"))
      expect(Stock::SupplierCheck.new(trigger: "spec").due).to eq([ product("ruri"), product("messmer") ])

      travel_to(at("05:00"))
      expect(Stock::SupplierCheck.new(trigger: "spec").due).to eq([ product("ruri"), product("yagami"), product("messmer") ])
    end

    it "gives a scope without those listings" do
      gone!("yagami")
      asked("yagami", time: "01:00")

      expect(described_class.not_asked_recently(supplier.products, at("04:59")).count).to eq(3)
      expect(described_class.not_asked_recently(supplier.products, at("05:00")).count).to eq(4)
    end
  end
end
