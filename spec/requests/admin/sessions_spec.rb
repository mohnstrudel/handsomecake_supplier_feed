require "rails_helper"

RSpec.describe "Admin authentication", type: :request do
  # The application runs jobs on the in-process :async adapter; in specs they are only recorded.
  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:password) { AdminHelpers::ADMIN_PASSWORD }
  # Marked as owner (bin/rails admin:owner), so that the confirmation page of an owner switch is one of the pages it opens.
  let!(:admin) { create(:admin_user, email: "owner@example.com", password: password).tap { |user| user.update_column(:owner, true) } }
  let(:supplier) { create(:fnc_supplier) }
  let(:product_url) { "https://www.fanaticanimestore.com/pre-order-singularity-studio-messmer-with-led/" }
  let!(:product) do
    create(:product, :published, supplier: supplier, external_id: "21615", original_title: "Confidential Statue Title",
                                 needs_review: true, published_at: Time.utc(2026, 11, 20, 12))
  end
  let!(:sync_run) { create(:sync_run, supplier: supplier, status: "failed", started_at: Time.utc(2026, 11, 20, 12)) }
  let!(:connected_app) { create(:oauth_application) }
  let!(:app_access) { Doorkeeper::AccessToken.create!(application: connected_app, resource_owner_id: admin.id, scopes: "feed:read", expires_in: 3600) }
  # The product as the import layer prepared it, with a variant, an image a person may decide about, and a proposed franchise.
  let!(:franchise) { create(:franchise, name: "Confidential Franchise", status: "proposed") }
  let!(:other_franchise) { create(:franchise, name: "Another Franchise") }
  let!(:prepared) { create(:prepared_product, supplier_product: product, franchise: franchise, state: "review", title: "Confidential Prepared Title") }
  let!(:prepared_variant) { create(:prepared_variant, prepared_product: prepared, sku: "CONFIDENTIAL-SKU") }
  let!(:prepared_image) do
    create(:prepared_image, prepared_product: prepared, product_image: create(:product_image, product: product), status: "manual_review", reviewed_status: "manual_review")
  end
  # The product in the shop, a variant whose stock the import keeps, a purchase of the owner's, and a discount.
  # A lettered variant and a person's line of what its letter stands for (#117): what the two routes of the lines would change.
  let!(:lettered_variant) { create(:prepared_variant, prepared_product: prepared, edition: "A", sku: "CONFIDENTIAL-SKU-A") }
  let!(:version_line) { prepared.version_lines.create!(label: "A", text: "Confidential line", locked_fields: %w[text], field_origins: { "text" => "manual" }) }
  let!(:shop_link) { prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7001", origin: "created", linked_by: "owner@example.com") }
  let!(:shop_variant) do
    shop_link.shop_variants.create!(
      prepared_variant: prepared_variant, shopify_variant_id: "gid://shopify/ProductVariant/7101", inventory_item_id: "gid://shopify/InventoryItem/7201", basis: "created",
      sku: "CONFIDENTIAL-SKU", location_id: "gid://shopify/Location/11", managed_since: 1.day.ago, managed_by: "owner@example.com", purchases_count_from: 1.day.ago.to_date
    )
  end
  # A new listing that may be the successor of the product in the shop (docs/IMPORT.md, "A successor listing").
  let!(:successor_candidate) do
    successor = create(:prepared_product, supplier_product: create(:product, :published, supplier: supplier, availability: "in_stock"))
    SuccessorCandidate.create!(prepared_product: prepared, successor: successor, product: successor.supplier_product, former_product: product)
  end
  let!(:purchase) { shop_variant.purchases.create!(quantity: 1, purchased_on: Date.current, reference: "CONFIDENTIAL-PO", source: "manual", entered_by: "owner@example.com") }
  let!(:discount) { shop_variant.discounts.create!(amount_eur: BigDecimal("5"), entered_by: "owner@example.com") }
  # Two wordings of the description instructions: one to use again, and the one in use to go back from.
  let!(:description_text) do
    DescriptionInstruction.create!(Ai::Prompts::ProductCopy::BUILT_IN.to_h.merge(audience: "for confidential collectors.", action: "saved", saved_by: "owner@example.com"))
  end
  let!(:description_text_in_use) do
    DescriptionInstruction.create!(Ai::Prompts::ProductCopy::BUILT_IN.to_h.merge(audience: "for anyone.", action: "saved", saved_by: "owner@example.com"))
  end

  # A stock file whose check found another variant changed (docs/SHOPIFY.md, "The stock file"): what a download would give away and a confirmation would change.
  let!(:stock_file) do
    reading = ShopInventoryReading.create!(requested_by: "owner@example.com", shop_domain: "test-shop.myshopify.com", state: "replaced", started_at: 1.hour.ago, finished_at: 1.hour.ago,
                                           products_count: 1, variants_count: 1, location_id: "gid://shopify/Location/11", location_name: "Main Warehouse")
    upload = StoremateUpload.create!(uploaded_by: "owner@example.com", state: "discarded")
    InventoryFile.create!(kind: "one_product", made_by: "owner@example.com", shop_domain: "test-shop.myshopify.com", format: 1, reading: reading, header: InventoryHeader.create!(names: InventoryFiles::Csv::HEADERS, saved_by: "owner@example.com"), storemate_upload: upload, location_id: "gid://shopify/Location/11",
                          location_name: "Main Warehouse", rows_count: 1, checked_reading: reading, checked_at: 1.minute.ago, others_changed_count: 1).tap do |file|
      file.rows.create!(shopify_product_id: "gid://shopify/Product/7009", shopify_variant_id: "gid://shopify/ProductVariant/7109", handle: "confidential", product_title: "Confidential Statue Title",
                        free_units: 0, available: 2, committed: 0, unavailable: 0, on_hand_current: 2, on_hand_new: 0, outcome: "as_said")
    end
  end

  # An uploaded export of StoreMate that waits for its confirmation, with a warehouse a person may decide about.
  # A reading of StoreMate's API that waits beside a good one (#21): what the two answers and the choice of the source would change.
  let!(:storemate_reading) do
    good = { source: "api", uploaded_by: "StoreMate's API", generated_at: Time.current, last_read_at: Time.current, failed_sales_count: 0, digest: "digest", summary: { "units" => 1 } }
    StoremateUpload.create!(**good, state: "kept")
    StoremateUpload.create!(**good, state: "waiting").tap do |reading|
      StorematePurchase.create!(upload: reading, line: 1, storemate_purchase_id: 1, storemate_product_id: 40, title: "Confidential Statue Title", purchased_on: Date.new(2026, 11, 1), amount: 1,
                                units_count: 1, units: [ { "warehouse" => "Confidential Shelf", "warehouse_id" => 3, "linked" => false, "closed" => false, "count" => 1 } ])
    end
  end
  let!(:storemate_upload) do
    StoremateUpload.create!(uploaded_by: "owner@example.com", purchases_count: 1).tap do |upload|
      StorematePurchase.create!(upload: upload, line: 2, storemate_purchase_id: 1, storemate_product_id: 40, title: "Confidential Statue Title", purchased_on: Date.new(2026, 11, 1), amount: 1,
                                units_count: 1, units: [ { "warehouse" => "Confidential Shelf", "linked" => false, "closed" => false, "count" => 1 } ])
    end
  end

  # Every page and every action of the admin area except the login form itself.
  admin_pages = %w[
    /admin
    /admin/products
    /admin/products/new
    /admin/products/:product_id
    /admin/products/:product_id/history
    /admin/products/:listing_id/preparation
    /admin/products/:listing_id/shop/push
    /admin/imports
    /admin/shop_inventory
    /admin/shop_inventory/vendors
    /admin/shop_inventory/take_ins
    /admin/shop_inventory/take_overs
    /admin/shop_inventory/files
    /admin/shop_inventory/files/units
    /admin/shop_inventory/files/:stock_file_id
    /admin/shop_inventory/files/:stock_file_id/download
    /admin/import_runs
    /admin/franchises
    /admin/option_words
    /admin/discounts
    /admin/description_instructions
    /admin/settings
    /admin/settings/takeover
    /admin/settings/:key
    /admin/settings/:key/confirm
    /admin/sync_runs
    /admin/sync_runs/:sync_run_id
    /admin/storemate_uploads
    /admin/storemate_uploads/:upload_id
    /admin/storemate_readings/:reading_id
    /admin/storemate_counts
    /admin/connected_apps
    /admin/connected_apps/new
    /admin/connected_apps/:app_id/edit
  ].freeze
  admin_actions = [
    [ :patch, "/admin/ground" ],
    [ :put, "/admin/ground" ],
    [ :post, "/admin/products" ],
    [ :post, "/admin/products/:product_id/refetch" ],
    [ :post, "/admin/products/:product_id/reparse" ],
    [ :post, "/admin/products/:product_id/retry_images" ],
    [ :patch, "/admin/products/:product_id/review" ],
    [ :post, "/admin/products/:listing_id/preparation" ],
    [ :patch, "/admin/products/:listing_id/preparation" ],
    [ :put, "/admin/products/:listing_id/preparation" ],
    [ :post, "/admin/products/:listing_id/preparation/run" ],
    [ :post, "/admin/products/:listing_id/preparation/references" ],
    [ :patch, "/admin/products/:listing_id/preparation/hold" ],
    [ :patch, "/admin/products/:listing_id/preparation/standing" ],
    [ :patch, "/admin/products/:listing_id/preparation/review" ],
    [ :patch, "/admin/products/:listing_id/preparation/unlock" ],
    [ :patch, "/admin/products/:listing_id/preparation/version_lines" ],
    [ :patch, "/admin/products/:listing_id/preparation/version_lines/unlock" ],
    [ :patch, "/admin/products/:listing_id/preparation/version_lines/release" ],
    [ :patch, "/admin/products/:listing_id/preparation/version_lines/withdraw" ],
    [ :patch, "/admin/products/:listing_id/preparation/version_lines/photos" ],
    [ :patch, "/admin/products/:listing_id/preparation/variants/:variant_id" ],
    [ :patch, "/admin/products/:listing_id/preparation/images/:image_id" ],
    [ :patch, "/admin/products/:listing_id/preparation/images/:image_id/place" ],
    [ :post, "/admin/products/:listing_id/preparation/successors/:candidate_id/join" ],
    [ :delete, "/admin/products/:listing_id/preparation/successors/:candidate_id/join" ],
    [ :post, "/admin/products/:listing_id/preparation/successors/:candidate_id/refusal" ],
    [ :post, "/admin/products/:listing_id/shop/preview" ],
    [ :post, "/admin/products/:listing_id/shop/link" ],
    [ :delete, "/admin/products/:listing_id/shop/link" ],
    [ :post, "/admin/products/:listing_id/shop/other_statue" ],
    [ :delete, "/admin/products/:listing_id/shop/other_statue" ],
    [ :post, "/admin/products/:listing_id/shop/push" ],
    [ :post, "/admin/products/:listing_id/shop/push_and_activate" ],
    [ :post, "/admin/products/:listing_id/shop/purchases" ],
    [ :delete, "/admin/products/:listing_id/shop/purchases/:purchase_id" ],
    [ :post, "/admin/products/:listing_id/shop/take_over" ],
    [ :post, "/admin/products/:listing_id/shop/give_back" ],
    [ :post, "/admin/products/:listing_id/shop/pair_again" ],
    [ :post, "/admin/products/:listing_id/shop/release_pair" ],
    [ :post, "/admin/products/:listing_id/shop/discount" ],
    [ :delete, "/admin/products/:listing_id/shop/discount" ],
    [ :post, "/admin/imports/reconcile_stock" ],
    [ :post, "/admin/shop_inventory" ],
    [ :patch, "/admin/shop_inventory/vendors" ],
    [ :put, "/admin/shop_inventory/vendors" ],
    [ :post, "/admin/shop_inventory/decisions" ],
    [ :post, "/admin/shop_inventory/pictures" ],
    [ :get, "/admin/shop_inventory/model" ],
    [ :post, "/admin/shop_inventory/model" ],
    [ :delete, "/admin/shop_inventory/model" ],
    [ :post, "/admin/shop_inventory/take_ins/read" ],
    [ :post, "/admin/shop_inventory/take_ins/confirm" ],
    [ :post, "/admin/shop_inventory/take_overs" ],
    [ :post, "/admin/shop_inventory/take_overs/read" ],
    [ :post, "/admin/shop_inventory/files" ],
    [ :post, "/admin/shop_inventory/files/looked_at" ],
    [ :post, "/admin/shop_inventory/files/header" ],
    [ :post, "/admin/shop_inventory/files/:stock_file_id/reverse" ],
    [ :post, "/admin/shop_inventory/files/:stock_file_id/confirm_others" ],
    [ :post, "/admin/automation_stop" ],
    [ :delete, "/admin/automation_stop" ],
    [ :patch, "/admin/franchises/sorting" ],
    [ :patch, "/admin/franchises/:franchise_id" ],
    [ :put, "/admin/franchises/:franchise_id" ],
    [ :patch, "/admin/franchises/:franchise_id/confirm" ],
    [ :post, "/admin/franchises/:franchise_id/merge" ],
    [ :post, "/admin/franchises/:franchise_id/entry" ],
    [ :post, "/admin/franchises/:franchise_id/same" ],
    [ :post, "/admin/franchises/:franchise_id/unlink" ],
    [ :post, "/admin/description_instructions" ],
    [ :post, "/admin/description_instructions/reuse/:text_id" ],
    [ :post, "/admin/description_instructions/built_in" ],
    [ :patch, "/admin/settings/:key" ],
    [ :put, "/admin/settings/:key" ],
    [ :delete, "/admin/settings/:key" ],
    [ :post, "/admin/settings/:key/review" ],
    [ :post, "/admin/settings/:key/confirm" ],
    [ :post, "/admin/settings/takeover" ],
    [ :post, "/admin/sync_runs" ],
    [ :post, "/admin/storemate_uploads" ],
    [ :delete, "/admin/storemate_uploads/:upload_id" ],
    [ :post, "/admin/storemate_uploads/:upload_id/confirmation" ],
    [ :patch, "/admin/storemate_warehouses" ],
    [ :post, "/admin/storemate_readings" ],
    [ :post, "/admin/storemate_readings/:reading_id/use" ],
    [ :post, "/admin/storemate_readings/:reading_id/leave" ],
    [ :patch, "/admin/storemate_source" ],
    [ :put, "/admin/storemate_source" ],
    [ :put, "/admin/storemate_warehouses" ],
    [ :post, "/admin/connected_apps" ],
    [ :patch, "/admin/connected_apps/:app_id" ],
    [ :put, "/admin/connected_apps/:app_id" ],
    [ :post, "/admin/connected_apps/:app_id/revoke" ],
    [ :delete, "/admin/connected_apps/:app_id" ]
  ].freeze

  def path_for(template)
    {
      ":product_id" => product, ":listing_id" => product, ":sync_run_id" => sync_run, ":app_id" => connected_app,
      ":franchise_id" => franchise, ":variant_id" => prepared_variant, ":image_id" => prepared_image, ":purchase_id" => purchase,
      ":text_id" => description_text, ":candidate_id" => successor_candidate, ":upload_id" => storemate_upload, ":reading_id" => storemate_reading, ":stock_file_id" => stock_file
    }.reduce(template) { |path, (placeholder, record)| path.sub(placeholder, record.id.to_s) }.sub(":key", "IMPORT_AUTOMATION")
  end

  def action_params(path)
    case path
    when "/admin/products" then { url: product_url }
    when "/admin/sync_runs" then { supplier: "fnc", mode: "incremental" }
    when "/admin/storemate_uploads" then { purchases_file: storemate_file(storemate_csv([ storemate_row(2) ])) }
    when %r{/confirmation\z} then { basis: Stock::Storemate::Holdings.new(storemate_upload).basis }
    when "/admin/shop_inventory/files" then { kind: "one_product", product: "7009" }
    when "/admin/shop_inventory/files/looked_at" then { kind: "units", seen: [ "digest" ] }
    when "/admin/shop_inventory/files/header" then { header_line: InventoryFiles::Csv::HEADERS.join(",") }
    when %r{/shop_inventory/files/:stock_file_id/confirm_others\z} then { reading: stock_file.checked_reading_id }
    when "/admin/storemate_warehouses" then { warehouses: { "0" => { name: "Confidential Shelf", counts: "true" } } }
    when "/admin/storemate_source" then { source: "api" }
    when %r{\A/admin/connected_apps} then { name: "Another app", redirect_uri: "https://chatgpt.com/connector/oauth/another" }
    when %r{/preparation/hold\z} then { state: "exclude", note: "No." }
    when %r{/preparation/unlock\z} then { field: "title" }
    when %r{/preparation/standing\z} then { standing: "main" }
    when "/admin/franchises/sorting" then { standing: { franchise.id => "main", other_franchise.id => "side" }, shown: { franchise.id => "", other_franchise.id => "" } }
    when %r{/preparation/version_lines\z} then { version_lines: { "A" => "Changed" } }
    when %r{/preparation/version_lines/unlock\z} then { label: "A" }
    when %r{/preparation/version_lines/release\z} then { shown: Imports::VersionLineRelease.new(prepared).digest }
    when %r{/preparation/variants/} then { variant: { sku: "CHANGED", price_eur: "1" } }
    when %r{/preparation/images/\d+/place\z} then { place: "first" }
    when %r{/preparation/images/} then { decision: "approve" }
    when %r{/preparation/run\z} then { steps: %w[pricing] }
    when %r{/shop/(link|other_statue)\z} then { shop_product: "gid://shopify/Product/7001" }
    when %r{/shop/push\z} then { preview_id: "1", shop: "test-shop.myshopify.com" }
    when %r{/shop/push_and_activate\z} then { basis_id: "1", digest: "digest", shop: "test-shop.myshopify.com" }
    when %r{/shop/purchases\z} then { shop_variant: shop_variant.id, quantity: "2", purchased_on: Date.current.iso8601, reference: "PO-2" }
    when %r{/shop/take_over\z} then { units: { shop_variant.id.to_s => "0" }, seen: { shop_variant.id.to_s => Time.current.iso8601 } }
    when %r{/shop/discount\z} then { shop_variant: shop_variant.id, amount: "10", ends_on: Date.current.iso8601 }
    when %r{/preparation\z} then { prepared: { title: "Changed", character: "Changed" } }
    when %r{/admin/franchises/:franchise_id/merge\z} then { target_id: other_franchise.id }
    when %r{/admin/franchises/:franchise_id/(confirm|entry)\z} then { category: "Anime and Manga", shop: "test-shop.myshopify.com", name: franchise.name }
    when %r{/admin/franchises/:franchise_id/same\z} then { entry_id: "gid://shopify/Metaobject/101" }
    when %r{\A/admin/franchises} then { franchise: { name: "Changed", category: "Anime and Manga" } }
    when %r{\A/admin/settings} then { value: "drafts", password: password, basis: "0", shop: "test-shop.myshopify.com" }
    when "/admin/description_instructions" then { description_instruction: Ai::Prompts::ProductCopy::BUILT_IN.to_h.merge(audience: "for someone else.") }
    else {}
    end
  end

  def database_state
    {
      products: Product.order(:id).map(&:attributes),
      sync_runs: SyncRun.order(:id).map(&:attributes),
      changes: ProductChange.count,
      snapshots: ProductSnapshot.count,
      sessions: AdminSession.count,
      prepared: [ PreparedProduct, PreparedVariant, PreparedImage, PreparedVersionLine, Franchise, FranchiseAlias, SuccessorCandidate, PreparedProductSource ].map { |model|
        model.order(:id).map(&:attributes)
      },
      decisions: ImportDecision.count,
      shop: [ ShopProduct, OtherStatue, ShopPush, ShopPushRequest, FranchisePush ].map { |model| model.order(:id).map(&:attributes) },
      stock: [ ShopVariant, StockEntry, Purchase, Discount, StockWebhookEvent ].map { |model| model.order(:id).map(&:attributes) },
      storemate: [ StoremateUpload, StorematePurchase, StoremateWarehouse, StoremateCount, ShopQuantity ].map { |model| model.order(:id).map(&:attributes) },
      inventory: [ ShopInventoryReading, ShopInventoryItem, InventoryFile, InventoryFileRow, InventoryConfirmation, InventoryHeader ].map { |model| model.order(:id).map(&:attributes) },
      description_instructions: DescriptionInstruction.order(:id).map(&:attributes),
      import_runs: ImportRun.order(:id).map(&:attributes),
      automation: [ AutomationStop, ScheduledDraft ].map { |model| model.order(:id).map(&:attributes) },
      settings: [ Setting, SettingChange, ReauthFailure ].map { |model| model.order(:id).map(&:attributes) },
      admin_owners: AdminUser.where(owner: true).count,
      oauth_clients: Doorkeeper::Application.order(:id).map(&:attributes),
      oauth_access: Doorkeeper::AccessToken.order(:id).map(&:attributes)
    }
  end

  def set_cookie_lines
    Array(response.headers["Set-Cookie"]).flat_map { |value| value.to_s.split("\n") }
  end

  def sign_in(email: admin.email, password: self.password)
    post admin_login_path, params: { email: email, password: password }
  end

  def expect_login_redirect
    expect(response).to have_http_status(:found)
    expect(response).to redirect_to("/admin/login")
  end

  def with_forgery_protection
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    yield
  ensure
    ActionController::Base.allow_forgery_protection = original
  end

  describe "the access control list of this spec" do
    it "covers every admin route" do
      routed = Rails.application.routes.routes.filter_map do |route|
        controller = route.defaults[:controller].to_s
        next unless controller.start_with?("admin/") && controller != "admin/sessions"

        [ route.verb.downcase.to_sym, route.path.spec.to_s.delete_suffix("(.:format)") ]
      end
      listed = admin_pages.map { |path| [ :get, path ] } + admin_actions
      normalised = listed.map { |verb, path| [ verb, path.sub(/:(product|sync_run|app|franchise|upload|reading|stock_file)_id/, ":id").sub(":listing_id", ":product_id") ] }

      expect(normalised).to match_array(routed)
    end

    it "sits behind Admin::BaseController, which requires a session before every action" do
      controllers = Rails.application.routes.routes.filter_map { |route| route.defaults[:controller] }.grep(%r{\Aadmin/}).uniq - [ "admin/sessions" ]

      controllers.each do |name|
        klass = "#{name}_controller".camelize.constantize
        filters = klass._process_action_callbacks.select { |callback| callback.kind == :before }.map(&:filter)

        expect(klass.ancestors).to include(Admin::BaseController)
        expect(filters).to include(:require_admin), "#{klass} does not run require_admin"
      end
    end
  end

  describe "when signed out" do
    admin_pages.each do |template|
      it "redirects GET #{template} to the login page" do
        get path_for(template)

        expect_login_redirect
        expect(response.body).not_to include("Confidential Statue Title")
        expect(response.body).not_to include(product.source_url)
      end
    end

    it "asks to sign in and shows no admin data after the redirect" do
      get "/admin/products"
      follow_redirect!

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Please sign in.")
      expect(response.body).to include("Sign in")
      expect(response.body).not_to include("Confidential Statue Title")
    end

    admin_actions.each do |verb, template|
      it "refuses #{verb.to_s.upcase} #{template}: nothing is enqueued and nothing changes" do
        before_state = database_state

        public_send(verb, path_for(template), params: action_params(template))

        expect_login_redirect
        expect(enqueued_jobs).to be_empty
        expect(database_state).to eq(before_state)
      end
    end

    it "refuses every action for an XHR / Turbo request as well" do
      before_state = database_state

      admin_actions.each do |verb, template|
        public_send(verb, path_for(template), params: action_params(template), xhr: true)

        expect_login_redirect
      end
      admin_pages.each do |template|
        get path_for(template), headers: { "Accept" => "text/vnd.turbo-stream.html, text/html" }

        expect_login_redirect
      end

      expect(enqueued_jobs).to be_empty
      expect(database_state).to eq(before_state)
    end

    it "does not accept the API token as an admin credential" do
      before_state = database_state

      admin_pages.each do |template|
        get path_for(template), headers: api_headers.merge("Accept" => "text/html")
        expect_login_redirect

        get path_for(template), params: { token: api_token }
        expect_login_redirect
      end
      admin_actions.each do |verb, template|
        public_send(verb, path_for(template), params: action_params(template), headers: { "Authorization" => "Bearer #{api_token}" })
        expect_login_redirect
      end

      expect(enqueued_jobs).to be_empty
      expect(database_state).to eq(before_state)
    end

    it "does not accept a forged, unsigned session cookie" do
      session = admin.sessions.create!(last_active_at: Time.current)

      [ session.id.to_s, "1", "0", "true", "null", "-1 OR 1=1" ].each do |value|
        cookies["admin_session_id"] = value
        get "/admin"

        expect_login_redirect
      end
      expect(enqueued_jobs).to be_empty
    end

    it "redirects the root path into the protected admin area" do
      get "/"
      expect(response).to redirect_to("/admin")

      follow_redirect!
      expect_login_redirect
    end

    it "does not serve admin pages from a cache" do
      get "/admin"

      expect(response.headers["Cache-Control"].to_s).not_to include("public")
    end
  end

  describe "GET /admin/login" do
    it "renders the sign-in form" do
      get "/admin/login"

      expect(response).to have_http_status(:ok)
      form = Nokogiri::HTML(response.body).at_css("form[action='/admin/login']")
      expect(form).to be_present
      expect(form["method"]).to eq("post")
      expect(form.at_css("input[name='email']")).to be_present
      expect(form.at_css("input[name='password'][type='password']")).to be_present
      expect(response.body).to include('content="noindex,nofollow"')
    end

    it "forbids framing of the sign-in form" do
      get "/admin/login"

      expect(response.headers["Content-Security-Policy"]).to include("frame-ancestors 'none'", "form-action 'self'")
    end

    it "shows neither admin data nor the admin navigation" do
      get "/admin/login"

      expect(response.body).not_to include("Confidential Statue Title")
      expect(response.body).not_to include("owner@example.com")
      expect(response.body).not_to include("Sign out")
    end

    it "explains how to create the first admin when none exists" do
      AdminUser.destroy_all

      get "/admin/login"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("No admin user exists yet")
    end

    it "redirects an admin who is already signed in to the dashboard" do
      sign_in

      get "/admin/login"

      expect(response).to redirect_to("/admin")
    end
  end

  describe "POST /admin/login" do
    context "with the correct password" do
      it "signs the admin in and redirects to the dashboard" do
        travel_to(Time.utc(2026, 12, 1, 9, 0, 0)) do
          sign_in

          expect(response).to redirect_to("/admin")
          expect(flash[:notice]).to eq("Signed in.")
          expect(AdminSession.count).to eq(1)
          expect(AdminSession.last).to have_attributes(admin_user_id: admin.id, ip_address: "127.0.0.1", last_active_at: Time.utc(2026, 12, 1, 9, 0, 0))
          expect(admin.reload.last_sign_in_at).to eq(Time.utc(2026, 12, 1, 9, 0, 0))

          follow_redirect!
          expect(response).to have_http_status(:ok)
          expect(response.body).to include("Dashboard")
          expect(response.body).to include("owner@example.com")
          expect(response.body).to include("Sign out")
        end
      end

      it "gives access to every admin page" do
        sign_in

        # A stock file is given out only while it is up to date; this one is not, and its page says so.
        (admin_pages - %w[/admin/shop_inventory/files/:stock_file_id/download]).each do |template|
          get path_for(template)

          expect(response).to have_http_status(:ok), "GET #{template} answered #{response.status}"
        end
        get path_for("/admin/shop_inventory/files/:stock_file_id/download")
        expect(response).to redirect_to("/admin/shop_inventory/files/#{stock_file.id}")
      end

      it "ignores letter case and surrounding spaces in the email address" do
        sign_in(email: "  OWNER@Example.COM ")

        expect(response).to redirect_to("/admin")
        expect(AdminSession.count).to eq(1)
      end

      it "returns to the admin page that was requested before signing in" do
        get "/admin/products", params: { status: "failed", sort: "title" }
        expect_login_redirect

        sign_in

        expect(response).to redirect_to("/admin/products?status=failed&sort=title")
      end

      it "does not return to a page requested by a refused action" do
        post "/admin/products/#{product.id}/refetch"
        expect_login_redirect

        sign_in

        expect(response).to redirect_to("/admin")
        expect(enqueued_jobs).to be_empty
      end

      it "sets an HttpOnly, SameSite=Lax session cookie that does not expose the session id" do
        sign_in

        cookie = set_cookie_lines.find { |line| line.start_with?("admin_session_id=") }
        expect(cookie).to be_present
        expect(cookie).to match(/;\s*httponly/i)
        expect(cookie).to match(/;\s*samesite=lax/i)
        expect(cookie).to match(/;\s*expires=/i)
        expect(cookie).to match(%r{;\s*path=/(;|\z)}i)
        expect(set_cookie_lines).to all(match(/;\s*httponly/i))
        expect(cookies["admin_session_id"]).not_to eq(AdminSession.last.id.to_s)
        expect(cookies["admin_session_id"]).to include("--")
      end

      it "marks the session cookie Secure when the application enforces SSL" do
        allow(Rails.application.config).to receive(:force_ssl).and_return(true)
        https!

        sign_in

        cookie = set_cookie_lines.find { |line| line.start_with?("admin_session_id=") }
        expect(cookie).to match(/;\s*secure/i)
        expect(cookie).to match(/;\s*httponly/i)
      end

      it "never echoes the password" do
        sign_in
        expect(response.body).not_to include(password)

        follow_redirect!
        expect(response.body).not_to include(password)
        expect(response.headers.to_h.to_s).not_to include(password)
      end

      it "keeps separate sessions for separate sign-ins" do
        sign_in
        first_cookie = cookies["admin_session_id"]
        delete "/admin/logout"
        sign_in

        expect(AdminSession.count).to eq(1)
        expect(cookies["admin_session_id"]).not_to eq(first_cookie)
      end
    end

    context "with wrong credentials" do
      {
        "a wrong password" => -> { { email: admin.email, password: "wrong-horse-battery-staple" } },
        "the password in another letter case" => -> { { email: admin.email, password: password.upcase } },
        "a prefix of the password" => -> { { email: admin.email, password: password[0..-2] } },
        "an unknown email address" => -> { { email: "nobody@example.com", password: password } },
        "an empty password" => -> { { email: admin.email, password: "" } },
        "an empty email address" => -> { { email: "", password: password } },
        "no parameters" => -> { {} },
        "the API token as the password" => -> { { email: admin.email, password: api_token } },
        "nested parameters" => -> { { email: { "$ne" => "" }, password: { "$ne" => "" } } },
        "a SQL fragment" => -> { { email: "' OR 1=1 --", password: "' OR 1=1 --" } }
      }.each do |description, params|
        it "does not sign in with #{description}" do
          post admin_login_path, params: instance_exec(&params)

          expect_login_redirect
          expect(flash[:alert]).to eq("Invalid email or password.")
          expect(AdminSession.count).to eq(0)
          expect(cookies["admin_session_id"]).to be_blank
          expect(admin.reload.last_sign_in_at).to be_nil

          get "/admin"
          expect_login_redirect
        end
      end

      it "shows the same generic error for a wrong password and for an unknown email address" do
        sign_in(password: "wrong-horse-battery-staple")
        wrong_password = [ response.status, response.location, flash[:alert] ]
        follow_redirect!
        wrong_password_page = Nokogiri::HTML(response.body).at_css("[role='alert']").text

        sign_in(email: "nobody@example.com")
        unknown_email = [ response.status, response.location, flash[:alert] ]
        follow_redirect!
        unknown_email_page = Nokogiri::HTML(response.body).at_css("[role='alert']").text

        expect(unknown_email).to eq(wrong_password)
        expect(unknown_email_page).to eq(wrong_password_page)
        expect(wrong_password_page).to eq("Invalid email or password.")
        expect(response.body).not_to include("nobody@example.com")
      end

      it "does not sign in when no admin user exists" do
        AdminUser.destroy_all

        sign_in

        expect_login_redirect
        expect(AdminSession.count).to eq(0)
      end

      it "does not end an existing session of the same browser" do
        sign_in
        sign_in(password: "wrong-horse-battery-staple")

        expect(AdminSession.count).to eq(1)
        get "/admin"
        expect(response).to have_http_status(:ok)
      end
    end
  end

  describe "sign-in rate limiting" do
    before { allow(Rails.cache).to receive(:increment).and_return(11) }

    it "refuses further attempts, even with the correct password, after 10 attempts in 3 minutes" do
      sign_in

      expect_login_redirect
      expect(flash[:alert]).to eq("Too many attempts. Try again in a few minutes.")
      expect(AdminSession.count).to eq(0)
      expect(cookies["admin_session_id"]).to be_blank
      expect(Rails.cache).to have_received(:increment).with(a_string_including("127.0.0.1"), 1, expires_in: 3.minutes)

      get "/admin"
      expect_login_redirect
    end

    it "still shows the sign-in form" do
      get "/admin/login"

      expect(response).to have_http_status(:ok)
    end

    it "does not lock out an admin who is already signed in" do
      allow(Rails.cache).to receive(:increment).and_return(1)
      sign_in
      allow(Rails.cache).to receive(:increment).and_return(11)

      get "/admin/products"

      expect(response).to have_http_status(:ok)
    end
  end

  describe "DELETE /admin/logout" do
    before { sign_in }

    it "ends the session" do
      expect { delete "/admin/logout" }.to change(AdminSession, :count).from(1).to(0)

      expect_login_redirect
      expect(flash[:notice]).to eq("Signed out.")
      expect(cookies["admin_session_id"]).to be_blank
    end

    it "redirects every later admin request to the login page" do
      delete "/admin/logout"

      admin_pages.each do |template|
        get path_for(template)

        expect_login_redirect
      end
      post "/admin/products/#{product.id}/refetch"
      expect_login_redirect
      expect(enqueued_jobs).to be_empty
    end

    it "invalidates the cookie on the server, so replaying it does not work" do
      stolen = cookies["admin_session_id"]
      delete "/admin/logout"

      cookies["admin_session_id"] = stolen
      get "/admin"

      expect_login_redirect
    end

    it "only ends the session of this browser" do
      other_session = admin.sessions.create!(last_active_at: Time.current)

      delete "/admin/logout"

      expect(AdminSession.all).to eq([ other_session ])
    end

    it "is harmless when nobody is signed in" do
      delete "/admin/logout"
      delete "/admin/logout"

      expect_login_redirect
    end
  end

  describe "an established session" do
    before { sign_in }

    it "stops working when its database record is deleted" do
      get "/admin"
      expect(response).to have_http_status(:ok)

      AdminSession.delete_all
      get "/admin"

      expect_login_redirect
      post "/admin/products/#{product.id}/refetch"
      expect_login_redirect
      expect(enqueued_jobs).to be_empty
    end

    it "stops working when the admin user is deleted" do
      admin.destroy!

      get "/admin"

      expect_login_redirect
      expect(AdminSession.count).to eq(0)
    end

    it "stops working once it has been idle for longer than the session lifetime" do
      AdminSession.last.update_column(:last_active_at, (FeedSettings.admin_session_ttl_days.days + 1.minute).ago)

      get "/admin"

      expect_login_redirect
    end

    it "keeps working within the session lifetime and records the activity" do
      session = AdminSession.last
      session.update_column(:last_active_at, (FeedSettings.admin_session_ttl_days.days - 1.hour).ago)

      get "/admin"

      expect(response).to have_http_status(:ok)
      expect(session.reload.last_active_at).to be_within(1.minute).of(Time.current)
    end

    it "is bound to the signed cookie, not to a guessable id" do
      session_id = AdminSession.last.id
      cookies["admin_session_id"] = session_id.to_s

      get "/admin"

      expect_login_redirect
    end

    it "rejects a cookie whose signature was tampered with" do
      value, signature = cookies["admin_session_id"].split("--", 2)
      cookies["admin_session_id"] = "#{value}--#{signature.reverse}"

      get "/admin"

      expect_login_redirect
    end

    it "sends a restrictive Content-Security-Policy that forbids framing" do
      [ "/admin", "/admin/products/#{product.id}" ].each do |path|
        get path
        policy = response.headers["Content-Security-Policy"]

        expect(policy).to include("default-src 'self'", "object-src 'none'", "base-uri 'self'", "form-action 'self'", "frame-ancestors 'none'")
        expect(policy).to match(/script-src 'self'/)
        expect(policy).not_to include("unsafe-inline", "unsafe-eval")
      end
    end

    it "sends admin pages with Cache-Control: no-store" do
      get "/admin/products/#{product.id}"

      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to eq("no-store")
    end
  end

  describe "CSRF protection (enabled outside the test environment)" do
    it "rejects an admin action without an authenticity token and accepts it with one" do
      sign_in

      with_forgery_protection do
        post "/admin/products/#{product.id}/refetch"
        expect(response).to have_http_status(:unprocessable_content)
        expect(enqueued_jobs).to be_empty
        expect(product.reload.refetch_requested_at).to be_nil

        post "/admin/products/#{product.id}/refetch", params: { authenticity_token: "forged-token" }
        expect(response).to have_http_status(:unprocessable_content)
        expect(enqueued_jobs).to be_empty

        post "/admin/sync_runs", params: { supplier: "fnc" }
        expect(response).to have_http_status(:unprocessable_content)
        expect(enqueued_jobs).to be_empty

        get "/admin/products/#{product.id}"
        token = Nokogiri::HTML(response.body).at_css("form[action='/admin/products/#{product.id}/refetch'] input[name='authenticity_token']")["value"]
        post "/admin/products/#{product.id}/refetch", params: { authenticity_token: token }
        expect(response).to redirect_to("/admin/products/#{product.id}")
        expect(enqueued_jobs.size).to eq(1)
      end
    end

    it "rejects a sign-in without an authenticity token" do
      with_forgery_protection do
        sign_in

        expect(response).to have_http_status(:unprocessable_content)
        expect(AdminSession.count).to eq(0)
      end
    end

    it "does not apply to the token-authenticated API" do
      with_forgery_protection do
        get "/api/v1/products", headers: api_headers

        expect(response).to have_http_status(:ok)
      end
    end
  end
end
