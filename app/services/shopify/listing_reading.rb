module Shopify
  # The supplier's listings a run that would create a product reads again
  # before it decides the starting stock (owner, 2026-12-11; docs/SHOPIFY.md,
  # "The starting stock"). A starting stock, like a refill, rests on a
  # reading that is fresh: one older than STOCK_SUPPLIER_MAX_AGE_HOURS says
  # nothing about what the supplier has now.
  #
  #   reading = Shopify::ListingReading.new(reader: Shopify::Maintenance.method(:read_listings)).call(prepared)
  #   reading.told   # => { listing ID => what became of it, for stock_undecided }
  #
  # It reads the listings that leave a variant's starting stock unknown only
  # because their last reading is too old (Stock::SupplierState#stale), each
  # once, through the reader: the synchronisation, with its lock per
  # supplier, its throttle, the robots policy and NOT_FOUND_THRESHOLD. It
  # reads no other:
  #
  # * none that is closed or gone, sold out or delivers: a reading decides
  #   nothing a rule decided already;
  # * none whose last reading failed or that was never read: the refill
  #   reads neither, a failed reading is not repeated by itself, and a
  #   failure may be a refusal (AGENTS.md, rule 7);
  # * none of a supplier that is not active, or whose latest
  #   synchronisation that reached it was refused: it is not asked again
  #   until one goes through;
  # * none the caller does not let it read now (may_read: the scheduled
  #   run's limit, and its stop after a refusal).
  #
  # No retry and no waiting: a lock another synchronisation holds, a
  # refusal or a failure leave the listing as it was, and the outcome says
  # what happened and what a person can do. The caller reads before it
  # builds its plan and outside a database transaction: the plan reads the
  # database alone and decides on the new reading.
  class ListingReading
    # What a person can do where a run did not read a listing.
    BUTTON = "\"Re-fetch details\" on the listing's page (tab \"Supplier data\")".freeze
    # The step of a push that records the reading (shop_pushes.steps).
    STEP = "listings".freeze
    OPERATION = "supplier: refresh".freeze

    # code: read, not_found, gone, failed, refused, lock_held, stopped,
    #   supplier_inactive, supplier_refused, not_permitted, broke, not_read.
    # sentence: for a person, after the state of the listing. asked: whether
    #   the supplier was asked for the listing (a request was made).
    Outcome = Data.define(:code, :sentence, :asked)

    # listings: the IDs it set out to read; outcomes: { ID => Outcome };
    # runs: the SyncRuns of the reading.
    Result = Data.define(:listings, :outcomes, :runs) do
      def none? = listings.empty?
      def asked = listings.select { |id| outcomes.fetch(id).asked }
      def read = listings.select { |id| outcomes.fetch(id).code == "read" }
      def all_read? = read.size == listings.size
      def told = outcomes.transform_values(&:sentence)
      def tally = outcomes.values.map(&:code).tally

      # What a push records: IDs and codes, never a page.
      def about = { "listings" => listings.map { |id| outcomes.fetch(id).then { |found| { "id" => id, "outcome" => found.code, "asked" => found.asked } } }, "sync_runs" => runs.map(&:id) }
      def errors = listings.reject { |id| outcomes.fetch(id).code == "read" }.map { |id| { "message" => "Listing #{id}: #{outcomes.fetch(id).sentence}" } }
    end

    def initialize(reader:, now: Time.current, may_read: nil)
      @reader = reader
      @now = now
      @may_read = may_read
    end

    def call(prepared)
      ids = Stock::Supply.new(now: @now).for(prepared.active_variants).values.flat_map(&:stale).uniq.sort
      return Result.new(listings: [], outcomes: {}, runs: []) if ids.empty?

      outcomes = {}
      Product.where(id: ids).includes(:supplier).group_by(&:supplier).each do |supplier, products|
        held = held_back(supplier) or next
        products.each { |product| outcomes[product.id] = held }
      end
      wanted = ids - outcomes.keys
      if wanted.any? && (sentence = @may_read&.call(wanted))
        wanted.each { |id| outcomes[id] = Outcome.new(code: "not_permitted", sentence: sentence, asked: false) }
        wanted = []
      end
      runs = wanted.any? ? read(wanted, outcomes) : []
      Result.new(listings: ids, outcomes: ids.index_with { |id| outcomes.fetch(id) { not_read } }, runs: runs)
    end

    # Why no listing of the supplier is read now, as an Outcome; nil when
    # they may be. Callable from outside: the scheduled run's refills ask it
    # too, before they read a listing (Imports::Automation::DryRuns,
    # Imports::Automation::MaintenanceCheck).
    def self.held_back(supplier) = new(reader: nil).held_back(supplier)

    def held_back(supplier)
      return Outcome.new(code: "supplier_inactive", sentence: "It is not read again: its supplier is switched off.", asked: false) unless supplier.active?

      last = supplier.sync_runs.where.not(status: %w[running skipped]).recent.first
      refusal = last&.refusal or return nil
      Outcome.new(
        code: "supplier_refused", asked: false,
        sentence: "It is not read again now: the supplier refused the last synchronisation (#{refused_with(refusal)}, #{last.started_at.utc.iso8601}). " \
                  "No push asks it again until a synchronisation goes through; then #{BUTTON} reads it."
      )
    end

    private

    def read(ids, outcomes)
      started = Time.current
      runs, error = attempt(ids)
      Product.where(id: ids).find_each { |product| outcomes[product.id] = outcome(product, started, runs[product.supplier_id], error) }
      runs.values
    end

    # The reader's SyncRuns by supplier, and what it raised, if it did.
    def attempt(ids)
      [ Array(@reader.call(ids)).grep(SyncRun).index_by(&:supplier_id), nil ]
    rescue StandardError => e
      EventLog.error("shopify.listings_read_failed", listings: ids.size, error: e.class.name)
      [ {}, e ]
    end

    # What became of one listing, from its row and its supplier's SyncRun.
    def outcome(product, started, run, error)
      if product.last_scraped_at && product.last_scraped_at >= started
        Outcome.new(code: "read", sentence: "It was read again just now.", asked: true)
      elsif product.last_attempted_at && product.last_attempted_at >= started
        answered(product, started, run)
      elsif error
        Outcome.new(code: "broke", sentence: "Reading it again broke off (#{error.class.name}). #{BUTTON} reads it again.", asked: false)
      elsif run&.status == "skipped"
        Outcome.new(
          code: "lock_held", asked: false,
          sentence: "It could not be read again just now: another synchronisation of the supplier is running. Read the shop again in a few minutes, or use #{BUTTON}."
        )
      elsif (refusal = run&.refusal)
        refused(refusal, asked: false)
      elsif run
        Outcome.new(code: "stopped", sentence: "It could not be read again just now: the synchronisation stopped before it (#{run.status}). #{BUTTON} reads it again.", asked: false)
      else
        not_read
      end
    end

    # The supplier was asked, and the listing was not read.
    def answered(product, started, run)
      error = product.last_error.to_h
      threshold = FeedSettings.not_found_threshold
      if product.delisted_at && product.delisted_at >= started
        Outcome.new(code: "gone", sentence: "Read again just now, the supplier answered \"not found\" #{product.consecutive_not_found} times in a row: the listing counts as gone.", asked: true)
      elsif error["class"] == Http::NotFoundError.name
        Outcome.new(
          code: "not_found", asked: true,
          sentence: "Read again just now, the supplier answered \"not found\": #{product.consecutive_not_found} of the #{threshold} such answers in a row " \
                    "after which a listing counts as gone. #{BUTTON} reads it again."
        )
      elsif error.present?
        Outcome.new(code: "failed", sentence: "Reading it again just now failed (#{[ error['class'], ("HTTP #{error['status']}" if error['status']) ].compact.join(', ')}). #{BUTTON} reads it again.", asked: true)
      elsif (refusal = run&.refusal)
        refused(refusal, asked: true)
      else
        not_read
      end
    end

    def refused(refusal, asked:)
      Outcome.new(
        code: "refused", asked: asked,
        sentence: "The supplier refused the reading just now (#{refused_with(refusal)}). A refusal is not worked around: no push asks the supplier again " \
                  "until a synchronisation goes through; then #{BUTTON} reads it."
      )
    end

    def refused_with(refusal) = refusal["status"] ? "HTTP #{refusal['status']}" : refusal["type"] || "blocked"
    def not_read = Outcome.new(code: "not_read", sentence: "It was not read again. #{BUTTON} reads it again.", asked: false)
  end
end
