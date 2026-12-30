require "rails_helper"
require "rake"

# StoreMate read over its API and kept beside the uploads (#21, the first
# pull request): what makes a new row, what is refused, and that nothing of
# it but the format is kept or logged. That nothing uses it:
# spec/services/stock/storemate/upload_counts_spec.rb.
RSpec.describe Stock::Storemate::Reading do
  let(:now) { Time.utc(2026, 12, 30, 10, 20) }
  let(:lines) { [] }

  around { |example| travel_to(now) { example.run } }

  before { %i[info warn error].each { |level| allow(EventLog).to receive(level) { |event, **context| lines << [ level, event, context ] } } }

  def rows = StoremateUpload.order(:id).map { |row| [ row.source, row.state ] }
  def kept = StoremateUpload.reading
  def later(minutes = 60) = travel(minutes.minutes)

  # The last good reading as it is, with its rows: what a refusal must leave.
  def standing = [ kept.attributes, kept.purchases.map(&:attributes) ]

  describe "whether it asks at all" do
    def asked(env)
      stub_storemate(api_answer)
      result = with_environment(StoremateApiHelpers::API_ENV.merge(env)) { described_class.new.call }
      [ result.status, result.message, result.trouble? ]
    end

    it "is off unless somebody switched it on: no request, no row, and it says so" do
      [ nil, "false", "", "yes", "1" ].each do |value|
        expect(asked("STOREMATE_READING" => value)).to eq([ "off", "STOREMATE_READING is off: StoreMate was not asked.", false ])
      end
      expect([ StoremateUpload.count, lines ]).to eq([ 0, [] ])
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "asks nobody without the host, a host that is none, or the token, and names what is missing" do
      { { "STOREMATE_API_HOST" => nil } => "STOREMATE_API_HOST", { "STOREMATE_API_HOST" => "http://10.0.0.7" } => "STOREMATE_API_HOST", { "STOREMATE_API_HOST" => "localhost" } => "STOREMATE_API_HOST",
        { "STOREMATE_API_TOKEN" => " " } => "STOREMATE_API_TOKEN", { "STOREMATE_API_HOST" => nil, "STOREMATE_API_TOKEN" => nil } => "STOREMATE_API_HOST and STOREMATE_API_TOKEN" }.each do |env, missing|
        expect(asked(env)).to eq([ "not_configured", "StoreMate was not asked: #{missing} not set.", true ])
      end
      expect(StoremateUpload.count).to eq(0)
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "takes the host and the switch from the settings page, and the token from the environment alone" do
      save_setting("STOREMATE_READING", "true")
      save_setting("STOREMATE_API_HOST", StoremateApiHelpers::API_HOST)
      request = stub_storemate(api_answer)

      with_environment("STOREMATE_API_TOKEN" => StoremateApiHelpers::API_TOKEN) { expect(described_class.new.call.status).to eq("stored") }
      expect(request).to have_been_made.once
    end

    it "asks nobody while another reading runs, and is not held up by an upload" do
      other_session do |connection|
        connection.exec("SELECT pg_advisory_lock(#{Stock::Storemate::ReadingLock::NAMESPACE}, #{Stock::Storemate::ReadingLock::KEY})")
        expect(asked({})).to eq([ "busy", "Another reading of StoreMate is running: nothing was asked.", false ])
        expect(a_request(:any, //)).not_to have_been_made
      end
      other_session do |connection|
        connection.exec("SELECT pg_advisory_lock(#{Stock::Storemate::Lock::NAMESPACE}, #{Stock::Storemate::Lock::KEY})")
        expect(asked({}).first).to eq("stored")
      end
    end
  end

  describe "a good answer" do
    it "is kept with its times, its counts and its rows, confirmed by nobody" do
      result = read_storemate(api_answer(units: [ api_unit(101), api_unit(102, purchase_id: 2, purchase_date: "2026-12-01") ], sales: [ api_sale ], without_units: [ api_without_units(3) ], failed_sales_count: 2))

      expect(result).to have_attributes(status: "stored", reading: kept, trouble?: false)
      expect(kept).to have_attributes(
        source: "api", uploaded_by: "StoreMate's API", generated_at: now, sales_known_until: now - 5.minutes, failed_sales_count: 2, last_read_at: now, purchases_count: 3, unreadable_count: 0,
        newest_purchase_on: Date.new(2026, 12, 1), sales_given: true, unlinked_sales: { "40" => { "60" => 1 } }, unlinked_sales_titles: [ include("title" => "Made-up Statue") ],
        summary: { "units" => 2, "without_sale" => 2, "unlinked_sales" => 1, "missing_units" => 1 }, confirmed_by: nil, confirmed_at: nil
      )
      expect(kept.purchases.map { |row| row.attributes.slice("line", "storemate_purchase_id", "units_count", "amount", "paid").values }).to eq([ [ 1, 1, 1, 1, true ], [ 2, 2, 1, 1, true ], [ 3, 3, 0, 1, nil ] ])
    end

    it "makes no new row where StoreMate says the same: its times and the orders it could not load move" do
      read_storemate
      before = [ kept.id, kept.created_at, kept.purchases.ids ]
      later

      expect(read_storemate(api_answer(failed_sales_count: 1))).to have_attributes(status: "unchanged", reading: kept)
      expect([ kept.id, kept.created_at, kept.purchases.ids ]).to eq(before)
      expect(kept).to have_attributes(generated_at: now + 1.hour, sales_known_until: now + 55.minutes, last_read_at: now + 1.hour, failed_sales_count: 1)
      expect(rows).to eq([ %w[api kept] ])
    end

    it "takes the place of the one before, which keeps its counts and no rows" do
      read_storemate(api_answer(units: Array.new(5) { |index| api_unit(101 + index) }, sales: [ api_sale ]))
      first = kept
      later
      read_storemate(api_answer(units: Array.new(4) { |index| api_unit(101 + index) }))

      expect(first.reload).to have_attributes(state: "passed", summary: include("units" => 5), unlinked_sales: {}, unlinked_sales_titles: [])
      expect(rows).to eq([ %w[api passed], %w[api kept] ])
      expect(StorematePurchase.distinct.pluck(:storemate_upload_id)).to eq([ kept.id ])
    end

    it "keeps two days of older readings and refusals, and no upload goes with them" do
      stub_const("StoremateUpload::READINGS_KEPT", 3)
      used = Stock::Storemate::Intake.new(by: "owner@example.com").call(purchases: storemate_file(storemate_csv([ storemate_row(1) ])))
      6.times do |index|
        read_storemate(index == 4 ? { status: 500, body: "" } : api_answer(units: [ api_unit(90, purchase_id: index + 1) ]))
        later
      end

      expect(rows).to eq([ %w[upload read], %w[api passed], %w[api passed], %w[api refused], %w[api kept] ])
      expect(used.reload.purchases.count).to eq(1)
    end

    it "keeps no more refusals than that while StoreMate fails in one way and another" do
      stub_const("StoremateUpload::READINGS_KEPT", 3)
      [ 500, 401, 500, 401, 500 ].each { |status| read_storemate({ status: status, body: "" }) && later }

      expect(rows).to eq([ %w[api refused] ] * 3)
      expect(StoremateUpload.last_reading.refusal).to eq("StoreMate answered HTTP 500.")
    end

    it "is taken the first time also without a unit" do
      expect(read_storemate(api_answer(units: [])).status).to eq("stored")
      later
      expect(read_storemate(api_answer(units: [])).status).to eq("unchanged")
    end
  end

  describe "a bad answer" do
    before { read_storemate(api_answer(units: [ api_unit(101), api_unit(102) ])) }

    # An hour later StoreMate gives the block's answer, and it is refused.
    def refused
      later
      before = standing
      result = read_storemate(yield)
      expect(result).to have_attributes(status: "refused", trouble?: true, reading: kept)
      expect(standing).to eq(before)
      expect(StoremateUpload.last_reading).to have_attributes(state: "refused", refusal: result.message, last_read_at: Time.current, purchases_count: 0)
      [ lines.last.last[:reason], result.message ]
    end

    it "leaves the last good reading with its rows, whatever is wrong with it" do
      { "no_access" => { status: 401, body: "" }, "status" => { status: 500, body: "" }, "not_json" => { status: 200, body: "<html>" }, "redirect" => { status: 301, headers: { "Location" => "https://x.example.com" } },
        "counts" => { units_count: 5 }, "field" => { units: [ api_unit(101).except("sale_linked") ] }, "twice" => { units: [ api_unit(101), api_unit(101) ] } }.each do |code, answer|
        expect(refused { answer.key?(:status) ? answer : api_answer(**answer) }.first).to eq(code)
      end
    end

    it "is one that lost every unit" do
      expect(refused { api_answer(units: []) }).to eq([ "empty", "StoreMate's answer has no unit, and the last reading had 2." ])
    end

    it "is one made before the last reading, or not within 15 minutes of now" do
      read_storemate(api_answer(units: [ api_unit(101), api_unit(102) ], sales: [ api_sale(product_id: 99) ], generated_at: 14.minutes.from_now.utc.iso8601))
      travel(-50.minutes)
      expect(refused { api_answer(generated_at: 3.minutes.from_now.utc.iso8601) }).to eq([ "older", "StoreMate's answer is older than the last reading." ])
      message = "StoreMate's answer was not made now: its time is more than 15 minutes away."
      later
      expect(refused { api_answer(generated_at: (15.minutes + 1.second).ago.utc.iso8601, shopify_sales_synced_at: nil) }).to eq([ "not_now", message ])
      expect(refused { api_answer(generated_at: (15.minutes + 1.second).from_now.utc.iso8601) }).to eq([ "not_now", message ])
      later
      expect(read_storemate(api_answer(units: [ api_unit(101), api_unit(102) ], generated_at: 15.minutes.ago.utc.iso8601, shopify_sales_synced_at: nil)).status).to eq("stored")
    end

    it "is one row while the same is wrong hour after hour, and another once it is something else or was right between" do
      down = { status: 500, body: "" }
      2.times { refused { down } }
      expect(rows).to eq([ %w[api kept], %w[api refused] ])
      refused { { status: 401, body: "" } }
      refused { down }
      later
      read_storemate(api_answer(units: [ api_unit(101), api_unit(102) ]))
      expect(StoremateUpload.last_reading).to eq(kept)
      refused { down }
      expect(rows).to eq([ %w[api kept] ] + [ %w[api refused] ] * 4)
    end

    it "is one that breaks something nobody foresaw: the name of the error's class, nothing of its message, and all or nothing" do
      allow(StorematePurchase).to receive(:insert_all!).and_raise(ActiveRecord::StatementInvalid, "Failing row contains (canary)")
      expect(refused { api_answer(units: [ api_unit(7) ]) }).to eq([ "error", "The reading broke off with an error (ActiveRecord::StatementInvalid)." ])
    end
  end

  it "keeps and logs nothing of what the format does not have, in a good and in a bad answer" do
    output = StringIO.new
    %i[info warn error].each { |level| allow(EventLog).to receive(level).and_call_original }
    logger = ActiveSupport::Logger.new(output)
    allow(Rails).to receive(:logger).and_return(logger)

    results = [
      api_answer(sales: [ api_sale ], without_units: [ api_without_units(5) ]), api_answer(units: [ api_unit(101, warehouse_name: nil) ]),
      { status: 500, body: JSON.generate(api_answer) }, { status: 200, body: "{#{StoremateHelpers::CANARIES[:email]}" }
    ].map { |answer| read_storemate(answer) }

    expect(results.map(&:status)).to eq(%w[stored refused refused refused])
    kept_text = [ StoremateUpload.all.map(&:attributes), StorematePurchase.all.map(&:attributes) ].inspect
    { "a table" => kept_text, "the log" => output.string, "a message" => results.map(&:message).join }.each do |where, text|
      expect_no_canary(text, where)
      expect(text).not_to include(StoremateApiHelpers::API_TOKEN)
    end
    # The log names no warehouse, title or SKU either.
    expect(output.string).to include("stock.storemate_reading", '"status":"stored"', '"reason":"field"')
    expect(output.string).not_to include("Shelf N", "Made-up Statue")
  end

  it "logs counts and a code" do
    read_storemate
    read_storemate({ status: 500, body: "" })

    expect(lines.select { |_, event, _| event == "stock.storemate_reading" }).to eq([
      [ :info, "stock.storemate_reading", { status: "stored", reading: kept.id, purchases: 1, units: 1, without_sale: 1, unlinked_sales: 0, missing_units: 0, failed_sales: 0, sales_known: true } ],
      [ :warn, "stock.storemate_reading", { status: "refused", reason: "status" } ]
    ])
  end

  describe "rake storemate:read" do
    before(:all) do
      Rake.application = Rake::Application.new
      Rails.application.load_tasks
    end

    before { Rake::Task["storemate:read"].reenable }

    it "says that it is off, and ends well" do
      expect { Rake::Task["storemate:read"].invoke }.to output("STOREMATE_READING is off: StoreMate was not asked.\n").to_stdout
    end

    it "says what was read" do
      stub_storemate(api_answer)
      with_environment(StoremateApiHelpers::API_ENV) do
        expect { Rake::Task["storemate:read"].invoke }.to output(
          "StoreMate's units were read and kept.\nThe last good reading: 1 units of 1 purchases, made 2026-12-30T10:20:00Z, sales known until 2026-12-30T10:15:00Z, orders StoreMate could not load: 0.\n"
        ).to_stdout
      end
    end

    it "says why an answer was refused, and ends with an error the Scheduler's log shows" do
      stub_storemate({ status: 401, body: "" })
      with_environment(StoremateApiHelpers::API_ENV) do
        expect { Rake::Task["storemate:read"].invoke }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }.and output("StoreMate refused the token (HTTP 401). It was not tried again.\n").to_stdout
      end
    end
  end
end
