require "rails_helper"

RSpec.describe "API v1 products", type: :request do
  let(:fnc) { create(:fnc_supplier) }
  let(:other_supplier) { create(:supplier, slug: "other", name: "Other Supplier") }
  let(:t0) { Time.utc(2026, 11, 20, 12, 0, 0) }

  def published(published_at, supplier: fnc, **attributes)
    create(:product, :published, supplier: supplier, published_at: published_at, content_changed_at: published_at,
                                 first_seen_at: published_at - 1.hour, last_seen_at: published_at, last_scraped_at: published_at, **attributes)
  end

  def ids = json["data"].map { |item| item["id"] }

  def expect_api_error(status, code, parameter: nil)
    expect(response).to have_http_status(status)
    expect(response.media_type).to eq("application/json")
    expect(json["error"]["code"]).to eq(code)
    expect(json["error"]["message"]).to be_present
    expect(json["error"]["details"]).to eq("parameter" => parameter) if parameter
    expect(json).not_to have_key("data")
  end

  # Follows meta.next_cursor until has_more is false; returns the decoded pages.
  def walk(path, params = {})
    pages = []
    cursor = nil
    loop do
      api_get path, params: cursor ? params.merge(cursor: cursor) : params
      expect(response).to have_http_status(:ok)
      pages << json
      break unless json["meta"]["has_more"]

      cursor = json["meta"]["next_cursor"]
      expect(cursor).to be_present
      raise "pagination does not terminate" if pages.size > 50
    end
    pages
  end

  # A product as the FNC adapter stores it: two variants, two images, warnings and source values.
  def messmer
    @messmer ||= begin
      product = create(
        :product, :published,
        supplier: fnc, external_id: "21577",
        source_url: "https://www.fanaticanimestore.com/pre-order-singularity-studio-messmer-with-led/",
        original_title: "【Pre-order】Singularity Studio Messmer with LED",
        studio: "Singularity Studio", character: "Messmer", franchise: "Elden Ring", product_type: "Statue",
        scale: "1:4", material: "Resin, PU", availability: "preorder",
        release_date: Date.new(2027, 9, 30), release_date_raw: "Q3 2027", release_date_precision: "quarter",
        edition_size: 288,
        dimensions: { "height" => 68, "width" => 59, "depth" => 42.5, "unit" => "cm", "raw" => "H68 W59 D42.5CM" },
        packaging_dimensions: { "unlabeled" => [ 80, 70, 50 ], "unit" => "cm", "raw" => "80 x 70 x 50 cm" },
        features: [ "LED" ], description: "A statue of Messmer the Impaler.",
        currency: "USD", min_full_price: BigDecimal("609.00"), max_full_price: BigDecimal("689.50"),
        extraction_warnings: [
          { "code" => "full_price_unknown", "message" => "No full price for variant Deluxe", "field" => "variants.deluxe.full_price", "severity" => "review" }
        ],
        needs_review: true,
        raw_data: { "source_values" => { "specifications" => { "Studio" => "Singularity Studio", "Scale" => "1/4" }, "listed_price" => "$209.00" } },
        first_seen_at: t0 - 2.hours, first_picture_at: t0 - 3.hours, last_seen_at: t0, published_at: t0, content_changed_at: t0 + 1.day, last_scraped_at: t0 + 2.days
      )
      standard = create(
        :product_variant,
        product: product, variant_key: "standard", external_id: "501", name: "Standard", options: { "Version" => "Standard" },
        scale: "1:4", full_price: BigDecimal("609"), deposit_price: BigDecimal("209"), remaining_balance: BigDecimal("400"),
        installment_plan: [ { "label" => "Deposit", "amount" => "209.00" }, { "label" => "Balance", "amount" => "400.00" } ],
        currency: "USD", price_source: "storefront_option_price", availability: "preorder", position: 0,
        dimensions: { "height" => 68, "unit" => "cm", "raw" => "H68CM" },
        raw_data: { "price_candidates" => { "storefront_option_price" => "609.00" } }
      )
      deluxe = create(
        :product_variant,
        product: product, variant_key: "deluxe", name: "Deluxe", options: { "Version" => "Deluxe" },
        full_price: nil, deposit_price: nil, remaining_balance: nil, currency: nil, price_source: nil, position: 1
      )
      primary = create(
        :product_image,
        product: product, image_key: "a", position: 0, primary: true, alt_text: "Front",
        original_url: "https://cdn11.bigcommerce.com/s-x/images/stencil/original/products/21577/1/front.jpg?c=2",
        source_url: "https://cdn11.bigcommerce.com/s-x/images/stencil/1280x1280/products/21577/1/front.jpg?c=2",
        zoom_url: "https://cdn11.bigcommerce.com/s-x/images/stencil/1280x1280/products/21577/1/front.jpg?c=2",
        thumbnail_url: "https://cdn11.bigcommerce.com/s-x/images/stencil/100x100/products/21577/1/front.jpg?c=2",
        width: 2000, height: 3000, url_origin: "derived_verified", verification_status: "verified",
        content_type: "image/jpeg", byte_size: 123_456, last_verified_at: t0
      )
      second = create(
        :product_image,
        product: product, image_key: "b", position: 1,
        original_url: "https://cdn11.bigcommerce.com/s-x/images/stencil/original/products/21577/2/back.jpg?c=2"
      )
      ProductVariantImage.create!(product_variant: standard, product_image: primary)
      { product: product, standard: standard, deluxe: deluxe, primary: primary, second: second }
    end
  end

  describe "GET /api/v1/products" do
    it "lists published products ordered by published_at desc, then id desc" do
      oldest = published(t0 - 2.days)
      tie_a = published(t0)
      tie_b = published(t0)
      newest = published(t0 + 1.day)

      api_get "/api/v1/products"

      expect(response).to have_http_status(:ok)
      expect(ids).to eq([ newest.id, tie_b.id, tie_a.id, oldest.id ])
      expect(json["meta"]).to eq("next_cursor" => nil, "has_more" => false, "limit" => 25, "count" => 4, "order" => "published_at desc, id desc")
    end

    it "returns an empty page when nothing is published" do
      api_get "/api/v1/products"

      expect(response).to have_http_status(:ok)
      expect(json["data"]).to eq([])
      expect(json["meta"]).to include("has_more" => false, "next_cursor" => nil, "count" => 0)
    end

    it "excludes pending and failed products by default" do
      complete = published(t0)
      partial = published(t0 + 1.hour, extraction_status: "partial")
      create(:product, supplier: fnc, first_seen_at: t0)
      create(:product, :failed, supplier: fnc, first_seen_at: t0)

      api_get "/api/v1/products"

      expect(ids).to eq([ partial.id, complete.id ])
      expect(json["data"].map { |item| item["extraction_status"] }).to eq(%w[partial complete])
    end

    describe "extraction_status" do
      let!(:complete) { published(t0) }
      let!(:partial) { published(t0 + 1.hour, extraction_status: "partial") }
      let!(:pending_old) { create(:product, supplier: fnc, first_seen_at: t0 - 1.day, last_seen_at: t0) }
      let!(:pending_new) { create(:product, supplier: fnc, first_seen_at: t0 + 1.day, last_seen_at: t0 + 1.day) }
      let!(:failed) { create(:product, :failed, supplier: fnc, first_seen_at: t0, last_seen_at: t0) }

      it "lists pending products, ordered by first_seen_at, when asked for" do
        api_get "/api/v1/products", params: { extraction_status: "pending" }

        expect(response).to have_http_status(:ok)
        expect(ids).to eq([ pending_new.id, pending_old.id ])
        expect(json["meta"]["order"]).to eq("first_seen_at desc, id desc")
        expect(json["data"].first).to include("extraction_status" => "pending", "published_at" => nil)
      end

      it "lists failed products when asked for" do
        api_get "/api/v1/products", params: { extraction_status: "failed" }

        expect(ids).to eq([ failed.id ])
        expect(json["data"].first["extraction_status"]).to eq("failed")
      end

      it "lists pending and failed products together" do
        api_get "/api/v1/products", params: { extraction_status: "pending,failed" }

        expect(ids).to eq([ pending_new.id, failed.id, pending_old.id ])
      end

      it "filters published products by status" do
        api_get "/api/v1/products", params: { extraction_status: "partial" }
        expect(ids).to eq([ partial.id ])

        api_get "/api/v1/products", params: { extraction_status: "complete, PARTIAL" }
        expect(ids).to eq([ partial.id, complete.id ])
        expect(json["meta"]["order"]).to eq("published_at desc, id desc")
      end

      it "applies `since` to first_seen_at for unpublished products" do
        api_get "/api/v1/products", params: { extraction_status: "pending", since: t0.iso8601 }

        expect(ids).to eq([ pending_new.id ])
      end

      it "pages through unpublished products with a cursor" do
        pages = walk("/api/v1/products", extraction_status: "pending,failed", limit: 1)

        expect(pages.flat_map { |page| page["data"].map { |item| item["id"] } }).to eq([ pending_new.id, failed.id, pending_old.id ])
      end

      it "rejects an unknown status" do
        api_get "/api/v1/products", params: { extraction_status: "pending,bogus" }

        expect_api_error(:bad_request, "invalid_parameter", parameter: "extraction_status")
      end
    end

    describe "supplier filter" do
      let!(:fnc_product) { published(t0) }
      let!(:other_product) { published(t0 + 1.hour, supplier: other_supplier) }

      it "returns only the products of that supplier" do
        api_get "/api/v1/products", params: { supplier: "fnc" }
        expect(ids).to eq([ fnc_product.id ])
        expect(json["data"].first["supplier"]).to eq("fnc")

        api_get "/api/v1/products", params: { supplier: "other" }
        expect(ids).to eq([ other_product.id ])
      end

      it "matches the slug case-insensitively" do
        api_get "/api/v1/products", params: { supplier: " FNC " }

        expect(ids).to eq([ fnc_product.id ])
      end

      it "rejects an unknown supplier with 400 invalid_parameter" do
        api_get "/api/v1/products", params: { supplier: "nope" }

        expect_api_error(:bad_request, "invalid_parameter", parameter: "supplier")
      end

      it "returns an empty page for a known supplier without products" do
        create(:supplier, slug: "empty")

        api_get "/api/v1/products", params: { supplier: "empty" }

        expect(response).to have_http_status(:ok)
        expect(json["data"]).to eq([])
      end
    end

    describe "since filter" do
      let!(:before) { published(t0 - 1.second) }
      let!(:exactly) { published(t0) }
      let!(:after) { published(t0 + 1.day) }

      it "returns products published at or after the timestamp" do
        api_get "/api/v1/products", params: { since: "2026-11-20T12:00:00Z" }

        expect(ids).to eq([ after.id, exactly.id ])
      end

      it "understands a UTC offset" do
        api_get "/api/v1/products", params: { since: "2026-11-20T13:00:00+01:00" }

        expect(ids).to eq([ after.id, exactly.id ])
      end

      it "understands a plain date as midnight UTC" do
        api_get "/api/v1/products", params: { since: "2026-11-21" }
        expect(ids).to eq([ after.id ])

        api_get "/api/v1/products", params: { since: "2026-11-20" }
        expect(ids).to eq([ after.id, exactly.id, before.id ])
      end

      it "returns nothing for a timestamp in the future" do
        api_get "/api/v1/products", params: { since: "2030-01-01T00:00:00Z" }

        expect(json["data"]).to eq([])
      end

      [ "yesterday", "2026-13-45", "2026-11-20 12:00", "1763640000", "2026-11-20T25:00:00Z" ].each do |value|
        it "rejects #{value.inspect} with 400 invalid_parameter" do
          api_get "/api/v1/products", params: { since: value }

          expect_api_error(:bad_request, "invalid_parameter", parameter: "since")
        end
      end
    end

    describe "updated_since filter" do
      let!(:unchanged) { published(t0 - 5.days) }
      let!(:changed) { published(t0 - 4.days).tap { |product| product.update!(content_changed_at: t0 + 1.hour) } }

      it "returns products whose content changed at or after the timestamp, still ordered by published_at" do
        newer = published(t0 - 3.days).tap { |product| product.update!(content_changed_at: t0) }

        api_get "/api/v1/products", params: { updated_since: t0.iso8601 }

        expect(ids).to eq([ newer.id, changed.id ])
        expect(json["meta"]["order"]).to eq("published_at desc, id desc")
        expect(json["data"].first).not_to have_key("changes_since")
      end

      it "combines with since" do
        api_get "/api/v1/products", params: { updated_since: (t0 - 10.days).iso8601, since: (t0 - 4.days - 1.hour).iso8601 }

        expect(ids).to eq([ changed.id ])
      end

      it "rejects an invalid timestamp with 400 invalid_parameter" do
        api_get "/api/v1/products", params: { updated_since: "last week" }

        expect_api_error(:bad_request, "invalid_parameter", parameter: "updated_since")
      end
    end

    describe "availability filter" do
      let!(:preorder) { published(t0, availability: "preorder") }
      let!(:in_stock) { published(t0 + 1.hour, availability: "in_stock") }
      let!(:sold_out) { published(t0 + 2.hours, availability: "out_of_stock") }

      it "filters by one value" do
        api_get "/api/v1/products", params: { availability: "in_stock" }

        expect(ids).to eq([ in_stock.id ])
      end

      it "accepts a comma-separated list, ignoring case and spaces" do
        api_get "/api/v1/products", params: { availability: "preorder, IN_STOCK," }

        expect(ids).to eq([ in_stock.id, preorder.id ])
      end

      it "rejects an unknown value with 400 invalid_parameter" do
        api_get "/api/v1/products", params: { availability: "preorder,sometimes" }

        expect_api_error(:bad_request, "invalid_parameter", parameter: "availability")
        expect(json["error"]["message"]).to include("preorder, in_stock, out_of_stock, discontinued, unknown")
      end
    end

    describe "studio and franchise filters" do
      let!(:messmer_statue) { published(t0, studio: "Singularity Studio", franchise: "Elden Ring") }
      let!(:naruto_figure) { published(t0 + 1.hour, studio: "Rocket Toys", franchise: "Naruto") }
      let!(:bare) { published(t0 + 2.hours, studio: nil, franchise: nil) }

      it "matches the studio exactly but case-insensitively" do
        api_get "/api/v1/products", params: { studio: "singularity STUDIO" }
        expect(ids).to eq([ messmer_statue.id ])

        api_get "/api/v1/products", params: { studio: "  Rocket Toys " }
        expect(ids).to eq([ naruto_figure.id ])
      end

      it "does not match a part of the studio name" do
        api_get "/api/v1/products", params: { studio: "Singularity" }

        expect(json["data"]).to eq([])
      end

      it "matches the franchise exactly but case-insensitively" do
        api_get "/api/v1/products", params: { franchise: "elden ring" }
        expect(ids).to eq([ messmer_statue.id ])

        api_get "/api/v1/products", params: { franchise: "Elden" }
        expect(json["data"]).to eq([])
      end

      it "treats LIKE wildcards literally" do
        api_get "/api/v1/products", params: { studio: "%" }
        expect(json["data"]).to eq([])

        api_get "/api/v1/products", params: { franchise: "Narut_" }
        expect(json["data"]).to eq([])
      end

      it "combines several filters" do
        api_get "/api/v1/products", params: { studio: "rocket toys", franchise: "naruto", availability: "preorder", supplier: "fnc" }
        expect(ids).to eq([ naruto_figure.id ])

        api_get "/api/v1/products", params: { studio: "rocket toys", franchise: "elden ring" }
        expect(json["data"]).to eq([])
      end
    end

    describe "q search" do
      let!(:messmer_statue) do
        published(t0, original_title: "Singularity Studio Messmer with LED", studio: "Singularity Studio", character: "Messmer",
                      franchise: "Elden Ring", external_id: "21577")
      end
      let!(:naruto_figure) do
        published(t0 + 1.hour, original_title: "Rocket Toys 1/6 Naruto Uzumaki 100% licensed", studio: "Rocket Toys", character: "Naruto Uzumaki",
                               franchise: "Naruto", external_id: "21624")
      end

      it "searches the title case-insensitively" do
        api_get "/api/v1/products", params: { q: "messmer WITH led" }

        expect(ids).to eq([ messmer_statue.id ])
      end

      it "searches studio, character and franchise" do
        api_get "/api/v1/products", params: { q: "rocket" }
        expect(ids).to eq([ naruto_figure.id ])

        api_get "/api/v1/products", params: { q: "uzumaki" }
        expect(ids).to eq([ naruto_figure.id ])

        api_get "/api/v1/products", params: { q: "elden" }
        expect(ids).to eq([ messmer_statue.id ])
      end

      it "finds a product by its exact supplier id" do
        api_get "/api/v1/products", params: { q: "21577" }
        expect(ids).to eq([ messmer_statue.id ])

        api_get "/api/v1/products", params: { q: "2157" }
        expect(json["data"]).to eq([])
      end

      it "treats LIKE wildcards literally" do
        api_get "/api/v1/products", params: { q: "100%" }
        expect(ids).to eq([ naruto_figure.id ])

        api_get "/api/v1/products", params: { q: "%" }
        expect(ids).to eq([ naruto_figure.id ])

        api_get "/api/v1/products", params: { q: "_" }
        expect(json["data"]).to eq([])
      end

      it "is not vulnerable to SQL injection" do
        api_get "/api/v1/products", params: { q: "' OR 1=1 --" }

        expect(response).to have_http_status(:ok)
        expect(json["data"]).to eq([])
        expect(Product.count).to eq(2)
      end

      it "returns nothing when no product matches" do
        api_get "/api/v1/products", params: { q: "gundam" }

        expect(json["data"]).to eq([])
      end
    end

    describe "limit" do
      it "defaults to 25, honours an explicit value and is capped at 100" do
        create_list(:product, 101, :published, supplier: fnc, published_at: t0, content_changed_at: t0)

        api_get "/api/v1/products"
        expect(json["data"].size).to eq(25)
        expect(json["meta"]).to include("limit" => 25, "count" => 25, "has_more" => true)

        api_get "/api/v1/products", params: { limit: 7 }
        expect(json["data"].size).to eq(7)
        expect(json["meta"]).to include("limit" => 7, "count" => 7, "has_more" => true)

        api_get "/api/v1/products", params: { limit: 100 }
        expect(json["data"].size).to eq(100)
        expect(json["meta"]).to include("limit" => 100, "has_more" => true)

        api_get "/api/v1/products", params: { limit: 101 }
        expect(json["data"].size).to eq(100)
        expect(json["meta"]).to include("limit" => 100, "has_more" => true)

        api_get "/api/v1/products", params: { limit: 1_000_000 }
        expect(json["data"].size).to eq(100)
        expect(json["meta"]).to include("limit" => 100, "count" => 100, "has_more" => true)
        expect(json["meta"]["next_cursor"]).to be_present
      end

      it "uses the configured default and maximum page sizes" do
        allow(FeedSettings).to receive_messages(api_page_size_default: 2, api_page_size_max: 3)
        create_list(:product, 5, :published, supplier: fnc, published_at: t0, content_changed_at: t0)

        api_get "/api/v1/products"
        expect(json["meta"]).to include("limit" => 2, "count" => 2)

        api_get "/api/v1/products", params: { limit: 50 }
        expect(json["meta"]).to include("limit" => 3, "count" => 3)
      end

      it "reports has_more false when the limit equals the number of products" do
        create_list(:product, 3, :published, supplier: fnc, published_at: t0, content_changed_at: t0)

        api_get "/api/v1/products", params: { limit: 3 }

        expect(json["meta"]).to include("limit" => 3, "count" => 3, "has_more" => false, "next_cursor" => nil)
      end

      [ "0", "-1", "abc", "1.5", "1e2", "10 ", "0x10", "ten" ].each do |value|
        it "rejects limit=#{value.inspect} with 400 invalid_parameter" do
          api_get "/api/v1/products", params: { limit: value }

          expect_api_error(:bad_request, "invalid_parameter", parameter: "limit")
        end
      end
    end

    describe "cursor pagination" do
      let!(:products) do
        [
          published(t0 - 3.days),
          published(t0 - 2.days),
          published(t0),
          published(t0),
          published(t0),
          published(t0 + Rational(1, 1_000_000)),
          published(t0 + 1.day)
        ]
      end
      let(:expected_ids) { products.sort_by { |product| [ product.published_at, product.id ] }.reverse.map(&:id) }

      it "returns every product exactly once, in order, when the pages are walked" do
        pages = walk("/api/v1/products", limit: 2)

        expect(pages.map { |page| page["data"].size }).to eq([ 2, 2, 2, 1 ])
        expect(pages.flat_map { |page| page["data"].map { |item| item["id"] } }).to eq(expected_ids)
        expect(pages.map { |page| page["meta"]["has_more"] }).to eq([ true, true, true, false ])
        expect(pages.last["meta"]).to include("next_cursor" => nil, "count" => 1, "limit" => 2)
      end

      it "breaks ties on the same timestamp by id for every page size" do
        (1..8).each do |limit|
          walked = walk("/api/v1/products", limit: limit).flat_map { |page| page["data"].map { |item| item["id"] } }

          expect(walked).to eq(expected_ids), "limit #{limit} returned #{walked}"
        end
      end

      it "keeps the filters while paging" do
        published(t0 + 2.days, supplier: other_supplier)
        published(t0 - 1.day, availability: "in_stock")

        walked = walk("/api/v1/products", supplier: "fnc", availability: "preorder", limit: 3).flat_map { |page| page["data"].map { |item| item["id"] } }

        expect(walked).to eq(expected_ids)
      end

      it "is not disturbed by a product published between two requests" do
        api_get "/api/v1/products", params: { limit: 4 }
        first_ids = ids
        cursor = json["meta"]["next_cursor"]

        published(t0 + 5.days)
        api_get "/api/v1/products", params: { limit: 4, cursor: cursor }

        expect(first_ids + ids).to eq(expected_ids)
        expect(json["meta"]["has_more"]).to be(false)
      end

      it "accepts the cursor of /products on /products/latest, which shares its ordering" do
        api_get "/api/v1/products", params: { limit: 5 }
        cursor = json["meta"]["next_cursor"]

        api_get "/api/v1/products/latest", params: { cursor: cursor }

        expect(response).to have_http_status(:ok)
        expect(ids).to eq(expected_ids.last(2))
      end

      [
        "garbage",
        "not a cursor!!",
        "e30",
        "bnVsbA",
        "WzEsMl0",
        Base64.urlsafe_encode64("plain text", padding: false),
        Base64.urlsafe_encode64(JSON.generate("o" => "published_at:desc", "v" => "2026-11-20T12:00:00Z"), padding: false),
        Base64.urlsafe_encode64(JSON.generate("o" => "published_at:desc", "v" => "2026-11-20T12:00:00Z", "id" => "7"), padding: false),
        Base64.urlsafe_encode64(JSON.generate("o" => "published_at:desc", "v" => "never", "id" => 7), padding: false),
        Base64.urlsafe_encode64(JSON.generate("o" => "published_at:asc", "v" => "2026-11-20T12:00:00Z", "id" => 7), padding: false),
        Base64.urlsafe_encode64(JSON.generate("o" => "id:desc", "v" => "2026-11-20T12:00:00Z", "id" => 7), padding: false),
        Base64.urlsafe_encode64("\xFF\xFE\x00".b, padding: false)
      ].each do |cursor|
        it "rejects the malformed cursor #{cursor.inspect} with 400 invalid_cursor" do
          api_get "/api/v1/products", params: { cursor: cursor }

          expect_api_error(:bad_request, "invalid_cursor", parameter: "cursor")
        end
      end

      it "rejects a truncated cursor" do
        api_get "/api/v1/products", params: { limit: 2 }
        cursor = json["meta"]["next_cursor"]

        api_get "/api/v1/products", params: { limit: 2, cursor: cursor[0, cursor.length - 7] }

        expect_api_error(:bad_request, "invalid_cursor", parameter: "cursor")
      end

      it "rejects a cursor that is not a single string" do
        get "/api/v1/products?cursor[]=abc", headers: api_headers
        expect_api_error(:bad_request, "invalid_cursor", parameter: "cursor")

        get "/api/v1/products?cursor[o]=published_at:desc", headers: api_headers
        expect_api_error(:bad_request, "invalid_cursor", parameter: "cursor")
      end

      it "rejects the cursor of a differently ordered endpoint" do
        api_get "/api/v1/products", params: { limit: 2 }
        published_cursor = json["meta"]["next_cursor"]
        api_get "/api/v1/products/updated", params: { limit: 2 }
        updated_cursor = json["meta"]["next_cursor"]
        expect(published_cursor).to be_present
        expect(updated_cursor).to be_present

        api_get "/api/v1/products/updated", params: { cursor: published_cursor }
        expect_api_error(:bad_request, "invalid_cursor", parameter: "cursor")

        api_get "/api/v1/products", params: { cursor: updated_cursor }
        expect_api_error(:bad_request, "invalid_cursor", parameter: "cursor")

        api_get "/api/v1/products/latest", params: { cursor: updated_cursor }
        expect_api_error(:bad_request, "invalid_cursor", parameter: "cursor")

        api_get "/api/v1/products/#{products.first.id}/changes", params: { cursor: published_cursor }
        expect_api_error(:bad_request, "invalid_cursor", parameter: "cursor")

        api_get "/api/v1/sync_runs", params: { cursor: published_cursor }
        expect_api_error(:bad_request, "invalid_cursor", parameter: "cursor")
      end

      it "rejects the cursor of the published listing on the pending listing and vice versa" do
        create_list(:product, 3, supplier: fnc, first_seen_at: t0, last_seen_at: t0)
        api_get "/api/v1/products", params: { limit: 2 }
        published_cursor = json["meta"]["next_cursor"]
        api_get "/api/v1/products", params: { limit: 2, extraction_status: "pending" }
        pending_cursor = json["meta"]["next_cursor"]
        expect(pending_cursor).to be_present

        api_get "/api/v1/products", params: { extraction_status: "pending", cursor: published_cursor }
        expect_api_error(:bad_request, "invalid_cursor", parameter: "cursor")

        api_get "/api/v1/products", params: { cursor: pending_cursor }
        expect_api_error(:bad_request, "invalid_cursor", parameter: "cursor")
      end
    end
  end

  describe "GET /api/v1/products/latest" do
    it "lists published products newest first with a default limit of 20" do
      create_list(:product, 21, :published, supplier: fnc, published_at: t0, content_changed_at: t0)
      newest = published(t0 + 1.day)
      create(:product, supplier: fnc, first_seen_at: t0 + 2.days, last_seen_at: t0 + 2.days)

      api_get "/api/v1/products/latest"

      expect(response).to have_http_status(:ok)
      expect(json["data"].size).to eq(20)
      expect(ids.first).to eq(newest.id)
      expect(ids).to eq(Product.published.sort_by { |product| [ product.published_at, product.id ] }.reverse.first(20).map(&:id))
      expect(json["meta"]).to include("limit" => 20, "count" => 20, "has_more" => true, "order" => "published_at desc, id desc")
    end

    it "honours limit and since" do
      published(t0 - 1.day)
      recent = published(t0)
      newest = published(t0 + 1.day)

      api_get "/api/v1/products/latest", params: { since: t0.iso8601 }
      expect(ids).to eq([ newest.id, recent.id ])

      api_get "/api/v1/products/latest", params: { since: t0.iso8601, limit: 1 }
      expect(ids).to eq([ newest.id ])
      expect(json["meta"]).to include("limit" => 1, "has_more" => true)
    end

    it "applies the same filters and validation as the listing" do
      mine = published(t0, availability: "in_stock")
      published(t0, supplier: other_supplier, availability: "in_stock")

      api_get "/api/v1/products/latest", params: { supplier: "fnc", availability: "in_stock" }
      expect(ids).to eq([ mine.id ])

      api_get "/api/v1/products/latest", params: { supplier: "nope" }
      expect_api_error(:bad_request, "invalid_parameter", parameter: "supplier")

      api_get "/api/v1/products/latest", params: { since: "soon" }
      expect_api_error(:bad_request, "invalid_parameter", parameter: "since")

      api_get "/api/v1/products/latest", params: { limit: 0 }
      expect_api_error(:bad_request, "invalid_parameter", parameter: "limit")
    end

    it "is walked completely with the cursor" do
      products = Array.new(5) { |index| published(t0 + index.minutes) }

      pages = walk("/api/v1/products/latest", limit: 2)

      expect(pages.flat_map { |page| page["data"].map { |item| item["id"] } }).to eq(products.reverse.map(&:id))
    end
  end

  describe "GET /api/v1/products/updated" do
    it "lists published products ordered by content_changed_at desc, then id desc" do
      first_published = published(t0 - 10.days)
      last_published = published(t0 - 1.day)
      tie_a = published(t0 - 5.days)
      tie_b = published(t0 - 4.days)
      first_published.update!(content_changed_at: t0 + 3.hours)
      last_published.update!(content_changed_at: t0 - 1.day)
      [ tie_a, tie_b ].each { |product| product.update!(content_changed_at: t0) }
      create(:product, supplier: fnc, first_seen_at: t0 + 1.day, last_seen_at: t0 + 1.day)

      api_get "/api/v1/products/updated"

      expect(response).to have_http_status(:ok)
      expect(ids).to eq([ first_published.id, tie_b.id, tie_a.id, last_published.id ])
      expect(json["meta"]).to eq("next_cursor" => nil, "has_more" => false, "limit" => 25, "count" => 4, "order" => "content_changed_at desc, id desc")
    end

    it "does not include changes_since without updated_since" do
      create(:product_change, product: published(t0), detected_at: t0)

      api_get "/api/v1/products/updated"

      expect(json["data"].size).to eq(1)
      expect(json["data"].first).not_to have_key("changes_since")
    end

    context "with updated_since" do
      let!(:stale) { published(t0 - 10.days) }
      let!(:repriced) { published(t0 - 9.days).tap { |product| product.update!(content_changed_at: t0 + 2.hours) } }
      let!(:restocked) { published(t0 - 8.days).tap { |product| product.update!(content_changed_at: t0) } }
      let!(:old_change) { create(:product_change, product: repriced, detected_at: t0 - 1.day) }
      let!(:price_change) { create(:product_change, product: repriced, detected_at: t0 + 1.hour) }
      let!(:latest_change) do
        create(:product_change, product: repriced, change_type: "availability_change", field_name: "availability",
                                previous_value: { "value" => "preorder" }, new_value: { "value" => "in_stock" }, detected_at: t0 + 2.hours)
      end

      it "returns the products changed since then, each with its changes_since" do
        api_get "/api/v1/products/updated", params: { updated_since: t0.iso8601 }

        expect(ids).to eq([ repriced.id, restocked.id ])
        expect(json["data"]).to all(have_key("changes_since"))
        expect(json["data"].first["changes_since"]).to eq(
          [
            { "id" => latest_change.id, "product_id" => repriced.id, "change_type" => "availability_change", "field" => "availability",
              "previous_value" => { "value" => "preorder" }, "new_value" => { "value" => "in_stock" },
              "detected_at" => "2026-11-20T14:00:00Z", "sync_run_id" => nil },
            { "id" => price_change.id, "product_id" => repriced.id, "change_type" => "price_change", "field" => "variants.default.full_price",
              "previous_value" => { "value" => "300.00" }, "new_value" => { "value" => "320.00" },
              "detected_at" => "2026-11-20T13:00:00Z", "sync_run_id" => nil }
          ]
        )
        expect(json["data"].last["changes_since"]).to eq([])
      end

      it "adds changes_since in the compact and full views too" do
        %w[compact full].each do |view|
          api_get "/api/v1/products/updated", params: { updated_since: t0.iso8601, view: view }

          expect(json["data"].first["changes_since"].map { |change| change["id"] }).to eq([ latest_change.id, price_change.id ])
        end
      end

      it "includes changes detected exactly at the boundary" do
        api_get "/api/v1/products/updated", params: { updated_since: (t0 + 1.hour).iso8601 }

        expect(ids).to eq([ repriced.id ])
        expect(json["data"].first["changes_since"].map { |change| change["id"] }).to eq([ latest_change.id, price_change.id ])
      end

      it "lists at most 25 changes per product, newest first" do
        changes = Array.new(26) { |index| create(:product_change, product: restocked, detected_at: t0 + index.seconds) }

        api_get "/api/v1/products/updated", params: { updated_since: t0.iso8601 }

        restocked_json = json["data"].find { |item| item["id"] == restocked.id }
        expect(restocked_json["changes_since"].map { |change| change["id"] }).to eq(changes.reverse.first(25).map(&:id))
      end

      it "rejects an invalid timestamp with 400 invalid_parameter" do
        api_get "/api/v1/products/updated", params: { updated_since: "recently" }

        expect_api_error(:bad_request, "invalid_parameter", parameter: "updated_since")
      end
    end

    it "is walked completely with the cursor, ties included" do
      products = Array.new(5) { |index| published(t0 - index.days) }
      products.each { |product| product.update!(content_changed_at: t0 + 1.day) }
      latest = published(t0 - 20.days).tap { |product| product.update!(content_changed_at: t0 + 2.days) }

      pages = walk("/api/v1/products/updated", limit: 2)

      expect(pages.flat_map { |page| page["data"].map { |item| item["id"] } }).to eq([ latest.id, *products.map(&:id).sort.reverse ])
      expect(pages.last["meta"]).to include("has_more" => false, "next_cursor" => nil)
    end

    it "applies the listing filters" do
      mine = published(t0, availability: "in_stock", studio: "Rocket Toys")
      published(t0, supplier: other_supplier, availability: "in_stock", studio: "Rocket Toys")
      published(t0, availability: "preorder", studio: "Rocket Toys")

      api_get "/api/v1/products/updated", params: { supplier: "fnc", availability: "in_stock", studio: "rocket toys" }
      expect(ids).to eq([ mine.id ])

      api_get "/api/v1/products/updated", params: { supplier: "nope" }
      expect_api_error(:bad_request, "invalid_parameter", parameter: "supplier")
    end
  end

  describe "GET /api/v1/products/:id" do
    it "returns the product by its numeric id" do
      product = messmer[:product]

      api_get "/api/v1/products/#{product.id}"

      expect(response).to have_http_status(:ok)
      expect(json.keys).to eq([ "data" ])
      expect(json["data"]).to include("id" => product.id, "supplier" => "fnc", "external_id" => "21577", "title" => "【Pre-order】Singularity Studio Messmer with LED")
    end

    it "returns the product by <supplier>:<external_id>" do
      product = messmer[:product]

      api_get "/api/v1/products/fnc:21577"

      expect(response).to have_http_status(:ok)
      expect(json["data"]["id"]).to eq(product.id)
    end

    it "matches the supplier slug case-insensitively" do
      product = messmer[:product]

      api_get "/api/v1/products/FNC:21577"

      expect(json["data"]["id"]).to eq(product.id)
    end

    it "resolves the same external id per supplier" do
      mine = messmer[:product]
      theirs = published(t0, supplier: other_supplier, external_id: "21577")

      api_get "/api/v1/products/other:21577"
      expect(json["data"]["id"]).to eq(theirs.id)

      api_get "/api/v1/products/fnc:21577"
      expect(json["data"]["id"]).to eq(mine.id)
    end

    it "returns a product that is not published yet, marked as pending" do
      product = create(:product, supplier: fnc, external_id: "40001", first_seen_at: t0, last_seen_at: t0)

      api_get "/api/v1/products/#{product.id}"

      expect(response).to have_http_status(:ok)
      expect(json["data"]).to include("id" => product.id, "extraction_status" => "pending", "published_at" => nil, "variants" => [], "images" => [])
    end

    it "answers 404 not_found for an unknown id" do
      messmer

      [ "0", (Product.maximum(:id) + 1).to_s, "99999999999999999999", "abc", "-1", "1.5", "fnc:99999", "nope:21577", "fnc:", ":21577" ].each do |id|
        api_get "/api/v1/products/#{id}"

        expect(response).to have_http_status(:not_found), "#{id.inspect} answered #{response.status}"
        expect(json["error"]["code"]).to eq("not_found")
        expect(json).not_to have_key("data")
      end
    end

    it "does not find a product through the numeric id of another record" do
      product = messmer[:product]

      api_get "/api/v1/products/fnc:#{product.id}"

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "views" do
    let(:product) { messmer[:product] }

    let(:compact_keys) do
      %w[
        id supplier external_id title studio character franchise scale availability release_date_raw release_date edition_size
        dimensions_cm variants features images source_url extraction_warnings first_picture_at published_at content_changed_at
      ]
    end
    let(:standard_keys) do
      %w[
        id supplier external_id title studio character franchise product_type scale material availability release_date_raw
        release_date release_date_precision edition_size dimensions_cm packaging_dimensions_cm features description variants
        images source_url extraction_status extraction_warnings needs_review first_seen_at first_picture_at published_at content_changed_at
        last_scraped_at delisted_at
      ]
    end

    it "serialises the standard view by default" do
      api_get "/api/v1/products/#{product.id}"

      expect(json["data"]).to eq(
        "id" => product.id,
        "supplier" => "fnc",
        "external_id" => "21577",
        "title" => "【Pre-order】Singularity Studio Messmer with LED",
        "studio" => "Singularity Studio",
        "character" => "Messmer",
        "franchise" => "Elden Ring",
        "product_type" => "Statue",
        "scale" => "1:4",
        "material" => "Resin, PU",
        "availability" => "preorder",
        "release_date_raw" => "Q3 2027",
        "release_date" => "2027-09-30",
        "release_date_precision" => "quarter",
        "edition_size" => 288,
        "dimensions_cm" => { "height" => 68, "width" => 59, "depth" => 42.5 },
        "packaging_dimensions_cm" => { "unlabeled" => [ 80, 70, 50 ] },
        "features" => [ "LED" ],
        "description" => "A statue of Messmer the Impaler.",
        "variants" => [
          {
            "id" => messmer[:standard].id, "key" => "standard", "external_id" => "501", "name" => "Standard",
            "options" => { "Version" => "Standard" }, "scale" => "1:4",
            "full_price" => "609.00", "deposit_price" => "209.00", "remaining_balance" => "400.00",
            "installment_plan" => [ { "label" => "Deposit", "amount" => "209.00" }, { "label" => "Balance", "amount" => "400.00" } ],
            "currency" => "USD", "availability" => "preorder", "dimensions_cm" => { "height" => 68 },
            "image_ids" => [ messmer[:primary].id ]
          },
          {
            "id" => messmer[:deluxe].id, "key" => "deluxe", "external_id" => nil, "name" => "Deluxe",
            "options" => { "Version" => "Deluxe" }, "scale" => nil,
            "full_price" => nil, "deposit_price" => nil, "remaining_balance" => nil, "installment_plan" => [],
            "currency" => nil, "availability" => nil, "dimensions_cm" => nil, "image_ids" => []
          }
        ],
        "images" => [
          {
            "id" => messmer[:primary].id,
            "url" => "https://cdn11.bigcommerce.com/s-x/images/stencil/original/products/21577/1/front.jpg?c=2",
            "position" => 0, "primary" => true, "alt" => "Front", "width" => 2000, "height" => 3000,
            "variant_ids" => [ messmer[:standard].id ]
          },
          {
            "id" => messmer[:second].id,
            "url" => "https://cdn11.bigcommerce.com/s-x/images/stencil/original/products/21577/2/back.jpg?c=2",
            "position" => 1, "primary" => false, "alt" => nil, "width" => nil, "height" => nil, "variant_ids" => []
          }
        ],
        "source_url" => "https://www.fanaticanimestore.com/pre-order-singularity-studio-messmer-with-led/",
        "extraction_status" => "complete",
        "extraction_warnings" => [
          { "code" => "full_price_unknown", "message" => "No full price for variant Deluxe", "field" => "variants.deluxe.full_price", "severity" => "review" }
        ],
        "needs_review" => true,
        "first_seen_at" => "2026-11-20T10:00:00Z",
        "first_picture_at" => "2026-11-20T09:00:00Z",
        "published_at" => "2026-11-20T12:00:00Z",
        "content_changed_at" => "2026-11-21T12:00:00Z",
        "last_scraped_at" => "2026-11-22T12:00:00Z",
        "delisted_at" => nil
      )
    end

    it "treats view=standard like the default and omits provenance" do
      api_get "/api/v1/products/#{product.id}"
      default_body = json

      api_get "/api/v1/products/#{product.id}", params: { view: "standard" }

      expect(json).to eq(default_body)
      expect(json["data"].keys).to eq(standard_keys)
      expect(json["data"]).not_to have_key("source_values")
      expect(json["data"]["variants"]).to all(satisfy { |variant| !variant.key?("price_source") && !variant.key?("price_candidates") })
      expect(json["data"]["images"]).to all(satisfy { |image| !image.key?("page_url") && !image.key?("verification_status") })
    end

    it "serialises the compact view with plain image URLs and the prices of each variant" do
      api_get "/api/v1/products/#{product.id}", params: { view: "compact" }

      expect(json["data"]).to eq(
        "id" => product.id,
        "supplier" => "fnc",
        "external_id" => "21577",
        "title" => "【Pre-order】Singularity Studio Messmer with LED",
        "studio" => "Singularity Studio",
        "character" => "Messmer",
        "franchise" => "Elden Ring",
        "scale" => "1:4",
        "availability" => "preorder",
        "release_date_raw" => "Q3 2027",
        "release_date" => "2027-09-30",
        "edition_size" => 288,
        "dimensions_cm" => { "height" => 68, "width" => 59, "depth" => 42.5 },
        "variants" => [
          { "name" => "Standard", "full_price" => "609.00", "deposit_price" => "209.00", "currency" => "USD" },
          { "name" => "Deluxe", "full_price" => nil, "deposit_price" => nil, "currency" => nil }
        ],
        "features" => [ "LED" ],
        "images" => [
          "https://cdn11.bigcommerce.com/s-x/images/stencil/original/products/21577/1/front.jpg?c=2",
          "https://cdn11.bigcommerce.com/s-x/images/stencil/original/products/21577/2/back.jpg?c=2"
        ],
        "source_url" => "https://www.fanaticanimestore.com/pre-order-singularity-studio-messmer-with-led/",
        "extraction_warnings" => [ "full_price_unknown" ],
        "first_picture_at" => "2026-11-20T09:00:00Z",
        "published_at" => "2026-11-20T12:00:00Z",
        "content_changed_at" => "2026-11-21T12:00:00Z"
      )
      expect(json["data"]["images"]).to all(be_a(String))
    end

    it "accepts compact=true as a synonym for view=compact" do
      api_get "/api/v1/products/#{product.id}", params: { view: "compact" }
      compact_body = json

      %w[true 1].each do |value|
        api_get "/api/v1/products/#{product.id}", params: { compact: value }

        expect(json).to eq(compact_body)
      end
    end

    it "keeps the standard view for compact=false" do
      api_get "/api/v1/products/#{product.id}", params: { compact: "false" }

      expect(json["data"].keys).to eq(standard_keys)
    end

    it "prefers an explicit view over compact=true" do
      api_get "/api/v1/products/#{product.id}", params: { view: "full", compact: "true" }

      expect(json["data"]).to have_key("source_values")
    end

    it "accepts the view name in any letter case" do
      api_get "/api/v1/products/#{product.id}", params: { view: "COMPACT" }

      expect(json["data"].keys).to eq(compact_keys)
    end

    it "adds source values and provenance in the full view" do
      api_get "/api/v1/products/#{product.id}"
      standard_data = json["data"]

      api_get "/api/v1/products/#{product.id}", params: { view: "full" }
      data = json["data"]

      expect(data.keys).to eq(standard_keys + [ "source_values" ])
      expect(data["source_values"]).to eq("specifications" => { "Studio" => "Singularity Studio", "Scale" => "1/4" }, "listed_price" => "$209.00")
      expect(data.except("source_values", "variants", "images")).to eq(standard_data.except("variants", "images"))

      expect(data["variants"].first).to include(standard_data["variants"].first)
      expect(data["variants"].first).to include("price_source" => "storefront_option_price", "price_candidates" => { "storefront_option_price" => "609.00" })
      expect(data["variants"].last).to include("price_source" => nil, "price_candidates" => nil)

      expect(data["images"].first).to include(standard_data["images"].first)
      expect(data["images"].first).to include(
        "page_url" => "https://cdn11.bigcommerce.com/s-x/images/stencil/1280x1280/products/21577/1/front.jpg?c=2",
        "zoom_url" => "https://cdn11.bigcommerce.com/s-x/images/stencil/1280x1280/products/21577/1/front.jpg?c=2",
        "thumbnail_url" => "https://cdn11.bigcommerce.com/s-x/images/stencil/100x100/products/21577/1/front.jpg?c=2",
        "url_origin" => "derived_verified", "verification_status" => "verified", "content_type" => "image/jpeg",
        "byte_size" => 123_456, "last_verified_at" => "2026-11-20T12:00:00Z"
      )
      expect(data["images"].last).to include("page_url" => nil, "url_origin" => "page", "verification_status" => "unverified", "last_verified_at" => nil)
    end

    it "returns an empty source_values object when nothing was recorded" do
      bare = published(t0)

      api_get "/api/v1/products/#{bare.id}", params: { view: "full" }

      expect(json["data"]["source_values"]).to eq({})
    end

    # They are for the person who prepares a product for the shop (#48).
    it "does not deliver the shipping costs a page states" do
      stated = published(t0, raw_data: { "source_values" => { "listed_price" => "$79.00", "shipping_costs" => [ { "region" => "EU", "cost" => "$50/50-75USD" } ] } })

      api_get "/api/v1/products/#{stated.id}", params: { view: "full" }

      expect(json["data"]["source_values"]).to eq("listed_price" => "$79.00")
      expect(response.body).not_to include("50-75USD")
    end

    it "applies the view to the listings" do
      product

      { "/api/v1/products" => {}, "/api/v1/products/latest" => {}, "/api/v1/products/updated" => {} }.each_key do |path|
        api_get path, params: { view: "compact" }
        expect(json["data"].first.keys).to eq(compact_keys), "#{path} view=compact"
        expect(json["data"].first["images"]).to all(be_a(String))

        api_get path, params: { compact: "true" }
        expect(json["data"].first.keys).to eq(compact_keys), "#{path} compact=true"

        api_get path
        expect(json["data"].first.keys).to eq(standard_keys), "#{path} default view"
        expect(json["data"].first["images"]).to all(be_a(Hash))

        api_get path, params: { view: "full" }
        expect(json["data"].first.keys).to eq(standard_keys + [ "source_values" ]), "#{path} view=full"
        expect(json["data"].first["variants"]).to all(have_key("price_source"))
      end
    end

    it "rejects an unknown view with 400 invalid_parameter everywhere" do
      [ "/api/v1/products", "/api/v1/products/latest", "/api/v1/products/updated", "/api/v1/products/#{product.id}" ].each do |path|
        api_get path, params: { view: "everything" }

        expect_api_error(:bad_request, "invalid_parameter", parameter: "view")
        expect(json["error"]["message"]).to include("compact, standard, full")
      end
    end

    it "serialises missing information as null, never as a guess" do
      bare = create(:product, :published, supplier: fnc, external_id: nil, original_title: "Bare", studio: nil, character: nil, franchise: nil,
                                          scale: nil, published_at: t0, content_changed_at: nil, last_scraped_at: nil, first_seen_at: t0, last_seen_at: t0)

      api_get "/api/v1/products/#{bare.id}"

      expect(json["data"]).to include(
        "external_id" => nil, "studio" => nil, "character" => nil, "franchise" => nil, "product_type" => nil, "scale" => nil,
        "material" => nil, "release_date_raw" => nil, "release_date" => nil, "release_date_precision" => nil, "edition_size" => nil,
        "dimensions_cm" => nil, "packaging_dimensions_cm" => nil, "features" => [], "description" => nil, "variants" => [], "images" => [],
        "extraction_warnings" => [], "content_changed_at" => nil, "last_scraped_at" => nil, "delisted_at" => nil
      )
    end
  end

  describe "money" do
    let(:product) { published(t0, external_id: "21577") }

    def variant_named(data, name) = data["variants"].find { |variant| variant["name"] == name }

    before do
      create(:product_variant, product: product, name: "Whole", full_price: BigDecimal("609"), deposit_price: BigDecimal("209"),
                               remaining_balance: BigDecimal("400"), position: 0)
      create(:product_variant, product: product, name: "Cents", full_price: BigDecimal("1299.5"), deposit_price: BigDecimal("0"),
                               remaining_balance: BigDecimal("1299.5"), position: 1)
      create(:product_variant, product: product, name: "Large", full_price: BigDecimal("1234567.89"), deposit_price: BigDecimal("0.01"),
                               remaining_balance: BigDecimal("1234567.88"), position: 2)
      create(:product_variant, product: product, name: "Unknown", full_price: nil, deposit_price: nil, remaining_balance: nil, position: 3)
    end

    %w[standard full].each do |view|
      it "is serialised as decimal strings in the #{view} view" do
        api_get "/api/v1/products/#{product.id}", params: { view: view }
        data = json["data"]

        expect(variant_named(data, "Whole")).to include("full_price" => "609.00", "deposit_price" => "209.00", "remaining_balance" => "400.00")
        expect(variant_named(data, "Cents")).to include("full_price" => "1299.50", "deposit_price" => "0.00", "remaining_balance" => "1299.50")
        expect(variant_named(data, "Large")).to include("full_price" => "1234567.89", "deposit_price" => "0.01", "remaining_balance" => "1234567.88")
        data["variants"].reject { |variant| variant["name"] == "Unknown" }.each do |variant|
          expect(variant.values_at("full_price", "deposit_price", "remaining_balance")).to all(be_a(String).and(match(/\A\d+\.\d{2}\z/)))
        end
      end
    end

    it "is serialised as decimal strings in the compact view" do
      api_get "/api/v1/products/#{product.id}", params: { view: "compact" }

      expect(json["data"]["variants"]).to eq(
        [
          { "name" => "Whole", "full_price" => "609.00", "deposit_price" => "209.00", "currency" => "USD" },
          { "name" => "Cents", "full_price" => "1299.50", "deposit_price" => "0.00", "currency" => "USD" },
          { "name" => "Large", "full_price" => "1234567.89", "deposit_price" => "0.01", "currency" => "USD" },
          { "name" => "Unknown", "full_price" => nil, "deposit_price" => nil, "currency" => "USD" }
        ]
      )
      expect(json["data"]["variants"].first["full_price"]).to be_a(String)
    end

    it "keeps unknown prices as null" do
      %w[compact standard full].each do |view|
        api_get "/api/v1/products/#{product.id}", params: { view: view }
        unknown = variant_named(json["data"], "Unknown")

        expect(unknown).to have_key("full_price")
        expect(unknown).to have_key("deposit_price")
        expect(unknown["full_price"]).to be_nil
        expect(unknown["deposit_price"]).to be_nil
        expect(unknown["remaining_balance"]).to be_nil unless view == "compact"
      end
    end

    it "never puts a JSON number into a price field of any endpoint or view" do
      create(:product_change, product: product, detected_at: t0)
      paths = [ "/api/v1/products", "/api/v1/products/latest", "/api/v1/products/updated", "/api/v1/products/#{product.id}", "/api/v1/products/fnc:21577" ]

      paths.product(%w[compact standard full]).each do |path, view|
        api_get path, params: { view: view, updated_since: (t0 - 1.day).iso8601 }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include('"full_price":"609.00"'), "#{path} view=#{view}"
        expect(response.body).not_to match(/"(?:full_price|deposit_price|remaining_balance)":\s*-?\d/), "#{path} view=#{view} has a numeric price"
        expect(response.body).not_to match(/"amount":\s*-?\d/)
      end
    end
  end

  describe "GET /api/v1/products/:id/changes" do
    let(:product) { published(t0, external_id: "21577") }
    let(:run) { create(:sync_run, supplier: fnc, started_at: t0, finished_at: t0 + 5.minutes) }
    let!(:created) do
      create(:product_change, product: product, change_type: "created", field_name: nil, previous_value: nil,
                              new_value: { "variants" => 2, "images" => 5 }, detected_at: t0)
    end
    let!(:price) { create(:product_change, product: product, sync_run: run, detected_at: t0 + 1.day) }
    let!(:availability) do
      create(:product_change, product: product, change_type: "availability_change", field_name: "availability",
                              previous_value: { "value" => "preorder" }, new_value: { "value" => "in_stock" }, detected_at: t0 + 2.days)
    end
    let!(:availability_tie) do
      create(:product_change, product: product, change_type: "availability_change", field_name: "availability",
                              previous_value: { "value" => "in_stock" }, new_value: { "value" => "out_of_stock" }, detected_at: t0 + 2.days)
    end
    let!(:foreign_change) { create(:product_change, product: published(t0), detected_at: t0 + 3.days) }

    it "lists the changes of the product newest first, ties broken by id" do
      api_get "/api/v1/products/#{product.id}/changes"

      expect(response).to have_http_status(:ok)
      expect(ids).to eq([ availability_tie.id, availability.id, price.id, created.id ])
      expect(json["meta"]).to eq("next_cursor" => nil, "has_more" => false, "limit" => 25, "count" => 4, "order" => "detected_at desc, id desc")
    end

    it "serialises each change" do
      api_get "/api/v1/products/#{product.id}/changes"

      expect(json["data"][2]).to eq(
        "id" => price.id, "product_id" => product.id, "change_type" => "price_change", "field" => "variants.default.full_price",
        "previous_value" => { "value" => "300.00" }, "new_value" => { "value" => "320.00" },
        "detected_at" => "2026-11-21T12:00:00Z", "sync_run_id" => run.id
      )
      expect(json["data"][3]).to eq(
        "id" => created.id, "product_id" => product.id, "change_type" => "created", "field" => nil,
        "previous_value" => nil, "new_value" => { "variants" => 2, "images" => 5 },
        "detected_at" => "2026-11-20T12:00:00Z", "sync_run_id" => nil
      )
    end

    it "is addressable by <supplier>:<external_id>" do
      api_get "/api/v1/products/fnc:21577/changes"

      expect(response).to have_http_status(:ok)
      expect(ids).to eq([ availability_tie.id, availability.id, price.id, created.id ])
    end

    it "filters by since, boundary included" do
      api_get "/api/v1/products/#{product.id}/changes", params: { since: (t0 + 1.day).iso8601 }
      expect(ids).to eq([ availability_tie.id, availability.id, price.id ])

      api_get "/api/v1/products/#{product.id}/changes", params: { since: (t0 + 1.day + 1.second).iso8601 }
      expect(ids).to eq([ availability_tie.id, availability.id ])

      api_get "/api/v1/products/#{product.id}/changes", params: { since: "2026-11-23" }
      expect(json["data"]).to eq([])
    end

    it "filters by change_type" do
      api_get "/api/v1/products/#{product.id}/changes", params: { change_type: "price_change" }
      expect(ids).to eq([ price.id ])

      api_get "/api/v1/products/#{product.id}/changes", params: { change_type: "created, PRICE_CHANGE" }
      expect(ids).to eq([ price.id, created.id ])

      api_get "/api/v1/products/#{product.id}/changes", params: { change_type: "delisted" }
      expect(json["data"]).to eq([])
    end

    it "combines since and change_type" do
      api_get "/api/v1/products/#{product.id}/changes", params: { change_type: "created,availability_change", since: (t0 + 1.hour).iso8601 }

      expect(ids).to eq([ availability_tie.id, availability.id ])
    end

    it "rejects an unknown change_type with 400 invalid_parameter" do
      api_get "/api/v1/products/#{product.id}/changes", params: { change_type: "price_change,renamed" }

      expect_api_error(:bad_request, "invalid_parameter", parameter: "change_type")
    end

    it "rejects an invalid since with 400 invalid_parameter" do
      api_get "/api/v1/products/#{product.id}/changes", params: { since: "the beginning" }

      expect_api_error(:bad_request, "invalid_parameter", parameter: "since")
    end

    it "pages with limit and cursor" do
      pages = walk("/api/v1/products/#{product.id}/changes", limit: 3)

      expect(pages.map { |page| page["data"].map { |item| item["id"] } }).to eq([ [ availability_tie.id, availability.id, price.id ], [ created.id ] ])
      expect(pages.first["meta"]).to include("limit" => 3, "count" => 3, "has_more" => true)
      expect(pages.last["meta"]).to include("has_more" => false, "next_cursor" => nil)

      one_by_one = walk("/api/v1/products/#{product.id}/changes", limit: 1, change_type: "availability_change")
      expect(one_by_one.flat_map { |page| page["data"].map { |item| item["id"] } }).to eq([ availability_tie.id, availability.id ])
    end

    it "rejects an invalid limit and a malformed cursor" do
      api_get "/api/v1/products/#{product.id}/changes", params: { limit: "many" }
      expect_api_error(:bad_request, "invalid_parameter", parameter: "limit")

      api_get "/api/v1/products/#{product.id}/changes", params: { cursor: "garbage" }
      expect_api_error(:bad_request, "invalid_cursor", parameter: "cursor")
    end

    it "returns an empty page for a product without changes" do
      quiet = published(t0)

      api_get "/api/v1/products/#{quiet.id}/changes"

      expect(response).to have_http_status(:ok)
      expect(json["data"]).to eq([])
      expect(json["meta"]).to include("count" => 0, "has_more" => false)
    end

    it "answers 404 not_found for an unknown product" do
      [ (Product.maximum(:id) + 1).to_s, "fnc:99999", "abc" ].each do |id|
        api_get "/api/v1/products/#{id}/changes"

        expect(response).to have_http_status(:not_found), "#{id.inspect} answered #{response.status}"
        expect(json["error"]["code"]).to eq("not_found")
      end
    end
  end
end
