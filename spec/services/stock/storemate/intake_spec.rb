require "rails_helper"

# The two files of an upload, kept as the preview (#107).
RSpec.describe Stock::Storemate::Intake do
  let(:rows) { [ storemate_row(1, units: storemate_units(free: 2, linked: 1)), storemate_row(2, purchase_date: "2026-11-30"), storemate_row(3, amount: "x") ] }

  def intake(purchases, sales = nil) = described_class.new(by: "owner@example.com").call(purchases: purchases, sales: sales)
  def upload(list = rows, sales: nil, at: "2026-12-22T09:00:00Z") = intake(storemate_file(storemate_csv(list)), sales && storemate_file(unlinked_sales_csv(sales, at: at)))

  def other_session
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    connection = PG.connect({ dbname: config[:database], host: config[:host], port: config[:port], user: config[:username], password: config[:password] }.compact)
    yield connection
  ensure
    connection&.close
  end

  it "keeps the export's purchases, and says what did not read" do
    kept = upload

    expect(kept).to have_attributes(state: "read", uploaded_by: "owner@example.com", purchases_count: 2, unreadable_count: 1, unreadable: [ { "line" => 4, "reason" => "amount" } ],
                                    newest_purchase_on: Date.new(2026, 11, 30), sales_given: false, unlinked_sales: {}, sales_exported_at: nil)
    expect(kept.purchases.map { |purchase| [ purchase.line, purchase.storemate_purchase_id, purchase.units_count ] }).to eq([ [ 2, 1, 3 ], [ 3, 2, 0 ] ])
    expect(kept.purchases.first.units).to eq(
      [ { "warehouse" => "Shelf N", "linked" => false, "closed" => false, "count" => 2 }, { "warehouse" => "Shelf N", "linked" => true, "closed" => false, "count" => 1 } ]
    )
  end

  it "keeps the units sold and not linked yet, and that they were given, also when there are none" do
    expect(upload(sales: [ [ 40, 60, 2 ], [ 40, nil, 1 ] ])).to have_attributes(sales_given: true, unlinked_sales: { "40" => { "60" => 2, "0" => 1 } }, sales_exported_at: Time.utc(2026, 12, 22, 9))
    expect(upload(sales: [])).to have_attributes(sales_given: true, unlinked_sales: {}, sales_exported_at: nil)
  end

  it "lists 100 rows that did not read and counts them all" do
    list = Array.new(130) { |index| storemate_row(index + 1, amount: "x") } + [ storemate_row(900) ]

    expect(upload(list)).to have_attributes(unreadable_count: 130, purchases_count: 1, unreadable: have_attributes(size: 100))
  end

  it "discards the preview before it, and leaves the upload in use alone" do
    used = upload.tap { |kept| kept.use!(by: "owner@example.com") }
    before = upload
    now = upload

    expect(StoremateUpload.order(:id).pluck(:id, :state)).to eq([ [ used.id, "in_use" ], [ before.id, "discarded" ], [ now.id, "read" ] ])
    expect(StorematePurchase.distinct.pluck(:storemate_upload_id)).to contain_exactly(used.id, now.id)
  end

  it "refuses without keeping anything: no file, a wrong one, a wrong sales file, and leaves the preview" do
    preview = upload
    good = storemate_file(storemate_csv(rows))

    { [ nil, nil ] => "Choose StoreMate's purchases export.", [ "a text", nil ] => "Choose StoreMate's purchases export.",
      [ storemate_file("a,b\n1,2\n"), nil ] => /\AThese columns are missing: purchase_id, /,
      [ good, storemate_file("a,b\n1,2\n") ] => /\AThese columns are missing in the sales file: product_id, / }.each do |files, message|
      expect { intake(*files) }.to raise_error(Stock::Storemate::Refused, message)
    end
    expect(StoremateUpload.pluck(:id, :state)).to eq([ [ preview.id, "read" ] ])
  end

  it "keeps everything or nothing: an error between the rows leaves the preview before it as it was" do
    preview = upload
    allow(StorematePurchase).to receive(:insert_all!).and_raise(ActiveRecord::StatementInvalid, "gone")

    expect { upload }.to raise_error(ActiveRecord::StatementInvalid)
    expect(StoremateUpload.pluck(:id, :state)).to eq([ [ preview.id, "read" ] ])
    expect(preview.purchases.count).to eq(2)
  end

  it "refuses a file by the class of an error nobody foresaw" do
    allow(Stock::Storemate::Table).to receive(:open).and_raise(IOError, "a message with a cell")

    expect { upload }.to raise_error(Stock::Storemate::Refused, "The file could not be read (IOError).") { |error| expect(error.cause).to be_nil }
  end

  it "does nothing while another upload is being read" do
    other_session do |connection|
      connection.exec("SELECT pg_advisory_lock(#{Stock::Storemate::Lock::NAMESPACE}, #{Stock::Storemate::Lock::KEY})")

      expect { upload }.to raise_error(Stock::Storemate::Refused, "Another upload is being read. Try again.")
    end
    expect(StoremateUpload.count).to eq(0)
    expect(upload).to be_read
  end

  it "logs counts and codes, and nothing of the file" do
    events = []
    allow(EventLog).to receive(:info) { |event, **context| events << [ event, context ] }

    kept = upload
    expect { intake(storemate_file("a,b\n")) }.to raise_error(Stock::Storemate::Refused)

    expect(events).to eq([ [ "stock.storemate_read", { upload: kept.id, purchases: 2, unreadable: 1, sales_given: false } ], [ "stock.storemate_refused", { reason: "columns" } ] ])
  end

  it "writes its own two tables and nothing else, and starts nothing" do
    prepared = stocked_product
    storemate_row_for(prepared.shop_variants.sole, 1)
    state = -> { [ Purchase, StockEntry, ShopVariant, ShopPush, ImportDecision, StoremateWarehouse ].map { |model| model.order(:id).map(&:attributes) } }

    expect { upload(sales: [ [ 40, 60, 1 ] ]) }.not_to(change { state.call })
    expect(a_request(:any, //)).not_to have_been_made
  end
end
