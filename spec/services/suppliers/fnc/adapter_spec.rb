require "rails_helper"

RSpec.describe Suppliers::Fnc::Adapter do
  let(:supplier) { create(:fnc_supplier) }
  let(:adapter) { supplier.adapter_instance }

  # The import layer leaves FNC's standing first line out of what a model
  # is shown (#96); the stored description keeps it.
  describe ".description_boilerplate" do
    it "matches the first line of every recorded page and no line about a product" do
      %w[messmer ruri yagami naruto_in_stock].each do |name|
        first, *rest = parse_fnc_product(name).description.split("\n")

        expect(described_class.description_boilerplate).to be_any { |pattern| first.match?(pattern) }, name
        expect(rest.grep(Regexp.union(described_class.description_boilerplate))).to be_empty, name
      end
    end

    it "is a list of patterns, nothing of the supplier's database rows, and asks the supplier nothing" do
      expect(described_class.description_boilerplate).to all(be_a(Regexp))
      expect(described_class.description_boilerplate).to be_frozen
    end
  end

  describe ".canonical_product_url" do
    def canonical(url) = described_class.canonical_product_url(supplier, url)

    it "accepts a product URL and normalises it" do
      expect(canonical(fnc_url("messmer"))).to eq(fnc_url("messmer"))
      expect(canonical("https://fanaticanimestore.com/pre-order-singularity-studio-messmer-with-led")).to eq(fnc_url("messmer"))
      expect(canonical("  #{fnc_url('messmer')}?setCurrencyId=2#reviews ")).to eq(fnc_url("messmer"))
    end

    it "accepts percent-encoded non-ASCII characters in a product slug" do
      expect(canonical("https://www.fanaticanimestore.com/pre-order-caf%C3%A9-studio/")).to eq("https://www.fanaticanimestore.com/pre-order-caf%C3%A9-studio/")
    end

    it "rejects everything that is not a product page of this supplier" do
      [
        "http://www.fanaticanimestore.com/pre-order-x/",
        "https://www.fanaticanimestore.com.evil.example/pre-order-x/",
        "https://evil.example.com/pre-order-x/",
        "https://www.fanaticanimestore.com@evil.example.com/pre-order-x/",
        "https://user:secret@www.fanaticanimestore.com/pre-order-x/",
        "https://www.fanaticanimestore.com:8443/pre-order-x/",
        "https://www.fanaticanimestore.com/",
        "https://www.fanaticanimestore.com/shop-all/",
        "https://www.fanaticanimestore.com/cart.php",
        "https://www.fanaticanimestore.com/products/anime/",
        "https://www.fanaticanimestore.com/remote/v1/product-attributes/1",
        "https://www.fanaticanimestore.com/a%2f%2e%2e%2fcart/",
        "https://www.fanaticanimestore.com/pre-order-x%2e%2e/",
        "https://www.fanaticanimestore.com/pre-order-x%5c/",
        "https://www.fanaticanimestore.com/pre-order-x%00/",
        "https://169.254.169.254/latest/",
        "file:///etc/passwd",
        "javascript:alert(1)",
        "not a url",
        "",
        nil
      ].each do |url|
        expect(canonical(url)).to be_nil, "expected #{url.inspect} to be rejected"
      end
    end
  end

  describe "#discover_products" do
    before { stub_fnc_robots }

    it "fetches the newest-first catalog and returns its entries" do
      stub_fnc_catalog
      page = adapter.discover_products(adapter.catalog_start_url)

      expect(adapter.catalog_start_url).to eq("https://www.fanaticanimestore.com/shop-all/?sort=newest")
      expect(page.entries.size).to eq(20)
      expect(page.next_page_url).to eq("https://www.fanaticanimestore.com/shop-all/?sort=newest&page=2")
    end

    it "identifies itself with the configured descriptive User-Agent" do
      stub_fnc_catalog
      adapter.discover_products(adapter.catalog_start_url)

      expect(a_request(:get, FncHelpers::FNC_CATALOG_URL).with(headers: { "User-Agent" => FeedSettings.user_agent })).to have_been_made.once
      expect(FeedSettings.user_agent).to include("HandsomeCakeSupplierFeed")
    end

    it "waits between requests to the supplier host" do
      stub_fnc_catalog(1 => "catalog_page_1.html", 2 => "catalog_page_2.html")
      adapter.discover_products(adapter.catalog_start_url)
      adapter.discover_products("#{FncHelpers::FNC_CATALOG_URL}&page=2")

      expect(NetworkStubs.sleeps.sum).to be >= 10
    end
  end

  describe "#fetch_product_source" do
    before { stub_fnc_robots }

    it "collects the page, the storefront price of each payment choice and the image checks" do
      stub_fnc_product("messmer")
      source = adapter.fetch_product_source(fnc_url("messmer"))

      expect(source.status).to eq(200)
      expect(source.auxiliary["option_prices"].map { |lookup| lookup.slice("role", "status", "selection") }).to eq(
        [ { "role" => "full", "status" => 200, "selection" => { "71099" => "190" } },
          { "role" => "deposit", "status" => 200, "selection" => { "71099" => "188" } } ]
      )
      expect(source.auxiliary["image_checks"].size).to eq(5)
      expect(source.auxiliary["image_checks"].values).to all(include("ok" => true, "status" => 200, "content_type" => "image/jpeg"))
      expect(a_request(:post, "#{FncHelpers::FNC_BASE}/remote/v1/product-attributes/21577")).to have_been_made.twice
      expect(a_request(:head, %r{cdn11\.bigcommerce\.com/.*/original/products/21577/})).to have_been_made.times(5)
    end

    it "yields the same product data as the recorded live extraction" do
      stub_fnc_product("yagami")
      live = adapter.parse_product(adapter.fetch_product_source(fnc_url("yagami")))
      recorded = parse_fnc_product("yagami")

      expect(Synchronization::ContentState.from_data(live)).to eq(Synchronization::ContentState.from_data(recorded))
    end

    it "asks the storefront for every variant" do
      stub_fnc_product("yagami")
      adapter.fetch_product_source(fnc_url("yagami"))

      expect(a_request(:post, "#{FncHelpers::FNC_BASE}/remote/v1/product-attributes/21615")).to have_been_made.times(4)
    end

    it "reuses earlier positive image checks instead of asking the CDN again" do
      stub_fnc_product("messmer")
      travel_to(Time.zone.parse("2026-12-05 10:00:00 UTC")) do
        adapter.fetch_product_source(fnc_url("messmer"), previous: fnc_auxiliary("messmer"))
      end

      expect(a_request(:head, /cdn11\.bigcommerce\.com/)).not_to have_been_made
    end

    it "checks images again once the earlier checks are too old" do
      stub_fnc_product("messmer")
      travel_to(Time.zone.parse("2027-03-01 10:00:00 UTC")) do
        adapter.fetch_product_source(fnc_url("messmer"), previous: fnc_auxiliary("messmer"))
      end

      expect(a_request(:head, /cdn11\.bigcommerce\.com/)).to have_been_made.times(5)
    end

    it "records an original image the CDN does not serve, and the parser then keeps the in-page URL" do
      stub_fnc_product("messmer")
      missing = fnc_auxiliary("messmer")["image_checks"].keys.first
      stub_request(:head, missing).to_return(status: 404)

      source = adapter.fetch_product_source(fnc_url("messmer"))
      data = adapter.parse_product(source)

      expect(source.auxiliary["image_checks"][missing]).to include("ok" => false, "status" => 404)
      expect(data.images.map(&:url_origin).tally).to eq("derived_verified" => 4, "page" => 1)
      expect(data.images.map(&:original_url)).not_to include(missing)
    end

    context "when the storefront price endpoint refuses automated access" do
      before do
        stub_fnc_product("yagami")
        stub_request(:post, "#{FncHelpers::FNC_BASE}/remote/v1/product-attributes/21615").to_return(status: 403, body: "Forbidden")
      end

      it "asks once, does not retry or work around it, and falls back to the page's own price fields" do
        source = adapter.fetch_product_source(fnc_url("yagami"))
        data = adapter.parse_product(source)

        expect(a_request(:post, "#{FncHelpers::FNC_BASE}/remote/v1/product-attributes/21615")).to have_been_made.once
        expect(source.auxiliary["option_prices"].map { |lookup| lookup["error"] }).to all(be_present)
        expect(data.variants.map(&:full_price)).to eq([ BigDecimal("239"), BigDecimal("349") ])
        expect(data.variants.map(&:price_source).uniq).to eq([ "specification_field" ])
      end
    end

    it "does no price lookups or image checks when the supplier configuration disables them" do
      supplier.update!(configuration: supplier.configuration.merge("option_price_lookup" => false, "verify_original_images" => false))
      stub_fnc_product("messmer")
      source = adapter.fetch_product_source(fnc_url("messmer"))

      expect(source.auxiliary).to eq({})
      expect(a_request(:post, /product-attributes/)).not_to have_been_made
      expect(a_request(:head, /cdn11/)).not_to have_been_made
    end

    it "raises NotAProductPageError when the URL serves something else" do
      stub_request(:get, fnc_url("messmer")).to_return(status: 200, body: fnc_fixture("catalog_page_1.html"), headers: { "Content-Type" => "text/html" })

      expect { adapter.fetch_product_source(fnc_url("messmer")) }.to raise_error(Suppliers::NotAProductPageError)
    end

    it "refuses URLs outside the supplier before any request is made" do
      expect { adapter.fetch_product_source("https://evil.example.com/pre-order-x/") }.to raise_error(Suppliers::UnsupportedUrlError)
      expect(a_request(:any, /evil\.example\.com/)).not_to have_been_made
    end
  end

  describe "robots.txt" do
    it "refuses to crawl a supplier whose robots.txt disallows it unless permission has been recorded" do
      supplier.update!(configuration: supplier.configuration.merge("robots_policy" => "enforce"))
      stub_fnc_robots
      stub_fnc_catalog
      stub_fnc_product("messmer")

      expect { adapter.discover_products(adapter.catalog_start_url) }.to raise_error(Http::RobotsDisallowedError, /disallows/)
      expect { adapter.fetch_product_source(fnc_url("messmer")) }.to raise_error(Http::RobotsDisallowedError)
      expect(a_request(:get, FncHelpers::FNC_CATALOG_URL)).not_to have_been_made
      expect(a_request(:get, fnc_url("messmer"))).not_to have_been_made
    end

    it "still reads robots.txt when permission is recorded, and honours its crawl delay" do
      stub_fnc_robots(body: "User-agent: *\nDisallow: /\nCrawl-delay: 30\n")
      stub_fnc_catalog(1 => "catalog_page_1.html", 2 => "catalog_page_2.html")
      adapter.discover_products(adapter.catalog_start_url)
      adapter.discover_products("#{FncHelpers::FNC_CATALOG_URL}&page=2")

      expect(a_request(:get, "#{FncHelpers::FNC_BASE}/robots.txt")).to have_been_made.once
      expect(NetworkStubs.sleeps.max).to be >= 29
    end
  end

  describe "the adapter interface" do
    let(:source) { fnc_source("messmer") }

    it "implements every operation of Suppliers::BaseAdapter" do
      expect(adapter).to be_a(Suppliers::BaseAdapter)
      expect(adapter.extract_external_id(source)).to eq("21577")
      expect(adapter.extract_variants(source).sole.full_price).to eq(BigDecimal("609"))
      expect(adapter.extract_prices(source)).to eq(
        "default" => { full_price: BigDecimal("609"), deposit_price: BigDecimal("209"), remaining_balance: BigDecimal("400"), currency: "USD" }
      )
      expect(adapter.extract_images(source).size).to eq(5)
      expect(adapter.detect_availability(source)).to eq("preorder")
    end

    it "normalises raw supplier values" do
      result = adapter.normalize(scale: "1:6/1:4", size: "H68 W59 D42CM", release_date: "Q3 2027", availability: "PRE-ORDER", price: "609USD")

      expect(result[:scale]).to eq("1:6/1:4")
      expect(result[:dimensions]).to include("height" => 68, "width" => 59, "depth" => 42, "unit" => "cm")
      expect(result[:release_date]).to eq(Date.new(2027, 9, 30))
      expect(result[:release_date_precision]).to eq("quarter")
      expect(result[:availability]).to eq("preorder")
      expect(result[:price].amount).to eq(BigDecimal("609"))
    end

    it "leaves the base adapter abstract" do
      base = Suppliers::BaseAdapter.new(supplier)

      expect { base.catalog_start_url }.to raise_error(NotImplementedError)
      expect { base.discover_products("x") }.to raise_error(NotImplementedError)
      expect { base.fetch_product_source("x") }.to raise_error(NotImplementedError)
    end

    it "is found through the registry, which rejects unknown adapters" do
      expect(Suppliers::Registry.build(supplier)).to be_a(described_class)
      expect { Suppliers::Registry.adapter_class("nope") }.to raise_error(Suppliers::UnknownAdapterError)
    end
  end
end
