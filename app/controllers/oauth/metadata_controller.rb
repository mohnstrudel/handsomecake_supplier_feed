module Oauth
  # Discovery documents. Public by necessity: a client reads them before it
  # holds any credential. They describe endpoints and capabilities and contain
  # no feed data and no secrets.
  class MetadataController < ActionController::API
    rate_limit to: 120, within: 1.minute, with: -> { head :too_many_requests }

    # OAuth 2.0 Protected Resource Metadata (RFC 9728) of the MCP endpoint.
    def protected_resource
      render json: FeedMcp.resource_metadata(request).to_h
    end

    # OAuth 2.0 Authorization Server Metadata (RFC 8414).
    def authorization_server
      issuer = FeedMcp.issuer(request)
      render json: {
        issuer: issuer,
        authorization_endpoint: "#{issuer}#{oauth_authorization_path}",
        token_endpoint: "#{issuer}#{oauth_token_path}",
        revocation_endpoint: "#{issuer}#{oauth_revoke_path}",
        scopes_supported: [ FeedMcp::SCOPE, FeedMcp::OFFLINE_SCOPE ],
        response_types_supported: %w[code],
        response_modes_supported: %w[query],
        grant_types_supported: %w[authorization_code refresh_token],
        code_challenge_methods_supported: %w[S256],
        token_endpoint_auth_methods_supported: %w[client_secret_basic client_secret_post none],
        revocation_endpoint_auth_methods_supported: %w[client_secret_basic client_secret_post none],
        resource_indicators_supported: true
      }
    end
  end
end
