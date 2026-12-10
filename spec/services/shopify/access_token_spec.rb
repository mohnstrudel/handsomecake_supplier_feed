require "rails_helper"

RSpec.describe Shopify::AccessToken do
  describe "a permanent token" do
    it "is used as it is, without a request" do
      token = static_token

      expect(token).to be_available
      expect(token.value).to eq(ShopifyHelpers::TOKEN)
      expect(token).not_to be_renewable
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "cannot be renewed" do
      expect { static_token.renew! }.to raise_error(Shopify::AuthenticationError, /cannot be renewed/)
    end
  end

  describe "a token requested with the app's client credentials" do
    it "is requested from the shop, with nothing but the grant" do
      request = stub_shopify_token

      expect(issued_token.value).to eq("shpua_issued_token_1")
      expect(request.with(
        body: { "grant_type" => "client_credentials", "client_id" => ShopifyHelpers::CLIENT_ID, "client_secret" => ShopifyHelpers::CLIENT_SECRET },
        headers: { "Content-Type" => "application/x-www-form-urlencoded" }
      )).to have_been_made.once
    end

    it "is kept for the process and not requested again while it is valid" do
      request = stub_shopify_token

      3.times { issued_token.value }

      expect(request).to have_been_made.once
    end

    it "is replaced shortly before it expires" do
      request = stub_shopify_token(shopify_token("first"), shopify_token("second"))
      now = Time.zone.local(2026, 12, 7, 12)
      token = issued_token(clock: -> { now })

      expect(token.value).to eq("first")
      now += 23.hours + 40.minutes
      expect(token.value).to eq("first")
      now += 15.minutes
      expect(token.value).to eq("second")
      expect(request).to have_been_made.twice
    end

    it "is requested anew when Shopify rejected it" do
      stub_shopify_token(shopify_token("first"), shopify_token("second"))
      token = issued_token

      expect(token.value).to eq("first")
      expect(token.renew!).to eq("second")
      expect(token.value).to eq("second")
    end

    it "is kept apart per shop and app" do
      stub_shopify_token(shopify_token("first"), shopify_token("second"))

      expect(issued_token.value).to eq("first")
      other = described_class.new(domain: ShopifyHelpers::SHOP, static_token: nil, client_id: "another-app", client_secret: "another-secret")
      expect(other.value).to eq("second")
      expect(issued_token.value).to eq("first")
    end

    it "explains a shop outside the app's organization, without the secret" do
      stub_shopify_token({ status: 400, headers: ShopifyHelpers::JSON_HEADERS, body: JSON.generate(
        { "error" => "shop_not_permitted", "error_description" => "Client credentials cannot be performed on this shop." }
      ) })

      expect { issued_token.value }.to raise_error(Shopify::AuthenticationError) do |error|
        expect(error.message).to include("shop_not_permitted", "Client credentials cannot be performed on this shop", "same organization")
        expect(error.message).not_to include(ShopifyHelpers::CLIENT_SECRET)
      end
    end

    it "never repeats the secret, even if the answer does" do
      stub_shopify_token({ status: 401, headers: ShopifyHelpers::JSON_HEADERS, body: JSON.generate(
        { "error" => "invalid_client", "error_description" => "Secret #{ShopifyHelpers::CLIENT_SECRET} is not valid." }
      ) })

      expect { issued_token.value }.to raise_error(Shopify::AuthenticationError) do |error|
        expect(error.message).to include("invalid_client", "HTTP 401", "[secret]")
        expect(error.message).not_to include(ShopifyHelpers::CLIENT_SECRET)
      end
    end

    it "fails when the answer carries no token" do
      stub_shopify_token({ status: 200, headers: ShopifyHelpers::JSON_HEADERS, body: "{}" })

      expect { issued_token.value }.to raise_error(Shopify::AuthenticationError, /contains no access token/)
    end

    it "logs that a token was issued, never the token" do
      stub_shopify_token
      logged = []
      allow(EventLog).to receive(:info) { |event, **context| logged << [ event, context ] }

      issued_token.value

      expect(logged).to include([ "shopify.token", { shop: ShopifyHelpers::SHOP, expires_in: 86_399, scopes: 2 } ])
      expect(logged.to_s).not_to include("shpua_issued_token_1")
      expect(logged.to_s).not_to include(ShopifyHelpers::CLIENT_SECRET)
    end
  end

  it "is not available without a shop or without credentials" do
    expect(described_class.new(domain: nil, static_token: ShopifyHelpers::TOKEN, client_id: nil, client_secret: nil)).not_to be_available
    expect(described_class.new(domain: ShopifyHelpers::SHOP, static_token: nil, client_id: ShopifyHelpers::CLIENT_ID, client_secret: nil)).not_to be_available
    expect { described_class.new(domain: ShopifyHelpers::SHOP, static_token: nil, client_id: nil, client_secret: nil).value }
      .to raise_error(Shopify::NotConfiguredError)
  end
end
