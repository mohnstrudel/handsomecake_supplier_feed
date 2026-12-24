module OlderProducts
  # Which variant of the supplier's listing each variant of a shop's product
  # is, by their option values alone (#51; docs/SHOPIFY.md, "Taken in for the
  # stock"). Only what is the one possibility is a certain pair; everything
  # else is a person's: a wrong pair later writes a wrong stock.
  #
  # Values are compared as they are written, but for case and spacing: "A+"
  # is no "A", "白" is no "黑", "LED" is no "With LED", and nothing is
  # translated or left out. The one thing read in a value is its scale
  # ("1/6 Scale" and "1:6"). A shop's variant can be a listing's where
  #   * under an option both name alike, both have the same value;
  #   * of the options only one side names so, each side has at most one with
  #     a value beside a scale, and the two values are the same. Two such
  #     options and nobody says which is which: "Red" and "Blue" of a head
  #     and a body;
  #   * every scale the shop's states is the listing's variant's or, where
  #     that states none, the one scale the listing has;
  #   * a scale it does not state is the same for the whole listing.
  # A pair is certain where that holds and nothing else is left open: every
  # other variant, on either side, says something that rules it out. One that
  # says less ("1:6" beside "Deluxe, 1:6") rules out nothing.
  #
  # A product with one variant and a listing with one variant have nothing to
  # tell apart: they are a pair where neither says anything of itself but
  # "Regular" and a scale the other does not contradict.
  #
  # The supplier states no SKU, so none is compared. No model, no score.
  class Pairing
    # What a variant says of itself: { an option's name => Value }, and its
    # scales, nil where the listing has several and the variant names none.
    Said = Data.define(:options, :scales)
    # What an option says: the scale in it, and the rest of its words.
    Value = Data.define(:scale, :text)

    # shop: { the shop's ID of a variant => { option name => value } }.
    # listing: ProductVariants of one listing; scale: that listing's own scales.
    def initialize(shop, listing, scale: nil)
      @shop = shop
      @listing = listing
      @listed_scales = Normalization::Scale.parse_all(scale).uniq
    end

    # { the shop's ID of a variant => the variant_key of the listing's }, of the certain ones.
    def pairs
      @pairs ||= sole || open.filter_map do |id, keys|
        [ id, keys.first ] if keys.one? && open.count { |_, others| others.include?(keys.first) } == 1 && same?(of_shop[id], of_listing[keys.first])
      end.to_h
    end

    # Whether every variant of the shop has its pair.
    def complete? = @shop.any? && pairs.size == @shop.size

    # A name or a value as it is compared: case and spacing are no difference, everything else is.
    def self.key(text) = text.to_s.unicode_normalize(:nfc).downcase.squish

    private

    # { the shop's ID of a variant => the variants of the listing nothing it says rules out }
    def open = @open ||= @shop.keys.to_h { |id| [ id, of_listing.select { |_, listed| open?(of_shop[id], listed) }.keys ] }

    # Whether the shop's may be the listing's as far as both go: one may say less than the other.
    def open?(shop, listed)
      common = shop.options.keys & listed.options.keys
      one, other = [ shop, listed ].map { |said| texts(said.options.except(*common)) }
      common.all? { |name| shop.options[name] == listed.options[name] } && ((one - other).empty? || (other - one).empty?) && (listed.scales.nil? || (shop.scales - listed.scales).empty?)
    end

    def texts(options) = options.values.map(&:text).reject(&:empty?)

    def same?(shop, listed)
      return false if shop.options.empty? || listed.scales.nil?

      common = shop.options.keys & listed.options.keys
      common.all? { |name| shop.options[name] == listed.options[name] } && rest_same?(shop.options.except(*common), listed.options.except(*common)) && scales_same?(shop, listed)
    end

    # The options only one side names so.
    def rest_same?(shop, listed)
      one, other = texts(shop), texts(listed)
      one.size <= 1 && one == other
    end

    def scales_same?(shop, listed) = (shop.scales - listed.scales).empty? && ((listed.scales - shop.scales).empty? || scales.one?)

    # Every scale of the listing.
    def scales = @scales ||= (@listed_scales + of_listing.values.flat_map { |said| said.scales.to_a }).uniq

    def sole
      return unless @shop.one? && @listing.one?

      shop, listed = of_shop.values.first, of_listing.values.first
      { @shop.keys.first => @listing.first.variant_key } if plain?(shop, listed)
    end

    # Neither names a version but "Regular", and the scales do not disagree.
    def plain?(shop, listed)
      return false if listed.scales.nil? || listed.scales.size > 1

      [ shop, listed ].all? { |said| said.options.values.all? { |value| [ "", REGULAR ].include?(value.text) } } && (shop.scales.empty? || listed.scales.empty? || shop.scales == listed.scales)
    end

    def of_shop
      @of_shop ||= @shop.transform_values do |options|
        options = said(options.reject { |name, value| name == Shopify::ProductState::DEFAULT_OPTION && value == Shopify::ProductState::DEFAULT_VALUE })
        Said.new(options: options, scales: options.values.filter_map(&:scale).uniq)
      end
    end

    def of_listing
      @of_listing ||= @listing.to_h do |variant|
        options = said(variant.options.to_h)
        scales = (options.values.filter_map(&:scale) + Normalization::Scale.parse_all(variant.scale)).uniq
        scales = @listed_scales if scales.empty?
        [ variant.variant_key, Said.new(options: options, scales: (scales unless scales == @listed_scales && scales.size > 1)) ]
      end
    end

    # A value that states several scales is kept whole: it is no scale. Two
    # names that are one by #key would lose a value: they stay apart.
    def said(options)
      names = options.keys.map { |name| self.class.key(name) }
      options.each_with_index.to_h do |(name, value), index|
        [ names.count(names[index]) > 1 ? name : names[index], read(value) ]
      end
    end

    # Only a separator that stands alone goes with the scale: "1:6 A-" is no "1:6 A".
    def read(value)
      scales = Normalization::Scale.parse_all(value)
      return Value.new(scale: nil, text: self.class.key(value)) unless scales.one?

      rest = value.to_s.gsub(Normalization::Scale::PATTERN, " ").gsub(/\b(?:scale|size)\b/i, " ").gsub(/\(\s*\)|(?<!\S)[:,|\/–—-]+(?!\S)/, " ")
      Value.new(scale: scales.first, text: self.class.key(rest))
    end

    REGULAR = "regular".freeze
    private_constant :Said, :Value, :REGULAR
  end
end
