module Synchronization
  # The hour's portion of the pictures the cards of the supplier's catalogue
  # show, for their fingerprints (#165; owner, 2026-12-28: the photos of the
  # products that are not clear are compared; docs/SHOPIFY.md, "The pictures
  # of the comparison"). Each stored address (catalog_cards.thumbnail_url,
  # or the listing's where it has no card) is asked for once, as it is, and
  # only the fingerprint is kept (CardPicture). No page of the supplier is
  # read for it, and nothing is written but that table.
  #
  # Who reads: the hourly suppliers:sync entry and nothing else, as the last
  # thing it does: after its own run, the slice of the catalogue walk and the
  # listings for the stock, which so never wait for a picture. For at most
  # PORTION and never past minute LAST_MINUTE, under the supplier's lock,
  # through Http::Client.for_supplier: one request at a time, the interval
  # of the image host, the allow-list, the robots policy.
  #
  # A refusal ends the portion at once (AGENTS.md, rule 7). It is recorded
  # as a run of the synchronisation that was refused, so that it is reported
  # like every other and nothing of the supplier is asked for until a
  # synchronisation went through (Shopify::ListingReading.held_back), as for
  # the listings for the stock. And no picture is asked for within
  # REFUSED_FOR of it: a host that goes on refusing would otherwise give a
  # refused run every hour, and what waits for the supplier's word, the
  # refills of the stock first, would wait for ever. A request is sent once; one that was not
  # answered is sent again a day later (CardPicture).
  #
  # First come the cards beside products that are not clear, those with units
  # on offer before the others, then every other card; after that only new
  # cards and cards that got another picture are left.
  class CardPictures
    PORTION = 5.minutes
    LAST_MINUTE = 25
    # With less left nothing is begun.
    LEAST = 20.seconds
    # The most a portion sets out to read: PORTION at two requests a second.
    MOST = 600
    UNANSWERED_IN_A_ROW = 5
    REFUSED_FOR = 1.day
    # sync_runs.trigger of a refusal: no other run has it.
    TRIGGER = "card_pictures".freeze

    # outcome: read; too_late, held_back (not asked: a refusal), locked,
    # no_library (libvips cannot be used), refused, unanswered.
    Result = Data.define(:outcome, :read, :failed, :left) do
      def initialize(outcome:, read: 0, failed: 0, left: 0) = super
    end

    # run: the supplier's own run of this hour. walk: the slice of the
    # catalogue walk after it (CatalogueWalk::Result), or nil. nil where no
    # picture is due.
    def self.after_sync(supplier, run, walk: nil, clock: -> { Time.current })
      due = CardPicture.due(supplier, now: clock.call)
      return nil if due.empty?
      return Result.new(outcome: :held_back, left: due.size) if !CatalogueWalk::AFTER.include?(run.status) || run.refusal || %i[blocked rate_limited].include?(walk&.outcome)

      new(supplier, due, clock: clock).call
    end

    # Until when no picture is asked for because the image host refused one, or nil.
    def self.refused_until(supplier, now: Time.current)
      supplier.sync_runs.where(trigger: TRIGGER, started_at: (now - REFUSED_FOR + 1.second)..).maximum(:started_at)&.then { |at| at + REFUSED_FOR }
    end

    # Records that the image host refused a picture, whoever asked for it (OlderProducts::AskModel does as well): a refused run of the synchronisation.
    def self.refused!(supplier, error, started:, requests:)
      run = supplier.sync_runs.new(mode: "refresh", trigger: TRIGGER, status: "running", started_at: started, requests_count: requests)
      run.record_error(scope: "picture", message: error.message, type: error.class.name, status: error.status, url: error.url)
      run.finish!(error.is_a?(Http::RateLimitedError) ? "partial" : "blocked")
      EventLog.error("card_pictures.refused", supplier: supplier.slug, run: run.id, error: error.class.name, status: error.status)
    end

    def initialize(supplier, due, clock: -> { Time.current })
      @supplier = supplier
      @due = due
      @clock = clock
      @read = @failed = 0
    end

    def call
      now = @clock.call
      ends = [ now + PORTION, now.beginning_of_hour + LAST_MINUTE.minutes ].min
      return result(:too_late) if ends - now < LEAST
      return result(:held_back) if self.class.refused_until(@supplier, now: now) || Shopify::ListingReading.held_back(@supplier)

      if (problem = Images::Processor.problem)
        EventLog.error("card_pictures.no_library", supplier: @supplier.slug, problem: problem)
        return result(:no_library)
      end
      # Worked out before the lock is taken: it takes seconds.
      wanted = in_order.first(MOST)

      Lock.with_supplier_lock(@supplier) { |held| held ? portion(wanted, ends) : result(:locked) }
    end

    private

    # Where everything fits into the portion the order does not matter, and
    # the comparison is not worked out for it.
    def in_order
      return @due if @due.size <= MOST

      places = Admin::InventoryList.new({}, wait: Admin::InventoryTurn::WAIT_OF_JOB).cards_in_question.each_with_index.to_h
      @due.sort_by.with_index { |(external_id, _), index| [ places.fetch(external_id, places.size), index ] }
    end

    def portion(wanted, ends)
      started = @clock.call
      files = Images::SmallFile.of_supplier(@supplier)
      unanswered = 0
      wanted.each do |external_id, url|
        break if @clock.call >= ends

        unanswered = read(external_id, url, files) == :unanswered ? unanswered + 1 : 0
        return done(:unanswered) if unanswered >= UNANSWERED_IN_A_ROW
      end
      done(:read)
    rescue *Images::SmallFile::REFUSALS => e
      self.class.refused!(@supplier, e, started: started, requests: @read + @failed)
      done(:refused)
    end

    def read(external_id, url, files)
      row = CardPicture.find_or_initialize_by(supplier: @supplier, external_id: external_id, url: url)
      # Written before the request: a file that ends the process is not the first of every portion.
      row.update!(failure: "Interrupted", attempts: row.failure ? row.attempts + 1 : 1, read_at: @clock.call, fingerprint: nil, sha256: nil, byte_size: nil)
      file = files.read(url)
      row.update!(fingerprint: file.fingerprint, sha256: file.sha256, byte_size: file.byte_size, failure: nil)
      @read += 1
      :read
    rescue *Images::SmallFile::REFUSALS => e
      row.update!(failure: e.class.name)
      @failed += 1
      raise
    rescue Http::Error, Images::Error => e
      row.update!(failure: e.class.name)
      @failed += 1
      Images::SmallFile.unanswered?(e) ? :unanswered : :failed
    end

    def done(outcome)
      result(outcome).tap { |found| EventLog.info("card_pictures.portion", supplier: @supplier.slug, outcome: outcome.to_s, read: found.read, failed: found.failed, left: found.left) }
    end

    def result(outcome) = Result.new(outcome: outcome, read: @read, failed: @failed, left: @due.size - @read - @failed)
  end
end
