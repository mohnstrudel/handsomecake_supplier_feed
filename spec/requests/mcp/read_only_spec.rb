require "rails_helper"

# Reading through MCP must leave the feed exactly as it was: no product,
# synchronisation or checkpoint data changes, no job is enqueued, no supplier
# is contacted. The only thing written is the "last used" time of the access.
RSpec.describe "MCP endpoint: reading changes nothing", type: :request do
  let(:token) { issue_access_token }
  let(:feed_tables) do
    %w[
      suppliers products product_variants product_images product_variant_images product_changes product_snapshots
      sync_runs http_throttles admin_users admin_sessions oauth_applications oauth_access_grants
    ]
  end

  before { https! }

  # A digest of every row of every feed table, including timestamps.
  def fingerprint
    feed_tables.index_with do |table|
      ActiveRecord::Base.connection.select_value("SELECT md5(coalesce(string_agg(t::text, '|' ORDER BY t.id), '')) FROM #{table} t")
    end
  end

  def seed_feed
    supplier = create(:fnc_supplier, last_successful_sync_at: 1.hour.ago, last_sync_checkpoint: { "newest_identity" => "21636", "completed_at" => 1.hour.ago.utc.iso8601 })
    create(:sync_run, supplier: supplier)
    product = create(:product, :published, supplier: supplier, refetch_requested_at: nil)
    create(:product_variant, product: product)
    create(:product_image, product: product)
    create(:product_change, product: product, change_type: "created", detected_at: product.content_changed_at)
    create(:product, supplier: supplier)
    create(:product, :failed, supplier: supplier)
    [ supplier, product ]
  end

  it "leaves products, runs, checkpoints and every other feed table untouched" do
    supplier, product = seed_feed
    token
    before = fingerprint

    mcp_request("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "spec", version: "1" } }, token: token)
    mcp_request("tools/list", token: token)
    listing = tool_data("list_product_changes", {}, token: token)
    tool_data("list_product_changes", { cursor: listing["next_cursor"], supplier: "fnc", limit: 1 }, token: token)
    tool_data("list_product_changes", { since: 1.year.ago.utc.iso8601 }, token: token)
    tool_data("get_product", { id: product.id }, token: token)
    call_tool("get_product", { id: 0 }, token: token)
    call_tool("get_product", { id: 999_999 }, token: token)
    tool_data("get_sync_status", {}, token: token)
    tool_data("get_sync_status", { supplier: "fnc" }, token: token)

    expect(fingerprint).to eq(before)
    expect(supplier.reload.checkpoint.data).to include("newest_identity" => "21636")
  end

  it "enqueues no job and starts no synchronisation" do
    _, product = seed_feed

    expect do
      tool_data("list_product_changes", {}, token: token)
      tool_data("get_product", { id: product.id }, token: token)
      tool_data("get_sync_status", {}, token: token)
    end.not_to change(SyncRun, :count)

    expect(enqueued_jobs).to be_empty
    expect(performed_jobs).to be_empty
  end

  it "contacts no supplier and no other host" do
    _, product = seed_feed

    tool_data("list_product_changes", {}, token: token)
    tool_data("get_product", { id: product.id }, token: token)
    tool_data("get_sync_status", {}, token: token)

    expect(a_request(:any, /.*/)).not_to have_been_made
    expect(NetworkStubs.sleeps).to be_empty
  end

  it "writes nothing but the time the access was last used" do
    seed_feed
    token
    record = Doorkeeper::AccessToken.last
    before = record.attributes.except("last_used_at")

    tool_data("get_sync_status", {}, token: token)

    expect(record.reload.attributes.except("last_used_at")).to eq(before)
    expect(record.last_used_at).to be_within(5.seconds).of(Time.current)
    expect(Doorkeeper::AccessToken.count).to eq(1)
  end

  it "has no tool, and accepts no argument, that could trigger work" do
    seed_feed

    %w[sync_supplier refetch_product import_product delete_product].each do |name|
      reply = mcp_request("tools/call", { name: name, arguments: {} }, token: token)
      expect(reply).to include("error"), "#{name} did not fail"
    end
    result = call_tool("get_product", { id: 1, refetch: true }, token: token)
    expect(result["isError"]).to be(true)
    expect(enqueued_jobs).to be_empty
  end
end
