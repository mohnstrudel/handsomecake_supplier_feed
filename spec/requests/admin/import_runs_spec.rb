require "rails_helper"

# The scheduled run in the admin interface: the stage the owner set, the
# runs as they recorded themselves, and what the latest dry runs say. It
# shows; nothing here starts a run or changes the stage.
RSpec.describe "Admin scheduled runs of the import", type: :request do
  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:now) { Time.utc(2026, 12, 10, 12) }

  around { |example| travel_to(now) { example.run } }

  before { sign_in_admin }

  def page = Nokogiri::HTML(response.body)
  def page_text = page.text.squish
  def rows = page.css("table tbody tr").map { |row| row.text.squish }
  def run(status, started_at: now - 1.hour, **attributes)
    finished = status == "running" ? nil : started_at + 3.minutes
    ImportRun.create!({ stage: "dry_run", status: status, trigger: "scheduler", started_at: started_at, finished_at: finished, batch_limit: 10, since: Date.new(2026, 12, 10) }.merge(attributes))
  end

  # A ready product whose latest push is the given one.
  def pushed(status:, action:, steps: [], dry_run: true, by: Imports::Automation::BY, problems: [])
    prepared = create(:prepared_product, supplier_product: create(:product, :published), state: "ready", eligibility: "eligible")
    prepared.shop_pushes.create!(dry_run: dry_run, status: status, action: action, started_by: by, steps: steps, problems: problems, finished_at: now)
    prepared
  end

  def planned(name = "create_product") = [ { "name" => name, "status" => "planned" } ]

  describe "the list of runs" do
    it "shows each run with its numbers, its ending and what it said, newest first, and filters by status" do
      run("done", started_at: now - 3.hours, counts: ImportRun::COUNTS.index_with(0).merge("listings_new" => 4, "listings_waiting" => 2, "dry_runs_create" => 3, "ai_requests" => 7),
                  ai_cost_usd: BigDecimal("0.1234"), notes: [ { "code" => "time_box", "detail" => "The run reached its time box." } ])
      run("skipped", started_at: now - 2.hours, finished_at: now - 2.hours, notes: [ { "code" => "locked", "detail" => "Another scheduled run was working; this one did nothing." } ])
      run("blocked", started_at: now - 1.hour, shop_stop: "shop_refused", ai_stop: "ai_budget", notes: [ { "code" => "shop_refused", "detail" => "No dry run was made: the shop refused access." } ])

      get admin_import_runs_path

      expect(response).to have_http_status(:ok)
      expect(rows.size).to eq(3)
      expect(rows[0]).to include("blocked", "the shop refused access", "AI budget used up", "No dry run was made: the shop refused access.")
      expect(rows[1]).to include("skipped", "Another scheduled run was working; this one did nothing.")
      expect(rows[2]).to include("done", "3 min 0 s", "4 new (2 wait)", "7 calls", "0.1234", "3 create", "The run reached its time box.", "scheduler · dry run · limit 10 · since 2026-12-10")
      expect(page_text).to include("now off")

      get admin_import_runs_path(status: "skipped")
      expect(rows.sole).to include("skipped")
      get admin_import_runs_path(status: "anything")
      expect(rows.size).to eq(3)
    end

    it "shows how many listings the dry runs read again, and why they read no further" do
      detail = "The supplier refused the reading of a listing (HTTP 403): the dry runs read no further listing in this run, and no push asks the supplier again until a synchronisation goes through."
      run("blocked", counts: ImportRun::COUNTS.index_with(0).merge("listings_read" => 3, "dry_runs_blocked" => 4), notes: [ { "code" => "reading_refused", "detail" => detail } ])
      run("done", started_at: now - 2.hours, counts: ImportRun::COUNTS.index_with(0).merge("listings_read" => 1))

      get admin_import_runs_path

      expect(rows[0]).to include("3 listings read again", "reading refused", detail)
      expect(rows[1]).to include("1 listing read again")
      expect(rows[1]).not_to include("reading")

      get admin_imports_path
      expect(page.at_css("#last-run").text.squish).to include("4 dry runs, 0 model calls (0.0000 USD), 3 listings read again")
    end

    it "offers nothing that starts a run or changes the stage" do
      run("done")

      get admin_import_runs_path

      # The notice of the sign-in stands first in main and can be dismissed; that button starts nothing.
      expect(page.css("main form[method='post'], main button:not(.flash-dismiss), main input[type='submit']")).to be_empty
      get admin_imports_path
      expect(page.css("#automation form, #automation button")).to be_empty
    end

    it "offers in the stages that are on the stop of the drafts and nothing else" do
      run("done", stage: "drafts")

      with_env("IMPORT_AUTOMATION" => "drafts") { get admin_import_runs_path }
      expect(page.css("main form[method='post']").map { |form| form["action"] }).to eq([ admin_automation_stop_path ])
      with_env("IMPORT_AUTOMATION" => "drafts") { get admin_imports_path }
      expect(page.css("#automation form").map { |form| form["action"] }).to eq([ admin_automation_stop_path ])
    end

    # #28.
    it "shows what each run of the stage drafts created, and why its writes ended" do
      run("blocked", stage: "drafts", write_stop: "write_failed",
                     counts: ImportRun::COUNTS.index_with(0).merge("drafts_created" => 2, "drafts_failed" => 1, "drafts_left" => 1, "drafts_waiting" => 4))
      run("done", started_at: now - 2.hours)

      get admin_import_runs_path

      expect(rows[0]).to include("2 created · 0 incomplete · 1 failed · 0 blocked", "1 left to a person · 4 wait", "write failed")
      expect(rows[1]).not_to include("created")

      with_env("IMPORT_AUTOMATION" => "drafts") { get admin_imports_path }
      expect(page.at_css("#last-run").text.squish).to include("Drafts: 2 created, 1 not, the writes ended: write failed.")
    end

    it "says what stage 2 would create now and what waits for which reason, each count a link to the products" do
      since = "2000-01-01"
      created = pushed(status: "planned", action: "create", steps: planned)
      busy = pushed(status: "planned", action: "create", steps: planned)
      busy.shop_push_requests.create!(dry_run: true, requested_by: "owner@example.com", created_at: now - 1.minute)
      lacking = pushed(status: "planned", action: "create", steps: planned, problems: [ { "code" => "translation_missing", "detail" => "fr", "blocks" => false } ])

      get admin_import_runs_path
      expect(page.at_css("#stage-two")).to be_nil

      with_env("IMPORT_AUTOMATION" => "dry_run", "IMPORT_AUTOMATION_SINCE" => since) { get admin_import_runs_path }
      section = page.at_css("#stage-two")
      expect(section.text.squish).to include("What the scheduled run would create now", "at most 3 a run and 10 a business day (0 attempted today)",
                                             "The stage now is dry_run: no draft is created", "Would be created 1",
                                             "Only listings the feed first saw on or after 2000-01-01 (IMPORT_AUTOMATION_SINCE).",
                                             "Waits: somebody is working on it 1", "Waits: the draft would lack something 1")
      expect(section.css("a").map { |link| link["href"] }).to include(admin_imports_path(draft: "would_create"), admin_imports_path(draft: "person_at"),
                                                                     admin_imports_path(draft: "draft_would_lack"))

      with_env("IMPORT_AUTOMATION_SINCE" => since) { get admin_imports_path(draft: "would_create") }
      expect(page.css("table tbody tr a").map { |link| link["href"] }.join).to include(created.supplier_product.id.to_s)
      expect(page.at_css("#draft-filter").text).to include("Scheduled draft: would be created")
      with_env("IMPORT_AUTOMATION_SINCE" => since) { get admin_imports_path(draft: "draft_would_lack") }
      expect(page.css("table tbody tr").size).to eq(1)
      expect(page.css("table tbody tr a").map { |link| link["href"] }.join).to include(lacking.supplier_product.id.to_s)

      with_env("IMPORT_AUTOMATION" => "drafts") { get admin_import_runs_path }
      expect(page.at_css("#stage-two").text.squish).to include("IMPORT_AUTOMATION_SHOP does not name the configured shop: no draft is created.",
                                                              "IMPORT_AUTOMATION_SINCE is not set: no product is created.", "Would be created 0")
      with_env("IMPORT_AUTOMATION" => "drafts", "IMPORT_AUTOMATION_SHOP" => "test-shop.myshopify.com", "SHOPIFY_SHOP_DOMAIN" => "test-shop.myshopify.com") { get admin_import_runs_path }
      expect(page.at_css("#stage-two").text.squish).to include("The writes are released for the configured shop (IMPORT_AUTOMATION_SHOP).")
    end

    # The review of #111, step 5: a present state stands in sight, and the tile never says that the run writes what it does not write.
    it "says in sight whether the writes are released, held for want of a shop, or stopped" do
      in_sight = -> { page.at_css("main").dup.tap { |main| main.css("details").each(&:remove) } }
      settings = { "IMPORT_AUTOMATION" => "drafts", "IMPORT_AUTOMATION_STOCK" => "true", "IMPORT_AUTOMATION_SINCE" => "2000-01-01" }
      shop = { "IMPORT_AUTOMATION_SHOP" => "test-shop.myshopify.com", "SHOPIFY_SHOP_DOMAIN" => "test-shop.myshopify.com" }

      with_env(settings) { get admin_import_runs_path }
      expect(in_sight.call.at_css("#stage").text.squish).to include("At the moment it writes nothing to the shop: no shop is released for its writes. Otherwise it would create new products as drafts and keep the stock")
      expect(in_sight.call.at_css("#stage").text).not_to include("It also keeps the stock")
      expect(in_sight.call.at_css("#scheduled-stock").text).to include("No stock is written: no shop is released for the run's writes.")

      with_env(settings.merge(shop)) { get admin_import_runs_path }
      expect(in_sight.call.at_css("#stage").text).to include("It also keeps the stock in the shop right by itself")
      expect(in_sight.call.at_css("#stage-two").text.squish).to include("from listings the app first saw on 2000-01-01 or later", "Its drafts are released for your shop.")
      expect(in_sight.call.at_css("#scheduled-stock").text).to include("Its stock writes are released for your shop.")

      AutomationStop.create!(stopped_by: "owner@example.com")
      with_env(settings.merge(shop)) { get admin_import_runs_path }
      expect(in_sight.call.at_css("#stage").text).to include("At the moment it writes nothing to the shop: an administrator stopped it.")
      expect(in_sight.call.at_css("#stage-two").text).to include("No draft is created: an administrator stopped the run's writes.")
      expect(in_sight.call.text).not_to include("released for your shop")
    end

    # #121.
    it "says how many side products a run passed over, with what the run said of them, and nothing where it passed none over" do
      run("done", stage: "drafts", started_at: now - 2.hours, counts: ImportRun::COUNTS.index_with(0).merge("drafts_created" => 1, "drafts_spaced" => 2),
                  notes: [ { "code" => "side_distance", "detail" => "2 side products were passed over: their turn has not come." } ])
      run("done", stage: "drafts", started_at: now - 1.hour, counts: ImportRun::COUNTS.index_with(0).merge("drafts_spaced" => 1))
      run("done", stage: "drafts", started_at: now - 30.minutes)

      get admin_import_runs_path

      expect(rows[2]).to include("1 created", "2 side products passed over, not their turn", "2 side products were passed over: their turn has not come.")
      expect(rows[1]).to include("1 side product passed over, not their turn")
      expect(rows[0]).not_to include("passed over")
      expect(page.css("[data-spaced]").size).to eq(2)
    end

    it "counts the side products that wait as their own tiles, each a link to its products in Shop import" do
      franchise = create(:franchise, name: "Main Saga")
      Franchises::Directory.new.set_standing(franchise, "main", by: "owner@example.com")
      first, second, waited = Array.new(3) { pushed(status: "planned", action: "create", steps: planned) }
      old = ImportRun.create!(stage: "drafts", status: "done", trigger: "cli", started_at: now - 20.days, finished_at: now - 20.days, batch_limit: 1)
      DraftWait.create!(prepared_product: waited, import_run: old, waiting_since: now - 14.days)
      settings = { "IMPORT_AUTOMATION" => "dry_run", "IMPORT_AUTOMATION_SINCE" => "2000-01-01" }

      with_env(settings) { get admin_import_runs_path }

      expect(page.at_css("#stage-two").text.squish).to include("Would be created 1", "Waits: side product that waited 14 days, yours to decide 1", "Waits: side product, its turn has not come 1")
      expect(page.at_css("#stage-two").css("a").map { |link| link["href"] }).to include(admin_imports_path(draft: "side_waited_out"), admin_imports_path(draft: "side_distance"))

      listed = lambda do |code|
        with_env(settings) { get admin_imports_path(draft: code) }
        page.css("table tbody tr a").map { |link| link["href"] }.join
      end
      expect(listed.call("side_waited_out")).to include(waited.supplier_product.id.to_s)
      expect(page.css("table tbody tr").size).to eq(1)
      expect(page.at_css("#draft-filter").text).to include("Scheduled draft: side product that waited 14 days, yours to decide")
      waits = [ first, second ].select { |prepared| listed.call("side_distance").include?(prepared.supplier_product.id.to_s) }
      expect(waits.size).to eq(1)
      expect(page.css("table tbody tr").size).to eq(1)
    end

    it "says so when there is none" do
      get admin_import_runs_path

      expect(page_text).to include("No scheduled run recorded.")
    end
  end

  describe "the panel of the shop import page" do
    it "shows the stage in force and the start date, or that it is off" do
      get admin_imports_path
      expect(page.at_css("#automation").text.squish).to include("Off IMPORT_AUTOMATION=off", "New listings: none, the start date is not set (IMPORT_AUTOMATION_SINCE)",
                                                               "No scheduled run recorded yet.")

      with_env("IMPORT_AUTOMATION" => "dry_run", "IMPORT_AUTOMATION_SINCE" => "2026-12-01", "IMPORT_AUTOMATION_LIMIT" => "5") { get admin_imports_path }
      expect(page.at_css("#automation").text.squish).to include("Prepares and makes dry runs IMPORT_AUTOMATION=dry_run",
                                                               "those the feed first saw on or after 2026-12-01", "At most 5 products and 5 dry runs a run")

      with_env("IMPORT_AUTOMATION" => "drafts", "IMPORT_AUTOMATION_DRAFTS_PER_RUN" => "1", "IMPORT_AUTOMATION_DRAFTS_PER_DAY" => "2") { get admin_imports_path }
      expect(page.at_css("#automation").text.squish).to include("Prepares, makes dry runs and creates drafts IMPORT_AUTOMATION=drafts",
                                                               "at most 1 a run and 2 a business day (0 attempted today), and completes nothing. It activates nothing.",
                                                               "IMPORT_AUTOMATION_SHOP does not name the configured shop: it creates and activates no draft.",
                                                               "the scheduled run's draft only on a dry run it made itself", "Stop the scheduled run's writes")
      expect(page.at_css("#automation").text).not_to include("It writes nothing to the shop.")

      with_env("IMPORT_AUTOMATION" => "publish") { get admin_imports_path }
      expect(page.at_css("#automation").text.squish).to include("Off IMPORT_AUTOMATION=off", "The setting says \"publish\", which is not a stage of this version: it counts as off.")
    end

    it "shows the last run" do
      run("done", started_at: now - 3.hours)
      run("time_box", started_at: now - 1.hour, counts: { "listings_new" => 2, "dry_runs_create" => 1, "dry_runs_blocked" => 1, "ai_requests" => 3 }, ai_stop: "ai_disabled")

      get admin_imports_path

      expect(page.at_css("#last-run").text.squish).to include("time box", "2 new, 0 again, 2 dry runs, 3 model calls", "model work stopped: ai disabled")
    end

    it "counts the ready products by what their latest dry run says, each number a list" do
      created = [ pushed(status: "planned", action: "create", steps: planned), pushed(status: "planned", action: "create", steps: planned, by: "owner@example.com") ]
      completed = pushed(status: "planned", action: "complete", steps: planned("sales_channels"))
      blocked = [ pushed(status: "blocked", action: "create"), pushed(status: "blocked", action: nil) ]
      nothing = pushed(status: "planned", action: "complete")
      # Not counted: a write after the dry run, a dry run of an activation, a product that is not ready.
      pushed(status: "done", action: "create", dry_run: false, by: "owner@example.com")
      pushed(status: "planned", action: "activate", steps: planned("activate"), by: "owner@example.com")
      pushed(status: "planned", action: "create", steps: planned).update!(state: "review")

      get admin_imports_path

      tiles = page.css("#dry-runs a").to_h { |tile| [ tile.css("div").first.text.strip, [ tile.css("div").last.text.strip.to_i, tile["href"] ] ] }
      expect(tiles).to eq(
        "Would create" => [ 2, admin_imports_path(state: "ready", shop: "would_create") ], "Would complete" => [ 1, admin_imports_path(state: "ready", shop: "would_complete") ],
        "Blocked" => [ 2, admin_imports_path(state: "ready", shop: "dry_run_blocked") ], "Nothing to send" => [ 1, admin_imports_path(state: "ready", shop: "nothing_to_send") ]
      )
      { "would_create" => created, "would_complete" => [ completed ], "dry_run_blocked" => blocked, "nothing_to_send" => [ nothing ] }.each do |filter, expected|
        get admin_imports_path(state: "ready", shop: filter)

        expect(rows.map { |row| row[/supplier:\d+/] }).to match_array(expected.map(&:import_key)), filter
        expect(page.at_css("select[name='shop'] option[selected]")["value"]).to eq(filter)
      end
      expect(a_request(:any, //)).not_to have_been_made
    end
  end
  # #30: what the scheduled run would write of the stock, its numbers per
  # run, and the products behind each number.
  describe "the stock" do
    def kept(sku, **listing)
      prepared = stocked_product(skus: [ sku ], origin: "created", managed: true, listing: listing)
      started_with(prepared.shop_variants.sole)
      shop_stated(prepared.shop_variants.sole, 2)
      prepared
    end

    it "shows what would be lowered and what waits, links to those products, and names a product in doubt" do
      lowered = kept("a-1", availability: "out_of_stock")
      doubtful = kept("a-2", availability: "out_of_stock")
      preview = doubtful.shop_pushes.create!(dry_run: true, status: "planned", action: "maintain", started_by: Imports::Automation::BY, finished_at: now)
      attempt_run = run("blocked", keeps_stock: true, stock_stop: "write_failed",
                                   counts: ImportRun::COUNTS.index_with(0).merge("stock_written" => 2, "stock_failed" => 1, "stock_waiting" => 3))
      ScheduledMaintenance.create!(prepared_product: doubtful, import_run: attempt_run, preview: preview, shop_domain: ShopifyHelpers::SHOP, lowers: true,
                                   started_at: now - 10.minutes, status: "failed", finished_at: now - 10.minutes)
      shop_stated(doubtful.shop_variants.sole, 1)

      with_env("IMPORT_AUTOMATION" => "dry_run", "IMPORT_AUTOMATION_STOCK" => "true") { get admin_import_runs_path }

      section = page.at_css("#scheduled-stock").text.squish
      expect(section).to include("What the scheduled run would write of the stock now", "IMPORT_AUTOMATION_SHOP does not name the configured shop: no stock is written.",
                                 "Would be lowered 1", "Waits: the stock may be wrong 1", "1 attempted today")
      expect(page.at_css("#stock-doubts").text.squish).to include("The stock in the shop may be wrong", doubtful.id.to_s)
      expect(rows.first).to include("2 written", "1 failed", "3 wait", "write failed")
      expect(page.css("#scheduled-stock a").map { |anchor| anchor["href"] }).to include(admin_imports_path(stock: "lowers"), admin_imports_path(stock: "stock_in_doubt"))

      get admin_imports_path(stock: "lowers")
      expect(page.at_css("#stock-filter").text).to include("would be lowered")
      expect(page.css("table tbody tr").map { |row| row.text.squish }.join).to include(lowered.title.to_s)
      get admin_imports_path(stock: "stock_in_doubt")
      expect(page.css("table tbody tr").size).to eq(1)
      get admin_imports_path(stock: "anything")
      expect(page.at_css("#stock-filter")).to be_nil
    end

    # #168.
    it "says how many would be set to \"Released in China\", what was given up, and what a run did of it" do
      ready = -> { with_env("IMPORT_AUTOMATION" => "dry_run", "IMPORT_AUTOMATION_STOCK" => "true") { get admin_import_runs_path } }
      due, unread, given_up, paused = %w[b-1 b-2 b-3 b-4].map { |sku| kept(sku, availability: "in_stock") }
      [ due, given_up, paused ].each { |prepared| prepared.shop_product.record_place!(WarehousePlaceHelpers::IN_PRODUCTION, released: nil) }
      paused.update_columns(hold: "paused")
      given_up.shop_product.update!(warehouse_location_tried_at: now, warehouse_location_tries: ShopProduct::PLACE_TRIES)
      run("done", keeps_stock: true, counts: ImportRun::COUNTS.index_with(0).merge("places_written" => 4, "places_failed" => 1))

      ready.call
      expect(page.at_css("#scheduled-places").text.squish).to include("does not know the shop's warehouse locations")

      store_place_entries
      ready.call

      section = page.at_css("#scheduled-places").text.squish
      expect(section).to include("1 would be set to \"Released in China\" now", "what the shop says of 1 more product in stock", "tried 3 times", given_up.id.to_s)
      expect(page.at_css("#places-waiting").text.squish).to eq("Waits: paused 1")
      expect(section).not_to include("does not know the shop's warehouse locations")
      expect(page.at_css("[data-places]").text.squish).to include("\"Released in China\"", "4 set", "1 failed")
      expect(unread.shop_product.warehouse_location_read_at).to be_nil
    end

    # #30, part 2.
    it "shows what would be written of the prices, why it is not, and a product in doubt, and what a run did of them" do
      due = kept("c-1")
      doubtful = kept("c-2")
      [ due, doubtful ].each { |prepared| prepared.update_columns(state: "ready", eligibility: "eligible") }
      push = ->(dry_run, **attributes) { doubtful.shop_pushes.create!(dry_run: dry_run, action: "maintain", started_by: Imports::Automation::BY, finished_at: now, **attributes) }
      attempt_run = run("blocked", keeps_stock: true, keeps_prices: true, price_stop: "write_differs", counts: ImportRun::COUNTS.index_with(0).merge("prices_written" => 5, "prices_incomplete" => 1))
      ScheduledMaintenance.create!(prepared_product: doubtful, import_run: attempt_run, preview: push.call(true, status: "planned"), shop_domain: ShopifyHelpers::SHOP, lowers: false, prices_only: true,
                                   shop_push: push.call(false, status: "incomplete", problems: [ { "code" => "differs_after_write", "detail" => "x", "blocks" => false } ]),
                                   started_at: now - 10.minutes, status: "incomplete", finished_at: now - 10.minutes)
      released = { "IMPORT_AUTOMATION" => "dry_run", "IMPORT_AUTOMATION_STOCK" => "true", "IMPORT_AUTOMATION_PRICES" => "true", "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP }
      section = ->(**settings) { with_env(released.merge(settings.transform_keys(&:to_s))) { get admin_import_runs_path } && page.at_css("#scheduled-prices").text.squish }

      expect(section.call).to include("To be compared with the shop 1", "Waits: the price in the shop may be wrong 1", "1 attempted today", "Its price writes are released for your shop.")
      expect(page.at_css("#price-doubts").text.squish).to include("A price in the shop may be wrong", doubtful.id.to_s)
      expect(page.at_css("[data-prices]").text.squish).to include("Prices:", "5 written", "1 incomplete")
      expect(rows.first).to include("write differs")
      expect(section.call(IMPORT_AUTOMATION_PRICES: "false")).to include("its switch is off. The numbers show what it would start with.")
      expect(section.call(IMPORT_AUTOMATION_STOCK: "false")).to include("The prices are switched on, but the stock is not: no price is written.")
      expect(section.call(IMPORT_AUTOMATION_SHOP: "other.myshopify.com")).to include("No price is written: no shop is released")
      AutomationStop.stop!(by: "owner@example.com")
      expect(section.call).to include("No price is written: an administrator stopped the run's writes.")
    end

    it "is not shown while the stage and the switch are off" do
      get admin_import_runs_path

      expect(page.at_css("#scheduled-stock")).to be_nil
      expect(page.at_css("#scheduled-prices")).to be_nil
    end
  end

  # #29: what stage 3 would activate now, the runs' activations, and the
  # product's line.
  describe "the activations" do
    def run_draft(sku, created:, available: 2, **listing)
      prepared = stocked_product(skus: [ sku ], origin: "created", managed: true, listing: { availability: "in_stock" }.merge(listing), now: created)
      prepared.update_columns(state: "ready", eligibility: "eligible", title: "Draft #{sku}")
      prepared.shop_product.update_columns(linked_by: Imports::Automation::BY, created_at: created)
      started_with(prepared.shop_variants.sole)
      shop_stated(prepared.shop_variants.sole, available)
      prepared.shop_pushes.create!(dry_run: false, status: "done", action: "create", started_by: Imports::Automation::BY, product_status: "DRAFT",
                                   shopify_product_id: prepared.shop_product.shopify_product_id, finished_at: created, created_at: created)
      prepared.reload
    end

    before { allow_any_instance_of(Imports::Pipeline).to receive(:due_step).and_return(nil) }

    it "says what stage 3 would activate now, the first it takes, what waits, and the drafts due with their hour; each count a link" do
      taken = run_draft("a-1", created: now - 50.hours)
      young = run_draft("a-2", created: now - 10.hours)
      paused = run_draft("a-3", created: now - 60.hours)
      paused.update_columns(hold: "paused")

      get admin_import_runs_path
      expect(page.at_css("#stage-three")).to be_nil
      with_env("IMPORT_AUTOMATION" => "dry_run") { get admin_import_runs_path }
      expect(page.at_css("#stage-three")).to be_nil

      with_env("IMPORT_AUTOMATION" => "drafts") { get admin_import_runs_path }
      section = page.at_css("#stage-three")
      expect(section.text.squish).to include("What the scheduled run would activate now", "once they are 48 hours old", "at most 3 a run and 10 a business day (0 attempted today)",
                                             "The stage now is drafts: no draft is activated", "Would be activated 1", "Waits: on hold 1", "Waits: waits its hours as a draft 1")
      expect(page.at_css("#activation-first").text.squish).to include(taken.id.to_s)
      expect(page.at_css("#activation-due").text.squish).to include("Prepared product #{young.id}: due from")
      expect(section.css("a").map { |link| link["href"] }).to include(admin_imports_path(activation: "would_activate"), admin_imports_path(activation: "on_hold"))

      with_env("IMPORT_AUTOMATION" => "activate") { get admin_import_runs_path }
      expect(page.at_css("#stage-three").text.squish).to include("IMPORT_AUTOMATION_SHOP does not name the configured shop: no draft is activated.")

      get admin_imports_path(activation: "would_activate")
      expect(page.at_css("#activation-filter").text).to include("Scheduled activation: would be activated")
      expect(page.css("table tbody tr").map { |row| row.text.squish }.join).to include("Draft a-1")
      expect(page.css("table tbody tr").size).to eq(1)
      get admin_imports_path(activation: "anything")
      expect(page.at_css("#activation-filter")).to be_nil
    end

    it "shows what each run of the stage activate activated, and why its activations ended, and the panel says it in words" do
      run("blocked", stage: "activate", activate_stop: "write_failed",
                     counts: ImportRun::COUNTS.index_with(0).merge("activations_done" => 2, "activations_failed" => 1, "activations_left" => 1, "activations_waiting" => 4))
      run("done", started_at: now - 2.hours, stage: "drafts")

      get admin_import_runs_path
      expect(rows[0]).to include("2 activated · 0 incomplete · 1 failed · 0 blocked", "0 nothing · 1 left · 4 wait", "write failed")
      expect(rows[1]).not_to include("activated")

      with_env("IMPORT_AUTOMATION" => "activate") { get admin_imports_path }
      panel = page.at_css("#automation").text.squish
      expect(panel).to include("Prepares, makes dry runs, creates drafts and activates them", "It activates the drafts it created itself once they are 48 hours old",
                               "a draft is kept back by pausing its product")
      expect(page.at_css("#last-run-activations").text.squish).to include("Activations: 2 activated, 1 not, the activations ended: write failed.")
      expect(page.at_css("#automation-stop").text.squish).to include("Stops the scheduled run's drafts, its activations and its stock and price writes")
      with_env("IMPORT_AUTOMATION" => "drafts") { get admin_imports_path }
      expect(page.at_css("#automation").text.squish).to include("It activates nothing.")
    end

    it "says on the product's page from when the scheduled run activates its draft, why it waits, or what its attempt came to" do
      young = run_draft("p-1", created: now - 10.hours)
      get admin_product_preparation_path(young.supplier_product)
      expect(page.at_css("#scheduled-activation").text.squish).to include("activates this draft from", "To keep it as a draft, pause the product.")

      paused = run_draft("p-2", created: now - 60.hours)
      paused.update_columns(hold: "paused")
      get admin_product_preparation_path(paused.supplier_product)
      expect(page.at_css("#scheduled-activation").text.squish).to include("This draft is not activated by itself now. The product is on hold. Press \"Release\".")

      persons = run_draft("p-3", created: now - 60.hours)
      persons.shop_product.update_columns(linked_by: "owner@example.com")
      get admin_product_preparation_path(persons.supplier_product)
      expect(page.at_css("#scheduled-activation")).to be_nil

      tried = run_draft("p-4", created: now - 60.hours)
      attempt_run = run("blocked", stage: "activate")
      preview = tried.shop_pushes.create!(dry_run: true, status: "planned", action: "activate", started_by: Imports::Automation::BY, finished_at: now - 1.hour)
      ScheduledActivation.create!(prepared_product: tried, import_run: attempt_run, preview: preview, shop_domain: ShopifyHelpers::SHOP, started_at: now - 1.hour,
                                  status: "failed", finished_at: now - 1.hour)
      get admin_product_preparation_path(tried.supplier_product)
      expect(page.at_css("#scheduled-activation").text.squish).to include("tried to activate it", "failed", "Activate the product yourself.")
    end
  end
end
