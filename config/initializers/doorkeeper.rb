# OAuth 2.1 authorization server for the MCP endpoint (see docs/MCP.md).
#
# Deliberately narrow: one grant (authorization code with PKCE, plus refresh
# tokens), one scope that grants access, clients that only an administrator can
# register, and consent that only a signed-in administrator can give. There is
# no dynamic client registration and no way to obtain a token without a person.
Doorkeeper.configure do
  orm :active_record

  # Doorkeeper's HTML controllers build on the application's own base
  # controller, which brings the administrator session.
  base_controller "ApplicationController"

  # The resource owner is the signed-in administrator. Anyone else is sent to
  # the admin login and returns to the consent page afterwards.
  resource_owner_authenticator do
    if current_admin_session
      current_admin_session.touch_activity!
      current_admin
    else
      session[:admin_return_to] = request.fullpath if request.get?
      redirect_to admin_login_path, alert: "Sign in to connect the app."
      nil
    end
  end

  grant_flows %w[authorization_code]
  # PKCE with S256 for every client. Public clients are covered by force_pkce;
  # Oauth::AuthorizationsController demands the challenge from confidential ones too.
  force_pkce
  pkce_code_challenge_methods %w[S256]

  # FeedMcp::SCOPE and FeedMcp::OFFLINE_SCOPE, spelled out because application
  # code is not loaded yet when initializers run.
  default_scopes "feed:read"
  optional_scopes "offline_access"
  enforce_configured_scopes

  authorization_code_expires_in 5.minutes
  access_token_expires_in 1.hour
  # Refresh tokens do not expire by age: an unattended daily client must be able
  # to come back. Each use replaces the refresh token; access ends when an
  # administrator revokes it, changes their password or is deleted.
  use_refresh_token

  # Only digests of tokens, codes and client secrets reach the database.
  hash_token_secrets
  hash_application_secrets

  # Tokens in the Authorization header only, never in a URL or a form body.
  access_token_methods :from_bearer_authorization
  client_credentials :from_basic, :from_params

  # Redirect targets are limited to https URLs on the configured hosts
  # (OAUTH_REDIRECT_HOSTS). Doorkeeper applies this when a client is registered;
  # Oauth::AuthorizationsController applies it again on every request.
  force_ssl_in_redirect_uri true
  forbid_redirect_uri { |uri| !Oauth::RedirectPolicy.allowed?(uri) }

  # Consent is asked for every time (see also Oauth::AuthorizationsController).
  # A request with an unknown client or redirect URI is answered with an error
  # page; other errors go back to the client's registered redirect URI.
  skip_authorization { false }
  handle_auth_errors :render

  # The MCP endpoint checks tokens in the database itself.
  allow_token_introspection false

  realm "supplier-feed"
end
