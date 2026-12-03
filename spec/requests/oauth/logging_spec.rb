require "rails_helper"

# Codes, tokens and client secrets must not reach the log, whatever the log
# level: the whole flow is run with debug logging and the output is searched.
RSpec.describe "OAuth and MCP logging", type: :request do
  before { https! }

  it "keeps authorization codes, PKCE values, tokens and the client secret out of the log" do
    log = StringIO.new
    logger = ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new(log, level: :debug))
    allow(Rails).to receive(:logger).and_return(logger)
    allow(ActionController::Base).to receive(:logger).and_return(logger)
    allow(ActionController::API).to receive(:logger).and_return(logger)

    client = create(:oauth_application)
    secret = client.plaintext_secret
    verifier, challenge = pkce_pair
    sign_in_admin

    get oauth_authorization_path, params: authorization_params(client, challenge: challenge)
    code = obtain_authorization_code(client, challenge: challenge)
    exchange_code(client, code: code, verifier: verifier)
    first = JSON.parse(response.body)
    refresh(client, first["refresh_token"])
    second = JSON.parse(response.body)
    mcp_request("tools/list", token: second["access_token"])
    post oauth_revoke_path, params: { token: second["access_token"], client_id: client.uid, client_secret: secret }

    output = log.string
    expect(output).to include("oauth/authorizations").or include("Oauth::AuthorizationsController")
    [ code, verifier, challenge, secret, first["access_token"], first["refresh_token"], second["access_token"], second["refresh_token"],
      AdminHelpers::ADMIN_PASSWORD ].each_with_index do |secret_value, index|
      expect(output).not_to include(secret_value), "secret ##{index} appears in the log"
    end
    # The request parameters and the redirect to the client are logged, filtered.
    expect(output).to match(/Parameters: \{.*"code_challenge"\s*=>\s*"\[FILTERED\]"/)
    expect(output).to match(%r{Redirected to https://chatgpt\.com/connector/oauth/test-callback\?code=\[FILTERED\]&state=\[FILTERED\]})
  end

  it "filters the query string of the redirect that carries the code" do
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)

    filtered = filter.filter("code" => "abc", "state" => "xyz", "code_verifier" => "v", "code_challenge" => "c", "client_secret" => "s",
                             "refresh_token" => "r", "token" => "t", "client_id" => "public-id", "postcode" => "10115")

    expect(filtered).to include("code" => "[FILTERED]", "state" => "[FILTERED]", "code_verifier" => "[FILTERED]", "code_challenge" => "[FILTERED]",
                                "client_secret" => "[FILTERED]", "refresh_token" => "[FILTERED]", "token" => "[FILTERED]")
    expect(filtered).to include("client_id" => "public-id", "postcode" => "10115")
  end
end
