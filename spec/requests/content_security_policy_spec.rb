require "rails_helper"

# The nonce of the Content Security Policy (#93): the ID of the browser's
# session, which every page begins before it is rendered. Without it the
# browser blocks the importmap, and with it every script of the page. On a
# Turbo visit the browser keeps the policy of the document it loaded first,
# so the nonce stays the same from page to page.
RSpec.describe "The nonce of the content security policy", type: :request do
  include McpHelpers

  let(:session_cookie) { "_handsomecake_supplier_feed_session" }

  before { https! }

  # The nonces of the answer: script-src and style-src of the header, the meta tag Turbo reads, and the inline scripts.
  def nonces
    policy = response.headers["Content-Security-Policy"]
    page = Nokogiri::HTML(response.body)
    inline = page.css("script:not([src])")
    expect(inline.map { |script| script["type"] }).to include("importmap", "module")

    [ policy[/script-src 'self' 'nonce-([^']*)'/, 1], policy[/style-src 'self' 'nonce-([^']*)'/, 1],
      page.at_css("meta[name='csp-nonce']")["content"], *inline.map { |script| script["nonce"] } ]
  end

  # The one nonce of the page, the same everywhere and a real one.
  def nonce
    expect(response).to have_http_status(:ok)
    found = nonces.uniq
    expect(found.size).to eq(1), "the page carries different nonces: #{found.inspect}"
    expect(found.first).to match(/\A\h{32}\z/)
    found.first
  end

  it "is a real one on the first visit of the sign-in page, without any cookie" do
    expect(cookies.to_hash).to be_empty

    get "/admin/login"

    nonce
  end

  it "is a real one where the session cookie cannot be read" do
    cookies[session_cookie] = "not-a-session"

    get "/admin/login"

    nonce
  end

  it "is another one for another browser" do
    get "/admin/login"
    first = nonce
    reset!
    get "/admin/login"

    expect(nonce).not_to eq(first)
  end

  it "stays the same on the next visit, so that a Turbo visit keeps the scripts of the first page's policy" do
    get "/admin/login"
    first = nonce
    get "/admin/login"
    expect(nonce).to eq(first)

    sign_in_admin
    get "/admin"
    signed_in = nonce
    [ "/admin/products", "/admin/imports", "/admin/settings" ].each do |path|
      get path
      expect(nonce).to eq(signed_in), "#{path} has another nonce than the page before"
    end
  end

  # The sign-in outlives the browser (AdminAuthentication), the session cookie does not.
  it "is a real one for a signed-in person whose browser was started again" do
    sign_in_admin
    cookies.delete(session_cookie)

    get "/admin"
    first = nonce
    get "/admin/products"

    expect(nonce).to eq(first)
  end

  it "is a real one on the consent page of the OAuth server, with and without a session cookie" do
    sign_in_admin
    _, challenge = pkce_pair
    client = create(:oauth_application)

    get oauth_authorization_path, params: authorization_params(client, challenge: challenge)
    first = nonce
    cookies.delete(session_cookie)
    get oauth_authorization_path, params: authorization_params(client, challenge: challenge)

    expect(nonce).not_to eq(first)
    expect(response.headers["Content-Security-Policy"]).to match(/form-action 'self' https:\/\/chatgpt\.com(;|\z)/)
  end

  it "changes nothing else of the policy" do
    get "/admin/login"

    expect(response.headers["Content-Security-Policy"].gsub(/'nonce-\h{32}'/, "'nonce'")).to eq(
      "default-src 'self'; font-src 'self' data:; img-src 'self' https: data:; object-src 'none'; script-src 'self' 'nonce'; style-src 'self' 'nonce'; " \
      "connect-src 'self'; base-uri 'self'; form-action 'self'; frame-ancestors 'none'"
    )
  end

  it "begins no session for the public endpoints, the API, the feeds, the MCP endpoint, the token endpoints and the webhooks" do
    [ "/up", "/api/v1/openapi.json", "/.well-known/oauth-protected-resource", "/.well-known/oauth-authorization-server",
      "/api/v1/products", "/api/v1/unknown", "/feed.xml", "/feed.json", "/mcp", "/" ].each do |path|
      get path
      expect(response.headers["Set-Cookie"]).to be_nil, "GET #{path} set a cookie"
    end
    get "/api/v1/products", headers: { "Authorization" => "Bearer #{ENV.fetch('API_TOKEN')}" }
    expect(response).to have_http_status(:ok)
    expect(response.headers["Set-Cookie"]).to be_nil

    [ "/oauth/token", "/oauth/revoke", "/mcp", "/webhooks/shopify" ].each do |path|
      post path
      expect(response.headers["Set-Cookie"]).to be_nil, "POST #{path} set a cookie"
    end
  end
end
