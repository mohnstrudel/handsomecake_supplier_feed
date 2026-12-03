require "rails_helper"

# The detail phase of a synchronisation run: which products are fetched, how
# failures are contained and how a run is recorded.
RSpec.describe Synchronization::Runner do
  let!(:supplier) { create(:fnc_supplier) }
  let(:fixtures) { %w[ruri naruto_in_stock yagami messmer] }

  before do
    stub_fnc_robots
    stub_fnc_catalog_pages([ fixtures ])
    fixtures.each { |name| stub_fnc_product(name) }
  end

  def sync!(mode: "incremental", **options)
    described_class.new(supplier, mode: mode, trigger: "spec", options: options).call
  end

  def product(name) = supplier.products.find_by!(external_id: fnc_id(name))
  def requests_made = WebMock::RequestRegistry.instance.requested_signatures.hash.values.sum

  describe "a complete run" do
    it "discovers the catalog, extracts every new product and records the result" do
      run = sync!

      expect(run).to have_attributes(
        mode: "initial", trigger: "spec", status: "succeeded", catalog_scan_complete: true, pages_scanned: 1,
        products_discovered: 4, products_created: 4, products_updated: 0, products_unchanged: 0,
        products_failed: 0, products_deferred: 0, errors_count: 0, error_summary: []
      )
      expect(run.finished_at).to be_present
      expect(run.duration_ms).to be >= 0
      expect(run.requests_count).to eq(requests_made)
      expect(supplier.products.pluck(:extraction_status).uniq).to eq([ "complete" ])
    end

    it "stores normalised data, variants, images and a snapshot for each product" do
      sync!
      messmer = product("messmer")

      expect(messmer).to have_attributes(
        studio: "Singularity Studio", franchise: "Elden Ring", availability: "preorder", currency: "USD",
        min_full_price: BigDecimal("609"), max_full_price: BigDecimal("609"), release_date: Date.new(2027, 9, 30)
      )
      expect(messmer.published_at).to be_present
      expect(messmer.variants.sole).to have_attributes(full_price: BigDecimal("609"), deposit_price: BigDecimal("209"), remaining_balance: BigDecimal("400"))
      expect(messmer.images.order(:position).pluck(:primary)).to eq([ true, false, false, false, false ])
      expect(messmer.snapshot.body_sha256).to eq(Digest::SHA256.hexdigest(fnc_fixture("messmer.html")))
      expect(messmer.changes_log.pluck(:change_type)).to eq([ "created" ])
      expect(product("yagami")).to have_attributes(min_full_price: BigDecimal("239"), max_full_price: BigDecimal("349"))
    end

    it "fetches details only for unknown products on later runs" do
      sync!
      second = travel_to(1.hour.from_now) { sync! }

      expect(second).to have_attributes(mode: "incremental", status: "succeeded", products_discovered: 0, products_created: 0, products_unchanged: 0)
      fixtures.each { |name| expect(a_request(:get, fnc_url(name))).to have_been_made.once }
      expect(supplier.products.count).to eq(4)
    end

    it "refetches a known product when its catalog card changes" do
      sync!
      stub_request(:get, fnc_catalog_url(1))
        .to_return(status: 200, body: fnc_catalog_html(fixtures).sub("Fixture messmer</a>", "Fixture messmer (price update)</a>"), headers: { "Content-Type" => "text/html" })
      run = travel_to(1.hour.from_now) { sync! }

      expect(run).to have_attributes(status: "succeeded", products_unchanged: 1, products_created: 0)
      expect(a_request(:get, fnc_url("messmer"))).to have_been_made.twice
      expect(a_request(:get, fnc_url("ruri"))).to have_been_made.once
      expect(product("messmer").refetch_requested_at).to be_nil
    end

    it "rejects modes it does not know" do
      expect { described_class.new(supplier, mode: "everything") }.to raise_error(ArgumentError)
      expect { described_class.new(supplier, mode: "manual") }.to raise_error(ArgumentError)
    end
  end

  describe "limits" do
    it "extracts at most the configured number of products per run and defers the rest, newest first" do
      first = sync!(detail_limit: 2)

      expect(first).to have_attributes(status: "succeeded", products_created: 2, products_deferred: 2)
      expect(supplier.products.published.pluck(:external_id)).to contain_exactly(fnc_id("ruri"), fnc_id("naruto_in_stock"))

      second = travel_to(1.hour.from_now) { sync!(detail_limit: 2) }
      expect(second).to have_attributes(status: "succeeded", products_discovered: 0, products_created: 2, products_deferred: 0)
      expect(supplier.products.pending).to be_empty
    end

    it "stops at the time budget and leaves the remaining products for the next run" do
      run = sync!(max_runtime: 0.000001)

      expect(run).to have_attributes(status: "succeeded", catalog_scan_complete: true, products_created: 0, products_deferred: 4)
      expect(supplier.products.pending.count).to eq(4)
      expect(a_request(:get, fnc_url("ruri"))).not_to have_been_made
    end
  end

  describe "failure isolation" do
    it "keeps a failing product from affecting the others" do
      stub_request(:get, fnc_url("yagami")).to_return(status: 500, body: "Internal Server Error")
      run = sync!

      expect(run).to have_attributes(status: "partial", products_created: 3, products_failed: 1, errors_count: 1)
      expect(run.error_summary.sole).to include("scope" => "product", "type" => "Http::StatusError", "product_id" => product("yagami").id, "url" => fnc_url("yagami"))
      expect(product("yagami")).to have_attributes(extraction_status: "failed", consecutive_failures: 1, needs_review: true, published_at: nil)
      expect(product("yagami").last_error).to include("class" => "Http::StatusError", "status" => 500)
      expect(supplier.products.published.count).to eq(3)
      expect(a_request(:get, fnc_url("yagami"))).to have_been_made.times(FeedSettings.http_max_retries + 1)
    end

    it "treats a page that is not a product page as a failure of that product only" do
      stub_request(:get, fnc_url("naruto_in_stock")).to_return(status: 200, body: "<html><body>Oops</body></html>", headers: { "Content-Type" => "text/html" })
      run = sync!

      expect(run).to have_attributes(status: "partial", products_created: 3, products_failed: 1)
      expect(product("naruto_in_stock").last_error["class"]).to eq("Suppliers::NotAProductPageError")
    end

    it "survives a connection failure on one product" do
      stub_request(:get, fnc_url("ruri")).to_timeout
      run = sync!

      expect(run).to have_attributes(status: "partial", products_created: 3, products_failed: 1)
      expect(product("ruri").last_error["class"]).to eq("Http::RequestFailedError")
    end

    it "stores a product with missing critical data as partial and flags it for review" do
      html = mutated_fnc_html("messmer") do |doc|
        remove_fnc_spec_field(doc, "Price")
        erase_fnc_text(doc, "609USD")
      end
      stub_fnc_product("messmer", body: html)
      stub_request(:post, "#{FncHelpers::FNC_BASE}/remote/v1/product-attributes/21577").to_return(status: 500, body: "")
      run = sync!

      expect(run).to have_attributes(status: "succeeded", products_created: 4)
      expect(product("messmer")).to have_attributes(extraction_status: "partial", needs_review: true, min_full_price: nil)
      expect(product("messmer").variants.sole).to have_attributes(full_price: nil, deposit_price: BigDecimal("209"))
      expect(product("messmer").warnings.map { |warning| warning["code"] }).to include("full_price_unknown")
    end

    it "records an unexpected crash, finishes the run as failed and releases the lock" do
      allow(Synchronization::CatalogSync).to receive(:new).and_raise(RuntimeError, "boom")
      run = sync!

      expect(run).to have_attributes(status: "failed", catalog_scan_complete: false)
      expect(run.error_summary.sole).to include("scope" => "run", "message" => "RuntimeError: boom")
      expect(run.finished_at).to be_present

      allow(Synchronization::CatalogSync).to receive(:new).and_call_original
      expect(sync!.status).to eq("succeeded")
    end
  end

  describe "supplier-wide refusals" do
    it "stops at once when a product request is blocked, without retrying or going on" do
      stub_request(:get, fnc_url("naruto_in_stock")).to_return(status: 403, body: "Access denied")
      run = sync!

      expect(run).to have_attributes(status: "blocked", products_created: 1, products_failed: 0)
      expect(run.error_summary.sole).to include("scope" => "product", "type" => "Http::BlockedError", "status" => 403)
      expect(a_request(:get, fnc_url("naruto_in_stock"))).to have_been_made.once
      expect(a_request(:get, fnc_url("yagami"))).not_to have_been_made
      expect(a_request(:get, fnc_url("messmer"))).not_to have_been_made
      expect(supplier.products.pending.count).to eq(3)
    end

    it "backs off for the rest of the run when the supplier keeps rate limiting" do
      stub_request(:get, fnc_url("naruto_in_stock")).to_return(status: 429, headers: { "Retry-After" => "3600" })
      run = sync!

      expect(run).to have_attributes(status: "partial", products_created: 1)
      expect(run.error_summary.sole).to include("type" => "Http::RateLimitedError", "status" => 429)
      expect(a_request(:get, fnc_url("naruto_in_stock"))).to have_been_made.once
      expect(a_request(:get, fnc_url("yagami"))).not_to have_been_made
    end
  end

  describe "products that disappear" do
    before { sync! }

    def refresh!(at)
      travel_to(at) { sync!(mode: "refresh", detail_limit: 1) }
    end

    it "does not delete or delist anything after a single 'not found'" do
      stub_request(:get, fnc_url("ruri")).to_return(status: 404, body: "Not found")
      run = refresh!(1.day.from_now)

      expect(run).to have_attributes(mode: "refresh", status: "partial", products_failed: 1)
      expect(product("ruri")).to have_attributes(delisted_at: nil, availability: "preorder", extraction_status: "complete", consecutive_not_found: 1)
      expect(product("ruri").variants.count).to eq(2)
      expect(product("ruri").images.count).to eq(24)
    end

    it "flags the product as delisted only after repeated 'not found' answers, and still keeps its data" do
      stub_request(:get, fnc_url("ruri")).to_return(status: 404, body: "Not found")
      supplier.products.where.not(external_id: fnc_id("ruri")).update_all(last_scraped_at: 1.year.from_now)
      3.times { |index| refresh!((index + 1).days.from_now) }

      ruri = product("ruri")
      expect(ruri.delisted_at).to be_present
      expect(ruri).to have_attributes(availability: "discontinued", consecutive_not_found: 3)
      expect(ruri.changes_log.pluck(:change_type)).to include("delisted")
      expect(ruri.variants.count).to eq(2)
      expect(ruri.images.count).to eq(24)
      expect(ruri.snapshot).to be_present
    end

    it "relists the product when the supplier lists it in the catalog again" do
      stub_request(:get, fnc_url("ruri")).to_return(status: 404, body: "Not found")
      supplier.products.where.not(external_id: fnc_id("ruri")).update_all(last_scraped_at: 1.year.from_now)
      3.times { |index| refresh!((index + 1).days.from_now) }

      stub_fnc_product("ruri")
      run = travel_to(5.days.from_now) { sync! }

      expect(run.status).to eq("succeeded")
      expect(product("ruri")).to have_attributes(delisted_at: nil, availability: "preorder", consecutive_not_found: 0)
      expect(product("ruri").changes_log.pluck(:change_type)).to include("delisted", "relisted")
    end
  end

  describe "refresh mode" do
    before { sync! }

    it "re-checks the least recently checked products and reports unchanged ones as such" do
      product("yagami").update_columns(last_scraped_at: 3.days.ago)
      changed_at = product("yagami").content_changed_at
      run = travel_to(1.day.from_now) { sync!(mode: "refresh", detail_limit: 1) }

      expect(run).to have_attributes(mode: "refresh", status: "succeeded", pages_scanned: 0, products_unchanged: 1, products_updated: 0)
      expect(a_request(:get, fnc_url("yagami"))).to have_been_made.twice
      expect(a_request(:get, fnc_catalog_url(1))).to have_been_made.once
      expect(product("yagami").content_changed_at).to eq(changed_at)
      expect(product("yagami").last_scraped_at).to be > 12.hours.from_now
      expect(product("yagami").changes_log.count).to eq(1)
    end

    it "does not touch the checkpoint" do
      checkpoint = supplier.reload.last_sync_checkpoint
      run = travel_to(1.day.from_now) { sync!(mode: "refresh") }

      expect(run.catalog_scan_complete).to be(false)
      expect(supplier.reload.last_sync_checkpoint).to eq(checkpoint)
    end

    it "detects a price change and records it" do
      supplier.update!(configuration: supplier.configuration.merge("option_price_lookup" => false))
      html = mutated_fnc_html("messmer") { |doc| doc.xpath("//text()[contains(., '609USD')]").each { |node| node.content = node.content.gsub("609USD", "649USD") } }
      stub_fnc_product("messmer", body: html)
      product("messmer").update_columns(last_scraped_at: 3.days.ago)
      run = travel_to(1.day.from_now) { sync!(mode: "refresh", detail_limit: 1) }

      expect(run).to have_attributes(status: "succeeded", products_updated: 1)
      messmer = product("messmer")
      expect(messmer).to have_attributes(min_full_price: BigDecimal("649"), max_full_price: BigDecimal("649"))
      expect(messmer.content_changed_at).to be > 12.hours.from_now
      change = messmer.changes_log.find_by!(change_type: "price_change", field_name: "variants.default.full_price")
      expect(change.previous_value).to include("value" => "609.00", "currency" => "USD")
      expect(change.new_value).to include("value" => "649.00", "currency" => "USD")
      expect(change.sync_run).to eq(run)
      expect(run.product_changes.pluck(:change_type)).to include("price_change")
    end
  end

  describe "retrying failed products" do
    before do
      stub_request(:get, fnc_url("yagami")).to_return(status: 500, body: "boom")
      sync!
      stub_fnc_product("yagami")
    end

    it "waits before retrying automatically, then succeeds" do
      soon = travel_to(10.minutes.from_now) { sync! }
      expect(soon).to have_attributes(products_created: 0, products_failed: 0)
      expect(product("yagami").extraction_status).to eq("failed")

      later = travel_to(2.hours.from_now) { sync! }
      expect(later).to have_attributes(status: "succeeded", products_created: 1)
      expect(product("yagami")).to have_attributes(extraction_status: "complete", consecutive_failures: 0, last_error: nil)
    end

    it "retries on demand with the retry mode" do
      run = sync!(mode: "retry")

      expect(run).to have_attributes(mode: "retry", status: "succeeded", products_created: 1, pages_scanned: 0)
    end

    it "gives up on a product after too many failures unless forced" do
      product("yagami").update_columns(consecutive_failures: FeedSettings.product_max_failures)

      expect(sync!(mode: "retry")).to have_attributes(products_created: 0, products_failed: 0)
      expect(travel_to(3.days.from_now) { sync! }).to have_attributes(products_created: 0)
      expect(sync!(mode: "retry", force: true)).to have_attributes(products_created: 1)
    end
  end

  describe "requested refetches" do
    it "serves products an operator asked for before anything else" do
      sync!
      product("messmer").update!(refetch_requested_at: Time.current)
      run = travel_to(1.hour.from_now) { sync!(detail_limit: 1) }

      expect(run).to have_attributes(products_unchanged: 1)
      expect(a_request(:get, fnc_url("messmer"))).to have_been_made.twice
      expect(product("messmer").refetch_requested_at).to be_nil
    end
  end

  describe "interrupted runs" do
    it "closes a run left 'running' by a process that died and carries on" do
      stale = create(:sync_run, supplier: supplier, status: "running", started_at: 3.hours.ago, finished_at: nil, duration_ms: nil, catalog_scan_complete: false)
      run = sync!

      expect(run.status).to eq("succeeded")
      expect(stale.reload).to have_attributes(status: "interrupted")
      expect(stale.finished_at).to be_present
      expect(stale.error_summary.sole["message"]).to match(/stopped before it finished/)
      expect(supplier.sync_runs.where(status: "running")).to be_empty
    end
  end

  describe "snapshots" do
    it "lets the parser be re-run without contacting the supplier" do
      sync!
      WebMock.reset!
      result = Synchronization::ProductSync.new(supplier: supplier).reparse(product("messmer"))

      expect(result.outcome).to eq(:unchanged)
      expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
    end

    it "prunes snapshots older than the retention period after a successful scan" do
      sync!
      product("ruri").snapshot.update_columns(fetched_at: (FeedSettings.snapshot_retention_days + 1).days.ago)
      travel_to(1.hour.from_now) { sync! }

      expect(ProductSnapshot.where(product: product("ruri"))).to be_empty
      expect(ProductSnapshot.where(product: product("messmer"))).to exist
      expect(product("ruri").images.count).to eq(24)
    end
  end
end
