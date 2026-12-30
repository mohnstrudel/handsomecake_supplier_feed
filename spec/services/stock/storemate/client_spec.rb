require "rails_helper"

# The one request to StoreMate (#21).
RSpec.describe Stock::Storemate::Client do
  let(:url) { StoremateApiHelpers::API_URL }
  let(:token) { StoremateApiHelpers::API_TOKEN }

  def client(**options) = described_class.new(host: StoremateApiHelpers::API_HOST, token: token, **options)

  def refused(**options)
    client(**options).purchased_units
  rescue Stock::Storemate::Refused => e
    expect(e.cause).to be_nil
    expect(e.message).not_to include(token, StoremateApiHelpers::API_HOST)
    [ e.code, e.message ]
  end

  it "asks once, with the token in the Authorization header and nowhere else, and gives the answer" do
    request = stub_storemate(api_answer).with(headers: { "Authorization" => "Bearer #{token}", "Accept" => "application/json", "User-Agent" => "HandsomeCakeSupplierFeed/1.0" })

    expect(client.purchased_units["units"].sole).to include("id" => 101)
    expect(request).to have_been_made.once
    expect(WebMock).not_to have_requested(:any, /#{token}/)
  end

  it "asks nobody without a host or a token, and says which is missing" do
    expect { described_class.new(host: nil, token: token).purchased_units }.to raise_error(Stock::Storemate::Refused, "StoreMate is not configured: STOREMATE_API_HOST not set.")
    expect(described_class.new(host: nil, token: nil).missing).to eq(%w[STOREMATE_API_HOST STOREMATE_API_TOKEN])
    expect(a_request(:any, //)).not_to have_been_made
  end

  [ 401, 403 ].each do |status|
    it "does not ask again after #{status}" do
      request = stub_storemate({ status: status, body: "canary" })

      expect(refused).to eq([ "no_access", "StoreMate refused the token (HTTP #{status}). It was not tried again." ])
      expect(request).to have_been_made.once
    end
  end

  it "tries once more after a 503 or a timeout, and gives up then" do
    request = stub_storemate({ status: 503, body: "" }, api_answer)
    expect(client.purchased_units).to include("units")
    expect(request).to have_been_made.twice

    WebMock.reset!
    request = stub_storemate({ status: 503, body: "canary" })
    expect(refused).to eq([ "status", "StoreMate answered HTTP 503." ])
    expect(request).to have_been_made.twice

    WebMock.reset!
    request = stub_request(:get, url).to_timeout
    expect(refused).to eq([ "no_answer", "No answer came from StoreMate (RequestFailedError)." ])
    expect(request).to have_been_made.twice
  end

  it "refuses every other answer that is not a 200: 404, 429, 500, and a part of the list with 206" do
    { 404 => 404, 429 => 429, 500 => 500, 206 => 206 }.each do |status, said|
      WebMock.reset!
      stub_storemate({ status: status, body: JSON.generate(api_answer) })
      expect(refused).to eq([ "status", "StoreMate answered HTTP #{said}." ])
    end
  end

  it "follows no redirect, so that the token goes to no other address" do
    stub_storemate({ status: 302, headers: { "Location" => "https://elsewhere.example.com/units" } })
    elsewhere = stub_request(:get, "https://elsewhere.example.com/units")

    expect(refused).to eq([ "redirect", "StoreMate answered with a redirect. None is followed." ])
    expect(elsewhere).not_to have_been_made
  end

  it "has a size limit and a timeout of its own" do
    stub_storemate(api_answer)
    expect(refused(max_response_bytes: 100)).to eq([ "too_large", "StoreMate's answer is larger than 100 bytes." ])

    allow(Http::Client).to receive(:for_service).and_call_original
    client.purchased_units
    expect(Http::Client).to have_received(:for_service).with(hash_including(hosts: [ StoremateApiHelpers::API_HOST ], max_response_bytes: 20_000_000, read_timeout: 60))
    client(read_timeout: 7).purchased_units
    expect(Http::Client).to have_received(:for_service).with(hash_including(read_timeout: 7))
  end

  it "asks no host without a public address" do
    Http::UrlGuard.default_resolver = ->(_host) { [ "10.0.0.7" ] }

    expect(refused).to eq([ "host", "The host of STOREMATE_API_HOST cannot be asked: it has no public address." ])
  end

  it "refuses what is not JSON, without a word of it" do
    [ "<html>canary</html>", "", '{"units": [canary', "\xFF\xFE".b ].each do |body|
      WebMock.reset!
      stub_storemate({ status: 200, body: body })
      expect(refused).to eq([ "not_json", "StoreMate's answer is not JSON." ]), body.inspect
    end
  end
end
