require "rails_helper"

# What an MCP client reads before it holds any credential.
RSpec.describe "OAuth discovery documents", type: :request do
  before { https! }

  describe "GET /.well-known/oauth-protected-resource" do
    it "describes the MCP endpoint and names this application as its authorization server" do
      get "/.well-known/oauth-protected-resource/mcp"

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("application/json")
      expect(json).to include(
        "resource" => "https://www.example.com/mcp",
        "authorization_servers" => [ "https://www.example.com" ],
        "scopes_supported" => [ "feed:read" ],
        "bearer_methods_supported" => [ "header" ]
      )
    end

    it "is served at the root well-known path as well" do
      get "/.well-known/oauth-protected-resource"

      expect(json["resource"]).to eq("https://www.example.com/mcp")
    end

    it "follows the hostname of the request instead of a configured one" do
      host! "feed.handsomecake.example"
      get "/.well-known/oauth-protected-resource/mcp"

      expect(json).to include("resource" => "https://feed.handsomecake.example/mcp", "authorization_servers" => [ "https://feed.handsomecake.example" ])
    end

    it "does not describe other paths" do
      get "/.well-known/oauth-protected-resource/api/v1"

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET /.well-known/oauth-authorization-server" do
    before { get "/.well-known/oauth-authorization-server" }

    it "announces the endpoints of the authorization code flow" do
      expect(response).to have_http_status(:ok)
      expect(json).to include(
        "issuer" => "https://www.example.com",
        "authorization_endpoint" => "https://www.example.com/oauth/authorize",
        "token_endpoint" => "https://www.example.com/oauth/token",
        "revocation_endpoint" => "https://www.example.com/oauth/revoke"
      )
    end

    it "announces PKCE with S256, refresh tokens and nothing more permissive" do
      expect(json).to include(
        "response_types_supported" => [ "code" ],
        "grant_types_supported" => %w[authorization_code refresh_token],
        "code_challenge_methods_supported" => [ "S256" ],
        "scopes_supported" => %w[feed:read offline_access]
      )
    end

    it "offers no registration endpoint and no client metadata documents" do
      expect(json.keys).not_to include("registration_endpoint", "client_id_metadata_document_supported")
    end

    it "matches what the authorization server is configured to do" do
      config = Doorkeeper.config
      expect(config.default_scopes.to_a + config.optional_scopes.to_a).to eq([ FeedMcp::SCOPE, FeedMcp::OFFLINE_SCOPE ])
      expect(config.pkce_code_challenge_methods_supported).to eq(json["code_challenge_methods_supported"])
      expect(config.authorization_response_types).to eq(json["response_types_supported"])
      expect(config.token_grant_types).to match_array(json["grant_types_supported"])
    end
  end

  it "contains no feed data and no secrets, and needs no authentication" do
    create(:product, :published, original_title: "Secret Product Title")
    client = create(:oauth_application)

    bodies = [ "/.well-known/oauth-protected-resource", "/.well-known/oauth-authorization-server" ].map do |path|
      get path
      expect(response).to have_http_status(:ok)
      response.body
    end.join

    expect(bodies).not_to include("Secret Product Title")
    expect(bodies).not_to include(client.uid)
    expect(bodies).not_to include(ENV.fetch("API_TOKEN"))
  end
end
