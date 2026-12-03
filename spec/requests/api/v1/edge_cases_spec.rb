require "rails_helper"

# Requests that used to be answered with the wrong rows, the wrong format or a
# server error.
RSpec.describe "API edge cases", type: :request do
  let(:supplier) { create(:supplier) }

  describe "extraction_status naming published and unpublished products together" do
    let!(:published) { create(:product, :published, supplier: supplier, first_seen_at: 3.days.ago) }
    let!(:pending) { create(:product, supplier: supplier, first_seen_at: 2.days.ago) }
    let!(:failed) { create(:product, :failed, supplier: supplier, first_seen_at: 1.day.ago) }

    it "returns every matching product, ordered by discovery time" do
      api_get "/api/v1/products", params: { extraction_status: "pending,complete,failed" }

      expect(response).to have_http_status(:ok)
      expect(json["data"].map { |product| product["id"] }).to eq([ failed.id, pending.id, published.id ])
      expect(json["meta"]["order"]).to eq("first_seen_at desc, id desc")
    end

    it "pages through the mixed listing without losing or repeating a product" do
      seen = []
      cursor = nil
      3.times do
        api_get "/api/v1/products", params: { extraction_status: "pending,complete,failed", limit: 1, cursor: cursor }.compact
        seen.concat(json["data"].map { |product| product["id"] })
        cursor = json["meta"]["next_cursor"]
      end

      expect(seen).to eq([ failed.id, pending.id, published.id ])
      expect(cursor).to be_nil
    end

    it "keeps listing only published products by default" do
      api_get "/api/v1/products"

      expect(json["data"].map { |product| product["id"] }).to eq([ published.id ])
      expect(json["meta"]["order"]).to eq("published_at desc, id desc")
    end
  end

  describe "a product addressed with a .json extension" do
    let!(:product) { create(:product, :published, supplier: supplier, external_id: "21577") }

    it "is found by its numeric id" do
      api_get "/api/v1/products/#{product.id}.json"

      expect(response).to have_http_status(:ok)
      expect(json["data"]["id"]).to eq(product.id)
    end

    it "is found by supplier and external id" do
      api_get "/api/v1/products/#{supplier.slug}:21577.json"

      expect(response).to have_http_status(:ok)
      expect(json["data"]["id"]).to eq(product.id)
    end
  end

  describe "the API root" do
    [ "/api", "/api/" ].each do |path|
      it "answers #{path} with a JSON error" do
        api_get path

        expect(response).to have_http_status(:not_found)
        expect(response.media_type).to eq("application/json")
        expect(json["error"]["code"]).to eq("not_found")
      end
    end
  end

  describe "a timestamp without a zone" do
    let!(:before) { create(:product, :published, supplier: supplier, published_at: Time.utc(2026, 11, 30, 23, 30)) }
    let!(:after) { create(:product, :published, supplier: supplier, published_at: Time.utc(2026, 12, 1, 0, 30)) }

    around do |example|
      zone = ENV["TZ"]
      ENV["TZ"] = "Asia/Tokyo"
      example.run
    ensure
      ENV["TZ"] = zone
    end

    it "is read as UTC, whatever the server's own zone" do
      api_get "/api/v1/products", params: { since: "2026-12-01T00:00:00" }

      expect(json["data"].map { |product| product["id"] }).to eq([ after.id ])
    end

    it "is read as UTC for a date without a time as well" do
      api_get "/api/v1/products", params: { since: "2026-12-01" }

      expect(json["data"].map { |product| product["id"] }).to eq([ after.id ])
    end
  end

  describe "an unknown supplier" do
    it "is refused without repeating the submitted value" do
      api_get "/api/v1/products", params: { supplier: "not-a-supplier-0123456789" }

      expect(response).to have_http_status(:bad_request)
      expect(json["error"]).to include("code" => "invalid_parameter", "details" => { "parameter" => "supplier" })
      expect(response.body).not_to include("not-a-supplier-0123456789")
    end

    it "is refused the same way by the feeds" do
      get "/feed.json", params: { supplier: "not-a-supplier-0123456789" }, headers: api_headers

      expect(response).to have_http_status(:bad_request)
      expect(response.body).not_to include("not-a-supplier-0123456789")
    end
  end

  describe "request throttling" do
    def over_the_limit
      allow(Rails.cache).to receive(:increment).and_return(100_000)
    end

    it "covers the feeds" do
      over_the_limit
      get "/feed.json", headers: api_headers

      expect(response).to have_http_status(:too_many_requests)
      expect(json["error"]["code"]).to eq("rate_limited")
    end

    it "covers unknown API paths" do
      over_the_limit
      api_get "/api/v1/nothing-here"

      expect(response).to have_http_status(:too_many_requests)
    end

    it "covers the OpenAPI document" do
      over_the_limit
      get "/api/v1/openapi.json"

      expect(response).to have_http_status(:too_many_requests)
      expect(json["error"]["code"]).to eq("rate_limited")
    end
  end

  describe "log filtering" do
    it "masks every query parameter the API treats as a misplaced token" do
      filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
      submitted = BearerAuthentication::URL_TOKEN_PARAMS.index_with { "secret-value" }

      expect(filter.filter(submitted).values.uniq).to eq([ "[FILTERED]" ])
      expect(filter.filter("monkey" => "banana")).to eq("monkey" => "banana")
    end
  end
end
