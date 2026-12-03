require "rails_helper"

RSpec.describe "Health check", type: :request do
  describe "GET /up" do
    it "answers 200 without authentication" do
      get "/up"

      expect(response).to have_http_status(:ok)
    end

    it "does not expose any data" do
      supplier = create(:fnc_supplier)
      product = create(:product, :published, supplier: supplier, original_title: "Singularity Studio Messmer", published_at: Time.utc(2026, 11, 20, 12))
      admin = create(:admin_user)

      get "/up"

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(product.original_title)
      expect(response.body).not_to include(product.source_url)
      expect(response.body).not_to include(supplier.name)
      expect(response.body).not_to include(admin.email)
      expect(response.body).not_to include(api_token)
      expect(response.body.bytesize).to be < 500
    end

    it "answers a JSON client with a status and nothing else" do
      create(:product, :published, original_title: "Singularity Studio Messmer", published_at: Time.utc(2026, 11, 20, 12))

      get "/up", headers: { "Accept" => "application/json" }

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body).keys).to match_array(%w[status timestamp])
      expect(JSON.parse(response.body)["status"]).to eq("up")
      expect(response.body).not_to include("Messmer")
    end

    it "does not need an API token to be configured" do
      allow(FeedSettings).to receive(:api_tokens).and_return([])

      get "/up"

      expect(response).to have_http_status(:ok)
    end

    it "is not confused by a token in the URL or in the header" do
      get "/up", params: { token: api_token }
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(api_token)

      get "/up", headers: api_headers("wrong-token")
      expect(response).to have_http_status(:ok)
    end

    it "does not start an admin session or require one" do
      get "/up"

      expect(response).not_to be_redirect
      expect(response.headers["Set-Cookie"].to_s).not_to include("admin_session_id")
      expect(AdminSession.count).to eq(0)
    end
  end
end
