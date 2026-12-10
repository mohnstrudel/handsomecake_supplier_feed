require "rails_helper"

# Clients for the APIs the application uses (Http::Client.for_service), and the
# request forms they need: JSON posts and binary downloads.
RSpec.describe Http::Client do
  let(:api) { "https://api.example.com" }
  let(:url) { "#{api}/v1/things" }
  let(:no_jitter) { instance_double(Random, rand: 0.0) }

  def service(**options)
    described_class.for_service(hosts: [ "api.example.com" ], max_retries: 1, retry_base_delay: 1, random: no_jitter, **options)
  end

  def error_from
    yield
    nil
  rescue Http::Error => e
    e
  end

  describe ".for_service" do
    it "sends a JSON body with the caller's headers and returns the answer" do
      stub_request(:post, url).to_return(status: 200, body: '{"ok":true}', headers: { "Content-Type" => "application/json" })

      response = service.post_json(url, { "name" => "Messmer", "price" => "609.00" }, headers: { "Authorization" => "Bearer secret" })

      expect(response).to have_attributes(status: 200, body: '{"ok":true}')
      expect(a_request(:post, url).with(
        body: '{"name":"Messmer","price":"609.00"}',
        headers: { "Content-Type" => "application/json", "Accept" => "application/json", "Authorization" => "Bearer secret" }
      )).to have_been_made.once
    end

    it "sends a PUT with a JSON body the same way, and follows no redirect with it" do
      stub_request(:put, url).to_return(status: 200, body: '{"success":true}')

      response = service.put_json(url, { "id" => 7 }, headers: { "X-Token" => "secret" })

      expect(response).to have_attributes(status: 200, body: '{"success":true}')
      expect(a_request(:put, url).with(
        body: '{"id":7}', headers: { "Content-Type" => "application/json", "Accept" => "application/json", "X-Token" => "secret" }
      )).to have_been_made.once

      stub_request(:put, url).to_return(status: 302, headers: { "Location" => "#{api}/elsewhere" })
      expect(error_from { service.put_json(url, {}) }).to be_a(Http::StatusError)
      expect(a_request(:any, "#{api}/elsewhere")).not_to have_been_made
    end

    it "requests no robots.txt: an API is not crawled" do
      stub_request(:get, url).to_return(status: 200, body: "{}")

      service.get(url)

      expect(a_request(:get, "#{api}/robots.txt")).not_to have_been_made
    end

    it "refuses a host that is not on the allow-list" do
      error = error_from { service.get("https://other.example.com/v1/things") }

      expect(error).to be_a(Http::UnsafeUrlError)
      expect(a_request(:any, /other\.example\.com/)).not_to have_been_made
    end

    it "refuses a host that resolves to a private address" do
      Http::UrlGuard.default_resolver = ->(_host) { [ "10.0.0.5" ] }

      expect(error_from { service.get(url) }).to be_a(Http::UnsafeUrlError)
      expect(a_request(:get, url)).not_to have_been_made
    end

    it "never follows a redirect, so a credential cannot travel with one" do
      stub_request(:get, url).to_return(status: 302, headers: { "Location" => "#{api}/v2/things" })
      elsewhere = stub_request(:get, "#{api}/v2/things")

      error = error_from { service.get(url, headers: { "Authorization" => "Bearer secret" }) }

      expect(error).to be_a(Http::TooManyRedirectsError)
      expect(elsewhere).not_to have_been_requested
    end

    it "hands the error body of a refused request to the caller" do
      stub_request(:post, url).to_return(status: 400, body: '{"error":{"message":"Invalid schema"}}', headers: { "Content-Type" => "application/json" })

      error = error_from { service.post_json(url, {}) }

      expect(error).to be_a(Http::StatusError)
      expect(error).to have_attributes(status: 400, body: '{"error":{"message":"Invalid schema"}}')
      expect(error.message).not_to include("Invalid schema")
    end

    it "reports an invalid credential as a refusal, without a retry" do
      stub_request(:get, url).to_return(status: 401, body: '{"error":"invalid_api_key"}')

      error = error_from { service.get(url) }

      expect(error).to be_a(Http::BlockedError)
      expect(error).to have_attributes(status: 401, body: '{"error":"invalid_api_key"}')
      expect(a_request(:get, url)).to have_been_made.once
    end

    it "treats a rate limit as a rate limit even when the body would look like a bot challenge on a supplier site" do
      stub_request(:get, url).to_return(status: 429, body: '{"error":"Too many requests. Access denied for now."}', headers: { "Retry-After" => "2" })

      error = error_from { service.get(url) }

      expect(error).to be_a(Http::RateLimitedError)
      expect(error.retry_after).to eq(2.0)
      expect(a_request(:get, url)).to have_been_made.twice
      expect(NetworkStubs.sleeps).to eq([ 2.0 ])
    end

    it "still treats the same answer from a supplier site as a challenge" do
      supplier_client = described_class.new(guard: Http::UrlGuard.new(allowed_hosts: [ "api.example.com" ]), max_retries: 1)
      stub_request(:get, url).to_return(status: 429, body: "Access denied", headers: { "Retry-After" => "2" })

      expect(error_from { supplier_client.get(url) }).to be_a(Http::BlockedError)
      expect(a_request(:get, url)).to have_been_made.once
    end

    it "spaces requests by the interval given" do
      stub_request(:get, url).to_return(status: 200, body: "{}")
      client = service(interval: 3)

      freeze_time do
        client.get(url)
        client.get(url)
      end

      expect(NetworkStubs.sleeps).to eq([ 3.0 ])
    end
  end

  describe "#get_binary" do
    let(:file_url) { "#{api}/files/a.jpg" }
    # Not valid UTF-8: decoding it as text would replace bytes.
    let(:bytes) { "\xFF\xD8\xFF\xE0\x00\x10JFIF\x00\xC3\x28\xFE".b }

    it "returns the bytes exactly as they were sent" do
      stub_request(:get, file_url).to_return(status: 200, body: bytes, headers: { "Content-Type" => "image/jpeg" })

      response = service.get_binary(file_url)

      expect(response.body).to eq(bytes)
      expect(response.body.encoding).to eq(Encoding::ASCII_8BIT)
      expect(response.content_type).to eq("image/jpeg")
    end

    it "shows why #get is not used for files: it returns text" do
      stub_request(:get, file_url).to_return(status: 200, body: bytes, headers: { "Content-Type" => "image/jpeg" })

      expect(service.get(file_url).body.b).not_to eq(bytes)
    end

    it "accepts a file above the client's ordinary limit when a higher one is given" do
      stub_request(:get, file_url).to_return(status: 200, body: "x" * 5_000, headers: { "Content-Type" => "image/jpeg" })
      client = service(max_response_bytes: 1_000)

      expect(error_from { client.get_binary(file_url) }).to be_a(Http::ResponseTooLargeError)
      expect(client.get_binary(file_url, max_bytes: 10_000).body.bytesize).to eq(5_000)
    end

    it "refuses a file beyond the limit given" do
      stub_request(:get, file_url).to_return(status: 200, body: "x" * 5_000, headers: { "Content-Type" => "image/jpeg" })

      error = error_from { service.get_binary(file_url, max_bytes: 4_999) }

      expect(error).to be_a(Http::ResponseTooLargeError)
      expect(error.message).to include("exceeds 4999 bytes")
    end
  end
end
