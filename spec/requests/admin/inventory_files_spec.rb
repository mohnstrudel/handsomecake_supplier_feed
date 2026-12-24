require "rails_helper"

# The pages "Stock file" (#51, the revised plan's third pull request): what
# has to be in place, the try with one product, the whole file, the
# download, what the next reading of the shop says, and the undo. Nothing
# goes to the shop, and nobody is asked. Every name is made up.
RSpec.describe "Admin stock file", type: :request do
  let(:admin) { create(:admin_user, email: "anna@example.com", password: AdminHelpers::ADMIN_PASSWORD) }
  let(:now) { Time.utc(2026, 12, 25, 10) }
  let!(:supplier) { create(:fnc_supplier) }

  around do |example|
    travel_to(now) { with_env("SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN) { example.run } }
  end

  before { sign_in_admin(admin) }

  def html = Nokogiri::HTML5(response.body)
  def text(selector = "main") = html.at_css(selector)&.text&.squish
  def flash_text = html.at_css(".flash [role]")&.text&.squish
  def checks = html.css("[data-check]").to_h { |check| [ check["data-check"], check.at_css(".badge").text ] }
  def open_page(**query)
    get admin_shop_inventory_files_path(**query)
    expect(response).to have_http_status(:ok)
  end

  def make(**params)
    post admin_shop_inventory_files_path, params: params
    follow_redirect!
  end

  def in_place
    stock_file_basis(supplier)
    store_inventory(shop_rows)
    use_export(usual_purchases)
  end

  it "is linked from the class it is about" do
    in_place
    get admin_shop_inventory_path(tab: "no_longer_listed")

    expect(html.css("main a").map { |link| link["href"] }).to include("/admin/shop_inventory/files")
  end

  describe "before everything is in place" do
    it "says what is missing and what to do, offers no file, and makes none" do
      open_page

      expect(checks).to eq("the-shop-read-today" => "missing", "the-supplier-s-catalogue-read-twice" => "missing", "your-units-from-storemate" => "missing", "your-shop-s-columns-pasted" => "missing", "units-without-a-product-looked-at" => "waiting")
      expect(text("[data-check='your-units-from-storemate']")).to include("No StoreMate export is in use", "Upload one on the page “Purchases”")
      expect(html.css("main form[method='post']").map { |form| form["action"] }).to eq([ "/admin/shop_inventory/files/header" ])

      make(kind: "whole")
      expect(flash_text).to include("The shop's inventory has not been read yet.", "No StoreMate export is in use")
      expect(InventoryFile.count).to eq(0)
    end

    it "is open with an old reading, and refuses by the time of the click, not of the page" do
      in_place
      open_page
      expect(checks.values.uniq).to eq([ "in place" ])
      travel 25.hours
      make(kind: "one_product", product: "1")

      expect(flash_text).to include("The shop was last read more than 24 hours ago.", "The StoreMate export in use is more than 24 hours old")
      expect(InventoryFile.count).to eq(0)
    end
  end

  describe "the try with one product" do
    before { in_place }

    it "offers the products of the file, one with an open order first, and finds one by title or SKU" do
      open_page
      expect(html.css("[data-choice]").map { |choice| [ choice["data-choice"], choice.text.squish ] }).to eq([
        [ "1", "Made-up Saga - Orrin | by Nimbus Studio 3 to 1 on hand · 1 unit ordered" ], [ "2", "Made-up Saga - Tavi | by Nimbus Studio 5 to 1 on hand" ]
      ])
      expect(html.css("#one-product input[type='radio'][checked]")).to be_empty
      expect(html.css("[data-figure]").to_h { |figure| [ figure["data-figure"], figure.text ] }).to eq("to-change" => "2", "to-zero" => "1", "to-own" => "1", "right" => "1")
      expect(text("#whole")).to include("It is not offered yet:", "First try the file with one product.")
      expect(html.css("#whole form")).to be_empty

      open_page(q: "tavi-r")
      expect(html.css("[data-choice]").map { |choice| choice["data-choice"] }).to eq([ "2" ])
      open_page(q: "nothing")
      expect(text("#try")).to include("No product of the file matches “nothing”.")
    end

    it "makes the file, shows each row with its numbers, and says what to do in Shopify" do
      make(kind: "one_product", product: "1")

      expect(flash_text).to eq("The file is ready. Look through it, then download it. Nothing has changed in the shop.")
      expect(html.css("[data-row='1'] [data-cell]").to_h { |cell| [ cell["data-cell"], cell.text.squish ] })
        .to eq("before" => "3", "new" => "1", "ordered" => "1", "set-aside" => "0", "available" => "0", "outcome" => "not checked yet")
      expect(text("#import")).to include("Export", "All states", "Download the file", "Do not open and save it in Excel", "Upload file", "Start import", "Read the shop's inventory")
      expect(html.at_css("#import a.btn").to_h).to include("href" => "/admin/shop_inventory/files/#{InventoryFile.sole.id}/download", "data-turbo" => "false")
    end

    it "asks to choose where nothing was chosen" do
      make(kind: "one_product")
      expect(flash_text).to start_with("There is nothing to change for this product now")
      make(kind: "other")
      expect(flash_text).to eq("Choose a product first.")
    end

    it "gives the file as a download that is kept nowhere, and none once it is out of date" do
      make(kind: "one_product", product: "1")
      file = InventoryFile.sole
      get download_admin_shop_inventory_file_path(file)

      expect([ response.headers["Content-Type"], response.headers["Cache-Control"] ]).to eq([ "text/csv; charset=utf-8", "no-store" ])
      expect(response.headers["Content-Disposition"]).to include("attachment; filename=\"stock-file-#{file.id}-one-product.csv\"")
      expect(response.body.force_encoding("UTF-8")).to eq(InventoryFiles::Csv.generate(file.rows, location: "Main Warehouse", columns: file.header.columns))

      store_inventory(shop_rows(orrin: [ 1, 2, 1 ]))
      get download_admin_shop_inventory_file_path(file)
      expect(response).to redirect_to(admin_shop_inventory_file_path(file))
      follow_redirect!
      expect(flash_text).to start_with("This file is out of date")
    end

    it "says after the next reading that it worked, and offers the whole file then" do
      file = tried
      get admin_shop_inventory_file_path(file)

      expect(html.css("#outcomes li").map { |line| [ line["data-outcome"], line.text.squish ] }).to eq([ [ "as_said", "1 of 1 row: as the file said" ] ])
      expect(text("#others")).to eq("No other variant of the shop has another number on hand than when the file was made.")
      expect(html.at_css("#check a.btn").text).to eq("Go on to the whole file")
      expect(html.at_css("#import")).to be_nil

      use_export(usual_purchases)
      open_page
      expect(text("#worked")).to include("The try worked", "file #{file.id}")
      expect(html.at_css("#whole form button").text).to eq("Make the whole file")
      expect(text("[data-file='#{file.id}']")).to include("Try with one product", "1 row", "anna@example.com", "worked")
    end

    it "says that the shop has none of its numbers yet" do
      file = stock_maker.one_product("gid://shopify/Product/1")
      get admin_shop_inventory_file_path(file)
      expect(text("#check")).to include("The shop has not been read since this file was made.")
      travel 1.minute
      read_shop_again(shop_rows)
      get admin_shop_inventory_file_path(file)

      expect(text("#check")).to include("1 of 1 row: not changed", "The shop has none of the file's numbers.")
      expect(html.at_css("#import")).to be_present
    end

    it "holds the whole file back while another variant changed, until a person says why" do
      file = stock_maker.one_product("gid://shopify/Product/1")
      travel 1.minute
      read_shop_again([ file_row(1, "Orrin", sku: "ORRIN", level: [ 0, 1, 1 ]), *shop_rows(mira: [ 3, 3, 0 ]).drop(1) ])
      use_export(usual_purchases)
      get admin_shop_inventory_file_path(file)

      expect(text("#others")).to include("1 other variant has another number on hand", "Made-up Saga - Mira | by Nimbus Studio: 4 to 3")
      expect(html.css("#check a.btn-primary")).to be_empty
      open_page
      expect(text("#whole")).to include("First try the file with one product.")

      post confirm_others_admin_shop_inventory_file_path(file), params: { reading: "0" }
      follow_redirect!
      expect(flash_text).to start_with("Not saved")
      post confirm_others_admin_shop_inventory_file_path(file), params: { reading: file.reload.checked_reading_id }
      follow_redirect!
      expect(text("#others")).to include("anna@example.com said", "that the import did not do this.")
      looked_at("products")
      open_page
      expect(html.at_css("#whole form button")).to be_present
    end
  end

  describe "the whole file" do
    before do
      in_place
      tried
      use_export(usual_purchases)
    end

    it "is made with one click and says its rows" do
      make(kind: "whole")

      expect(InventoryFile.last).to have_attributes(kind: "whole", rows_count: 1, made_by: "anna@example.com")
      expect(html.css("[data-row]").map { |row| row["data-row"] }).to eq([ "21" ])
    end

    it "says to upload the export again first, where the shop was read after it" do
      open_page
      expect(html.at_css("#export-first")).to be_nil
      travel 1.minute
      store_inventory(shop_rows)
      open_page

      expect(text("#export-first")).to start_with("1 variant with free units of your own would be left out, because the StoreMate export is older")
      expect(html.at_css("#whole form button")).to be_present
    end

    it "waits for a person who looked at the listings the app cannot read, each a link, with their number" do
      catalogue_card("【PRE-ORDER】星空 1:6 レム", id: 501, walk: CatalogWalk.last, url: "https://www.example.com/made-up/501")
      open_page

      expect(html.css("#looked-at-listings li a").map { |link| [ link.text, link["href"] ] }).to eq([ [ "【PRE-ORDER】星空 1:6 レム", "https://www.example.com/made-up/501" ] ])
      expect(html.at_css("#looked-at-listings button").text).to eq("I have looked at this listing")
      expect(html.css("#whole form")).to be_empty
      digest = html.at_css("#looked-at-listings input[name='digest']")["value"]

      post looked_at_admin_shop_inventory_files_path, params: { kind: "listings", digest: "another" }
      follow_redirect!
      expect(flash_text).to start_with("Nothing was saved: the list has changed")
      post looked_at_admin_shop_inventory_files_path, params: { kind: "listings", digest: digest }
      follow_redirect!
      expect(text("#looked-at-listings")).to include("anna@example.com looked at these")
      expect(html.at_css("#whole form button")).to be_present
    end

    it "asks to look through the products it is about, with their number, and again when one is added" do
      InventoryConfirmation.where(kind: "products").delete_all
      open_page
      expect(text("#whole")).to include("Look through the products that are “No longer listed” first")
      expect(text("#looked-at-products")).to include("2 products are “No longer listed”")
      expect(html.at_css("#looked-at-products a")["href"]).to eq("/admin/shop_inventory?tab=no_longer_listed#list")
      expect(html.at_css("#looked-at-products button").text).to eq("I have looked through these 2 products")

      post looked_at_admin_shop_inventory_files_path, params: { kind: "products", digest: html.at_css("#looked-at-products input[name='digest']")["value"] }
      follow_redirect!
      expect(text("#looked-at-products")).to include("anna@example.com looked through 2 products", "until another product is added")
      expect(html.at_css("#whole form button")).to be_present
    end

    it "asks for a word where the second StoreMate file has no entry, and says where that file comes from" do
      use_export(usual_purchases, sales: [])
      open_page
      expect(checks["your-units-from-storemate"]).to eq("missing")
      expect(text("#ready")).to include("does not say when it was exported", "export both files anew in StoreMate", "short script for StoreMate's console")
      expect(text("#looked-at-sales")).to include("has no entry")

      post looked_at_admin_shop_inventory_files_path, params: { kind: "sales", digest: html.at_css("#looked-at-sales input[name='digest']")["value"] }
      follow_redirect!
      expect(text("#looked-at-sales")).to include("anna@example.com said", "This counts for this upload.")
      expect(html.at_css("#whole form button")).to be_present
    end
  end

  describe "the units without a product" do
    before { in_place }

    def strays(count) = (1..count).map { |id| storemate_row(100 + id, product_full_title: "Made-up Stray #{format('%03d', id)}", variant_sku: "S-#{id}", variant_id: 700 + id, units: storemate_units(free: id == 77 ? 3 : 1)) }
    def entries = html.css("[data-entry]").map { |entry| entry["data-entry"] }
    def save(**more)
      post looked_at_admin_shop_inventory_files_path, params: { kind: "units", seen: html.css("#save input[name='seen[]']").map { |input| input["value"] }, **more }
      follow_redirect!
    end

    it "are looked at page by page: a save takes the page and nothing else, and the file waits for the last" do
      use_export([ *usual_purchases, *strays(120), storemate_row(9, amount: "x") ])
      open_page
      expect(text("#looked-at-units")).to include("121 entries", "121 of 121 still to look at")
      expect(html.at_css("#looked-at-units a.btn-primary")["href"]).to eq("/admin/shop_inventory/files/units")
      expect(html.css("#looked-at-units form, #one-product, #whole form")).to be_empty

      get units_admin_shop_inventory_files_path
      expect([ entries.size, entries.first ]).to eq([ 50, "purchase 177" ])
      expect(text("#units")).to include("0 of 121 looked at", "3 free units", "page 1 of 3")
      expect(html.at_css("[data-entry='purchase 177'] a")["href"]).to eq("/admin/shop_inventory?q=Made-up+Stray+077")
      get units_admin_shop_inventory_files_path(page: 2)
      second = entries
      expect(html.at_css("#save button").text).to eq("I have looked at these 50 entries")
      save
      expect(flash_text).to eq("Saved: you looked at 50 entries.")
      expect(InventoryConfirmation.sole.shown.map { |entry| entry["id"] }).to eq(second)
      expect(text("#progress")).to include("50 of 121 looked at")
      expect(entries & second).to eq([])

      save
      expect(entries.size).to eq(21)
      expect(text("[data-entry^='upload']")).to eq("not known Line 124 of the export could not be read")
      open_page
      expect(checks["units-without-a-product-looked-at"]).to eq("missing")
      get units_admin_shop_inventory_files_path
      save
      expect(text("#none")).to include("Nothing is left to look at.")
      open_page
      expect(checks["units-without-a-product-looked-at"]).to eq("in place")
      expect(html.at_css("#one-product")).to be_present
    end

    it "are found by title or SKU, a save of what was found takes that alone, and all can be shown" do
      use_export([ *usual_purchases, *strays(60) ])
      get units_admin_shop_inventory_files_path(q: "stray 01")
      expect(entries.size).to eq(10)
      save(q: "stray 01")
      expect(text("#none")).to include("Nothing left to look at matches “stray 01”.")
      expect(InventoryConfirmation.sole.shown_count).to eq(10)

      get units_admin_shop_inventory_files_path(q: "s-12", show: "all")
      expect([ entries, html.css("#save").size, text("[data-entry]") ]).to match([ [ "purchase 112" ], 0, include("looked at") ])
    end

    it "keep nothing where one of the page is another by now" do
      use_export([ *usual_purchases, *strays(2) ])
      get units_admin_shop_inventory_files_path
      use_export([ *usual_purchases, *strays(1), storemate_row(102, product_full_title: "Made-up Stray 002", variant_sku: "S-2", variant_id: 702, units: storemate_units(free: 5)) ])
      save

      expect(flash_text).to start_with("Nothing was saved: the list has changed")
      expect([ InventoryConfirmation.count, request.path ]).to eq([ 0, "/admin/shop_inventory/files/units" ])
    end

    it "are not shown before the shop was read" do
      ShopInventoryReading.update_all(shop_domain: "another-shop.myshopify.com")
      use_export([ *usual_purchases, *strays(2) ])
      open_page
      expect(html.at_css("#looked-at-units")).to be_nil
      expect(checks["units-without-a-product-looked-at"]).to eq("waiting")
    end
  end

  describe "the first line of the shop's own export" do
    before { in_place }

    def paste(line)
      post header_admin_shop_inventory_files_path, params: { header_line: line }
      follow_redirect!
    end

    it "is pasted once, and the file is written with its spelling" do
      InventoryHeader.delete_all
      open_page
      expect(checks["your-shop-s-columns-pasted"]).to eq("missing")
      expect(html.at_css("#columns details")["open"]).to be_present
      expect(html.css("#one-product")).to be_empty

      paste((InventoryFiles::Csv::HEADERS.map { |name| name.sub(/Option(\d)/, 'Option \1') } + [ "HS Code" ]).join(","))
      expect(flash_text).to start_with("Saved.")
      expect(text("#columns")).to include("Saved by anna@example.com")
      make(kind: "one_product", product: "1")
      get download_admin_shop_inventory_file_path(InventoryFile.sole)
      expect(response.body.lines.first).to start_with("Handle,Title,Option 1 Name,Option 1 Value")
    end

    it "says plainly which columns are missing, and keeps and repeats nothing of what it refused" do
      paste("Handle,Title,Available,Made-up secret title")

      expect(flash_text).to include("these columns are missing in the line you pasted: Option1 Name", "On hand (current), On hand (new).", "choose “All states”")
      expect(response.body).not_to include("Made-up secret title")
      paste("Handle,Title\nmade-up,Made-up secret title")
      expect(flash_text).to start_with("Nothing was saved: that is more than one line.")
      expect(InventoryHeader.count).to eq(1)
      expect(ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters).filter("header_line" => "x")).to eq("header_line" => "[FILTERED]")
    end

    it "names on the first try's page what the file leaves out, before the import and after it" do
      file = stock_maker.one_product("gid://shopify/Product/1")
      get admin_shop_inventory_file_path(file)
      expect(text("#left-out")).to include("HS Code, COO, Bin name", "Nobody has tried yet")

      travel 1.minute
      read_shop_again([ file_row(1, "Orrin", sku: "ORRIN", level: [ 0, 1, 1 ]), *shop_rows.drop(1) ])
      get admin_shop_inventory_file_path(file)
      expect(text("#look-at")).to include("are HS Code, COO, Bin name as they were before?")
    end
  end

  it "says what a cancelled order does: before, with the steps, and after the import" do
    in_place
    sentence = "do not let Shopify restock it, unless you have that unit yourself"
    open_page
    expect(text("#cancelled")).to include(sentence)
    file = stock_maker.one_product("gid://shopify/Product/1")
    get admin_shop_inventory_file_path(file)
    expect(text("#import")).to include(sentence, "You do not have to wait for a mail.", "One comes only where Shopify left a row alone")
    travel 1.minute
    read_shop_again([ file_row(1, "Orrin", sku: "ORRIN", level: [ 0, 1, 1 ]), *shop_rows.drop(1) ])
    get admin_shop_inventory_file_path(file)
    expect(text("#check")).to include(sentence)
  end

  it "keeps the capital of a name inside a sentence" do
    # Not kept at the location, and in the class like the others: the shop had it before the catalogue was read.
    unstocked = file_row(5, "Juno", level: nil)
    stock_file_basis(supplier, rows: [ *shop_rows, unstocked ])
    store_inventory([ *shop_rows, unstocked ])
    use_export(usual_purchases)
    tried(rows: [ *shop_rows, unstocked ])
    use_export([ *usual_purchases, storemate_row(8, shopify_product_id: 2, variant_id: nil, units: storemate_units(free: 1)) ])
    store_inventory([ file_row(1, "Orrin", sku: "ORRIN", level: [ 1, 2, 1 ]), *shop_rows(deluxe: [ 2, 1, 0 ]).drop(1), unstocked ])
    looked_at("products")
    make(kind: "whole")

    expect(text("#said")).to include("(StoreMate has units that may belong to this product)", "(Shopify's numbers do not add up)", "(not stocked at this location)")
  end

  it "lists beside the file what it cannot do, with what a person does instead" do
    stock_file_basis(supplier)
    store_inventory([ file_row(1, "Orrin", policy: "CONTINUE", sku: "ORRIN"), file_row(21, "Tavi", product: 2, tracked: false, options: { "Edition" => "Regular" }), file_row(22, "Tavi", product: 2, position: 2, options: { "Edition" => "Deluxe" }, level: nil) ])
    use_export([ bought(1, variant: 1, product: 1, amount: 1) ])
    open_page

    expect(html.css("[data-beside]").to_h { |list| [ list["data-beside"], list.css("li").map { |line| line.text.squish } ] }).to eq(
      "selling-on" => [ "Made-up Saga - Orrin | by Nimbus Studio ORRIN" ], "untracked" => [ "Made-up Saga - Tavi | by Nimbus Studio, Regular" ],
      "units-missing" => [ "Made-up Saga - Orrin | by Nimbus Studio ORRIN" ], "not-stocked" => [ "Made-up Saga - Tavi | by Nimbus Studio, Deluxe" ]
    )
    expect(text("[data-beside='selling-on']")).to include("Continue selling when out of stock", "Bulk edit")
  end

  it "has words for every reason the code gives" do
    source = Rails.root.glob("app/services/inventory_files/{plan,reversal,maker,header}.rb").map(&:read).join
    codes = source.scan(/\(:(\w+) (?:if|unless)|refuse!\(\[ :(\w+) \]\)|Refused\.new\(:(\w+)/).flatten.compact.map(&:to_sym).uniq

    expect(codes.size).to be > 15
    expect(codes - Admin::InventoryFilesHelper::REFUSALS.keys - [ :cells ]).to eq([])
    expect(Stock::Storemate::ShopUnits::DOUBTS + %i[untracked not_stocked numbers cells] - Admin::InventoryFilesHelper::BESIDE_WORDS.keys).to eq([])
  end

  describe "the undo" do
    it "of a whole file says that the try's product needs its own, and of a try that it ends the try" do
      in_place
      file = tried
      use_export(usual_purchases)
      whole = stock_maker.whole
      get admin_shop_inventory_file_path(whole)
      expect(text("#undo-try")).to include("The product of the try is not in this file")
      expect(html.at_css("#undo-try a")["href"]).to eq("/admin/shop_inventory/files/#{file.id}#undo")

      get admin_shop_inventory_file_path(file)
      expect(text("#undo")).to include("After that the try no longer counts")
      expect(html.at_css("#check a.btn-primary").text).to eq("Go on to the whole file")
      undo = stock_maker.reverse(file)
      get admin_shop_inventory_file_path(file)
      expect(text("#undo")).to include("An undo file was made: file #{undo.id}")
      expect(html.at_css("#check a.btn-primary")).to be_nil
    end

    it "makes a file with the numbers from before, once the shop was read again" do
      in_place
      file = stock_maker.one_product("gid://shopify/Product/1")
      post reverse_admin_shop_inventory_file_path(file)
      follow_redirect!
      expect(flash_text).to start_with("The shop has not been read since this file was made.")

      travel 1.minute
      read_shop_again([ file_row(1, "Orrin", sku: "ORRIN", level: [ 0, 1, 1 ]), *shop_rows.drop(1) ])
      post reverse_admin_shop_inventory_file_path(file)
      follow_redirect!
      expect(html.css("[data-row='1'] [data-cell]").first(2).map(&:text)).to eq(%w[1 3])
      expect(text("#said")).to include("It puts back the numbers from before file #{file.id}.")
      expect(html.at_css("#undo")).to be_nil
      get download_admin_shop_inventory_file_path(InventoryFile.last)
      expect(response.headers["Content-Disposition"]).to include("-undo.csv")
    end
  end

  it "asks nobody and queues nothing, whatever is opened or made" do
    in_place
    file = tried
    use_export(usual_purchases)
    [ admin_shop_inventory_files_path, admin_shop_inventory_file_path(file) ].each { |path| get path }
    expect { make(kind: "whole") }.not_to have_enqueued_job
    post reverse_admin_shop_inventory_file_path(file)

    expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
  end
end
