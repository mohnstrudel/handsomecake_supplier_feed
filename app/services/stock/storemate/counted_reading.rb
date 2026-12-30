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
    # waits, was left alone or refused.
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
        return if ids.none? && ShopVariant.kept.none?

        found = Counts.new(result.reading, ids: ids).call
        EventLog.info("stock.storemate_counts", status: "counted", reading: result.reading.id, **found.to_h)
        "Own units by StoreMate: #{found.counted} of #{found.kept} variants the app keeps counted, #{found.changed} changed, #{found.in_doubt} in doubt. They are only shown: no stock moves by them."
      rescue StandardError => e
        EventLog.warn("stock.storemate_counts", status: "failed", error: e.class.name)
        "The own units could not be counted (#{e.class.name}). StoreMate's reading is kept."
      end
    end
  end
end
