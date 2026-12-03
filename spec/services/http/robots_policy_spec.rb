require "rails_helper"

RSpec.describe Http::RobotsPolicy do
  subject(:policy) { described_class.new(supplier, fetcher: fetcher) }

  let(:base) { "https://supplier.example.com" }
  let(:configuration) { { "robots_policy" => "enforce" } }
  let(:supplier) { create(:supplier, base_url: base, configuration: configuration) }
  let(:robots_status) { 200 }
  let(:robots_body) { "User-agent: *\nDisallow: /private/\n" }
  let(:fetched_urls) { [] }
  let(:fetcher) do
    lambda do |url|
      fetched_urls << url
      [ robots_status, robots_body ]
    end
  end

  def uri(path)
    URI("#{base}#{path}")
  end

  def policy_serving(body, status: 200, **options)
    described_class.new(supplier, fetcher: ->(_url) { [ status, body ] }, **options)
  end

  describe "#check!" do
    context "when the policy is enforced" do
      it "raises for a URL that robots.txt disallows" do
        expect { policy.check!(uri("/private/page")) }.to raise_error(Http::RobotsDisallowedError) do |error|
          expect(error.url).to eq("#{base}/private/page")
          expect(error.message).to include("supplier.example.com", "/private/page", "HandsomeCakeSupplierFeed", "matched group: *")
        end
      end

      it "does not raise for a URL that robots.txt allows" do
        expect(policy.check!(uri("/products/1"))).to be_nil
      end

      it "fetches robots.txt from the root of the supplier's base URL" do
        policy.check!(uri("/products/1"))

        expect(fetched_urls).to eq([ "#{base}/robots.txt" ])
      end

      it "is the default when the supplier does not configure a policy" do
        supplier = create(:supplier, base_url: base, configuration: {})

        expect { described_class.new(supplier, fetcher: fetcher).check!(uri("/private/page")) }.to raise_error(Http::RobotsDisallowedError)
      end

      it "takes the query string into account" do
        policy = policy_serving("User-agent: *\nDisallow: /*?_bc_fsnf=1*\n")

        expect { policy.check!(uri("/shop-all/?_bc_fsnf=1&brand=5")) }.to raise_error(Http::RobotsDisallowedError)
        expect(policy.check!(uri("/shop-all/?sort=newest"))).to be_nil
      end

      it "checks a URL without a path as the root path" do
        policy = policy_serving("User-agent: *\nDisallow: /$\n")

        expect { policy.check!(URI(base)) }.to raise_error(Http::RobotsDisallowedError)
        expect(policy.check!(uri("/products/1"))).to be_nil
      end

      it "applies the group that names this application's user-agent token" do
        policy = policy_serving("User-agent: *\nDisallow: /\n\nUser-agent: HandsomeCakeSupplierFeed\nDisallow: /private/\n")

        expect(policy.check!(uri("/products/1"))).to be_nil
        expect { policy.check!(uri("/private/page")) }.to raise_error(Http::RobotsDisallowedError, /matched group: handsomecakesupplierfeed/)
      end

      it "matches groups with the configured user-agent token" do
        policy = policy_serving("User-agent: CustomFeed\nDisallow: /custom/\n", user_agent_token: "CustomFeed")

        expect { policy.check!(uri("/custom/page")) }.to raise_error(Http::RobotsDisallowedError, /for CustomFeed/)
      end
    end

    context "when the operator recorded the supplier's permission" do
      let(:configuration) { { "robots_policy" => "permission_granted" } }

      it "does not raise for a URL that robots.txt disallows" do
        expect(policy.check!(uri("/private/page"))).to be_nil
      end

      it "still fetches robots.txt" do
        policy.check!(uri("/private/page"))

        expect(fetched_urls).to eq([ "#{base}/robots.txt" ])
      end

      it "keeps the verdict visible" do
        verdict = policy.verdict_for(uri("/private/page"))

        expect(verdict.allowed).to be(false)
        expect(verdict.enforced).to be(false)
        expect(verdict.matched_agent).to eq("*")
      end
    end

    context "with URLs that the supplier's robots.txt does not govern" do
      let(:robots_body) { "User-agent: *\nDisallow: /\n" }

      it "does not check other hosts and does not fetch robots.txt for them" do
        expect(policy.check!(URI("https://cdn.example.com/images/1.jpg"))).to be_nil
        expect(fetched_urls).to be_empty
      end

      it "does not check robots.txt itself" do
        expect(policy.check!(uri("/robots.txt"))).to be_nil
        expect(fetched_urls).to be_empty
      end

      it "governs the supplier host whatever its letter case" do
        expect { policy.check!(URI("https://SUPPLIER.Example.com/page")) }.to raise_error(Http::RobotsDisallowedError)
      end
    end
  end

  describe "#verdict_for" do
    it "describes a disallowed URL under an enforced policy" do
      verdict = policy.verdict_for(uri("/private/page"))

      expect(verdict).to have_attributes(allowed: false, enforced: true, matched_agent: "*", crawl_delay: nil)
    end

    it "describes an allowed URL together with the crawl delay" do
      policy = policy_serving("User-agent: *\nCrawl-delay: 7\nDisallow: /private/\n")

      expect(policy.verdict_for(uri("/products/1"))).to have_attributes(allowed: true, enforced: true, matched_agent: "*", crawl_delay: 7.0)
    end
  end

  describe "#request_interval" do
    let(:configuration) { { "robots_policy" => "enforce", "min_request_interval_seconds" => 4 } }

    it "is the supplier's minimum interval when robots.txt states no crawl delay" do
      expect(policy.request_interval).to eq(4.0)
    end

    it "is the application default when the supplier configures no interval" do
      supplier = create(:supplier, base_url: base, configuration: {})

      expect(FeedSettings.default_request_interval).to eq(5.0)
      expect(described_class.new(supplier, fetcher: fetcher).request_interval).to eq(5.0)
    end

    context "when robots.txt states a longer crawl delay" do
      let(:robots_body) { "User-agent: *\nCrawl-delay: 20\nDisallow: /private/\n" }

      it "honours the crawl delay" do
        expect(policy.request_interval).to eq(20.0)
      end
    end

    context "when robots.txt states a shorter crawl delay" do
      let(:robots_body) { "User-agent: *\nCrawl-delay: 1\n" }

      it "keeps the supplier's minimum interval" do
        expect(policy.request_interval).to eq(4.0)
      end
    end

    context "when the operator recorded the supplier's permission" do
      let(:configuration) { { "robots_policy" => "permission_granted", "min_request_interval_seconds" => 4 } }
      let(:robots_body) { "User-agent: *\nCrawl-delay: 20\nDisallow: /\n" }

      it "still honours the crawl delay" do
        expect(policy.check!(uri("/shop-all/"))).to be_nil
        expect(policy.request_interval).to eq(20.0)
        expect(fetched_urls.size).to eq(1)
      end
    end

    it "uses the crawl delay of the group that governs this application" do
      policy = policy_serving("User-agent: *\nCrawl-delay: 30\n\nUser-agent: HandsomeCakeSupplierFeed\nCrawl-delay: 12\n")

      expect(policy.request_interval).to eq(12.0)
    end
  end

  describe "caching on the supplier row" do
    let(:now) { Time.zone.local(2026, 12, 1, 12, 0, 0) }

    before { travel_to(now) }
    after { travel_back }

    # A policy for a freshly loaded supplier, as another process would build it.
    def new_policy(**options)
      described_class.new(Supplier.find(supplier.id), fetcher: fetcher, **options)
    end

    it "stores the status, the body and the fetch time in the database" do
      policy.check!(uri("/products/1"))

      expect(supplier.reload).to have_attributes(robots_txt_status: 200, robots_txt_body: robots_body, robots_txt_fetched_at: now)
    end

    it "fetches once for many checks through one policy" do
      3.times { |n| policy.check!(uri("/products/#{n}")) }
      policy.request_interval

      expect(fetched_urls.size).to eq(1)
    end

    it "does not refetch for a second policy within the TTL" do
      policy.check!(uri("/products/1"))
      travel 23.hours

      expect { new_policy.check!(uri("/private/page")) }.to raise_error(Http::RobotsDisallowedError)
      expect(fetched_urls.size).to eq(1)
    end

    it "serves the crawl delay from the cache as well" do
      supplier.update_columns(robots_txt_status: 200, robots_txt_body: "User-agent: *\nCrawl-delay: 9\n", robots_txt_fetched_at: 1.hour.ago)

      expect(new_policy.request_interval).to eq(9.0)
      expect(fetched_urls).to be_empty
    end

    it "refetches once the cached copy is older than the TTL" do
      policy.check!(uri("/products/1"))
      travel 25.hours
      new_policy.check!(uri("/products/1"))

      expect(fetched_urls.size).to eq(2)
      expect(supplier.reload.robots_txt_fetched_at).to eq(now + 25.hours)
    end

    it "replaces the cached rules when it refetches" do
      policy.check!(uri("/products/1"))
      travel 25.hours
      refreshed = described_class.new(Supplier.find(supplier.id), fetcher: ->(_url) { [ 200, "User-agent: *\nDisallow: /products/\n" ] })

      expect { refreshed.check!(uri("/products/1")) }.to raise_error(Http::RobotsDisallowedError)
      expect(supplier.reload.robots_txt_body).to eq("User-agent: *\nDisallow: /products/\n")
    end

    it "honours a custom TTL" do
      policy.check!(uri("/products/1"))
      travel 2.minutes
      new_policy(ttl: 60).check!(uri("/products/1"))

      expect(fetched_urls.size).to eq(2)
    end

    it "stores at most 500,000 bytes of the body" do
      policy_serving("User-agent: *\nDisallow: /private/\n#{'#' * 600_000}").check!(uri("/products/1"))

      expect(supplier.reload.robots_txt_body.bytesize).to eq(500_000)
    end
  end

  describe "when robots.txt is missing or unreachable" do
    [ 404, 410 ].each do |status|
      context "with HTTP #{status}" do
        let(:robots_status) { status }
        let(:robots_body) { "" }

        it "allows everything" do
          expect(policy.check!(uri("/private/page"))).to be_nil
          expect(policy.check!(uri("/"))).to be_nil
          expect(policy.verdict_for(uri("/anything"))).to have_attributes(allowed: true, matched_agent: nil)
        end
      end
    end

    it "ignores the body of a missing robots.txt" do
      expect(policy_serving("User-agent: *\nDisallow: /\n", status: 404).check!(uri("/products/1"))).to be_nil
    end

    [ 500, 502, 503, 599 ].each do |status|
      context "with HTTP #{status}" do
        let(:robots_status) { status }
        let(:robots_body) { "" }

        it "disallows everything" do
          expect { policy.check!(uri("/products/1")) }.to raise_error(Http::RobotsDisallowedError)
          expect { policy.check!(uri("/")) }.to raise_error(Http::RobotsDisallowedError)
        end
      end
    end

    context "when robots.txt itself is rate limited (HTTP 429)" do
      let(:robots_status) { 429 }
      let(:robots_body) { "" }

      it "disallows everything" do
        expect { policy.check!(uri("/products/1")) }.to raise_error(Http::RobotsDisallowedError)
      end
    end

    context "when the operator recorded the supplier's permission" do
      let(:configuration) { { "robots_policy" => "permission_granted", "min_request_interval_seconds" => 4 } }
      let(:robots_status) { 503 }
      let(:robots_body) { "" }

      it "does not block requests but still reports the verdict" do
        expect(policy.check!(uri("/products/1"))).to be_nil
        expect(policy.verdict_for(uri("/products/1"))).to have_attributes(allowed: false, enforced: false)
        expect(policy.request_interval).to eq(4.0)
      end
    end

    it "allows everything for an empty robots.txt" do
      expect(policy_serving("").check!(uri("/private/page"))).to be_nil
    end
  end

  describe "through Http::Client.for_supplier" do
    let(:robots_url) { "#{base}/robots.txt" }
    let(:product_url) { "#{base}/private/product-1/" }
    let(:allowed_url) { "#{base}/products/1" }
    let(:client) { Http::Client.for_supplier(supplier, max_retries: 0) }

    def stub_robots(body: robots_body, status: 200)
      stub_request(:get, robots_url).to_return(status: status, body: body, headers: { "Content-Type" => "text/plain" })
    end

    before do
      stub_request(:any, product_url).to_return(status: 200, body: "<html>product</html>")
      stub_request(:get, allowed_url).to_return(status: 200, body: "<html>allowed</html>")
    end

    context "when the policy is enforced" do
      it "raises before any product request is made" do
        stub_robots

        expect { client.get(product_url) }.to raise_error(Http::RobotsDisallowedError)
        expect(a_request(:get, product_url)).not_to have_been_made
        expect(a_request(:get, robots_url)).to have_been_made.once
      end

      it "requests nothing but robots.txt" do
        stub_robots

        expect { client.get(product_url) }.to raise_error(Http::RobotsDisallowedError)
        expect(a_request(:any, /.*/)).to have_been_made.once
      end

      it "also refuses HEAD and POST requests to a disallowed URL" do
        stub_robots

        expect { client.head(product_url) }.to raise_error(Http::RobotsDisallowedError)
        expect { client.post_form(product_url, { "a" => "1" }) }.to raise_error(Http::RobotsDisallowedError)
        expect(a_request(:any, product_url)).not_to have_been_made
      end

      it "fetches URLs that robots.txt allows" do
        stub_robots

        expect(client.get(allowed_url).body).to eq("<html>allowed</html>")
        expect(a_request(:get, robots_url)).to have_been_made.once
      end

      it "refuses the catalogue of the supplier's real robots.txt, which disallows it for generic crawlers" do
        supplier = create(:supplier, base_url: FncHelpers::FNC_BASE)
        stub_fnc_robots
        stub_fnc_catalog

        expect { Http::Client.for_supplier(supplier).get(FncHelpers::FNC_CATALOG_URL) }
          .to raise_error(Http::RobotsDisallowedError, %r{disallows /shop-all/})
        expect(a_request(:get, FncHelpers::FNC_CATALOG_URL)).not_to have_been_made
      end

      it "checks every redirect hop" do
        stub_robots
        stub_request(:get, "#{base}/products/moved").to_return(status: 302, headers: { "Location" => "/private/product-1/" })

        expect { client.get("#{base}/products/moved") }.to raise_error(Http::RobotsDisallowedError)
        expect(a_request(:get, product_url)).not_to have_been_made
      end

      # Suspected application bug: UrlGuard accepts "supplier.example.com." as the
      # allow-listed host, but RobotsPolicy#governed? compares the raw host and so
      # treats the same site as a different, ungoverned host.
      it "refuses a disallowed URL whose host is written with a trailing dot" do
        stub_robots

        expect { client.get("https://supplier.example.com./private/product-1/") }.to raise_error(Http::RobotsDisallowedError)
        expect(a_request(:get, product_url)).not_to have_been_made
      end

      it "allows everything when robots.txt is missing" do
        stub_robots(status: 404, body: "Not found")

        expect(client.get(product_url).status).to eq(200)
      end

      it "disallows everything when robots.txt answers with a server error" do
        stub_robots(status: 503, body: "")

        expect { client.get(product_url) }.to raise_error(Http::RobotsDisallowedError)
        expect { client.get(allowed_url) }.to raise_error(Http::RobotsDisallowedError)
        expect(a_request(:get, product_url)).not_to have_been_made
        expect(a_request(:get, allowed_url)).not_to have_been_made
        expect(supplier.reload.robots_txt_status).to eq(503)
      end

      it "disallows everything when robots.txt is unreachable" do
        stub_request(:get, robots_url).to_timeout

        expect { client.get(allowed_url) }.to raise_error(Http::RobotsDisallowedError)
        expect(a_request(:get, allowed_url)).not_to have_been_made
        expect(supplier.reload.robots_txt_status).to eq(599)
      end

      it "does not refetch robots.txt for a second client within the TTL" do
        stub_robots
        client.get(allowed_url)

        second = Http::Client.for_supplier(Supplier.find(supplier.id), max_retries: 0)

        expect { second.get(product_url) }.to raise_error(Http::RobotsDisallowedError)
        expect(second.get(allowed_url).status).to eq(200)
        expect(a_request(:get, robots_url)).to have_been_made.once
      end

      it "refetches robots.txt after the TTL" do
        stub_robots
        client.get(allowed_url)

        travel_to(25.hours.from_now) do
          Http::Client.for_supplier(Supplier.find(supplier.id), max_retries: 0).get(allowed_url)
        end

        expect(a_request(:get, robots_url)).to have_been_made.twice
      end

      it "does not apply the supplier's robots.txt to asset hosts" do
        supplier = create(:supplier, base_url: base, configuration: { "allowed_hosts" => [ "cdn.example.com" ] })
        stub_request(:get, "https://cdn.example.com/private/1.jpg").to_return(status: 200, body: "jpeg")

        expect(Http::Client.for_supplier(supplier).get("https://cdn.example.com/private/1.jpg").status).to eq(200)
        expect(a_request(:get, robots_url)).not_to have_been_made
      end
    end

    context "when the operator recorded the supplier's permission" do
      let(:configuration) { { "robots_policy" => "permission_granted", "min_request_interval_seconds" => 4 } }
      let(:robots_body) { "User-agent: *\nCrawl-delay: 20\nDisallow: /\n" }

      it "does not raise but still fetches robots.txt" do
        stub_robots

        expect(client.get(product_url).body).to eq("<html>product</html>")
        expect(a_request(:get, robots_url)).to have_been_made.once
        expect(a_request(:get, product_url)).to have_been_made.once
      end

      it "honours the crawl delay in the request interval" do
        stub_robots
        client.get(product_url)

        expect(client.robots.request_interval).to eq(20.0)
        expect(client.interval_for.call("supplier.example.com")).to eq(20.0)
      end

      it "works with the supplier's real robots.txt" do
        supplier = create(:fnc_supplier)
        stub_fnc_robots
        stub_fnc_catalog
        client = Http::Client.for_supplier(supplier)

        expect(client.get(FncHelpers::FNC_CATALOG_URL).status).to eq(200)
        expect(a_request(:get, "#{FncHelpers::FNC_BASE}/robots.txt")).to have_been_made.once
        expect(client.robots.verdict_for(URI(FncHelpers::FNC_CATALOG_URL))).to have_attributes(allowed: false, enforced: false, matched_agent: "*")
        expect(client.robots.request_interval).to eq(10.0)
      end
    end
  end
end
