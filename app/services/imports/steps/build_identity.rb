module Imports
  module Steps
    # Who and what the product is in the shop's own terms: character, theme,
    # studio, material, title, the SKUs, and the structured facts taken over
    # from the supplier (measurements, edition size, release date, where the
    # goods are).
    #
    # Names come from the model's analysis where it was sure, and from the
    # supplier's wording otherwise; then a person has to confirm them. A
    # field a person corrected is used as corrected.
    class BuildIdentity < Base
      step "identity"
      requires "variants", "analysis", "franchise", "variant_values"

      LISTING = %w[
        studio character material original_title availability release_date release_date_precision
        dimensions packaging_dimensions edition_size
      ].freeze
      MAX_CHARACTERS = 3

      def input
        {
          "analysis" => prepared.analysis.to_h.slice("characters", "theme"),
          "franchise" => [ prepared.franchise_id, prepared.franchise&.name ],
          "listing" => product.attributes.slice(*LISTING),
          "variants" => prepared.variants.map { |variant|
            [ variant.variant_key, variant.status, variant.scale, variant.edition, variant.color, (variant.sku if variant.locked?("sku")) ]
          },
          "locked" => (prepared.locked_fields & %w[character theme studio material title]).sort.index_with { |field| prepared.public_send(field) },
          # Not a value the step reads, but what it makes of them: a product
          # prepared under an older SKU rule gets its SKUs again.
          "sku_rule" => Sku::VERSION
        }.merge(other_statues).merge(shop_scales)
      end

      def call
        review = []
        notes = []
        character, origin = character(review)
        material = Material.call(product)
        release = ReleaseDate.call(product, today: context.today, current: [ prepared.release_date, prepared.release_date_basis ])

        prepared.prepare(origin, character: character)
        prepared.prepare("model", theme: theme)
        prepared.prepare(
          "supplier",
          studio: product.studio.to_s.squish.presence, dimensions: product.dimensions.presence,
          packed_size: product.packaging_dimensions.presence, edition_size: product.edition_size
        )
        prepared.prepare(material.basis == "supplier" ? "supplier" : "derived", material: material.name)
        prepared.prepare("derived", warehouse_location: WarehouseLocation.call(product), release_date: release.date, release_date_basis: release.basis)

        review << reason("character_missing", "Neither the model nor the listing names a character.") if prepared.character.blank?
        review << reason("studio_missing", "The listing names no studio.") if prepared.studio.blank?
        notes << reason("release_date_assumed", "The supplier names no date; #{prepared.release_date&.iso8601} stands in for it.") if prepared.release_date_basis == "fallback"

        PreparedProduct.transaction do
          # A title a person set is theirs: it is not what another statue's
          # title is compared with.
          skus = SkuAssignment.call(prepared, title: (method(:title) unless prepared.locked?("title")))
          review.concat(skus.review)
          notes.concat(skus.notes)
          prepared.prepare("derived", title: title(theme: (prepared.theme if skus.theme_used), sequel: skus.sequel))
          prepared.save!
        end

        outcome(details: { "title" => prepared.title, "skus" => prepared.variants.filter_map(&:sku) }, review: review, notes: notes)
      end

      private

      # The SKUs and titles of products of the shop a person said are other
      # statues (Imports::SkuAssignment takes them). Named only where there
      # are any, so that the input of every other product stays what it was.
      def other_statues
        others = prepared.other_statues.map { |other| [ other.shopify_product_id, other.skus.sort, other.title.to_s ] }.sort
        others.empty? ? {} : { "other_statues" => others }
      end

      def analysis = prepared.analysis.to_h

      # The shop's scales that are not 1:N, where a variant has such a scale:
      # a SKU writes one only where the shop has it (Imports::Sku). Named
      # only then, so that the input of every other product stays what it was.
      def shop_scales
        return {} unless prepared.variants.any? { |variant| variant.scale.present? && !ShopValues.ratio?(variant.scale) }

        { "shop_scales" => ShopValues.new.names("scale").reject { |name| ShopValues.ratio?(name) } }
      end

      # [ name, where it comes from ]
      def character(review)
        recognised = Array(analysis["characters"]).select { |entry| %w[high medium].include?(entry["confidence"]) }.filter_map { |entry| entry["name"].to_s.squish.presence }
        listed = product.character.to_s.squish.presence
        return [ recognised.join(" & "), "model" ] if recognised.size.between?(1, MAX_CHARACTERS)

        if recognised.empty?
          review << reason("character_unconfirmed", "No character was recognised with confidence; the supplier's wording is used: #{listed}.") if listed
          return [ listed, "supplier" ]
        end

        review << reason("many_characters", "#{recognised.size} characters were recognised: #{recognised.join(', ')}.")
        listed ? [ listed, "supplier" ] : [ recognised.first(MAX_CHARACTERS).join(" & "), "model" ]
      end

      # What the statue shows the character as, unless the model merely
      # repeated a name.
      def theme
        theme = analysis["theme"].to_s.squish.presence or return nil
        slug = Names.slug(theme)
        names = [ prepared.character, prepared.franchise&.name, prepared.franchise&.official_name, product.studio ].map { |name| Names.slug(name) }.reject(&:empty?)
        slug.empty? || names.any? { |name| name.include?(slug) } ? nil : theme
      end

      # What tells this statue apart from another of the character is part
      # of its title as it is of its SKUs: the theme, or failing that a number.
      def title(theme: nil, sequel: nil)
        Title.build(
          franchise: prepared.franchise&.name, character: prepared.character, theme: theme, sequel: sequel,
          scales: prepared.variants.select(&:active?).filter_map(&:scale), material: prepared.material.presence || Material::DEFAULT, studio: prepared.studio
        )
      end
    end
  end
end
