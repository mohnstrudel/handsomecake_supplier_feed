require "rails_helper"

# The readings of StoreMate's API on the page "Purchases" (#21): which source
# counts, the button "Read StoreMate again", a reading that waits for a
# person, and the warehouses by their number. And what the other pages say
# where the API counts: nothing about files to export and upload.
RSpec.describe "Admin readings of StoreMate", type: :request do
  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:now) { Time.utc(2026, 12, 25, 10) }
  let(:admin) { create(:admin_user, email: "anna@example.com", password: AdminHelpers::ADMIN_PASSWORD) }
  let(:configured) { StoremateApiHelpers::API_ENV.merge("SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN) }

  around { |example| travel_to(now) { with_env(configured) { example.run } } }

  before { sign_in_admin(admin) }

  def html = Nokogiri::HTML5(response.body)
  def text(selector = "main") = html.at_css(selector)&.text&.squish
  def flash_text = html.at_css(".flash [role]")&.text&.squish
  def purchases(**query) = get(admin_storemate_uploads_path(**query)).then { expect(response).to have_http_status(:ok) }
  def buttons(selector) = html.css("#{selector} form").to_h { |form| [ form.at_css("button").text.squish, [ form["action"], form.at_css("button").key?("disabled") ] ] }
  def units(count, first: 100, **changes) = Array.new(count) { |index| api_unit(first + index, **changes) }
  def kept = StoremateUpload.reading
  def waiting = StoremateUpload.waiting

  # What nothing of this page may touch.
  def untouched = [ Purchase, StockEntry, ShopVariant, ShopProduct, ShopPush, ImportDecision ].map { |model| model.order(:id).map(&:attributes) }

  # A reading that is taken, however far it is from the one before.
  def take(answer) = read_storemate(answer).then { |result| Stock::Storemate::Reading.new.use(result.reading.id, by: "owner@example.com") if result.status == "waiting" }

  # A good reading of 10 units, and an hour later one of 5 that waits.
  def far_apart
    decide_warehouses
    read_storemate(api_answer(units: units(10)))
    travel 1.hour
    read_storemate(api_answer(units: [ *units(4), api_unit(200, warehouse_id: 8, warehouse_name: "Shelf Z") ]))
  end

  describe "the source" do
    it "is the upload until a person chooses the readings, by name, and back" do
      decide_warehouses
      read_storemate(api_answer(units: units(3)))
      before = untouched
      purchases
      expect(html.css("#source li").to_h { |item| [ item["data-source"], item.at_css(".badge")&.text ] }).to eq("api" => nil, "upload" => "in use")
      expect(text("#source [data-source='api']")).to start_with("The app reads StoreMate itself 3 units, 3 free; sales known until 2026-12-25 09:55 UTC")
      expect(text("#source [data-source='upload']")).to eq("You upload an export in use No export is confirmed. Until then nothing is proposed.")

      form = html.at_css("#source form")
      expect(form.css("input").to_h { |field| [ field["name"], field["value"] ] }.except("authenticity_token")).to eq("_method" => "patch", "source" => "api")
      patch admin_storemate_source_path, params: { source: "api" }
      follow_redirect!
      expect(flash_text).to start_with("Your units come from the app's own readings of StoreMate from now on.")
      expect(html.css("#source li").to_h { |item| [ item["data-source"], item.at_css(".badge")&.text ] }).to eq("api" => "in use", "upload" => nil)
      expect(SettingChange.order(:id).last).to have_attributes(key: "STOREMATE_SOURCE")
      expect(StoremateUpload.in_force).to eq(kept)

      patch admin_storemate_source_path, params: { source: "upload" }
      expect(StoremateUpload.in_force).to be_nil
      expect(untouched).to eq(before)
    end

    it "is not the readings while there is none, and nothing else than one of the two" do
      purchases
      expect(buttons("#source")).to eq({})
      expect(text("#source [data-source='api']")).to eq("The app reads StoreMate itself StoreMate has not been read yet.")
      patch admin_storemate_source_path, params: { source: "api" }
      follow_redirect!
      expect(flash_text).to eq("StoreMate has not been read yet, so there is nothing to take your units from.")

      [ { source: "both" }, {}, { source: [ "api" ] } ].each { |params| patch admin_storemate_source_path, params: params }
      expect(Setting.count).to eq(0)
    end

    it "says where what is in force is too old, and what then does not happen" do
      save_setting("STOREMATE_SOURCE", "api")
      read_storemate(api_answer)
      travel 24.hours
      purchases
      expect(text("#source [data-old]")).to eq("That is more than a day ago. Nothing is proposed and no stock file is made until a newer reading is there.")
      read_storemate(api_answer(shopify_sales_synced_at: nil))
      purchases
      expect(text("#source [data-old]")).to start_with("StoreMate does not say until when it knows your sales.")
    end

    it "says of a confirmed export that it is not used now" do
      upload = use_export([ storemate_row(1, units: storemate_units(free: 1)) ])
      get admin_storemate_upload_path(upload)
      expect(html.at_css("main header .badge").text).to eq("in use")
      save_setting("STOREMATE_SOURCE", "api")
      get admin_storemate_upload_path(upload)
      expect(html.at_css("main header .badge").text).to eq("confirmed, not used now")
    end
  end

  describe "the button \"Read StoreMate again\"" do
    it "queues a job, and the page looks for the answer until it is there" do
      stub_storemate(api_answer)
      purchases
      expect(buttons("#reading")).to eq("Read StoreMate again" => [ admin_storemate_readings_path, false ])
      expect { post admin_storemate_readings_path }.to have_enqueued_job(StoremateReadingJob).once
      expect(response).to redirect_to(admin_storemate_uploads_path(asked: now.to_i))
      expect(a_request(:any, /./)).not_to have_been_made
      follow_redirect!
      expect(html.at_css("#reading")["data-controller"]).to eq("refresh")
      expect(buttons("#reading")["Read StoreMate again"].last).to be(true)

      travel 5.seconds
      StoremateReadingJob.perform_now
      purchases(asked: now.to_i)
      expect(html.at_css("#reading")["data-controller"]).to be_nil
      expect(text("#reading")).to include("Last read 2026-12-25 10:00 UTC. StoreMate knew your sales until 2026-12-25 09:55 UTC.")
      expect(a_request(:get, StoremateApiHelpers::API_URL)).to have_been_made.once
    end

    it "stops looking after three minutes" do
      purchases(asked: now.to_i)
      expect(html.at_css("#asked")).to be_present
      travel 3.minutes
      purchases(asked: now.to_i)
      expect(html.at_css("#asked")).to be_nil
    end

    it "asks nobody while reading is off or the app has no access, and says so" do
      { "STOREMATE_READING" => "Reading StoreMate is switched off.", "STOREMATE_API_TOKEN" => "The app has no access to StoreMate: its address or its key is missing.",
        "STOREMATE_API_HOST" => "The app has no access to StoreMate: its address or its key is missing." }.each do |key, words|
        with_environment(key => nil) do
          purchases
          expect(text("#not-readable")).to start_with(words)
          expect(buttons("#reading")["Read StoreMate again"].last).to be(true)
          expect { post admin_storemate_readings_path }.not_to have_enqueued_job
          follow_redirect!
          expect(flash_text).to start_with("StoreMate was not asked")
        end
      end
    end

    it "says what the last try brought, that none was good for hours, and which orders StoreMate lacks" do
      read_storemate(api_answer(failed_sales_count: 2))
      purchases
      expect(html.at_css("#late, #refused")).to be_nil
      expect(text("#failed-sales")).to start_with("2 orders could not be loaded into StoreMate.")
      travel 3.hours + 1.second
      read_storemate({ status: 401, body: "" })
      purchases
      expect(text("#refused")).to include("StoreMate refused the token (HTTP 401). It was not tried again. The reading before it stays.")
      expect(text("#late")).to start_with("There was no good reading for more than 3 hours.")
    end
  end

  describe "a reading that waits" do
    it "says what changed and offers two answers" do
      purchases
      expect(html.at_css("#waiting-reading")).to be_nil
      far_apart
      purchases

      expect(html.css("#waiting-reading tbody tr").map { |row| row.css("td").map { |cell| cell.text.squish } }).to eq([
        [ "Units", "10", "5", "−5 (−50 %)" ], [ "Free", "10", "4", "−6 (−60 %)" ], [ "Purchases", "1", "1", "the same" ], [ "Units in Shelf N", "10", "4", "−6 (−60 %)" ], [ "Units in Shelf Z", "0", "1", "+1" ]
      ])
      expect(buttons("#waiting-reading").transform_values(&:first)).to eq("Use this reading" => use_admin_storemate_reading_path(waiting), "Leave it" => leave_admin_storemate_reading_path(waiting))
      expect(text("#source [data-source='api']")).to include("10 units, 10 free")
    end

    it "is taken by name, and nothing else is written" do
      far_apart
      before, asked = untouched, waiting
      post use_admin_storemate_reading_path(asked)
      follow_redirect!
      expect(flash_text).to start_with("This is the last good reading now").and end_with("No purchase was recorded and no stock was written.")
      expect(kept).to have_attributes(id: asked.id, confirmed_by: "anna@example.com")
      expect(html.at_css("#waiting-reading")).to be_nil
      expect(untouched).to eq(before)

      post use_admin_storemate_reading_path(asked)
      follow_redirect!
      expect(flash_text).to start_with("Nothing was changed: this reading does not wait any more")
    end

    it "is left alone by name, and the page says so while StoreMate says the same" do
      far_apart
      before, asked = kept, waiting
      post leave_admin_storemate_reading_path(asked)
      follow_redirect!
      expect(flash_text).to start_with("The reading was left alone")
      expect([ kept, asked.reload.state, asked.confirmed_by ]).to eq([ before, "left", "anna@example.com" ])
      expect(text("#left")).to start_with("StoreMate still says what anna@example.com left alone")
    end

    it "is opened with its own lists and the same two answers" do
      far_apart
      get admin_storemate_reading_path(waiting)
      expect(html.at_css("main header .badge").text).to eq("waits for you")
      expect(buttons("main header").keys).to eq([ "Use this reading", "Leave it" ])
      get admin_storemate_reading_path(kept)
      expect(buttons("main header")).to eq({})
    end
  end

  describe "a reading's page" do
    it "shows its figures, its lists and what is unclear, and no word of a file" do
      decide_warehouses
      juna = stocked_product(skus: %w[made-up-juna]).shop_variants.sole
      juna.update_columns(managed_since: nil, managed_by: nil)
      juna.shop_product.update_columns(origin: "existing")
      shop = api_shop(juna)
      read_storemate(api_answer(units: [ *units(3, **shop), api_unit(200, purchase_id: 2, product_id: 41, variant_id: nil) ], sales: [ api_sale, api_sale(variant_id: nil, quantity: 2) ], without_units: [ api_without_units(3, product_id: 42) ]))

      get admin_storemate_reading_path(kept)
      expect(html.css("#figures dl > div").to_h { |figure| [ figure.at_css("dt").text, figure.at_css("dd").text ] }).to eq(
        "purchases" => "3", "units" => "4", "linked to a sale" => "0", "left out without a sale" => "0", "without a sale, counted" => "4", "sold and not linked yet" => "3", "free" => "3"
      )
      expect(text("#figures")).to include("1 unit bought and not entered in StoreMate.")
      expect(html.css("#lists .tab").map { |tab| tab.text.squish }).to eq([ "Proposed at a take-over 1", "Kept by the import 0", "Not linked yet 0", "No variant of the shop 1", "Units missing 1", "Sold, variant not clear 1" ])
      expect(text("#lists tbody tr")).to include("no proposal: sales of this product have no clear variant")
      expect(html.at_css("#lists td[data-label='Proposal']").text).to eq("—")

      Stock::Storemate::Holdings::API_LISTS.each do |list|
        get admin_storemate_reading_path(kept, list: list)
        expect(response).to have_http_status(:ok)
        expect(text).not_to match(/export|upload/i)
      end
      expect(text("#lists tbody")).to eq("Made-up Statuenone2")
      get admin_storemate_reading_path(kept, list: "unreadable")
      expect(html.at_css("#lists .tab[aria-current]").text).to start_with("Proposed")
    end

    it "of one whose purchases are gone shows its counts, and there is none of an upload or a refusal" do
      read_storemate(api_answer(units: units(10)))
      first = kept
      travel 1.hour
      read_storemate(api_answer(units: units(9)))
      get admin_storemate_reading_path(first)
      expect(text).to include("Its purchases are gone; its numbers stay.")
      expect(html.at_css("#lists, #warehouses")).to be_nil

      read_storemate({ status: 500, body: "" })
      upload = use_export([ storemate_row(1) ])
      [ StoremateUpload.last_reading, upload ].each do |row|
        get admin_storemate_reading_path(row)
        expect(response).to have_http_status(:not_found)
      end
    end
  end

  describe "the warehouses of the readings" do
    it "are decided by StoreMate's number, new ones are named on the page, and a rename is said" do
      decide_warehouses
      read_storemate(api_answer(units: [ *units(4), api_unit(200, warehouse_id: 8, warehouse_name: "Shelf Z") ]))
      purchases
      expect(text("#undecided")).to start_with("1 unit without a sale is in a warehouse nobody decided about: Shelf Z. Nothing is proposed for the 1 variant with such a unit.")

      get admin_storemate_reading_path(kept)
      fields = html.css("#warehouses form li").map { |item| [ item.at_css("input[type='hidden']").then { |field| [ field["name"], field["value"] ] }, item.at_css("input[checked]")&.[]("value"), item.at_css(".badge")&.text ] }
      expect(fields).to eq([ [ [ "warehouses[0][number]", "3" ], "true", nil ], [ [ "warehouses[1][number]", "8" ], nil, "new" ] ])

      patch admin_storemate_warehouses_path, params: { warehouses: { "0" => { number: "3", counts: "true" }, "1" => { number: "8", counts: "false" } } }
      expect(StoremateWarehouse.by_number.order(:warehouse_id).map { |one| [ one.warehouse_id, one.counts, one.decided_by ] }).to eq([ [ 3, true, "anna@example.com" ], [ 8, false, "anna@example.com" ] ])
      expect(StoremateWarehouse.decisions).to eq("Shelf N" => true, StoremateHelpers::SENT => false, StoremateHelpers::WAITING => false)

      travel 1.hour
      read_storemate(api_answer(units: [ *units(4), api_unit(200, warehouse_id: 8, warehouse_name: "Shelf Y") ]))
      get admin_storemate_reading_path(kept)
      expect(html.css("#warehouses [data-renamed]").map(&:text)).to eq([ "renamed in StoreMate, was “Shelf Z”" ])
      purchases
      expect(html.at_css("#undecided")).to be_nil
    end
  end

  describe "a warehouse left out by its name" do
    def chosen = html.css("#warehouses form li").map { |item| item.at_css("input[checked]")&.[]("value") }

    it "is never preselected as counting: two have the name, or nothing was taken over yet" do
      decide_warehouses("Shelf N" => false, "Shelf Y" => true)
      read_storemate(api_answer(units: [ api_unit(1), api_unit(2, warehouse_id: 4), api_unit(3, warehouse_id: 5, warehouse_name: "Shelf Z") ]))
      expect(StoremateWarehouse.by_number).to be_empty
      get admin_storemate_reading_path(kept)
      expect(chosen).to match_array([ "false", "false", nil ])
    end
  end

  it "says in the answer to “Use this reading” whether the units come from it" do
    { "upload" => "This is the last good reading now, but it is not used: your units come from the export you uploaded.", "api" => "Your units are taken from this reading from now on." }.each do |source, sentence|
      StorematePurchase.delete_all
      StoremateUpload.delete_all
      far_apart
      with_environment("STOREMATE_SOURCE" => source) do
        post use_admin_storemate_reading_path(waiting)
        follow_redirect!
      end
      expect(flash_text).to start_with(sentence)
    end
  end

  describe "an upload's page while the readings count" do
    def upload = Stock::Storemate::Intake.new(by: "anna@example.com").call(purchases: storemate_file(storemate_csv([ storemate_row(1, units: storemate_units(free: 1)) ])))

    it "says that its export is not used now, and that a decision by the name moves the one taken over" do
      record = upload
      get admin_storemate_upload_path(record)
      expect(text("#warehouses")).to include("the proposals of the export in use change with it.")
      expect(text("#warehouses")).not_to include("The app takes your units")

      decide_warehouses
      read_storemate(api_answer(units: units(3)))
      save_setting("STOREMATE_SOURCE", "api")
      travel 25.hours
      get admin_storemate_upload_path(record)
      expect(text("#figures")).to include("The app takes your units from its own readings of StoreMate now, not from here.")
      expect(text("#figures")).not_to include("upload a new one")
      expect(text("#confirmation")).to include("Nothing changes by it now", "The confirmed export counts once you choose “You upload an export”").and(satisfy { |said| said.exclude?("proposes") })
      expect(html.at_css("#confirmation form")["data-turbo-confirm"]).to eq("Confirm this export? It is not used while the app reads StoreMate itself.")
      expect(html.at_css("#confirmation form input[type='submit']")["value"]).to eq("Confirm this export")
      expect(text("#warehouses")).to include("The app takes your units from those readings now.", "It also holds for the warehouse of the same name in the app's own readings, until you decide about that one")
      expect(text("#warehouses")).not_to include("export in use")
    end
  end

  describe "the pages that use StoreMate's units" do
    let!(:supplier) { create(:fnc_supplier) }

    before do
      decide_warehouses
      stock_file_basis(supplier)
      store_inventory(shop_rows, at: now - 10.minutes)
      save_setting("STOREMATE_SOURCE", "api")
    end

    # Of StoreMate's files; the shop's own export stays a word of the stock file's page.
    def expect_no_file_of_storemate = expect(text).not_to match(/StoreMate(?:'s)? export|both files|second StoreMate file|upload (?:a new|one|them)|Use this export/i)

    it "say what to do in StoreMate or with the button, and ask for no file" do
      paths = [ admin_shop_inventory_files_path, units_admin_shop_inventory_files_path(show: "all"), admin_shop_inventory_take_overs_path ]
      paths.each { |path| get(path).then { expect_no_file_of_storemate } }
      get paths.first
      expect(text).to include("StoreMate has not been read yet, so the app does not know which units are yours.")

      tavi = { product_id: 402, shopify_product_id: "gid://shopify/Product/2" }
      take(api_answer(units: [ api_unit(1, variant_id: 621, shopify_variant_id: "gid://shopify/ProductVariant/21", **tavi), api_unit(2, purchase_id: 2, product_id: 90, variant_id: 91, product_title: "Made-up Elsewhere") ], shopify_sales_synced_at: 20.minutes.ago.utc.iso8601))
      paths.each { |path| get(path).then { expect_no_file_of_storemate } }
      get paths.first
      expect(text).to include("Read by the app. StoreMate knew your sales until", "StoreMate has units the app cannot match with a product of the shop.", "Wait until StoreMate has loaded its orders again")
      looked_at("units")
      get paths.first
      expect_no_file_of_storemate
      expect(text("#looked-at-units .note-success")).to eq("All of them were looked at. An entry comes back when it is new or has more units.")

      take(api_answer(units: [ api_unit(1, variant_id: 621, shopify_variant_id: "gid://shopify/ProductVariant/21", **tavi) ]))
      get admin_shop_inventory_file_path(stock_maker.one_product("gid://shopify/Product/2"))
      expect(text).to include("and StoreMate, which knew the sales until 2026-12-25 09:55 UTC")
      expect_no_file_of_storemate
      travel 25.hours
      get paths.first
      expect(text).to include("What the app knows from StoreMate is more than 24 hours old")
      expect_no_file_of_storemate
    end

    it "say where units of a purchase are missing beside the free ones" do
      elsewhere = { product_id: 90, variant_id: 91, product_title: "Made-up Elsewhere" }
      take(api_answer(units: [ api_unit(2, purchase_id: 2, **elsewhere) ], without_units: [ api_without_units(2, **elsewhere), api_without_units(3, product_id: 92, product_title: "Made-up Nowhere") ]))
      get units_admin_shop_inventory_files_path
      said = html.css("[data-entry]").map { |row| row.text.squish }
      expect(said.first).to include("Made-up Elsewhere", "1 free unit", "Not all units of this purchase are entered in StoreMate, so there may be more.")
      expect(said.last).to include("Made-up Nowhere", "no units", "StoreMate has a purchase and no units for it.")
      expect(html.css("[data-partly]").size).to eq(1)
    end

    it "say how many orders StoreMate could not load, while the reading is in force alone" do
      juna = waiting_products({ "Juna" => { "made-up-juna" => 4 } }, supplier: supplier).fetch("Juna")
      read_waiting
      shop = api_shop(variant_of("made-up-juna"))
      paths = [ admin_shop_inventory_take_overs_path, admin_product_preparation_path(juna.supplier_product), admin_shop_inventory_files_path ]
      said = -> { paths.map { |path| get(path).then { text("#failed-sales") } } }
      take(api_answer(units: units(3, **shop), failed_sales_count: 2))
      sentence = "2 orders could not be loaded into StoreMate. A unit sold with one of them looks free here. Look at them in StoreMate."
      expect(said.call).to eq([ sentence ] * 3)

      take(api_answer(units: units(3, **shop)))
      expect(said.call).to eq([ nil ] * 3)
      take(api_answer(units: units(3, **shop), failed_sales_count: 2))
      use_export([ storemate_row(1, units: storemate_units(free: 1)) ])
      save_setting("STOREMATE_SOURCE", "upload")
      expect(said.call).to eq([ nil ] * 3)
    end

    it "have words for every reason" do
      Stock::Storemate::ShopUnits::DOUBTS.each { |doubt| expect(ApplicationController.helpers.inventory_beside_text(doubt)).to all(be_present) }
      expect(Admin::StoremateHelper::DOUBTS.keys).to eq(Stock::Storemate::Holdings::DOUBTS)
      expect(Admin::StoremateHelper::DOUBTS_IN_SHORT.keys).to eq(Stock::Storemate::Holdings::DOUBTS)
      expect(Admin::StoremateHelper::LISTS.keys).to eq(Stock::Storemate::Holdings::API_LISTS)
      expect(Admin::StockTakeOversHelper::API_BASIS_WORDS.keys).to match_array(OlderProducts::TakeOvers::BASES - %w[export])
      expect(Admin::StoremateHelper::READING_STATES.keys).to match_array(StoremateUpload::STATES["api"])
      expect(ApplicationController.helpers.inventory_beside_text(:units_missing).first).to eq("Units are missing in StoreMate")
      with_environment("STOREMATE_SOURCE" => nil) do
        Setting.delete_all
        expect(ApplicationController.helpers.inventory_beside_text(:units_missing).first).to eq("A purchase without units in StoreMate")
      end
    end

    it "say at a take-over where the number comes from, on the list and on the product's page" do
      juna = waiting_products({ "Juna" => { "made-up-juna" => 4 } }, supplier: supplier).fetch("Juna")
      read_waiting
      variant = variant_of("made-up-juna")
      shop = api_shop(variant)
      said = lambda do
        get admin_shop_inventory_take_overs_path
        expect_no_file_of_storemate
        list = [ text("[data-cell='basis']"), html.at_css("input[type='number']")["value"] ]
        get admin_product_preparation_path(juna.supplier_product)
        expect(text("#stock")).not_to match(/StoreMate's export/)
        [ list, [ text("#export_#{variant.id}"), html.at_css("#units_#{variant.id}")["value"] ] ]
      end

      take(api_answer(units: units(3, **shop), sales: [ api_sale ]))
      sentence = "StoreMate: 3 units, 3 free (0 with a sale, 0 left out), 1 sold and not linked yet: 2 proposed. Sales since 2026-12-25 09:55 UTC are not in it."
      expect(said.call).to eq([ [ sentence, "2" ], [ sentence, "2" ] ])

      take(api_answer(units: units(3, **shop), sales: [ api_sale(variant_id: nil) ]))
      list, page = said.call
      expect([ list.last, page.last ]).to eq([ nil, nil ])
      expect(list.first).to start_with("Units of this product were sold in StoreMate without a variant")
      expect(page.first).to start_with("StoreMate: units of this product were sold in StoreMate without a variant")
      expect([ list.first, page.first ]).to all(include("or on a variant the app cannot match"))
      get admin_storemate_reading_path(kept, list: "sold_unplaced")
      expect(text("#lists")).to include("or on a variant the app cannot match")
      expect(html.css("#stock .note-review").map(&:text).grep(/sold without a variant/)).to eq([])

      take(api_answer(units: units(3, variant_id: nil, sku: "MADE-UP-JUNA")))
      expect(said.call.last.first).to start_with("StoreMate: StoreMate names this product or its SKU in a purchase")
    end
  end
end
