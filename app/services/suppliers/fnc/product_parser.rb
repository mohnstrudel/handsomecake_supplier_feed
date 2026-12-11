module Suppliers
  module Fnc
    # Turns a fetched FNC product page (plus auxiliary storefront responses)
    # into normalised ProductData. Pure and deterministic: no network, no clock.
    #
    # Missing information stays nil and is reported as an extraction warning;
    # nothing is guessed.
    class ProductParser
      LABELS = {
        studio: [ "brand", "studio", "manufacturer", "maker" ],
        character: [ "product name", "product", "character", "character name", "name" ],
        franchise: [ "series", "franchise", "anime", "ip", "origin", "from" ],
        product_type: [ "type", "product type" ],
        scale: [ "scale" ],
        size: [ "size", "product size", "statue size", "dimensions", "dimension" ],
        packaging: [ "package size", "packing size", "packaging size", "box size", "carton size", "package dimensions" ],
        material: [ "materials", "material" ],
        edition_size: [ "es", "edition size", "limited", "limited edition", "limit", "edition" ],
        release: [ "estimated release time", "estimated release date", "release date", "release time", "release", "estimated shipping", "estimated delivery", "eta" ]
      }.freeze

      FEATURE_PATTERNS = {
        "LED" => /(?<![A-Za-z])LED(?![A-Za-z])/i,
        "Licensed" => /\blicen[sc]ed\b/i,
        "Action Figure" => /\baction\s+figure\b/i,
        "Cast-off" => /\bcast[\s-]?off\b/i
      }.freeze

      PRODUCT_TYPE_PATTERNS = {
        "Action Figure" => /\baction\s+figure\b/i,
        "PVC Figure" => /\bpvc\s+figure\b/i,
        "Statue" => /\bstatue\b/i
      }.freeze

      # FNC files products under "PRODUCTS/<group>/<franchise>", for example
      # "PRODUCTS/Video Game/Elden Ring". The third level names the franchise
      # unless it is one of these organisational buckets.
      FRANCHISE_ROOT = "products".freeze
      GENERIC_CATEGORIES = [
        "all", "others", "other", "others anime", "other anime", "others game", "other game",
        "pre-order", "preorder", "in-stock", "in stock", "on sale", "sale", "new arrivals"
      ].freeze

      TITLE_TAG = /[【\[]\s*([^】\]]{2,30}?)\s*[】\]]/
      STUDIO_IN_TITLE = /\A\s*(?:[【\[][^】\]]*[】\]]\s*)*(.+?\b(?:Studios?|Toys))\b/i

      def initialize(source, generic_categories: nil, max_variants: VariantParser::DEFAULT_MAX_VARIANTS)
        @source = source
        @page = PageDocument.new(source.body, url: source.url)
        @generic_categories = (GENERIC_CATEGORIES + Array(generic_categories).map { |c| c.to_s.downcase }).uniq
        @max_variants = max_variants
      end

      attr_reader :page

      def call
        raise NotAProductPageError, "#{@source.url} is not an FNC product page" unless @page.product_page?

        data = ProductData.new(
          external_id: @page.external_id,
          canonical_url: @page.canonical_url,
          title: @page.title,
          currency: @page.currency
        )
        data.warn("external_id_missing", "No supplier product ID was found on the page.", field: "external_id") if data.external_id.nil?
        data.warn("title_missing", "The product title could not be extracted.", field: "original_title", severity: "error") if data.title.nil?

        assign_attributes(data)
        assign_variants(data)
        assign_images(data)
        data.availability = availability(data)
        data.stock_quantity = @page.stock_quantity
        data.source_values = source_values
        data.raw = raw_data
        data
      end

      def variants
        @variants ||= VariantParser.new(@page, auxiliary: @source.auxiliary, max_variants: @max_variants).call
      end

      def images
        @images ||= ImageParser.new(@page, auxiliary: @source.auxiliary).call
      end

      def detect_availability
        availability(nil)
      end

      private

      def assign_attributes(data)
        data.studio = spec(:studio) || studio_from_title(data)
        data.character = spec(:character)
        data.franchise = spec(:franchise) || franchise_from_categories(data)
        data.product_type = spec(:product_type) || PRODUCT_TYPE_PATTERNS.find { |_, pattern| data.title.to_s.match?(pattern) }&.first
        data.material = spec(:material)
        data.description = @page.description_lines.join("\n").presence
        data.features = FEATURE_PATTERNS.select { |_, pattern| data.title.to_s.match?(pattern) }.keys

        assign_scale(data)
        assign_edition_size(data)
        assign_release_date(data)
        assign_dimensions(data)
      end

      def assign_scale(data)
        raw = spec(:scale)
        scales = Normalization::Scale.parse_all(raw)
        scales = Normalization::Scale.parse_all(data.title) if scales.empty? && raw.nil?
        data.scale = scales.join("/").presence
        data.warn("scale_unparsed", "Scale #{raw.inspect} is not a 1:N scale.", field: "scale", severity: "info") if raw && scales.empty?
      end

      def assign_edition_size(data)
        raw = spec(:edition_size) or return
        if (match = raw.match(/\A(\d{1,7})\s*(?:pcs?|pieces|sets?|units?)?\z/i))
          data.edition_size = match[1].to_i
        elsif !Normalization::ReleaseDate.unknown?(raw)
          data.warn("edition_size_unparsed", "Edition size #{raw.inspect} is not a plain number.", field: "edition_size", severity: "info")
        end
      end

      def assign_release_date(data)
        raw = spec(:release) or return
        data.release_date_raw = raw
        parsed = Normalization::ReleaseDate.parse(raw)
        if parsed
          data.release_date = parsed.date
          data.release_date_precision = parsed.precision
        elsif !Normalization::ReleaseDate.unknown?(raw)
          data.warn("release_date_unparsed", "Release date #{raw.inspect} could not be normalised.", field: "release_date", severity: "info")
        end
      end

      def assign_dimensions(data)
        if (raw = spec(:size))
          data.dimensions = Normalization::Dimensions.parse(raw)
          data.warn("dimensions_unparsed", "Size #{raw.inspect} could not be normalised.", field: "dimensions", severity: "info") if data.dimensions.nil?
        end
        if (raw = spec(:packaging))
          data.packaging_dimensions = Normalization::Dimensions.parse(raw)
          data.warn("packaging_dimensions_unparsed", "Packaging size #{raw.inspect} could not be normalised.", field: "packaging_dimensions", severity: "info") if data.packaging_dimensions.nil?
        end
      end

      def assign_variants(data)
        result = variants
        data.variants = result.variants
        data.warnings.concat(result.warnings)
        data.variants.each { |variant| variant.packaging_dimensions ||= nil }
      end

      def assign_images(data)
        result = images
        data.images = result.images
        data.warnings.concat(result.warnings)
        link_variant_images(data)
      end

      # A storefront price lookup may name the image of the chosen variant.
      def link_variant_images(data)
        data.variants.each do |variant|
          template = variant.raw["image_template"] or next
          image_id = template[ImageParser::PRODUCT_PATH, :image_id] or next
          image = data.images.find { |candidate| candidate.external_id == image_id } or next

          variant.image_keys |= [ image.key ]
          image.variant_keys |= [ variant.key ]
        end
      end

      # --- availability --------------------------------------------------------

      def availability(data)
        offer = Normalization::Availability.normalize(@page.json_ld_product&.dig("offers", "availability").to_s.split("/").last)
        bc = @page.bc_data
        return "discontinued" if offer == "discontinued"
        return "out_of_stock" if bc["instock"] == false || bc["purchasable"] == false || offer == "out_of_stock"

        tagged = Normalization::Availability.normalize(title_tag)
        return tagged unless tagged == "unknown"

        categorised = (@page.categories + @page.breadcrumbs).map { |c| Normalization::Availability.normalize(c.split("/").last) }
                                                           .find { |value| %w[preorder in_stock].include?(value) }
        return categorised if categorised
        return offer unless offer == "unknown"

        data&.warn("availability_unknown", "Availability could not be determined from the page.", field: "availability")
        "unknown"
      end

      def title_tag
        @page.title.to_s[TITLE_TAG, 1]
      end

      # --- attribute helpers ---------------------------------------------------

      # A specification value by canonical key: specification fields first,
      # then "Label: value" lines of the description.
      def spec(key)
        labels = LABELS.fetch(key)
        [ @page.custom_fields, @page.description_fields ].each do |pairs|
          found = pairs.find { |label, _| labels.include?(label.downcase) }
          return found.last if found
        end
        nil
      end

      def studio_from_title(data)
        studio = data.title.to_s[STUDIO_IN_TITLE, 1]
        return nil if studio.blank?

        data.warn("studio_from_title", "Studio was taken from the product title because no Brand specification exists.", field: "studio", severity: "info")
        Normalization::Text.squish(studio)
      end

      def franchise_from_categories(data)
        candidates = franchise_candidates
        return candidates.first if candidates.size == 1

        if candidates.size > 1
          data.warn("franchise_ambiguous", "Several categories could name the franchise: #{candidates.join(', ')}.", field: "franchise", severity: "info")
        end
        nil
      end

      def franchise_candidates
        @page.categories.map { |path| path.split("/").map { |segment| Normalization::Text.squish(segment) } }
             .select { |segments| segments.size >= 3 && segments.first.casecmp?(FRANCHISE_ROOT) }
             .map { |segments| segments[2] }
             .reject { |name| name.empty? || @generic_categories.include?(name.downcase) }.uniq
      end

      # --- provenance ----------------------------------------------------------

      def source_values
        payment = @page.payment_option
        {
          "title" => @page.title,
          "specifications" => @page.custom_fields.to_h,
          "description_specifications" => @page.description_fields.to_h.presence,
          "listed_price" => @page.listed_price&.raw.presence || @page.listed_price&.to_s,
          "payment_options" => payment&.values&.map(&:label),
          "variant_options" => @page.variant_options.to_h { |option| [ option.label, option.values.map(&:label) ] }.presence,
          "payment_plan" => @page.description_lines.select { |line| line.match?(/\A(deposit|price|\w+ month)\s*[:：]/i) }.presence,
          "breadcrumbs" => @page.breadcrumbs.presence,
          "categories" => @page.categories.presence,
          "structured_availability" => @page.json_ld_product&.dig("offers", "availability"),
          "title_tag" => title_tag,
          # For the import layer only (Product::IMPORT_ONLY_SOURCE_VALUES).
          "shipping_costs" => @page.shipping_costs.presence
        }.compact
      end

      def raw_data
        json_ld = @page.json_ld_product&.except("description")
        {
          "bc_data" => @page.bc_data.presence,
          "json_ld" => json_ld,
          "open_graph" => %w[og:title og:image og:url product:price:amount product:price:currency].to_h { |name| [ name, @page.meta(name) ] }.compact.presence,
          "options" => @page.options.map { |option|
            { "id" => option.id, "label" => option.label, "type" => option.type, "payment" => option.payment?,
              "values" => option.values.map { |value| { "id" => value.id, "label" => value.label, "payment_role" => value.payment_role&.to_s }.compact } }
          }.presence
        }.compact
      end
    end
  end
end
