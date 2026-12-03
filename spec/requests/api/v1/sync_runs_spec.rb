require "rails_helper"

RSpec.describe "API v1 sync runs", type: :request do
  let(:fnc) { create(:fnc_supplier) }
  let(:other_supplier) { create(:supplier, slug: "other", name: "Other Supplier") }
  let(:t0) { Time.utc(2026, 11, 20, 12, 0, 0) }

  def run_at(started_at, supplier: fnc, **attributes)
    create(:sync_run, supplier: supplier, started_at: started_at, finished_at: started_at + 5.minutes, **attributes)
  end

  def ids = json["data"].map { |item| item["id"] }

  def expect_api_error(status, code, parameter: nil)
    expect(response).to have_http_status(status)
    expect(response.media_type).to eq("application/json")
    expect(json["error"]["code"]).to eq(code)
    expect(json["error"]["details"]).to eq("parameter" => parameter) if parameter
    expect(json).not_to have_key("data")
  end

  def walk(path, params = {})
    pages = []
    cursor = nil
    loop do
      api_get path, params: cursor ? params.merge(cursor: cursor) : params
      expect(response).to have_http_status(:ok)
      pages << json
      break unless json["meta"]["has_more"]

      cursor = json["meta"]["next_cursor"]
      raise "pagination does not terminate" if pages.size > 50
    end
    pages
  end

  describe "GET /api/v1/sync_runs" do
    it "returns an empty page when nothing has run" do
      api_get "/api/v1/sync_runs"

      expect(response).to have_http_status(:ok)
      expect(json).to eq("data" => [], "meta" => { "next_cursor" => nil, "has_more" => false, "limit" => 25, "count" => 0, "order" => "started_at desc, id desc" })
    end

    it "lists runs ordered by started_at desc, then id desc" do
      oldest = run_at(t0 - 2.days)
      tie_a = run_at(t0)
      tie_b = run_at(t0, supplier: other_supplier)
      newest = run_at(t0 + 1.hour, status: "skipped")

      api_get "/api/v1/sync_runs"

      expect(response).to have_http_status(:ok)
      expect(ids).to eq([ newest.id, tie_b.id, tie_a.id, oldest.id ])
      expect(json["meta"]).to eq("next_cursor" => nil, "has_more" => false, "limit" => 25, "count" => 4, "order" => "started_at desc, id desc")
    end

    it "serialises a failed run with its counters, checkpoints and errors" do
      checkpoint = { "version" => 1, "completed_at" => "2026-11-19T12:00:00.000000Z", "newest_identity" => "21615" }
      errors = [
        { "scope" => "product", "message" => "HTTP 500 from supplier", "at" => "2026-11-20T12:01:00Z", "type" => "Http::StatusError", "status" => 500,
          "product_id" => 12, "url" => "https://www.fanaticanimestore.com/pre-order-singularity-studio-messmer-with-led/" }
      ]
      run = create(
        :sync_run,
        supplier: fnc, mode: "refresh", trigger: "admin", status: "partial", started_at: t0, finished_at: t0 + 90.seconds, duration_ms: 90_000,
        catalog_scan_complete: false, pages_scanned: 2, products_discovered: 40, products_created: 3, products_updated: 4, products_unchanged: 30,
        products_failed: 1, products_deferred: 2, requests_count: 57, errors_count: 1,
        checkpoint_before: checkpoint, checkpoint_after: nil, error_summary: errors
      )

      api_get "/api/v1/sync_runs"

      expect(json["data"]).to eq(
        [
          {
            "id" => run.id, "supplier" => "fnc", "mode" => "refresh", "trigger" => "admin", "status" => "partial",
            "started_at" => "2026-11-20T12:00:00Z", "finished_at" => "2026-11-20T12:01:30Z", "duration_ms" => 90_000,
            "catalog_scan_complete" => false, "pages_scanned" => 2, "products_discovered" => 40, "products_created" => 3,
            "products_updated" => 4, "products_unchanged" => 30, "products_failed" => 1, "products_deferred" => 2,
            "requests_count" => 57, "errors_count" => 1, "checkpoint_before" => checkpoint, "checkpoint_after" => nil,
            "error_summary" => errors
          }
        ]
      )
    end

    it "serialises a run that is still in progress" do
      create(:sync_run, supplier: fnc, status: "running", started_at: t0, finished_at: nil, duration_ms: nil, catalog_scan_complete: false)

      api_get "/api/v1/sync_runs"

      expect(json["data"].first).to include("status" => "running", "finished_at" => nil, "duration_ms" => nil, "error_summary" => [])
    end

    describe "supplier filter" do
      let!(:fnc_run) { run_at(t0) }
      let!(:other_run) { run_at(t0 + 1.hour, supplier: other_supplier) }

      it "returns only the runs of that supplier" do
        api_get "/api/v1/sync_runs", params: { supplier: "fnc" }
        expect(ids).to eq([ fnc_run.id ])

        api_get "/api/v1/sync_runs", params: { supplier: "OTHER" }
        expect(ids).to eq([ other_run.id ])
      end

      it "rejects an unknown supplier with 400 invalid_parameter" do
        api_get "/api/v1/sync_runs", params: { supplier: "nope" }

        expect_api_error(:bad_request, "invalid_parameter", parameter: "supplier")
      end
    end

    describe "status filter" do
      let!(:succeeded) { run_at(t0) }
      let!(:failed) { run_at(t0 + 1.hour, status: "failed") }
      let!(:blocked) { run_at(t0 + 2.hours, status: "blocked") }
      let!(:skipped) { run_at(t0 + 3.hours, status: "skipped") }

      it "filters by one status" do
        api_get "/api/v1/sync_runs", params: { status: "failed" }

        expect(ids).to eq([ failed.id ])
      end

      it "accepts a comma-separated list, ignoring case and spaces" do
        api_get "/api/v1/sync_runs", params: { status: "FAILED, blocked,partial" }

        expect(ids).to eq([ blocked.id, failed.id ])
      end

      it "combines with the supplier filter" do
        foreign = run_at(t0 + 4.hours, supplier: other_supplier, status: "failed")

        api_get "/api/v1/sync_runs", params: { status: "failed", supplier: "other" }
        expect(ids).to eq([ foreign.id ])

        api_get "/api/v1/sync_runs", params: { status: "failed", supplier: "fnc" }
        expect(ids).to eq([ failed.id ])
      end

      it "rejects an unknown status with 400 invalid_parameter" do
        api_get "/api/v1/sync_runs", params: { status: "failed,exploded" }

        expect_api_error(:bad_request, "invalid_parameter", parameter: "status")
      end
    end

    describe "pagination" do
      let!(:runs) do
        [ run_at(t0 - 2.days), run_at(t0), run_at(t0), run_at(t0, supplier: other_supplier), run_at(t0 + 1.day) ]
      end
      let(:expected_ids) { runs.sort_by { |run| [ run.started_at, run.id ] }.reverse.map(&:id) }

      it "honours limit and reports has_more" do
        api_get "/api/v1/sync_runs", params: { limit: 2 }

        expect(ids).to eq(expected_ids.first(2))
        expect(json["meta"]).to include("limit" => 2, "count" => 2, "has_more" => true)
        expect(json["meta"]["next_cursor"]).to be_present
      end

      it "caps limit at the maximum page size" do
        api_get "/api/v1/sync_runs", params: { limit: 5000 }

        expect(json["meta"]).to include("limit" => 100, "count" => 5, "has_more" => false)
      end

      it "returns every run exactly once when the pages are walked, ties included" do
        (1..5).each do |limit|
          walked = walk("/api/v1/sync_runs", limit: limit).flat_map { |page| page["data"].map { |item| item["id"] } }

          expect(walked).to eq(expected_ids), "limit #{limit} returned #{walked}"
        end
      end

      it "keeps the filters while paging" do
        walked = walk("/api/v1/sync_runs", limit: 1, supplier: "fnc").flat_map { |page| page["data"].map { |item| item["id"] } }

        expect(walked).to eq(expected_ids - [ runs[3].id ])
      end

      it "rejects an invalid limit with 400 invalid_parameter" do
        %w[0 -3 lots].each do |value|
          api_get "/api/v1/sync_runs", params: { limit: value }

          expect_api_error(:bad_request, "invalid_parameter", parameter: "limit")
        end
      end

      it "rejects a malformed cursor with 400 invalid_cursor" do
        api_get "/api/v1/sync_runs", params: { cursor: "garbage" }

        expect_api_error(:bad_request, "invalid_cursor", parameter: "cursor")
      end

      it "rejects the cursor of a product listing" do
        create_list(:product, 2, :published, supplier: fnc, published_at: t0, content_changed_at: t0)
        api_get "/api/v1/products", params: { limit: 1 }
        product_cursor = json["meta"]["next_cursor"]
        expect(product_cursor).to be_present

        api_get "/api/v1/sync_runs", params: { cursor: product_cursor }

        expect_api_error(:bad_request, "invalid_cursor", parameter: "cursor")
      end
    end
  end

  describe "GET /api/v1/sync_runs/latest" do
    it "answers 404 not_found when nothing has run" do
      api_get "/api/v1/sync_runs/latest"

      expect_api_error(:not_found, "not_found")
    end

    it "returns the most recently started run" do
      run_at(t0 - 1.day)
      latest = run_at(t0, status: "partial")
      run_at(t0 - 1.hour)

      api_get "/api/v1/sync_runs/latest"

      expect(response).to have_http_status(:ok)
      expect(json.keys).to eq([ "data" ])
      expect(json["data"]).to include("id" => latest.id, "status" => "partial", "supplier" => "fnc", "started_at" => "2026-11-20T12:00:00Z")
    end

    it "prefers the higher id among runs started at the same moment" do
      run_at(t0)
      second = run_at(t0)

      api_get "/api/v1/sync_runs/latest"

      expect(json["data"]["id"]).to eq(second.id)
    end

    it "ignores skipped runs" do
      real = run_at(t0, status: "failed")
      run_at(t0 + 1.hour, status: "skipped")
      run_at(t0 + 2.hours, status: "skipped")

      api_get "/api/v1/sync_runs/latest"

      expect(json["data"]).to include("id" => real.id, "status" => "failed")
    end

    it "answers 404 when only skipped runs exist" do
      run_at(t0, status: "skipped")

      api_get "/api/v1/sync_runs/latest"

      expect_api_error(:not_found, "not_found")
    end

    it "returns a run that is still in progress" do
      run_at(t0)
      running = create(:sync_run, supplier: fnc, status: "running", started_at: t0 + 1.hour, finished_at: nil, duration_ms: nil)

      api_get "/api/v1/sync_runs/latest"

      expect(json["data"]).to include("id" => running.id, "status" => "running", "finished_at" => nil)
    end

    it "filters by supplier" do
      mine = run_at(t0)
      theirs = run_at(t0 + 1.hour, supplier: other_supplier)

      api_get "/api/v1/sync_runs/latest", params: { supplier: "fnc" }
      expect(json["data"]["id"]).to eq(mine.id)

      api_get "/api/v1/sync_runs/latest", params: { supplier: "other" }
      expect(json["data"]["id"]).to eq(theirs.id)
    end

    it "answers 404 for a supplier without runs and 400 for an unknown supplier" do
      run_at(t0)
      create(:supplier, slug: "idle")

      api_get "/api/v1/sync_runs/latest", params: { supplier: "idle" }
      expect_api_error(:not_found, "not_found")

      api_get "/api/v1/sync_runs/latest", params: { supplier: "nope" }
      expect_api_error(:bad_request, "invalid_parameter", parameter: "supplier")
    end
  end
end
