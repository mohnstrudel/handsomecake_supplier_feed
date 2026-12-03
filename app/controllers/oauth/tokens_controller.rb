module Oauth
  # Token endpoint (code exchange, refresh) and revocation. All of the protocol
  # work is Doorkeeper's; this subclass adds a rate limit and the resource
  # indicator check.
  class TokensController < Doorkeeper::TokensController
    include OauthResourceIndicator

    rate_limit to: 60, within: 1.minute,
               with: -> { render json: { error: "temporarily_unavailable", error_description: "Too many requests. Retry in a minute." }, status: :too_many_requests }

    before_action :require_known_resource, only: :create

    private

    def require_known_resource
      return if known_resource?

      response.set_header("Cache-Control", "no-store")
      render json: { error: "invalid_target", error_description: INVALID_TARGET }, status: :bad_request
    end
  end
end
