module OlderProducts
  # Which variant of the supplier's listing each variant of a shop's product
  # is, by their option values alone (#51; docs/SHOPIFY.md, "Taken in for the
  # stock"). Only what is the one possibility is a pair; everything else is
  # a person's: a wrong pair later writes a wrong stock.
  #
  # A shop's variant can be a listing's where nothing it says of itself is
  # against it:
  #   * every scale it states is one the listing's variant (or, where that
  #     states none, the listing) has. A scale nobody states at the supplier
  #     is not taken for the same, and where the listing states several and
  #     its variant none, which one it has is not known;
  #   * every other option value is, by its letters, a value of the listing's
  #     variant. A letter ("A") is no "Regular", and nothing is translated.
  # A pair is where one shop's variant can be one listing's variant only, and
  # that one no other shop's variant.
  #
  # A product with one variant and a listing with one variant have nothing
  # to tell apart: they are a pair where the shop's says nothing of itself
  # but "Regular" and a scale the supplier does not contradict.
  #
  # The supplier states no SKU, so none is compared. No model, no score.
  class Pairing
    # shop: { the shop's ID of a variant => { option name => value } }.
    # listing: ProductVariants of one listing; scale: that listing's own scales.
    def initialize(shop, listing, scale: nil)
      @shop = shop
      @listing = listing
      @listed_scales = Normalization::Scale.parse_all(scale)
    end

    # { the shop's ID of a variant => the variant_key of the listing's }, of the certain ones.
    def pairs
      @pairs ||= begin
        one = sole
        one || possible.filter_map do |id, keys|
          [ id, keys.first ] if keys.one? && possible.count { |_, others| others.include?(keys.first) } == 1
        end.to_h
      end
    end

    # Whether every variant of the shop has its pair.
    def complete? = @shop.any? && pairs.size == @shop.size

    private

    # What a variant says of itself: its scales, and its other values by their letters.
    Said = Data.define(:scales, :values)

    def possible
      @possible ||= @shop.keys.to_h do |id|
        [ id, @listing.select { |variant| describes?(of_shop(id), of_listing(variant)) }.map(&:variant_key) ]
      end
    end

    def describes?(shop, listed)
      (shop.scales + shop.values).any? && (shop.scales - listed.scales).empty? && (shop.values - listed.values).empty?
    end

    def sole
      return unless @shop.one? && @listing.one?

      id, variant = @shop.keys.first, @listing.first
      shop, listed = of_shop(id), of_listing(variant)
      return unless describes?(shop, listed) || plain?(shop, listed)

      { id => variant.variant_key }
    end

    # Neither names a version but "Regular", and the scales do not disagree.
    def plain?(shop, listed)
      (shop.values + listed.values - [ REGULAR ]).empty? && (shop.scales.empty? || listed.scales.empty? || (shop.scales - listed.scales).empty?)
    end

    def of_shop(id)
      options = @shop.fetch(id).reject { |name, value| name == Shopify::ProductState::DEFAULT_OPTION && value == Shopify::ProductState::DEFAULT_VALUE }
      said(options.values)
    end

    def of_listing(variant)
      own = said(variant.options.to_h.values)
      stated = (own.scales + Normalization::Scale.parse_all(variant.scale)).uniq
      return Said.new(scales: stated, values: own.values) if stated.any? || @listed_scales.empty?
      return Said.new(scales: @listed_scales, values: own.values) if @listed_scales.one?

      Said.new(scales: [], values: own.values + [ SEVERAL_SCALES ])
    end

    # A value that states several scales is kept whole: it is no scale.
    def said(values)
      read = values.map { |value| Imports::VariantReading.scale(value) }
      Said.new(scales: read.filter_map(&:first).uniq, values: read.filter_map { |_, rest| Imports::Names.title_key(rest) if rest.present? }.uniq)
    end

    # Stands for "one of several scales, and nobody says which": it matches nothing.
    SEVERAL_SCALES = "several scales".freeze
    REGULAR = Imports::Names.title_key("Regular").freeze
    private_constant :Said, :REGULAR, :SEVERAL_SCALES
  end
end
