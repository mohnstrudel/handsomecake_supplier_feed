module Stock
  # Reads again, on the same day, the listings behind the stock the import
  # keeps whose last answer was "not found" (#110): such a listing counts as
  # gone only after NOT_FOUND_THRESHOLD answers (AGENTS.md, rule 9), and
  # until then the shop goes on offering it. Read once a day, the third
  # answer comes on the third morning; read again some hours apart, on the
  # first day.
  #
  #   Stock::NotFoundCheck.new.call   # => Result
  #
  # It adds readings and changes no rule. The threshold and its minimum are
  # the synchronisation's, an answer counts as it counts there
  # (Synchronization::ProductSync), and the reading is a refresh of
  # Synchronization::Runner: its lock per supplier, its throttle, the robots
  # policy. Only "not found" (404, 410) is asked again: a listing whose last
  # reading failed otherwise (a timeout, a 5xx, a page that could not be
  # parsed) waits for the morning's job, as before. It writes nothing to
  # the shop: once a listing counts as gone, the stock rule says 0, and the
  # scheduled run writes it where the owner released that.
  #
  # What keeps it from counting one outage several times, and from asking
  # the supplier much (per supplier):
  #
  # * GAP between two requests for one listing, whoever sent the earlier
  #   one. The daily run's two jobs leave out a listing asked less than GAP
  #   ago too (not_asked_recently), so that no reading on a schedule comes
  #   closer to a "not found" than that.
  # * PER_DAY readings a business day, counted by the runs it started.
  # * More than MANY listings open at once point to an outage or a change
  #   at the supplier, not to sales: none is read again while that holds,
  #   and each waits for the morning's job, once a day, as before.
  # * After a refusal by the supplier nothing is asked: not on a business
  #   day on which a run of any kind met one, and not while its last run
  #   did (AGENTS.md, rule 7).
  #
  # Daily::Run calls it at every tick, after the day's jobs, and nothing
  # else does: there is no task and no job for it.
  class NotFoundCheck
    # sync_runs.trigger of the runs it starts: what the day's limit counts.
    TRIGGER = "daily_not_found".freeze
    # At least this long between two requests for one listing. A deploy, a
    # maintenance window or a catalogue being rebuilt at the supplier takes
    # minutes, at most an hour or two: with four hours between the answers a
    # listing counts as gone only where it was not found over eight hours
    # (three answers; four hours with the smallest threshold, two). The
    # daily run's ticks are an hour apart, so in practice it is four to
    # five hours.
    GAP = 4.hours
    # The extra readings a business day: enough for MANY listings to reach
    # the default threshold on their first day (two more answers each).
    PER_DAY = 10
    # More open listings than this at once are not read again.
    MANY = 5
    # last_error["class"] of an answer "not found".
    NOT_FOUND = Http::NotFoundError.name

    HOLDS = {
      refused: "the supplier refused a synchronisation: none is read again today, and none before a later one went through",
      many: "more than #{MANY} at once, which points to an outage or a change at the supplier: none is read again, each is read once a day as before",
      limit: "the day's #{PER_DAY} further readings are used up: the next are tomorrow's"
    }.freeze

    # Where the check stands for one supplier, from the database alone.
    # open: the listings whose last answer was "not found" and that do not
    # count as gone yet; due: those of them asked at least GAP ago, the one
    # asked longest ago first; read: the readings of the business day so
    # far; hold: why none is read now (:refused, :many, :limit), or nil.
    Standing = Data.define(:supplier, :open, :due, :read, :hold) do
      def left = [ PER_DAY - read, 0 ].max

      # The listings a call reads now.
      def to_read = hold ? [] : due.first(left)

      # A sentence for a person: counts and the rule, no listing's name.
      def detail
        listings = "#{open.size} #{open.size == 1 ? 'listing' : 'listings'} behind the stock answered \"not found\""
        return "#{listings}; #{HOLDS.fetch(hold)}" if hold

        "#{listings}: read again #{GAP.in_hours.to_i} hours after the last request (#{due.size} due), #{read} of #{PER_DAY} further readings today"
      end
    end

    # runs: the synchronisation's runs of this call; asked: the listings
    # they were given; standings: where the check stood before it.
    Result = Data.define(:runs, :asked, :standings) do
      def read = runs.sum { |run| run.products_created + run.products_updated + run.products_unchanged + run.products_failed }
      # Found again: the listing is back, and its count begins anew.
      def back = runs.sum { |run| run.products_created + run.products_updated + run.products_unchanged }
      def requests = runs.sum(&:requests_count)
      # Those that count as gone now.
      def gone = asked.empty? ? 0 : Product.where(id: asked).where.not(delisted_at: nil).count
      # The supplier refused (blocked, robots.txt): rule 7.
      def refused? = runs.any? { |run| run.status == "blocked" }
      def open = standings.sum { |standing| standing.open.size }
      def holds = standings.filter_map(&:hold).uniq
    end

    # A scope without the listings that answered "not found" and were asked
    # less than GAP ago: what a reading on a schedule leaves alone.
    def self.not_asked_recently(scope, now)
      scope.where("products.consecutive_not_found = 0 OR products.last_attempted_at IS NULL OR products.last_attempted_at <= ?", now - GAP)
    end

    # A run of the check that the supplier refused since `time`: the daily
    # run sends nothing to the supplier again that day.
    def self.refused_since?(time) = SyncRun.where(trigger: TRIGGER, status: "blocked", started_at: time..).exists?

    def initialize(now: Time.current, max_runtime: nil)
      @now = now
      @max_runtime = max_runtime
    end

    def call
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      before = standings
      asked = []
      runs = before.filter_map do |standing|
        ids = standing.to_read
        next if ids.empty?

        asked.concat(ids)
        options = { product_ids: ids, detail_limit: ids.size }
        options[:max_runtime] = [ @max_runtime - (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started), SupplierCheck::MIN_RUNTIME ].max if @max_runtime
        Synchronization::Runner.new(standing.supplier, mode: "refresh", trigger: TRIGGER, options: options).call
      end
      Result.new(runs: runs, asked: asked, standings: before)
    end

    # One Standing per active supplier with an open listing, by its ID.
    def standings
      open = Product.where(id: SupplierCheck.managed_listings).published.not_delisted
                    .where("products.consecutive_not_found > 0").where("products.last_error ->> 'class' = ?", NOT_FOUND)
                    .order(Arel.sql("products.last_attempted_at ASC NULLS LAST, products.id ASC")).pluck(:supplier_id, :id, :last_attempted_at)
      Supplier.active.where(id: open.map(&:first).uniq).order(:id).map do |supplier|
        own = open.select { |supplier_id, _, _| supplier_id == supplier.id }
        due = own.select { |_, _, asked_at| asked_at && asked_at <= @now - GAP }
        read = read_today(supplier)
        Standing.new(supplier: supplier, open: own.map { |row| row[1] }, due: due.map { |row| row[1] }, read: read, hold: hold(supplier, own.size, read))
      end
    end

    private

    def hold(supplier, open, read)
      if refused?(supplier) then :refused
      elsif open > MANY then :many
      elsif read >= PER_DAY then :limit
      end
    end

    def day_start = @day_start ||= @now.in_time_zone(FeedSettings.business_time_zone).beginning_of_day

    def read_today(supplier)
      supplier.sync_runs.where(trigger: TRIGGER, started_at: day_start..)
              .sum("products_created + products_updated + products_unchanged + products_failed")
    end

    # A run of any kind met a refusal since the business day began, or the
    # supplier's last run did (which may be yesterday's).
    def refused?(supplier)
      finished = supplier.sync_runs.where.not(status: %w[running skipped])
      finished.where(started_at: day_start..).any?(&:refusal) || finished.recent.first&.refusal.present?
    end
  end
end
