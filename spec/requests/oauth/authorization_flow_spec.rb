require "rails_helper"

# The OAuth 2.1 authorization code flow as an MCP client such as ChatGPT runs
# it: discovery, consent by a signed-in administrator, code exchange with PKCE,
# refresh. Everything here runs against the real endpoints, without a network.
RSpec.describe "OAuth authorization flow", type: :request do
  let(:client) { create(:oauth_application) }
  let(:admin) { create(:admin_user, password: AdminHelpers::ADMIN_PASSWORD) }
  let(:pkce) { pkce_pair }
  let(:verifier) { pkce.first }
  let(:challenge) { pkce.last }

  before { https! }

  def token_response = JSON.parse(response.body)

  describe "consent" do
    it "sends a visitor who is not signed in to the admin login and back to the consent page afterwards" do
      get oauth_authorization_path, params: authorization_params(client, challenge: challenge)
      expect(response).to redirect_to(admin_login_path)

      post admin_login_path, params: { email: admin.email, password: AdminHelpers::ADMIN_PASSWORD }
      expect(response.location).to start_with("https://www.example.com/oauth/authorize?")
      follow_redirect!
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Connect ChatGPT?").and include("Allow access")
    end

    it "grants nothing to a visitor who is not signed in, whatever they post" do
      expect { post oauth_authorization_path, params: authorization_params(client, challenge: challenge) }
        .not_to change(Doorkeeper::AccessGrant, :count)
      expect(response).to redirect_to(admin_login_path)
    end

    context "as a signed-in administrator" do
      before { sign_in_admin(admin) }

      it "shows what the app may do and where the browser returns to" do
        get oauth_authorization_path, params: authorization_params(client, challenge: challenge)

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("read products, prices, variants, image URLs")
        expect(response.body).to include(McpHelpers::REDIRECT_URI).and include(admin.email)
        expect(response.headers["Cache-Control"]).to eq("no-store")
      end

      it "asks for consent every time, also when the app was connected before" do
        issue_access_token(client: client, admin: admin, scopes: "feed:read offline_access")

        expect { get oauth_authorization_path, params: authorization_params(client, challenge: challenge) }
          .not_to change(Doorkeeper::AccessGrant, :count)
        expect(response.body).to include("Allow access")
      end

      it "lets the browser follow the redirect to the client after the form is posted" do
        get oauth_authorization_path, params: authorization_params(client, challenge: challenge)

        policy = response.headers["Content-Security-Policy"]
        expect(policy).to match(/form-action 'self' https:\/\/chatgpt\.com(;|\z)/)
        # The rest of the application's policy stays in force: the page cannot be framed.
        expect(policy).to include("frame-ancestors 'none'").and include("default-src 'self'")
        # Loaded as a document of its own, so that this policy is the one the browser applies.
        expect(response.body).to include('<meta name="turbo-visit-control" content="reload">')
      end

      it "keeps the stricter policy on every other page" do
        get admin_root_path

        expect(response.headers["Content-Security-Policy"]).to match(/form-action 'self'(;|\z)/)
      end

      context "with request forgery protection, as in production" do
        # Switched on after the administrator signed in (the outer before block).
        before { ActionController::Base.allow_forgery_protection = true }
        after { ActionController::Base.allow_forgery_protection = false }

        it "does not grant access to a form another site submits on the administrator's behalf" do
          expect { post oauth_authorization_path, params: authorization_params(client, challenge: challenge) }
            .not_to change(Doorkeeper::AccessGrant, :count)
          expect(response).to have_http_status(:unprocessable_content)

          expect { post oauth_authorization_path, params: authorization_params(client, challenge: challenge).merge(authenticity_token: "forged") }
            .not_to change(Doorkeeper::AccessGrant, :count)
        end

        it "grants access with the token of the consent form" do
          get oauth_authorization_path, params: authorization_params(client, challenge: challenge)
          authenticity_token = response.body[/name="authenticity_token" value="([^"]+)"/, 1]
          expect(authenticity_token).to be_present

          expect { post oauth_authorization_path, params: authorization_params(client, challenge: challenge).merge(authenticity_token: authenticity_token) }
            .to change(Doorkeeper::AccessGrant, :count).by(1)
          expect(response.location).to start_with(McpHelpers::REDIRECT_URI)
        end

        it "does not ask machine clients for a forgery token at the token endpoint" do
          Doorkeeper::AccessToken.create!(application: client, resource_owner_id: admin.id, scopes: "feed:read", expires_in: 3600, use_refresh_token: true).then do |record|
            refresh(client, record.plaintext_refresh_token)
          end

          expect(response).to have_http_status(:ok)
        end
      end

      it "redirects to the client with a single-use code and the unchanged state" do
        post oauth_authorization_path, params: authorization_params(client, challenge: challenge)

        target = URI.parse(response.location)
        query = Rack::Utils.parse_query(target.query)
        expect("#{target.scheme}://#{target.host}#{target.path}").to eq(McpHelpers::REDIRECT_URI)
        expect(query).to include("state" => "state-123")
        expect(query["code"]).to be_present
      end

      it "stores only a digest of the authorization code" do
        code = obtain_authorization_code(client, challenge: challenge)

        grant = Doorkeeper::AccessGrant.last
        expect(grant.token).not_to eq(code)
        expect(grant.token).to eq(Digest::SHA256.hexdigest(code))
        expect(grant).to have_attributes(resource_owner_id: admin.id, code_challenge: challenge, code_challenge_method: "S256")
      end

      it "returns to the client with access_denied when the administrator declines" do
        expect { delete oauth_authorization_path, params: authorization_params(client, challenge: challenge) }
          .not_to change(Doorkeeper::AccessGrant, :count)

        expect(response.location).to start_with(McpHelpers::REDIRECT_URI)
        expect(Rack::Utils.parse_query(URI.parse(response.location).query)).to include("error" => "access_denied", "state" => "state-123")
      end
    end
  end

  describe "requests that are refused before anything is granted" do
    before { sign_in_admin(admin) }

    def refused(**overrides)
      expect { yield authorization_params(client, challenge: challenge, **overrides) }.not_to change(Doorkeeper::AccessGrant, :count)
      # Shown to the administrator; the browser is never sent anywhere.
      expect(response).not_to have_http_status(:redirect)
      expect(response.status).to be_between(400, 499)
    end

    it "refuses a redirect URI that is not registered for the client" do
      refused(redirect_uri: "https://chatgpt.com/connector/oauth/another-callback") { |params| get oauth_authorization_path, params: params }
      refused(redirect_uri: "https://chatgpt.com/connector/oauth/another-callback") { |params| post oauth_authorization_path, params: params }
    end

    it "shows the administrator which callback URL the app used, so that it can be registered" do
      get oauth_authorization_path, params: authorization_params(client, challenge: challenge).merge(redirect_uri: "https://chatgpt.com/connector/oauth/another-callback")

      expect(response.body).to include("https://chatgpt.com/connector/oauth/another-callback")
    end

    it "does not repeat a callback URL on a host that is not allowed" do
      get oauth_authorization_path, params: authorization_params(client, challenge: challenge).merge(redirect_uri: "https://attacker.example/callback")

      expect(response).to have_http_status(:bad_request)
      expect(response.body).not_to include("attacker.example")
    end

    it "refuses a redirect URI on a host that is not allowed, even for a client that has it stored" do
      client.update_column(:redirect_uri, "https://attacker.example/callback")

      refused(redirect_uri: "https://attacker.example/callback") { |params| get oauth_authorization_path, params: params }
      refused(redirect_uri: "https://attacker.example/callback") { |params| post oauth_authorization_path, params: params }
      refused(redirect_uri: "https://attacker.example/callback") { |params| delete oauth_authorization_path, params: params }
    end

    it "refuses an unknown client" do
      refused(client_id: "not-a-registered-client") { |params| get oauth_authorization_path, params: params }
      expect(response.body).to include("could not be connected")
    end

    it "refuses a request without PKCE" do
      refused(code_challenge: nil, code_challenge_method: nil) { |params| get oauth_authorization_path, params: params.compact }
      expect(response.body).to include("PKCE")
      refused(code_challenge: nil, code_challenge_method: nil) { |params| post oauth_authorization_path, params: params.compact }
    end

    # The client and its redirect URI are valid here, so the error is reported
    # to the client at that registered URI (RFC 6749, section 4.1.2.1).
    def reported_to_client(error, **overrides)
      [ :get, :post ].each do |verb|
        expect { public_send(verb, oauth_authorization_path, params: authorization_params(client, challenge: challenge, **overrides)) }
          .not_to change(Doorkeeper::AccessGrant, :count)
        if response.redirect?
          target = URI.parse(response.location)
          expect("#{target.scheme}://#{target.host}#{target.path}").to eq(McpHelpers::REDIRECT_URI)
          # An error of the implicit flow is reported in the fragment, as that flow prescribes.
          query = Rack::Utils.parse_query(target.query || target.fragment)
          expect(query).to include("error" => error)
          expect(query).not_to include("code")
        else
          expect(response.status).to be_between(400, 499)
        end
      end
    end

    it "refuses the plain PKCE method" do
      reported_to_client("invalid_code_challenge_method", code_challenge_method: "plain")
    end

    it "refuses a scope the server does not know" do
      reported_to_client("invalid_scope", scope: "feed:read admin")
    end

    it "refuses the implicit flow" do
      reported_to_client("unsupported_response_type", response_type: "token")
    end

    it "refuses a request for a different resource" do
      refused(resource: "https://other.example/mcp") { |params| get oauth_authorization_path, params: params }
      expect(response.body).to include("not served by this authorization server")
      refused(resource: "https://other.example/mcp") { |params| post oauth_authorization_path, params: params }
    end
  end

  describe "code exchange" do
    before { sign_in_admin(admin) }

    let(:code) { obtain_authorization_code(client, challenge: challenge) }

    it "issues a short-lived access token and a refresh token for the granted scopes" do
      exchange_code(client, code: code, verifier: verifier)

      expect(response).to have_http_status(:ok)
      expect(token_response).to include("token_type" => "Bearer", "expires_in" => 3600, "scope" => "feed:read offline_access")
      expect(token_response["access_token"]).to be_present
      expect(token_response["refresh_token"]).to be_present
      expect(response.headers["Cache-Control"]).to include("no-store")
    end

    it "stores only digests of the tokens" do
      exchange_code(client, code: code, verifier: verifier)

      record = Doorkeeper::AccessToken.last
      expect(record.token).to eq(Digest::SHA256.hexdigest(token_response["access_token"]))
      expect(record.refresh_token).to eq(Digest::SHA256.hexdigest(token_response["refresh_token"]))
      expect(record.resource_owner_id).to eq(admin.id)
    end

    it "accepts the client secret in the Authorization header as well" do
      post oauth_token_path,
           params: { grant_type: "authorization_code", code: code, redirect_uri: McpHelpers::REDIRECT_URI, code_verifier: verifier },
           headers: { "Authorization" => ActionController::HttpAuthentication::Basic.encode_credentials(client.uid, client.plaintext_secret) }

      expect(response).to have_http_status(:ok)
      expect(token_response["access_token"]).to be_present
    end

    it "accepts a code only once" do
      exchange_code(client, code: code, verifier: verifier)
      exchange_code(client, code: code, verifier: verifier)

      expect(response).to have_http_status(:bad_request)
      expect(token_response).to include("error" => "invalid_grant")
    end

    it "rejects a wrong or missing PKCE verifier" do
      exchange_code(client, code: code, verifier: "a-different-verifier-that-is-long-enough-0123456789")
      expect(token_response).to include("error" => "invalid_grant")

      exchange_code(client, code: obtain_authorization_code(client, challenge: challenge), verifier: nil)
      expect(response).to have_http_status(:bad_request)
      expect(token_response["access_token"]).to be_nil
    end

    it "rejects a wrong client secret" do
      exchange_code(client, code: code, verifier: verifier, secret: "not-the-secret")

      expect(response).to have_http_status(:unauthorized)
      expect(token_response).to include("error" => "invalid_client")
    end

    it "rejects a confidential client that does not present its secret" do
      exchange_code(client, code: code, verifier: verifier, secret: nil)

      expect(response).to have_http_status(:unauthorized)
      expect(token_response).to include("error" => "invalid_client")
      expect(Doorkeeper::AccessToken.count).to eq(0)
    end

    it "rejects a redirect URI that differs from the one the code was issued for" do
      exchange_code(client, code: code, verifier: verifier, redirect_uri: "https://chatgpt.com/connector/oauth/another-callback")

      expect(token_response).to include("error" => "invalid_grant")
    end

    it "rejects an expired code" do
      code
      travel 6.minutes do
        exchange_code(client, code: code, verifier: verifier)
        expect(token_response).to include("error" => "invalid_grant")
      end
    end

    it "rejects a request for a different resource" do
      exchange_code(client, code: code, verifier: verifier, resource: "https://other.example/mcp")

      expect(response).to have_http_status(:bad_request)
      expect(token_response).to include("error" => "invalid_target")
      expect(Doorkeeper::AccessToken.count).to eq(0)
    end

    it "does not offer other grants" do
      post oauth_token_path, params: { grant_type: "client_credentials", client_id: client.uid, client_secret: client.plaintext_secret }
      expect(token_response["access_token"]).to be_nil
      expect(response.status).to be_between(400, 499)

      post oauth_token_path, params: { grant_type: "password", username: admin.email, password: AdminHelpers::ADMIN_PASSWORD, client_id: client.uid, client_secret: client.plaintext_secret }
      expect(token_response["access_token"]).to be_nil
      expect(Doorkeeper::AccessToken.count).to eq(0)
    end

    context "with a public client" do
      let(:client) { create(:oauth_application, :public) }

      it "issues tokens with PKCE alone" do
        exchange_code(client, code: code, verifier: verifier, secret: nil)

        expect(response).to have_http_status(:ok)
        expect(token_response["access_token"]).to be_present
      end
    end
  end

  describe "refresh" do
    before { sign_in_admin(admin) }

    let(:tokens) do
      exchange_code(client, code: obtain_authorization_code(client, challenge: challenge), verifier: verifier)
      token_response
    end

    it "returns a new access token and a new refresh token" do
      first = tokens
      refresh(client, first["refresh_token"])

      expect(response).to have_http_status(:ok)
      expect(token_response["access_token"]).to be_present
      expect(token_response["access_token"]).not_to eq(first["access_token"])
      expect(token_response["refresh_token"]).not_to eq(first["refresh_token"])
      expect(token_response).to include("expires_in" => 3600, "scope" => "feed:read offline_access")
    end

    it "keeps working long after the access token expired, as an unattended daily client needs" do
      first = tokens
      travel 45.days do
        refresh(client, first["refresh_token"])
        expect(response).to have_http_status(:ok)
        expect(mcp_request("tools/list", token: token_response["access_token"])).to include("result")
      end
    end

    it "retires the replaced refresh token once the client uses the new pair" do
      first = tokens
      refresh(client, first["refresh_token"])
      second = token_response

      # The client proves it received the new pair by using it.
      mcp_request("tools/list", token: second["access_token"])
      expect(response).to have_http_status(:ok)

      refresh(client, first["refresh_token"])
      expect(response).to have_http_status(:bad_request)
      expect(token_response).to include("error" => "invalid_grant")
    end

    it "retires the replaced refresh token when the next one is exchanged" do
      first = tokens
      refresh(client, first["refresh_token"])
      refresh(client, token_response["refresh_token"])
      expect(response).to have_http_status(:ok)

      refresh(client, first["refresh_token"])
      expect(token_response).to include("error" => "invalid_grant")
    end

    it "rejects a refresh token presented by another client" do
      other = create(:oauth_application, name: "Other app")
      refresh(other, tokens["refresh_token"])

      expect(token_response["access_token"]).to be_nil
      expect(token_response).to include("error" => "invalid_grant")
    end

    it "rejects a refresh token without the client secret" do
      refresh(client, tokens["refresh_token"], secret: nil)

      expect(token_response["access_token"]).to be_nil
      expect(response.status).to be_between(400, 401)
    end

    it "cannot widen the scope" do
      narrow = issue_refreshable(scopes: "offline_access")
      refresh(client, narrow, scope: "feed:read offline_access")

      expect(token_response["access_token"]).to be_nil
      expect(token_response).to include("error" => "invalid_scope")
    end

    def issue_refreshable(scopes:)
      Doorkeeper::AccessToken.create!(application: client, resource_owner_id: admin.id, scopes: scopes, expires_in: 3600, use_refresh_token: true).plaintext_refresh_token
    end
  end

  describe "revocation by the client (RFC 7009)" do
    it "ends the access the token gave" do
      token = issue_access_token(client: client, admin: admin)

      post oauth_revoke_path, params: { token: token, client_id: client.uid, client_secret: client.plaintext_secret }
      expect(response).to have_http_status(:ok)

      mcp_request("tools/list", token: token)
      expect(response).to have_http_status(:unauthorized)
    end

    it "does not let one client revoke another client's token" do
      token = issue_access_token(client: client, admin: admin)
      other = create(:oauth_application, name: "Other app")

      post oauth_revoke_path, params: { token: token, client_id: other.uid, client_secret: other.plaintext_secret }

      expect(response).to have_http_status(:forbidden)
      expect(Doorkeeper::AccessToken.last).not_to be_revoked
    end
  end

  describe "what the server does not offer" do
    it "has no dynamic client registration, client list or token introspection endpoint" do
      [ [ :post, "/oauth/register" ], [ :post, "/register" ], [ :get, "/oauth/applications" ], [ :post, "/oauth/applications" ],
        [ :post, "/oauth/introspect" ], [ :get, "/oauth/token/info" ], [ :get, "/oauth/authorized_applications" ] ].each do |verb, path|
        public_send(verb, path)
        expect(response).to have_http_status(:not_found), "#{verb.upcase} #{path} answered #{response.status}"
      end
    end

    it "does not accept an access token anywhere but in the Authorization header" do
      token = issue_access_token(client: client, admin: admin)

      post "/mcp?access_token=#{token}", params: { jsonrpc: "2.0", id: 1, method: "tools/list" }.to_json, headers: mcp_headers(nil)
      expect(response).to have_http_status(:unauthorized)

      post "/mcp", params: { jsonrpc: "2.0", id: 1, method: "tools/list", access_token: token }.to_json, headers: mcp_headers(nil)
      expect(response).to have_http_status(:unauthorized)
    end
  end
end
