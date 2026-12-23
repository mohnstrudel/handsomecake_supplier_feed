require "rails_helper"

# The MCP endpoint as a client speaks to it: one JSON-RPC request per POST,
# one JSON document back, a bearer token on every request.
RSpec.describe "MCP endpoint", type: :request do
  let(:token) { issue_access_token }

  before { https! }

  describe "a complete session" do
    it "initializes, lists the tools and calls one" do
      create(:fnc_supplier)

      reply = mcp_request("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "spec", version: "1" } },
                          token: token, headers: { "MCP-Protocol-Version" => nil }.compact)
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("application/json")
      expect(reply["result"]).to include("protocolVersion" => "2025-06-18", "capabilities" => { "tools" => {} })
      expect(reply["result"]["serverInfo"]).to include("name" => "handsomecake-supplier-feed", "title" => "HandsomeCake Supplier Feed")
      expect(reply["result"]["instructions"]).to include("list_product_changes")

      post "/mcp", params: { jsonrpc: "2.0", method: "notifications/initialized" }.to_json, headers: mcp_headers(token)
      expect(response).to have_http_status(:accepted)
      expect(response.body).to be_empty

      tools = mcp_request("tools/list", token: token, id: 2)["result"]["tools"]
      expect(tools.map { |tool| tool["name"] }).to eq(%w[list_product_changes get_product get_sync_status])

      result = mcp_request("tools/call", { name: "get_sync_status", arguments: {} }, token: token, id: 3)["result"]
      expect(result["isError"]).to be(false)
      expect(result["structuredContent"]["suppliers"].first).to include("supplier" => "fnc")
      expect(JSON.parse(result["content"].first["text"])).to eq(result["structuredContent"])
    end

    it "is stateless: no session is issued and none is needed" do
      mcp_request("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "spec", version: "1" } }, token: token)
      expect(response.headers.keys.map(&:downcase)).not_to include("mcp-session-id")

      # A tool call without a preceding handshake in the same connection.
      expect(mcp_request("tools/list", token: token)).to include("result")
      expect(response.headers["Cache-Control"]).to eq("no-store")
    end

    it "agrees on the protocol revisions clients use" do
      %w[2025-03-26 2025-06-18 2025-11-25].each do |version|
        reply = mcp_request("initialize", { protocolVersion: version, capabilities: {}, clientInfo: { name: "spec", version: "1" } }, token: token)
        expect(reply["result"]["protocolVersion"]).to eq(version)
      end
    end

    it "serves the stateless 2026-07-28 revision, in which every request carries its own context" do
      create(:fnc_supplier)
      meta = {
        "io.modelcontextprotocol/protocolVersion" => "2026-07-28",
        "io.modelcontextprotocol/clientInfo" => { name: "spec", version: "1" },
        "io.modelcontextprotocol/clientCapabilities" => {}
      }
      modern = { "MCP-Protocol-Version" => "2026-07-28" }

      discovery = mcp_request("server/discover", { _meta: meta }, token: token, headers: modern.merge("Mcp-Method" => "server/discover"))
      expect(discovery["result"]).to include("supportedVersions" => [ "2026-07-28" ], "capabilities" => { "tools" => {} })

      listing = mcp_request("tools/list", { _meta: meta }, token: token, headers: modern.merge("Mcp-Method" => "tools/list"))
      expect(listing["result"]["tools"].size).to eq(3)

      call = mcp_request("tools/call", { name: "get_sync_status", arguments: {}, _meta: meta }, token: token,
                                                                                                headers: modern.merge("Mcp-Method" => "tools/call", "Mcp-Name" => "get_sync_status"))
      expect(response.media_type).to eq("application/json")
      expect(call["result"]["structuredContent"]["suppliers"].first).to include("supplier" => "fnc")
    end

    it "answers ping" do
      expect(mcp_request("ping", token: token)).to include("result" => {})
    end
  end

  describe "the tools it announces" do
    let(:tools) { mcp_request("tools/list", token: token)["result"]["tools"] }

    it "marks every tool as read-only, so that a client does not ask the user to confirm a read" do
      tools.each do |tool|
        expect(tool["annotations"]).to include("readOnlyHint" => true, "destructiveHint" => false, "idempotentHint" => true, "openWorldHint" => false), tool["name"]
      end
    end

    it "describes arguments and results of every tool with a schema" do
      tools.each do |tool|
        expect(tool["title"]).to be_present
        expect(tool["description"].length).to be > 80
        expect(tool["inputSchema"]).to include("type" => "object", "additionalProperties" => false), tool["name"]
        expect(tool["outputSchema"]).to include("type" => "object"), tool["name"]
        expect(tool["outputSchema"]["required"]).to be_present
      end
    end

    # #114: a client must not take the date for the supplier's publication date.
    it "announces the date of the first picture in both product tools, as what it is" do
      schemas = tools.to_h { |tool| [ tool["name"], tool["outputSchema"]["properties"] ] }
      products = [ schemas.dig("get_product", "product"), schemas.dig("list_product_changes", "products", "items") ]

      products.each do |product|
        expect(product["properties"]["first_picture_at"]).to match(
          "type" => %w[string null], "format" => "date-time", "description" => a_string_including("Not a publication date", "Null when no address says it")
        )
      end
    end

    it "offers nothing that writes, synchronises or fetches" do
      names = tools.map { |tool| tool["name"] }
      expect(names).to all(match(/\A(list|get)_/))
      expect(FeedMcp::Server::TOOLS.map(&:tool_name)).to eq(names)
    end

    it "has no prompts, resources or other capabilities" do
      %w[prompts/list resources/list resources/templates/list].each do |method|
        expect(mcp_request(method, token: token)).to include("error"), method
      end
    end
  end

  describe "requests it does not serve" do
    it "has no stream to open" do
      get "/mcp", headers: mcp_headers(token)

      expect(response).to have_http_status(:method_not_allowed)
    end

    it "answers malformed JSON with a JSON-RPC parse error" do
      post "/mcp", params: "{not json", headers: mcp_headers(token)

      expect(response).to have_http_status(:bad_request)
      expect(json["error"]).to include("code" => -32_700)
    end

    it "reports an unknown method and an unknown tool as errors" do
      expect(mcp_request("feed/destroy", token: token)["error"]).to include("code" => -32_601)
      expect(mcp_request("tools/call", { name: "delete_product", arguments: { id: 1 } }, token: token)).to include("error")
    end

    it "names the supported revisions when a client asks for one it does not know" do
      reply = mcp_request("tools/list", token: token, headers: { "MCP-Protocol-Version" => "2099-01-01" })

      expect(response).to have_http_status(:bad_request)
      expect(reply["error"]["data"]).to include("supported" => [ "2026-07-28" ])
    end

    it "refuses a browser on another site and accepts the configured origins" do
      mcp_request("tools/list", token: token, headers: { "Origin" => "https://evil.example" })
      expect(response).to have_http_status(:forbidden)

      mcp_request("tools/list", token: token, headers: { "Origin" => "https://chatgpt.com" })
      expect(response).to have_http_status(:ok)

      mcp_request("tools/list", token: token, headers: { "Origin" => "https://www.example.com" })
      expect(response).to have_http_status(:ok)
    end

    it "is rate limited per address" do
      allow(Rails.cache).to receive(:increment).and_return(301)

      reply = mcp_request("tools/list", token: token)

      expect(response).to have_http_status(:too_many_requests)
      expect(reply["error"]["message"]).to include("Too many requests")
      expect(reply).not_to have_key("result")
    end
  end

  describe "authentication" do
    def expect_challenge(error: nil)
      expect(response).to have_http_status(:unauthorized)
      challenge = response.headers["WWW-Authenticate"]
      expect(challenge).to start_with("Bearer ")
      expect(challenge).to include('resource_metadata="https://www.example.com/.well-known/oauth-protected-resource/mcp"')
      expect(challenge).to include(%(error="#{error}")) if error
      expect(response.body).not_to include("tools")
    end

    it "answers a request without a token with 401 and a pointer to the OAuth metadata" do
      mcp_request("tools/list", token: nil)

      expect_challenge
      expect(response.headers["WWW-Authenticate"]).to include('scope="feed:read"')
    end

    it "rejects a token it did not issue" do
      mcp_request("tools/list", token: "not-a-token-0123456789")

      expect_challenge(error: "invalid_token")
    end

    it "rejects an expired access token" do
      token
      travel 61.minutes do
        mcp_request("tools/list", token: token)
        expect_challenge(error: "invalid_token")
      end
    end

    it "accepts a token until the minute it expires" do
      token
      travel 59.minutes do
        expect(mcp_request("tools/list", token: token)).to include("result")
      end
    end

    it "rejects a revoked token at once" do
      expect(mcp_request("tools/list", token: token)).to include("result")
      Doorkeeper::AccessToken.last.revoke

      mcp_request("tools/list", token: token)
      expect_challenge(error: "invalid_token")
    end

    it "rejects a token without the feed scope with 403" do
      narrow = issue_access_token(scopes: "offline_access")

      mcp_request("tools/call", { name: "get_sync_status", arguments: {} }, token: narrow)

      expect(response).to have_http_status(:forbidden)
      expect(response.headers["WWW-Authenticate"]).to include('error="insufficient_scope"').and include('scope="feed:read"')
      expect(response.body).not_to include("suppliers")
    end

    it "ends when the administrator who granted it changes their password" do
      admin = create(:admin_user)
      granted = issue_access_token(admin: admin)
      expect(mcp_request("tools/list", token: granted)).to include("result")

      admin.update!(password: "another-long-passphrase-2026")

      mcp_request("tools/list", token: granted)
      expect_challenge(error: "invalid_token")
    end

    it "ends when the administrator who granted it is deleted" do
      admin = create(:admin_user)
      granted = issue_access_token(admin: admin)

      admin.destroy!

      mcp_request("tools/list", token: granted)
      expect_challenge(error: "invalid_token")
    end

    it "is separate from the REST API token, in both directions" do
      mcp_request("tools/list", token: api_token)
      expect_challenge(error: "invalid_token")

      get "/api/v1/products", headers: api_headers(token)
      expect(response).to have_http_status(:unauthorized)
      get "/feed.json", headers: api_headers(token)
      expect(response).to have_http_status(:unauthorized)
    end

    it "records when the access was last used, and nothing else about the request" do
      freeze_time do
        mcp_request("tools/list", token: token)
        expect(Doorkeeper::AccessToken.last.last_used_at).to eq(Time.current)
      end
    end
  end

  describe "what reaches the log" do
    it "names the tool and the client, never the token" do
      create(:fnc_supplier)
      log = StringIO.new
      logger = ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new(log))
      allow(Rails).to receive(:logger).and_return(logger)

      call_tool("get_sync_status", {}, token: token)

      expect(log.string).to include('"event":"mcp.tool_call"').and include('"tool":"get_sync_status"')
      expect(log.string).not_to include(token)
    end
  end
end
