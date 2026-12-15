require "rails_helper"

RSpec.describe Shopify::Client do
  let(:client) { shopify_client }
  let(:document) { "query ShopName($first: Int) { shop { name } }" }

  describe "a query" do
    it "goes to the pinned API version of the shop, with the token in its header" do
      stub_shopify(shopify_ok({ "shop" => { "name" => "HandsomeCake" } }))

      response = client.query(document, { "first" => 1 })

      expect(response.data).to eq("shop" => { "name" => "HandsomeCake" })
      expect(response.cost).to include("actualQueryCost" => 10)
      expect(shopify_requests).to eq([ { "query" => document, "variables" => { "first" => 1 } } ])
      expect(shopify_tokens).to eq([ ShopifyHelpers::TOKEN ])
      expect(a_request(:post, "https://test-shop.myshopify.com/admin/api/2026-10/graphql.json")).to have_been_made.once
    end

    it "uses the API version it was given" do
      stub_shopify_with(version: "2027-01") { shopify_ok({ "shop" => { "name" => "X" } }) }

      expect(shopify_client(version: "2027-01").query(document).data).to eq("shop" => { "name" => "X" })
    end

    it "never puts the token into the address or the body" do
      stub_shopify(shopify_ok({}))

      client.query(document)

      expect(WebMock).to(have_requested(:post, shopify_url).with { |request| !request.uri.to_s.include?(ShopifyHelpers::TOKEN) && !request.body.include?(ShopifyHelpers::TOKEN) })
    end

    it "is not sent without a shop or credentials" do
      unconfigured = described_class.new(domain: nil, token: Shopify::AccessToken.new(domain: nil, static_token: nil, client_id: nil, client_secret: nil))

      expect(unconfigured).not_to be_configured
      expect { unconfigured.query(document) }.to raise_error(Shopify::NotConfiguredError, /SHOPIFY_SHOP_DOMAIN/)
      expect(a_request(:any, //)).not_to have_been_made
    end
  end

  describe "reading only" do
    it "refuses a mutation before anything is sent" do
      mutation = "mutation { productDelete(input: { id: \"gid://shopify/Product/1\" }) { deletedProductId } }"

      expect(client).to be_read_only
      expect { client.query(mutation) }.to raise_error(Shopify::ReadOnlyError, /only reads.*mutation/)
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "refuses a document that hides a mutation behind a query, a subscription, and an empty document" do
      [ "query A { shop { name } }\nmutation B { x }", "subscription { events }", "", "fragment F on Shop { name }" ].each do |text|
        expect { client.query(text) }.to raise_error(Shopify::ReadOnlyError)
      end
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "is the default: a client writes only when it was built to" do
      stub_shopify(shopify_ok({ "tagsAdd" => { "userErrors" => [] } }))
      writer = shopify_client(allow_mutations: true)

      expect(described_class.new(domain: ShopifyHelpers::SHOP, token: static_token)).to be_read_only
      expect(writer).not_to be_read_only
      expect(writer.query("mutation { tagsAdd(id: \"1\", tags: [\"x\"]) { userErrors { message } } }").data).to include("tagsAdd")
    end
  end

  describe "when Shopify throttles" do
    it "waits as long as the cost report says and asks again" do
      stub_shopify(shopify_throttled(requested: 500, available: 100, restore: 100), shopify_ok({ "shop" => { "name" => "X" } }))

      expect(client.query(document).data).to eq("shop" => { "name" => "X" })
      expect(NetworkStubs.sleeps).to eq([ 4.0 ])
      expect(shopify_requests.size).to eq(2)
    end

    it "waits at least a second and at most half a minute" do
      stub_shopify(
        shopify_throttled(requested: 110, available: 100, restore: 100), shopify_throttled(requested: 900_000, available: 0, restore: 50),
        shopify_failure({ "message" => "Throttled", "extensions" => { "code" => "THROTTLED" } }, cost: nil), shopify_ok({})
      )

      client.query(document)

      expect(NetworkStubs.sleeps).to eq([ 1.0, 30.0, 1.0 ])
    end

    it "gives up after a limited number of waits" do
      stub_shopify(shopify_throttled)

      expect { client.query(document) }.to raise_error(Shopify::ThrottledError, /after 6 waits/)
      expect(shopify_requests.size).to eq(7)
    end

    it "reports a rate limit of the platform after the HTTP client's own waits" do
      stub_request(:post, shopify_url).to_return(status: 429, headers: { "Retry-After" => "2" }, body: "")

      expect { client.query(document) }.to raise_error(Shopify::ThrottledError, /HTTP 429/)
    end
  end

  describe "when Shopify answers with errors" do
    it "says which access scope is missing" do
      stub_shopify(shopify_denied("metaobjectDefinitions", "read_metaobject_definitions"))

      expect { client.query(document) }.to raise_error(Shopify::AccessDeniedError, /Access denied for metaobjectDefinitions field.*read_metaobject_definitions/)
    end

    it "reports the errors of a query with their codes" do
      stub_shopify(shopify_failure(
        { "message" => "Field 'nope' doesn't exist on type 'Shop'", "extensions" => { "code" => "undefinedField" } },
        { "message" => "Query cost is 1200, which exceeds the single query max cost limit (1000).", "extensions" => { "code" => "MAX_COST_EXCEEDED" } }
      ))

      expect { client.query(document) }.to raise_error(Shopify::GraphqlError) do |error|
        expect(error.message).to include("Field 'nope' doesn't exist", "exceeds the single query max cost")
        expect(error.codes).to eq(%w[undefinedField MAX_COST_EXCEEDED])
      end
    end

    it "does not pass on half an answer" do
      stub_shopify(shopify_failure({ "message" => "Something went wrong", "path" => [ "shop", "plan" ] }, data: { "shop" => { "name" => "X", "plan" => nil } }, include_data: true))

      expect { client.query(document) }.to raise_error(Shopify::GraphqlError, "Something went wrong")
    end

    it "does not take an answer without data for an empty result" do
      stub_shopify({ status: 200, body: "{}", headers: ShopifyHelpers::JSON_HEADERS })

      expect { client.query(document) }.to raise_error(Shopify::GraphqlError, "Shopify returned no data.")
    end
  end

  describe "when the token is rejected" do
    it "does not try a permanent token again" do
      stub_request(:post, shopify_url).to_return(status: 401, body: '{"errors":"[API] Invalid API key or access token"}')

      expect { client.query(document) }.to raise_error(Shopify::AuthenticationError, "Shopify rejected the access token (HTTP 401).")
      expect(a_request(:post, shopify_url)).to have_been_made.once
    end

    it "requests one new token for an app with client credentials, and tries once more" do
      stub_shopify_token(shopify_token("revoked"), shopify_token("fresh"))
      answers = [ { status: 401, body: "" }, shopify_ok({ "shop" => { "name" => "X" } }) ]
      seen = []
      stub_request(:post, shopify_url).to_return do |request|
        seen << request.headers["X-Shopify-Access-Token"]
        answers.shift
      end

      expect(shopify_client(token: issued_token).query(document).data).to eq("shop" => { "name" => "X" })
      expect(seen).to eq(%w[revoked fresh])
    end

    it "gives up when the new token is rejected as well" do
      stub_shopify_token(shopify_token("first"), shopify_token("second"))
      stub_request(:post, shopify_url).to_return(status: 403, body: "")

      expect { shopify_client(token: issued_token).query(document) }.to raise_error(Shopify::AuthenticationError, /HTTP 403/)
      expect(a_request(:post, shopify_url)).to have_been_made.twice
      expect(a_request(:post, shopify_token_url)).to have_been_made.twice
    end
  end

  describe "when the request itself fails" do
    it "points at the settings when the shop knows no such API" do
      stub_request(:post, shopify_url).to_return(status: 404, body: '{"errors":"Not Found"}')

      expect { client.query(document) }.to raise_error(Shopify::RequestError, /SHOPIFY_SHOP_DOMAIN and SHOPIFY_API_VERSION/) { |error| expect(error.status).to eq(404) }
    end

    it "reports a server error after the HTTP client's retries" do
      stub_request(:post, shopify_url).to_return(status: 503, body: "")

      expect { client.query(document) }.to raise_error(Shopify::RequestError, "Shopify answered HTTP 503.")
      # A query only reads: it is sent again.
      expect(a_request(:post, shopify_url)).to have_been_made.times(FeedSettings.http_max_retries + 1)
    end
  end

  # A request that timed out or got a 5xx may have been carried out: a
  # productSet sent again would create a second product (#28).
  describe "a document that changes something" do
    let(:writer) { shopify_client(allow_mutations: true) }
    let(:create) { "mutation CreateProduct($input: ProductSetInput!) { productSet(input: $input, synchronous: true) { product { id } userErrors { message } } }" }

    it "is sent once after a 502" do
      stub_request(:post, shopify_url).to_return(status: 502, body: "")

      expect { writer.query(create, { "input" => {} }) }.to raise_error(Shopify::RequestError, "Shopify answered HTTP 502.")
      expect(a_request(:post, shopify_url)).to have_been_made.once
    end

    it "is sent once after a timeout" do
      stub_request(:post, shopify_url).to_raise(Faraday::TimeoutError)

      expect { writer.query(create, { "input" => {} }) }.to raise_error(Shopify::RequestError, /TimeoutError|RequestFailedError/)
      expect(a_request(:post, shopify_url)).to have_been_made.once
    end

    it "is sent once after a 429, and reported as throttled" do
      stub_request(:post, shopify_url).to_return(status: 429, body: "", headers: { "Retry-After" => "1" })

      expect { writer.query(create, { "input" => {} }) }.to raise_error(Shopify::ThrottledError, /HTTP 429/)
      expect(a_request(:post, shopify_url)).to have_been_made.once
    end

    it "is sent again where Shopify throttled it, which it does before it runs a request" do
      stub_shopify(shopify_throttled, shopify_ok({ "productSet" => { "product" => { "id" => "gid://shopify/Product/1" }, "userErrors" => [] } }))

      expect(writer.query(create, { "input" => {} }).data.dig("productSet", "product", "id")).to eq("gid://shopify/Product/1")
      expect(a_request(:post, shopify_url)).to have_been_made.twice
    end

    it "keeps the retries of a query by the same client" do
      stub_request(:post, shopify_url).to_return({ status: 503, body: "" }, shopify_ok({ "shop" => { "name" => "X" } }))

      expect(writer.query(document).data).to eq("shop" => { "name" => "X" })
      expect(a_request(:post, shopify_url)).to have_been_made.twice

      # And a mutation after those queries is still sent once.
      WebMock.reset!
      stub_request(:post, shopify_url).to_return(status: 504, body: "")
      expect { writer.query(create, { "input" => {} }) }.to raise_error(Shopify::RequestError, "Shopify answered HTTP 504.")
      expect(a_request(:post, shopify_url)).to have_been_made.once
    end

    it "reports an answer that is not JSON" do
      stub_request(:post, shopify_url).to_return(status: 200, body: "<html>maintenance</html>")

      expect { client.query(document) }.to raise_error(Shopify::RequestError, /not a JSON object/)
    end

    it "follows no redirect, so the token never reaches another host" do
      stub_request(:post, shopify_url).to_return(status: 302, headers: { "Location" => "https://elsewhere.example.com/admin/api/2026-10/graphql.json" })

      expect { client.query(document) }.to raise_error(Shopify::RequestError)
      expect(a_request(:any, /elsewhere\.example\.com/)).not_to have_been_made
    end
  end

  it "logs the operation and its cost, never the token, the query or its variables" do
    stub_shopify(shopify_ok({ "shop" => { "name" => "HandsomeCake" } }))
    logged = []
    allow(EventLog).to receive(:info) { |event, **context| logged << [ event, context ] }

    client.query(document, { "secretish" => "variable-value" })

    expect(logged).to include([ "shopify.request", { operation: "ShopName", cost: 10, available: 1_990, errors: 0 } ])
    expect(logged.to_s).not_to include(ShopifyHelpers::TOKEN)
    expect(logged.to_s).not_to include("variable-value")
  end
end
