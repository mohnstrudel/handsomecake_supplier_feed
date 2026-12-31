module Stock
  module Storemate
    # The own units of every variant the import keeps, as the import counts
    # them and as StoreMate says (StoremateCount), side by side (#21;
    # docs/SHOPIFY.md, "What StoreMate says, variant by variant"): for the page
    # "Purchases" and ops:check. The database works it out, so that a page
    # loads the variants it shows and no purchase of StoreMate's.
    #
    # Both numbers are as they are now, sales since the last count taken off,
    # and never below 0: more than none is not on offer either way.
    class Comparison
      # The lists of the page. One that differs and is in doubt is in both.
      LISTS = { "different" => "differs", "doubt" => "in_doubt", "not_counted" => "NOT is_counted", "same" => "is_counted AND NOT differs AND NOT in_doubt" }.freeze

      # Why a variant has no count of the last reading, the first that applies.
      REASONS = %i[no_reading sales_unknown kept_since no_number not_counted_yet].freeze

      # app, storemate: the own units, nil where one is not known. bought, sold:
      # what app comes from. free, sold_since, doubts, before, most: what the
      # count says (StoremateCount), sold_since as it is now. waits: one of
      # REASONS where the last reading did not count it, counted before or not.
      Row = Data.define(:variant, :app, :storemate, :bought, :sold, :free, :sold_since, :doubts, :before, :most, :as_of, :waits) do
        def counted? = !as_of.nil?
        def differs? = counted? && !app.nil? && app != storemate
      end

      def initialize(reading: StoremateUpload.reading)
        @reading = reading
      end

      # { list => how many variants }, with "all"; counted_at: when a count was last made.
      def numbers
        @numbers ||= table.pick(Arel.sql("COUNT(*)"), *LISTS.values.map { |rule| Arel.sql("COUNT(*) FILTER (WHERE #{rule})") }, Arel.sql("MAX(counted_at)"))
                          .then { |all, *lists, counted_at| { "all" => all, **LISTS.keys.zip(lists).to_h, "counted_at" => counted_at } }
      end

      # A list as a query: the widest apart first, then those in doubt.
      def list(name) = table.where(LISTS.fetch(name)).order(Arel.sql("ABS(COALESCE(storemate_own, 0) - COALESCE(app_own, 0)) DESC, in_doubt DESC, shop_variants.id"))

      # The rows of a page of it.
      def rows(page) = page.includes(shop_product: { prepared_product: :sources }).map { |variant| row(variant) }

      private

      def as_of = @reading&.as_of

      def row(variant)
        Row.new(variant: variant, app: variant.app_own, storemate: variant.storemate_own, bought: variant.bought, sold: variant.sold, free: variant.free, sold_since: variant.sold_since, doubts: variant.doubts.to_a,
                before: variant.before, most: variant.most, as_of: variant.as_of, waits: waits(variant))
      end

      def waits(variant)
        return :no_reading if @reading.nil?
        return :sales_unknown if as_of.nil?
        # Counted by it, or by it again: a count is made after the reading.
        return if variant.counted_at && variant.counted_at >= @reading.last_read_at
        return :kept_since if variant.managed_since > as_of

        variant.held ? :not_counted_yet : :no_number
      end

      # shop_variants with the columns of the comparison. What was bought and
      # offered is added up by the rules of the ledger (ShopVariant.ledger).
      def table
        bought = Purchase.counting.group(:shop_variant_id).select("purchases.shop_variant_id, SUM(purchases.quantity) AS units")
        offered = StockEntry.counting.group(:shop_variant_id).select("stock_entries.shop_variant_id, SUM(stock_entries.change) AS units")
        numbers = ShopVariant.kept.joins("LEFT JOIN (#{bought.to_sql}) bought ON bought.shop_variant_id = shop_variants.id LEFT JOIN (#{offered.to_sql}) offered ON offered.shop_variant_id = shop_variants.id",
                                         "LEFT JOIN LATERAL #{StoremateCount::IN_FORCE} counted ON TRUE").select(<<~SQL.squish, held.as("held"))
          shop_variants.*, COALESCE(bought.units, 0) AS bought, GREATEST(COALESCE(offered.units, 0) - shop_variants.shop_available, 0) AS sold,
          counted.id IS NOT NULL AS is_counted, counted.free, counted.doubts, counted.before, counted.most, counted.as_of, counted.counted_at,
          #{StoremateCount::SOLD_NOW} AS sold_since, CASE WHEN counted.id IS NOT NULL THEN GREATEST(#{StoremateCount::OWN_NOW}, 0) END AS storemate_own
        SQL
        own = ShopVariant.from(numbers, :shop_variants).select("shop_variants.*, CASE WHEN shop_available IS NOT NULL THEN GREATEST(bought - sold, 0) END AS app_own")
        ShopVariant.from(ShopVariant.from(own, :shop_variants).select("shop_variants.*, COALESCE(is_counted AND app_own <> storemate_own, FALSE) AS differs, COALESCE(doubts <> '{}', FALSE) AS in_doubt"), :shop_variants)
      end

      # Whether a number of the shop is known that held when StoreMate last knew the sales.
      def held = as_of ? ShopQuantity.sold_since_at(as_of).not_eq(nil) : Arel::Nodes::False.new
    end
  end
end
