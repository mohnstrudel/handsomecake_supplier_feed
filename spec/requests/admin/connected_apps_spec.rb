require "rails_helper"

# The administrator's side of the MCP connection: registering an OAuth client,
# seeing who is connected, ending the access.
RSpec.describe "Admin: connected apps", type: :request do
  before { https! }

  describe "without a session" do
    it "is not reachable" do
      app = create(:oauth_application)

      [ [ :get, admin_connected_apps_path ], [ :get, new_admin_connected_app_path ], [ :post, admin_connected_apps_path ],
        [ :get, edit_admin_connected_app_path(app) ], [ :patch, admin_connected_app_path(app) ],
        [ :post, revoke_admin_connected_app_path(app) ], [ :delete, admin_connected_app_path(app) ] ].each do |verb, path|
        public_send(verb, path, params: { name: "X", redirect_uri: McpHelpers::REDIRECT_URI })
        expect(response).to redirect_to(admin_login_path), "#{verb.upcase} #{path} answered #{response.status}"
      end
      expect(Doorkeeper::Application.count).to eq(1)
    end
  end

  describe "as an administrator" do
    let!(:admin) { sign_in_admin }

    describe "registering an app" do
      def register(**params)
        post admin_connected_apps_path, params: { name: "ChatGPT", redirect_uri: McpHelpers::REDIRECT_URI, client_type: "confidential" }.merge(params)
      end

      it "shows the client ID, the secret and the MCP server URL once" do
        expect { register }.to change(Doorkeeper::Application, :count).by(1)

        app = Doorkeeper::Application.last
        expect(response).to have_http_status(:created)
        expect(response.headers["Cache-Control"]).to eq("no-store")
        expect(response.body).to include(app.uid).and include("https://www.example.com/mcp").and include("cannot be shown again")
        secret = response.body[/Client secret.*?<dd[^>]*>([^<]+)</m, 1].to_s.strip
        expect(secret.length).to be >= 32
        expect(app.secret).to eq(Digest::SHA256.hexdigest(secret))
        expect(app).to have_attributes(name: "ChatGPT", redirect_uri: McpHelpers::REDIRECT_URI, scopes: Doorkeeper::OAuth::Scopes.from_string("feed:read offline_access"), confidential: true)
      end

      it "never shows the secret again" do
        register
        secret = response.body[/Client secret.*?<dd[^>]*>([^<]+)</m, 1].to_s.strip

        get admin_connected_apps_path
        expect(response.body).not_to include(secret)
        get edit_admin_connected_app_path(Doorkeeper::Application.last)
        expect(response.body).not_to include(secret)
      end

      it "grants no access by itself" do
        register

        expect(Doorkeeper::AccessToken.count).to eq(0)
        expect(Doorkeeper::AccessGrant.count).to eq(0)
        get admin_connected_apps_path
        expect(response.body).to include("not connected")
      end

      it "registers a public client without a secret" do
        register(client_type: "public")

        app = Doorkeeper::Application.last
        expect(app).to have_attributes(confidential: false)
        expect(response.body).to include("public client")
      end

      it "accepts several redirect URIs, one per line" do
        register(redirect_uri: "#{McpHelpers::REDIRECT_URI}\r\nhttps://chatgpt.com/connector_platform_oauth_redirect")

        expect(Doorkeeper::Application.last.redirect_uri.split).to eq([ McpHelpers::REDIRECT_URI, "https://chatgpt.com/connector_platform_oauth_redirect" ])
      end

      it "refuses redirect URIs that are not https URLs on an allowed host" do
        [ "https://attacker.example/callback", "http://chatgpt.com/connector/oauth/x", "https://chatgpt.com.attacker.example/cb",
          "https://user@chatgpt.com/cb", "javascript:alert(1)", "chatgpt.com/cb", "https://chatgpt.com/cb#fragment", "" ].each do |uri|
          expect { register(redirect_uri: uri) }.not_to change(Doorkeeper::Application, :count), "#{uri.inspect} was accepted"
          expect(response).to have_http_status(:unprocessable_content)
        end
      end

      it "accepts another host once the operator allows it" do
        allow(FeedSettings).to receive(:oauth_redirect_hosts).and_return(%w[chatgpt.com claude.ai])

        expect { register(name: "Claude", redirect_uri: "https://claude.ai/api/mcp/auth_callback") }.to change(Doorkeeper::Application, :count).by(1)
      end

      it "requires a name" do
        expect { register(name: " ") }.not_to change(Doorkeeper::Application, :count)
        expect(response).to have_http_status(:unprocessable_content)
      end
    end

    # The registration and edit forms are posted by the browser itself, not by
    # Turbo: the answer to "create" shows the secret and is not a redirect.
    # Rails checks the Origin header of such a request, and a browser sends
    # "Origin: null" with a form post when the page's referrer policy is
    # no-referrer, which Rails refuses with 422. Requests made by Turbo are not
    # affected, so this only shows on these two forms.
    describe "the forms as a browser posts them, with request forgery protection as in production" do
      before { ActionController::Base.allow_forgery_protection = true }
      after { ActionController::Base.allow_forgery_protection = false }

      let(:origin) { "https://www.example.com" }
      let(:fields) { { name: "ChatGPT", redirect_uri: McpHelpers::REDIRECT_URI, client_type: "confidential" } }

      def form_token(action)
        Nokogiri::HTML(response.body).at_css(%(form[action="#{action}"] input[name="authenticity_token"]))["value"]
      end

      it "serves admin pages with a referrer policy under which browsers send the origin with a form post" do
        get new_admin_connected_app_path

        # same-origin: no referrer for other sites (supplier CDN, external links), the real origin for our own forms.
        expect(Nokogiri::HTML(response.body).css('meta[name="referrer"]').map { |meta| meta["content"] }).to eq([ "same-origin" ])
      end

      it "registers an app with the token of the form and the origin of the page" do
        get new_admin_connected_app_path
        token = form_token(admin_connected_apps_path)

        expect { post admin_connected_apps_path, params: fields.merge(authenticity_token: token), headers: { "Origin" => origin } }
          .to change(Doorkeeper::Application, :count).by(1)
        expect(response).to have_http_status(:created)
      end

      it "saves an edited app the same way" do
        app = create(:oauth_application)
        get edit_admin_connected_app_path(app)
        token = form_token(admin_connected_app_path(app))

        patch admin_connected_app_path(app), params: { name: "Renamed", redirect_uri: McpHelpers::REDIRECT_URI, authenticity_token: token },
                                             headers: { "Origin" => origin }

        expect(response).to redirect_to(admin_connected_apps_path)
        expect(app.reload.name).to eq("Renamed")
      end

      it "refuses a post whose origin is withheld or foreign, or whose token is forged" do
        get new_admin_connected_app_path
        token = form_token(admin_connected_apps_path)

        [ [ token, "null" ], [ token, "https://attacker.example" ], [ "forged", origin ] ].each do |authenticity_token, sent_origin|
          expect { post admin_connected_apps_path, params: fields.merge(authenticity_token: authenticity_token), headers: { "Origin" => sent_origin } }
            .not_to change(Doorkeeper::Application, :count)
          expect(response).to have_http_status(:unprocessable_content), "origin #{sent_origin} answered #{response.status}"
        end
      end
    end

    describe "the list" do
      it "shows the MCP server URL and, per app, who authorised it and when it was last used" do
        app = create(:oauth_application, name: "ChatGPT")
        issue_access_token(client: app, admin: admin, last_used_at: Time.utc(2026, 12, 3, 6, 0))
        create(:oauth_application, name: "Unused app")

        get admin_connected_apps_path

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("https://www.example.com/mcp").and include(app.uid).and include(admin.email)
        expect(response.body).to include("2026-12-03 06:00 UTC").and include("Unused app").and include("never")
        expect(response.body.scan("not connected").size).to eq(1)
      end

      it "shows no token and no secret" do
        app = create(:oauth_application)
        token = issue_access_token(client: app, admin: admin)

        get admin_connected_apps_path

        expect(response.body).not_to include(token)
        expect(response.body).not_to include(app.plaintext_secret)
        expect(response.body).not_to include(app.secret)
      end
    end

    describe "editing" do
      it "changes name and redirect URI and keeps the client ID and the access" do
        app = create(:oauth_application)
        client_id, secret_digest = app.uid, app.secret
        token = issue_access_token(client: app, admin: admin)

        patch admin_connected_app_path(app), params: { name: "ChatGPT (import)", redirect_uri: "https://chatgpt.com/connector_platform_oauth_redirect", client_type: "public" }

        expect(response).to redirect_to(admin_connected_apps_path)
        expect(app.reload).to have_attributes(name: "ChatGPT (import)", redirect_uri: "https://chatgpt.com/connector_platform_oauth_redirect")
        expect(app).to have_attributes(uid: client_id, secret: secret_digest, confidential: true)
        expect(mcp_request("tools/list", token: token)).to include("result")
      end

      it "refuses a redirect URI on another host" do
        app = create(:oauth_application)

        patch admin_connected_app_path(app), params: { name: app.name, redirect_uri: "https://attacker.example/cb" }

        expect(response).to have_http_status(:unprocessable_content)
        expect(app.reload.redirect_uri).to eq(McpHelpers::REDIRECT_URI)
      end
    end

    describe "revoking access" do
      it "asks before it revokes an app's access or removes the app" do
        app = create(:oauth_application, name: "ChatGPT")
        issue_access_token(client: app, admin: admin)

        get admin_connected_apps_path
        page = Nokogiri::HTML5(response.body)
        revoke = page.at_css("form[action='#{revoke_admin_connected_app_path(app)}']")
        remove = page.css("form[action='#{admin_connected_app_path(app)}']").find { |form| form.at_css("input[name='_method'][value='delete']") }

        expect(revoke["data-turbo-confirm"]).to eq("Revoke the access of ChatGPT? It stops working immediately.")
        expect(revoke.at_css("button").text.strip).to eq("Revoke access")
        expect(remove["data-turbo-confirm"]).to eq("Remove ChatGPT? Its client ID and its access are deleted.")
      end

      it "stops the app at once, including its refresh token, and keeps it registered" do
        app = create(:oauth_application)
        record = Doorkeeper::AccessToken.create!(application: app, resource_owner_id: admin.id, scopes: "feed:read offline_access", expires_in: 3600, use_refresh_token: true)
        token, refresh_token = record.plaintext_token, record.plaintext_refresh_token
        other = issue_access_token(client: create(:oauth_application, name: "Other"), admin: admin)

        post revoke_admin_connected_app_path(app)

        expect(response).to redirect_to(admin_connected_apps_path)
        mcp_request("tools/list", token: token)
        expect(response).to have_http_status(:unauthorized)
        refresh(app, refresh_token)
        expect(JSON.parse(response.body)).to include("error" => "invalid_grant")
        expect(Doorkeeper::Application.exists?(app.id)).to be(true)
        # Other apps are not affected.
        expect(mcp_request("tools/list", token: other)).to include("result")
      end

      it "also cancels an authorization code that was not exchanged yet" do
        app = create(:oauth_application)
        verifier, challenge = pkce_pair
        code = obtain_authorization_code(app, challenge: challenge)

        post revoke_admin_connected_app_path(app)
        exchange_code(app, code: code, verifier: verifier)

        expect(JSON.parse(response.body)).to include("error" => "invalid_grant")
      end
    end

    describe "removing an app" do
      it "deletes the client together with its access" do
        app = create(:oauth_application)
        token = issue_access_token(client: app, admin: admin)

        expect { delete admin_connected_app_path(app) }.to change(Doorkeeper::Application, :count).by(-1)

        expect(Doorkeeper::AccessToken.count).to eq(0)
        mcp_request("tools/list", token: token)
        expect(response).to have_http_status(:unauthorized)
      end
    end
  end
end
