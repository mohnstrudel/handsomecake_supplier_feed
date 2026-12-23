module Api
  module V1
    # JSON representation of a product in three sizes:
    #
    #   compact   the essentials for AI consumers: identity, key attributes,
    #             full prices and directly usable image URLs
    #   standard  everything normalised, without provenance (default)
    #   full      standard plus original source values and image/price provenance
    #
    # Money is serialised as decimal strings ("609.00"), never as floats.
    class ProductSerializer
      AXES = %w[height width depth length].freeze

      def initialize(product, view: "standard", changes: nil)
        @product = product
        @view = view
        @changes = changes
      end

      def as_json(*)
        data = @view == "compact" ? compact : standard
        data[:changes_since] = @changes.map { |change| ChangeSerializer.new(change).as_json } if @changes
        data
      end

      def self.dimensions_cm(value)
        return nil unless value.is_a?(Hash)

        result = value.slice(*AXES)
        result = result.merge("unlabeled" => value["unlabeled"]) if value["unlabeled"].present?
        result.presence
      end

      def self.money(amount)
        Normalization::Currency.format(amount)
      end

      private

      def compact
        {
          id: @product.id,
          supplier: @product.supplier.slug,
          external_id: @product.external_id,
          title: @product.original_title,
          studio: @product.studio,
          character: @product.character,
          franchise: @product.franchise,
          scale: @product.scale,
          availability: @product.availability,
          release_date_raw: @product.release_date_raw,
          release_date: @product.release_date&.iso8601,
          edition_size: @product.edition_size,
          dimensions_cm: self.class.dimensions_cm(@product.dimensions),
          variants: @product.variants.map { |variant|
            { name: variant.name, full_price: self.class.money(variant.full_price),
              deposit_price: self.class.money(variant.deposit_price), currency: variant.currency }
          },
          features: Array(@product.features),
          images: @product.images.map(&:original_url),
          source_url: @product.source_url,
          extraction_warnings: @product.warnings.map { |warning| warning["code"] },
          first_picture_at: @product.first_picture_at&.utc&.iso8601,
          published_at: @product.published_at&.utc&.iso8601,
          content_changed_at: @product.content_changed_at&.utc&.iso8601
        }
      end

      def standard
        data = {
          id: @product.id,
          supplier: @product.supplier.slug,
          external_id: @product.external_id,
          title: @product.original_title,
          studio: @product.studio,
          character: @product.character,
          franchise: @product.franchise,
          product_type: @product.product_type,
          scale: @product.scale,
          material: @product.material,
          availability: @product.availability,
          release_date_raw: @product.release_date_raw,
          release_date: @product.release_date&.iso8601,
          release_date_precision: @product.release_date_precision,
          edition_size: @product.edition_size,
          dimensions_cm: self.class.dimensions_cm(@product.dimensions),
          packaging_dimensions_cm: self.class.dimensions_cm(@product.packaging_dimensions),
          features: Array(@product.features),
          description: @product.description,
          variants: @product.variants.map { |variant| variant_json(variant) },
          images: @product.images.map { |image| image_json(image) },
          source_url: @product.source_url,
          extraction_status: @product.extraction_status,
          extraction_warnings: @product.warnings,
          needs_review: @product.needs_review,
          first_seen_at: @product.first_seen_at&.utc&.iso8601,
          first_picture_at: @product.first_picture_at&.utc&.iso8601,
          published_at: @product.published_at&.utc&.iso8601,
          content_changed_at: @product.content_changed_at&.utc&.iso8601,
          last_scraped_at: @product.last_scraped_at&.utc&.iso8601,
          delisted_at: @product.delisted_at&.utc&.iso8601
        }
        data[:source_values] = @product.delivered_source_values if @view == "full"
        data
      end

      def variant_json(variant)
        data = {
          id: variant.id,
          key: variant.variant_key,
          external_id: variant.external_id,
          name: variant.name,
          options: variant.options,
          scale: variant.scale,
          full_price: self.class.money(variant.full_price),
          deposit_price: self.class.money(variant.deposit_price),
          remaining_balance: self.class.money(variant.remaining_balance),
          installment_plan: Array(variant.installment_plan),
          currency: variant.currency,
          availability: variant.availability,
          dimensions_cm: self.class.dimensions_cm(variant.dimensions),
          image_ids: variant.variant_images.map(&:product_image_id)
        }
        if @view == "full"
          data[:price_source] = variant.price_source
          data[:price_candidates] = variant.raw_data["price_candidates"]
        end
        data
      end

      def image_json(image)
        data = {
          id: image.id,
          url: image.original_url,
          position: image.position,
          primary: image.primary,
          alt: image.alt_text,
          width: image.width,
          height: image.height,
          variant_ids: image.variant_images.map(&:product_variant_id)
        }
        if @view == "full"
          data.merge!(
            page_url: image.source_url, zoom_url: image.zoom_url, thumbnail_url: image.thumbnail_url,
            url_origin: image.url_origin, verification_status: image.verification_status,
            content_type: image.content_type, byte_size: image.byte_size,
            last_verified_at: image.last_verified_at&.utc&.iso8601
          )
        end
        data
      end
    end
  end
end
