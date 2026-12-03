require "rails_helper"

RSpec.describe "Admin dashboard and synchronisation runs", type: :request do
  # The application runs jobs on the in-process :async adapter; in specs they are only recorded.
  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:t0) { Time.utc(2026, 11, 20, 12, 0, 0) }
  let(:now) { t0 + 6.hours }
  let!(:fnc) do
    create(
      :fnc_supplier,
      last_successful_sync_at: t0 - 1.day,
      last_sync_checkpoint: { "version" => 1, "completed_at" => "2026-11-19T12:04:00.000000Z", "newest_identity" => "21632", "boundary_identities" => %w[21632 21624] }
    )
  end
  let!(:retired) { create(:supplier, slug: "retired", name: "Retired Supplier", active: false) }

  around { |example| travel_to(now) { example.run } }

  before { sign_in_admin }

  def page = Nokogiri::HTML(response.body)
  def page_text = page.text.squish
  def notice_text = page.at_css("[role='status']")&.text&.strip
  def run_rows = page.css("table tbody tr").map { |row| row.css("td").map { |cell| cell.text.squish } }
  def listed_run_ids = page.css("table tbody tr td:first-child a").map { |link| link["href"][%r{/admin/sync_runs/(\d+)}, 1].to_i }
  def tiles = page.css("dl > a").to_h { |tile| [ tile.at_css("dt").text.strip, tile.at_css("dd").text.strip ] }

  def expect_no_supplier_request
    expect(a_request(:any, /.*/)).not_to have_been_made
  end

  # A realistic history: a clean run, a partial run with errors and changes, a failed run, a skipped run and a running one.
  def create_history
    product = create(:product, :published, supplier: fnc, external_id: "21577", original_title: "Alpha Messmer Statue",
                                           thumbnail_url: "https://cdn11.bigcommerce.com/s-x/images/stencil/100x100/products/21577/1/front.jpg?c=2",
                                           min_full_price: BigDecimal("609"), max_full_price: BigDecimal("689.5"),
                                           first_seen_at: t0 - 3.days, last_seen_at: t0, published_at: t0 - 3.days)
    checkpoint_before = { "version" => 1, "completed_at" => "2026-11-18T12:04:00.000000Z", "newest_identity" => "21615", "boundary_identities" => %w[21615 21577] }
    checkpoint_after = { "version" => 1, "completed_at" => "2026-11-19T12:04:00.000000Z", "newest_identity" => "21632", "boundary_identities" => %w[21632 21624] }

    succeeded = create(
      :sync_run,
      supplier: fnc, mode: "incremental", trigger: "scheduler", status: "succeeded", started_at: t0 - 1.day, finished_at: t0 - 1.day + 4.minutes,
      duration_ms: 240_000, catalog_scan_complete: true, pages_scanned: 2, products_discovered: 40, products_created: 3, products_updated: 1,
      products_unchanged: 36, requests_count: 61, checkpoint_before: checkpoint_before, checkpoint_after: checkpoint_after
    )
    partial = create(
      :sync_run,
      supplier: fnc, mode: "refresh", trigger: "admin", status: "partial", started_at: t0 - 12.hours, finished_at: t0 - 12.hours + 95.seconds,
      duration_ms: 95_500, catalog_scan_complete: false, products_discovered: 15, products_updated: 2, products_unchanged: 11, products_failed: 2,
      products_deferred: 4, requests_count: 33, errors_count: 2, options: { "detail_limit" => 15 },
      checkpoint_before: checkpoint_after, checkpoint_after: nil,
      error_summary: [
        { "scope" => "product", "message" => "HTTP 503 from supplier", "at" => "2026-11-20T00:00:40Z", "type" => "Http::StatusError", "status" => 503,
          "product_id" => product.id, "url" => product.source_url },
        { "scope" => "product", "message" => "The page is not a product page", "at" => "2026-11-20T00:01:10Z", "type" => "Suppliers::NotAProductPageError" }
      ]
    )
    failed = create(
      :sync_run,
      supplier: fnc, mode: "incremental", trigger: "cli", status: "failed", started_at: t0 - 2.hours, finished_at: t0 - 2.hours + 3.seconds, duration_ms: 3_200,
      catalog_scan_complete: false, requests_count: 4, errors_count: 1,
      error_summary: [ { "scope" => "catalog", "message" => "Catalog page lists no products", "at" => "2026-11-20T10:00:03Z", "type" => "Suppliers::EmptyCatalogError",
                         "url" => "https://www.fanaticanimestore.com/shop-all/?sort=newest" } ]
    )
    skipped = create(:sync_run, supplier: fnc, status: "skipped", trigger: "scheduler", started_at: t0 - 1.hour, finished_at: t0 - 1.hour, duration_ms: 12,
                                catalog_scan_complete: false)
    running = create(:sync_run, supplier: fnc, mode: "retry", trigger: "admin", status: "running", started_at: t0 + 5.hours, finished_at: nil, duration_ms: nil,
                                catalog_scan_complete: false, requests_count: 7)

    create(:product_change, product: product, sync_run: partial, detected_at: t0 - 12.hours)
    create(:product_change, product: product, sync_run: partial, change_type: "gallery_change", field_name: "images",
                            previous_value: { "count" => 5 }, new_value: { "count" => 6, "added" => [ "f" ], "removed" => [], "reordered" => true }, detected_at: t0 - 12.hours)
    create(:product_change, product: product, sync_run: succeeded, change_type: "created", field_name: nil, previous_value: nil,
                            new_value: { "variants" => 2, "images" => 5 }, detected_at: t0 - 1.day)

    { product: product, succeeded: succeeded, partial: partial, failed: failed, skipped: skipped, running: running }
  end

  describe "GET /admin (dashboard)" do
    it "renders an empty installation" do
      Supplier.destroy_all

      get "/admin"

      expect(response).to have_http_status(:ok)
      expect(page.at_css("h1").text).to eq("Dashboard")
      expect(tiles.values.uniq).to eq([ "0" ])
      expect(page_text).to include("No suppliers.", "No synchronisation has run yet.", "No products yet.", "Last successful synchronisation: never")
    end

    it "summarises the catalogue" do
      history = create_history
      create(:product_variant, product: history[:product], full_price: BigDecimal("609"))
      create(:product_image, product: history[:product])
      create(:product, supplier: fnc, first_seen_at: t0, last_seen_at: t0)
      create(:product, :failed, supplier: fnc, first_seen_at: t0 - 2.days, last_seen_at: t0, needs_review: true)
      create(:product, :published, supplier: fnc, original_title: "Bravo Naruto Figure", first_seen_at: t0 - 20.days, last_seen_at: t0, published_at: t0 - 20.days)

      get "/admin"

      expect(response).to have_http_status(:ok)
      expect(tiles).to eq(
        "Discovered products" => "4", "New today" => "1", "New in the last 7 days" => "3", "Requiring manual review" => "1",
        "Missing images" => "1", "Unknown full price" => "1", "Awaiting details" => "1", "Sync failures (7 days)" => "1"
      )
      expect(page_text).to include("2 with extracted details", "1 failed")
    end

    it "shows the suppliers with their checkpoint and offers a sync only for active ones" do
      create_history

      get "/admin"

      expect(page_text).to include("Fanatic Anime Store (fnc) active", "Retired Supplier (retired) inactive")
      suppliers = page.css("li").select { |item| item.at_css("dl") }.to_h do |item|
        [ item.at_css("span").text.squish, item.css("dt").map(&:text).zip(item.css("dd").map { |value| value.text.squish }).to_h ]
      end
      expect(suppliers["Fanatic Anime Store (fnc)"]).to eq(
        "Last successful sync" => "2026-11-19 12:00 UTC", "Checkpoint" => "newest 21632", "robots.txt policy" => "permission granted", "Request interval" => "10.0 s"
      )
      expect(suppliers["Retired Supplier (retired)"]).to include("Last successful sync" => "never", "Checkpoint" => "none – run an initial sync")
      sync_forms = page.css("form").map { |form| form["action"] }.grep(%r{\A/admin/sync_runs})
      expect(sync_forms).to contain_exactly(
        "/admin/sync_runs?mode=incremental&supplier=fnc", "/admin/sync_runs?mode=refresh&supplier=fnc", "/admin/sync_runs?mode=retry&supplier=fnc"
      )
    end

    it "shows the recent runs, the last failure and a running synchronisation" do
      history = create_history

      get "/admin"

      expect(listed_run_ids).to eq(history.values_at(:running, :skipped, :failed, :partial, :succeeded).map(&:id))
      expect(run_rows.first).to eq([ "2026-11-20 17:00 UTC", "fnc", "retry", "running", "0", "0", "0", "—" ])
      expect(run_rows.last).to eq([ "2026-11-19 12:00 UTC", "fnc", "incremental", "succeeded", "3", "1", "0", "4 min 0 s" ])
      expect(page_text).to include("synchronisation running")
      expect(page_text).to include("Last successful synchronisation: 2026-11-19 12:00 UTC")
      expect(page_text).to include("Last failure: fnc · failed 2026-11-20 10:00 UTC")
      expect(page.at_css("a[href='/admin/sync_runs/#{history[:failed].id}']")).to be_present
    end

    it "shows the latest published products" do
      history = create_history
      create(:product, supplier: fnc, original_title: "Delta Pending Import", first_seen_at: t0, last_seen_at: t0)

      get "/admin"

      expect(page_text).to include("Latest products", "Alpha Messmer Statue", "609.00 – 689.50 USD")
      expect(page_text).not_to include("Delta Pending Import")
      expect(page.at_css("a[href='/admin/products/#{history[:product].id}']")).to be_present
      expect(page_text).not_to include("No products yet.")
    end

    it "shows at most eight runs and eight products" do
      create_list(:sync_run, 10, supplier: fnc, started_at: t0, finished_at: t0 + 1.minute)
      create_list(:product, 10, :published, supplier: fnc, published_at: t0, first_seen_at: t0, last_seen_at: t0)

      get "/admin"

      expect(response).to have_http_status(:ok)
      expect(run_rows.size).to eq(8)
      expect(page.css("section ul li a[href^='/admin/products/']").size).to eq(8)
    end

    it "does not count old failures or skipped runs as recent sync failures" do
      create(:sync_run, supplier: fnc, status: "failed", started_at: t0 - 8.days, finished_at: t0 - 8.days)
      create(:sync_run, supplier: fnc, status: "skipped", started_at: t0, finished_at: t0)
      create(:sync_run, supplier: fnc, status: "blocked", started_at: t0, finished_at: t0)
      create(:sync_run, supplier: fnc, status: "interrupted", started_at: t0, finished_at: t0)

      get "/admin"

      expect(tiles["Sync failures (7 days)"]).to eq("2")
      expect(page_text).not_to include("synchronisation running")
    end
  end

  describe "GET /admin/sync_runs" do
    it "renders an empty history" do
      get "/admin/sync_runs"

      expect(response).to have_http_status(:ok)
      expect(page.at_css("h1").text).to eq("Synchronisation runs")
      expect(page_text).to include("No synchronisation runs recorded.", "0 results")
    end

    it "lists the runs newest first with their counters" do
      history = create_history

      get "/admin/sync_runs"

      expect(response).to have_http_status(:ok)
      expect(listed_run_ids).to eq(history.values_at(:running, :skipped, :failed, :partial, :succeeded).map(&:id))
      expect(run_rows).to eq(
        [
          [ "2026-11-20 17:00 UTC", "—", "—", "fnc", "retry admin", "running", "0", "0", "0", "0", "0", "0", "0", "7", "0" ],
          [ "2026-11-20 11:00 UTC", "2026-11-20 11:00 UTC", "0.0 s", "fnc", "incremental scheduler", "skipped", "0", "0", "0", "0", "0", "0", "0", "0", "0" ],
          [ "2026-11-20 10:00 UTC", "2026-11-20 10:00 UTC", "3.2 s", "fnc", "incremental cli", "failed", "0", "0", "0", "0", "0", "0", "0", "4", "1" ],
          [ "2026-11-20 00:00 UTC", "2026-11-20 00:01 UTC", "1 min 36 s", "fnc", "refresh admin", "partial", "0", "15", "0", "2", "11", "2", "4", "33", "2" ],
          [ "2026-11-19 12:00 UTC", "2026-11-19 12:04 UTC", "4 min 0 s", "fnc", "incremental scheduler", "succeeded", "2", "40", "3", "1", "36", "0", "0", "61", "0" ]
        ]
      )
      expect(page_text).to include("5 results")
    end

    it "offers a sync button for every active supplier only" do
      get "/admin/sync_runs"

      expect(page.css("form[method='post']").map { |form| form["action"] }.grep(%r{\A/admin/sync_runs})).to eq([ "/admin/sync_runs?mode=incremental&supplier=fnc" ])
      expect(page_text).to include("Sync fnc now")
      expect(page_text).not_to include("Sync retired now")
    end

    it "filters by status" do
      history = create_history

      { "failed" => [ :failed ], "partial" => [ :partial ], "running" => [ :running ], "skipped" => [ :skipped ], "succeeded" => [ :succeeded ], "blocked" => [] }.each do |status, keys|
        get "/admin/sync_runs", params: { status: status }

        expect(response).to have_http_status(:ok)
        expect(listed_run_ids).to eq(history.values_at(*keys).map(&:id)), "status=#{status} listed #{listed_run_ids}"
      end
    end

    it "filters by supplier" do
      history = create_history
      foreign = create(:sync_run, supplier: retired, started_at: t0 - 3.days, finished_at: t0 - 3.days + 1.minute)

      get "/admin/sync_runs", params: { supplier: "retired" }
      expect(listed_run_ids).to eq([ foreign.id ])

      get "/admin/sync_runs", params: { supplier: "fnc", status: "failed" }
      expect(listed_run_ids).to eq([ history[:failed].id ])

      get "/admin/sync_runs", params: { supplier: "unknown" }
      expect(response).to have_http_status(:ok)
      expect(listed_run_ids).to eq([])
    end

    it "ignores a status it does not know and unusual parameters" do
      create_history

      get "/admin/sync_runs", params: { status: "exploded", page: "abc" }
      expect(response).to have_http_status(:ok)
      expect(listed_run_ids.size).to eq(5)

      get "/admin/sync_runs?status[]=failed&supplier[]=fnc&status=%27%20OR%201%3D1%20--"
      expect(response).to have_http_status(:ok)
      expect(SyncRun.count).to eq(5)
    end

    it "shows 40 runs per page" do
      create_list(:sync_run, 41, supplier: fnc, started_at: t0, finished_at: t0 + 1.minute)

      get "/admin/sync_runs"
      expect(listed_run_ids.size).to eq(40)
      expect(page_text).to include("41 results · page 1 of 2")

      get "/admin/sync_runs", params: { page: 2 }
      expect(listed_run_ids.size).to eq(1)
      expect(page_text).to include("41 results · page 2 of 2")

      get "/admin/sync_runs", params: { page: 50 }
      expect(response).to have_http_status(:ok)
      expect(page_text).to include("page 2 of 2")
    end
  end

  describe "GET /admin/sync_runs/:id" do
    it "shows a partial run with its errors, checkpoints and product changes" do
      history = create_history
      run = history[:partial]

      get "/admin/sync_runs/#{run.id}"

      expect(response).to have_http_status(:ok)
      expect(page.at_css("h1").text.squish).to eq("Run ##{run.id} · Fanatic Anime Store")
      expect(page_text).to include("partial", "refresh · triggered by admin")
      expect(page_text).to include(
        "Started 2026-11-20 00:00 UTC", "Finished 2026-11-20 00:01 UTC", "Duration 1 min 36 s", "Catalog scan not completed", "Pages scanned 0",
        "Requests 33", "Discovered 15", "New (details extracted) 0", "Changed 2", "Unchanged 11", "Failed 2", "Deferred 4"
      )

      expect(page_text).to include("Errors (2)")
      expect(page_text).to include("product Http::StatusError HTTP 503 product ##{history[:product].id} 2026-11-20T00:00:40Z HTTP 503 from supplier #{history[:product].source_url}")
      expect(page_text).to include("product Suppliers::NotAProductPageError 2026-11-20T00:01:10Z The page is not a product page")
      expect(page.at_css("a[href='/admin/products/#{history[:product].id}']")).to be_present

      expect(page_text).to include("Checkpoint before", %("newest_identity": "21632"))
      expect(page_text).to include("Checkpoint after The checkpoint was not advanced by this run.")

      expect(page_text).to include("Product changes detected in this run (2)")
      expect(page_text).to include("gallery change Alpha Messmer Statue 5 → 6 image(s); +1 / −0, reordered")
      expect(page_text).to include("price change Alpha Messmer Statue")
      expect(page_text).to include(%(Options: {"detail_limit":15}))
    end

    it "shows a successful run without errors" do
      history = create_history
      run = history[:succeeded]

      get "/admin/sync_runs/#{run.id}"

      expect(response).to have_http_status(:ok)
      expect(page_text).to include("succeeded", "incremental · triggered by scheduler", "Catalog scan complete", "Pages scanned 2", "Errors (0) No errors.")
      expect(page_text).to include(%("newest_identity": "21615"), %("newest_identity": "21632"))
      expect(page_text).to include("Product changes detected in this run (1)", "created Alpha Messmer Statue First extraction (2 variant(s), 5 image(s))")
      expect(page_text).not_to include("Options:")
    end

    it "shows a failed, a skipped and a running run" do
      history = create_history

      get "/admin/sync_runs/#{history[:failed].id}"
      expect(response).to have_http_status(:ok)
      expect(page_text).to include("failed", "Errors (1)", "catalog Suppliers::EmptyCatalogError", "Catalog page lists no products", "https://www.fanaticanimestore.com/shop-all/?sort=newest")
      expect(page_text).to include("No checkpoint existed before this run.", "The checkpoint was not advanced by this run.", "No product changes recorded.")

      get "/admin/sync_runs/#{history[:skipped].id}"
      expect(response).to have_http_status(:ok)
      expect(page_text).to include("skipped", "Duration 0.0 s", "No errors.")

      get "/admin/sync_runs/#{history[:running].id}"
      expect(response).to have_http_status(:ok)
      expect(page_text).to include("running", "retry · triggered by admin", "Finished —", "Duration —")
    end

    it "escapes text recorded from the supplier" do
      run = create(
        :sync_run,
        supplier: fnc, status: "failed", started_at: t0, finished_at: t0, errors_count: 1,
        error_summary: [ { "scope" => "<b>scope</b>", "message" => "<script>alert('message')</script>", "type" => "<i>type</i>", "url" => "https://x.example/<script>alert('url')</script>", "at" => "<u>at</u>" } ],
        checkpoint_before: { "newest_identity" => "</pre><script>alert('checkpoint')</script>" }
      )
      product = create(:product, :published, supplier: fnc, original_title: "<script>alert('title')</script>")
      create(:product_change, product: product, sync_run: run, change_type: "source_url_change", field_name: "source_url",
                              previous_value: "<script>alert('old')</script>", new_value: "<script>alert('new')</script>", detected_at: t0)

      get "/admin/sync_runs/#{run.id}"

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to match(/<script>alert\(/)
      expect(response.body).not_to include("<b>scope</b>", "<i>type</i>", "<u>at</u>")
      expect(page_text).to include("<script>alert('message')</script>")
    end

    it "answers 404 for an unknown run" do
      get "/admin/sync_runs/#{(SyncRun.maximum(:id) || 0) + 1}"
      expect(response).to have_http_status(:not_found)

      get "/admin/sync_runs/latest"
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "POST /admin/sync_runs" do
    it "enqueues an incremental synchronisation of the supplier" do
      expect { post "/admin/sync_runs", params: { supplier: "fnc", mode: "incremental" } }
        .to have_enqueued_job(SupplierSyncJob).with(fnc.id, mode: "incremental").exactly(:once)

      expect(response).to redirect_to("/admin/sync_runs")
      expect(flash[:notice]).to eq("Incremental synchronisation of Fanatic Anime Store started. Reload to follow its progress.")
      expect(enqueued_jobs.size).to eq(1)
    end

    it "does not synchronise during the request" do
      expect { post "/admin/sync_runs", params: { supplier: "fnc", mode: "incremental" } }.not_to change(SyncRun, :count)

      expect_no_supplier_request
      expect(performed_jobs).to be_empty
      expect(Product.count).to eq(0)
    end

    it "shows the confirmation on the runs page" do
      post "/admin/sync_runs", params: { supplier: "fnc", mode: "refresh" }
      follow_redirect!

      expect(response).to have_http_status(:ok)
      expect(notice_text).to eq("Refresh synchronisation of Fanatic Anime Store started. Reload to follow its progress.")
    end

    %w[incremental refresh retry].each do |mode|
      it "accepts the #{mode} mode" do
        expect { post "/admin/sync_runs", params: { supplier: "fnc", mode: mode } }.to have_enqueued_job(SupplierSyncJob).with(fnc.id, mode: mode).exactly(:once)

        expect(flash[:notice]).to start_with("#{mode.capitalize} synchronisation of Fanatic Anime Store started.")
      end
    end

    it "defaults to the incremental mode" do
      expect { post "/admin/sync_runs", params: { supplier: "fnc" } }.to have_enqueued_job(SupplierSyncJob).with(fnc.id, mode: "incremental").exactly(:once)
    end

    [ "initial", "manual", "full", "INCREMENTAL", "refresh ", "", "retry; DROP TABLE sync_runs", "../../etc/passwd" ].each do |mode|
      it "ignores the unknown mode #{mode.inspect} and runs an incremental synchronisation" do
        expect { post "/admin/sync_runs", params: { supplier: "fnc", mode: mode } }.to have_enqueued_job(SupplierSyncJob).with(fnc.id, mode: "incremental").exactly(:once)

        expect(response).to redirect_to("/admin/sync_runs")
        expect(flash[:notice]).to start_with("Incremental synchronisation")
        expect(enqueued_jobs.size).to eq(1)
      end
    end

    it "ignores a mode that is not a string and options sent by the client" do
      expect { post "/admin/sync_runs", params: { supplier: "fnc", mode: [ "refresh" ], options: { force: true, pages: 500 } } }
        .to have_enqueued_job(SupplierSyncJob).with(fnc.id, mode: "incremental").exactly(:once)
    end

    it "answers 404 for an unknown supplier and enqueues nothing" do
      post "/admin/sync_runs", params: { supplier: "nope", mode: "incremental" }

      expect(response).to have_http_status(:not_found)
      expect(enqueued_jobs).to be_empty
    end

    it "answers 404 without a supplier and enqueues nothing" do
      post "/admin/sync_runs", params: { mode: "incremental" }
      expect(response).to have_http_status(:not_found)

      post "/admin/sync_runs", params: { supplier: "" }
      expect(response).to have_http_status(:not_found)

      expect(enqueued_jobs).to be_empty
    end

    it "refuses an inactive supplier and enqueues nothing" do
      post "/admin/sync_runs", params: { supplier: "retired", mode: "incremental" }

      expect(response).to have_http_status(:not_found)
      expect(enqueued_jobs).to be_empty
      expect(SyncRun.count).to eq(0)
    end

    it "does not look the supplier up by id" do
      post "/admin/sync_runs", params: { supplier: fnc.id.to_s }

      expect(response).to have_http_status(:not_found)
      expect(enqueued_jobs).to be_empty
    end

    it "enqueues one job per request" do
      3.times { post "/admin/sync_runs", params: { supplier: "fnc", mode: "retry" } }

      expect(SupplierSyncJob).to have_been_enqueued.exactly(3).times.with(fnc.id, mode: "retry")
    end
  end

  describe "routes that do not exist" do
    it "offers no way to edit or delete a run" do
      run = create(:sync_run, supplier: fnc, started_at: t0)

      delete "/admin/sync_runs/#{run.id}"
      expect(response).to have_http_status(:not_found)
      patch "/admin/sync_runs/#{run.id}", params: { status: "succeeded" }
      expect(response).to have_http_status(:not_found)
      get "/admin/sync_runs/new"
      expect(response).to have_http_status(:not_found)

      expect(SyncRun.count).to eq(1)
    end
  end
end
