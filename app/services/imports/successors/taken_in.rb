module Imports
  module Successors
    # A product of the shop that was taken in for its stock alone (hold
    # "stock_only", #51) as the old side of a pair (owner, 2026-12-29, #170;
    # docs/IMPORT.md, "A product taken in for its stock"). Nothing was
    # prepared for it: it has no prepared studio and character, no edition
    # and colour, and no approved photo. What stands in for them, from the
    # database alone, without a model and without a request:
    #
    # * studio and character: those of the listing a person confirmed for it,
    #   as for every product, and those the shop's title names (.names);
    # * scale, edition and colour of a variant: what code alone reads in the
    #   supplier's words of the variant it is paired with (#variants), by the
    #   rules a new listing is read by (VariantReading, VariantProposal). A
    #   letter, a word code does not read and a variant without its pair are
    #   not told: they pair nothing by code and are a person's (#open_to?,
    #   #proposed);
    # * the photos: the shop's own pictures (shop_pictures, #165), by their
    #   fingerprints (Evidence);
    # * and what a person said about the product on "Shop inventory", which
    #   may speak against a join by itself (#against).
    class TakenIn
      # A person's word when they join: this variant of the shop is none of
      # the new listing's and stays with the old one, whose rule goes on (the
      # own units, otherwise 0).
      STAYS = "stays".freeze

      # A prepared variant with what its paired variant of the old listing
      # says. edition is nil where code cannot tell it.
      Read = Data.define(:variant, :scale, :edition, :color) do
        def variant_key = variant.variant_key
        def in_shop? = variant.shop_variant.present?
        def told? = edition.present?
      end

      # [ the studio, the name ] a title of the shop names, each nil where it has none.
      def self.names(title) = [ Shopify::Likeness.title_studio(title), Shopify::Likeness.title_name(title).presence ]

      # The pictures the shop shows of the product, in its order, as the
      # reading of "Shop inventory" stored them; and those of every other product.
      def self.pictures(prepared) = ShopPicture.where(shopify_product_id: prepared.shop_product&.shopify_product_id).order(:position, :id)
      def self.pictures_of_others(prepared) = ShopPicture.where.not(shopify_product_id: prepared.shop_product&.shopify_product_id)

      def initialize(prepared)
        @prepared = prepared
      end

      # The variants that count, as for every product: those the shop has,
      # and those a listing's variant stands behind.
      def variants
        @variants ||= @prepared.variants.select { |variant| variant.shop_variant || (variant.active? && base(variant)) }.map { |variant| read(variant) }
      end

      # The variants a person is asked about when they join: the shop's.
      def in_shop = variants.select(&:in_shop?)

      # Whether the listings may still be of one statue although no variant
      # of theirs pairs by code: something is not told, and the scales do not
      # rule it out. listed: the new listing's prepared variants.
      def open_to?(listed)
        sizes = [ variants, listed ].map { |side| side.map { |variant| Names.slug(variant.scale) } }
        return false if sizes.flatten.all?(&:present?) && !sizes.first.intersect?(sizes.last)

        variants.any? { |variant| !variant.told? || variant.scale.blank? } || listed.any? { |variant| variant.edition.blank? || variant.scale.blank? || Rule.lettered?(variant) }
      end

      # What a person finds chosen beforehand: { prepared variant's ID => the
      # new listing's prepared variant }, from the pairs of the rule, and for
      # the others from the supplier's option values where they leave one
      # possibility (OlderProducts::Pairing). Never by a letter, which means
      # nothing across two listings, and never against a scale both state.
      def proposed(pairs, listed, listing)
        found = pairs.to_h { |pair| [ pair.old.id, pair.new ] }
        left = in_shop.reject { |read| found.key?(read.variant.id) || base(read.variant).nil? }
        free = listed.reject { |variant| found.value?(variant) }
        return found if left.empty? || free.empty?

        rows = free.to_h { |variant| [ variant.variant_key, variant ] }
        words = left.to_h { |read| [ read.variant.id, base(read.variant).product_variant.options.to_h ] }
        OlderProducts::Pairing.new(words, listing.variants.select { |variant| rows.key?(variant.variant_key) }, scale: listing.scale).pairs.each do |id, key|
          read = left.detect { |one| one.variant.id == id }
          found[id] = rows.fetch(key) unless words.fetch(id).values.any? { |value| letter?(value) } || other_scale?(read, rows.fetch(key))
        end
        found
      end

      # Why a person's word on "Shop inventory" speaks against joining this
      # listing by itself, as codes of Successors::NOT_JOINED: the product's
      # latest word, given while the page showed the listing, names another
      # one or none; the product is left out; or the listing was chosen for
      # another product of the shop. Stored rows only.
      def against(listing)
        word = OlderProductDecision.where(shopify_product_id: shop_id).order(:id).last
        [
          (against_word(word, listing) if word),
          ("chosen_elsewhere" if chosen_elsewhere?(listing))
        ].compact
      end

      private

      def shop_id = @prepared.shop_product&.shopify_product_id

      def base(variant) = variant.sources.detect { |source| source.role == "base" }

      def read(variant)
        source = base(variant)&.product_variant
        assignment = source && assignments(source.product)[source.variant_key]
        edition = assignment.edition if assignment && assignment.unresolved.empty? && !VariantReading.letter?(assignment.edition) &&
                                        !Rule.letter_given?(assignment.edition, assignment.edition_origin)
        Read.new(variant: variant, scale: source && VariantReading.scale_of(source, source.product, (values if values.read?)), edition: edition, color: (assignment.color if edition))
      end

      # { variant_key => VariantProposal::Assignment } of a listing, as code
      # alone reads it: no answer of a model, and nothing anybody holds.
      def assignments(listing)
        (@assignments ||= {})[listing.id] ||=
          VariantProposal.new(values: values, listed: listing.variants.to_a, prepared: [], description: ListingDescription.for(listing), title: listing.original_title).result(nil).assignments
      end

      def values = @values ||= ShopValues.new

      # "A", "A ver.", "Version B".
      def letter?(value) = VariantReading.letter?(value.to_s.gsub(VariantReading::FILLER, " ").squish)

      def other_scale?(read, variant) = [ read.scale, variant.scale ].map { |scale| Names.slug(scale) }.then { |one, other| one.present? && other.present? && one != other }

      def against_word(word, listing)
        return "left_out" if word.left_out?
        return unless [ nil, listing.supplier_id ].include?(word.supplier_id) && word.candidates.any? { |card| card["id"] == listing.external_id }

        { "none" => "said_not_listed", "card" => ("chose_another" unless word.card_external_id == listing.external_id) }[word.kind]
      end

      def chosen_elsewhere?(listing)
        return false if listing.external_id.blank?

        chosen = OlderProductDecision.where(kind: "card", supplier_id: listing.supplier_id, card_external_id: listing.external_id).where.not(shopify_product_id: shop_id)
        return true if chosen.where("NOT EXISTS (SELECT 1 FROM older_product_decisions later WHERE later.shopify_product_id = older_product_decisions.shopify_product_id AND later.id > older_product_decisions.id)").exists?

        StockTakeIn.where(supplier_id: listing.supplier_id, card_external_id: listing.external_id).where.not(shopify_product_id: shop_id).where.not(state: "refused").exists?
      end
    end
  end
end
