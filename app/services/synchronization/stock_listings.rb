module Synchronization
  # Reads the pages of older listings a person asked for on the page "Take in
  # for the stock" (#51; docs/SHOPIFY.md, "Taken in for the stock"): the
  # catalogue walk kept their cards, and a card is no product. A portion an
  # hour, those of products with units on offer first.
  #
  # Who reads: the hourly suppliers:sync entry and nothing else, after its
  # own run and after the slice of the catalogue walk (.after_sync), for at
  # most PORTION and never past minute LAST_MINUTE, so that the lock is free
  # when the entries of :30 and of the next hour start. The reading is the
  # synchronisation's own (Synchronization::Runner, mode refresh): its lock
  # per supplier, its throttle, the robots policy, one sync_runs row. After a
  # refusal, of this hour's synchronisation, of the walk or of a portion,
  # nothing is read until a synchronisation went through
  # (Shopify::ListingReading.held_back); nothing is read past a refusal.
  #
  # A listing becomes a product here, right before its page is read, as the
  # catalogue scan would make it from its card, but for two things: it was
  # last seen when its card was, and only a listing whose picture shows that
  # it is old is taken (Product::OLD_AFTER). So its date is that of its first
  # picture (#114), and no list, feed or answer shows it as new. Where
  # nothing shows its age the row is refused ("may_be_new"): a date is never
  # guessed.
  #
  # How long it takes, by the defaults: 10 seconds between two requests, one
  # request for the page and two for each variant's price: about half a
  # minute for a listing with one variant and 50 seconds for one with two,
  # and about 10 for the checks of its pictures: 10 to 15 listings an hour.
  class StockListings
    PORTION = 10.minutes
    LAST_MINUTE = 25
    # The most a portion sets out to read: with one variant each, PORTION is full.
    MOST = 20
    # The requests of a listing that are kept apart by the supplier's
    # interval: its page and two prices for one variant; for two variants, four.
    REQUESTS_EACH = [ 3, 5 ].freeze
    # The checks of its pictures, half a second apart: of 20.
    PICTURES = 10

    # outcome: read; nothing_asked, too_late, held_back (not asked: a
    # refusal), nothing_to_read; or the status of a run that read none.
    Result = Data.define(:outcome, :run, :read, :failed, :refused, :left) do
      def initialize(outcome:, run: nil, read: 0, failed: 0, refused: 0, left: 0) = super
    end

    # run: the supplier's own run of this hour. walk: the slice of the
    # catalogue walk after it (CatalogueWalk::Result), or nil.
    def self.after_sync(supplier, run, walk: nil, clock: -> { Time.current })
      return nil unless StockTakeIn.queue.exists?(supplier_id: supplier.id)
      return Result.new(outcome: :held_back, left: left(supplier)) if !CatalogueWalk::AFTER.include?(run.status) || run.refusal || %i[blocked rate_limited].include?(walk&.outcome)

      new(supplier, clock: clock).call
    end

    # How many listings still wait for their page.
    def self.left(supplier) = StockTakeIn.where(state: "asked", supplier_id: supplier.id).count

    # How many hours this many listings take, with one variant each and with two: [ 1, 2 ].
    def self.hours(count, supplier) = REQUESTS_EACH.map { |requests| (count * ((requests * supplier.min_request_interval) + PICTURES) / PORTION.to_f).ceil }

    # The time of the listing's first picture, where it shows that the
    # listing is old, or nil. card: a card of the catalogue.
    def self.old_since(supplier, card, now: Time.current)
      time = FirstPicture.read(supplier, external_id: card.external_id, urls: [ card.thumbnail_url ], now: now)
      time if time && time < now - Product::OLD_AFTER
    end

    def initialize(supplier, clock: -> { Time.current })
      @supplier = supplier
      @clock = clock
    end

    def call
      now = @clock.call
      seconds = [ now + PORTION, now.beginning_of_hour + LAST_MINUTE.minutes ].min - now
      return result(:too_late) if seconds < least
      return result(:held_back) if Shopify::ListingReading.held_back(@supplier)

      @refused = 0
      rows = listings
      return result(:nothing_to_read) if rows.empty?

      begun = Time.current
      run = Runner.new(@supplier, mode: "refresh", trigger: "stock_take_in", options: { product_ids: rows.keys, unread: true, detail_limit: rows.size, max_runtime: seconds.floor }).call
      read, failed = note(rows, begun)
      EventLog.info("stock.listings_read", supplier: @supplier.slug, run: run.id, read: read, failed: failed, left: self.class.left(@supplier))
      result(read.positive? ? :read : run.status.to_sym, run: run, read: read, failed: failed)
    end

    private

    # What one listing takes. With less left nothing is begun: the run would
    # read past its last minute, and takes a limit of 0 for none.
    def least = (REQUESTS_EACH.first * @supplier.min_request_interval) + PICTURES

    def result(outcome, **counts) = Result.new(outcome: outcome, refused: @refused.to_i, left: self.class.left(@supplier), **counts)

    # { the listing's ID => its row }, the listings made from their cards where the app has none.
    def listings
      StockTakeIn.queue.where(supplier_id: @supplier.id).limit(MOST).each_with_object({}) do |row, found|
        listing = @supplier.products.find_by(external_id: row.card_external_id)
        next finish(row, "read") if listing&.published? && !listing.delisted?
        next finish(row, "refused", problem: "listing_gone") if listing&.delisted?

        listing = make(row, listing) or next finish(row, "refused", problem: "may_be_new")
        found[listing.id] = row
      end
    end

    # The listing of a card, or nil where nothing shows that it is old.
    def make(row, listing)
      return (listing if listing.old_at_first_sight?) if listing

      card = CatalogCard.find_by(supplier_id: @supplier.id, external_id: row.card_external_id) or return
      now = @clock.call
      time = self.class.old_since(@supplier, card, now: now) or return
      url = @supplier.adapter_instance.canonical_product_url(card.url) or return
      made, = ProductIdentity.new(@supplier).find_or_create(
        external_id: card.external_id, url: url,
        attributes: { original_title: card.title, thumbnail_url: card.thumbnail_url, first_seen_at: now, last_seen_at: card.last_seen_at,
                      first_picture_at: time, extraction_status: "pending", raw_data: {} }
      )
      # The address may be one the app knew without its ID.
      made if made.published? || made.old_at_first_sight?
    end

    # What became of each: read; or tried and failed, and given up after
    # StockTakeIn::FAILURES. One that was not reached stays in the queue.
    def note(rows, begun)
      read = failed = 0
      Product.where(id: rows.keys).each do |listing|
        row = rows.fetch(listing.id)
        if listing.published?
          read += 1
          finish(row, "read")
        elsif listing.last_attempted_at && listing.last_attempted_at >= begun && listing.consecutive_failures.positive?
          failed += 1
          row.update!(failures: row.failures + 1)
          finish(row, "refused", problem: listing.delisted? ? "listing_gone" : "not_read") if listing.delisted? || row.failures >= StockTakeIn::FAILURES
        end
      end
      [ read, failed ]
    end

    def finish(row, state, problem: nil)
      @refused += 1 if problem && problem != "not_read"
      row.finish!(state, problem: problem)
      nil
    end
  end
end
