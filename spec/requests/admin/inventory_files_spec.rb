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

      expect(checks).to eq("the-shop-read-today" => "missing", "the-supplier-s-catalogue-read-twice" => "missing", "your-units-from-storemate" => "missing", "units-without-a-product-looked-at" => "waiting")
      expect(text("[data-check='your-units-from-storemate']")).to include("No StoreMate export is in use", "Upload one on the page “Purchases”")
      expect(html.css("main form[method='post']")).to be_empty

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
        [ "1", "Made-up Saga - Orrin | by Nimbus Studio 3 → 1 on hand · 1 unit ordered" ], [ "2", "Made-up Saga - Tavi | by Nimbus Studio 5 → 1 on hand" ]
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
      expect(text("#headers")).to eq(InventoryFiles::Csv::HEADERS.join(","))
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
      expect(response.body.force_encoding("UTF-8")).to eq(InventoryFiles::Csv.generate(file.rows, location: "Main Warehouse"))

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

      expect(text("#others")).to include("1 other variant has another number on hand", "Made-up Saga - Mira | by Nimbus Studio: 4 → 3")
      expect(html.css("#check a.btn-primary")).to be_empty
      open_page
      expect(text("#whole")).to include("First try the file with one product.")

      post confirm_others_admin_shop_inventory_file_path(file), params: { reading: "0" }
      follow_redirect!
      expect(flash_text).to start_with("Not saved")
      post confirm_others_admin_shop_inventory_file_path(file), params: { reading: file.reload.checked_reading_id }
      follow_redirect!
      expect(text("#others")).to include("anna@example.com said", "that the import did not do this.")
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

    it "shows the units no product was found for, and waits for a person there too" do
      use_export([ *usual_purchases, storemate_row(8, product_full_title: "Made-up Stray", variant_sku: "STRAY", units: storemate_units(free: 2)), storemate_row(9, amount: "x") ])
      open_page

      expect(html.css("#looked-at-units li").map { |line| line.text.squish }).to eq([ "Made-up Stray (SKU STRAY): 2 units without a sale", "Line 5 of the export could not be read" ])
      expect(checks["units-without-a-product-looked-at"]).to eq("missing")
      expect(html.css("#one-product, #whole form")).to be_empty
      expect(html.at_css("#looked-at-units button").text).to eq("I have looked at these 2 entries")
    end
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
    source = Rails.root.glob("app/services/inventory_files/{plan,reversal,maker}.rb").map(&:read).join
    codes = source.scan(/\(:(\w+) (?:if|unless)|refuse!\(\[ :(\w+) \]\)/).flatten.compact.map(&:to_sym).uniq

    expect(codes.size).to be > 15
    expect(codes - Admin::InventoryFilesHelper::REFUSALS.keys - [ :cells ]).to eq([])
    expect(Stock::Storemate::ShopUnits::DOUBTS + %i[untracked not_stocked numbers cells] - Admin::InventoryFilesHelper::BESIDE_WORDS.keys).to eq([])
  end

  describe "the undo" do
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
