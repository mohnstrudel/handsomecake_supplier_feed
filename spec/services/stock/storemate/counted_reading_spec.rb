require "rails_helper"
require "rake"

# What the task and the button do (#21): the shop's numbers first, then
# StoreMate, then the count, against the stand-ins of both. And that the
# counts change nothing but the comparison.
RSpec.describe Stock::Storemate::CountedReading do
  let!(:supplier) { create(:fnc_supplier) }
  let(:now) { Time.utc(2026, 12, 25, 10) }
  let(:shop_env) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN } }
  let(:env) { StoremateApiHelpers::API_ENV.merge(shop_env) }

  around { |example| travel_to(now) { with_env(env) { example.run } } }

  before do
    decide_warehouses
    @products = waiting_products({ "Juna" => { "juna" => 4 }, "Tavi" => { "tavi-r" => 1, "tavi-d" => 1 } }, supplier: supplier)
    read_waiting
    take_over(*@products.values, own: { "juna" => 4 })
    travel 1.hour
  end

  attr_reader :shop

  def juna = variant_of("juna")
  def has(free: 4, **more) = storemate_has(juna, free: free, **more)
  # StoreMate says this, and is read as the task reads it.
  def read(**answer)
    stub_storemate(answer.key?(:units) ? api_answer(**answer) : answer)
    described_class.new.call
  end
  def own = StoremateCount.order(:id).group_by(&:shop_variant_id).to_h { |id, counts| [ ShopVariant.find(id).sku, counts.last.own ] }

  it "reads the shop before StoreMate and counts every variant the import keeps" do
    Stock::Reconciliation.new(client: shopify_client).call
    travel 1.hour
    shop.sell("juna")
    shopify_requests.clear
    asked = []
    WebMock.after_request { |request, _| asked << (request.uri.host == StoremateApiHelpers::API_HOST ? "StoreMate" : Shopify::Document.name(JSON.parse(request.body)["query"])) }
    result = read(**has)

    expect(asked).to eq(%w[StockLevels StoreMate])
    expect(shop.mutations).to be_empty
    expect(juna.shop_available).to eq(3)
    expect(result.reading.status).to eq("stored")
    expect(own["juna"]).to eq(3)
    expect(result.counts).to eq("Own units by StoreMate: 3 of 3 variants the app keeps counted, 3 changed, 0 in doubt. They are only shown: no stock moves by them.")
    expect(own).to include("tavi-r" => 0, "tavi-d" => 0)
  ensure
    WebMock.reset_callbacks
  end

  it "keeps the reading and changes no count where the shop cannot be read" do
    read(**has(free: 5))
    before = StoremateCount.all.map(&:attributes)
    travel 1.hour
    shop.respond("StockLevels", status: 500, body: "")
    result = read(**has(free: 6))

    expect(result.reading.status).to eq("stored")
    expect(result.counts).to eq("The shop's numbers could not be read, so no count of your own units changed.")
    expect(StoremateUpload.reading.summary).to include("units" => 6)
    expect(StoremateCount.all.map(&:attributes)).to eq(before)
    expect(Stock::Storemate::Comparison.new.then { |comparison| comparison.rows(comparison.list("different")) }.map(&:waits).uniq).to eq([ :not_counted_yet ])
  end

  it "leaves out a variant the shop does not state a number of" do
    shop.products.values.flat_map { |product| product["variants"]["nodes"] }.detect { |variant| variant["sku"] == "tavi-d" }["stock"] = []
    read(**has)
    expect(own.keys).to contain_exactly("juna", "tavi-r")

    # One counted before keeps its count as it is.
    travel 1.hour
    juna_node = shop.products.values.flat_map { |product| product["variants"]["nodes"] }.detect { |variant| variant["sku"] == "juna" }
    juna_node["stock"] = []
    read(**has)
    expect(variant_of("tavi-r").storemate_counts.sole.counted_at).to eq(Time.current)
    expect(juna.storemate_counts.sole.counted_at).to eq(1.hour.ago)
  end

  it "counts no reading that waits, was left alone or refused, and the kept one again once StoreMate is back at it" do
    read(**has)
    first = juna.storemate_counts.sole
    travel 1.hour
    expect(read(**has(free: 9)).then { |found| [ found.reading.status, found.counts ] }).to eq([ "waiting", nil ])
    travel 1.hour
    Stock::Storemate::Reading.new.leave(StoremateUpload.waiting.id, by: "owner@example.com")
    expect(read(**has(free: 9)).then { |found| [ found.reading.status, found.counts ] }).to eq([ "left", nil ])
    expect(read(status: 500, body: "").then { |found| [ found.reading.status, found.counts ] }).to eq([ "refused", nil ])
    expect(juna.storemate_counts.reload.map(&:attributes)).to eq([ first.attributes ])

    travel 1.hour
    expect(read(**has).counts).to include("3 of 3 variants the app keeps counted, 0 changed")
    expect(juna.storemate_counts.reload.sole).to have_attributes(id: first.id, counted_at: Time.current)
  end

  describe "a person's word on the reading that waits" do
    def use = described_class.new.use(StoremateUpload.waiting.id, by: "owner@example.com")
    def waits(sku) = compared(variant_of(sku)).waits

    it "counts it at once and asks the shop nothing: the shop was read right before it" do
      read(**has)
      travel 1.hour
      shop.sell("juna")
      read(**has(free: 9))
      expect(own["juna"]).to eq(4)
      travel 30.minutes
      asked = shopify_requests.size

      expect(use.counts).to start_with("Own units by StoreMate: 3 of 3 variants the app keeps counted, 1 changed")
      expect(own["juna"]).to eq(8)
      expect(shopify_requests.size).to eq(asked)
      expect(waits("juna")).to be_nil
      expect(described_class.new.use(0, by: "owner@example.com")).to be_nil
    end

    # Whether StoreMate loaded the sales again in between or not.
    [ 0, 1 ].each do |hours|
      it "leaves the count where the shop could not be read since, and says so (StoreMate's sales #{hours} hours later)" do
        read(**has)
        before = StoremateCount.all.map(&:attributes)
        known = StoremateUpload.reading.sales_known_until + hours.hours
        travel 1.hour
        shop.respond("StockLevels", status: 500, body: "")
        # A number of the shop since then, for one of them.
        ShopVariant.where.not(sku: "tavi-r").update_all(shop_read_at: 90.minutes.ago)
        ShopVariant.where(sku: "tavi-r").update_all(shop_read_at: Time.current)
        stub_storemate(api_answer(**has(free: 9), shopify_sales_synced_at: known.iso8601))
        described_class.new.call
        travel 10.minutes

        expect(use.counts).to include("1 of 3 variants the app keeps counted")
        expect(own["juna"]).to eq(4)
        expect(juna.storemate_counts.map(&:attributes)).to eq(before.select { |count| count["shop_variant_id"] == juna.id })
        expect([ waits("juna"), waits("tavi-r") ]).to eq([ :not_counted_yet, nil ])
      end
    end
  end

  it "asks neither where the reading is off, and not the shop while another reading runs or no variant is kept" do
    with_env("STOREMATE_READING" => "false") { expect(described_class.new.call.reading.status).to eq("off") }
    other_session do |connection|
      connection.exec("SELECT pg_advisory_lock(#{Stock::Storemate::ReadingLock::NAMESPACE}, #{Stock::Storemate::ReadingLock::KEY})")
      with_environment(env) { expect(described_class.new.call).to have_attributes(reading: have_attributes(status: "busy"), counts: nil) }
    end
    ShopVariant.find_each(&:given_back!)
    with_environment(env) { expect(read(**has).counts).to be_nil }
    expect(shopify_requests.count { |body| Shopify::Document.name(body["query"]) == "StockLevels" }).to eq(1)
  end

  it "keeps the reading where the count fails, and names the error by its class" do
    allow(Stock::Storemate::Counts).to receive(:new).and_raise(ArgumentError, "Canary")
    result = read(**has)
    expect(result.counts).to eq("The own units could not be counted (ArgumentError). StoreMate's reading is kept.")
    expect(StoremateUpload.reading).to be_present
  end

  # Whatever StoreMate says: the rule, what is due, a dry run, the numbers and the proposals are what they were.
  it "changes no decision, no dry run and no number outside the comparison" do
    Stock::Reconciliation.new(client: shopify_client).call
    travel 1.hour
    shop.sell("juna")
    Stock::Reconciliation.new(client: shopify_client).call
    kept = lambda do
      rows = Stock::Status.rows
      push = maintain(@products["Juna"], write: false, reader: ->(_) { [] })
      {
        rule: rows.map { |row| [ row.sku, row.available, row.decision.to_h, row.due?, row.last_written ] }, counts: Stock::Status.counts, may_lower: Stock::Status.may_lower(ShopVariant.managed).ids.sort,
        ledger: ShopVariant.ledger(ShopVariant.ids), purchased: ShopVariant.order(:id).map { |variant| [ variant.purchased, variant.offered, variant.as_taken_over? ] },
        lines: rows.map { |row| Stock::Status.line(row) }, due: with_env(stock_released) { Imports::Automation::MaintenanceCheck.new.summary },
        dry_run: [ push.status, push.plan_digest, push.steps.map { |step| step.except("at", "started_at", "finished_at") }, push.notes ],
        entries: StockEntry.order(:id).map(&:attributes), purchases: Purchase.order(:id).map(&:attributes), report: Reports::Daily::Content.new(period_start: 1.day.ago, period_end: Time.current).call.to_json
      }
    end
    before = kept.call
    has = has(free: 1, undecided: 1)
    counted({ units: has[:units] }, s: now + 90.minutes)
    expect(own["juna"]).to eq(1)
    StoremateCount.where(shop_variant: juna).update_all(units: 90, free: 90, own: 90, sold_since: 0, doubts: [], before: nil, most: nil)

    after = kept.call
    before.each { |name, value| expect(after[name]).to eq(value), "#{name}: #{after[name]} instead of #{value}" }
    expect(Stock::Storemate::Comparison.new.numbers).to include("different" => 1)
  end

  it "is what the task and the button's job do" do
    Rake.application = Rake::Application.new
    Rails.application.load_tasks
    stub_storemate(api_answer(**has(free: 5)))
    expect { Rake::Task["storemate:read"].invoke }.to output(/^Own units by StoreMate: 3 of 3 variants .* They are only shown: no stock moves by them\.$/).to_stdout
    travel 1.hour
    stub_storemate(api_answer(**has(free: 6)))
    expect { StoremateReadingJob.perform_now }.to change { own["juna"] }.from(5).to(6)
  end

  # Whoever reads or writes the two tables is named here. The next part of #21 that lets a rule read them says so in this list.
  it "is read and written by the comparison's own files alone" do
    named = Rails.root.glob("{app,lib,config}/**/*.{rb,rake,erb}").select { |file| file.read.match?(/StoremateCount\b|ShopQuantity|storemate_counts|shop_quantities|Storemate::(Comparison|Counts|CountedReading)/) }
    expect(named.map { |file| file.relative_path_from(Rails.root).to_s }).to contain_exactly(
      *%w[models/storemate_count.rb models/shop_quantity.rb models/shop_variant.rb jobs/storemate_reading_job.rb services/ops/check.rb helpers/admin/navigation_helper.rb helpers/admin/storemate_helper.rb
          services/stock/storemate/counts.rb services/stock/storemate/counted_reading.rb services/stock/storemate/comparison.rb
          controllers/admin/storemate_counts_controller.rb controllers/admin/storemate_uploads_controller.rb controllers/admin/storemate_readings_controller.rb views/admin/storemate_counts/index.html.erb views/admin/storemate_counts/_summary.html.erb
          views/admin/storemate_uploads/index.html.erb].map { |file| "app/#{file}" }, "lib/tasks/storemate.rake", "config/routes.rb"
    )
    writers = named.select { |file| file.read.match?(/shop_quantities\.create|ShopQuantity\.(create|insert|where\(id: outdated)/) }
    expect(writers.map { |file| file.basename.to_s }).to eq(%w[shop_variant.rb])
    # Its definition, a number the shop states (#record_shop_quantity!) and the known one after a refused write (#stock_refused!).
    expect(Rails.root.join("app/models/shop_variant.rb").read.scan("log_shop_quantity(").size).to eq(3)
  end
end
