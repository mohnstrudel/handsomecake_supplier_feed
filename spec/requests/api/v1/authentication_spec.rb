require "rails_helper"

RSpec.describe "API v1 authentication", type: :request do
  let(:supplier) { create(:fnc_supplier) }
  let!(:product) do
    create(:product, :published, supplier: supplier, external_id: "21577", original_title: "Singularity Studio Messmer",
                                 published_at: Time.utc(2026, 11, 20, 12), content_changed_at: Time.utc(2026, 11, 21, 12))
  end
  let!(:change) { create(:product_change, product: product, detected_at: Time.utc(2026, 11, 21, 12)) }
  let!(:sync_run) { create(:sync_run, supplier: supplier, started_at: Time.utc(2026, 11, 21, 11), finished_at: Time.utc(2026, 11, 21, 11, 5)) }

  # Every data endpoint of the API. ":id" is replaced with a real product id.
  data_endpoints = %w[
    /api/v1/suppliers
    /api/v1/products
    /api/v1/products/latest
    /api/v1/products/updated
    /api/v1/products/:id
    /api/v1/products/:id/changes
    /api/v1/sync_runs
    /api/v1/sync_runs/latest
  ].freeze

  def path_for(template) = template.sub(":id", product.id.to_s)

  def expect_api_error(status, code)
    expect(response).to have_http_status(status)
    expect(response.media_type).to eq("application/json")
    expect(json.keys).to eq([ "error" ])
    expect(json["error"]["code"]).to eq(code)
    expect(json["error"]["message"]).to be_a(String).and be_present
  end

  def with_env(overrides)
    previous = overrides.keys.to_h { |key| [ key, ENV[key] ] }
    overrides.each { |key, value| ENV[key] = value }
    yield
  ensure
    previous.each { |key, value| ENV[key] = value }
  end

  describe "without credentials" do
    it "answers 401 with a machine-readable error and a WWW-Authenticate challenge" do
      get "/api/v1/products"

      expect_api_error(:unauthorized, "unauthorized")
      expect(response.headers["WWW-Authenticate"]).to eq('Bearer realm="supplier-feed"')
    end

    it "does not return any data" do
      get "/api/v1/products"

      expect(json).not_to have_key("data")
      expect(response.body).not_to include("Messmer")
      expect(response.body).not_to include(product.source_url)
    end
  end

  describe "with a wrong credential" do
    {
      "an unknown token" => "Bearer definitely-not-the-token",
      "a prefix of the token" => -> { "Bearer #{api_token[0..-2]}" },
      "the token with a suffix" => -> { "Bearer #{api_token}x" },
      "the token in another letter case" => -> { "Bearer #{api_token.upcase}" },
      "the token followed by a second value" => -> { "Bearer #{api_token} extra" },
      "the token without the Bearer scheme" => -> { api_token },
      "the token under the Basic scheme" => -> { "Basic #{api_token}" },
      "the token as Basic credentials" => -> { "Basic #{Base64.strict_encode64("#{api_token}:")}" },
      "the token under the Token scheme" => -> { "Token token=#{api_token}" },
      "an empty Bearer value" => "Bearer ",
      "the Bearer scheme alone" => "Bearer",
      "an empty header" => ""
    }.each do |description, header|
      it "rejects #{description} with 401" do
        value = header.respond_to?(:call) ? instance_exec(&header) : header
        get "/api/v1/products", headers: { "Authorization" => value }

        expect_api_error(:unauthorized, "unauthorized")
        expect(response.headers["WWW-Authenticate"]).to start_with("Bearer")
        expect(json).not_to have_key("data")
      end
    end
  end

  describe "with the configured token" do
    it "answers 200" do
      get "/api/v1/products", headers: api_headers

      expect(response).to have_http_status(:ok)
      expect(json["data"].map { |item| item["id"] }).to eq([ product.id ])
      expect(response.headers["WWW-Authenticate"]).to be_nil
    end

    it "accepts the Bearer scheme case-insensitively" do
      get "/api/v1/products", headers: { "Authorization" => "bearer #{api_token}" }

      expect(response).to have_http_status(:ok)
    end
  end

  describe "with several configured tokens (API_TOKENS)" do
    it "accepts every token of the comma-separated list and the single API_TOKEN" do
      with_env("API_TOKENS" => "rotated-token-aaaaaaaaaaaaaaaa, rotated-token-bbbbbbbbbbbbbbbb ,") do
        [ api_token, "rotated-token-aaaaaaaaaaaaaaaa", "rotated-token-bbbbbbbbbbbbbbbb" ].each do |candidate|
          get "/api/v1/products", headers: api_headers(candidate)

          expect(response).to have_http_status(:ok), "expected #{candidate.inspect} to be accepted"
        end
      end
    end

    it "still rejects a token that is not in the list" do
      with_env("API_TOKENS" => "rotated-token-aaaaaaaaaaaaaaaa,rotated-token-bbbbbbbbbbbbbbbb") do
        [ "rotated-token-cccccccccccccccc", "rotated-token-aaaaaaaaaaaaaaaa,rotated-token-bbbbbbbbbbbbbbbb", "rotated-token" ].each do |candidate|
          get "/api/v1/products", headers: { "Authorization" => "Bearer #{candidate}" }

          expect_api_error(:unauthorized, "unauthorized")
        end
      end
    end

    it "accepts a token supplied through FeedSettings.api_tokens" do
      allow(FeedSettings).to receive(:api_tokens).and_return(%w[first-token-0123456789 second-token-0123456789])

      get "/api/v1/products", headers: api_headers("second-token-0123456789")
      expect(response).to have_http_status(:ok)

      get "/api/v1/products", headers: api_headers
      expect_api_error(:unauthorized, "unauthorized")
    end
  end

  describe "with a token in the URL" do
    %w[token api_token api_key access_token key].each do |parameter|
      it "refuses ?#{parameter}= with 400 token_in_url even when the token is correct" do
        get "/api/v1/products", params: { parameter => api_token }

        expect_api_error(:bad_request, "token_in_url")
        expect(json).not_to have_key("data")
        expect(response.body).not_to include(api_token)
      end

      it "refuses ?#{parameter}= even when a valid Authorization header is sent as well" do
        get "/api/v1/products", params: { parameter => api_token }, headers: api_headers

        expect_api_error(:bad_request, "token_in_url")
        expect(json).not_to have_key("data")
      end
    end

    it "refuses an empty or wrong URL token the same way" do
      get "/api/v1/products?token="
      expect_api_error(:bad_request, "token_in_url")

      get "/api/v1/products", params: { access_token: "wrong" }, headers: api_headers
      expect_api_error(:bad_request, "token_in_url")
    end

    it "never authenticates a request through any query parameter" do
      %w[token api_token api_key access_token key Token TOKEN apikey bearer authorization auth secret password].each do |parameter|
        get "/api/v1/products", params: { parameter => api_token }

        expect(response.status).to be_in([ 400, 401 ]), "?#{parameter}= answered #{response.status}"
        expect(json).not_to have_key("data")
      end

      get "/api/v1/products", params: { auth: { token: api_token } }
      expect(response).to have_http_status(:unauthorized)
    end

    it "applies to every data endpoint" do
      data_endpoints.each do |template|
        get path_for(template), params: { token: api_token }

        expect(response).to have_http_status(:bad_request), "#{template} answered #{response.status}"
        expect(json.dig("error", "code")).to eq("token_in_url")
      end
    end
  end

  describe "when no token is configured on the server" do
    before { allow(FeedSettings).to receive(:api_tokens).and_return([]) }

    it "answers 503 api_not_configured instead of opening the API" do
      get "/api/v1/products"

      expect_api_error(:service_unavailable, "api_not_configured")
      expect(json).not_to have_key("data")
    end

    it "answers 503 whatever Authorization header is sent" do
      [ "Bearer #{api_token}", "Bearer anything", "Bearer ", "Bearer", "" ].each do |header|
        get "/api/v1/products", headers: { "Authorization" => header }

        expect_api_error(:service_unavailable, "api_not_configured")
      end
    end

    it "closes every data endpoint" do
      data_endpoints.each do |template|
        get path_for(template), headers: api_headers

        expect(response).to have_http_status(:service_unavailable), "#{template} answered #{response.status}"
        expect(json).not_to have_key("data")
      end
    end
  end

  describe "when the configured token is blank" do
    it "treats an empty API_TOKEN and an empty API_TOKENS list as not configured" do
      with_env("API_TOKEN" => "   ", "API_TOKENS" => " , ,") do
        [ nil, "Bearer ", "Bearer    ", "Bearer ," ].each do |header|
          get "/api/v1/products", headers: header ? { "Authorization" => header } : {}

          expect_api_error(:service_unavailable, "api_not_configured")
        end
      end
    end
  end

  describe "every data endpoint" do
    it "is the complete list of routed API endpoints" do
      routed = Rails.application.routes.routes.filter_map do |route|
        controller = route.defaults[:controller].to_s
        next unless controller.start_with?("api/")
        next if %w[api/v1/openapi api/v1/errors].include?(controller)

        expect(route.verb).to eq("GET")
        route.path.spec.to_s.delete_suffix("(.:format)")
      end

      expect(routed).to match_array(data_endpoints)
    end

    data_endpoints.each do |template|
      describe "GET #{template}" do
        it "answers 401 without a token" do
          get path_for(template)

          expect_api_error(:unauthorized, "unauthorized")
          expect(response.headers["WWW-Authenticate"]).to be_present
        end

        it "answers 401 with a wrong token" do
          get path_for(template), headers: api_headers("wrong-token")

          expect_api_error(:unauthorized, "unauthorized")
        end

        it "answers 200 with the token" do
          get path_for(template), headers: api_headers

          expect(response).to have_http_status(:ok)
          expect(response.media_type).to eq("application/json")
          expect(json).to have_key("data")
        end
      end
    end

    it "does not reveal whether a product exists to an unauthenticated caller" do
      get "/api/v1/products/#{product.id}"
      known = [ response.status, response.body ]
      get "/api/v1/products/#{product.id + 1000}"

      expect([ response.status, response.body ]).to eq(known)
    end
  end

  describe "the token" do
    it "never appears in a response body or header" do
      requests = data_endpoints.flat_map do |template|
        [
          [ path_for(template), {}, api_headers ],
          [ path_for(template), { view: "full" }, api_headers ],
          [ path_for(template), {}, {} ],
          [ path_for(template), {}, api_headers("#{api_token}x") ],
          [ path_for(template), { token: api_token }, {} ],
          [ path_for(template), { api_key: api_token }, api_headers ]
        ]
      end
      requests += [
        [ "/api/v1/products", { q: api_token }, api_headers ],
        [ "/api/v1/products", { cursor: api_token }, api_headers ],
        [ "/api/v1/products/#{api_token}", {}, api_headers ],
        [ "/api/v1/unknown", { token: api_token }, api_headers ],
        [ "/api/v1/openapi.json", {}, api_headers ],
        [ "/api/v1/openapi.yaml", {}, api_headers ]
      ]

      requests.each do |path, params, headers|
        get path, params: params, headers: headers

        expect(response.body).not_to include(api_token), "#{path} #{params} echoed the token in its body"
        expect(response.headers.to_h.to_s).not_to include(api_token), "#{path} #{params} echoed the token in a header"
      end
    end

    it "does not appear when the API is not configured" do
      allow(FeedSettings).to receive(:api_tokens).and_return([])
      get "/api/v1/products", headers: api_headers

      expect(response.body).not_to include(api_token)
    end
  end

  describe "statelessness" do
    it "does not set a cookie" do
      get "/api/v1/products", headers: api_headers
      expect(response.headers["Set-Cookie"]).to be_blank

      get "/api/v1/products"
      expect(response.headers["Set-Cookie"]).to be_blank
    end

    it "is not opened by an admin session" do
      sign_in_admin
      get "/admin"
      expect(response).to have_http_status(:ok)

      data_endpoints.each do |template|
        get path_for(template)

        expect_api_error(:unauthorized, "unauthorized")
      end
    end
  end

  describe "rate limiting" do
    it "answers 429 rate_limited once the per-address limit of 600 requests a minute is exceeded" do
      allow(Rails.cache).to receive(:increment).and_return(601)

      get "/api/v1/products", headers: api_headers

      expect_api_error(:too_many_requests, "rate_limited")
      expect(json).not_to have_key("data")
      expect(Rails.cache).to have_received(:increment).with(a_string_including("127.0.0.1"), 1, expires_in: 1.minute)
    end

    it "also limits requests without a valid token" do
      allow(Rails.cache).to receive(:increment).and_return(601)

      get "/api/v1/products", headers: api_headers("wrong-token")

      expect_api_error(:too_many_requests, "rate_limited")
    end

    it "still serves the 600th request" do
      allow(Rails.cache).to receive(:increment).and_return(600)

      get "/api/v1/products", headers: api_headers

      expect(response).to have_http_status(:ok)
    end

    it "applies to every data endpoint" do
      allow(Rails.cache).to receive(:increment).and_return(601)

      data_endpoints.each do |template|
        get path_for(template), headers: api_headers

        expect(response).to have_http_status(:too_many_requests), "#{template} answered #{response.status}"
      end
    end
  end

  describe "an unknown /api path" do
    %w[
      /api/v1/nope
      /api/v1/products/1/unknown
      /api/v1/suppliers/fnc
      /api/v1/sync_runs/1
      /api/v2/products
      /api/anything/at/all
    ].each do |path|
      it "answers a JSON 404 not_found for GET #{path}" do
        get path, headers: api_headers

        expect_api_error(:not_found, "not_found")
      end
    end

    it "answers the same JSON 404 without a token" do
      get "/api/v1/nope"

      expect_api_error(:not_found, "not_found")
    end

    it "answers a JSON 404 for an unsupported openapi format" do
      get "/api/v1/openapi.xml"

      expect_api_error(:not_found, "not_found")
    end
  end

  describe "write requests" do
    it "are not routed: the API is read-only" do
      counts = -> { [ Supplier.count, Product.count, ProductChange.count, SyncRun.count ] }
      before_counts = counts.call

      %i[post put patch delete].each do |verb|
        [ "/api/v1/products", "/api/v1/products/#{product.id}", "/api/v1/suppliers", "/api/v1/sync_runs" ].each do |path|
          public_send(verb, path, params: { original_title: "changed" }, headers: api_headers)

          expect(response).to have_http_status(:not_found), "#{verb.upcase} #{path} answered #{response.status}"
          expect(json.dig("error", "code")).to eq("not_found")
        end
      end

      expect(counts.call).to eq(before_counts)
      expect(product.reload.original_title).to eq("Singularity Studio Messmer")
    end
  end
end
