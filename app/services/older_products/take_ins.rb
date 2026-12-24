require "digest"

module OlderProducts
  # The shop's older products the supplier still lists, and how far each is
  # on its way to being taken in for its stock (#51; docs/SHOPIFY.md, "Taken
  # in for the stock"). Worked out anew each time from the page's list, the
  # catalogue's cards, the listings and stock_take_ins; it writes nothing and
  # asks nobody.
  #
  #   to_read       the app never read the listing's page: a person asks for it
  #   asked         asked for: the hourly synchronisation reads it
  #   to_confirm    read, and code found the pair of every variant
  #   to_pair       read, and at least one variant has no certain pair
  #   under_way     confirmed: a job links it now
  #   taken_in      linked; its stock is the shop's until a person takes it over
  #   not_possible  not here, with the reason (WHY)
  class TakeIns
    STAGES = %w[to_confirm to_pair to_read asked under_way taken_in not_possible].freeze
    # may_be_new: nothing shows that a listing the app never read is old.
    # gone: the supplier's page is gone. prepared: the import prepares the
    # listing for the shop: it is linked on that product's page.
    # no_variants: the listing's page names no variant.
    WHY = %w[may_be_new gone prepared no_variants].freeze

    # group: a product as the page's list has it (its variants and its verdict). listing: the Product, or nil.
    # prepared: its prepared product, or nil. ask: its StockTakeIn, or nil.
    # pairs: what code found, { shop's ID of a variant => variant_key }.
    Row = Data.define(:group, :listing, :prepared, :ask, :stage, :why, :pairs) do
      def id = group.product_id
      def number = id[/\d+\z/]
      def card = group.verdict.card
      def units = group.items.sum { |item| [ item.available.to_i, 0 ].max }
      def listed = listing ? listing.variants : []

      # Why the last thing asked for did not happen, while that still says something.
      def problem = (ask.problem if ask&.refused? && !%w[asked under_way taken_in not_possible].include?(stage))

      # What a person confirms: the shop's variants and the listing's.
      def shown
        { "shop" => TakeIns.variants(group.items.map { |item| [ item.shopify_variant_id, item.sku, TakeIns.options(item.options) ] }), "listing" => (TakeIns.listed(listing) if listing) }
      end

      # What the page showed of the row: a save that finds another leaves it alone.
      def signature
        Digest::SHA256.hexdigest([ group.verdict.signature, stage, listing&.id, shown, pairs.sort ].to_json)[0, 24]
      end
    end

    # The shop's variants in a form two readings can be compared in.
    def self.variants(rows) = rows.map { |id, sku, options| [ id, sku.presence, options.to_a.map { |name, value| [ name.to_s, value.to_s ] }.sort ] }.sort_by(&:first)
    # What the listing says of its variants, in such a form: a pair rests on their names, options and scales.
    def self.listed(listing)
      variants = listing.variants.map { |variant| [ variant.variant_key, variant.name.to_s, variant.options.to_h.map { |name, value| [ name.to_s, value.to_s ] }.sort, variant.scale.to_s ] }
      { "scale" => listing.scale.to_s, "variants" => variants.sort_by(&:first) }
    end
    # A stored reading's options, as a hash.
    def self.options(list) = Array(list).to_h { |option| option.values_at("name", "value") }

    # groups: the products classed "still listed", each with its verdict (#still_listed of the page's list).
    def initialize(groups, supplier:, now: Time.current)
      @groups = groups
      @supplier = supplier
      @now = now
    end

    # Those that sell now first, then by title.
    def rows = @rows ||= @groups.map { |group| row(group) }.sort_by { |row| [ row.units.positive? ? 0 : 1, row.group.title.downcase, row.id ] }
    def counts = @counts ||= STAGES.index_with { |stage| rows.count { |row| row.stage == stage } }
    def at(stage) = rows.select { |row| row.stage == stage }
    def [](id) = (@by_id ||= rows.index_by(&:id))[id]

    private

    def row(group)
      card = group.verdict.card
      listing = listings[card.external_id]
      prepared = listing && prepared_products[listing.id]
      ask = asks[group.product_id]
      # A row about another listing than the one it is now says nothing.
      ask = nil if ask && ask.card_external_id != card.external_id
      pairs = listing&.published? ? pairs(group, listing) : {}
      stage, why = stage(group, card, listing, prepared, ask, pairs)
      Row.new(group: group, listing: listing, prepared: prepared, ask: ask, stage: stage, why: why, pairs: pairs)
    end

    def stage(group, card, listing, prepared, ask, pairs)
      return [ "taken_in", nil ] if group.taken_in?
      return [ "not_possible", "gone" ] if card.gone? || listing&.delisted?
      return [ "not_possible", "prepared" ] if prepared && !prepared.stock_only?
      return [ "under_way", nil ] if ask&.pending?(@now)
      unless listing&.published?
        return [ "not_possible", "may_be_new" ] unless listing ? listing.old_at_first_sight? : Synchronization::StockListings.old_since(@supplier, card, now: @now)

        return [ ask&.asked? ? "asked" : "to_read", nil ]
      end
      return [ "not_possible", "no_variants" ] if listing.variants.empty?

      [ pairs.size == group.items.size ? "to_confirm" : "to_pair", nil ]
    end

    def pairs(group, listing)
      Pairing.new(group.items.to_h { |item| [ item.shopify_variant_id, self.class.options(item.options) ] }, listing.variants.to_a, scale: listing.scale).pairs
    end

    def listings
      @listings ||= Product.where(supplier_id: @supplier&.id, external_id: @groups.map { |group| group.verdict.card.external_id }).includes(:variants).index_by(&:external_id)
    end

    def prepared_products
      @prepared_products ||= PreparedProductSource.where(product_id: listings.values.map(&:id)).includes(:prepared_product).order(prepared_product_id: :desc).to_h { |source| [ source.product_id, source.prepared_product ] }
    end

    def asks = @asks ||= StockTakeIn.where(shopify_product_id: @groups.map(&:product_id)).index_by(&:shopify_product_id)
  end
end
