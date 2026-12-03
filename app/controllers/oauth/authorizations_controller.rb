module Oauth
  # The consent step of the authorization code flow. Doorkeeper validates the
  # request (client, redirect URI, scopes, PKCE method) and issues the code; this
  # subclass adds the application's look, a rate limit and two checks Doorkeeper
  # does not make: PKCE for confidential clients as well, and the resource
  # indicator.
  #
  # Only a signed-in administrator gets this far (resource_owner_authenticator
  # in config/initializers/doorkeeper.rb).
  class AuthorizationsController < Doorkeeper::AuthorizationsController
    include OauthResourceIndicator

    layout "admin_login"

    rate_limit to: 30, within: 1.minute,
               with: -> { render plain: "Too many requests. Try again in a minute.", status: :too_many_requests }

    before_action { response.set_header("Cache-Control", "no-store") }
    before_action :require_allowed_redirect_uri
    before_action :require_code_challenge, only: %i[new create]
    before_action :require_known_resource

    # After the consent form is posted the browser is redirected to the client.
    # Browsers apply form-action to that redirect too, so the allowed redirect
    # origins are added for these pages only.
    content_security_policy do |policy|
      policy.form_action :self, *RedirectPolicy.origins
    end

    private

    # Doorkeeper skips the consent page when a confidential client already
    # holds a token for the same administrator and scopes. Here a person
    # confirms every grant: a link alone must never hand out a code.
    def can_authorize_response?
      false
    end

    # Doorkeeper applies the host rule when a client is registered. Checking it
    # on every request as well makes OAUTH_REDIRECT_HOSTS authoritative: a host
    # removed from the setting stops working at once.
    def require_allowed_redirect_uri
      target = params[:redirect_uri]
      return if target.blank? || (target.is_a?(String) && RedirectPolicy.allowed?(target))

      refuse("The redirect URI is not on a host this server allows.")
    end

    def require_code_challenge
      return if params[:code_challenge].present?

      refuse("A code_challenge is required: this server only accepts the authorization code flow with PKCE (S256).")
    end

    def require_known_resource
      refuse(INVALID_TARGET) unless known_resource?
    end

    # Shown to the administrator. Never a redirect: the request is not trusted yet.
    def refuse(message)
      render :error, locals: { message: message }, status: :bad_request
    end
  end
end
