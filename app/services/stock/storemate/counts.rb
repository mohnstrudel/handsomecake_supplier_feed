module Stock
  module Storemate
    # How many own units each variant the import keeps has according to the
    # kept reading of StoreMate (#21; docs/SHOPIFY.md, "What StoreMate says,
    # variant by variant"). Shown, and nothing else: it writes
    # storemate_counts alone, and no stock rule reads them.
    #
    #   own = free − what the shop sold and StoreMate may not know
    #
    # The second number comes from the log of the shop's numbers
    # (ShopQuantity.sold_since). A unit StoreMate still calls free may be the
    # one the shop has just sold.
    #
    # A variant is counted where StoreMate knew the sales at or after the
    # moment the import began to keep it, and where a number of the shop is
    # known that held then. Otherwise it keeps the count it had, which goes on
    # losing what the shop sells.
    #
    # In doubt (Holdings::DOUBTS) own is the smaller of what counted before
    # and what the reading allows at most, units without a decision about their
    # warehouse taken as free: a doubt raises nothing and hides no fall. Before
    # the first count, "before" is what the import itself counts.
    class Counts
      Result = Data.define(:kept, :counted, :changed, :in_doubt)

      # reading: the kept one; nothing is counted for another. ids: the
      # variants whose number the shop stated right before that reading.
      def initialize(reading, ids:)
        @reading = reading
        @ids = ids
      end

      def call(now: Time.current)
        return Result.new(kept: kept, counted: 0, changed: 0, in_doubt: 0) unless @reading.kept? && as_of

        found = variants.filter_map { |variant| count(variant) }
        same, new = found.partition { |count| same?(count) }
        StoremateCount.transaction do
          StoremateCount.where(id: same.map { |count| last[count[:shop_variant_id]].id }).update_all(as_of: as_of, counted_at: now)
          StoremateCount.insert_all!(new.map { |count| count.merge(as_of: as_of, counted_at: now, created_at: now) }) if new.any?
          StoremateCount.forget_old! if new.any?
          TableStatistics.refresh!(StoremateCount) if new.any?
        end
        Result.new(kept: kept, counted: found.size, changed: new.size, in_doubt: found.count { |count| count[:doubts].any? })
      end

      private

      def kept = ShopVariant.kept.count
      def as_of = @reading.as_of
      def holdings = @holdings ||= Holdings.new(@reading)

      # Those that can be counted, each with sold_since for this reading.
      def variants
        @variants ||= ShopVariant.kept.where(id: @ids).where(managed_since: ..as_of).includes(:shop_product)
                                 .select(ShopVariant.arel_table[Arel.star], ShopQuantity.sold_since_at(as_of).as("sold_since")).reject { |variant| variant.sold_since.nil? }
      end

      # { variant's ID => its count in force, with own_now: what it comes to now }
      def last
        @last ||= ShopVariant.kept.where(id: variants.map(&:id)).joins("CROSS JOIN LATERAL #{StoremateCount::IN_FORCE} counted").select("counted.*, #{StoremateCount::OWN_NOW} AS own_now")
                             .then { |scope| StoremateCount.find_by_sql(scope.to_sql) }.index_by(&:shop_variant_id)
      end

      def count(variant)
        stated = holdings.stated(variant)
        count = { shop_variant_id: variant.id, free: stated.free, units: stated.free, sold_since: variant.sold_since, own: stated.free - variant.sold_since, doubts: stated.doubts.map(&:to_s), before: nil, most: nil }
        return count if stated.doubts.none?

        before = last[variant.id]&.own_now || by_the_ledger(variant)
        most = stated.free + stated.undecided - variant.sold_since
        own = [ before, most ].min
        # With the units taken so, the number stays the smaller of the two whatever the shop sells or takes back later.
        count.merge(before: before, most: most, own: own, units: own + variant.sold_since)
      end

      # The own units the import counts itself (Stock::Policy).
      def by_the_ledger(variant)
        ledger.fetch(variant.id).then { |numbers| numbers[:purchased] - [ numbers[:offered] - variant.shop_available, 0 ].max }
      end

      def ledger = @ledger ||= ShopVariant.ledger(variants.map(&:id))

      # Whether it says what the last row says. before and most are how the
      # row came about, once.
      def same?(count)
        before = last[count[:shop_variant_id]] or return false
        %i[free units sold_since own doubts].all? { |name| before[name] == count[name] }
      end
    end
  end
end
