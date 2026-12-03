# The MCP endpoint (Streamable HTTP, stateless): every POST is one JSON-RPC
# request answered with one JSON document. No session, no open stream, nothing
# kept in memory between requests, so one web dyno with a few threads is enough.
#
# The transport of the official SDK does the protocol work, including the
# bearer check on every request: a missing, expired or revoked token is
# answered with 401 and a pointer to the OAuth metadata, a token without the
# feed scope with 403.
class McpController < ActionController::API
  PARSE_ERROR = { jsonrpc: "2.0", id: nil, error: { code: -32_700, message: "Parse error" } }.freeze

  rate_limit to: 300, within: 1.minute, by: -> { request.remote_ip },
             with: -> { render json: { jsonrpc: "2.0", id: nil, error: { code: -32_000, message: "Too many requests. Retry in a minute." } }, status: :too_many_requests }

  # Rails parses a JSON body before the action runs; a malformed one is the
  # client's protocol error, not a server error.
  rescue_from ActionDispatch::Http::Parameters::ParseError do
    render json: PARSE_ERROR, status: :bad_request
  end

  def handle
    status, headers, body = transport.handle_request(request)
    headers.each { |name, value| response.set_header(name, value) }
    response.set_header("Cache-Control", "no-store")
    payload = Array(body).join

    if payload.empty?
      head status
    else
      render body: payload, status: status, content_type: headers["content-type"] || "application/json"
    end
  end

  private

  def transport
    MCP::Server::Transports::StreamableHTTPTransport.new(
      FeedMcp::Server.build,
      stateless: true,
      enable_json_response: true,
      serve_subscriptions_listen: false,
      # Which hostnames reach the application at all is decided before this
      # point (APP_HOST). The Origin check stays: browsers on other sites are refused.
      allowed_hosts: [ request.host ],
      allowed_origins: FeedSettings.mcp_allowed_origins,
      token_verifier: FeedMcp::TokenVerifier.new(request),
      required_scopes: [ FeedMcp::SCOPE ],
      resource_metadata: FeedMcp.resource_metadata(request)
    )
  end
end
