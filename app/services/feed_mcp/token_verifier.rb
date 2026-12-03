module FeedMcp
  # Resolves the bearer token of an MCP request to the access token this
  # application issued. Tokens are opaque and stored as digests, so every
  # request is checked against the database: a revoked or expired token stops
  # working at once.
  class TokenVerifier
    LAST_USED_RESOLUTION = 1.minute

    def initialize(request)
      @request = request
    end

    # The contract of MCP::Server::OAuth::TokenVerifier. Messages reach the
    # WWW-Authenticate header and therefore never contain token material.
    def verify(token)
      record = Doorkeeper::AccessToken.by_token(token)
      raise MCP::Server::OAuth::InvalidTokenError, "The access token is invalid, expired or revoked" unless record&.accessible?

      # A refresh token stays usable until the client shows that it received
      # its replacement. Using the new access token here is that proof.
      record.revoke_previous_refresh_token!
      note_use(record)
      MCP::Server::OAuth::AccessToken.new(
        token: token,
        client_id: record.application&.uid,
        scopes: record.scopes.to_a,
        expires_at: record.expires_in && (record.created_at + record.expires_in).to_i,
        subject: record.resource_owner_id.to_s,
        issuer: FeedMcp.issuer(@request),
        resource: FeedMcp.resource(@request)
      )
    end

    private

    # Shown on the "Connected apps" page. The only thing an MCP request writes.
    def note_use(record)
      return if record.last_used_at && record.last_used_at > LAST_USED_RESOLUTION.ago

      record.update_column(:last_used_at, Time.current)
    end
  end
end
