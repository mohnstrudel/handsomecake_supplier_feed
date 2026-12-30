require "rails_helper"

# The page "Purchases" (#107, part 1): StoreMate's export uploaded, looked
# at, and taken into use for the proposals at a take-over. No purchase is
# recorded and no stock is written, and nothing of a customer is kept,
# logged or shown.
RSpec.describe "Admin purchases from StoreMate", type: :request do
  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:admin) { create(:admin_user, email: "anna@example.com", password: AdminHelpers::ADMIN_PASSWORD) }
  let(:prepared) { stocked_product(skus: %w[made-up-regular]) }
  let(:regular) { prepared.shop_variants.sole }
  let(:units) { storemate_units(free: 2, others: { StoremateHelpers::SENT => [ 2, 4 ] }) }
  let(:rows) { [ storemate_row_for(regular, 1, units: units), storemate_row(2, amount: "x") ] }

  before { sign_in_admin(admin) }

  def html = Nokogiri::HTML5(response.body)
  def text(selector = "main") = html.at_css(selector).text.squish
  def flash_text = html.at_css(".flash [role]")&.text&.squish

  def upload(list = rows, sales: nil, at: Time.current.utc.iso8601)
    post admin_storemate_uploads_path, params: { purchases_file: storemate_file(storemate_csv(list)), sales_file: sales && storemate_file(unlinked_sales_csv(sales, at: at)) }.compact
    StoremateUpload.order(:id).last
  end

  def open_page(record, **query)
    get admin_storemate_upload_path(record, **query)
    expect(response).to have_http_status(:ok)
  end

  def basis = html.at_css("input[name='basis']")&.[]("value")
  def confirm(record, basis: self.basis) = post(confirmation_admin_storemate_upload_path(record), params: { basis: basis })
  def save_warehouses(choices, from: nil)
    patch admin_storemate_warehouses_path, params: { warehouses: choices.each_with_index.to_h { |(name, counts), index| [ index.to_s, { name: name, counts: counts }.compact ] } },
                                           headers: { "Referer" => from }.compact
  end

  # The state of every table the upload must not touch.
  def untouched
    [ Purchase, StockEntry, ShopVariant, ShopProduct, ShopPush, ShopPushRequest, ImportDecision ].map { |model| model.order(:id).map(&:attributes) }
  end

  it "goes from the upload over the warehouses to the confirmation, and changes no purchase and no stock" do
    regular
    before = untouched
    get admin_storemate_uploads_path
    expect(html.css("main h1").map(&:text)).to eq([ "Purchases from StoreMate" ])
    expect([ text("#in-use"), text("#waiting") ]).to eq([ "The confirmed export No export is confirmed.", "Waits for your confirmation Nothing waits." ])
    form = html.at_css("#upload form")
    expect(form.to_h).to include("method" => "post", "action" => admin_storemate_uploads_path, "enctype" => "multipart/form-data")
    expect(form.css("input[type='file']").map { |field| [ field["name"], field.key?("required") ] }).to eq([ [ "purchases_file", true ], [ "sales_file", false ] ])

    record = upload(sales: [ [ 40, 60, 1 ] ])
    expect(response).to redirect_to(admin_storemate_upload_path(record))
    follow_redirect!
    expect(flash_text).to eq("The files were read. Look at what they say: nothing counts before you confirm.")
    expect(html.css("#figures dl > div").to_h { |figure| [ figure.at_css("dt").text, figure.at_css("dd").text ] }).to eq(
      "purchases" => "1", "units" => "8", "free" => "0", "linked to a sale" => "4", "left out without a sale" => "0", "in a warehouse without a decision" => "4", "rows not readable" => "1"
    )
    expect(text("#figures")).to include("Sold and not linked yet: 1 unit of 1 product, exported #{record.sales_exported_at.strftime('%Y-%m-%d %H:%M UTC')}.", "Newest purchase: 15 Oct 2026.")
    expect(text("#warehouses")).to include("2 warehouses have no decision. Nothing is counted before.")
    expect(html.at_css("#confirmation")).to be_nil
    # The owner's two names are left out, every other counts while nobody has decided yet.
    expect(html.css("#warehouses input[type='radio'][checked]").map { |radio| [ radio["name"], radio["value"] ] }).to eq([ [ "warehouses[0][counts]", "false" ], [ "warehouses[1][counts]", "true" ] ])

    save_warehouses({ StoremateHelpers::SENT => "false", "Shelf N" => "true" }, from: admin_storemate_upload_url(record))
    expect(response).to redirect_to(admin_storemate_upload_url(record))
    expect(StoremateWarehouse.order(:name).pluck(:name, :counts, :decided_by)).to eq([ [ StoremateHelpers::SENT, false, "anna@example.com" ], [ "Shelf N", true, "anna@example.com" ] ])

    follow_redirect!
    expect(html.at_css("#confirmation form input[type='submit']").to_h).to include("value" => "Use this export", "class" => "btn btn-primary")
    expect(html.at_css("#confirmation form")["data-turbo-confirm"]).to eq("Use this export for the proposals at a take-over?")
    expect(html.css("#lists tbody tr").map { |row| row.css("td").map { |cell| cell.text.squish } }).to eq(
      [ [ "Made-up Statue made-up-regular, Regular", "8", "2", "4", "1", "1", "0", "2 in #{StoremateHelpers::SENT}" ] ]
    )

    confirm(record)
    follow_redirect!
    expect(flash_text).to start_with("The export is in use:")
    expect(record.reload).to have_attributes(state: "in_use", confirmed_by: "anna@example.com")
    expect(html.at_css("#confirmation")).to be_nil
    get admin_storemate_uploads_path
    expect(text("#in-use")).to include("confirmed by anna@example.com", "1 purchase, 8 units, 1 free")

    expect(untouched).to eq(before)
    expect(enqueued_jobs).to be_empty
    expect(a_request(:any, //)).not_to have_been_made
  end

  it "has one meaning of free on the page “Purchases”: what was sold and not linked is taken off" do
    decide_warehouses
    record = upload([ storemate_row(1, units: storemate_units(free: 5)) ], sales: [ [ 40, 60, 2 ] ])
    get admin_storemate_uploads_path
    expect(text("#waiting")).to include("5 units, 3 free")
    open_page(record)
    confirm(record)
    get admin_storemate_uploads_path
    expect([ text("#in-use"), text("#source [data-source='upload']") ]).to all(include("5 units, 3 free"))
  end

  it "discards the preview before it with a second upload, and by the button" do
    first = upload
    second = upload
    expect([ first.reload.state, second.state ]).to eq(%w[discarded read])

    delete admin_storemate_upload_path(second)
    follow_redirect!
    expect(flash_text).to eq("The upload was discarded.")
    expect(second.reload.state).to eq("discarded")
    expect(StorematePurchase.count).to eq(0)
    expect(html.css("#earlier tbody tr").size).to eq(2)
  end

  it "replaces the upload in use by a confirmation: a confirmation deletes its rows, and its page says so" do
    decide_warehouses
    old = upload
    open_page(old)
    confirm(old)
    now = upload(rows.first(1))
    open_page(now)
    confirm(now)

    expect([ old.reload.state, now.reload.state ]).to eq(%w[replaced in_use])
    expect(StorematePurchase.distinct.pluck(:storemate_upload_id)).to eq([ now.id ])
    open_page(old)
    expect(text("#figures")).to include("Its rows are gone.")
    expect(html.at_css("#lists")).to be_nil

    delete admin_storemate_upload_path(now)
    follow_redirect!
    expect(flash_text).to eq("The page was out of date. Look again.")
    expect(now.reload.state).to eq("in_use")
  end

  it "confirms only what the page showed: not after a decision changed, not twice, not without a basis" do
    decide_warehouses
    record = upload
    open_page(record)
    shown = basis
    decide_warehouses("Shelf N" => false)

    [ shown, "", "x" ].each do |stale|
      confirm(record, basis: stale)
      follow_redirect!
      expect(flash_text).to eq("The page was out of date. Look again.")
      expect(record.reload.state).to eq("read")
    end

    open_page(record)
    shown = basis
    expect(shown).to be_present
    confirm(record, basis: shown)
    expect(record.reload.state).to eq("in_use")
    confirmed_at = record.confirmed_at
    # The same page sent again: its basis still holds, the upload is in use.
    expect(Stock::Storemate::Holdings.new(record).basis).to eq(shown)
    confirm(record, basis: shown)
    expect(response).to redirect_to(admin_storemate_upload_path(record))
    follow_redirect!
    expect(flash_text).to eq("The page was out of date. Look again.")
    expect(record.reload).to have_attributes(state: "in_use", confirmed_at: confirmed_at)
  end

  it "does not put an export in use that has no purchase that could be read, and says so" do
    record = upload([ storemate_row(1, amount: "x"), storemate_row(2, purchase_date: nil) ])
    open_page(record)
    expect(html.at_css("#confirmation")).to be_nil
    expect(text("#figures")).to include("2 rows could not be read.", "No purchase could be read. This export cannot be put in use.")

    confirm(record, basis: Stock::Storemate::Holdings.new(record).basis)
    follow_redirect!
    expect(flash_text).to eq("The export has no purchase that could be read. It cannot be put in use.")
    expect(record.reload.state).to eq("read")
  end

  it "says from when it is, warns after a day, and where the two files are more than a day apart; it stops nothing" do
    decide_warehouses
    warnings = -> { html.css("#figures .note-review").map { |note| note.text.squish } }
    stamp = ->(time) { time.utc.strftime("%Y-%m-%d %H:%M UTC") }
    record = upload(rows.first(1), sales: [ [ 40, 60, 1 ] ])
    open_page(record)
    expect(text("#figures")).to include("Sales since #{stamp.call(record.as_of)} are not in it.")
    expect(warnings.call).to be_empty

    travel 25.hours
    open_page(record)
    expect(warnings.call).to eq([ "These figures are more than a day old. What was sold since then is not subtracted: upload a new one before you take a stock over." ])
    confirm(record)
    expect(record.reload).to be_in_use
    get admin_storemate_uploads_path
    expect(text("#in-use .note-review")).to eq("Its figures are more than a day old: sales since #{stamp.call(record.as_of)} are not in it.")

    apart = upload(rows.first(1), sales: [ [ 40, 60, 1 ] ], at: 26.hours.ago.utc.iso8601)
    open_page(apart)
    expect(warnings.call.last).to eq("The two files are more than a day apart: the sales file was made #{stamp.call(apart.sales_exported_at)}, the export was uploaded #{stamp.call(apart.created_at)}. Make both right before you upload.")
    expect(html.at_css("#confirmation")).to be_present
  end

  it "says what it does not know where rows did not read, what it keeps, and that a warehouse decision holds at once" do
    record = upload
    open_page(record)
    expect(text("#figures")).to include("1 row could not be read. The units of such a row are in no number here, and whether it has the SKU of another purchase is not known.")
    expect(text("#warehouses")).to include("holds at once and for every upload: the proposals of the export in use change with it")

    get admin_storemate_uploads_path
    expect(text("#upload")).to include("its number, StoreMate's and the shop's numbers of the product and the variant, their titles, the SKU, the date, the order reference, the amount")
    expect(text).to include("holds at once, for the confirmed export too")
  end

  it "offers Discard for the preview alone" do
    decide_warehouses
    discard = -> { html.css("main form input[name='_method'][value='delete']").map { |field| field.ancestors("form").first["action"] } }
    used = upload
    open_page(used)
    expect(discard.call).to eq([ admin_storemate_upload_path(used) ])
    confirm(used)
    open_page(used)
    expect(discard.call).to be_empty
    waiting = upload
    get admin_storemate_uploads_path
    expect(discard.call).to eq([ admin_storemate_upload_path(waiting) ])
  end

  it "says in the list where a variant was found by its SKU alone" do
    decide_warehouses
    open_page(upload([ storemate_row(1, units: units, variant_sku: regular.sku) ]))
    expect(text("#lists tbody")).to include("matched by SKU")
  end

  it "is not confirmed while a warehouse has no decision" do
    decide_warehouses(StoremateHelpers::SENT => false)
    record = upload
    confirm(record, basis: Stock::Storemate::Holdings.new(record).basis)
    follow_redirect!

    expect(flash_text).to eq("A warehouse has no decision. Nothing is counted before.")
    expect(record.reload.state).to eq("read")
    # A name that is new once somebody decided: a badge, and nothing preselected.
    expect(text("#warehouses")).to include("1 warehouse has no decision.")
    new_one = html.css("#warehouses li").find { |row| row.text.include?("Shelf N") }
    expect(new_one.at_css(".badge").text).to eq("new")
    expect(new_one.css("input[checked]")).to be_empty
  end

  it "saves decisions about warehouses an upload names, and about no others" do
    record = upload
    save_warehouses({ "Shelf N" => "true", StoremateHelpers::SENT => nil, "Never heard of" => "true" })
    expect(response).to redirect_to(admin_storemate_uploads_path)
    expect(StoremateWarehouse.pluck(:name, :counts)).to eq([ [ "Shelf N", true ] ])

    [ {}, { warehouses: "x" }, { warehouses: { "0" => "x" } }, { warehouses: { "0" => { name: [ "Shelf N" ], counts: "false" } } }, { warehouses: { "0" => { name: "Shelf N", counts: "perhaps" } } } ].each do |odd|
      patch admin_storemate_warehouses_path, params: odd
      follow_redirect!
      expect(flash_text).to eq("No decision changed.")
    end
    expect(StoremateWarehouse.pluck(:name, :counts)).to eq([ [ "Shelf N", true ] ])
    expect(record.reload).to be_read
  end

  it "says in a sentence why a file is not taken, and leaves the preview" do
    record = upload
    { {} => "Choose StoreMate's purchases export.", { purchases_file: "a text" } => "Choose StoreMate's purchases export.",
      { purchases_file: storemate_file("a;b\n") } => /\AThese columns are missing: purchase_id, .*\. The export may have changed\.\z/ }.each do |params, sentence|
      post admin_storemate_uploads_path, params: params
      expect(response).to redirect_to(admin_storemate_uploads_path)
      follow_redirect!
      expect(flash_text).to match(sentence)
    end
    expect(StoremateUpload.pluck(:id)).to eq([ record.id ])
  end

  it "has a tab with its number for every list, pages one by 50, and takes an unknown one for the first" do
    decide_warehouses
    kept = stocked_product(skus: %w[made-by-import], origin: "created", managed: true).shop_variants.sole
    started_with(kept, 2)
    shop_stated(kept, 1)
    kept.purchases.create!(quantity: 3, purchased_on: Date.current, source: "manual", entered_by: "anna@example.com")
    record = upload(rows + [
      storemate_row_for(kept, 3, units: storemate_units(free: 2, linked: 1), product_id: 41, variant_id: 70),
      storemate_row(4, units: storemate_units(free: 1), product_id: 42, variant_id: 80, shopify_product_id: "5", shopify_variant_id: "51", product_full_title: "Older statue"),
      storemate_row(5, units: storemate_units(free: 1), variant_id: nil)
    ] + Array.new(60) { |index| storemate_row(100 + index, amount: 4) })

    open_page(record)
    expect(html.css("#lists .tab").map { |tab| [ tab.text.squish, tab["aria-current"] ] }).to eq(
      [ [ "Proposed at a take-over 1", "true" ], [ "Kept by the import 1", nil ], [ "Not linked yet 1", nil ], [ "No variant of the shop 1", nil ], [ "No units 60", nil ], [ "Not readable 1", nil ] ]
    )
    expect(html.at_css("#lists tbody a")["href"]).to eq("#{admin_product_preparation_path(prepared.sources.sole.product_id)}#shop")

    lists = html.css("#lists .tab").map { |tab| tab["href"] }
    cells = lists.map do |address|
      get address.delete_suffix("#lists")
      html.css("#lists tbody tr").map { |row| row.css("td").map { |cell| cell.text.squish } }
    end
    expect(cells[1]).to eq([ [ "Made-up Statue made-by-import, Regular", "3", "2", "1", "not known", "3", "1", "2", "—" ] ])
    expect(cells[2]).to eq([ [ "Older statue", "1", "1", "1", "0", "the product is not linked" ] ])
    expect(cells[3].map(&:last)).to eq([ "no variant in StoreMate" ])
    expect(cells[4].size).to eq(50)
    expect(cells[5]).to eq([ [ "3", "the amount is not a whole number" ] ])

    open_page(record, list: "no_units", page: "2")
    expect(html.css("#lists tbody tr").size).to eq(10)
    open_page(record, list: "nothing")
    expect(html.at_css("#lists .tab[aria-current]").text).to start_with("Proposed")
    [ { page: "99" }, { page: "-1" }, { page: "x" } ].each { |odd| open_page(record, list: "no_units", **odd) }
  end

  it "marks what a person should look at: sales without a variant or on another one, a cancelled sale" do
    decide_warehouses
    open_page(upload([ storemate_row_for(regular, 1, units: storemate_units(free: 2, closed: 1)) ], sales: [ [ 40, nil, 1 ], [ 40, 99, 2 ] ]))

    expect(text("#lists tbody")).to include("1 linked to a cancelled or refunded sale", "1 unit of this product sold without a variant", "2 units of this product sold on a variant the app cannot match")
  end

  it "tells the second of two at once to try again" do
    record = upload
    allow(Stock::Storemate::Lock).to receive(:with_upload_lock).and_yield(false)

    [ -> { upload }, -> { confirm(record, basis: "x") }, -> { delete admin_storemate_upload_path(record) }, -> { save_warehouses({ "Shelf N" => "true" }) } ].each do |act|
      act.call
      follow_redirect!
      expect(flash_text).to eq("Another upload is being read. Try again.")
    end
    expect([ StoremateUpload.pluck(:state), StoremateWarehouse.count ]).to eq([ [ "read" ], 0 ])
  end

  # The customers' columns, a sale's name and a tracking number inside `units`, and the name of the file.
  it "nothing of a customer is kept: not in a table, a log at debug level, a page or a flash" do
    log = StringIO.new
    logger = ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new(log, level: :debug))
    allow(Rails).to receive(:logger).and_return(logger)
    [ ActionController::Base, ActiveRecord::Base, ActionView::Base ].each { |framework| allow(framework).to receive(:logger).and_return(logger) }
    pages = []
    look = -> { pages << response.body }

    canaries_as_values = StoremateHelpers::STOREMATE_COLUMNS.index_with { StoremateHelpers::CANARIES[:sale] }.merge("purchase_id" => 9)
    record = upload(rows + [ canaries_as_values ], sales: [ [ 40, 60, 1 ] ])
    follow_redirect!
    look.call
    save_warehouses({ StoremateHelpers::SENT => "false", "Shelf N" => "true" }, from: admin_storemate_upload_url(record))
    follow_redirect!
    confirm(record)
    follow_redirect!
    look.call
    Stock::Storemate::Holdings::LISTS.each { |list| open_page(record, list: list) && look.call }
    [ "\"#{StoremateHelpers::CANARIES[:sale]}\" x\n", "#{storemate_csv(rows)}\"#{StoremateHelpers::CANARIES[:email]}\" x", "#{StoremateHelpers::CANARIES[:sale]}\n" ].each do |broken|
      post admin_storemate_uploads_path, params: { purchases_file: storemate_file(broken) }
      follow_redirect!
      expect(flash_text).to be_present
      look.call
      post admin_storemate_uploads_path, params: { purchases_file: storemate_file(storemate_csv(rows)), sales_file: storemate_file(broken) }
      follow_redirect!
      look.call
    end

    expect(record.reload).to be_in_use
    kept = [ StoremateUpload, StorematePurchase, StoremateWarehouse, ImportDecision ].flat_map { |model| model.all.map { |row| row.attributes.to_json } }
    expect(kept.size).to be >= 4
    expect_no_canary(kept.join("\n"), "a table")
    expect_no_canary(pages.join("\n"), "a page")
    expect(log.string).to include("stock.storemate_read", "stock.storemate_confirmed", "stock.storemate_refused", "stock.warehouse_decided", "INSERT INTO \"storemate_purchases\"")
    expect_no_canary(log.string, "the log")
    expect(log.string).to match(/Parameters: \{.*"purchases_file"\s*=>\s*"\[FILTERED\]".*"sales_file"\s*=>\s*"\[FILTERED\]"/)
    expect(log.string).to match(/Parameters: \{.*"warehouses"\s*=>\s*"\[FILTERED\]"/)
    # The application's own events name no title, SKU, reference or warehouse.
    expect(log.string.lines.grep(/"event":"stock\./).join).not_to match(/Made-up|made-up|MADE-UP|Shelf/)
  end
end
