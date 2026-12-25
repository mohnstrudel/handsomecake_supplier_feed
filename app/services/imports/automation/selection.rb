module Imports
  module Automation
    # Which listings a scheduled run takes, and in which order (docs/IMPORT.md,
    # "The scheduled run"). It reads the database and changes nothing.
    #
    # * New: a listing that is extracted (published), not delisted, not taken
    #   into the import yet, and that the feed first saw (first_seen_at) on or
    #   after the start date, a day in BUSINESS_TIME_ZONE. A listing that is
    #   old at first sight (Product::OLD_AT_FIRST_SIGHT) is not new: a
    #   person prepares it from its page. Without a start
    #   date no new listing is taken. Newest first: the latest catalog scan
    #   first, and within it the supplier's own order, as the synchronisation
    #   reads details.
    # * Again: a prepared product a run would do something for now, as the
    #   pipeline says (Imports::Pipeline#due_step): a step that was
    #   interrupted, whose input changed, that failed with attempts left, or
    #   that waits for something that may have come. The least recently
    #   worked on first, so that none waits behind another for ever.
    # * A product a person queued a preparation for is left to that run.
    # * At most `limit` products in all. While both kinds wait, each gets at
    #   least half; what one does not use, the other takes. The rest waits
    #   for the next run.
    #
    # A hold, an exclusion and an open review case are not looked at here:
    # the pipeline obeys them, whoever starts it.
    class Selection
      # listings: new listings to take in, prepared: prepared products to
      # take up again, in the order to work on them. The waiting counts are
      # what did not fit; left_to_person: due products a person queued a run
      # for. since: the start date in force.
      Batch = Data.define(:listings, :prepared, :listings_waiting, :prepared_waiting, :left_to_person, :since)

      # When a product's steps were last worked on. Never: first.
      TOUCHED = "(SELECT MAX(import_steps.updated_at) FROM import_steps WHERE import_steps.prepared_product_id = prepared_products.id)".freeze
      # What the steps read to say what they would read (Steps::*#input),
      # loaded for a slice of products at once (.in_slices).
      PRELOAD = [
        :steps, :franchise, :other_statues, :images, :shop_product, :version_lines, { variants: [ :shop_variant, { sources: :product_variant } ] },
        { supplier_product: %i[supplier variants images] }
      ].freeze
      # How many products are in memory at once, whatever their number.
      SLICE = 50

      # Loads the prepared products with these IDs a slice at a time, each
      # with what the pipeline's question reads (PRELOAD; also: what the
      # caller reads beside it), and yields each slice in the order of the
      # IDs. Returns what the blocks gave, one after another: hand back IDs
      # and answers, not the products, so that a slice can go before the
      # next is loaded. A product that is gone by then is left out.
      def self.in_slices(ids, *also)
        ids.each_slice(SLICE).flat_map do |slice|
          loaded = PreparedProduct.where(id: slice).includes(*PRELOAD, *also).index_by(&:id)
          yield slice.filter_map { |id| loaded[id] }
        end
      end

      def initialize(since: FeedSettings.import_automation_since, limit: FeedSettings.import_automation_limit, ai_blocker: nil, now: Time.current)
        @since = since
        @limit = limit
        @ai_blocker = ai_blocker
        @now = now
      end

      def call
        news = new_listings
        due, queued = due_products.partition { |_id, pending| !pending }
        total = news ? news.count : 0
        take_new, take_due = split(total, due.size)
        listings = take_new.positive? ? news.limit(take_new).to_a : []
        # Loaded now, without what the walk read: the run reads each again before it works on it.
        taken = due.first(take_due).map(&:first)
        prepared = PreparedProduct.where(id: taken).in_order_of(:id, taken).to_a

        Batch.new(
          listings: listings, prepared: prepared, listings_waiting: total - listings.size, prepared_waiting: due.size - take_due,
          left_to_person: queued.size, since: @since
        )
      end

      # The new listings, newest first; nil without a start date.
      def new_listings
        return nil unless @since

        Product.published.not_delisted.new_at_first_sight.includes(:supplier, :variants, :images)
               .where(first_seen_at: @since.in_time_zone(FeedSettings.business_time_zone)..)
               .where.not(id: PreparedProductSource.select(:product_id))
               .order(first_seen_at: :desc, discovery_position: :asc, id: :asc)
      end

      # The prepared products a run would do something for, least recently
      # worked on first. Every prepared product a person did not hold is
      # looked at: what is due follows from the fingerprints of its steps,
      # which no column says. [[ID, whether a person queued a run for it]].
      def due_products
        ids = PreparedProduct.where(hold: nil).where(id: PreparedProductSource.where(role: "primary").select(:prepared_product_id))
                             .order(Arel.sql("#{TOUCHED} ASC NULLS FIRST"), :id).pluck(:id)
        self.class.in_slices(ids) do |products|
          products.select { |prepared| Pipeline.new(prepared, ai_blocker: @ai_blocker, now: @now).due_step }
                  .map { |prepared| [ prepared.id, prepared.run_pending?(@now) ] }
        end
      end

      private

      # [ new listings to take, due products to take ]
      def split(new_count, due_count)
        reserved = [ due_count, @limit / 2 ].min
        take_new = [ new_count, @limit - reserved ].min
        [ take_new, [ due_count, @limit - take_new ].min ]
      end
    end
  end
end
