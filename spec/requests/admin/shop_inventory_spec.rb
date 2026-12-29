require "rails_helper"

# The page "Shop inventory" (#51, the revised plan's first pull request):
# a person asks for a reading of the shop's whole inventory, a job makes it
# by queries, and the page shows the shop's products with their variants and
# numbers. Nothing is written to the shop, and the page asks it nothing.
RSpec.describe "Admin shop inventory", type: :request do
  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:admin) { create(:admin_user, email: "anna@example.com", password: AdminHelpers::ADMIN_PASSWORD) }
  let(:configured) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN } }
  let(:kept) { stocked_product(skus: %w[made-up-kept], managed: true) }
  let(:linked) { stocked_product(skus: %w[made-up-linked]) }
  let(:created) { stocked_product(skus: %w[made-up-created], origin: "created", managed: true) }
  let(:rows) do
    [
      inventory_row(1, title: "Made-up Saga - Alpha | by Example Studio", sku: "ALPHA-1", level: [ 3, 5, 2 ]),
      inventory_row(2, product: 2, title: "Made-up Saga - Beta | by Other Works", vendor: "Other Works", status: "DRAFT", policy: "CONTINUE", level: [ 0, 0, 0 ]),
      inventory_row(3, product: 3, title: "Made-up Saga - Gamma | by Other Works", vendor: "", status: "ARCHIVED", tracked: false, level: nil),
      inventory_row(4, product: 4, title: "Made-up Saga - Delta | by Example Studio", options: { "Edition" => "Regular", "Scale" => "1:6" }, level: [ 1_200, 1_201, 1 ]),
      inventory_row_of(kept.shop_variants.sole, title: "Made-up Saga - Kept | by Example Studio"),
      inventory_row_of(linked.shop_variants.sole, title: "Made-up Saga - Linked | by Example Studio"),
      inventory_row_of(created.shop_variants.sole, title: "Made-up Saga - Made | by Example Studio")
    ]
  end

  around { |example| with_env(configured) { example.run } }

  before { sign_in_admin(admin) }

  def html = Nokogiri::HTML5(response.body)
  def text(selector = "main") = html.at_css(selector)&.text&.squish
  def flash_text = html.at_css(".flash [role]")&.text&.squish
  def button = html.at_css("main form[action='#{admin_shop_inventory_path}'][method='post'] button")
  def tabs = html.css("#list nav.tabs a").to_h { |tab| [ tab.text.squish, tab["href"] ] }
  def titles = html.css("#list tbody th[scope='rowgroup'] > span:first-child").map { |cell| cell.text[/- (\w+) \|/, 1] }
  def row(variant) = html.at_css("#list tr[data-variant='#{variant}']")
  def cells(variant) = row(variant).css("td").to_h { |cell| [ cell["data-cell"], cell.text.squish ] }
  def open_page(**query)
    get admin_shop_inventory_path(**query)
    expect(response).to have_http_status(:ok)
  end

  # Every table but the reading's two, row by row.
  def everything_else
    ApplicationRecord.connection.tables.sort.without("shop_inventory_readings", "shop_inventory_items", "schema_migrations", "ar_internal_metadata", "admin_sessions").to_h do |table|
      [ table, ApplicationRecord.connection.select_all("SELECT * FROM #{ApplicationRecord.connection.quote_table_name(table)} ORDER BY 1").to_a ]
    end
  end

  describe "before a reading" do
    it "says that the shop was never read, and offers the one button" do
      open_page

      expect(html.css("main h1").map(&:text)).to eq([ "Shop inventory" ])
      expect(text("#reading")).to eq("The reading The shop's inventory was never read completely.")
      expect(button.text).to eq("Read the shop's inventory")
      expect(html.css("main form").size).to eq(1)
      expect(html.at_css("#figures, #list, #filters")).to be_nil
      expect(html.at_css("[data-controller='refresh']")).to be_nil
    end

    it "offers no button where the shop is not configured, and refuses the request" do
      ENV.delete("SHOPIFY_ADMIN_TOKEN")
      open_page
      expect(button).to be_nil
      expect(text("#reading")).to include("Shopify is not configured: the shop cannot be read.")

      expect { post admin_shop_inventory_path }.not_to have_enqueued_job
      expect(ShopInventoryReading.count).to eq(0)
      follow_redirect!
      expect(flash_text).to eq(Admin::ShopInventoryController::NOT_CONFIGURED)
    end
  end

  describe "asking for a reading" do
    it "writes one row, queues the one job and asks the shop nothing itself" do
      before = everything_else

      expect { post admin_shop_inventory_path }.to have_enqueued_job(ShopInventoryJob).exactly(:once)

      reading = ShopInventoryReading.sole
      expect(reading).to have_attributes(state: "reading", requested_by: "anna@example.com", shop_domain: ShopifyHelpers::SHOP, started_at: nil)
      expect(enqueued_jobs.map { |job| [ job["job_class"], job["arguments"] ] }).to eq([ [ "ShopInventoryJob", [ reading.id ] ] ])
      expect(response).to redirect_to(admin_shop_inventory_path)
      follow_redirect!
      expect(flash_text).to eq(Admin::ShopInventoryController::ASKED)
      expect(everything_else).to eq(before)
      expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
    end

    it "shows that it is under way, reloads by itself and offers no second one" do
      post admin_shop_inventory_path
      open_page

      expect(text("#reading [role='status']")).to start_with("Reading the shop's inventory, asked for by anna@example.com")
      expect(html.at_css("main [data-controller='refresh']")["data-refresh-interval-value"]).to eq("5000")
      expect(button).to be_nil
      # No form to reload away before a first reading; with a list, its filters hold the reload (below).
      expect(html.at_css("main form#filters")).to be_nil

      expect { post admin_shop_inventory_path }.not_to have_enqueued_job
      expect(ShopInventoryReading.count).to eq(1)
      follow_redirect!
      expect(flash_text).to eq(Admin::ShopInventoryController::UNDER_WAY)
    end

    it "takes the job's work from the button to the list" do
      read_shop_references("ShopInventory" => shopify_ok(shop_inventory([ inventory_variant(1, level: [ 3, 5, 2 ]), inventory_variant(2, product: 2, policy: "CONTINUE") ])))
      post admin_shop_inventory_path
      perform_enqueued_jobs(only: ShopInventoryJob)

      open_page

      expect(text("#reading")).to match(/\AThe reading Read .* for anna@example\.com, at the location “Main Warehouse”: 2 products with 2 variants, drafts and archived products included\.\z/)
      expect(cells(1)).to include("available" => "3", "committed" => "2", "on-hand" => "5", "notes" => "")
      expect(cells(2)["notes"]).to eq("sells when out of stock")
      expect(button.text).to eq("Read the shop's inventory")
      expect(html.at_css("[data-controller='refresh']")).to be_nil
    end

    it "says why the last reading was not kept, keeps showing the one before, and offers the button again" do
      store_inventory(rows)
      stub_shop_references("ShopInventory" => shopify_ok(shop_inventory([ inventory_variant(1) ], variants: 4)))
      post admin_shop_inventory_path
      perform_enqueued_jobs(only: ShopInventoryJob)

      open_page

      expect(text("#reading .note-error")).to match(/\AThe last reading, asked for by anna@example\.com .*, was not kept\. The shop's inventory was not read completely: the stored reading/)
      expect(titles).to eq(%w[Alpha Beta Delta Gamma Kept Linked Made])
      expect(button).to be_present
    end

    it "does not reload away what a person types in the filters while a reading is under way" do
      store_inventory(rows)
      post admin_shop_inventory_path
      open_page

      form = html.at_css("main [data-controller='refresh'] form#filters")
      expect(form["data-action"]).to eq("input->refresh#changed change->refresh#changed")
      controller = Rails.root.join("app/javascript/controllers/refresh_controller.js").read
      expect(controller).to include(%(event.target.form?.setAttribute("data-changed", "")), %(if (this.held()) return this.schedule()), 'if (document.querySelector("form[data-changed], main dialog[open]')
    end

    it "offers the button again after five minutes, and says what holds whether the job is gone or still reads" do
      ShopInventoryReading.request!(by: "bert@example.com", now: 4.minutes.ago)
      open_page
      expect([ button, html.at_css("[data-controller='refresh']").present? ]).to eq([ nil, true ])

      ShopInventoryReading.open.update_columns(created_at: 6.minutes.ago)
      open_page
      expect(text("#reading .note-review")).to match(
        /\AThe reading asked for by bert@example\.com .* has not finished after 5 minutes: it takes longer than expected, the background jobs are not running, or its job was broken off\. If it finishes after all, this page shows it when it is opened again\. You can start a new one, which takes its place: nothing of this one is kept then\.\z/
      )
      expect(html.at_css("[data-controller='refresh']")).to be_nil
      expect(button).to be_present

      expect { post admin_shop_inventory_path }.to have_enqueued_job(ShopInventoryJob).exactly(:once)
      expect(ShopInventoryReading.order(:id).pluck(:state, :requested_by)).to eq([ %w[failed bert@example.com], %w[reading anna@example.com] ])
    end
  end

  describe "the list" do
    before { store_inventory(rows) }

    it "shows every product with its variants, their numbers and what is said of each" do
      open_page

      expect(titles).to eq(%w[Alpha Beta Delta Gamma Kept Linked Made])
      expect(html.css("#list thead th").map(&:text)).to eq([ "Variant", "SKU", "Available", "Committed", "On hand", "Notes" ])
      expect(cells(1)).to eq("variant" => "the one variant", "sku" => "ALPHA-1", "available" => "3", "committed" => "2", "on-hand" => "5", "notes" => "")
      expect(cells(2)).to include("available" => "0", "committed" => "0", "on-hand" => "0", "notes" => "sells when out of stock")
      # A variant the location does not stock has no number, which is not a 0.
      expect(cells(3)).to include("sku" => "—", "available" => "—", "committed" => "—", "on-hand" => "—", "notes" => "stock not tracked not stocked at this location")
      expect(cells(4)).to include("variant" => "Regular / 1:6", "available" => "1,200", "on-hand" => "1,201")
    end

    it "is one table with its roles written out, whose numbers carry their column's name for the narrow layout" do
      open_page

      table = html.at_css("#list table[role='table']")
      expect(html.css("#list table").size).to eq(1)
      expect(table.css("thead, tbody").map { |part| part["role"] }.uniq).to eq(%w[rowgroup])
      expect(table.css("tr").map { |line| line["role"] }.uniq).to eq(%w[row])
      expect(table.css("thead th").map { |cell| cell["role"] }.uniq).to eq(%w[columnheader])
      expect(table.css("tbody th").map { |cell| cell["role"] }.uniq).to eq(%w[rowheader])
      expect(table.css("td").map { |cell| cell["role"] }.uniq).to eq(%w[cell])
      # The name is the cell's attribute, shown by the stylesheet: the cell's text stays the number.
      expect(row(1).css("td[data-label]").to_h { |cell| [ cell["data-cell"], cell["data-label"] ] })
        .to eq("available" => "Available", "committed" => "Committed", "on-hand" => "On hand")
    end

    it "marks the variants whose stock the import keeps, and says how the import knows a product" do
      open_page

      expect(cells(kept.shop_variants.sole.number)["notes"]).to eq("stock kept by the import")
      expect(cells(linked.shop_variants.sole.number)["notes"]).to eq("known to the import, stock not kept")
      expect(cells(created.shop_variants.sole.number)["notes"]).to eq("stock kept by the import")
      head = ->(prepared) { html.at_css("#list tbody[data-product='#{prepared.shop_product.number}'] th") }
      expect(head.call(kept).at_css("a[href$='#shop']").to_h).to include("href" => "#{admin_product_preparation_path(kept.sources.first.product_id)}#shop")
      expect(head.call(kept).at_css("a[href$='#shop']").text).to eq("linked to a listing")
      expect(head.call(created).at_css("a[href$='#shop']").text).to eq("created by the import")
      expect(html.at_css("#list tbody[data-product='1'] th a[href$='#shop']")).to be_nil
    end

    it "names each product with its status, vendor and handle, and links it to the shop's admin and to nothing else outside" do
      open_page

      head = html.at_css("#list tbody[data-product='2'] th")
      expect(head.text.squish).to eq("Made-up Saga - Beta | by Other Works draft Other Works made-up-hero-2")
      expect(head.at_css("a").to_h).to include("href" => "https://#{ShopifyHelpers::SHOP}/admin/products/2", "target" => "_blank", "rel" => "noopener noreferrer")
      expect(html.at_css("#list tbody[data-product='3'] th").text.squish).to eq("Made-up Saga - Gamma | by Other Works archived no vendor made-up-hero-3")
      outside = html.css("main a[href^='http']").map { |link| URI.parse(link["href"]).host }.uniq
      expect(outside).to eq([ ShopifyHelpers::SHOP ])
      expect(html.css("main img, main script, main [style]")).to be_empty
    end

    it "gives the reading's figures and says which products a 0 does not stop" do
      open_page

      expect(html.css("#figures dl > div").to_h { |figure| [ figure.at_css("dt").text, figure.at_css("dd").text ] }).to eq(
        "products" => "7", "variants" => "7", "variants whose stock the import keeps" => "2", "variants that sell when out of stock" => "1",
        "variants whose stock is not tracked" => "1", "variants not stocked at the location" => "1"
      )
      note = html.at_css("#figures .note-review")
      expect(note.text.squish).to start_with("2 products have a variant that sells without stock")
      expect(note.at_css("a")["href"]).to eq("/admin/shop_inventory?tab=without_stock#list")

      get note.at_css("a")["href"]
      expect(titles).to eq(%w[Beta Gamma])
    end

    it "leads from the warning to as many products as it counts, whatever filters are set" do
      open_page(q: "alpha", vendor: "Example", status: "ACTIVE", offer: "yes", sort: "available", tab: "kept")

      expect(titles).to eq([])
      note = html.at_css("#figures .note-review")
      expect(note.text.squish).to start_with("2 products have")
      expect(note.at_css("a")["href"]).to eq("/admin/shop_inventory?tab=without_stock#list")
      get note.at_css("a")["href"]
      expect(titles.size).to eq(2)
    end

    it "takes a page number that is no text for the first page" do
      stub_const("Admin::InventoryList::PER_PAGE", 4)
      get "/admin/shop_inventory?page=2"
      expect(titles).to eq(%w[Kept Linked Made])

      get "/admin/shop_inventory?page[]=2"
      expect([ response.status, titles ]).to eq([ 200, %w[Alpha Beta Delta Gamma] ])
      get "/admin/shop_inventory?page[a]=2"
      expect([ response.status, titles ]).to eq([ 200, %w[Alpha Beta Delta Gamma] ])
    end

    it "says so where no variant sells without stock" do
      ShopInventoryReading.current.update_columns(state: "replaced")
      store_inventory([ inventory_row(1) ])
      open_page

      expect(html.at_css("#figures .note-review")).to be_nil
      expect(text("#figures")).to end_with("No variant sells without stock: none continues selling when out of stock, and the stock of each is tracked.")
      expect(tabs.keys).to include("Sells without stock 0")
    end

    it "numbers every tab by what a click on it lists, within the filters that are set" do
      open_page(vendor: "Example")

      expect(tabs).to eq(
        "All 5" => "/admin/shop_inventory?vendor=Example", "Older products 3" => "/admin/shop_inventory?tab=older&vendor=Example",
        "Still listed 0" => "/admin/shop_inventory?tab=still_listed&vendor=Example", "No longer listed 0" => "/admin/shop_inventory?tab=no_longer_listed&vendor=Example",
        "Needs clarification 2" => "/admin/shop_inventory?tab=not_clear&vendor=Example", "Left out 0" => "/admin/shop_inventory?tab=left_out&vendor=Example",
        "Not this supplier's 0" => "/admin/shop_inventory?tab=not_suppliers&vendor=Example",
        "Stock kept by the import 2" => "/admin/shop_inventory?tab=kept&vendor=Example", "Sells without stock 0" => "/admin/shop_inventory?tab=without_stock&vendor=Example"
      )
      expect(tabs.keys.first(8)).to eq([ "All 5", "Older products 3", "Still listed 0", "No longer listed 0", "Needs clarification 2", "Left out 0", "Not this supplier's 0", "Stock kept by the import 2" ])
      tabs.each do |words, address|
        get address
        expect(titles.size).to eq(words[/\d+\z/].to_i), words
        expect(html.at_css("#list nav.tabs a[aria-current='true']").text.squish).to eq(words)
      end
    end

    it "filters through its form, shows a chip per filter, and keeps the tab" do
      open_page(tab: "older", q: "saga", status: "ACTIVE", offer: "yes", sort: "available")

      form = html.at_css("form#filters")
      expect(form.to_h).to include("method" => "get", "action" => admin_shop_inventory_path)
      expect(form.css("input, select").to_h { |field| [ field["name"], field.name == "select" ? field.at_css("option[selected]")&.[]("value") : field["value"] ] })
        .to include("tab" => "older", "q" => "saga", "vendor" => nil, "status" => "ACTIVE", "offer" => "yes", "sort" => "available")
      expect(form.css("select[name='status'] option").map(&:text)).to eq(%w[All active archived draft])
      expect(titles).to eq(%w[Delta Alpha Linked])
      expect(html.css("#list a.chip").map { |chip| chip.text.squish }).to eq([ "Remove filter Search: saga", "Remove filter Status in the shop: active", "Remove filter Units available: Yes" ])
      expect(html.at_css("#list a.chip#offer-filter")["href"]).to eq("/admin/shop_inventory?q=saga&sort=available&status=ACTIVE&tab=older")
    end

    it "says so where nothing matches, and offers the way back" do
      open_page(q: "nothing of the kind")

      expect(text("#list .card")).to eq("No product matches these filters. Clear all")
      expect(html.at_css("#list .card a")["href"]).to eq(admin_shop_inventory_path)
      expect(html.at_css("#list table")).to be_nil
    end

    it "pages the products and keeps the filters in the page links" do
      stub_const("Admin::InventoryList::PER_PAGE", 3)
      open_page(tab: "older", page: "2")

      expect(titles).to eq(%w[Gamma Linked])
      expect(text("nav[aria-label='Pagination']")).to start_with("5 results · page 2 of 2")
      expect(html.at_css("nav[aria-label='Pagination'] a")["href"]).to eq("/admin/shop_inventory?page=1&tab=older")
    end

    it "takes no host, route or unknown value from the address into a link" do
      get "/admin/shop_inventory?host=evil.example&controller=x&tab=gone&status[]=ACTIVE&q=saga"

      expect(response).to have_http_status(:ok)
      expect(tabs.values.uniq.map { |address| URI.parse(address).query }).to all(satisfy { |query| Rack::Utils.parse_query(query).keys - %w[tab q] == [] })
      expect(response.body).not_to include("evil.example")
    end

    it "warns that a reading is old, a day after it was made" do
      open_page
      expect(html.at_css("#reading .note-review")).to be_nil

      travel_to(25.hours.from_now) { open_page }
      expect(text("#reading .note-review")).to start_with("This reading is more than a day old.")
    end

    it "shows nothing of a reading of another shop" do
      ENV["SHOPIFY_SHOP_DOMAIN"] = "another-shop.myshopify.com"
      open_page

      expect(text("#reading")).to eq("The reading The shop's inventory was never read completely.")
      expect(response.body).not_to include("Made-up Saga")
    end

    it "reads the database only: no request leaves, no job is queued and no row is written" do
      before = [ everything_else, ShopInventoryReading.order(:id).map(&:attributes), ShopInventoryItem.count ]

      expect { open_page(tab: "without_stock", q: "a", offer: "no", page: "2") }.not_to have_enqueued_job

      expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
      expect([ everything_else, ShopInventoryReading.order(:id).map(&:attributes), ShopInventoryItem.count ]).to eq(before)
    end
  end

  describe "while another comparison is worked out for too long" do
    before do
      store_inventory(rows)
      stub_const("Admin::InventoryTurn::WAIT", 0.01)
      expect(Admin::InventoryTurn::TURN.try_acquire(1)).to be(true)
    end

    after { Admin::InventoryTurn::TURN.release }

    it "says to try again, with a link to the same address" do
      get admin_shop_inventory_path(tab: "not_clear")
      expect(response).to have_http_status(:service_unavailable)
      expect(response.headers["Retry-After"]).to eq("5")
      expect(html.css("h1").map { |heading| heading.text.squish }).to eq([ "One moment" ])
      expect(html.at_css("main a.btn")["href"]).to eq(admin_shop_inventory_path(tab: "not_clear"))
    end

    it "saves nothing of what was sent, and says so" do
      expect { post admin_shop_inventory_decisions_path, params: { tab: "not_clear", choice: { "1" => "none" }, seen: { "1" => "x" } } }.not_to change(OlderProductDecision, :count)
      expect(response).to have_http_status(:service_unavailable)
      expect(text).to include("Nothing of what you sent was saved. Go back in your browser")
      expect(html.at_css("main a.btn")).to be_nil
    end
  end
end
