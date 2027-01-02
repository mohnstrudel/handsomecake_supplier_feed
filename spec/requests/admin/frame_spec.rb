require "rails_helper"

# The frame of the admin interface (#77, PR 1; docs/design/README.md): every
# page a signed-in administrator opens stands beside the same rail, marks its
# one entry there, has one <main> and one <h1>, and brings nothing the content
# security policy would have to be loosened for. The sign-in page and the two
# pages of the OAuth consent show the logo and nothing of the frame.
RSpec.describe "The frame of the admin interface", type: :request do
  include SettingsHelpers

  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  # The entries of the sidebar in their order, each with the address it leads to.
  LINKS = [
    [ "Dashboard", "/admin" ],
    [ "Products", "/admin/imports" ], [ "Supplier catalog", "/admin/products" ], [ "Stock sync", "/admin/shop_inventory" ],
    [ "Supplier syncs", "/admin/sync_runs" ], [ "Scheduled runs", "/admin/import_runs" ], [ "Purchases", "/admin/storemate_uploads" ],
    [ "Connected apps", "/admin/connected_apps" ],
    [ "Settings", "/admin/settings" ]
  ].freeze
  ENTRIES = LINKS.map(&:first).freeze

  # What the form guard listens to, on <body> of both layouts (submit_controller.js).
  GUARD = %w[
    submit->submit#sent turbo:submit-start->submit#busy turbo:submit-end->submit#done
    pageshow@window->submit#reset visibilitychange@document->submit#returned
  ].freeze

  # Every page of the admin interface: its controller and action, and the
  # entry of the sidebar it marks. A new GET route under /admin gets a line
  # here (the last example finds one that has none).
  PAGES = {
    "admin/dashboard#show" => "Dashboard",
    "admin/imports#index" => "Products",
    "admin/franchises#index" => "Products",
    "admin/option_words#index" => "Products",
    "admin/discounts#index" => "Products",
    "admin/description_instructions#show" => "Products",
    "admin/products#index" => "Supplier catalog",
    "admin/products#new" => "Supplier catalog",
    "admin/products#show" => "Products",
    "admin/products#history" => "Products",
    "admin/preparations#show" => "Products",
    "admin/shop#confirm" => "Products",
    "admin/shop_inventory#show" => "Stock sync",
    "admin/inventory_vendors#show" => "Stock sync",
    "admin/inventory_model#show" => "Stock sync",
    "admin/stock_take_ins#show" => "Stock sync",
    "admin/stock_take_overs#show" => "Stock sync",
    "admin/inventory_files#index" => "Stock sync",
    "admin/inventory_files#show" => "Stock sync",
    "admin/inventory_files#units" => "Stock sync",
    "admin/sync_runs#index" => "Supplier syncs",
    "admin/sync_runs#show" => "Supplier syncs",
    "admin/import_runs#index" => "Scheduled runs",
    "admin/storemate_uploads#index" => "Purchases",
    "admin/storemate_uploads#show" => "Purchases",
    "admin/storemate_readings#show" => "Purchases",
    "admin/storemate_counts#index" => "Purchases",
    "admin/connected_apps#index" => "Connected apps",
    "admin/connected_apps#new" => "Connected apps",
    "admin/connected_apps#edit" => "Connected apps",
    "admin/settings#index" => "Settings",
    "admin/settings#show" => "Settings",
    "admin/settings#confirm" => "Settings",
    "admin/settings#takeover" => "Settings"
  }.freeze

  # GET routes under /admin that are no page of the frame, each with its reason.
  OUTSIDE = {
    "admin/sessions#new" => "the sign-in page: its own layout, no navigation",
    "admin/inventory_files#download" => "a stock file as a download, no page (#51)"
  }.freeze

  let(:admin) { create_owner(email: "anna.schmidt@example.com", password: AdminHelpers::ADMIN_PASSWORD) }
  let(:supplier) { create(:fnc_supplier) }
  let(:configured) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN, "SHOPIFY_ADMIN_PUSH_ENABLED" => "true" } }

  # The page of the latest response, parsed once.
  def page
    @parsed = [ response, Nokogiri::HTML5(response.body) ] unless @parsed&.first.equal?(response)
    @parsed.last
  end

  def sidebar = page.at_css("aside#sidebar")
  def host_of(url) = URI.parse(url).host

  # A prepared product, the shop read, and a dry run a person could confirm.
  def prepared_with_dry_run
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
    listing = supplier_listing(
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6", edition_size: 199,
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", variants: [ { full_price: BigDecimal("609.00") } ]
    )
    prepared = prepare(listing).prepared
    WritableShop.new(self, products: [])
    Shopify::ReferenceSync.call(client: shopify_client)
    post "/admin/products/#{listing.id}/shop/preview"
    perform_enqueued_jobs(only: ShopPreviewJob)
    [ listing, prepared.reload, ShopPush.sole ]
  end

  # A stock file as it was kept (#51).
  def stock_file(upload)
    reading = store_inventory([ inventory_row(1) ])
    file = InventoryFile.create!(kind: "one_product", made_by: "owner@example.com", shop_domain: reading.shop_domain, format: InventoryFiles::Csv::FORMAT, reading: reading, header: export_header, storemate_upload: upload,
                                 location_id: reading.location_id, location_name: reading.location_name, rows_count: 1)
    file.rows.create!(shopify_product_id: "gid://shopify/Product/1", shopify_variant_id: "gid://shopify/ProductVariant/1", handle: "made-up-hero-1", product_title: "Made-up Hero",
                      free_units: 0, available: 2, committed: 0, unavailable: 0, on_hand_current: 2, on_hand_new: 0)
    file
  end

  # The address of every page, by controller and action.
  def addresses
    listing, _prepared, dry_run = prepared_with_dry_run
    run = create(:sync_run, supplier: supplier)
    app = create(:oauth_application)
    upload = Stock::Storemate::Intake.new(by: "owner@example.com").call(purchases: storemate_file(storemate_csv([ storemate_row(1, units: storemate_units(free: 1)) ])))
    {
      "admin/dashboard#show" => admin_root_path,
      "admin/imports#index" => admin_imports_path,
      "admin/franchises#index" => admin_franchises_path,
      "admin/option_words#index" => admin_option_words_path,
      "admin/discounts#index" => admin_discounts_path,
      "admin/description_instructions#show" => admin_description_instructions_path,
      "admin/products#index" => admin_products_path,
      "admin/products#new" => new_admin_product_path,
      "admin/products#show" => admin_product_path(listing),
      "admin/products#history" => history_admin_product_path(listing),
      "admin/preparations#show" => admin_product_preparation_path(listing),
      "admin/shop#confirm" => "#{push_admin_product_shop_path(listing)}?preview=#{dry_run.id}",
      "admin/shop_inventory#show" => admin_shop_inventory_path,
      "admin/inventory_vendors#show" => admin_shop_inventory_vendors_path,
      "admin/inventory_model#show" => admin_shop_inventory_model_path,
      "admin/stock_take_ins#show" => admin_shop_inventory_take_ins_path,
      "admin/stock_take_overs#show" => admin_shop_inventory_take_overs_path,
      "admin/inventory_files#index" => admin_shop_inventory_files_path,
      "admin/inventory_files#units" => units_admin_shop_inventory_files_path,
      "admin/inventory_files#show" => admin_shop_inventory_file_path(stock_file(upload)),
      "admin/sync_runs#index" => admin_sync_runs_path,
      "admin/sync_runs#show" => admin_sync_run_path(run),
      "admin/import_runs#index" => admin_import_runs_path,
      "admin/storemate_uploads#index" => admin_storemate_uploads_path,
      "admin/storemate_uploads#show" => admin_storemate_upload_path(upload),
      "admin/storemate_readings#show" => admin_storemate_reading_path(read_storemate.reading),
      "admin/storemate_counts#index" => admin_storemate_counts_path,
      "admin/connected_apps#index" => admin_connected_apps_path,
      "admin/connected_apps#new" => new_admin_connected_app_path,
      "admin/connected_apps#edit" => edit_admin_connected_app_path(app),
      "admin/settings#index" => admin_settings_path,
      "admin/settings#show" => admin_setting_path("IMPORT_AUTOMATION"),
      "admin/settings#confirm" => "#{confirm_admin_setting_path('IMPORT_AUTOMATION')}?value=dry_run",
      "admin/settings#takeover" => takeover_admin_settings_path
    }
  end

  around { |example| with_env(configured) { example.run } }

  describe "for a signed-in administrator" do
    before { sign_in_admin(admin) }

    it "stands around every page: one sidebar with the entries in their order, one main, one heading" do
      addresses.each do |name, address|
        get address
        expect(response).to have_http_status(:ok), "#{name} (#{address}) answered #{response.status}"
        expect(controller.class.name.underscore.delete_suffix("_controller") + "##{controller.action_name}").to eq(name)

        expect(page.css("aside#sidebar").size).to eq(1), name
        expect(sidebar.css("nav[aria-label='Main']").size).to eq(1), name
        expect(sidebar.css("nav[aria-label='Main'] a").map { |entry| [ entry.text, entry["href"] ] }).to eq(LINKS), name
        expect(page.css("main").size).to eq(1), name
        # The skip link's target, which takes the focus without being a stop of the keyboard.
        expect(page.at_css("main").to_h).to include("id" => "main", "tabindex" => "-1"), name
        expect(page.at_css("body").to_h).to include("data-controller" => "submit", "data-ground" => "cream"), name
        expect(page.at_css("body")["data-action"].split).to eq(GUARD), name
        expect(page.css("h1").size).to eq(1), "#{name} has #{page.css('h1').size} h1"
        expect(page.css("main h1").size).to eq(1), "#{name}: the heading is the page's, inside main"
        expect(page.at_css("body > a.skip-link")["href"]).to eq("#main"), name
        expect(page.at_css("body > a.skip-link")).to eq(page.at_css("body").element_children.first), "#{name}: the skip link comes first"
      end
    end

    it "marks exactly one entry, the page's own" do
      addresses.each do |name, address|
        get address

        expect(sidebar.css("[aria-current]").map { |entry| [ entry.name, entry["aria-current"], entry.text ] })
          .to eq([ [ "a", "page", PAGES.fetch(name) ] ]), "#{name} marks #{sidebar.css('[aria-current]').map(&:text).inspect}"
      end
    end

    # The owner, #111 (the rail is always the same) and #181 (all on one level).
    it "shows every entry with its icon on one level on every page, and has nothing that collapses" do
      addresses.each do |name, address|
        get address

        expect(sidebar.css("nav > ul > li > a").map(&:text)).to eq(ENTRIES), name
        expect(sidebar.css("nav > ul > li > a > svg").size).to eq(ENTRIES.size), name
        expect(sidebar.css("nav ul ul, nav [hidden], nav .hidden, [aria-pressed]:not([name='ground'])")).to be_empty, name
        expect(response.body).not_to include("Collapse"), name
      end
    end

    # Below 1024 px: the four pages used most and the menu, at the foot of the screen.
    it "has the bar of a narrow screen on every page, lit for the entry the page marks" do
      lit = { "Dashboard" => "Dashboard", "Products" => "Products", "Supplier catalog" => "Products", "Stock sync" => "Products",
              "Supplier syncs" => "Runs", "Scheduled runs" => "Runs", "Purchases" => "Purchases" }
      addresses.each do |name, address|
        get address
        bar = page.at_css("body > nav.phonebar")

        expect(bar["aria-label"]).to eq("Main pages"), name
        expect(bar.css("a, button").map { |item| item.text.strip }).to eq(%w[Dashboard Products Runs Purchases Menu]), name
        expect(bar.css("[aria-current]").map(&:text)).to eq([ lit[PAGES.fetch(name)] ].compact), name
      end
    end

    it "has the button that opens the drawer and the one behind it that closes it" do
      get admin_root_path

      menu = page.at_css("body > nav.phonebar button[aria-label='Open menu']")
      expect(menu.to_h).to include("type" => "button", "aria-controls" => "sidebar", "aria-expanded" => "false", "data-sidebar-control" => "open")
      expect(page.at_css("##{menu['aria-controls']}")).to eq(sidebar)
      expect(page.at_css("button[aria-label='Close menu']").to_h).to include("type" => "button", "data-sidebar-control" => "close")
      # What goes inert behind the open drawer: the bar and the page, never the drawer itself.
      expect(page.css("[data-sidebar-inert]").map(&:name)).to eq(%w[nav div])
      expect(page.css("[data-sidebar-inert] aside, aside [data-sidebar-inert]")).to be_empty
      expect(page.at_css("[data-sidebar-inert] main#main")).to be_present
    end

    it "shows who is signed in, with the choice of the ground and a form that signs out" do
      get admin_root_path

      profile = sidebar.at_css("details")
      expect(profile.at_css("summary").text.squish).to eq("AS anna.schmidt@example.com")
      expect(profile.at_css("summary .avatar").to_h).to include("aria-hidden" => "true")
      expect(profile.css("form").map { |form| form["action"] }).to eq([ admin_ground_path, admin_logout_path ])
      form = profile.css("form").last
      expect(form.to_h).to include("action" => admin_logout_path, "method" => "post")
      expect(form.at_css("input[name='_method']")["value"]).to eq("delete")
      expect(form.at_css("button").text.strip).to eq("Sign out")
      # The address the administrator signed in with, and no other administrator's.
      create(:admin_user, email: "someone.else@example.com")
      get admin_root_path
      expect(response.body).not_to include("someone.else@example.com")
    end

    it "takes the logo, the font and every script and style from the app itself, and carries no style attribute" do
      addresses.each do |name, address|
        get address

        logos = page.css("aside#sidebar img")
        expect(logos.map { |logo| logo["src"] }.uniq).to contain_exactly(a_string_matching(%r{\A/assets/logo-\h+\.svg\z})), name
        expect(logos.map { |logo| logo["alt"] }.uniq).to eq([ "" ]), "#{name}: the drawing is decoration, the wordmark names the link"
        expect(page.css("[style]")).to be_empty, "#{name} carries a style attribute"
        expect(page.css("style")).to be_empty, "#{name} carries a style element"
        expect(page.css("script").reject { |script| script["nonce"].present? || script["src"].to_s.start_with?("/assets/") }).to be_empty, "#{name} carries a script without a nonce"
        expect(page.css("script[src], link[rel='stylesheet'], link[rel='preload'], link[rel='modulepreload'], link[rel='icon']").map { |tag| host_of(tag["src"] || tag["href"]) }.compact)
          .to be_empty, "#{name} takes an asset from another host"
        expect(page.css("link[rel='preload'][as='font']").map { |font| font["href"] }).to match(
          %w[Barlow-Regular BarlowCondensed-SemiBold BarlowCondensed-Bold].map { |font| a_string_matching(%r{\A/assets/#{font}-\h+\.woff2\z}) }
        ), name
        expect(page.at_css("meta[name='referrer']")["content"]).to eq("same-origin"), name
      end
    end

    it "shows a notice as a status and an alert as an alert, each with a decorative icon and a button that dismisses it" do
      follow_redirect!
      notice = page.at_css(".flash")
      expect(notice.at_css("[role]").to_h).to include("role" => "status")
      expect(notice.at_css("[role='status']").text).to eq("Signed in.")
      expect(notice["class"].split).to include("flash-notice")

      sign_in_admin(create(:admin_user, email: "helper@example.com", password: AdminHelpers::ADMIN_PASSWORD))
      get "#{confirm_admin_setting_path('IMPORT_AUTOMATION')}?value=dry_run"
      follow_redirect!
      alert = page.at_css(".flash")
      expect(alert.at_css("[role='alert']").text).to eq(Admin::SettingsController::NOT_OWNER)
      expect(alert["class"].split).to include("flash-alert")

      [ notice, alert ].each do |flash|
        expect(flash.css("[role]").size).to eq(1)
        expect(flash.at_css("svg").to_h).to include("aria-hidden" => "true")
        expect(flash.at_css("button").to_h).to include("type" => "button", "aria-label" => "Dismiss", "data-action" => "flash#dismiss")
        expect(flash["data-controller"]).to eq("flash")
        # First in main: the skip link lands on the message and does not jump over it.
        expect(flash.parent.name).to eq("main")
        expect(flash.parent.element_children.first).to eq(flash)
      end
    end

    # The plan of #77: "No confirmation becomes violet."
    it "keeps the button of a confirmation that writes red, never the primary key" do
      pages = addresses
      confirming = {
        "admin/settings#confirm" => "form#confirm-form [type='submit']",
        "admin/shop#confirm" => "form[action$='/shop/push'] [type='submit']"
      }

      confirming.each do |name, selector|
        get pages.fetch(name)
        buttons = page.css("main #{selector}")

        expect(buttons.size).to eq(1), "#{name} has #{buttons.size} confirming buttons"
        expect(buttons.first["class"].split).to include("btn", "btn-danger"), name
        expect(buttons.first["class"].split).not_to include("btn-primary"), name
      end
      # The other two that confirm a write: the takeover from Heroku and the stop of the scheduled run.
      %w[settings/takeover import_runs/_stop settings/confirm shop/confirm].each do |view|
        source = Rails.root.join("app/views/admin/#{view}.html.erb").read

        expect(source).to include(%("btn btn-danger")), view
        expect(source).not_to include("btn-primary"), view
      end
    end

    it "knows every GET route under /admin" do
      routes = Rails.application.routes.routes.select { |route| route.verb == "GET" && route.path.spec.to_s.start_with?("/admin") }
      names = routes.map { |route| "#{route.defaults[:controller]}##{route.defaults[:action]}" }.uniq

      expect(names - PAGES.keys - OUTSIDE.keys).to be_empty, "a page of the admin interface this spec does not open: #{(names - PAGES.keys - OUTSIDE.keys).join(', ')}"
      expect(PAGES.keys + OUTSIDE.keys - names).to be_empty
      expect(PAGES.values.uniq - ENTRIES).to be_empty
    end
  end

  describe "without the frame" do
    def unframed
      expect(page.css("aside, nav, main ~ aside, details")).to be_empty
      expect(page.css("[aria-controls='sidebar'], [data-controller='sidebar']")).to be_empty
      # On Cream, whoever chose what: nothing of a person is on these pages.
      expect(page.css("[data-ground], [name='ground']")).to be_empty
      expect(page.css("form[action='#{admin_logout_path}']")).to be_empty
      expect(page.text).not_to include("Sign out")
      expect(page.css("h1").size).to eq(1)
      expect(page.css("img").map { |logo| [ logo["src"], logo["alt"] ] }).to contain_exactly([ a_string_matching(%r{\A/assets/logo-\h+\.svg\z}), "" ])
      expect(page.css("[style], style")).to be_empty
      # A form of these pages is sent once too: the sign-in and the two of the consent.
      expect(page.at_css("body").to_h).to include("data-controller" => "submit")
      expect(page.at_css("body")["data-action"].split).to eq(GUARD)
    end

    it "shows the sign-in page with the logo and no navigation" do
      get admin_login_path

      expect(response).to have_http_status(:ok)
      unframed
      expect(page.css("form[action='#{admin_login_path}'] input").map { |input| input["name"] }).to include("email", "password")
    end

    it "sends a signed-out visitor of any page to the sign-in page, which names no administrator" do
      create(:admin_user, email: "anna.schmidt@example.com")
      get admin_settings_path
      expect(response).to redirect_to(admin_login_path)
      follow_redirect!

      unframed
      expect(response.body).not_to include("anna.schmidt@example.com")
    end

    it "shows the two pages of the OAuth consent with the logo and no navigation" do
      https!
      sign_in_admin(admin)
      client = create(:oauth_application)

      get oauth_authorization_path, params: authorization_params(client, challenge: pkce_pair.last)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Allow access")
      unframed

      get oauth_authorization_path, params: authorization_params(client, challenge: pkce_pair.last).merge(redirect_uri: "https://chatgpt.com/connector/oauth/another-callback")
      expect(response.body).to include("The app could not be connected")
      expect(response.body).not_to include("Allow access")
      unframed
    end
  end
end
