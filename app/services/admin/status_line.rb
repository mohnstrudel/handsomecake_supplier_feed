module Admin
  # The dashboard's status line: when the supplier's catalog was last
  # synchronised, when the scheduled run last ran and when the shop's stock
  # was last read, each with what is to be said about it. From the database
  # and the settings alone.
  #
  # "Out of date" is the rule of ops:check (Ops::Check.too_old_after): twice
  # the interval and a quarter of an hour, because Heroku Scheduler may skip
  # a run. A rule of the code, not a setting.
  class StatusLine
    # state: "ok", "partial", "failed", "stale", "unknown" or "off". `at` is
    # the time the entry tells, `run` the run a problem is read from.
    Entry = Data.define(:state, :at, :run)

    # The intervals of the Scheduler entries (docs/HEROKU_DEPLOYMENT.md,
    # step 5): the synchronisation and the scheduled run every hour, the
    # shop's stock once a day (the daily run).
    SYNC = 1.hour
    RUN = 1.hour
    SHOP = 1.day

    FAILED_SYNCS = %w[failed blocked interrupted].freeze
    FAILED_RUNS = %w[failed blocked interrupted].freeze

    # The active suppliers whose feed is out of date at `now`: never
    # synchronised, or last before the limit. By name. The daily report
    # names the same ones (Reports::Daily::Content).
    def self.stale_suppliers(now)
      limit = now - Ops::Check.too_old_after(SYNC)
      Supplier.where(active: true).order(:name).select { |supplier| supplier.last_successful_sync_at.nil? || supplier.last_successful_sync_at < limit }
    end

    def initialize(now: Time.current, numbers: ShopNumbers.new)
      @now = now
      @numbers = numbers
    end

    # The supplier's catalog. The time is the oldest last successful
    # synchronisation of the active suppliers: the feed is as fresh as its
    # stalest part. The latest run is the newest that scanned the catalog
    # and did something: a refresh of known listings says nothing about the
    # feed, and a skipped run found another one working.
    def sync
      @sync ||= begin
        times = Supplier.where(active: true).pluck(:last_successful_sync_at)
        at = times.min unless times.include?(nil)
        latest = SyncRun.where(mode: Synchronization::Runner::CATALOG_MODES).where.not(status: %w[running skipped]).recent.first
        state = if at.nil? then "unknown"
        elsif FAILED_SYNCS.include?(latest&.status) then "failed"
        elsif too_old?(at, SYNC) then "stale"
        elsif latest&.status == "partial" then "partial"
        else "ok"
        end
        Entry.new(state: state, at: at, run: latest)
      end
    end

    def syncing? = SyncRun.where(status: "running").exists?

    # The scheduled run of the import. Off is the stage, whatever ran
    # before. A skipped run did nothing and says nothing about how the last
    # one ended; it does show that the Scheduler still starts runs.
    def run
      @run ||= begin
        latest = ImportRun.where.not(status: "skipped").recent.first
        state = if FeedSettings.import_automation_stage == "off" then "off"
        elsif latest.nil? then "unknown"
        elsif FAILED_RUNS.include?(latest.status) then "failed"
        elsif too_old?(ImportRun.maximum(:started_at), RUN) then "stale"
        elsif latest.time_box? || latest.number("products_failed").positive? then "partial"
        else "ok"
        end
        Entry.new(state: state, at: latest&.started_at, run: latest)
      end
    end

    # The reading of the shop's stock (Stock::Reconciliation, the daily run).
    def shop
      @shop ||= begin
        at = @numbers.stock_read_at
        state = if !FeedSettings.shopify_configured? then "off"
        elsif at.nil? then "unknown"
        elsif too_old?(at, SHOP) then "stale"
        else "ok"
        end
        Entry.new(state: state, at: at, run: nil)
      end
    end

    def entries = [ sync, run, shop ]

    private

    def too_old?(time, interval) = time < @now - Ops::Check.too_old_after(interval)
  end
end
