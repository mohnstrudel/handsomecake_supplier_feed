module Suppliers
  module Fnc
    # Extracts the product gallery in its original order.
    #
    # What the real FNC pages provide (verified against live pages):
    #
    # * every gallery thumbnail is an `a[data-image-gallery-item]` whose `href` /
    #   `data-image-gallery-zoom-image-url` point at a 1280x1280 *bounding box*
    #   rendition (so a portrait original of 1280x1841 arrives as 890x1280);
    # * `data-image-gallery-new-image-srcset` lists width renditions up to
    #   `2560w`, which the CDN serves without upscaling;
    # * BigCommerce's CDN also serves the untouched upload under the size
    #   segment `original`. That URL is not printed in the page, so it is only
    #   used after the adapter has verified it with a HEAD request
    #   (`auxiliary["image_checks"]`). Otherwise the largest URL that literally
    #   appears in the page is used. No URL is ever invented.
    #
    # Only the gallery container is read, which keeps logos, payment icons,
    # banners and "related products" out of the result.
    class ImageParser
      Result = Data.define(:images, :warnings)

      GALLERY_SELECTOR = "[data-image-gallery], .productView-images".freeze
      ITEM_SELECTOR = "[data-image-gallery-item]".freeze
      STENCIL_SIZE = %r{/images/stencil/(?<size>original|\d+x\d+|\d+w)/(?<path>[^?#]+)}
      PRODUCT_PATH = %r{(?:\A|/)products/(?<product_id>\d+)/(?:images/)?(?<image_id>\d+)/}
      URL_ATTRIBUTES = %w[data-image-gallery-zoom-image-url href data-image-gallery-new-image-url].freeze
      SRCSET_ATTRIBUTES = %w[data-image-gallery-new-image-srcset].freeze
      IMAGE_EXTENSION = /\.(?:jpe?g|png|webp|gif|avif|bmp)\z/i
      THUMBNAIL_MIN_WIDTH = 320

      Candidate = Data.define(:url, :size, :score)

      def initialize(page, auxiliary: {})
        @page = page
        @doc = page.doc
        @base_url = page.url
        @product_id = page.external_id
        @checks = (auxiliary || {}).fetch("image_checks", {}) || {}
        @warnings = []
      end

      def call
        @result ||= extract
      end

      # URLs of original renditions that still need verification (used by the adapter).
      def derived_original_urls
        call.images.filter_map { |image| self.class.derived_original_url(image.source_url) }.uniq
      end

      def self.derived_original_url(url)
        return nil unless url.to_s.match?(STENCIL_SIZE)
        return nil if url.include?("/images/stencil/original/")

        url.sub(%r{/images/stencil/(?:\d+x\d+|\d+w)/}, "/images/stencil/original/")
      end

      private

      def extract
        images = gallery_images
        if images.empty?
          images = fallback_images
          if images.any?
            warn("gallery_missing", "The image gallery could not be read; only fallback images (main image / JSON-LD / Open Graph) were found.", severity: "review")
          else
            warn("images_missing", "No product images could be extracted.", severity: "error")
          end
        end

        images = finalize(images)
        unverified = images.count { |image| image.url_origin == "page" && self.class.derived_original_url(image.source_url) }
        if unverified.positive?
          warn("original_image_unverified", "#{unverified} image(s) use the largest rendition printed in the page because the original rendition could not be verified.", severity: "info")
        end

        Result.new(images: images, warnings: @warnings)
      end

      def gallery_images
        gallery = @doc.at_css(GALLERY_SELECTOR)
        return [] unless gallery

        groups = {}
        gallery.css(ITEM_SELECTOR).each do |item|
          candidates = candidates_for(item)
          next if candidates.empty?

          key = image_key(candidates.first.url)
          next if foreign_product?(candidates.first.url)

          group = (groups[key] ||= { candidates: [], item: item })
          group[:candidates].concat(candidates)
        end

        groups.map { |key, group| build_image(key, group[:candidates], group[:item]) }
      end

      def fallback_images
        urls = []
        main = @doc.at_css("[data-image-gallery-main]")
        if main
          urls << main["data-zoom-image"]
          main.css("img").each { |img| urls.concat(srcset_urls(img["data-srcset"])).concat(srcset_urls(img["srcset"])) << img["data-src"] << img["src"] }
        end
        urls.concat(Array(@page.json_ld_product&.dig("image")).map { |value| value.is_a?(Hash) ? value["url"] : value })
        urls << @page.meta("og:image")

        groups = {}
        urls.filter_map { |url| candidate(url) }.each do |entry|
          next if foreign_product?(entry.url)

          (groups[image_key(entry.url)] ||= []) << entry
        end
        groups.map { |key, candidates| build_image(key, candidates, nil) }
      end

      def candidates_for(item)
        urls = URL_ATTRIBUTES.map { |attribute| item[attribute] }
        SRCSET_ATTRIBUTES.each { |attribute| urls.concat(srcset_urls(item[attribute])) }
        item.css("img").each do |img|
          urls.concat(srcset_urls(img["data-srcset"])).concat(srcset_urls(img["srcset"]))
          urls << img["data-src"] << img["src"]
        end
        urls.filter_map { |url| candidate(url) }.uniq(&:url)
      end

      def build_image(key, candidates, item)
        candidates = candidates.uniq(&:url)
        best = candidates.max_by(&:score)
        zoom = resolve(item["data-image-gallery-zoom-image-url"] || item["href"]) if item
        img = item&.at_css("img")

        ImageData.new(
          key: key,
          external_id: best.url[PRODUCT_PATH, :image_id],
          source_url: best.url,
          original_url: best.url,
          zoom_url: zoom,
          thumbnail_url: thumbnail_from(candidates),
          alt_text: Normalization::Text.presence(img&.[]("alt")),
          primary: item ? item["class"].to_s.split.include?("is-main") : false
        )
      end

      # Decides the URL to expose, marks the primary image and numbers positions.
      def finalize(images)
        images = images.uniq(&:key)
        images.each_with_index do |image, index|
          image.position = index
          apply_verification(image)
        end
        primary = images.find(&:primary) || images.find { |image| main_image_key && image.key == main_image_key } || images.first
        images.each { |image| image.primary = image.equal?(primary) }
        images
      end

      def apply_verification(image)
        derived = self.class.derived_original_url(image.source_url)
        check = derived && @checks[derived]
        return unless check.is_a?(Hash) && check["ok"]

        image.original_url = derived
        image.url_origin = "derived_verified"
        image.verification_status = "verified"
        image.content_type = check["content_type"]
        image.byte_size = check["byte_size"]
        image.content_hash = check["etag"]
        image.verified_at = check["checked_at"]
      end

      def main_image_key
        @main_image_key ||= begin
          url = resolve(@doc.at_css("[data-image-gallery-main]")&.[]("data-zoom-image"))
          url && image_key(url)
        end
      end

      def thumbnail_from(candidates)
        widths = candidates.filter_map { |c| (width = c.size.to_s[/\A(\d+)w\z/, 1]) && [ width.to_i, c.url ] }
        chosen = widths.select { |width, _| width >= THUMBNAIL_MIN_WIDTH }.min_by(&:first) || widths.max_by(&:first)
        chosen&.last || candidates.min_by(&:score).url
      end

      def candidate(raw_url)
        url = resolve(raw_url) or return nil
        size = url[STENCIL_SIZE, :size]
        Candidate.new(url: url, size: size, score: score(size))
      end

      def score(size)
        case size
        when "original" then Float::INFINITY
        when /\A(\d+)w\z/ then Regexp.last_match(1).to_i + 0.5
        when /\A(\d+)x(\d+)\z/ then [ Regexp.last_match(1).to_i, Regexp.last_match(2).to_i ].min.to_f
        else 0.0
        end
      end

      # Identity of an image independent of the requested rendition size.
      def image_key(url)
        if (match = url.match(PRODUCT_PATH))
          "bc-#{match[:product_id]}-#{match[:image_id]}"
        else
          path = url[STENCIL_SIZE, :path] || url.sub(/[?#].*\z/, "")
          "url-#{Digest::SHA256.hexdigest(path)[0, 20]}"
        end
      end

      def foreign_product?(url)
        owner = url[PRODUCT_PATH, :product_id]
        owner.present? && @product_id.present? && owner != @product_id
      end

      # Inline data: URIs (lazy-loading placeholders) contain commas of their
      # own; they are dropped first so their payload is never mistaken for a URL.
      def srcset_urls(value)
        value.to_s.gsub(/data:\S+/i, "").split(",").filter_map { |part| part.strip.split(/\s+/).first.presence }
      end

      # Resolves relative and protocol-relative URLs; keeps CDN query parameters.
      def resolve(raw)
        value = raw.to_s.strip
        return nil if value.empty? || value.start_with?("data:", "javascript:", "#")

        uri = URI.join(@base_url, value)
        return nil unless uri.is_a?(URI::HTTP) && uri.host.present?
        return nil unless image_path?(uri.path)

        uri.scheme = "https"
        uri.fragment = nil
        uri.to_s
      rescue URI::InvalidURIError
        nil
      end

      # Only CDN renditions and paths with an image file extension count as
      # images, so stray attribute values never turn into gallery entries.
      def image_path?(path)
        path.to_s.match?(STENCIL_SIZE) || path.to_s.match?(IMAGE_EXTENSION)
      end

      def warn(code, message, severity:)
        @warnings << Warning.build(code, message, field: "images", severity: severity)
      end
    end
  end
end
