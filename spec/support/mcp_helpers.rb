require "digest"
require "base64"

# Helpers for the OAuth flow and the MCP endpoint.
module McpHelpers
  REDIRECT_URI = "https://chatgpt.com/connector/oauth/test-callback".freeze
  MCP_URL = "https://www.example.com/mcp".freeze
  MCP_ACCEPT = "application/json, text/event-stream".freeze
  PROTOCOL_VERSION = "2025-06-18".freeze

  # A PKCE verifier and its S256 challenge.
  def pkce_pair
    verifier = SecureRandom.urlsafe_base64(48)
    [ verifier, Base64.urlsafe_encode64(Digest::SHA256.digest(verifier), padding: false) ]
  end

  def authorization_params(client, challenge:, **overrides)
    {
      client_id: client.uid, redirect_uri: REDIRECT_URI, response_type: "code", scope: "feed:read offline_access",
      state: "state-123", code_challenge: challenge, code_challenge_method: "S256", resource: MCP_URL
    }.merge(overrides)
  end

  # Runs the browser part of the flow as the signed-in administrator and
  # returns the authorization code from the redirect to the client.
  def obtain_authorization_code(client, challenge:, **overrides)
    post oauth_authorization_path, params: authorization_params(client, challenge: challenge, **overrides)
    expect(response).to have_http_status(:redirect), "expected a redirect to the client, got #{response.status}: #{response.body.truncate(300)}"
    Rack::Utils.parse_query(URI.parse(response.location).query).fetch("code")
  end

  def exchange_code(client, code:, verifier:, secret: client.plaintext_secret, **overrides)
    post oauth_token_path, params: {
      grant_type: "authorization_code", code: code, redirect_uri: REDIRECT_URI, code_verifier: verifier,
      client_id: client.uid, client_secret: secret, resource: MCP_URL
    }.merge(overrides).compact
  end

  def refresh(client, refresh_token, secret: client.plaintext_secret, **overrides)
    post oauth_token_path, params: {
      grant_type: "refresh_token", refresh_token: refresh_token, client_id: client.uid, client_secret: secret
    }.merge(overrides).compact
  end

  # An access token as the authorization server would have issued it; returns
  # the plaintext value the client holds (the database keeps a digest).
  def issue_access_token(client: create(:oauth_application), admin: create(:admin_user), scopes: "feed:read", expires_in: 3600, **attributes)
    Doorkeeper::AccessToken.create!(
      application: client, resource_owner_id: admin.id, scopes: scopes, expires_in: expires_in, use_refresh_token: true, **attributes
    ).plaintext_token
  end

  def mcp_headers(token, protocol_version: PROTOCOL_VERSION)
    headers = { "Accept" => MCP_ACCEPT, "Content-Type" => "application/json" }
    headers["Authorization"] = "Bearer #{token}" if token
    headers["MCP-Protocol-Version"] = protocol_version if protocol_version
    headers
  end

  def mcp_request(method, params = nil, token:, id: 1, headers: {})
    body = { jsonrpc: "2.0", id: id, method: method, params: params }.compact
    post "/mcp", params: body.to_json, headers: mcp_headers(token).merge(headers)
    response.body.present? ? JSON.parse(response.body) : nil
  end

  # Calls a tool and returns the JSON-RPC result ("content", "structuredContent", "isError").
  def call_tool(name, arguments = {}, token:)
    reply = mcp_request("tools/call", { name: name, arguments: arguments }, token: token)
    expect(response).to have_http_status(:ok), "tools/call answered #{response.status}: #{response.body.truncate(300)}"
    expect(reply).to include("result"), "expected a result, got #{reply.inspect.truncate(300)}"
    reply.fetch("result")
  end

  # The structured result of a successful tool call.
  def tool_data(name, arguments = {}, token:)
    result = call_tool(name, arguments, token: token)
    expect(result["isError"]).to be(false), "tool reported an error: #{result['content'].inspect}"
    result.fetch("structuredContent")
  end
end
