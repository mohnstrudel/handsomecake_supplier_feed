module Ai
  # The spending limits. A call is allowed only if its worst-case cost still
  # fits into every limit, and that amount is reserved before the call is
  # sent: several jobs asking at the same moment cannot spend the same money
  # twice. Check and reservation happen under one PostgreSQL advisory lock.
  #
  # Limits: per day and per month (in the shop's time zone), per product
  # (rolling 30 days, so a product cannot be worked on in a loop) and, when
  # the caller names one, per run.
  class Budget
    LOCK_NAMESPACE = 48_212
    LOCK_KEY = 1
    PRODUCT_WINDOW = 30.days
    # A reservation older than this belongs to a process that died mid-call.
    STALE_AFTER = 15.minutes

    Limit = Data.define(:name, :amount, :setting, :scope)

    # One day of the budget's zone, for the dashboard's chart: what it cost
    # (as the daily limit counts it), how many calls were paid and how many
    # answers came from the cache. A day before the first recorded call is
    # not recorded: its numbers are nil, which is not 0.
    Day = Data.define(:date, :cost, :paid, :cached, :recorded)
    # The periods the dashboard offers.
    PERIODS = [ 7, 30 ].freeze

    def initialize(daily: FeedSettings.ai_daily_budget_usd, monthly: FeedSettings.ai_monthly_budget_usd,
                   per_product: FeedSettings.ai_max_cost_per_product_usd, zone: FeedSettings.business_time_zone)
      @daily = daily
      @monthly = monthly
      @per_product = per_product
      @zone = zone
    end

    # Creates the ai_requests row in status "reserved" and returns it, or
    # raises BudgetExceededError without writing anything.
    def reserve!(attributes, cost:, product: nil, run_key: nil, run_limit: nil)
      AiRequest.transaction do
        AiRequest.connection.execute("SELECT pg_advisory_xact_lock(#{LOCK_NAMESPACE}, #{LOCK_KEY})")
        release_stale_reservations
        now = Time.current

        limits(now, product: product, run_key: run_key, run_limit: run_limit).each do |limit|
          committed = limit.scope.committed_cost
          next if committed + cost <= limit.amount

          raise BudgetExceededError.new(refusal(limit, committed, cost), limit: limit.name)
        end

        AiRequest.create!(
          attributes.merge(product: product, run_key: run_key, status: "reserved", reserved_cost: cost, started_at: now)
        )
      end
    end

    # What is spent or reserved in the current day and month.
    def summary(now = Time.current)
      local = now.in_time_zone(@zone)
      {
        day: { spent: AiRequest.since(local.beginning_of_day).committed_cost, limit: @daily },
        month: { spent: AiRequest.since(local.beginning_of_month).committed_cost, limit: @monthly }
      }
    end

    # What was spent or reserved on one whole day, counted as the daily
    # limit counts it: for the daily report, which shows the day before.
    def spent_on(day)
      start = day.in_time_zone(@zone)
      AiRequest.where(started_at: start...(start + 1.day)).committed_cost
    end

    # The last `days` days up to the business day of `now`, oldest first, in
    # two queries whatever the period: the days' sums, and the first call
    # ever recorded. Rows of ai_requests are never deleted, so a day from
    # the first call on without a row is a day on which no model was asked
    # (a recorded 0); a day before it is unknown. Nothing is interpolated.
    def daily(days, now = Time.current)
      raise ArgumentError, "The period is #{PERIODS.join(' or ')} days, not #{days.inspect}." unless PERIODS.include?(days)

      today = now.in_time_zone(@zone).to_date
      dates = ((today - (days - 1))..today).to_a
      sums = day_sums(dates.first, today)
      first = AiRequest.minimum(:started_at)&.in_time_zone(@zone)&.to_date
      dates.map do |date|
        next Day.new(date: date, cost: nil, paid: nil, cached: nil, recorded: false) if first.nil? || date < first

        cost, paid, cached = sums.fetch(date, [ BigDecimal("0"), 0, 0 ])
        Day.new(date: date, cost: cost, paid: paid, cached: cached, recorded: true)
      end
    end

    private

    # { date => [ cost, paid calls, answers from the cache ] } of the days
    # that have a row, grouped by the day in the budget's zone: started_at
    # is stored in UTC.
    def day_sums(first, last)
      connection = AiRequest.connection
      day = "DATE(started_at AT TIME ZONE 'UTC' AT TIME ZONE #{connection.quote(Time.find_zone!(@zone).tzinfo.name)})"
      paid = AiRequest::PAID.map { |status| connection.quote(status) }.join(", ")
      AiRequest.where(started_at: first.in_time_zone(@zone)...(last + 1).in_time_zone(@zone)).group(Arel.sql(day)).pluck(
        Arel.sql(day), Arel.sql("SUM(#{AiRequest::COMMITTED_SQL})"),
        Arel.sql("COUNT(*) FILTER (WHERE status IN (#{paid}))"), Arel.sql("COUNT(*) FILTER (WHERE status = 'cached')")
      ).to_h { |date, cost, calls, cached| [ date, [ cost, calls, cached ] ] }
    end

    def limits(now, product:, run_key:, run_limit:)
      local = now.in_time_zone(@zone)
      limits = [
        Limit.new(name: :daily, amount: @daily, setting: "AI_DAILY_BUDGET_USD", scope: AiRequest.since(local.beginning_of_day)),
        Limit.new(name: :monthly, amount: @monthly, setting: "AI_MONTHLY_BUDGET_USD", scope: AiRequest.since(local.beginning_of_month))
      ]
      if product
        limits << Limit.new(name: :product, amount: @per_product, setting: "AI_MAX_COST_PER_PRODUCT_USD",
                            scope: AiRequest.where(product_id: product.id).since(now - PRODUCT_WINDOW))
      end
      limits << Limit.new(name: :run, amount: run_limit, setting: nil, scope: AiRequest.for_run(run_key)) if run_key && run_limit
      limits
    end

    def release_stale_reservations
      AiRequest.reserved.where(started_at: ...STALE_AFTER.ago).update_all(
        status: "failed", finished_at: Time.current, updated_at: Time.current,
        error: { "class" => "Ai::Error", "message" => "The process ended before the call returned; the reservation was released." }
      )
    end

    def refusal(limit, committed, cost)
      subject = { daily: "The daily AI budget", monthly: "The monthly AI budget", product: "The AI budget for this product", run: "The cost cap of this run" }.fetch(limit.name)
      setting = limit.setting ? " (#{limit.setting})" : ""
      "#{subject} is used up: #{usd(committed)} of #{usd(limit.amount)} USD spent or reserved#{setting}. " \
        "The request, which may cost up to #{usd(cost)} USD, was not sent."
    end

    def usd(amount) = Cost.format(amount)
  end
end
