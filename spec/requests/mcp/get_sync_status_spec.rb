require "rails_helper"

RSpec.describe "MCP tool get_sync_status", type: :request do
  let(:token) { issue_access_token }
  let(:tool) { FeedMcp::Tools::GetSyncStatus }

  before { https! }

  def status(**arguments) = tool_data("get_sync_status", arguments, token: token)

  it "reports freshness, the latest run and product counts per supplier" do
    fnc = create(:fnc_supplier, last_successful_sync_at: Time.utc(2026, 12, 3, 18, 47, 22),
                                last_sync_checkpoint: { "newest_identity" => "21636", "completed_at" => "2026-12-03T18:47:22Z" })
    create(:sync_run, supplier: fnc, started_at: 3.hours.ago, status: "failed")
    latest = create(:sync_run, supplier: fnc, started_at: 1.hour.ago, finished_at: 50.minutes.ago, status: "partial",
                               pages_scanned: 2, products_discovered: 4, products_created: 3, products_failed: 1, products_deferred: 7, errors_count: 1,
                               error_summary: [ { "scope" => "product", "message" => "boom" } ])
    create(:sync_run, supplier: fnc, started_at: 5.minutes.ago, status: "skipped")

    create_list(:product, 2, :published, supplier: fnc, content_changed_at: Time.utc(2026, 12, 2, 9))
    create(:product, :published, supplier: fnc, needs_review: true, content_changed_at: Time.utc(2026, 12, 3, 18, 48, 24))
    create(:product, :published, supplier: fnc, delisted_at: 1.day.ago, content_changed_at: Time.utc(2026, 12, 1, 9))
    create_list(:product, 3, supplier: fnc)
    create(:product, :failed, supplier: fnc)

    data = status

    expect(data["suppliers"].size).to eq(1)
    expect(data["suppliers"].first).to include(
      "supplier" => "fnc", "name" => "Fanatic Anime Store", "active" => true,
      "last_successful_sync_at" => "2026-12-03T18:47:22Z", "last_content_change_at" => "2026-12-03T18:48:24Z",
      "products" => { "published" => 4, "pending" => 3, "failed" => 1, "needs_review" => 1, "delisted" => 1 }
    )
    expect(data["suppliers"].first["latest_run"]).to include(
      "id" => latest.id, "status" => "partial", "mode" => "incremental", "pages_scanned" => 2, "products_discovered" => 4,
      "products_created" => 3, "products_failed" => 1, "products_deferred" => 7, "errors_count" => 1, "catalog_scan_complete" => true
    )
    expect(Time.iso8601(data["generated_at"])).to be_within(5.seconds).of(Time.current)
  end

  it "keeps the synchronisation's internals to itself" do
    fnc = create(:fnc_supplier, last_sync_checkpoint: { "newest_identity" => "21636" })
    create(:sync_run, supplier: fnc, checkpoint_before: { "newest_identity" => "21000" }, error_summary: [ { "message" => "internal detail" } ])

    result = call_tool("get_sync_status", {}, token: token)

    expect(result["content"].first["text"]).not_to include("checkpoint", "newest_identity", "internal detail", "robots")
    expect(result["structuredContent"]["suppliers"].first["latest_run"].keys).not_to include("checkpoint_before", "checkpoint_after", "error_summary")
  end

  it "reports a supplier that was never synchronised" do
    create(:supplier, slug: "newcomer", name: "Newcomer", active: false)

    expect(status["suppliers"].first).to include(
      "supplier" => "newcomer", "active" => false, "last_successful_sync_at" => nil, "last_content_change_at" => nil, "latest_run" => nil,
      "products" => { "published" => 0, "pending" => 0, "failed" => 0, "needs_review" => 0, "delisted" => 0 }
    )
  end

  it "lists all suppliers by name, or the one that was asked for" do
    create(:supplier, slug: "zeta", name: "Zeta")
    create(:supplier, slug: "alpha", name: "Alpha")
    create(:product, :published, supplier: Supplier.find_by!(slug: "zeta"))

    expect(status["suppliers"].map { |entry| entry["supplier"] }).to eq(%w[alpha zeta])
    only = status(supplier: "zeta")["suppliers"]
    expect(only.map { |entry| entry["supplier"] }).to eq([ "zeta" ])
    expect(only.first["products"]["published"]).to eq(1)
  end

  it "explains an unknown supplier" do
    create(:fnc_supplier)

    result = call_tool("get_sync_status", { supplier: "nope" }, token: token)

    expect(result["isError"]).to be(true)
    expect(result["content"].first["text"]).to include("Unknown supplier").and include("fnc")
  end

  it "matches the announced output schema, with and without suppliers" do
    expect { tool.output_schema.validate_result(status) }.not_to raise_error
    create(:sync_run, supplier: create(:fnc_supplier))
    expect { tool.output_schema.validate_result(status) }.not_to raise_error
  end
end
