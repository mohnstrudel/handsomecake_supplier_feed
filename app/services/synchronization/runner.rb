module Synchronization
  # Runs one synchronisation for one supplier and records it as a SyncRun.
  #
  # Modes:
  #   incremental / initial  catalog scan, then details for new products
  #   refresh                re-check a batch of existing products for changes
  #                          (options[:product_ids]: only these, when they are due at all;
  #                          with options[:unread] also those whose page was never read)
  #   retry                  retry products whose extraction failed
  #
  # Guarantees:
  #   * one run per supplier at a time (advisory lock); a second run is recorded as "skipped";
  #   * runs left "running" by a killed dyno are closed as "interrupted";
  #   * the checkpoint advances only after a complete catalog scan;
  #   * a failing product never affects other products;
  #   * a time budget stops the run early; unfinished products wait for the next run.
  class Runner
    CATALOG_MODES = %w[incremental initial].freeze

    def initialize(supplier, mode: "incremental", trigger: "cli", options: {})
      @supplier = supplier
      @mode = mode.to_s
      @trigger = trigger.to_s
      @options = options.to_h.symbolize_keys.compact
      raise ArgumentError, "Unknown sync mode #{@mode.inspect}" unless SyncRun::MODES.include?(@mode) && @mode != "manual"
    end

    def call
      Lock.with_supplier_lock(@supplier) do |acquired|
        return record_skipped unless acquired

        close_stale_runs
        start_run
        status = execute
        finish(status)
      end
      @run
    end

    private

    def start_run
      @started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      @run = @supplier.sync_runs.create!(
        mode: @mode, trigger: @trigger, status: "running", started_at: Time.current,
        options: @options.transform_keys(&:to_s), checkpoint_before: @supplier.last_sync_checkpoint
      )
      @adapter = @supplier.adapter_instance(on_request: ->(**) { @run.requests_count += 1 })
      @product_sync = ProductSync.new(supplier: @supplier, adapter: @adapter, sync_run: @run)
      EventLog.info("sync.started", supplier: @supplier.slug, run: @run.id, mode: @mode, trigger: @trigger)
    end

    def execute
      scan_ok = CATALOG_MODES.include?(@mode) ? scan_catalog : true
      fetch_details unless @supplier_refused
      prune_snapshots if scan_ok && CATALOG_MODES.include?(@mode)

      if @blocked then "blocked"
      elsif !scan_ok then "failed"
      elsif @supplier_refused || @run.products_failed.positive? then "partial"
      else "succeeded"
      end
    rescue StandardError => e
      @run.record_error(scope: "run", message: "#{e.class}: #{e.message}")
      EventLog.error("sync.crashed", supplier: @supplier.slug, run: @run.id, error: e.class.name, message: e.message, backtrace: e.backtrace&.first(5))
      "failed"
    end

    # Returns true when the scan completed and the checkpoint was advanced.
    def scan_catalog
      sync = CatalogSync.new(supplier: @supplier, adapter: @adapter, sync_run: @run, options: @options.merge(mode: @mode))
      @run.update!(mode: sync.mode) if sync.mode != @run.mode
      result = sync.call

      Supplier.transaction do
        @supplier.update!(last_sync_checkpoint: result.checkpoint.to_h, last_successful_sync_at: Time.current)
        @run.update!(catalog_scan_complete: true, checkpoint_after: result.checkpoint.to_h)
      end
      EventLog.info("catalog.scanned", supplier: @supplier.slug, run: @run.id, pages: result.pages_scanned, discovered: result.discovered, stop: result.stop_reason)
      true
    rescue Http::BlockedError, Http::RobotsDisallowedError => e
      refuse!(e, scope: "catalog", blocked: true)
      false
    rescue Http::RateLimitedError => e
      refuse!(e, scope: "catalog", blocked: false)
      false
    rescue Http::Error, Suppliers::Error, IncompleteScanError => e
      # The checkpoint stays where it was; products discovered so far are kept as pending stubs.
      @run.record_error(scope: "catalog", message: e.message, type: e.class.name, url: (e.url if e.respond_to?(:url)))
      EventLog.warn("catalog.incomplete", supplier: @supplier.slug, run: @run.id, error: e.class.name, message: e.message)
      false
    end

    def fetch_details
      queue, total = detail_queue
      processed = 0

      queue.each do |product|
        break if over_budget?

        result = @product_sync.call(product)
        processed += 1
        tally(result)
        @run.save!
      rescue Http::BlockedError, Http::RobotsDisallowedError => e
        refuse!(e, scope: "product", blocked: true, product_id: product.id)
        break
      rescue Http::RateLimitedError => e
        refuse!(e, scope: "product", blocked: false, product_id: product.id)
        break
      end

      deferred = total - processed
      @run.products_deferred = deferred if deferred.positive?
      EventLog.info("sync.deferred", supplier: @supplier.slug, run: @run.id, products: deferred) if deferred.positive?
    end

    def tally(result)
      case result.outcome
      when :created then @run.bump(:products_created)
      when :updated then @run.bump(:products_updated)
      when :unchanged then @run.bump(:products_unchanged)
      else
        @run.bump(:products_failed)
        @run.record_error(scope: "product", message: result.error&.message.to_s, type: result.error&.class&.name,
                          product_id: result.product&.id, url: result.product&.source_url)
      end
    end

    # Returns [products to process now, total number waiting].
    def detail_queue
      limit = (@options[:detail_limit] || default_limit).to_i
      scopes =
        case @mode
        when "refresh" then [ refresh_scope ]
        when "retry" then [ retry_scope ]
        else [ requested_scope, pending_scope, backoff_retry_scope ]
        end

      products = scopes.flat_map { |scope| scope.limit(limit).to_a }.uniq.first(limit)
      total = @mode == "refresh" ? products.size : scopes.sum(&:count)
      [ products, [ total, products.size ].max ]
    end

    def default_limit
      case @mode
      when "refresh" then FeedSettings.refresh_batch_size
      when "retry" then FeedSettings.retry_batch_size
      else FeedSettings.sync_detail_limit
      end
    end

    # A listing whose "not found" would not count yet (NotFoundCount) is
    # asked by no scope: a fetch that was asked for stays queued, and a
    # listing that failed keeps its place, until an answer would count.
    def requested_scope
      countable(@supplier.products.where.not(refetch_requested_at: nil)).order(:refetch_requested_at, :id)
    end

    # Without the listings whose page is read for the stock and was never
    # read yet: StockListings reads them, in its own minutes (#51).
    def own(scope) = scope.where.not(id: @supplier.products.unpublished.where(external_id: StockTakeIn.reads_itself.where(supplier_id: @supplier.id).select(:card_external_id)))

    def countable(scope) = NotFoundCount.countable(scope, Time.current)

    def pending_scope
      own(@supplier.products.not_delisted.pending.where(refetch_requested_at: nil))
               .order(first_seen_at: :desc, discovery_position: :asc, id: :asc)
    end

    # Failed products come back automatically with exponential spacing (1h, 2h, 4h, ...).
    def backoff_retry_scope
      countable(own(@supplier.products.not_delisted.failed.where(refetch_requested_at: nil)))
               .where("consecutive_failures < ?", FeedSettings.product_max_failures)
               .where("last_attempted_at IS NULL OR last_attempted_at < CAST(? AS timestamp) - (INTERVAL '1 hour' * POWER(2, GREATEST(consecutive_failures - 1, 0)))", Time.current)
               .order(Arel.sql("last_attempted_at ASC NULLS FIRST, id ASC"))
    end

    def retry_scope
      scope = countable(own(@supplier.products.not_delisted.where("extraction_status = 'failed' OR consecutive_failures > 0")))
      scope = scope.where("consecutive_failures < ?", FeedSettings.product_max_failures) unless @options[:force]
      scope.order(Arel.sql("last_attempted_at ASC NULLS FIRST, id ASC"))
    end

    # Oldest-checked first, so the whole catalog is revisited in rotation.
    # product_ids: the listings a caller wants read again, of those the
    # refresh would read at all (the stock check passes them). unread: of
    # the listings named also those whose page was never read (StockListings).
    def refresh_scope
      named = @options.key?(:product_ids)
      scope = @supplier.products.not_delisted
      scope = scope.published unless named && @options[:unread]
      scope = countable(scope)
      scope = scope.where(id: Array(@options[:product_ids])) if named
      scope.order(Arel.sql("last_scraped_at ASC NULLS FIRST, id ASC"))
    end

    def over_budget?
      budget = (@options[:max_runtime] || FeedSettings.sync_max_runtime_seconds).to_f
      budget.positive? && (Process.clock_gettime(Process::CLOCK_MONOTONIC) - @started) > budget
    end

    def refuse!(error, scope:, blocked:, **details)
      @supplier_refused = true
      @blocked ||= blocked
      @run.record_error(scope: scope, message: error.message, type: error.class.name, status: error.status, **details)
      EventLog.error("sync.refused", supplier: @supplier.slug, run: @run.id, error: error.class.name, status: error.status, message: error.message)
    end

    def prune_snapshots
      cutoff = FeedSettings.snapshot_retention_days.days.ago
      ProductSnapshot.where(product_id: @supplier.products.select(:id)).where(fetched_at: ...cutoff).delete_all
    end

    def finish(status)
      @run.finish!(status)
      EventLog.info(
        "sync.finished", supplier: @supplier.slug, run: @run.id, mode: @run.mode, status: status,
        pages: @run.pages_scanned, discovered: @run.products_discovered, created: @run.products_created,
        updated: @run.products_updated, unchanged: @run.products_unchanged, failed: @run.products_failed,
        deferred: @run.products_deferred, requests: @run.requests_count, errors: @run.errors_count, duration_ms: @run.duration_ms
      )
    end

    # We hold the supplier lock, so any other "running" run belongs to a process that died.
    def close_stale_runs
      @supplier.sync_runs.where(status: "running").find_each do |stale|
        stale.record_error(scope: "run", message: "The process running this synchronisation stopped before it finished.")
        stale.update!(status: "interrupted", finished_at: stale.updated_at, duration_ms: ((stale.updated_at - stale.started_at) * 1000).round)
        EventLog.warn("sync.interrupted", supplier: @supplier.slug, run: stale.id)
      end
    end

    def record_skipped
      now = Time.current
      @run = @supplier.sync_runs.create!(
        mode: @mode, trigger: @trigger, status: "skipped", started_at: now, finished_at: now, duration_ms: 0,
        options: @options.transform_keys(&:to_s), checkpoint_before: @supplier.last_sync_checkpoint,
        error_summary: [ { "scope" => "lock", "message" => "Another synchronisation of this supplier is already running.", "at" => now.utc.iso8601 } ]
      )
      EventLog.warn("sync.skipped", supplier: @supplier.slug, run: @run.id, reason: "locked")
      @run
    end
  end
end
