module Synchronization
  # Reads an open walk of the supplier's catalogue on by one slice: catalogue
  # pages from the first to the last, cards only (#114, part 2; owner,
  # 2026-12-23: the older catalogue may be read, and old listings must not
  # appear as new; docs/ARCHITECTURE.md, "The catalogue walk").
  #
  # What it reads and writes:
  #   * catalogue pages through the adapter (Http::Client.for_supplier, with
  #     the interval and the robots policy as they are), along the page's own
  #     next link. Never a product page, never an address built by counting.
  #   * catalog_cards and its own catalog_walks row, and nothing else: no
  #     products row, no sync_runs row, no checkpoint, no not-found count, no
  #     delisted_at, no change.
  #
  # Who reads: the hourly suppliers:sync entry and nothing else, after its own
  # run (.after_sync), under the supplier's lock, for at most SLICE and never
  # past minute LAST_MINUTE of the hour. So the synchronisation always goes
  # first, the walk never holds the lock when the entries of :30 or the next
  # hour start, and no second process asks the supplier.
  #
  # A slice begins by reading the page it read last again and goes on only
  # where that page shows a card the walk has seen; otherwise it reads the
  # page before it, and where that shows none either, it begins at the first
  # page again. That closes the gap listings removed between two slices would
  # open. Within a slice, a page that says the catalogue has fewer listings
  # than the page before it said tells that listings were removed between
  # the two requests: cards may have moved up into the page before, so the
  # walk reads that page again and goes on from it. A card seen twice is
  # harmless.
  #
  # A refusal (401/403/451, a challenge, robots.txt) blocks the walk until a
  # person resumes it (rule 7); a 429 lets it wait for the next business day;
  # any other error ends the slice, and the third in a row blocks the walk.
  # Only a page without a next link completes it, and only where the walk
  # saw about as many cards as the catalogue said it has
  # (CatalogWalk::COMPLETE_FROM_PERCENT).
  class CatalogueWalk
    SLICE = 10.minutes
    LAST_MINUTE = 25
    REFUSALS = [ Http::BlockedError, Http::RobotsDisallowedError ].freeze
    # The runs of the synchronisation a slice may follow.
    AFTER = %w[succeeded partial].freeze
    # A walk reads at most this many times the pages the catalogue's stated
    # number of listings makes, and a few more, per time it began at the
    # first page: a page read again at the start of a slice or after listings
    # were removed is within it, a site whose pages go on without an end is
    # not. Where no page states a number, the second limit holds.
    PAGES_FACTOR = 3
    PAGES_ROOM = 10
    MAX_PAGES_UNTOLD = 5_000

    # outcome: what the slice came to.
    #   read, complete                      it read pages
    #   blocked, rate_limited, error        it ended in one of these
    #   stopped                             a person stopped the walk meanwhile
    #   waiting, too_late, locked           it read nothing: the walk waits
    #     after a rate limit, the minute is past, another run holds the lock
    #   sync_refused, sync_rate_limited, sync_not_ok
    #                                       it read nothing because of the
    #                                       hour's synchronisation
    Result = Data.define(:walk, :outcome, :pages, :cards, :error) do
      def initialize(walk:, outcome:, pages: 0, cards: 0, error: nil) = super
    end

    # The hourly entry calls this after the supplier's own run. nil where no
    # walk is open.
    def self.after_sync(supplier, run, clock: -> { Time.current })
      walk = CatalogWalk.unfinished_for(supplier)
      return nil unless walk&.open?

      if (refusal = run.refusal)
        # What the synchronisation met holds for the walk as well: the
        # supplier refused this application, not one of its tasks.
        type = refusal["type"].presence || Http::BlockedError.name
        if type == Http::RateLimitedError.name
          return Result.new(walk: walk.wait!(type, now: clock.call), outcome: :sync_rate_limited, error: type)
        end

        return Result.new(walk: walk.block!(type, now: clock.call), outcome: :sync_refused, error: type)
      end
      return Result.new(walk: walk, outcome: :sync_not_ok) unless AFTER.include?(run.status)

      new(supplier, walk, clock: clock).call
    end

    def initialize(supplier, walk, clock: -> { Time.current }, adapter: nil)
      @supplier = supplier
      @walk = walk
      @clock = clock
      @adapter = adapter
      @pages = 0
      @cards = 0
      @visited = Set.new
      # What the page read just before, in this slice, said the catalogue
      # has, and the most cards a page of this slice showed.
      @told = nil
      @page_size = 0
      # The address a slice stepped back to, until it is read.
      @stepped_back_to = nil
    end

    def call
      now = @clock.call
      return result(:waiting) if @walk.waiting?(now)

      @deadline = [ now + SLICE, now.beginning_of_hour + LAST_MINUTE.minutes ].min
      return result(:too_late) if now >= @deadline

      Lock.with_supplier_lock(@supplier) do |acquired|
        unless acquired
          EventLog.info("walk.skipped", supplier: @supplier.slug, walk: @walk.id, reason: "locked")
          return result(:locked)
        end

        finish(read_slice)
      end
    end

    private

    def read_slice
      return :stopped unless @walk.reload.open?

      @adapter ||= @supplier.adapter_instance
      page = @walk.last_page_url.present? ? find_place : nil
      return :stopped if page == :stopped

      url = page ? page.next_page_url.presence : @walk.start_url
      return complete(page) if url.nil?

      loop do
        return :read if @clock.call >= @deadline
        return :stopped unless CatalogWalk.where(id: @walk.id, status: "open").exists?
        raise IncompleteScanError, "The catalogue's pagination loops back to a page of this slice" if @visited.include?(url)

        told_before = @told
        page = @adapter.discover_products(url)
        return :stopped unless record(page, url)

        url = step_back(url, told_before) || page.next_page_url.presence
        return complete(page) if url.nil?
      end
    rescue *REFUSALS => e
      @error = e.class.name
      @walk.block!(@error, now: @clock.call)
      :blocked
    rescue Http::RateLimitedError => e
      @error = e.class.name
      @walk.wait!(@error, now: @clock.call)
      :rate_limited
    rescue Http::Error, Suppliers::Error, IncompleteScanError => e
      @error = e.class.name
      :error
    rescue StandardError => e
      # Whatever else goes wrong ends the slice and not the hourly entry: the
      # synchronisation of the next supplier, and its exit status, stay its own.
      @error = e.class.name
      EventLog.error("walk.crashed", supplier: @supplier.slug, walk: @walk.id, error: @error, backtrace: e.backtrace&.first(5))
      :error
    end

    # The page the walk goes on from: the page read last, where it still
    # shows a card the walk has seen; else the page before it, under the same
    # condition; else none, and the walk begins at the first page again.
    # Both are addresses the site gave. A page that lists nothing any more,
    # or is gone, shows no such card.
    def find_place
      [ @walk.last_page_url, @walk.previous_page_url ].compact.each do |address|
        page = read_again(address)
        return (record(page, address) ? page : :stopped) if page && seen?(page)

        count_page
      end

      restart
      nil
    end

    def read_again(address)
      @adapter.discover_products(address)
    rescue Suppliers::EmptyCatalogError, Http::NotFoundError
      nil
    end

    # The walk begins at the first page again: what it kept stays, and
    # nothing of its place does.
    def restart
      @walk.with_lock { @walk.update!(last_page_url: nil, previous_page_url: nil, restarts: @walk.restarts + 1) if @walk.open? }
      @visited.clear
      @told = nil
      @stepped_back_to = nil
      EventLog.warn("walk.restarted", supplier: @supplier.slug, walk: @walk.id)
    end

    # The address to read next where the page just read said the catalogue
    # has fewer listings than the page before it said: listings were removed
    # between the two requests, and as many cards may have moved up across
    # the boundary into the page before, where the walk has been. That page
    # is read again, and the walk goes on from it (so the page just read is
    # read once more as well). Where more were removed than a page shows, or
    # no page before is known, it begins at the first page again. nil where
    # nothing shrank, and after the page that was stepped back to: the walk
    # reads on from there in any case.
    #
    # Listings published meanwhile appear before the first page and move
    # cards down: a card seen twice. So the number can only hide a card that
    # moved up while a listing was published below the walk's place in the
    # same seconds; the second walk is what stands against that.
    def step_back(address, told_before)
      if address == @stepped_back_to
        @stepped_back_to = nil
        return nil
      end
      removed = told_before && @told && (told_before - @told)
      return nil unless removed&.positive?

      before = @walk.previous_page_url
      if before.blank? || removed > @page_size
        restart
        return @walk.start_url
      end

      # The walk's place is the page before from now on, so that a slice that
      # ends here (its time is up, an error) is taken up from that page.
      @walk.with_lock { @walk.update!(last_page_url: before, previous_page_url: nil) if @walk.open? }
      @visited.delete(before)
      @visited.delete(address)
      @stepped_back_to = before
      EventLog.info("walk.stepped_back", supplier: @supplier.slug, walk: @walk.id, removed: removed)
      before
    end

    # A page that was read and proves no place: its cards are not kept.
    def count_page
      @pages += 1
      @walk.with_lock { @walk.update!(pages_read: @walk.pages_read + 1, last_read_at: @clock.call) if @walk.open? }
    end

    def seen?(page)
      ids = with_an_id(page).map(&:external_id)
      ids.any? && CatalogCard.seen_by(@walk).where(supplier_id: @supplier.id, external_id: ids).exists?
    end

    # The cards of a page the walk keeps: every card an ID was read from,
    # whether or not its link is a listing's address.
    def with_an_id(page) = (page.entries + page.unlinked).select { |entry| entry.external_id.present? }.uniq(&:external_id)

    # How many listings the page says the catalogue has, where it says a
    # number the walk can keep.
    def told_by(page)
      total = page.stated&.total
      total if total&.between?(1, CatalogWalk::MAX_STATED_TOTAL)
    end

    # Keeps the page's cards and the walk's place, in one transaction and
    # under the walk's row lock. False where a person stopped the walk
    # meanwhile: nothing is written then.
    def record(page, address)
      @visited << address
      now = @clock.call
      kept = with_an_id(page)
      ids = kept.map(&:external_id)
      told = told_by(page)

      @walk.with_lock do
        return false unless @walk.open?

        within_the_catalogue!(page, told || @walk.stated_total)
        fresh = ids.size - CatalogCard.seen_by(@walk).where(supplier_id: @supplier.id, external_id: ids).count
        Cards.upsert(@supplier, @walk, kept, now: now)
        @walk.update!(
          pages_read: @walk.pages_read + 1, cards_seen: @walk.cards_seen + fresh,
          # Counted each time a page shows one: such a card has no identity
          # to know it again by.
          cards_not_kept: @walk.cards_not_kept + (page.cards - kept.size),
          lowest_id: [ @walk.lowest_id, *ids.grep(/\A\d{1,18}\z/).map(&:to_i) ].compact.min,
          stated_total: told || @walk.stated_total, last_read_at: now, **place(address)
        )
        @pages += 1
        @cards += fresh
        EventLog.info("walk.page", supplier: @supplier.slug, walk: @walk.id, page: page.page_number, cards: kept.size, fresh: fresh)
      end
      @told = told
      @page_size = [ @page_size, page.cards ].max
      true
    end

    # A walk that has read more pages than the catalogue can have is on a
    # site whose pages do not end: it stops reading (the slice ends in an
    # error, and the third blocks the walk).
    def within_the_catalogue!(page, told)
      per_page = [ page.cards, 1 ].max
      pages = told ? (PAGES_FACTOR * ((told + per_page - 1) / per_page)) + PAGES_ROOM : MAX_PAGES_UNTOLD
      return if @walk.pages_read < pages * (@walk.restarts + 1)

      raise IncompleteScanError, "The walk has read #{@walk.pages_read} pages: more than a catalogue of #{told || 'an unstated number of'} listings has"
    end

    # The walk's place after a page at this address: the same after the page
    # read last was read again; one page back, with nothing known before it,
    # after the page before it; otherwise one page on.
    def place(address)
      if address == @walk.last_page_url then {}
      elsif address == @walk.previous_page_url then { last_page_url: address, previous_page_url: nil }
      else { last_page_url: address, previous_page_url: @walk.last_page_url }
      end
    end

    # A page without a next link ends the walk, unless the page itself says
    # that it does not show the catalogue's last listing, or the walk saw far
    # fewer cards than the catalogue said it has: then the page was not the
    # end, the walk is not complete, and it says nothing about what the
    # catalogue lacks.
    def complete(page)
      if page.stated && !page.stated.end?
        raise IncompleteScanError, "A catalogue page without a next link says it shows #{page.stated.last} of #{page.stated.total} listings"
      end

      now = @clock.call
      @walk.with_lock do
        return :stopped unless @walk.open?

        counted = @walk.cards_seen + @walk.cards_not_kept
        if @walk.cards_needed && counted < @walk.cards_needed
          raise IncompleteScanError, "A catalogue page without a next link after #{counted} cards, and the catalogue said it has #{@walk.stated_total} listings"
        end

        @walk.update!(
          status: "complete", completed_at: now, errors_in_a_row: 0,
          known_not_seen: Counts.known_not_seen(@walk), dates_out_of_order: Counts.dates_out_of_order(@walk)
        )
        Cards.complete(@walk)
      end
      :complete
    end

    # What a slice leaves on the walk: it is counted; an error counts, and
    # the third in a row blocks the walk; a slice that read without one
    # starts that count again.
    def finish(outcome)
      now = @clock.call
      # A write that failed leaves on the object what the row does not hold.
      @walk.reload
      unless outcome == :stopped
        @walk.with_lock do
          changes = { slices: @walk.slices + 1 }
          changes.update(errors_in_a_row: @walk.errors_in_a_row + 1, last_error: @error, last_error_at: now) if outcome == :error
          changes[:errors_in_a_row] = 0 if outcome == :read
          @walk.update!(changes)
        end
      end
      if outcome == :error
        EventLog.warn("walk.error", supplier: @supplier.slug, walk: @walk.id, error: @error)
        @walk.block!(@error, now: now) if @walk.errors_in_a_row >= CatalogWalk::MAX_ERRORS_IN_A_ROW
      end
      EventLog.info("walk.slice", supplier: @supplier.slug, walk: @walk.id, outcome: outcome.to_s, pages: @pages, cards: @cards,
                                  pages_read: @walk.pages_read, cards_seen: @walk.cards_seen)
      result(outcome)
    rescue StandardError => e
      # The walk's own row could not be written: the slice is an error the
      # hourly entry prints, and its synchronisations stay what they were.
      @error = e.class.name
      EventLog.error("walk.crashed", supplier: @supplier.slug, walk: @walk.id, error: @error, backtrace: e.backtrace&.first(5))
      result(:error)
    end

    def result(outcome) = Result.new(walk: @walk, outcome: outcome, pages: @pages, cards: @cards, error: @error)
  end
end
