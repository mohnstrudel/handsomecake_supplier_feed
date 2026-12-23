module Daily
  # One tick of the daily run (bin/rails daily:run, which Heroku Scheduler
  # starts every hour at :30; docs/HEROKU_DEPLOYMENT.md, step 5). It does each
  # job of a business day once, from its local time on (Daily::Schedule), and
  # leaves what a tick could not do open for the next one. It reads and
  # reports: the supplier's listings through the synchronisation, the shop's
  # stock by queries (Stock::Reconciliation) and the daily report through
  # Reports::Daily::Delivery. It writes nothing to a shop or to Seal,
  # prepares nothing, asks no model and queues no job. Beside the jobs,
  # every tick reads again the few listings behind the kept stock that
  # answered "not found" some hours ago (Stock::NotFoundCheck, #110).
  #
  # 1. Under Daily::Lock: while another tick holds it, nothing is done.
  # 2. A row left "running" belonged to a process that died (this tick holds
  #    the lock): it counts as a failed attempt.
  # 3. Every job that is due gets a "waiting" row before any job runs, so
  #    that the report finds a row for whatever was due before it.
  # 4. The open jobs run (DailyJobRun#open?) in the schedule's order. The
  #    report does not wait for the supplier: at a tick where it is due and
  #    open, the shop's stock and the report run first and the supplier jobs
  #    after them, and the report names what was not finished.
  # 5. The supplier jobs of a tick share DAILY_MAX_RUNTIME_SECONDS from the
  #    tick's beginning; with less than MIN_SECONDS left none is begun. What
  #    a tick did not get to is read at the next, and no job reads a
  #    listing twice a day: both leave out the listings whose reading began
  #    since the first of them began that day, and a listing whose "not
  #    found" would not count yet (Synchronization::NotFoundCount).
  # 6. After a refusal by the supplier every open supplier job of the day is
  #    blocked: the daily run sends nothing to the supplier again that day
  #    (AGENTS.md, rule 7).
  # 7. A job of an earlier day is never made up: the listings rotate, the
  #    stock is read today, and the report's period covers the gap.
  # 8. Last in every tick, whether a job was due or not, the listings that
  #    answered "not found" are read again (Stock::NotFoundCheck): the one
  #    exception to "once a day", so that a listing that is gone counts as
  #    gone some eight to ten hours after its first answer and not on the
  #    third morning. It has no row and no local time: what it may read
  #    follows from the database at each tick. It takes what is left of the
  #    tick's time, is not begun with less than MIN_SECONDS of it, and not
  #    after a refusal; a refusal it meets ends the day's supplier jobs
  #    like one of theirs, and an error it breaks off with is the tick's
  #    trouble like a failed job.
  class Run
    # sync_runs.trigger of the runs it starts.
    TRIGGER = "daily".freeze
    # A supplier job is not begun with less of the tick's time left.
    MIN_SECONDS = 60
    # A runner is never given less: a limit of 0 would be none at all.
    MIN_RUNTIME = Stock::SupplierCheck::MIN_RUNTIME
    # A listing behind the stock is read again once its reading is this old,
    # or STOCK_CHECK_AFTER_HOURS if that is less: a reading of yesterday at
    # 03:31 is not 24 hours old at 03:30 (owner's open decision 7 of #31).
    STOCK_READING_AGE = 20.hours
    # The counts of a supplier job that add up over the ticks of a day; the
    # others (deferred, skipped) are the last tick's.
    ADDED_UP = %w[runs read updated unchanged failed requests].freeze
    # What a report row says when a delivery did not end well. Nothing of
    # the delivery's own error: Delivery's detail is the class at most.
    REPORT_ERRORS = {
      failed: "The server refused the report or was not reached: the next tick tries again.",
      gave_up: "The server refused the report too often today: nothing tries again.",
      unknown: "A delivery broke off after it began and may have arrived: only bin/rails report:send AGAIN=yes sends it again.",
      not_again: "The outcome of a delivery is unknown and it may have arrived: only bin/rails report:send AGAIN=yes sends it again."
    }.freeze

    # final: the job ended for the day whatever its attempts say.
    Outcome = Data.define(:status, :summary, :error, :final) do
      def initialize(status:, summary: {}, error: nil, final: false) = super
    end

    # rows: the day's rows after the tick; ran: those that ended or changed
    # in it; locked: another tick held the lock and nothing was done;
    # not_found: what the reading of the listings that answered "not found"
    # came to (Stock::NotFoundCheck::Result), nil where it was not begun;
    # not_found_error: the class of the error that reading broke off with.
    Result = Data.define(:day, :rows, :ran, :locked, :not_found, :not_found_error) do
      def initialize(day:, rows:, ran:, locked:, not_found: nil, not_found_error: nil) = super

      # A job ended failed or blocked in this tick, or the reading of the
      # listings not found was refused by the supplier or broke off.
      def trouble? = ran.any? { |row| row.failed? || row.blocked? } || not_found&.refused? || not_found_error.present?
    end

    def initialize(now: Time.current, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
      @now = now
      @clock = clock
    end

    def call
      Lock.with_lock do |acquired|
        next tick if acquired

        EventLog.info("daily.tick", skipped: "locked")
        Result.new(day: nil, rows: [], ran: [], locked: true)
      end
    end

    private

    def tick
      @deadline = @clock.call + FeedSettings.daily_max_runtime_seconds
      schedule = Schedule.new(now: @now)
      @day = schedule.day
      found = DailyJobRun.where(day: @day).or(DailyJobRun.where(status: "running")).to_a
      found.select(&:running?).each { |row| broken_off(row) }
      today = found.select { |row| row.day == @day }
      due = schedule.due

      if due.empty? && today.none?(&:open?)
        EventLog.info("daily.tick", day: @day.iso8601, due: [], open: [])
        @rows = today.index_by(&:job)
        return Result.new(day: @day, rows: today, ran: [], locked: false, not_found: not_found_listings, not_found_error: @not_found_error)
      end

      add_rows(schedule, due - today.map(&:job))
      @rows = DailyJobRun.where(day: @day).index_by(&:job)
      EventLog.info("daily.tick", day: @day.iso8601, due: due, open: Schedule::JOBS.select { |job| @rows[job]&.open? })
      ran = order.flat_map { |job| @rows.key?(job) ? run(@rows[job]) : [] }
      Result.new(day: @day, rows: Schedule::JOBS.filter_map { |job| @rows[job] }, ran: ran.uniq, locked: false, not_found: not_found_listings, not_found_error: @not_found_error)
    end

    # The listings behind the kept stock whose last answer was "not found",
    # read again once an answer would count (Stock::NotFoundCheck, which
    # holds the rules: the day's limit, none where many are open at once).
    # Not after a refusal of the day, and not with less than MIN_SECONDS of
    # the tick left. A crash of it is logged like a job's and is the tick's
    # trouble (@not_found_error); the jobs of the tick are done by then,
    # and the reading it broke off at counts towards the day's limit.
    def not_found_listings
      return nil if supplier_refused? || seconds_left < MIN_SECONDS

      result = Stock::NotFoundCheck.new(max_runtime: seconds_left).call
      if result.open.positive?
        EventLog.info("daily.not_found", day: @day.iso8601, open: result.open, asked: result.asked.size, read: result.read, back: result.back, gone: result.gone,
                                         requests: result.requests, holds: result.holds, refused: result.refused?)
      end
      result
    rescue StandardError => e
      EventLog.error("daily.crashed", day: @day.iso8601, job: "not_found", error: e.class.name)
      @not_found_error = e.class.name
      nil
    end

    def order = @rows["report"]&.open? ? %w[shop_stock report stock_listings listings] : Schedule::JOBS

    def add_rows(schedule, jobs)
      return if jobs.empty?

      now = Time.current
      DailyJobRun.insert_all(jobs.map { |job| { day: @day, job: job, status: "waiting", due_at: schedule.due_at(job), created_at: now, updated_at: now } },
                             unique_by: %i[day job])
    end

    # The rows the job changed: none when it was not begun.
    def run(row)
      return [] unless row.open?

      if row.supplier_job?
        return [ refused(row) ] if supplier_refused?
        return [] if seconds_left < MIN_SECONDS
      end

      begun(row)
      ended(row, outcome_of(row))
      row.blocked? ? [ row, *Schedule::SUPPLIER_JOBS.filter_map { |job| refused(@rows[job]) if @rows[job]&.open? } ] : [ row ]
    end

    def outcome_of(row)
      case row.job
      when "stock_listings" then stock_listings(row)
      when "listings" then listings(row)
      when "shop_stock" then shop_stock
      when "report" then report
      end
    rescue StandardError => e
      EventLog.error("daily.crashed", day: @day.iso8601, job: row.job, error: e.class.name)
      # The report's own errors say no more than their class: a message may
      # carry an address.
      message = row.job == "report" ? "The report's job broke off." : e.message.to_s.truncate(300)
      Outcome.new(status: "failed", summary: row.summary, error: { "class" => e.class.name, "message" => message })
    end

    # The listings behind the stock (Stock::SupplierCheck): what is left of
    # STOCK_CHECK_BATCH_SIZE for the day.
    def stock_listings(row)
      left = FeedSettings.stock_check_batch_size - row.count(:read)
      return Outcome.new(status: "done", summary: row.summary) unless left.positive?

      after = [ STOCK_READING_AGE, FeedSettings.stock_check_after_hours.hours ].min
      runs = Stock::SupplierCheck.new(trigger: TRIGGER, batch_size: left, after: after, max_runtime: seconds_left, not_attempted_since: reading_since).call
      from_runs(row, runs)
    end

    # The known listings read longest ago, per active supplier: what is left
    # of REFRESH_BATCH_SIZE for the day, as suppliers:refresh_existing reads
    # it per supplier.
    def listings(row)
      read = row.summary.fetch("read_by_supplier", {})
      runs = Supplier.active.order(:id).filter_map do |supplier|
        left = FeedSettings.refresh_batch_size - read.fetch(supplier.id.to_s, 0)
        ids = left.positive? ? refresh_ids(supplier, limit: left) : []
        next if ids.empty?

        Synchronization::Runner.new(supplier, mode: "refresh", trigger: TRIGGER,
                                    options: { product_ids: ids, detail_limit: ids.size, max_runtime: [ seconds_left, MIN_RUNTIME ].max }).call
      end
      outcome = from_runs(row, runs)
      read = runs.each_with_object(read.dup) { |run, sum| sum[run.supplier_id.to_s] = sum.fetch(run.supplier_id.to_s, 0) + read_count(run) }
      outcome.with(summary: outcome.summary.merge("read_by_supplier" => read))
    end

    # In the refresh's own order (read longest ago first), without the
    # listings read today already: a failed reading keeps its place in the
    # rotation, and is not read twice in a day. Nor is a listing read whose
    # "not found" would not count yet (the refresh leaves it out as well).
    def refresh_ids(supplier, limit:)
      Synchronization::NotFoundCount.countable(supplier.products.published.not_delisted, Time.current)
                                    .where("products.last_attempted_at IS NULL OR products.last_attempted_at < ?", reading_since)
                                    .order(Arel.sql("products.last_scraped_at ASC NULLS FIRST, products.id ASC")).limit(limit).pluck(:id)
    end

    # Since when the daily run reads the supplier's listings today: the
    # beginning of the first supplier job of the day. A listing whose
    # reading began since then, by either job or any other run, is not read
    # again today.
    def reading_since = Schedule::SUPPLIER_JOBS.filter_map { |job| @rows[job]&.started_at }.min

    # From the synchronisation's runs, the first that applies: a refusal
    # ends the day; a run that failed is an error; a run that found the lock
    # taken, or did not get to every listing, waits for the next tick.
    def from_runs(row, runs)
      summary = row.summary.dup
      ADDED_UP.each { |key| summary[key] = row.count(key) + runs.sum { |run| counts_of(run).fetch(key) } }
      summary["deferred"] = runs.sum { |run| run.products_deferred.to_i }
      summary["skipped"] = runs.count { |run| run.status == "skipped" }
      statuses = runs.map(&:status)
      if statuses.include?("blocked")
        refusal = runs.filter_map(&:refusal).first || {}
        Outcome.new(status: "blocked", summary: summary, error: {
          "class" => refusal["type"] || "refused",
          "message" => "The supplier refused#{" (HTTP #{refusal['status']})" if refusal["status"]}: the daily run reads nothing more today."
        })
      elsif (failed = runs.find { |run| %w[failed interrupted].include?(run.status) })
        Outcome.new(status: "failed", summary: summary, error: { "class" => "sync_failed", "message" => "Synchronisation run #{failed.id} ended #{failed.status}." })
      elsif statuses.include?("skipped") || summary["deferred"].positive?
        Outcome.new(status: "waiting", summary: summary)
      else
        Outcome.new(status: "done", summary: summary)
      end
    end

    def counts_of(run)
      { "runs" => 1, "read" => read_count(run), "updated" => run.products_created + run.products_updated,
        "unchanged" => run.products_unchanged, "failed" => run.products_failed, "requests" => run.requests_count }
    end

    def read_count(run) = run.products_created + run.products_updated + run.products_unchanged + run.products_failed

    # The shop's stock, read by queries and recorded (Stock::Reconciliation).
    def shop_stock
      return Outcome.new(status: "not_configured") unless FeedSettings.shopify_configured?

      result = Stock::Reconciliation.new.call
      Outcome.new(status: "done", summary: { "read" => result.read, "recorded" => result.recorded, "unknown" => result.unknown.size, "not_stocked" => result.not_stocked.size })
    rescue Shopify::Error => e
      Outcome.new(status: "failed", error: { "class" => e.class.name, "message" => e.message.to_s.truncate(300) })
    end

    # The daily report, through the only way it is sent, at most once a day.
    # A delivery that may have arrived, or was refused too often, ends the
    # job: only a person sends it again.
    def report
      result = Reports::Daily::Delivery.new(now: @now).call
      case result.outcome
      when :sent, :already_sent then Outcome.new(status: "done", summary: { "outcome" => result.outcome.to_s, "recipients" => result.report.recipients })
      when :not_sent then Outcome.new(status: "done", summary: { "outcome" => "not_sent", "reason" => result.detail })
      when :locked then Outcome.new(status: "waiting", summary: { "outcome" => "locked" })
      else
        Outcome.new(status: "failed", summary: { "outcome" => result.outcome.to_s }, final: result.outcome != :failed,
                    error: { "class" => result.detail, "message" => REPORT_ERRORS.fetch(result.outcome) }.compact)
      end
    end

    def begun(row)
      row.update!(status: "running", attempts: row.attempts + 1, started_at: row.started_at || Time.current, finished_at: nil)
    end

    # A wait is no attempt: the job had nothing to fail at.
    def ended(row, outcome)
      waiting = outcome.status == "waiting"
      attempts = row.attempts - (waiting ? 1 : 0)
      attempts = [ attempts, DailyJobRun::MAX_ATTEMPTS ].max if outcome.final
      row.update!(status: outcome.status, attempts: attempts, summary: outcome.summary, error: outcome.error, finished_at: (Time.current unless waiting))
      logged(row)
    end

    def broken_off(row)
      row.update!(status: "failed", finished_at: row.updated_at,
                  error: { "class" => "interrupted", "message" => "The process running it stopped before it finished." })
      logged(row)
    end

    def refused(row)
      row.update!(status: "blocked", finished_at: Time.current,
                  error: { "class" => "refused", "message" => "The supplier refused another job of the day: the daily run reads nothing more today." })
      logged(row)
    end

    # A supplier job of the day was refused, or the reading of the listings
    # not found was, at an earlier tick of the day.
    def supplier_refused?
      Schedule::SUPPLIER_JOBS.any? { |job| @rows[job]&.blocked? } || Stock::NotFoundCheck.refused_since?(day_start)
    end

    def day_start = FeedSettings.business_time_zone.local(@day.year, @day.month, @day.day)

    def seconds_left = @deadline - @clock.call

    # Counts and codes only: no address, no text of the report.
    def logged(row)
      counts = row.summary.select { |_, value| value.is_a?(Integer) || value.is_a?(String) }.transform_keys(&:to_sym)
      EventLog.info("daily.job", **counts, day: row.day.iso8601, job: row.job, status: row.status, attempt: row.attempts, error: row.error&.dig("class"))
      row
    end
  end
end
