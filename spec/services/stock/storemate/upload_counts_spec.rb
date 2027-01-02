require "rails_helper"

# Unless a person chose the API as the source (#21; api_counts_spec.rb), the
# export they confirmed counts as it did before there were readings: whatever
# rests on it says the same before and after readings that say something else
# entirely.
RSpec.describe "While the uploaded export counts, a reading of StoreMate's API changes nothing", type: :request do
  let(:now) { Time.utc(2026, 12, 25, 10) }
  let!(:supplier) { create(:fnc_supplier) }

  around do |example|
    travel_to(now) { with_env("SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN) { example.run } }
  end

  # The shop, and a product that waits for its take-over.
  before do
    stock_file_basis(supplier)
    store_inventory(shop_rows)
    @waiting = waiting_products({ "Juna" => { "made-up-juna" => 4 } }, supplier: supplier).fetch("Juna")
    read_waiting
  end

  def juna = variant_of("made-up-juna")
  def free_of(variant, id, free) = storemate_row_for(variant, id, units: storemate_units(free: free))

  # Readings that contradict every export of these examples: a good one that
  # passed, the kept one, and a refused one, which was the last to be asked.
  def readings
    shop = api_shop(juna)
    units = Array.new(9) { |index| api_unit(500 + index, purchase_id: 70, variant_id: 77, **shop) }
    orrin = Array.new(3) { |index| api_unit(600 + index, purchase_id: 71, product_id: 401, variant_id: 601, shopify_product_id: "gid://shopify/Product/1", shopify_variant_id: "gid://shopify/ProductVariant/1", sku: "ORRIN") }
    elsewhere = api_unit(700, purchase_id: 72, product_id: 90, variant_id: 91, warehouse_id: 8, warehouse_name: "Shelf Z")
    expect(read_storemate(api_answer(units: [ *units, *orrin ])).status).to eq("stored")
    expect(read_storemate(api_answer(units: [ *units, *orrin, elsewhere ], sales: [ api_sale(product_id: 402, variant_id: 621, quantity: 4) ], without_units: [ api_without_units(73) ])).status).to eq("stored")
    expect(read_storemate({ status: 500, body: "" }).status).to eq("refused")
    expect(StoremateUpload.readings.pluck(:state)).to match_array(%w[passed kept refused])
  end

  def upload_rows
    [ StoremateUpload.uploaded, StorematePurchase.where(storemate_upload_id: StoremateUpload.uploaded.select(:id)), StoremateWarehouse.by_name ].map { |rows| rows.order(:id).map(&:attributes) }
  end

  # The words of a page, without what differs per request, and without what says of the readings themselves.
  def page_at(path)
    get path
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML5(response.body).at_css("main").tap { |main| main.css("input[type='hidden'], #source, #reading, #waiting-reading").remove }.to_html
  end

  # All that the application says and proposes from an export.
  def seen
    holdings = Stock::Storemate::Holdings.current
    plan = stock_plan
    line = take_overs.rows.sole.lines.sole
    {
      in_force: [ StoremateUpload.in_force, StoremateUpload.current, StoremateUpload.preview ], warehouses: StoremateWarehouse.known_names,
      holdings: holdings && [ holdings.for(juna), holdings.totals, holdings.counts, holdings.warehouses, holdings.unlinked_sales, holdings.basis ],
      take_overs: [ line.basis, line.proposal, line.holding ], overview: Shopify::Overview.new(@waiting.reload).then { |overview| [ overview.export&.upload, overview.stock_rows.map { |row| overview.holding(row) } ] },
      stock_file: [ plan.upload, plan.blockers, plan.unplaced, plan.no_longer_listed, plan.beside ],
      pages: [ admin_storemate_uploads_path, admin_shop_inventory_take_overs_path, admin_shop_inventory_files_path, units_admin_shop_inventory_files_path, *StoremateUpload.uploaded.map { |upload| admin_storemate_upload_path(upload) } ].to_h { |path| [ path, page_at(path) ] },
      ops_check: Ops::Check.new.call.lines.reject { |row| row.match?(/STOREMATE_|Last reading of StoreMate|Sources|Needs a look/) }
    }
  end

  def expect_the_same
    sign_in_admin
    get admin_storemate_uploads_path # which takes the notice of the sign-in away
    before = [ seen, upload_rows ]
    readings
    after = [ seen, upload_rows ]
    before.first.each { |name, value| expect(after.first[name]).to eq(value), "#{name} changed" }
    expect(after.last).to eq(before.last)
    before.first
  end

  it "beside an export in use: the proposals, the pages, the stock file's plan and ops:check" do
    use_export(usual_purchases + [ free_of(juna, 9, 2) ])
    said = expect_the_same

    expect(said[:take_overs]).to include("export", 2)
    expect(said[:in_force].first).to be_in_use
  end

  it "beside an export that waits, one that was replaced and one that was discarded" do
    use_export([ free_of(juna, 9, 1) ])
    travel 1.minute
    use_export([ free_of(juna, 9, 2) ])
    2.times do
      travel 1.minute
      Stock::Storemate::Intake.new(by: "owner@example.com").call(purchases: storemate_file(storemate_csv([ free_of(juna, 9, 5) ])))
    end
    said = expect_the_same

    expect(StoremateUpload.uploaded.order(:id).pluck(:state)).to eq(%w[replaced in_use discarded read])
    expect(said[:take_overs]).to include("export", 2)
  end

  it "where no export was ever uploaded: there is still none" do
    said = expect_the_same

    expect(said.values_at(:in_force, :warehouses, :holdings, :take_overs)).to eq([ [ nil, nil, nil ], [], nil, [ "no_export", nil, nil ] ])
    expect(said[:stock_file].second).to include(:no_upload)
  end

  it "in what is written: a take-over, a stock file, and the next upload" do
    use_export(usual_purchases + [ free_of(juna, 9, 2) ])
    looked_at("units")
    readings

    Imports::Decisions.new(@waiting, by: "owner@example.com").take_over_stock({ juna.id => 2 }, seen: { juna.id => juna.shop_read_at.utc.iso8601(6) })
    expect(ImportDecision.order(:id).last.details["variants"].sole).to include("own_units" => 2, "export" => include("free" => 2))
    file = stock_maker.one_product("gid://shopify/Product/2")
    expect(file.storemate_upload).to eq(StoremateUpload.current)
    expect(file.rows.map(&:free_units)).to eq([ 1 ])

    kept = StoremateUpload.reading
    upload = Stock::Storemate::Intake.new(by: "owner@example.com").call(purchases: storemate_file(storemate_csv(usual_purchases)))
    upload.use!(by: "owner@example.com")
    expect([ StoremateUpload.current, StoremateUpload.reading ]).to eq([ upload, kept ])
    expect(kept.reload.purchases.size).to eq(4)
  end

  it "at the page's addresses: a reading is not found, not confirmed and not discarded" do
    readings
    sign_in_admin
    before = StoremateUpload.order(:id).map(&:attributes)

    StoremateUpload.readings.each do |reading|
      [ [ :get, admin_storemate_upload_path(reading) ], [ :post, confirmation_admin_storemate_upload_path(reading) ], [ :delete, admin_storemate_upload_path(reading) ] ].each do |verb, path|
        public_send(verb, path)
        expect(response).to have_http_status(:not_found), "#{verb} #{path}"
      end
    end
    expect(StoremateUpload.order(:id).map(&:attributes)).to eq(before)
  end

  it "writes its two tables and the decisions it takes over, asks StoreMate alone and queues nothing" do
    use_export([ free_of(juna, 9, 2) ])
    ApplicationRecord.connection.execute("ANALYZE storemate_purchases")
    written = []
    collect = ->(*, payload) { written << payload[:sql][/\A\s*(?:INSERT INTO|UPDATE|DELETE FROM)\s+"?(\w+)/i, 1] }
    WebMock.reset_executed_requests!

    expect { ActiveSupport::Notifications.subscribed(collect, "sql.active_record") { readings } }.not_to have_enqueued_job
    expect(written.compact.uniq).to match_array(%w[storemate_uploads storemate_purchases storemate_warehouses])
    expect(a_request(:get, StoremateApiHelpers::API_URL)).to have_been_made.at_least_once
    expect(a_request(:any, ->(uri) { uri.host != StoremateApiHelpers::API_HOST })).not_to have_been_made
  end

  # Who names the tables of an upload. A new reader is a decision about the
  # readings too: it takes them on purpose or not at all.
  it "is known to these files only" do
    sources = Rails.root.glob("{app,lib,config,db/seeds*}/**/*.{rb,rake,erb,yml}")
    naming = ->(words) { sources.select { |path| path.read.lines.reject { |row| row.strip.start_with?("#") }.join.match?(words) }.map { |path| path.relative_path_from(Rails.root).to_s }.sort }

    expect(naming.call(/StoremateUpload\b(?!s)|StorematePurchase\b|storemate_(?:uploads|purchases)\b(?=["' ]*(?:WHERE|JOIN|SET))/)).to eq(%w[
      app/controllers/admin/storemate_counts_controller.rb app/controllers/admin/storemate_readings_controller.rb app/controllers/admin/storemate_sources_controller.rb app/controllers/admin/storemate_uploads_controller.rb app/models/storemate_purchase.rb
      app/models/storemate_upload.rb app/models/storemate_warehouse.rb app/services/inventory_files/maker.rb app/services/ops/check.rb app/services/stock/storemate/comparison.rb app/services/stock/storemate/figures.rb app/services/stock/storemate/holdings.rb
      app/services/stock/storemate/intake.rb app/services/stock/storemate/reading.rb app/views/admin/storemate_readings/_last.html.erb app/views/admin/storemate_uploads/_list.html.erb
    ])
    # The one place that says which row is in force, and who asks it.
    expect(naming.call(/StoremateUpload\.in_force\b/)).to eq(%w[app/services/inventory_files/maker.rb app/services/stock/storemate/holdings.rb])
    expect(naming.call(/StoremateUpload\.current\b/)).to eq(%w[app/controllers/admin/storemate_uploads_controller.rb])
    expect(naming.call(/StoremateUpload\.(?:reading|readings|waiting|last_reading|last_good_at|left_alone)\b/)).to eq(%w[
      app/controllers/admin/storemate_counts_controller.rb app/controllers/admin/storemate_readings_controller.rb app/controllers/admin/storemate_sources_controller.rb app/controllers/admin/storemate_uploads_controller.rb app/models/storemate_warehouse.rb
      app/services/ops/check.rb app/services/stock/storemate/comparison.rb app/services/stock/storemate/reading.rb app/views/admin/storemate_readings/_last.html.erb
    ])
    expect(naming.call(/Storemate::Reading\b/)).to eq(%w[app/controllers/admin/storemate_readings_controller.rb])
    expect(naming.call(/Storemate::CountedReading\b/)).to eq(%w[app/controllers/admin/storemate_readings_controller.rb app/jobs/storemate_reading_job.rb lib/tasks/storemate.rake])
    expect(naming.call(/Storemate::Client\b|storemate_api_token\b/)).to eq(%w[app/helpers/admin/storemate_helper.rb app/lib/feed_settings.rb app/services/stock/storemate/client.rb])
  end
end
