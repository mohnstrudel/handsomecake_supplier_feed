module Imports
  module Steps
    # The variants the shop will offer: one per variant of the supplier's
    # listing, with what distinguishes it and the price its calculation
    # starts from.
    #
    # The basis is the supplier's full price in USD. Where a person attached
    # an addon the supplier sells separately, its full price is added. An
    # option the supplier offers within the listing is not added: the
    # supplier's price for that combination already contains it.
    class ReadVariants < Base
      step "variants"
      requires "eligibility"

      def input
        {
          "scale" => product.scale, "dimensions" => product.dimensions,
          "variants" => product.variants.map { |variant|
            variant.attributes.slice("variant_key", "name", "options", "scale", "dimensions", "full_price", "currency")
          },
          "addons" => prepared.variants.flat_map { |variant|
            addons(variant).map { |addon| [ variant.variant_key, addon.id, addon.full_price, addon.currency ] }
          },
          # Only what a person did: the step's own results are no input of it.
          "locked" => prepared.variants.filter_map { |variant| [ variant.variant_key, variant.locked_fields.sort ] if variant.locked_fields.any? },
          "editions" => FeedSettings.import_editions, "scales" => FeedSettings.import_scales
        }
      end

      def call
        reader = VariantReading.new
        listed = product.variants.to_a
        problems = Hash.new { |hash, code| hash[code] = [] }

        PreparedVariant.transaction do
          kept = listed.each_with_index.map { |supplier_variant, position| sync(supplier_variant, position, reader, problems) }
          (prepared.variants.to_a - kept).each { |variant| variant.update!(status: "withdrawn", status_reasons: [ "not_listed" ]) unless variant.withdrawn? }
        end

        report(listed, problems)
      end

      private

      def sync(supplier_variant, position, reader, problems)
        variant = prepared.variants.detect { |row| row.variant_key == supplier_variant.variant_key } || prepared.variants.build(variant_key: supplier_variant.variant_key)
        reading = reader.call(product, supplier_variant)

        variant.position = position
        variant.prepare(reading.scale_basis == "estimated" ? "derived" : "supplier", scale: reading.scale, scale_basis: reading.scale_basis)
        variant.prepare("derived", edition: reading.edition, color: reading.color)
        variant.prepare("supplier", dimensions: reading.dimensions)
        variant.prepare("derived", name: [ variant.edition, variant.color, variant.scale ].compact.join(" / ").presence || supplier_variant.name)
        variant.unresolved_options = reading.unresolved

        basis, problem = basis(variant, supplier_variant)
        below = basis && basis < ::Pricing::Rules::MINIMUM_USD
        variant.assign_attributes(supplier_price_usd: basis, status: below ? "excluded" : "active", status_reasons: below ? [ "below_minimum_price" ] : [])
        variant.save!
        variant.sources.find_or_create_by!(product_variant: supplier_variant) { |source| source.role = "base" }

        label = variant.name
        problems[problem] << label if problem
        problems["below_minimum"] << label if below
        problems["unresolved"] << "#{label}: #{reading.unresolved.map { |option| "#{option['name']} = #{option['value']}" }.join(', ')}" if reading.unresolved.any?
        if variant.scale_estimated?
          problems["estimated"] << "#{variant.scale} from a height of #{reading.dimensions.to_h['height']} cm (#{[ variant.edition, variant.color ].compact.join(' / ').presence || supplier_variant.name})"
        end
        variant
      end

      # [ full price in USD, why there is none ]
      def basis(variant, supplier_variant)
        parts = [ supplier_variant, *addons(variant) ]
        return [ nil, "full_price_unknown" ] if parts.any? { |part| part.full_price.nil? }
        return [ nil, "currency_not_usd" ] unless parts.all? { |part| part.currency == ::Pricing::Rules::BASIS_CURRENCY }

        [ parts.sum(BigDecimal("0"), &:full_price), nil ]
      end

      def addons(variant)
        variant.new_record? ? [] : variant.sources.select { |source| source.role == "addon" }.map(&:product_variant)
      end

      def report(listed, problems)
        review = []
        review << reason("no_variants", "The listing has no variant with a price.") if listed.empty?
        review << reason("full_price_unknown", problems["full_price_unknown"].join("; ")) if problems["full_price_unknown"].any?
        review << reason("currency_not_usd", problems["currency_not_usd"].join("; ")) if problems["currency_not_usd"].any?
        review << reason("variant_option_unresolved", problems["unresolved"].join("; ")) if problems["unresolved"].any?

        all_below = listed.any? && problems["below_minimum"].size == listed.size
        notes = []
        notes << reason("scale_estimated", problems["estimated"].join("; ")) if problems["estimated"].any?
        notes << reason("variants_below_minimum", problems["below_minimum"].join("; ")) if problems["below_minimum"].any? && !all_below

        outcome(
          details: { "variants" => listed.size, "below_minimum" => problems["below_minimum"].size },
          review: review, notes: notes,
          exclusion: all_below ? [ reason("below_minimum_price", "Every variant costs less than #{::Pricing::Rules::MINIMUM_USD} USD at the supplier.") ] : []
        )
      end
    end
  end
end
