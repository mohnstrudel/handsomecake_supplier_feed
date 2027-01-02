module Stock
  module Storemate
    # What bin/rails storemate:read and the button "Read StoreMate again" do
    # (#21; docs/SHOPIFY.md, "What StoreMate says, variant by variant"): read
    # the shop's numbers of the variants the import keeps, by queries
    # (Stock::Reconciliation), then StoreMate (Reading), then count the own
    # units (Counts). All under the lock of the readings.
    #
    # Where the shop could not be read, StoreMate's answer is kept all the same
    # and no count changes. Only the kept reading is counted: not one that
    # waits, was left alone or refused. One a person takes is counted then (#use).
    class CountedReading
      # reading: Reading::Result. counts: a sentence about them, or nil.
      Result = Data.define(:reading, :counts)

      def initialize(reading: Reading.new, shop: nil)
        @reading = reading
        @shop = shop
      end

      def call
        counts = nil
        result = @reading.call do |read|
          ids = numbers_of_the_shop
          read.call.tap { |found| counts = counted(found, ids) }
        end
        Result.new(reading: result, counts: counts)
      end

      # A person's word that the reading that waits counts (Reading#use), and
      # the count by it at once. The shop is not asked: a variant is counted
      # where the shop stated its number at or after the time until which
      # StoreMate knew the sales, as it did right before that reading. The
      # others wait for the next reading. nil where nothing was changed.
      def use(id, by:)
        ReadingLock.hold do |acquired|
          reading = @reading.use(id, by: by) if acquired
          next unless reading

          ids = reading.as_of ? ShopVariant.kept.where(shop_read_at: reading.as_of..).ids : []
          Result.new(reading: reading, counts: count(reading, ids))
        end
      end

      private

      # The variants whose number the shop has just stated, or nil where it could not be read.
      def numbers_of_the_shop
        kept = ShopVariant.kept
        return [] if kept.none?

        found = Stock::Reconciliation.new(client: @shop || Shopify::Client.new).call(kept)
        kept.ids - (found.unknown + found.not_stocked).map(&:id)
      # Whatever went wrong there, StoreMate is read. Its class alone: a message may hold a value.
      rescue StandardError => e
        EventLog.warn("stock.storemate_counts", status: "shop_not_read", error: e.class.name)
        nil
      end

      def counted(result, ids)
        return unless result.reading&.kept? && %w[stored unchanged].include?(result.status)
        return "The shop's numbers could not be read, so no count of your own units changed." if ids.nil?

        count(result.reading, ids)
      end

      def count(reading, ids)
        return if ShopVariant.kept.none?

        found = Counts.new(reading, ids: ids).call
        EventLog.info("stock.storemate_counts", status: "counted", reading: reading.id, **found.to_h)
        "Own units by StoreMate: #{found.counted} of #{found.kept} variants the app keeps counted, #{found.changed} changed, #{found.in_doubt} in doubt. They are only shown: no stock moves by them."
      rescue StandardError => e
        EventLog.warn("stock.storemate_counts", status: "failed", error: e.class.name)
        "The own units could not be counted (#{e.class.name}). StoreMate's reading is kept."
      end
    end
  end
end
