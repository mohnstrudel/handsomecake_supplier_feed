module Imports
  module Steps
    # The variants the shop will offer: one per variant of the supplier's
    # listing, with its scale, its measurements and the price its
    # calculation starts from. Edition and colour are the step
    # variant_values' (ProposeVariantValues), which may ask a model: a
    # price needs none, and a change of the supplier's price must not touch
    # what was proposed there.
    #
    # The basis is the supplier's full price in USD. Where a person attached
    # an addon the supplier sells separately, its full price is added. An
    # option the supplier offers within the listing is not added: the
    # supplier's price for that combination already contains it.
    class ReadVariants < Base
      step "variants"
      requires "eligibility"

      # The prepared fields this step writes.
      WRITES = %w[scale dimensions].freeze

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
          "locked" => prepared.variants.filter_map { |variant|
            locked = (variant.locked_fields & WRITES).sort
            [ variant.variant_key, locked ] if locked.any?
          }
        }.merge(shop_scales)
      end

      def call
        listed = product.variants.to_a
        problems = Hash.new { |hash, code| hash[code] = [] }

        PreparedVariant.transaction do
          kept = listed.each_with_index.map { |supplier_variant, position| sync(supplier_variant, position, problems) }
          (prepared.variants.to_a - kept).each { |variant| variant.update!(status: "withdrawn", status_reasons: [ "not_listed" ]) unless variant.withdrawn? }
        end

        report(listed, problems)
      end

      private

      def sync(supplier_variant, position, problems)
        variant = prepared.variants.detect { |row| row.variant_key == supplier_variant.variant_key } || prepared.variants.build(variant_key: supplier_variant.variant_key)

        variant.position = position
        variant.prepare("supplier", scale: scale(supplier_variant))
        variant.prepare("supplier", dimensions: supplier_variant.dimensions.presence || product.dimensions.presence)
        # A new row is called as the supplier calls it until variant_values
        # names it by what distinguishes it.
        variant.prepare("supplier", name: supplier_variant.name.presence || supplier_variant.variant_key) if variant.new_record?

        basis, problem = basis(variant, supplier_variant)
        below = basis && basis < ::Pricing::Rules::MINIMUM_USD
        variant.assign_attributes(supplier_price_usd: basis, status: below ? "excluded" : "active", status_reasons: below ? [ "below_minimum_price" ] : [])
        variant.save!
        variant.sources.find_or_create_by!(product_variant: supplier_variant) { |source| source.role = "base" }

        label = variant.name
        problems[problem] << label if problem
        problems["below_minimum"] << label if below
        variant
      end

      # The variant's own scale, else the one scale its option values state
      # (Imports::VariantReading.scale), else the listing's if it states
      # exactly one. Several say nothing about which of them a variant has.
      # A scale nobody states is not worked out from the height (owner,
      # 2026-12-09), and a scale that is not 1:N is taken only where a value
      # is exactly the name of the shop's entry (owner, 2026-12-14).
      def scale(supplier_variant)
        own = supplier_variant.scale.presence
        return own if own

        stated = VariantProposal.options_of(supplier_variant).filter_map { |_name, text| VariantReading.scale(text, scale_values).first }.uniq
        return stated.first if stated.one?
        return nil if stated.any?

        listed = Normalization::Scale.parse_all(product.scale)
        listed.first if listed.one?
      end

      # The shop's scales, read only where an option value is not nothing
      # but a scale of the form 1:N: such a value may be the name of a scale
      # of the shop that is not (POP, S plus).
      def scale_values
        return @scale_values if defined?(@scale_values)

        @scale_values = (values if values.read? && option_text?)
      end

      def shop_scales = option_text? ? { "shop_scales" => (values.names("scale") if values.read?) } : {}

      def option_text?
        @option_text = product.variants.any? { |variant| VariantProposal.options_of(variant).any? { |_name, text| VariantReading.scale(text).last.present? } } if @option_text.nil?
        @option_text
      end

      def values = @values ||= ShopValues.new

      # [ full price in USD, why there is none ]
      def basis(variant, supplier_variant)
        parts = [ supplier_variant, *addons(variant) ]
        return [ nil, "full_price_unknown" ] if parts.any? { |part| part.full_price.nil? }
        return [ nil, "currency_not_usd" ] unless parts.all? { |part| part.currency == ::Pricing::Rules::BASIS_CURRENCY }

        [ parts.sum(BigDecimal("0"), &:full_price), nil ]
      end

      def addons(variant)
        # In the order they were attached: part of the input, whatever index the rows are read by.
        variant.new_record? ? [] : variant.sources.select { |source| source.role == "addon" }.sort_by { |source| source.id.to_i }.map(&:product_variant)
      end

      def report(listed, problems)
        review = []
        review << reason("no_variants", "The listing has no variant with a price.") if listed.empty?
        review << reason("full_price_unknown", problems["full_price_unknown"].join("; ")) if problems["full_price_unknown"].any?
        review << reason("currency_not_usd", problems["currency_not_usd"].join("; ")) if problems["currency_not_usd"].any?

        all_below = listed.any? && problems["below_minimum"].size == listed.size
        notes = []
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
