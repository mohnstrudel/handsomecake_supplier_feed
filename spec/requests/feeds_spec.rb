require "rails_helper"

RSpec.describe "Feeds", type: :request do
  let(:fnc) { create(:fnc_supplier) }
  let(:other_supplier) { create(:supplier, slug: "other", name: "Other Supplier") }
  let(:t0) { Time.utc(2026, 11, 20, 12, 0, 0) }

  def published(published_at, supplier: fnc, **attributes)
    create(:product, :published, supplier: supplier, published_at: published_at, content_changed_at: published_at, **attributes)
  end

  # Raises Nokogiri::XML::SyntaxError unless the body is well-formed XML.
  def rss
    Nokogiri::XML(response.body) { |config| config.strict }
  end

  def rss_items = rss.xpath("/rss/channel/item")
  def rss_guids = rss_items.map { |item| item.at_xpath("guid").text }
  def json_ids = json["items"].map { |item| item["id"] }

  def with_env(overrides)
    previous = overrides.keys.to_h { |key| [ key, ENV[key] ] }
    overrides.each { |key, value| ENV[key] = value }
    yield
  ensure
    previous.each { |key, value| ENV[key] = value }
  end

  def messmer
    @messmer ||= begin
      product = published(
        t0,
        external_id: "21577", source_url: "https://www.fanaticanimestore.com/pre-order-singularity-studio-messmer-with-led/",
        original_title: "【Pre-order】Singularity Studio Messmer with LED", studio: "Singularity Studio", character: "Messmer",
        franchise: "Elden Ring", scale: "1:4", availability: "preorder", release_date_raw: "Q3 2027",
        description: "A statue of\nMessmer   the Impaler."
      )
      product.update!(content_changed_at: t0 + 1.day)
      create(:product_variant, product: product, name: "Standard", full_price: BigDecimal("609"), position: 0)
      create(:product_variant, product: product, name: "Deluxe", full_price: BigDecimal("689.5"), position: 1)
      create(:product_variant, product: product, name: "Unknown", full_price: nil, position: 2)
      create(:product_image, product: product, position: 0, original_url: "https://cdn11.bigcommerce.com/s-x/images/stencil/original/products/21577/2/back.png?c=2")
      create(:product_image, product: product, position: 1, primary: true, content_type: "image/jpeg", byte_size: 123_456,
                             original_url: "https://cdn11.bigcommerce.com/s-x/images/stencil/original/products/21577/1/front.jpg?c=2")
      product
    end
  end

  %w[/feed.xml /feed.json].each do |path|
    describe "GET #{path} authentication" do
      before { messmer }

      it "answers 401 without the Bearer token" do
        get path

        expect(response).to have_http_status(:unauthorized)
        expect(response.media_type).to eq("application/json")
        expect(json.dig("error", "code")).to eq("unauthorized")
        expect(response.headers["WWW-Authenticate"]).to eq('Bearer realm="supplier-feed"')
        expect(response.body).not_to include("Messmer")
      end

      it "answers 401 with a wrong token" do
        get path, headers: api_headers("wrong-token")

        expect(response).to have_http_status(:unauthorized)
        expect(response.body).not_to include("Messmer")
      end

      it "answers 200 with the Bearer token" do
        get path, headers: api_headers

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Messmer")
        expect(response.body).not_to include(api_token)
      end

      it "refuses a token in the URL with 400 token_in_url, even the correct one" do
        %w[token api_token api_key access_token key].each do |parameter|
          get path, params: { parameter => api_token }

          expect(response).to have_http_status(:bad_request), "?#{parameter}= answered #{response.status}"
          expect(json.dig("error", "code")).to eq("token_in_url")
          expect(response.body).not_to include("Messmer")
          expect(response.body).not_to include(api_token)
        end

        get path, params: { token: api_token }, headers: api_headers
        expect(response).to have_http_status(:bad_request)
      end

      it "answers 503 api_not_configured when no token is configured" do
        allow(FeedSettings).to receive(:api_tokens).and_return([])

        get path, headers: api_headers

        expect(response).to have_http_status(:service_unavailable)
        expect(json.dig("error", "code")).to eq("api_not_configured")
        expect(response.body).not_to include("Messmer")
      end

      context "with FEEDS_PUBLIC enabled" do
        before { allow(FeedSettings).to receive(:feeds_public?).and_return(true) }

        it "is open without a token" do
          get path

          expect(response).to have_http_status(:ok)
          expect(response.body).to include("Messmer")
        end

        it "is open when no API token is configured at all" do
          allow(FeedSettings).to receive(:api_tokens).and_return([])

          get path

          expect(response).to have_http_status(:ok)
        end

        it "still validates the supplier parameter" do
          get path, params: { supplier: "nope" }

          expect(response).to have_http_status(:bad_request)
          expect(json.dig("error", "code")).to eq("invalid_parameter")
        end

        it "does not open the REST API" do
          get "/api/v1/products"

          expect(response).to have_http_status(:unauthorized)
        end
      end

      it "is opened by the FEEDS_PUBLIC environment variable" do
        with_env("FEEDS_PUBLIC" => "true") do
          get path
          expect(response).to have_http_status(:ok)
        end

        with_env("FEEDS_PUBLIC" => "false") do
          get path
          expect(response).to have_http_status(:unauthorized)
        end
      end
    end
  end

  describe "GET /feed.xml" do
    it "is a well-formed RSS 2.0 document" do
      messmer

      get "/feed.xml", headers: api_headers

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("application/rss+xml")
      expect(response.body).to start_with('<?xml version="1.0" encoding="UTF-8"?>')
      expect { rss }.not_to raise_error
      expect(rss.root.name).to eq("rss")
      expect(rss.root["version"]).to eq("2.0")
      expect(rss.xpath("/rss/channel").size).to eq(1)
    end

    it "describes the channel" do
      messmer

      get "/feed.xml", headers: api_headers
      channel = rss.at_xpath("/rss/channel")

      expect(channel.at_xpath("title").text).to eq("HandsomeCake Supplier Feed – new products")
      expect(channel.at_xpath("link").text).to eq("http://www.example.com/")
      expect(channel.at_xpath("description").text).to be_present
      expect(channel.at_xpath("lastBuildDate").text).to eq(t0.rfc2822)
      self_link = channel.at_xpath("atom:link", "atom" => "http://www.w3.org/2005/Atom")
      expect(self_link["href"]).to eq("http://www.example.com/feed.xml")
      expect(self_link["rel"]).to eq("self")
    end

    it "describes each product with a stable GUID" do
      product = messmer

      get "/feed.xml", headers: api_headers
      item = rss_items.first

      expect(rss_items.size).to eq(1)
      expect(item.at_xpath("title").text).to eq("【Pre-order】Singularity Studio Messmer with LED")
      expect(item.at_xpath("link").text).to eq(product.source_url)
      expect(item.at_xpath("guid").text).to eq("fnc:21577")
      expect(item.at_xpath("guid")["isPermaLink"]).to eq("false")
      expect(item.at_xpath("pubDate").text).to eq(t0.rfc2822)
      expect(Time.rfc2822(item.at_xpath("pubDate").text)).to eq(t0)
      expect(item.at_xpath("description").text).to eq(
        "Singularity Studio · Messmer · 1:4 · preorder · Full price 609.00 USD / 689.50 USD · Release Q3 2027 — A statue of Messmer the Impaler."
      )
      expect(item.at_xpath("source").text).to eq("Fanatic Anime Store")
      expect(item.at_xpath("source")["url"]).to eq("https://www.fanaticanimestore.com")
      expect(item.at_xpath("category").text).to eq("Elden Ring")
    end

    it "attaches the primary image" do
      messmer

      get "/feed.xml", headers: api_headers
      enclosure = rss_items.first.at_xpath("enclosure")
      media = rss_items.first.at_xpath("media:content", "media" => "http://search.yahoo.com/mrss/")

      expect(enclosure["url"]).to eq("https://cdn11.bigcommerce.com/s-x/images/stencil/original/products/21577/1/front.jpg?c=2")
      expect(enclosure["type"]).to eq("image/jpeg")
      expect(enclosure["length"]).to eq("123456")
      expect(media["url"]).to eq(enclosure["url"])
      expect(media["medium"]).to eq("image")
    end

    it "falls back to the first image and guesses its type from the extension" do
      product = published(t0)
      create(:product_image, product: product, position: 1, original_url: "https://cdn.example.com/images/original/second.jpg")
      create(:product_image, product: product, position: 0, original_url: "https://cdn.example.com/images/original/first.png?c=2")

      get "/feed.xml", headers: api_headers
      enclosure = rss_items.first.at_xpath("enclosure")

      expect(enclosure["url"]).to eq("https://cdn.example.com/images/original/first.png?c=2")
      expect(enclosure["type"]).to eq("image/png")
      expect(enclosure["length"]).to eq("0")
    end

    it "omits the enclosure and the category when the product has neither image nor franchise" do
      published(t0, franchise: nil)

      get "/feed.xml", headers: api_headers

      expect(rss_items.size).to eq(1)
      expect(rss_items.first.at_xpath("enclosure")).to be_nil
      expect(rss_items.first.at_xpath("category")).to be_nil
    end

    it "keeps the GUID when the title and the URL of a product change" do
      product = messmer
      get "/feed.xml", headers: api_headers
      guid = rss_guids.first

      product.update!(original_title: "Renamed statue", source_url: "https://www.fanaticanimestore.com/renamed-statue/")
      get "/feed.xml", headers: api_headers

      expect(rss_items.first.at_xpath("title").text).to eq("Renamed statue")
      expect(rss_guids).to eq([ guid ])
      expect(guid).to eq("fnc:21577")
    end

    it "derives the GUID from the record id when the supplier id is unknown" do
      product = published(t0, external_id: nil)

      get "/feed.xml", headers: api_headers

      expect(rss_guids).to eq([ "fnc:id-#{product.id}" ])
    end

    it "gives every item a distinct GUID across suppliers" do
      published(t0, external_id: "21577")
      published(t0 + 1.hour, external_id: "21577", supplier: other_supplier)

      get "/feed.xml", headers: api_headers

      expect(rss_guids).to eq(%w[other:21577 fnc:21577])
    end

    it "escapes markup in supplier text" do
      published(t0, original_title: %(Tom & Jerry <script>alert("x")</script> 1/6), description: "Cat & mouse <b>bold</b> ]]> end", franchise: "Tom & Jerry")

      get "/feed.xml", headers: api_headers

      expect { rss }.not_to raise_error
      expect(response.body).not_to include("<script>")
      expect(rss_items.first.at_xpath("title").text).to eq(%(Tom & Jerry <script>alert("x")</script> 1/6))
      expect(rss_items.first.at_xpath("description").text).to end_with("Cat & mouse <b>bold</b> ]]> end")
      expect(rss_items.first.at_xpath("category").text).to eq("Tom & Jerry")
      expect(rss.xpath("//script")).to be_empty
    end

    it "is a valid empty feed when nothing is published" do
      travel_to(t0) do
        get "/feed.xml", headers: api_headers

        expect(response).to have_http_status(:ok)
        expect { rss }.not_to raise_error
        expect(rss_items).to be_empty
        expect(rss.at_xpath("/rss/channel/lastBuildDate").text).to eq(t0.rfc2822)
      end
    end

    it "is served for /feed without an extension" do
      messmer

      get "/feed", headers: api_headers

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("application/rss+xml")
      expect(rss_guids).to eq([ "fnc:21577" ])
    end

    it "stays RSS when the client only accepts JSON" do
      messmer

      get "/feed.xml", headers: api_headers.merge("Accept" => "application/json")

      expect(response.media_type).to eq("application/rss+xml")
      expect { rss }.not_to raise_error
    end
  end

  describe "GET /feed.json" do
    it "is a JSON Feed 1.1 document" do
      messmer

      get "/feed.json", headers: api_headers

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("application/feed+json")
      expect(json.keys).to eq(%w[version title home_page_url feed_url items])
      expect(json).to include(
        "version" => "https://jsonfeed.org/version/1.1",
        "title" => "HandsomeCake Supplier Feed – new products",
        "home_page_url" => "http://www.example.com/",
        "feed_url" => "http://www.example.com/feed.json"
      )
    end

    it "describes each product with a stable id" do
      product = messmer

      get "/feed.json", headers: api_headers

      expect(json["items"]).to eq(
        [
          {
            "id" => "fnc:21577",
            "url" => product.source_url,
            "title" => "【Pre-order】Singularity Studio Messmer with LED",
            "summary" => "Singularity Studio · Messmer · 1:4 · preorder · Full price 609.00 USD / 689.50 USD · Release Q3 2027 — A statue of Messmer the Impaler.",
            "image" => "https://cdn11.bigcommerce.com/s-x/images/stencil/original/products/21577/1/front.jpg?c=2",
            "date_published" => "2026-11-20T12:00:00Z",
            "date_modified" => "2026-11-21T12:00:00Z",
            "authors" => [ { "name" => "Fanatic Anime Store", "url" => "https://www.fanaticanimestore.com" } ],
            "tags" => [ "Elden Ring", "Singularity Studio" ]
          }
        ]
      )
    end

    it "omits what is unknown instead of sending null" do
      product = published(t0, external_id: nil, studio: nil, franchise: nil, character: nil, scale: nil)
      product.update!(content_changed_at: nil)

      get "/feed.json", headers: api_headers

      expect(json["items"]).to eq(
        [
          {
            "id" => "fnc:id-#{product.id}", "url" => product.source_url, "title" => product.original_title, "summary" => "preorder",
            "date_published" => "2026-11-20T12:00:00Z",
            "authors" => [ { "name" => "Fanatic Anime Store", "url" => "https://www.fanaticanimestore.com" } ]
          }
        ]
      )
    end

    it "does not include the query string in feed_url" do
      messmer

      get "/feed.json", params: { supplier: "fnc", limit: 5 }, headers: api_headers

      expect(json["feed_url"]).to eq("http://www.example.com/feed.json")
    end

    it "has an empty items array when nothing is published" do
      get "/feed.json", headers: api_headers

      expect(response).to have_http_status(:ok)
      expect(json["items"]).to eq([])
      expect(json["version"]).to eq("https://jsonfeed.org/version/1.1")
    end

    # They are for the person who prepares a product for the shop (#48).
    it "carries none of the shipping costs a page states, as RSS does not" do
      messmer.update!(raw_data: { "source_values" => { "shipping_costs" => [ { "region" => "EU", "cost" => "$50/50-75USD" } ] } })

      get "/feed.json", headers: api_headers
      expect(json["items"].size).to eq(1)
      expect(response.body).not_to include("50-75USD")

      get "/feed.xml", headers: api_headers
      expect(rss_items.size).to eq(1)
      expect(response.body).not_to include("50-75USD")
    end
  end

  describe "contents" do
    it "lists only published products" do
      complete = published(t0, external_id: "1001")
      partial = published(t0 + 1.hour, external_id: "1002", extraction_status: "partial")
      create(:product, supplier: fnc, external_id: "1003", original_title: "Pending statue")
      create(:product, :failed, supplier: fnc, external_id: "1004", original_title: "Failed statue")

      get "/feed.xml", headers: api_headers
      expect(rss_guids).to eq(%w[fnc:1002 fnc:1001])
      expect(response.body).not_to include("Pending statue")
      expect(response.body).not_to include("Failed statue")

      get "/feed.json", headers: api_headers
      expect(json_ids).to eq(%w[fnc:1002 fnc:1001])
      expect(json["items"].map { |item| item["url"] }).to eq([ partial.source_url, complete.source_url ])
    end

    it "orders products by published_at desc, then id desc" do
      published(t0 - 1.day, external_id: "1001")
      published(t0, external_id: "1002")
      published(t0, external_id: "1003")
      published(t0 + 1.day, external_id: "1004")

      get "/feed.xml", headers: api_headers
      expect(rss_guids).to eq(%w[fnc:1004 fnc:1003 fnc:1002 fnc:1001])
      expect(rss.at_xpath("/rss/channel/lastBuildDate").text).to eq((t0 + 1.day).rfc2822)

      get "/feed.json", headers: api_headers
      expect(json_ids).to eq(%w[fnc:1004 fnc:1003 fnc:1002 fnc:1001])
    end

    # #114: an older listing the app reads for the first time takes its place in time and is nobody's news.
    it "puts a listing that was old at first sight at its place in time, in the feeds, the latest products and `since`" do
      read_at = Time.utc(2027, 1, 10, 10)
      published(read_at - 1.day, supplier: fnc, external_id: "1001")
      published(Time.utc(2026, 11, 1), supplier: fnc, external_id: "1002")
      old = create(:product, supplier: fnc, external_id: fnc_id("messmer"), source_url: fnc_url("messmer"), first_seen_at: read_at)
      recent = create(:product, supplier: fnc, external_id: fnc_id("ruri"), source_url: fnc_url("ruri"), first_seen_at: Time.utc(2026, 12, 3, 13))
      travel_to(read_at) do
        Synchronization::ProductPersister.new(old, parse_fnc_product("messmer")).save!
        Synchronization::ProductPersister.new(recent, parse_fnc_product("ruri")).save!

        get "/feed.xml", headers: api_headers
        expect(rss_guids).to eq(%w[fnc:21632 fnc:1001 fnc:21577 fnc:1002])
        expect(rss.at_xpath("/rss/channel/item[3]/pubDate").text).to eq(Time.utc(2026, 11, 30, 13, 56, 14).rfc2822)
        get "/feed.json", headers: api_headers
        expect(json_ids).to eq(%w[fnc:21632 fnc:1001 fnc:21577 fnc:1002])

        %w[/api/v1/products /api/v1/products/latest].each do |path|
          get path, headers: api_headers
          expect(json["data"].map { |product| product["external_id"] }).to eq(%w[21632 1001 21577 1002])
          get path, params: { since: (read_at - 2.days).iso8601 }, headers: api_headers
          expect(json["data"].map { |product| product["external_id"] }).to eq(%w[21632 1001])
        end
        get "/api/v1/products/updated", params: { updated_since: (read_at - 1.minute).iso8601 }, headers: api_headers
        expect(json["data"].map { |product| product["external_id"] }).to contain_exactly("21632", "21577")
      end
    end

    describe "supplier filter" do
      before do
        published(t0, external_id: "1001")
        published(t0 + 1.hour, external_id: "2001", supplier: other_supplier)
      end

      it "restricts both feeds to one supplier and names it in the title" do
        get "/feed.xml", params: { supplier: "fnc" }, headers: api_headers
        expect(rss_guids).to eq([ "fnc:1001" ])
        expect(rss.at_xpath("/rss/channel/title").text).to eq("Fanatic Anime Store – new products")

        get "/feed.json", params: { supplier: "other" }, headers: api_headers
        expect(json_ids).to eq([ "other:2001" ])
        expect(json["title"]).to eq("Other Supplier – new products")
      end

      it "matches the slug case-insensitively" do
        get "/feed.json", params: { supplier: "FNC" }, headers: api_headers

        expect(json_ids).to eq([ "fnc:1001" ])
      end

      it "lists every supplier without the filter" do
        get "/feed.json", headers: api_headers

        expect(json_ids).to eq(%w[other:2001 fnc:1001])
      end

      %w[/feed.xml /feed.json].each do |path|
        it "rejects an unknown supplier on #{path} with 400 invalid_parameter" do
          get path, params: { supplier: "nope" }, headers: api_headers

          expect(response).to have_http_status(:bad_request)
          expect(response.media_type).to eq("application/json")
          expect(json["error"]).to include("code" => "invalid_parameter", "details" => { "parameter" => "supplier" })
        end
      end

      it "returns an empty feed for a supplier without published products" do
        create(:supplier, slug: "empty", name: "Empty Supplier")

        get "/feed.json", params: { supplier: "empty" }, headers: api_headers

        expect(response).to have_http_status(:ok)
        expect(json["items"]).to eq([])
      end
    end

    describe "limit" do
      it "honours an explicit limit" do
        Array.new(4) { |index| published(t0 + index.hours, external_id: (1001 + index).to_s) }

        get "/feed.json", params: { limit: 2 }, headers: api_headers
        expect(json_ids).to eq(%w[fnc:1004 fnc:1003])

        get "/feed.xml", params: { limit: 3 }, headers: api_headers
        expect(rss_guids).to eq(%w[fnc:1004 fnc:1003 fnc:1002])
      end

      it "returns at least one item and ignores a value that is not a number" do
        Array.new(3) { |index| published(t0 + index.hours, external_id: (1001 + index).to_s) }

        get "/feed.json", params: { limit: 0 }, headers: api_headers
        expect(json_ids).to eq([ "fnc:1003" ])

        %w[abc -5 2.5].each do |value|
          get "/feed.json", params: { limit: value }, headers: api_headers

          expect(response).to have_http_status(:ok)
          expect(json_ids).to eq(%w[fnc:1003 fnc:1002 fnc:1001])
        end
      end

      it "defaults to 50 items and never returns more than 200" do
        create_list(:product, 201, :published, supplier: fnc, published_at: t0, content_changed_at: t0)

        get "/feed.json", headers: api_headers
        expect(json["items"].size).to eq(50)

        get "/feed.json", params: { limit: 200 }, headers: api_headers
        expect(json["items"].size).to eq(200)

        get "/feed.json", params: { limit: 100_000 }, headers: api_headers
        expect(json["items"].size).to eq(200)

        get "/feed.xml", params: { limit: 100_000 }, headers: api_headers
        expect(rss_items.size).to eq(200)
        expect(rss_guids.uniq.size).to eq(200)
      end
    end
  end

  describe "an unsupported format" do
    it "is not routed" do
      messmer

      get "/feed.atom", headers: api_headers

      expect(response).to have_http_status(:not_found)
      expect(response.body).not_to include("Singularity Studio Messmer with LED")
    end
  end
end
