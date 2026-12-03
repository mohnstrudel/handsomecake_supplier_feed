require "rails_helper"

RSpec.describe Http::Client do
  subject(:client) { build_client }

  let(:base) { "https://supplier.example.com" }
  let(:url) { "#{base}/products/1" }
  let(:guard) { Http::UrlGuard.new(allowed_hosts: [ "supplier.example.com", "cdn.example.com" ]) }
  # A random source that always returns 0 removes the jitter, so backoff delays are exact.
  let(:no_jitter) { instance_double(Random, rand: 0.0) }

  def build_client(**options)
    described_class.new(guard: guard, max_retries: 2, retry_base_delay: 2, random: no_jitter, **options)
  end

  def sleeps = NetworkStubs.sleeps

  # A sleeper that records the pause and lets the stubbed time pass, as a real
  # sleep would. Only for examples that have called travel_to.
  def passing_time
    lambda do |seconds|
      sleeps << seconds
      travel(seconds, with_usec: true)
    end
  end

  def error_from
    yield
    nil
  rescue Http::Error => e
    e
  end

  describe "a successful request" do
    before do
      stub_request(:get, url).to_return(status: 200, body: "<html>ok</html>", headers: { "Content-Type" => "text/html; charset=UTF-8", "ETag" => "\"abc\"" })
    end

    it "returns the response" do
      response = client.get(url)

      expect(response).to be_a(Http::Response)
      expect(response).to have_attributes(status: 200, body: "<html>ok</html>", url: url, redirects: 0)
      expect(response).to be_success
    end

    it "exposes the headers case-insensitively" do
      response = client.get(url)

      expect(response.headers).to include("content-type" => "text/html; charset=UTF-8", "etag" => "\"abc\"")
      expect(response.header("ETag")).to eq("\"abc\"")
      expect(response.content_type).to eq("text/html")
    end

    it "makes exactly one request and does not pause" do
      client.get(url)

      expect(a_request(:get, url)).to have_been_made.once
      expect(sleeps).to be_empty
    end

    it "sends the configured User-Agent header" do
      build_client(user_agent: "ExampleFeed/2.0 (+https://example.com/bot)").get(url)

      expect(a_request(:get, url).with(headers: { "User-Agent" => "ExampleFeed/2.0 (+https://example.com/bot)" })).to have_been_made.once
    end

    it "identifies itself with the application's User-Agent by default" do
      client.get(url)

      expect(client.user_agent).to eq(FeedSettings.user_agent)
      expect(client.user_agent).to eq("HandsomeCakeSupplierFeed/1.0 (supplier catalog synchronisation)")
      expect(a_request(:get, url).with(headers: { "User-Agent" => FeedSettings.user_agent })).to have_been_made.once
    end

    it "sends its default Accept headers and lets the caller override them" do
      client.get(url)
      client.get(url, headers: { "Accept" => "application/json", "X-Requested-With" => "XMLHttpRequest" })

      expect(a_request(:get, url).with(headers: { "Accept" => "text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.5", "Accept-Language" => "en" }))
        .to have_been_made.once
      expect(a_request(:get, url).with(headers: { "Accept" => "application/json", "X-Requested-With" => "XMLHttpRequest", "User-Agent" => FeedSettings.user_agent }))
        .to have_been_made.once
    end

    it "reports every attempt to the on_request callback" do
      seen = []
      build_client(on_request: ->(**request) { seen << request }).get(url)

      expect(seen).to eq([ { method: :get, url: url } ])
    end

    it "connects to the address the guard validated, not to a fresh DNS answer" do
      pinned = []
      allow_any_instance_of(Net::HTTP).to receive(:ipaddr=).and_wrap_original do |original, address|
        pinned << address
        original.call(address)
      end
      guard = Http::UrlGuard.new(allowed_hosts: [ "supplier.example.com" ], resolver: ->(_host) { [ "93.184.216.99", "93.184.216.34" ] })

      described_class.new(guard: guard).get(url)

      expect(pinned).to eq([ "93.184.216.99" ])
    end
  end

  describe "response decoding" do
    it "transcodes the declared charset to UTF-8" do
      stub_request(:get, url).to_return(status: 200, body: "caf\xE9".b, headers: { "Content-Type" => "text/html; charset=ISO-8859-1" })

      body = client.get(url).body

      expect(body).to eq("café")
      expect(body.encoding).to eq(Encoding::UTF_8)
    end

    it "replaces invalid bytes instead of failing" do
      stub_request(:get, url).to_return(status: 200, body: "caf\xE9".b, headers: { "Content-Type" => "text/html" })

      body = client.get(url).body

      expect(body).to be_valid_encoding
      expect(body).to eq("caf�")
    end

    it "falls back to UTF-8 for an unknown charset" do
      stub_request(:get, url).to_return(status: 200, body: "café", headers: { "Content-Type" => "text/html; charset=x-unknown" })

      expect(client.get(url).body).to eq("café")
    end
  end

  describe "#head" do
    it "performs a HEAD request and returns the headers without a body" do
      stub_request(:head, url).to_return(status: 200, headers: { "Content-Type" => "image/jpeg", "Content-Length" => "12345" })

      response = client.head(url)

      expect(response).to have_attributes(status: 200, body: "")
      expect(response.header("content-length")).to eq("12345")
      expect(response.content_type).to eq("image/jpeg")
      expect(a_request(:head, url)).to have_been_made.once
    end
  end

  describe "#post_form" do
    it "posts the parameters as a URL-encoded form" do
      stub_request(:post, url).to_return(status: 200, body: "{}", headers: { "Content-Type" => "application/json" })

      response = client.post_form(url, { "action" => "add", "attribute[12]" => "two words" })

      expect(response.status).to eq(200)
      expect(a_request(:post, url).with(
        body: "action=add&attribute%5B12%5D=two+words",
        headers: { "Content-Type" => "application/x-www-form-urlencoded", "User-Agent" => FeedSettings.user_agent }
      )).to have_been_made.once
    end
  end

  describe "SSRF protection" do
    it "refuses a host that is not on the allow-list without making a request" do
      expect { client.get("https://evil.com/steal") }.to raise_error(Http::UnsafeUrlError, /not on the allow-list/)
      expect(a_request(:any, /.*/)).not_to have_been_made
    end

    it "refuses an allow-listed host that resolves to a private address" do
      guard = Http::UrlGuard.new(allowed_hosts: [ "supplier.example.com" ], resolver: ->(_host) { [ "127.0.0.1" ] })

      expect { build_client(guard: guard).get(url) }.to raise_error(Http::UnsafeUrlError, /non-public address/)
      expect(a_request(:any, /.*/)).not_to have_been_made
    end

    it "refuses plain http, IP literals and credentials" do
      [ "http://supplier.example.com/products/1", "https://169.254.169.254/latest/meta-data/", "https://supplier.example.com@evil.com/" ].each do |unsafe|
        expect { client.get(unsafe) }.to raise_error(Http::UnsafeUrlError)
      end
      expect(a_request(:any, /.*/)).not_to have_been_made
    end

    it "applies the guard to HEAD and POST requests as well" do
      expect { client.head("https://evil.com/") }.to raise_error(Http::UnsafeUrlError)
      expect { client.post_form("https://evil.com/", { "a" => "1" }) }.to raise_error(Http::UnsafeUrlError)
      expect(a_request(:any, /.*/)).not_to have_been_made
    end
  end

  describe "retrying failed requests" do
    context "with a retryable HTTP status" do
      [ 500, 502, 503, 504, 408 ].each do |status|
        it "retries HTTP #{status} and gives up after max_retries with a StatusError" do
          stub_request(:get, url).to_return(status: status, body: "error")

          error = error_from { client.get(url) }

          expect(error).to be_a(Http::StatusError)
          expect(error).to have_attributes(status: status, url: url)
          expect(error.message).to include("HTTP #{status} after 3 attempts")
          expect(a_request(:get, url)).to have_been_made.times(3)
          expect(sleeps).to eq([ 2.0, 4.0 ])
        end
      end

      it "returns the response when a retry succeeds" do
        stub_request(:get, url).to_return({ status: 503 }, { status: 502 }, { status: 200, body: "recovered" })

        expect(client.get(url)).to have_attributes(status: 200, body: "recovered")
        expect(a_request(:get, url)).to have_been_made.times(3)
        expect(sleeps).to eq([ 2.0, 4.0 ])
      end

      it "backs off exponentially between the attempts" do
        stub_request(:get, url).to_return(status: 500)

        expect { build_client(max_retries: 4).get(url) }.to raise_error(Http::StatusError)
        expect(sleeps).to eq([ 2.0, 4.0, 8.0, 16.0 ])
        expect(a_request(:get, url)).to have_been_made.times(5)
      end

      it "caps the backoff at max_backoff" do
        stub_request(:get, url).to_return(status: 500)

        expect { build_client(max_retries: 4, max_backoff: 5).get(url) }.to raise_error(Http::StatusError)
        expect(sleeps).to eq([ 2.0, 4.0, 5.0, 5.0 ])
      end

      it "adds at most 25% of jitter to each delay" do
        stub_request(:get, url).to_return(status: 500)

        expect { build_client(random: Random.new(1)).get(url) }.to raise_error(Http::StatusError)
        expect(sleeps.size).to eq(2)
        expect(sleeps[0]).to be_between(2.0, 2.5).exclusive
        expect(sleeps[1]).to be_between(4.0, 5.0).exclusive
      end

      it "draws the jitter from the injected random source, so runs are reproducible" do
        stub_request(:get, url).to_return(status: 500)

        expect { build_client(random: Random.new(1)).get(url) }.to raise_error(Http::StatusError)
        first_run = sleeps.dup
        sleeps.clear
        expect { build_client(random: Random.new(1)).get(url) }.to raise_error(Http::StatusError)

        expect(sleeps).to eq(first_run)
      end

      it "makes a single attempt when max_retries is zero" do
        stub_request(:get, url).to_return(status: 503)

        expect { build_client(max_retries: 0).get(url) }.to raise_error(Http::StatusError, /after 1 attempts/)
        expect(a_request(:get, url)).to have_been_made.once
        expect(sleeps).to be_empty
      end

      it "reports every attempt to the on_request callback" do
        stub_request(:get, url).to_return(status: 500)
        attempts = 0

        expect { build_client(on_request: ->(**) { attempts += 1 }).get(url) }.to raise_error(Http::StatusError)
        expect(attempts).to eq(3)
      end

      it "retries HEAD and POST requests in the same way" do
        stub_request(:head, url).to_return({ status: 503 }, { status: 200 })
        stub_request(:post, url).to_return({ status: 500 }, { status: 200, body: "{}" })

        expect(client.head(url).status).to eq(200)
        expect(client.post_form(url, { "a" => "1" }).status).to eq(200)
        expect(sleeps).to eq([ 2.0, 2.0 ])
      end
    end

    context "with a timeout or connection failure" do
      it "retries a connection timeout and gives up with a RequestFailedError" do
        stub_request(:get, url).to_timeout

        error = error_from { client.get(url) }

        expect(error).to be_a(Http::RequestFailedError)
        expect(error.url).to eq(url)
        expect(error.status).to be_nil
        expect(error.message).to include("GET #{url} failed after 3 attempts")
        expect(a_request(:get, url)).to have_been_made.times(3)
        expect(sleeps).to eq([ 2.0, 4.0 ])
      end

      it "retries a read timeout" do
        stub_request(:get, url).to_raise(Net::ReadTimeout)

        expect { client.get(url) }.to raise_error(Http::RequestFailedError, /TimeoutError/)
        expect(a_request(:get, url)).to have_been_made.times(3)
        expect(sleeps).to eq([ 2.0, 4.0 ])
      end

      [ Errno::ECONNREFUSED, Errno::ECONNRESET, SocketError, EOFError ].each do |failure|
        it "retries #{failure}" do
          stub_request(:get, url).to_raise(failure)

          expect { client.get(url) }.to raise_error(Http::RequestFailedError, /ConnectionFailed/)
          expect(a_request(:get, url)).to have_been_made.times(3)
          expect(sleeps).to eq([ 2.0, 4.0 ])
        end
      end

      it "returns the response when a retry succeeds" do
        stub_request(:get, url).to_timeout.then.to_raise(Errno::ECONNRESET).then.to_return(status: 200, body: "recovered")

        expect(client.get(url).body).to eq("recovered")
        expect(a_request(:get, url)).to have_been_made.times(3)
        expect(sleeps).to eq([ 2.0, 4.0 ])
      end

      it "makes a single attempt when max_retries is zero" do
        stub_request(:get, url).to_timeout

        expect { build_client(max_retries: 0).get(url) }.to raise_error(Http::RequestFailedError, /after 1 attempts/)
        expect(a_request(:get, url)).to have_been_made.once
        expect(sleeps).to be_empty
      end

      it "does not retry a TLS failure" do
        stub_request(:get, url).to_raise(OpenSSL::SSL::SSLError.new("certificate verify failed"))

        expect { client.get(url) }.to raise_error(Http::RequestFailedError, /TLS failure .* certificate verify failed/)
        expect(a_request(:get, url)).to have_been_made.once
        expect(sleeps).to be_empty
      end
    end

    context "with an unexpected HTTP status" do
      [ 400, 418, 422, 501 ].each do |status|
        it "raises a StatusError for HTTP #{status} without retrying" do
          stub_request(:get, url).to_return(status: status)

          expect { client.get(url) }.to raise_error(Http::StatusError, /unexpected HTTP #{status}/)
          expect(a_request(:get, url)).to have_been_made.once
          expect(sleeps).to be_empty
        end
      end
    end
  end

  describe "Retry-After" do
    let(:now) { Time.utc(2026, 12, 1, 12, 0, 0) }

    before { travel_to(now) }
    after { travel_back }

    it "waits for the number of seconds the server asks for" do
      stub_request(:get, url).to_return({ status: 503, headers: { "Retry-After" => "7" } }, { status: 200, body: "ok" })

      expect(client.get(url).status).to eq(200)
      expect(sleeps).to eq([ 7.0 ])
    end

    it "waits until the HTTP date the server asks for" do
      stub_request(:get, url).to_return({ status: 503, headers: { "Retry-After" => (now + 30).httpdate } }, { status: 200, body: "ok" })

      expect(client.get(url).status).to eq(200)
      expect(sleeps).to eq([ 30.0 ])
    end

    it "never waits less than its own backoff" do
      stub_request(:get, url).to_return({ status: 503, headers: { "Retry-After" => "1" } }, { status: 503, headers: { "Retry-After" => "1" } }, { status: 200 })

      client.get(url)

      expect(sleeps).to eq([ 2.0, 4.0 ])
    end

    it "uses its own backoff for a date in the past" do
      stub_request(:get, url).to_return({ status: 503, headers: { "Retry-After" => (now - 60).httpdate } }, { status: 200 })

      client.get(url)

      expect(sleeps).to eq([ 2.0 ])
    end

    it "uses its own backoff for an unreadable value" do
      stub_request(:get, url).to_return({ status: 503, headers: { "Retry-After" => "soon" } }, { status: 200 })

      client.get(url)

      expect(sleeps).to eq([ 2.0 ])
    end

    it "is honoured up to and including max_retry_after" do
      stub_request(:get, url).to_return({ status: 503, headers: { "Retry-After" => "60" } }, { status: 200 })

      build_client(max_retry_after: 60).get(url)

      expect(sleeps).to eq([ 60.0 ])
    end

    it "stops immediately when the server asks for more than max_retry_after" do
      stub_request(:get, url).to_return(status: 503, headers: { "Retry-After" => "61" })

      expect { build_client(max_retry_after: 60).get(url) }.to raise_error(Http::StatusError, /HTTP 503 after 1 attempts/)
      expect(a_request(:get, url)).to have_been_made.once
      expect(sleeps).to be_empty
    end

    it "stops immediately when the HTTP date is further away than max_retry_after" do
      stub_request(:get, url).to_return(status: 503, headers: { "Retry-After" => (now + 3600).httpdate })

      expect { client.get(url) }.to raise_error(Http::StatusError)
      expect(a_request(:get, url)).to have_been_made.once
      expect(sleeps).to be_empty
    end

    it "applies the application default of 120 seconds" do
      stub_request(:get, url).to_return(status: 503, headers: { "Retry-After" => "121" })

      expect(FeedSettings.http_max_retry_after).to eq(120.0)
      expect { client.get(url) }.to raise_error(Http::StatusError)
      expect(a_request(:get, url)).to have_been_made.once
    end
  end

  describe "rate limiting by the server (HTTP 429)" do
    it "retries with backoff and raises RateLimitedError when the retries are exhausted" do
      stub_request(:get, url).to_return(status: 429, body: "slow down")

      error = error_from { client.get(url) }

      expect(error).to be_a(Http::RateLimitedError)
      expect(error).to have_attributes(status: 429, url: url, retry_after: nil)
      expect(a_request(:get, url)).to have_been_made.times(3)
      expect(sleeps).to eq([ 2.0, 4.0 ])
    end

    it "honours Retry-After and reports it on the error" do
      stub_request(:get, url).to_return(status: 429, headers: { "Retry-After" => "30" })

      error = error_from { client.get(url) }

      expect(error).to be_a(Http::RateLimitedError)
      expect(error.retry_after).to eq(30.0)
      expect(sleeps).to eq([ 30.0, 30.0 ])
    end

    it "stops immediately when Retry-After exceeds max_retry_after" do
      stub_request(:get, url).to_return(status: 429, headers: { "Retry-After" => "3600" })

      error = error_from { client.get(url) }

      expect(error).to be_a(Http::RateLimitedError)
      expect(error.retry_after).to eq(3600.0)
      expect(a_request(:get, url)).to have_been_made.once
      expect(sleeps).to be_empty
    end

    it "returns the response when the limit clears" do
      stub_request(:get, url).to_return({ status: 429, headers: { "Retry-After" => "5" } }, { status: 200, body: "ok" })

      expect(client.get(url).body).to eq("ok")
      expect(sleeps).to eq([ 5.0 ])
    end

    it "is not reported as a generic status error" do
      stub_request(:get, url).to_return(status: 429)

      expect(error_from { client.get(url) }).not_to be_a(Http::StatusError)
    end
  end

  describe "missing pages" do
    [ 404, 410 ].each do |status|
      it "raises NotFoundError for HTTP #{status} without retrying" do
        stub_request(:get, url).to_return(status: status, body: "gone")

        error = error_from { client.get(url) }

        expect(error).to be_a(Http::NotFoundError)
        expect(error).to be_a(Http::StatusError)
        expect(error).to have_attributes(status: status, url: url)
        expect(a_request(:get, url)).to have_been_made.once
        expect(sleeps).to be_empty
      end
    end
  end

  describe "access refused by the supplier" do
    [ 401, 403, 407, 451 ].each do |status|
      it "raises BlockedError for HTTP #{status} after exactly one request" do
        stub_request(:get, url).to_return(status: status, body: "Forbidden")

        error = error_from { client.get(url) }

        expect(error).to be_a(Http::BlockedError)
        expect(error).to have_attributes(status: status, url: url)
        expect(error.message).to include("supplier.example.com refused automated access with HTTP #{status}", "not retried")
        expect(a_request(:get, url)).to have_been_made.once
        expect(sleeps).to be_empty
      end
    end

    it "makes no further request of any kind after a block" do
      stub_request(:get, url).to_return(status: 403, body: "Forbidden")

      expect { client.get(url) }.to raise_error(Http::BlockedError)
      expect(a_request(:any, /.*/)).to have_been_made.once
    end

    it "does not retry a block even when the server sends Retry-After" do
      stub_request(:get, url).to_return(status: 403, headers: { "Retry-After" => "1" })

      expect { client.get(url) }.to raise_error(Http::BlockedError)
      expect(a_request(:get, url)).to have_been_made.once
      expect(sleeps).to be_empty
    end

    it "does not retry a block even with a generous retry budget" do
      stub_request(:get, url).to_return(status: 403)

      expect { build_client(max_retries: 10).get(url) }.to raise_error(Http::BlockedError)
      expect(a_request(:get, url)).to have_been_made.once
    end

    it "stops retrying as soon as a block appears" do
      stub_request(:get, url).to_return({ status: 503 }, { status: 403 }, { status: 200, body: "never fetched" })

      expect { client.get(url) }.to raise_error(Http::BlockedError)
      expect(a_request(:get, url)).to have_been_made.twice
      expect(sleeps).to eq([ 2.0 ])
    end

    it "does not retry blocked HEAD and POST requests" do
      stub_request(:head, url).to_return(status: 403)
      stub_request(:post, url).to_return(status: 401)

      expect { client.head(url) }.to raise_error(Http::BlockedError)
      expect { client.post_form(url, { "a" => "1" }) }.to raise_error(Http::BlockedError)
      expect(a_request(:head, url)).to have_been_made.once
      expect(a_request(:post, url)).to have_been_made.once
    end

    it "is not reported as a retryable or generic status error" do
      stub_request(:get, url).to_return(status: 403)

      error = error_from { client.get(url) }

      expect(error).not_to be_a(Http::StatusError)
      expect(error).not_to be_a(Http::RequestFailedError)
    end
  end

  describe "bot challenges" do
    let(:challenge_page) { "<!DOCTYPE html><html><head><title>Just a moment...</title></head><body>Checking your browser</body></html>" }

    [ 403, 503 ].each do |status|
      it "raises BlockedError for an HTTP #{status} challenge page after exactly one request" do
        stub_request(:get, url).to_return(status: status, body: challenge_page, headers: { "Content-Type" => "text/html" })

        error = error_from { client.get(url) }

        expect(error).to be_a(Http::BlockedError)
        expect(error.status).to eq(status)
        expect(error.message).to include("a bot challenge / CAPTCHA", "not retried", "no attempt was made to bypass")
        expect(a_request(:get, url)).to have_been_made.once
        expect(sleeps).to be_empty
      end

      it "raises BlockedError for HTTP #{status} with a cf-mitigated: challenge header" do
        stub_request(:get, url).to_return(status: status, body: "", headers: { "cf-mitigated" => "challenge" })

        expect { client.get(url) }.to raise_error(Http::BlockedError, /bot challenge/)
        expect(a_request(:get, url)).to have_been_made.once
        expect(sleeps).to be_empty
      end
    end

    it "treats a challenge served with HTTP 429 as a block, not as rate limiting" do
      stub_request(:get, url).to_return(status: 429, body: "Please complete the CAPTCHA to continue")

      expect { client.get(url) }.to raise_error(Http::BlockedError)
      expect(a_request(:get, url)).to have_been_made.once
    end

    it "treats a cf-mitigated: challenge header as a block whatever the status" do
      stub_request(:get, url).to_return(status: 200, body: "<html></html>", headers: { "cf-mitigated" => "challenge" })

      expect { client.get(url) }.to raise_error(Http::BlockedError)
      expect(a_request(:get, url)).to have_been_made.once
    end

    it "recognises the markers regardless of letter case" do
      stub_request(:get, url).to_return(status: 503, body: "<title>JUST A MOMENT...</title>")

      expect { client.get(url) }.to raise_error(Http::BlockedError)
      expect(a_request(:get, url)).to have_been_made.once
    end

    it "does not mistake an ordinary 503 for a challenge" do
      stub_request(:get, url).to_return(status: 503, body: "Service temporarily unavailable")

      expect { client.get(url) }.to raise_error(Http::StatusError)
      expect(a_request(:get, url)).to have_been_made.times(3)
    end

    it "does not mistake a successful page that mentions a marker for a challenge" do
      stub_request(:get, url).to_return(status: 200, body: "<p>Just a moment... our captcha-free checkout is loading</p>")

      expect(client.get(url).status).to eq(200)
    end
  end

  describe "response size limit" do
    it "raises ResponseTooLargeError for a body larger than max_response_bytes" do
      stub_request(:get, url).to_return(status: 200, body: "x" * 1025)

      error = error_from { build_client(max_response_bytes: 1024).get(url) }

      expect(error).to be_a(Http::ResponseTooLargeError)
      expect(error.url).to eq(url)
      expect(error.message).to include("exceeds 1024 bytes")
    end

    it "does not retry an oversized response" do
      stub_request(:get, url).to_return(status: 200, body: "x" * 1025)

      expect { build_client(max_response_bytes: 1024).get(url) }.to raise_error(Http::ResponseTooLargeError)
      expect(a_request(:get, url)).to have_been_made.once
      expect(sleeps).to be_empty
    end

    it "accepts a body of exactly max_response_bytes" do
      stub_request(:get, url).to_return(status: 200, body: "x" * 1024)

      expect(build_client(max_response_bytes: 1024).get(url).body.bytesize).to eq(1024)
    end

    it "counts bytes, not characters" do
      stub_request(:get, url).to_return(status: 200, body: "é" * 600, headers: { "Content-Type" => "text/html; charset=UTF-8" })

      expect { build_client(max_response_bytes: 1024).get(url) }.to raise_error(Http::ResponseTooLargeError)
    end

    it "limits error responses as well" do
      stub_request(:get, url).to_return(status: 500, body: "x" * 1025)

      expect { build_client(max_response_bytes: 1024).get(url) }.to raise_error(Http::ResponseTooLargeError)
      expect(a_request(:get, url)).to have_been_made.once
    end

    it "defaults to five megabytes" do
      expect(FeedSettings.http_max_response_bytes).to eq(5_000_000)
    end
  end

  describe "redirects" do
    let(:final_url) { "https://cdn.example.com/files/final" }

    [ 301, 302, 303, 307, 308 ].each do |status|
      it "follows an HTTP #{status} redirect to an allow-listed host" do
        stub_request(:get, url).to_return(status: status, headers: { "Location" => final_url })
        stub_request(:get, final_url).to_return(status: 200, body: "final")

        response = client.get(url)

        expect(response).to have_attributes(status: 200, body: "final", url: final_url, redirects: 1)
        expect(a_request(:get, url)).to have_been_made.once
        expect(a_request(:get, final_url)).to have_been_made.once
      end
    end

    it "resolves a relative Location against the current URL" do
      stub_request(:get, url).to_return(status: 302, headers: { "Location" => "/products/1-renamed?ref=old" })
      stub_request(:get, "#{base}/products/1-renamed?ref=old").to_return(status: 200, body: "renamed")

      expect(client.get(url)).to have_attributes(body: "renamed", url: "#{base}/products/1-renamed?ref=old", redirects: 1)
    end

    it "follows HEAD redirects" do
      stub_request(:head, url).to_return(status: 301, headers: { "Location" => final_url })
      stub_request(:head, final_url).to_return(status: 200, headers: { "Content-Type" => "image/png" })

      expect(client.head(url)).to have_attributes(status: 200, url: final_url, redirects: 1)
    end

    it "refuses a redirect to a host that is not on the allow-list" do
      stub_request(:get, url).to_return(status: 302, headers: { "Location" => "https://evil.com/collect" })

      expect { client.get(url) }.to raise_error(Http::UnsafeUrlError, /host evil\.com is not on the allow-list/)
      expect(a_request(:any, /evil\.com/)).not_to have_been_made
      expect(a_request(:any, /.*/)).to have_been_made.once
    end

    it "refuses a redirect to an allow-listed host that resolves to a private address" do
      resolver = ->(host) { host == "internal.example.com" ? [ "10.0.0.5" ] : [ NetworkStubs::PUBLIC_ADDRESS ] }
      guard = Http::UrlGuard.new(allowed_hosts: [ "supplier.example.com", "internal.example.com" ], resolver: resolver)
      stub_request(:get, url).to_return(status: 302, headers: { "Location" => "https://internal.example.com/admin" })

      expect { build_client(guard: guard).get(url) }.to raise_error(Http::UnsafeUrlError, /resolves to a non-public address/)
      expect(a_request(:any, /internal\.example\.com/)).not_to have_been_made
    end

    it "refuses a redirect to an IP address such as the cloud metadata service" do
      stub_request(:get, url).to_return(status: 302, headers: { "Location" => "https://169.254.169.254/latest/meta-data/" })

      expect { client.get(url) }.to raise_error(Http::UnsafeUrlError, /IP address literals/)
      expect(a_request(:any, /169\.254/)).not_to have_been_made
    end

    it "refuses a redirect that downgrades to http" do
      stub_request(:get, url).to_return(status: 301, headers: { "Location" => "http://supplier.example.com/products/1" })

      expect { client.get(url) }.to raise_error(Http::UnsafeUrlError, /scheme "http" is not allowed/)
      expect(a_request(:get, "http://supplier.example.com/products/1")).not_to have_been_made
    end

    it "refuses a redirect to a non-default port or with credentials" do
      stub_request(:get, url).to_return(status: 302, headers: { "Location" => "https://supplier.example.com:8443/admin" })
      stub_request(:get, "#{base}/other").to_return(status: 302, headers: { "Location" => "https://supplier.example.com@evil.com/" })

      expect { client.get(url) }.to raise_error(Http::UnsafeUrlError, /non-default port/)
      expect { client.get("#{base}/other") }.to raise_error(Http::UnsafeUrlError, /credentials/)
    end

    it "validates every hop of a redirect chain" do
      stub_request(:get, url).to_return(status: 302, headers: { "Location" => final_url })
      stub_request(:get, final_url).to_return(status: 302, headers: { "Location" => "https://evil.com/collect" })

      expect { client.get(url) }.to raise_error(Http::UnsafeUrlError)
      expect(a_request(:get, final_url)).to have_been_made.once
      expect(a_request(:any, /evil\.com/)).not_to have_been_made
    end

    context "with a chain of redirects" do
      before do
        (1..4).each do |hop|
          stub_request(:get, "#{base}/hop/#{hop}").to_return(status: 302, headers: { "Location" => "/hop/#{hop + 1}" })
        end
        stub_request(:get, "#{base}/hop/5").to_return(status: 200, body: "arrived")
      end

      it "follows up to max_redirects redirects" do
        response = build_client(max_redirects: 4).get("#{base}/hop/1")

        expect(response).to have_attributes(status: 200, body: "arrived", url: "#{base}/hop/5", redirects: 4)
      end

      it "raises TooManyRedirectsError beyond the limit" do
        error = error_from { build_client(max_redirects: 3).get("#{base}/hop/1") }

        expect(error).to be_a(Http::TooManyRedirectsError)
        expect(error.url).to eq("#{base}/hop/1")
        expect(error.message).to include("More than 3 redirects")
        expect(a_request(:get, "#{base}/hop/4")).to have_been_made.once
        expect(a_request(:get, "#{base}/hop/5")).not_to have_been_made
      end

      it "uses the application default of three redirects" do
        expect(FeedSettings.http_max_redirects).to eq(3)
        expect { client.get("#{base}/hop/1") }.to raise_error(Http::TooManyRedirectsError)
        expect(client.get("#{base}/hop/2").redirects).to eq(3)
      end
    end

    it "raises TooManyRedirectsError for a redirect loop" do
      stub_request(:get, url).to_return(status: 302, headers: { "Location" => "#{base}/products/2" })
      stub_request(:get, "#{base}/products/2").to_return(status: 302, headers: { "Location" => url })

      expect { client.get(url) }.to raise_error(Http::TooManyRedirectsError)
      expect(a_request(:any, /.*/)).to have_been_made.times(4)
    end

    [ 301, 302, 303, 307, 308 ].each do |status|
      it "raises instead of following an HTTP #{status} redirect of a POST" do
        stub_request(:post, url).to_return(status: status, headers: { "Location" => final_url })

        error = error_from { client.post_form(url, { "a" => "1" }) }

        expect(error).to be_a(Http::StatusError)
        expect(error.status).to eq(status)
        expect(error.message).to include("Unexpected redirect (HTTP #{status}) for POST #{url}")
        expect(a_request(:any, final_url)).not_to have_been_made
        expect(a_request(:post, url)).to have_been_made.once
      end
    end

    it "raises a StatusError for a redirect without a Location header" do
      stub_request(:get, url).to_return(status: 302)

      expect { client.get(url) }.to raise_error(Http::StatusError, /Redirect without Location header/)
    end

    # Suspected application bug: Client#perform passes the Location header to
    # URI.join outside the guard, so a Location that Ruby cannot parse escapes as
    # URI::InvalidURIError instead of one of the Http errors that callers rescue.
    it "raises an Http error for a redirect whose Location is not a valid URL" do
      stub_request(:get, url).to_return(status: 302, headers: { "Location" => "/products/1 renamed" })

      expect { client.get(url) }.to raise_error(Http::Error)
    end

    it "does not pause between redirect hops" do
      stub_request(:get, url).to_return(status: 302, headers: { "Location" => final_url })
      stub_request(:get, final_url).to_return(status: 200)

      client.get(url)

      expect(sleeps).to be_empty
    end
  end

  describe "#fetch_robots" do
    let(:robots_url) { "#{base}/robots.txt" }

    it "returns the status and the body" do
      stub_request(:get, robots_url).to_return(status: 200, body: "User-agent: *\nDisallow: /private/\n", headers: { "Content-Type" => "text/plain" })

      expect(client.fetch_robots(robots_url)).to eq([ 200, "User-agent: *\nDisallow: /private/\n" ])
    end

    it "asks for plain text and identifies itself" do
      stub_request(:get, robots_url).to_return(status: 200, body: "")

      client.fetch_robots(robots_url)

      expect(a_request(:get, robots_url).with(headers: { "Accept" => "text/plain,*/*;q=0.1", "User-Agent" => FeedSettings.user_agent })).to have_been_made.once
    end

    [ 404, 410 ].each do |status|
      it "returns [#{status}, \"\"] instead of raising NotFoundError" do
        stub_request(:get, robots_url).to_return(status: status, body: "Not found")

        expect(client.fetch_robots(robots_url)).to eq([ status, "" ])
      end
    end

    it "returns the status instead of raising BlockedError, after a single request" do
      stub_request(:get, robots_url).to_return(status: 403, body: "Forbidden")

      expect(client.fetch_robots(robots_url)).to eq([ 403, "" ])
      expect(a_request(:get, robots_url)).to have_been_made.once
    end

    it "returns the status instead of raising StatusError once the retries are exhausted" do
      stub_request(:get, robots_url).to_return(status: 500)

      expect(client.fetch_robots(robots_url)).to eq([ 500, "" ])
      expect(a_request(:get, robots_url)).to have_been_made.times(3)
    end

    it "returns the status instead of raising RateLimitedError" do
      stub_request(:get, robots_url).to_return(status: 429)

      expect(client.fetch_robots(robots_url)).to eq([ 429, "" ])
    end

    it "returns 599 when robots.txt cannot be reached" do
      stub_request(:get, robots_url).to_timeout

      expect(client.fetch_robots(robots_url)).to eq([ 599, "" ])
    end

    it "returns 599 for a TLS failure" do
      stub_request(:get, robots_url).to_raise(OpenSSL::SSL::SSLError)

      expect(client.fetch_robots(robots_url)).to eq([ 599, "" ])
    end

    it "returns 599 for an oversized robots.txt" do
      stub_request(:get, robots_url).to_return(status: 200, body: "x" * 1025)

      expect(build_client(max_response_bytes: 1024).fetch_robots(robots_url)).to eq([ 599, "" ])
    end

    it "returns 599 for a redirect loop" do
      stub_request(:get, robots_url).to_return(status: 301, headers: { "Location" => robots_url })

      expect(client.fetch_robots(robots_url)).to eq([ 599, "" ])
    end

    it "follows a redirect to an allow-listed host" do
      stub_request(:get, robots_url).to_return(status: 301, headers: { "Location" => "https://cdn.example.com/robots.txt" })
      stub_request(:get, "https://cdn.example.com/robots.txt").to_return(status: 200, body: "User-agent: *\nDisallow:\n")

      expect(client.fetch_robots(robots_url)).to eq([ 200, "User-agent: *\nDisallow:\n" ])
    end

    it "still refuses unsafe URLs" do
      stub_request(:get, robots_url).to_return(status: 301, headers: { "Location" => "https://evil.com/robots.txt" })

      expect { client.fetch_robots("https://evil.com/robots.txt") }.to raise_error(Http::UnsafeUrlError)
      expect { client.fetch_robots(robots_url) }.to raise_error(Http::UnsafeUrlError)
      expect(a_request(:any, /evil\.com/)).not_to have_been_made
    end

    it "does not consult the robots policy for robots.txt itself" do
      robots = instance_double(Http::RobotsPolicy)
      stub_request(:get, robots_url).to_return(status: 200, body: "User-agent: *\n")

      expect(build_client(robots: robots).fetch_robots(robots_url).first).to eq(200)
    end
  end

  describe "the robots policy" do
    let(:robots) { instance_double(Http::RobotsPolicy, check!: nil) }

    it "is consulted with the validated URL before the request" do
      stub_request(:get, url).to_return(status: 200)

      build_client(robots: robots).get(url)

      expect(robots).to have_received(:check!).with(URI(url)).once
    end

    it "prevents the request when it refuses the URL" do
      allow(robots).to receive(:check!).and_raise(Http::RobotsDisallowedError.new("disallowed", url: url))
      stub_request(:get, url).to_return(status: 200)

      expect { build_client(robots: robots).get(url) }.to raise_error(Http::RobotsDisallowedError)
      expect(a_request(:get, url)).not_to have_been_made
    end

    it "is not consulted for a URL the guard refuses" do
      expect { build_client(robots: robots).get("https://evil.com/") }.to raise_error(Http::UnsafeUrlError)
      expect(robots).not_to have_received(:check!)
    end
  end

  describe "request spacing" do
    let(:now) { Time.zone.local(2026, 12, 1, 12, 0, 0) }

    before do
      travel_to(now)
      stub_request(:get, url).to_return(status: 200)
      stub_request(:get, "https://cdn.example.com/a.jpg").to_return(status: 200)
    end

    after { travel_back }

    it "does not space requests unless an interval is configured" do
      3.times { client.get(url) }

      expect(sleeps).to be_empty
      expect(HttpThrottle.count).to eq(0)
    end

    it "spaces requests to one host by the interval for that host" do
      client = build_client(interval_for: ->(_host) { 3 }, sleeper: passing_time)

      3.times { client.get(url) }

      expect(sleeps).to eq([ 3.0, 3.0 ])
    end

    it "asks for the interval of each host separately" do
      intervals = { "supplier.example.com" => 10, "cdn.example.com" => 0.5 }
      client = build_client(interval_for: ->(host) { intervals.fetch(host) }, sleeper: passing_time)

      client.get(url)
      client.get("https://cdn.example.com/a.jpg")
      client.get("https://cdn.example.com/a.jpg")
      client.get(url)

      expect(sleeps).to eq([ 0.5, 9.5 ])
    end

    it "shares the spacing between clients" do
      first = build_client(interval_for: ->(_host) { 3 })
      second = build_client(interval_for: ->(_host) { 3 })

      first.get(url)
      second.get(url)

      expect(sleeps).to eq([ 3.0 ])
    end
  end

  describe ".for_supplier" do
    let(:now) { Time.zone.local(2026, 12, 1, 12, 0, 0) }
    let(:robots_body) { "User-agent: *\nDisallow: /private/\n" }
    let(:configuration) do
      { "robots_policy" => "enforce", "allowed_hosts" => [ "cdn.example.com" ], "min_request_interval_seconds" => 4, "asset_request_interval_seconds" => 0.5 }
    end
    let(:supplier) { create(:supplier, base_url: base, configuration: configuration) }

    before do
      travel_to(now)
      stub_request(:get, "#{base}/robots.txt").to_return(status: 200, body: robots_body, headers: { "Content-Type" => "text/plain" })
      stub_request(:get, url).to_return(status: 200, body: "product")
      stub_request(:get, "https://cdn.example.com/a.jpg").to_return(status: 200, body: "jpeg")
    end

    after { travel_back }

    it "allows the supplier's host and its configured asset hosts only" do
      client = described_class.for_supplier(supplier)

      expect(client.get(url).body).to eq("product")
      expect(client.get("https://cdn.example.com/a.jpg").body).to eq("jpeg")
      expect { client.get("https://evil.com/") }.to raise_error(Http::UnsafeUrlError, /not on the allow-list/)
    end

    it "installs the supplier's robots policy" do
      client = described_class.for_supplier(supplier)

      expect(client.robots).to be_a(Http::RobotsPolicy)
      expect { client.get("#{base}/private/1") }.to raise_error(Http::RobotsDisallowedError)
    end

    it "fetches robots.txt once, through the same guarded client" do
      client = described_class.for_supplier(supplier)

      2.times { client.get(url) }

      expect(a_request(:get, "#{base}/robots.txt").with(headers: { "User-Agent" => FeedSettings.user_agent })).to have_been_made.once
    end

    it "spaces requests to the supplier by its minimum interval" do
      client = described_class.for_supplier(supplier, sleeper: passing_time)

      3.times { client.get(url) }

      expect(client.interval_for.call("supplier.example.com")).to eq(4.0)
      expect(sleeps).to eq([ 4.0, 4.0, 4.0 ])
    end

    context "when robots.txt asks for a longer crawl delay" do
      let(:robots_body) { "User-agent: *\nCrawl-delay: 20\nDisallow: /private/\n" }

      it "spaces requests to the supplier by the crawl delay" do
        client = described_class.for_supplier(supplier, sleeper: passing_time)

        3.times { client.get(url) }

        expect(client.interval_for.call("supplier.example.com")).to eq(20.0)
        expect(sleeps).to eq([ 4.0, 20.0, 20.0 ])
      end
    end

    it "spaces requests to asset hosts by the shorter asset interval" do
      client = described_class.for_supplier(supplier, sleeper: passing_time)

      3.times { client.get("https://cdn.example.com/a.jpg") }

      expect(client.interval_for.call("cdn.example.com")).to eq(0.5)
      expect(sleeps).to eq([ 0.5, 0.5 ])
    end

    it "passes overrides and the on_request callback to the client" do
      requested = []
      client = described_class.for_supplier(supplier, on_request: ->(**request) { requested << request[:url] }, user_agent: "ExampleFeed/2.0")

      client.get(url)

      expect(client.user_agent).to eq("ExampleFeed/2.0")
      expect(requested).to eq([ "#{base}/robots.txt", url ])
      expect(a_request(:get, url).with(headers: { "User-Agent" => "ExampleFeed/2.0" })).to have_been_made.once
    end
  end
end

RSpec.describe Http::Response do
  def response(**attributes)
    described_class.new(status: 200, headers: {}, body: "", url: "https://supplier.example.com/", redirects: 0, **attributes)
  end

  it "is successful for 2xx statuses only" do
    expect(response(status: 200)).to be_success
    expect(response(status: 204)).to be_success
    expect(response(status: 199)).not_to be_success
    expect(response(status: 301)).not_to be_success
    expect(response(status: 404)).not_to be_success
  end

  it "looks headers up case-insensitively" do
    headers = { "content-type" => "Text/HTML; charset=UTF-8" }

    expect(response(headers: headers).header("Content-Type")).to eq("Text/HTML; charset=UTF-8")
    expect(response(headers: headers).header(:"content-type")).to eq("Text/HTML; charset=UTF-8")
    expect(response(headers: headers).header("ETag")).to be_nil
  end

  it "extracts the bare, lowercase media type" do
    expect(response(headers: { "content-type" => "Text/HTML; charset=UTF-8" }).content_type).to eq("text/html")
    expect(response(headers: { "content-type" => "application/json" }).content_type).to eq("application/json")
    expect(response.content_type).to eq("")
  end
end

RSpec.describe Http::Error do
  it "carries the URL and the status" do
    error = described_class.new("boom", url: "https://supplier.example.com/a", status: 500)

    expect(error).to have_attributes(message: "boom", url: "https://supplier.example.com/a", status: 500)
  end

  it "is the common ancestor of every error the HTTP layer raises" do
    [
      Http::RequestFailedError, Http::StatusError, Http::NotFoundError, Http::BlockedError, Http::RateLimitedError,
      Http::RobotsDisallowedError, Http::UnsafeUrlError, Http::ResponseTooLargeError, Http::TooManyRedirectsError
    ].each do |error_class|
      expect(error_class.ancestors).to include(described_class)
    end
  end

  it "keeps blocks, rate limits and unsafe URLs apart from retryable status errors" do
    expect(Http::NotFoundError.ancestors).to include(Http::StatusError)
    [ Http::BlockedError, Http::RateLimitedError, Http::UnsafeUrlError, Http::RobotsDisallowedError ].each do |error_class|
      expect(error_class.ancestors).not_to include(Http::StatusError)
      expect(error_class.ancestors).not_to include(Http::RequestFailedError)
    end
  end

  it "lets RateLimitedError carry the requested pause" do
    error = Http::RateLimitedError.new("slow down", retry_after: 30.0, url: "https://supplier.example.com/a", status: 429)

    expect(error).to have_attributes(retry_after: 30.0, status: 429, url: "https://supplier.example.com/a")
  end
end
