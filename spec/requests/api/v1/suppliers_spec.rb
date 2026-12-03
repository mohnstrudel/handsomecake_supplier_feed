require "rails_helper"

RSpec.describe "API v1 suppliers", type: :request do
  let(:t0) { Time.utc(2026, 11, 20, 12, 0, 0) }

  describe "GET /api/v1/suppliers" do
    it "returns an empty list when no supplier exists" do
      api_get "/api/v1/suppliers"

      expect(response).to have_http_status(:ok)
      expect(json).to eq("data" => [], "meta" => { "next_cursor" => nil, "has_more" => false, "count" => 0, "order" => "name asc" })
    end

    it "lists every supplier ordered by name" do
      create(:supplier, slug: "zeta", name: "Zeta Toys")
      create(:fnc_supplier)
      create(:supplier, slug: "alpha", name: "Alpha Statues", active: false)

      api_get "/api/v1/suppliers"

      expect(response).to have_http_status(:ok)
      expect(json["data"].map { |supplier| supplier["slug"] }).to eq(%w[alpha fnc zeta])
      expect(json["meta"]).to eq("next_cursor" => nil, "has_more" => false, "count" => 3, "order" => "name asc")
    end

    it "serialises a supplier that has never been synchronised" do
      create(:fnc_supplier)

      api_get "/api/v1/suppliers"

      expect(json["data"]).to eq(
        [
          {
            "slug" => "fnc", "name" => "Fanatic Anime Store", "base_url" => "https://www.fanaticanimestore.com", "active" => true,
            "products_count" => 0, "last_successful_sync_at" => nil, "checkpoint" => nil
          }
        ]
      )
    end

    it "serialises the synchronisation checkpoint" do
      create(
        :fnc_supplier,
        last_successful_sync_at: t0,
        last_sync_checkpoint: {
          "version" => 1, "completed_at" => "2026-11-20T11:59:30.123456Z", "catalog_url" => "https://www.fanaticanimestore.com/shop-all/?sort=newest",
          "mode" => "incremental", "pages_scanned" => 2, "newest_identity" => "21632", "boundary_identities" => %w[21632 21624 21615], "sync_run_id" => 7
        }
      )

      api_get "/api/v1/suppliers"

      expect(json["data"].first).to include(
        "last_successful_sync_at" => "2026-11-20T12:00:00Z",
        "checkpoint" => { "completed_at" => "2026-11-20T11:59:30Z", "newest_identity" => "21632" }
      )
    end

    it "marks inactive suppliers" do
      create(:supplier, slug: "retired", name: "Retired", active: false)

      api_get "/api/v1/suppliers"

      expect(json["data"].first).to include("slug" => "retired", "active" => false)
    end

    it "counts only published products, per supplier" do
      fnc = create(:fnc_supplier)
      other = create(:supplier, slug: "other", name: "Other Supplier")
      create(:supplier, slug: "empty", name: "Empty Supplier")
      create_list(:product, 3, :published, supplier: fnc, published_at: t0, content_changed_at: t0)
      create(:product, :published, supplier: fnc, extraction_status: "partial", published_at: t0, content_changed_at: t0)
      create(:product, supplier: fnc)
      create(:product, :failed, supplier: fnc)
      create(:product, :published, supplier: other, published_at: t0, content_changed_at: t0)

      api_get "/api/v1/suppliers"

      expect(json["data"].to_h { |supplier| [ supplier["slug"], supplier["products_count"] ] }).to eq("fnc" => 4, "other" => 1, "empty" => 0)
    end

    it "does not expose the supplier configuration or cached robots.txt" do
      create(:fnc_supplier, robots_txt_body: "User-agent: *\nDisallow: /secret-area/", robots_txt_status: 200, robots_txt_fetched_at: t0)

      api_get "/api/v1/suppliers"

      expect(json["data"].first.keys).to eq(%w[slug name base_url active products_count last_successful_sync_at checkpoint])
      expect(response.body).not_to include("secret-area")
      expect(response.body).not_to include("robots_policy")
      expect(response.body).not_to include("cdn11.bigcommerce.com")
    end

    it "requires the Bearer token" do
      create(:fnc_supplier)

      get "/api/v1/suppliers"

      expect(response).to have_http_status(:unauthorized)
      expect(json.dig("error", "code")).to eq("unauthorized")
      expect(response.body).not_to include("Fanatic")
    end
  end
end
