module Suppliers
  module Fnc
    # Fanatic Anime Store (FNC), a BigCommerce Stencil storefront.
    #
    # Facts established against the live site (see docs/FNC_INTEGRATION.md):
    #
    # * `/shop-all/?sort=newest` lists 20 products per page, newest first, and
    #   links the next page with <link rel="next">.
    # * Product cards and product pages expose BigCommerce's numeric product ID.
    # * The storefront price of a pre-order is the deposit. The price for any
    #   option combination is returned by the theme's own
    #   `POST /remote/v1/product-attributes/:id` call, which needs no session.
    # * Gallery images come from BigCommerce's CDN, which serves the untouched
    #   upload under the `original` size segment.
    class Adapter < BaseAdapter
      CATALOG_PATH = "/shop-all/?sort=newest".freeze
      OPTION_PRICE_PATH = "/remote/v1/product-attributes/%<id>s".freeze
      IMAGE_CHECK_TTL = 30.days
      # First path segments that are shop pages, never products.
      RESERVED_SLUGS = %w[
        shop-all products on-sale exclusive-sales r18 best-selling overseas-warehouse recommend
        girl-pvc-figures after-sale-support about-us faq shipping-after-sale contact-us
        looking-for-statue social-platform-cooperation brands blog cart checkout account login
        search sitemap content categories giftcertificates wishlist compare rss-syndication
        video-game console-game-characters remote api admin feeds
      ].freeze
      # Percent-encoding is accepted for non-ASCII characters only, so an encoded
      # slash, dot or backslash cannot be smuggled into the single path segment.
      SLUG = /\A[a-z0-9](?:[a-z0-9\-_]|%[89a-f][0-9a-f])*\z/i

      # FNC's standing first line of every description, as the four
      # recorded pages show it: "FNC Select – Artistry in every detail.
      # Redefine collection with excellence."
      DESCRIPTION_BOILERPLATE = [ /\AFNC Select\b.*\bArtistry in every detail\b/i ].freeze

      def self.description_boilerplate = DESCRIPTION_BOILERPLATE

      def self.picture_uploaded_at(url, external_id:, now: Time.current) = PictureTime.call(url, external_id: external_id, now: now)

      def self.canonical_product_url(supplier, url)
        uri = URI.parse(url.to_s.strip)
        return nil unless uri.is_a?(URI::HTTPS) && uri.userinfo.nil? && uri.port == 443

        host = uri.host.to_s.downcase
        return nil unless host == supplier.host || "www.#{host}" == supplier.host

        segments = uri.path.to_s.split("/").reject(&:empty?)
        return nil unless segments.size == 1

        slug = segments.first
        return nil unless slug.match?(SLUG) && !RESERVED_SLUGS.include?(slug.downcase)

        "https://#{supplier.host}/#{slug}/"
      rescue URI::InvalidURIError
        nil
      end

      # --- Discovery ---------------------------------------------------------

      def catalog_start_url
        setting("catalog_url").presence || URI.join(supplier.base_url, CATALOG_PATH).to_s
      end

      def discover_products(page_url)
        response = http.get(page_url)
        parse_catalog_page(response.body, url: response.url)
      end

      def parse_catalog_page(body, url:)
        page = CatalogParser.new(body, url: url, canonicalizer: ->(href) { canonical_product_url(href) }).call
        page.with(next_page_url: same_catalog?(page.next_page_url, url) ? page.next_page_url : nil)
      end

      # --- Product details ---------------------------------------------------

      def fetch_product_source(url, previous: nil)
        canonical = canonical_product_url(url) or raise UnsupportedUrlError, "#{url} is not an FNC product URL"
        response = http.get(canonical)
        page = PageDocument.new(response.body, url: response.url)
        raise NotAProductPageError, "#{response.url} is not an FNC product page" unless page.product_page?

        auxiliary = {}
        auxiliary["option_prices"] = fetch_option_prices(page) if setting("option_price_lookup", true)
        auxiliary["image_checks"] = check_original_images(page, previous) if setting("verify_original_images", true)

        ProductSource.new(url: response.url, status: response.status, body: response.body, auxiliary: auxiliary.compact_blank, fetched_at: Time.current)
      end

      def parse_product(source)
        parser(source).call
      end

      def extract_external_id(source)
        PageDocument.new(source.body, url: source.url).external_id
      end

      def extract_variants(source)
        parser(source).variants.variants
      end

      def extract_images(source)
        parser(source).images.images
      end

      def detect_availability(source)
        parser(source).detect_availability
      end

      def normalize(raw)
        raw = raw.to_h.transform_keys(&:to_sym)
        release = Normalization::ReleaseDate.parse(raw[:release_date])
        {
          scale: Normalization::Scale.parse_all(raw[:scale]).join("/").presence,
          dimensions: Normalization::Dimensions.parse(raw[:size]),
          packaging_dimensions: Normalization::Dimensions.parse(raw[:packaging_size]),
          release_date: release&.date,
          release_date_precision: release&.precision,
          availability: Normalization::Availability.normalize(raw[:availability]),
          price: Normalization::Currency.parse(raw[:price])
        }
      end

      private

      def parser(source)
        ProductParser.new(source, generic_categories: setting("generic_categories"), max_variants: max_variants)
      end

      def max_variants
        setting("max_variants", VariantParser::DEFAULT_MAX_VARIANTS).to_i
      end

      # Asks the storefront what it charges for each variant with "Full payment"
      # and with "Deposit Only". Failures are recorded, never fatal: the parser
      # then falls back to the specification fields and says so.
      def fetch_option_prices(page)
        external_id = page.external_id or return nil
        queries = VariantParser.new(page, max_variants: max_variants).price_queries
        queries = queries.first(setting("max_option_price_requests", 24).to_i)
        endpoint = URI.join(supplier.base_url, format(OPTION_PRICE_PATH, id: external_id)).to_s

        queries.map do |query|
          next query.merge("error" => "skipped: endpoint refused earlier in this run") if @option_prices_refused

          begin
            params = [ [ "action", "add" ], [ "product_id", external_id ], [ "qty[]", "1" ] ] +
                     query["selection"].map { |attribute, value| [ "attribute[#{attribute}]", value ] }
            response = http.post_form(endpoint, params, headers: { "Accept" => "application/json", "X-Requested-With" => "XMLHttpRequest" })
            query.merge("status" => response.status, "body" => response.body)
          rescue Http::BlockedError, Http::RobotsDisallowedError => e
            @option_prices_refused = true
            EventLog.warn("fnc.option_price.refused", supplier: supplier.slug, status: e.status, reason: e.class.name.demodulize)
            query.merge("status" => e.status, "error" => e.message)
          rescue Http::Error => e
            query.merge("status" => e.status, "error" => e.message)
          end
        end
      end

      # Verifies the CDN's `original` rendition of every gallery image with a
      # HEAD request before it is exposed. Earlier positive checks are reused.
      def check_original_images(page, previous)
        earlier = previous.is_a?(Hash) ? previous.fetch("image_checks", {}) || {} : {}
        urls = ImageParser.new(page).derived_original_urls.first(setting("max_image_checks", 60).to_i)

        urls.to_h do |url|
          known = earlier[url]
          [ url, reusable?(known) ? known : head_check(url) ]
        end
      end

      def reusable?(check)
        return false unless check.is_a?(Hash) && check["ok"]

        checked_at = Time.zone.parse(check["checked_at"].to_s)
        checked_at.present? && checked_at > IMAGE_CHECK_TTL.ago
      rescue ArgumentError
        false
      end

      def head_check(url)
        response = http.head(url)
        type = response.content_type
        {
          "ok" => response.status == 200 && type.start_with?("image/"),
          "status" => response.status,
          "content_type" => type.presence,
          "byte_size" => response.header("content-length")&.to_i,
          "etag" => response.header("etag")&.delete('"').presence,
          "checked_at" => Time.current.utc.iso8601
        }.compact
      rescue Http::Error => e
        { "ok" => false, "status" => e.status, "error" => e.message.truncate(200), "checked_at" => Time.current.utc.iso8601 }.compact
      end

      def same_catalog?(next_url, current_url)
        return false if next_url.blank?

        following = URI.parse(next_url)
        current = URI.parse(current_url)
        following.is_a?(URI::HTTPS) && following.host == current.host && following.path == current.path
      rescue URI::InvalidURIError
        false
      end
    end
  end
end
