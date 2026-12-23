module Stock
  # Reads again, hours apart, the listings behind the stock the import keeps
  # whose last answer was "not found" (#110): such a listing counts as gone
  # only after NOT_FOUND_THRESHOLD answers that count (AGENTS.md, rule 9),
  # and until then the shop goes on offering it. Read once a day, the third
  # answer comes on the third morning; read again as soon as an answer
  # counts, some eight to ten hours after the first.
  #
  #   Stock::NotFoundCheck.new.call   # => Result
  #
  # It adds readings and changes no rule. The threshold, its minimum and
  # when an answer counts are the synchronisation's
  # (Synchronization::NotFoundCount, Synchronization::ProductSync), and the
  # reading is a refresh of Synchronization::Runner: its lock per supplier,
  # its throttle, the robots policy. Only "not found" (404, 410) is asked
  # again: a listing whose last reading failed otherwise (a timeout, a 5xx,
  # a page that could not be parsed) waits for the morning's job, as
  # before. It writes nothing to the shop: once a listing counts as gone,
  # the stock rule says 0, and the scheduled run writes it where the owner
  # released that.
  #
  # What keeps it from asking the supplier much, or during an outage (per
  # supplier):
  #
  # * A listing is asked once its answer would count: GAP after the answer
  #   counted last (Synchronization::NotFoundCount). The synchronisation
  #   leaves such a listing out of every batch until then, and counts no
  #   answer that comes earlier, whoever asked.
  # * PER_DAY readings a business day, counted by the runs it started.
  # * More than MANY listings open at once point to an outage or a change
  #   at the supplier, not to sales: none is read again for the rest of the
  #   business day, also once fewer are open, and each waits for the
  #   morning's job, once a day, as before. The supplier's row remembers
  #   when that was found (not_found_held_at), for the day and for the
  #   daily report.
  # * After a refusal by the supplier nothing is asked: not on a business
  #   day on which a run of any kind met one, and not while its last run
  #   did (AGENTS.md, rule 7). Nor while the last scan of its catalog
  #   failed or was refused: a supplier whose catalog cannot be read is
  #   not asked whether single listings are gone.
  #
  # Daily::Run calls it at every tick, after the day's jobs, and nothing
  # else does: there is no task and no job for it.
  class NotFoundCheck
    # sync_runs.trigger of the runs it starts: what the day's limit counts.
    TRIGGER = "daily_not_found".freeze
    # A listing is asked again once its answer would count. The daily run's
    # ticks are an hour apart, so in practice it is four to five hours.
    GAP = Synchronization::NotFoundCount::GAP
    # The extra readings a business day: enough for MANY listings to reach
    # the default threshold on their first day (two more answers each).
    PER_DAY = 10
    # More open listings than this at once are not read again that day.
    MANY = 5
    # last_error["class"] of an answer "not found".
    NOT_FOUND = Http::NotFoundError.name
    # A run of the check with one of these read what it counted and no
    # more. Any other broke off at a listing it had asked for (a crash, a
    # refusal, a process that died): that reading counts as well.
    ENDED_WHOLE = %w[succeeded partial skipped].freeze

    # Why none is read now, the first that applies.
    HOLDS = {
      many: "more than #{MANY} were open at once today, which points to an outage or a change at the supplier: none is read again today, each is read once a day as before",
      refused: "the supplier refused a synchronisation: none is read again today, and none before a later one went through",
      scan_failed: "the last scan of the supplier's catalog did not go through: none is read again before one does",
      limit: "the day's #{PER_DAY} further readings are used up: the next are tomorrow's"
    }.freeze

    # Where the check stands for one supplier, from the database alone.
    # open: the listings whose last answer was "not found" and that do not
    # count as gone yet; due: those of them whose answer would count now,
    # the one counted longest ago first; read: the readings of the business
    # day so far; hold: why none is read now (a key of HOLDS), or nil.
    Standing = Data.define(:supplier, :open, :due, :read, :hold) do
      def left = [ PER_DAY - read, 0 ].max

      # The listings a call reads now.
      def to_read = hold ? [] : due.first(left)

      # More are open at once than are read again, now or earlier today.
      def many? = hold == :many

      # A sentence for a person: counts and the rule, no listing's name.
      def detail
        listings = "#{open.size} #{open.size == 1 ? 'listing' : 'listings'} behind the stock answered \"not found\""
        return "#{listings}; #{HOLDS.fetch(hold)}" if hold

        "#{listings}: read again #{GAP.in_hours.to_i} hours after the last answer that counted (#{due.size} due), #{read} of #{PER_DAY} further readings today"
      end
    end

    # A supplier of whose listings more than MANY were open at once: when
    # the check found it, and how many they were.
    Held = Data.define(:supplier, :at, :open)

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

    # A run of the check that the supplier refused since `time`: the daily
    # run sends nothing to the supplier again that day.
    def self.refused_since?(time) = SyncRun.where(trigger: TRIGGER, status: "blocked", started_at: time..).exists?

    # The suppliers the check found more than MANY open listings of within
    # a period, for the daily report. A supplier's row keeps the last time.
    def self.held_in(period)
      Supplier.where(not_found_held_at: period).order(:not_found_held_at, :id).map do |supplier|
        Held.new(supplier: supplier, at: supplier.not_found_held_at, open: supplier.not_found_held_open.to_i)
      end
    end

    def initialize(now: Time.current, max_runtime: nil)
      @now = now
      @max_runtime = max_runtime
    end

    def call
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      before = standings
      before.each { |standing| remember_many(standing) }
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

    # One Standing per active supplier with an open listing, by its ID. It
    # reads and writes nothing: ops:check and the task ask it too.
    def standings
      open = Product.where(id: SupplierCheck.managed_listings).published.not_delisted
                    .where("products.consecutive_not_found > 0").where("products.last_error ->> 'class' = ?", NOT_FOUND)
                    .order(Arel.sql("products.not_found_counted_at ASC NULLS FIRST, products.id ASC")).to_a
      Supplier.active.where(id: open.map(&:supplier_id).uniq).order(:id).map do |supplier|
        own = open.select { |product| product.supplier_id == supplier.id }
        due = own.select { |product| Synchronization::NotFoundCount.counts?(product, @now) }
        read = read_today(supplier)
        Standing.new(supplier: supplier, open: own.map(&:id), due: due.map(&:id), read: read, hold: hold(supplier, own.size, read))
      end
    end

    private

    def hold(supplier, open, read)
      if open > MANY || held_today?(supplier) then :many
      elsif refused?(supplier) then :refused
      elsif scan_failed?(supplier) then :scan_failed
      elsif read >= PER_DAY then :limit
      end
    end

    def day_start = @day_start ||= @now.in_time_zone(FeedSettings.business_time_zone).beginning_of_day

    def held_today?(supplier) = supplier.not_found_held_at.present? && supplier.not_found_held_at >= day_start

    # Once a business day, when a call first finds more than MANY open: the
    # hold then lasts for the day, whatever happens to the listings.
    def remember_many(standing)
      return unless standing.open.size > MANY && !held_today?(standing.supplier)

      standing.supplier.update_columns(not_found_held_at: @now, not_found_held_open: standing.open.size)
    end

    # The readings the check's runs made for a supplier this business day:
    # what they counted, and one more for a run that broke off.
    def read_today(supplier)
      whole = ENDED_WHOLE.map { |status| SyncRun.connection.quote(status) }.join(", ")
      supplier.sync_runs.where(trigger: TRIGGER, started_at: day_start..)
              .sum(Arel.sql("products_created + products_updated + products_unchanged + products_failed + CASE WHEN status IN (#{whole}) THEN 0 ELSE 1 END"))
    end

    def finished(supplier) = supplier.sync_runs.where.not(status: %w[running skipped])

    # A run of any kind met a refusal since the business day began, or the
    # supplier's last run did (which may be yesterday's).
    def refused?(supplier)
      finished(supplier).where(started_at: day_start..).any?(&:refusal) || finished(supplier).recent.first&.refusal.present?
    end

    # The last scan of the supplier's catalog did not go through.
    def scan_failed?(supplier)
      scan = finished(supplier).where(mode: Synchronization::Runner::CATALOG_MODES).recent.first
      %w[failed blocked].include?(scan&.status)
    end
  end
end
