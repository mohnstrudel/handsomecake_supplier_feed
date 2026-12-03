require "rails_helper"

# Incremental catalog synchronisation and checkpoint handling, driven through
# Synchronization::Runner exactly as the rake tasks do. Product details are not
# fetched here (detail_limit: 0); see runner_spec.rb for the detail phase.
RSpec.describe "Catalog synchronisation" do
  let!(:supplier) { create(:fnc_supplier) }

  before { stub_fnc_robots }

  def sync!(mode: "incremental", **options)
    Synchronization::Runner.new(supplier, mode: mode, trigger: "spec", options: { detail_limit: 0 }.merge(options)).call
  end

  def known_ids = supplier.products.order(:id).pluck(:external_id)
  def checkpoint = supplier.reload.checkpoint

  # Establishes a checkpoint by an initial scan of `pages`, some time in the past.
  def establish_checkpoint(pages)
    travel_to(2.hours.ago) do
      stub_fnc_catalog_pages(pages)
      run = sync!(mode: "initial", pages: pages.size)
      expect(run.status).to eq("succeeded")
    end
    WebMock.reset!
    stub_fnc_robots
  end

  describe "initial synchronisation" do
    it "scans a single catalog page by default and never walks the whole catalog on its own" do
      stub_fnc_catalog(1 => "catalog_page_1.html", 2 => "catalog_page_2.html")
      run = sync!

      expect(run).to have_attributes(mode: "initial", status: "succeeded", pages_scanned: 1, products_discovered: 20, catalog_scan_complete: true)
      expect(a_request(:get, fnc_catalog_url(2))).not_to have_been_made
      expect(supplier.products.count).to eq(20)
    end

    it "creates pending stubs in catalog order without treating the card price as a price" do
      stub_fnc_catalog
      sync!
      first = supplier.products.find_by!(external_id: "21632")

      expect(first).to have_attributes(
        extraction_status: "pending", source_url: fnc_url("ruri"), discovery_position: 0,
        min_full_price: nil, max_full_price: nil, published_at: nil
      )
      expect(first.original_title).to eq("【PRE-ORDER】WeArtDoing Studio Costume Party Ruri & Hiyoko")
      expect(first.raw_data.dig("catalog", "listed_price")).to eq("$89.00")
      expect(first.variants).to be_empty
    end

    it "saves a checkpoint describing the completed scan" do
      stub_fnc_catalog
      run = sync!

      expect(checkpoint).to be_present
      expect(checkpoint.data).to include("mode" => "initial", "pages_scanned" => 1, "newest_identity" => "21632", "sync_run_id" => run.id)
      expect(checkpoint.boundary_identities.first(3)).to eq(%w[21632 21630 21629])
      expect(run.checkpoint_before).to be_nil
      expect(run.checkpoint_after).to eq(supplier.reload.last_sync_checkpoint)
      expect(supplier.last_successful_sync_at).to be_within(5.seconds).of(Time.current)
    end

    it "scans as many pages as the operator asks for" do
      stub_fnc_catalog(1 => "catalog_page_1.html", 2 => "catalog_page_2.html")
      run = sync!(mode: "initial", pages: 2)

      expect(run).to have_attributes(status: "succeeded", pages_scanned: 2, products_discovered: 40)
      expect(a_request(:get, fnc_catalog_url(3))).not_to have_been_made
    end

    it "scans up to a named boundary product" do
      stub_fnc_catalog_pages([ [ 110, 109, 108 ], [ 107, 106, 105 ], [ 104, 103 ] ])
      run = sync!(mode: "initial", until: "106")

      expect(run).to have_attributes(status: "succeeded", pages_scanned: 2)
      expect(known_ids).to eq(%w[110 109 108 107 106 105])
      expect(a_request(:get, fnc_catalog_url(3))).not_to have_been_made
    end

    it "accepts the boundary as a product URL" do
      stub_fnc_catalog_pages([ [ 110, 109 ], [ 108, 107 ] ])
      run = sync!(mode: "initial", until: "https://www.fanaticanimestore.com/product-109/")

      expect(run).to have_attributes(status: "succeeded", pages_scanned: 1)
    end

    it "fails without a checkpoint when the boundary product is never found" do
      stub_fnc_catalog_pages([ [ 110, 109 ], [ 108, 107 ] ], more: true)
      run = sync!(mode: "initial", until: "999", max_pages: 2)

      expect(run).to have_attributes(status: "failed", catalog_scan_complete: false, checkpoint_after: nil)
      expect(run.error_summary.first["message"]).to match(/Boundary product "999" was not found within 2 catalog pages/)
      expect(checkpoint).to be_blank
    end
  end

  describe "incremental synchronisation" do
    before { establish_checkpoint([ [ 110, 109, 108, 107 ], [ 106, 105, 104, 103 ] ]) }

    it "finds nothing new, confirms the boundary on one extra page and advances the checkpoint" do
      before_checkpoint = checkpoint.completed_at
      stub_fnc_catalog_pages([ [ 110, 109, 108, 107 ], [ 106, 105, 104, 103 ], [ 102, 101 ] ])
      run = sync!

      expect(run).to have_attributes(mode: "incremental", status: "succeeded", pages_scanned: 2, products_discovered: 0, catalog_scan_complete: true)
      expect(a_request(:get, fnc_catalog_url(3))).not_to have_been_made
      expect(checkpoint.completed_at).to be > before_checkpoint
      expect(run.checkpoint_before["completed_at"]).not_to eq(run.checkpoint_after["completed_at"])
      expect(supplier.products.count).to eq(8)
    end

    it "discovers new products at the top of the catalog" do
      stub_fnc_catalog_pages([ [ 112, 111, 110, 109, 108 ], [ 107, 106, 105, 104, 103 ], [ 102 ] ])
      run = sync!

      expect(run).to have_attributes(status: "succeeded", pages_scanned: 2, products_discovered: 2)
      expect(a_request(:get, fnc_catalog_url(3))).not_to have_been_made
      expect(supplier.products.pending.where(external_id: %w[112 111]).count).to eq(2)
      expect(checkpoint.data["newest_identity"]).to eq("112")
    end

    it "keeps going until the boundary when more than one page of products is new" do
      stub_fnc_catalog_pages([ [ 118, 117, 116, 115 ], [ 114, 113, 112, 111 ], [ 110, 109, 108, 107 ], [ 106, 105, 104, 103 ], [ 102 ] ])
      run = sync!

      expect(run).to have_attributes(status: "succeeded", pages_scanned: 4, products_discovered: 8)
      expect(a_request(:get, fnc_catalog_url(5))).not_to have_been_made
    end

    it "does not stop at a boundary shorter than the required run of known products" do
      # Two known products (110, 109) between new ones are not a reliable boundary:
      # it is only reached on page 2, so the extra page is page 3.
      stub_fnc_catalog_pages([ [ 112, 110, 109, 111 ], [ 108, 107, 106, 105 ], [ 104, 103 ], [ 102 ] ])
      run = sync!

      expect(run).to have_attributes(status: "succeeded", products_discovered: 2, pages_scanned: 3)
      expect(a_request(:get, fnc_catalog_url(4))).not_to have_been_made
    end

    it "requires another clean page when a new product hides behind the boundary" do
      # 120 was back-dated by the supplier and is listed between known products.
      stub_fnc_catalog_pages([ [ 110, 109, 108, 107 ], [ 106, 120, 105, 104 ], [ 103 ], [ 102 ] ])
      run = sync!

      expect(run).to have_attributes(status: "succeeded", pages_scanned: 3, products_discovered: 1)
      expect(supplier.products.pending.find_by(external_id: "120")).to be_present
      expect(a_request(:get, fnc_catalog_url(4))).not_to have_been_made
    end

    it "registers a hidden newcomer even when the known product behind it is on the next page" do
      stub_fnc_catalog_pages([ [ 110, 109, 108, 120 ], [ 107, 106, 105, 104 ], [ 103 ] ])
      run = sync!

      expect(run).to have_attributes(status: "succeeded", pages_scanned: 3, products_discovered: 1)
      expect(known_ids).to include("120")
    end

    it "does not register products listed behind everything it has ever scanned" do
      stub_fnc_catalog_pages([ [ 110, 109, 108, 107 ], [ 106, 105, 104, 103 ], [ 102, 101 ] ])
      WebMock.reset!
      stub_fnc_robots
      stub_fnc_catalog_pages([ [ 110, 109, 108, 107 ], [ 106, 105, 104, 90 ], [ 89 ] ])
      run = sync!

      expect(run).to have_attributes(status: "succeeded", pages_scanned: 2, products_discovered: 0)
      expect(known_ids).not_to include("90")
      expect(a_request(:get, fnc_catalog_url(3))).not_to have_been_made
    end

    it "honours the configured number of extra pages" do
      stub_fnc_catalog_pages([ [ 110, 109, 108, 107 ], [ 106, 105, 104, 103 ], [ 103 ], [ 103 ] ])
      run = sync!(extra_pages: 2)

      expect(run).to have_attributes(status: "succeeded", pages_scanned: 3)
    end

    it "completes when the catalog simply ends" do
      stub_fnc_catalog_pages([ [ 111, 110 ] ])
      run = sync!

      expect(run).to have_attributes(status: "succeeded", pages_scanned: 1, products_discovered: 1, catalog_scan_complete: true)
    end

    it "is idempotent: repeated runs create no duplicates" do
      pages = [ [ 112, 111, 110, 109 ], [ 108, 107, 106, 105 ], [ 104, 103 ] ]
      stub_fnc_catalog_pages(pages)
      3.times { sync! }

      expect(supplier.products.count).to eq(10)
      expect(supplier.products.group(:external_id).having("count(*) > 1").count).to be_empty
      expect(supplier.sync_runs.where(mode: "incremental").pluck(:products_discovered)).to contain_exactly(2, 0, 0)
    end

    it "records each sighting without changing when the product was first seen" do
      product = supplier.products.find_by!(external_id: "110")
      first_seen = product.first_seen_at
      stub_fnc_catalog_pages([ [ 110, 109, 108, 107 ], [ 106 ] ])
      sync!

      expect(product.reload.first_seen_at).to eq(first_seen)
      expect(product.last_seen_at).to be > first_seen
    end
  end

  describe "the historical catalog behind the first synchronisation" do
    # Only page 1 was ever scanned; pages 2-4 list older products nobody asked for.
    let(:catalog) { [ [ 110, 109, 108, 107 ], [ 106, 105, 104, 103 ], [ 102, 101, 100, 99 ], [ 98, 97 ] ] }

    before { establish_checkpoint([ catalog.first ]) }

    it "is not imported page after page by later incremental runs" do
      stub_fnc_catalog_pages(catalog)
      first = sync!

      # The extra page behind the boundary is looked at, but its older products are not imported ...
      expect(first).to have_attributes(status: "succeeded", pages_scanned: 2, products_discovered: 0, catalog_scan_complete: true)
      expect(a_request(:get, fnc_catalog_url(3))).not_to have_been_made

      # ... and nothing creeps in later either, however often the sync runs.
      later = Array.new(3) { |index| travel_to((index + 1).hours.from_now) { sync! } }
      expect(later.map(&:status)).to all(eq("succeeded"))
      expect(later.map(&:pages_scanned)).to all(eq(2))
      expect(later.map(&:products_discovered)).to all(eq(0))
      expect(a_request(:get, fnc_catalog_url(3))).not_to have_been_made
      expect(known_ids).to eq(%w[110 109 108 107])
    end

    it "still picks up new products while leaving the old ones alone" do
      stub_fnc_catalog_pages([ [ 112, 111, 110, 109 ], [ 108, 107, 106, 105 ], [ 104, 103, 102, 101 ], [ 100, 99, 98, 97 ] ])
      run = sync!

      expect(run).to have_attributes(status: "succeeded", products_discovered: 2, pages_scanned: 3)
      expect(known_ids).to eq(%w[110 109 108 107 112 111])
      expect(a_request(:get, fnc_catalog_url(4))).not_to have_been_made
    end

    it "imports older pages only when the operator explicitly asks for them" do
      stub_fnc_catalog_pages(catalog)
      run = sync!(mode: "initial", pages: 3)

      expect(run).to have_attributes(mode: "initial", status: "succeeded", pages_scanned: 3, products_discovered: 8)
      expect(a_request(:get, fnc_catalog_url(4))).not_to have_been_made
    end
  end

  describe "incomplete scans leave the checkpoint alone" do
    before { establish_checkpoint([ [ 110, 109, 108, 107 ], [ 106, 105, 104, 103 ] ]) }

    let!(:checkpoint_before) { supplier.reload.last_sync_checkpoint.deep_dup }

    def expect_checkpoint_untouched(run)
      expect(run.catalog_scan_complete).to be(false)
      expect(run.checkpoint_after).to be_nil
      expect(supplier.reload.last_sync_checkpoint).to eq(checkpoint_before)
    end

    it "when a catalog page keeps failing" do
      stub_fnc_catalog_pages([ [ 114, 113, 112, 111 ] ], more: true)
      stub_request(:get, fnc_catalog_url(2)).to_return(status: 503, body: "Service Unavailable")
      run = sync!

      expect(run.status).to eq("failed")
      expect(run.error_summary.first).to include("scope" => "catalog", "type" => "Http::StatusError")
      expect(a_request(:get, fnc_catalog_url(2))).to have_been_made.times(FeedSettings.http_max_retries + 1)
      expect_checkpoint_untouched(run)
    end

    it "keeps the products it had already discovered, and the next run finishes the job" do
      stub_fnc_catalog_pages([ [ 114, 113, 112, 111 ] ], more: true)
      stub_request(:get, fnc_catalog_url(2)).to_timeout
      failed = sync!
      expect(failed.status).to eq("failed")
      expect(supplier.products.pending.where(external_id: %w[114 113 112 111]).count).to eq(4)

      # Second attempt: the stubs from the failed scan must not be mistaken for the boundary.
      stub_fnc_catalog_pages([ [ 114, 113, 112, 111 ], [ 116, 110, 109, 108 ], [ 107, 106 ] ])
      run = sync!

      expect(run).to have_attributes(status: "succeeded", pages_scanned: 3, products_discovered: 1)
      expect(known_ids).to include("116")
      expect(supplier.products.count).to eq(13)
      expect(supplier.reload.last_sync_checkpoint).not_to eq(checkpoint_before)
    end

    it "when no known boundary is found within the page limit" do
      stub_fnc_catalog_pages([ [ 120, 119 ], [ 118, 117 ] ], more: true)
      run = sync!(max_pages: 2)

      expect(run.status).to eq("failed")
      expect(run.error_summary.first["message"]).to match(/No previously synchronised boundary was found within 2 catalog pages/)
      expect(a_request(:get, fnc_catalog_url(3))).not_to have_been_made
      expect_checkpoint_untouched(run)
    end

    it "when the catalog page is empty" do
      stub_request(:get, fnc_catalog_url(1)).to_return(status: 200, body: fnc_catalog_html([]), headers: { "Content-Type" => "text/html" })
      run = sync!

      expect(run.status).to eq("failed")
      expect(run.error_summary.first).to include("scope" => "catalog", "type" => "Suppliers::EmptyCatalogError")
      expect_checkpoint_untouched(run)
      expect(supplier.products.count).to eq(8)
      expect(supplier.products.where.not(delisted_at: nil)).to be_empty
    end

    it "when the catalog page is malformed" do
      stub_request(:get, fnc_catalog_url(1)).to_return(status: 200, body: "<html><body>Maintenance</body></html>", headers: { "Content-Type" => "text/html" })
      run = sync!

      expect(run.status).to eq("failed")
      expect(run.error_summary.first["type"]).to eq("Suppliers::ParseError")
      expect_checkpoint_untouched(run)
    end

    it "when pagination loops back to a page already visited" do
      stub_request(:get, fnc_catalog_url(1))
        .to_return(status: 200, body: fnc_catalog_html([ 120, 119 ], next_page: fnc_catalog_url(1)), headers: { "Content-Type" => "text/html" })
      run = sync!

      expect(run.status).to eq("failed")
      expect(run.error_summary.first["message"]).to match(/loops back/)
      expect(a_request(:get, fnc_catalog_url(1))).to have_been_made.once
      expect_checkpoint_untouched(run)
    end

    it "when the supplier blocks automated access: one request, no retry, no workaround" do
      stub_request(:get, fnc_catalog_url(1)).to_return(status: 403, body: "<html><title>Just a moment...</title></html>")
      run = sync!(detail_limit: 10)

      expect(run.status).to eq("blocked")
      expect(run.error_summary.first).to include("scope" => "catalog", "type" => "Http::BlockedError", "status" => 403)
      expect(run.error_summary.first["message"]).to match(/refused automated access/)
      expect(a_request(:get, fnc_catalog_url(1))).to have_been_made.once
      expect(a_request(:get, %r{/product-\d+/})).not_to have_been_made
      expect_checkpoint_untouched(run)
    end

    it "when the supplier's robots.txt forbids crawling and no permission is recorded" do
      supplier.update!(configuration: supplier.configuration.merge("robots_policy" => "enforce"), robots_txt_fetched_at: nil)
      stub_fnc_catalog_pages([ [ 120 ] ])
      run = sync!

      expect(run.status).to eq("blocked")
      expect(run.error_summary.first["type"]).to eq("Http::RobotsDisallowedError")
      expect(a_request(:get, fnc_catalog_url(1))).not_to have_been_made
      expect_checkpoint_untouched(run)
    end
  end

  describe Synchronization::Checkpoint do
    it "is blank until a scan has completed" do
      expect(described_class.new(nil)).to be_blank
      expect(described_class.new({})).to be_blank
      expect(described_class.new("completed_at" => "garbage")).to be_blank
    end

    it "confirms only products first seen no later than the completed scan" do
      checkpoint = described_class.build(completed_at: Time.zone.parse("2026-12-01 10:00:00"), catalog_url: "u", mode: "incremental",
                                         pages_scanned: 2, identities: %w[5 4 3], sync_run_id: 1)

      expect(checkpoint.confirmed?(build(:product, first_seen_at: Time.zone.parse("2026-12-01 09:59:59")))).to be(true)
      expect(checkpoint.confirmed?(build(:product, first_seen_at: Time.zone.parse("2026-12-01 10:00:01")))).to be(false)
      expect(checkpoint.data).to include("newest_identity" => "5", "boundary_identities" => %w[5 4 3], "version" => 1)
    end
  end
end
