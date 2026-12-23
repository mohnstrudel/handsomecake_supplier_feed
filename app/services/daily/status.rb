module Daily
  # What the jobs of a business day came to, from the database alone: the
  # task, ops:check and the daily report read it. A job without a row was not
  # due yet, or no tick ran after it was due. And, for the task and
  # ops:check, where the reading of the listings not found stands.
  class Status
    # A job is finished for the day when it is done, or cannot run here.
    FINISHED = %w[done not_configured].freeze
    NOT_SENT = { "no_recipient" => "no valid address in REPORT_TO", "mail_not_configured" => "mail is not configured (SMTP_ADDRESS)" }.freeze

    # status: the row's, or "not_due" without one.
    Entry = Data.define(:job, :due_at, :row) do
      def status = row ? row.status : "not_due"

      # What became of it, in a few words: counts, or why not. No address.
      def detail(zone = FeedSettings.business_time_zone)
        return "" if row.nil?

        summary = row.summary
        case status
        when "waiting" then waiting(summary)
        when "running" then "begun at #{row.updated_at.in_time_zone(zone).strftime('%H:%M')}"
        when "done" then done(summary)
        when "failed"
          more = row.attempts < DailyJobRun::MAX_ATTEMPTS ? "the next tick tries again" : "no further attempt today"
          "attempt #{row.attempts} of #{DailyJobRun::MAX_ATTEMPTS}, #{more}: #{error}"
        when "blocked" then error
        when "not_configured" then "the shop's settings are missing (docs/SHOPIFY.md)"
        end
      end

      private

      def error = [ row.error&.dig("class"), row.error&.dig("message") ].compact.join(": ")

      def waiting(summary)
        return "another delivery of the report was running: the next tick tries again" if summary["outcome"] == "locked"
        return "not begun yet" if row.started_at.nil?

        reason =
          if row.count(:skipped).positive? then "the supplier's lock was taken (another synchronisation): the next tick goes on"
          elsif row.count(:deferred).positive? then "#{row.count(:deferred)} left for the next tick"
          else "the next tick goes on"
          end
        "#{counts(summary)}; #{reason}"
      end

      def done(summary)
        case job
        when "shop_stock" then format("read=%d recorded=%d unknown=%d not_stocked=%d", *summary.values_at("read", "recorded", "unknown", "not_stocked").map(&:to_i))
        when "report"
          case summary["outcome"]
          when "sent" then "sent to #{summary['recipients']} #{summary['recipients'] == 1 ? 'recipient' : 'recipients'}"
          when "already_sent" then "already sent"
          when "not_sent" then "stored; not sent: #{NOT_SENT.fetch(summary['reason'], summary['reason'])}"
          else "done"
          end
        else counts(summary)
        end
      end

      def counts(summary)
        format("read=%d updated=%d unchanged=%d failed=%d requests=%d", *summary.values_at("read", "updated", "unchanged", "failed", "requests").map(&:to_i))
      end
    end

    attr_reader :day

    def initialize(day = FeedSettings.business_day)
      @day = day
    end

    def rows = @rows ||= DailyJobRun.where(day: day).index_by(&:job)

    # Every job of the day in the schedule's order, with its row if it has
    # one. A row keeps the due time of the schedule it was added by.
    def entries
      schedule = Schedule.new(day: day)
      Schedule::JOBS.map { |job| Entry.new(job: job, due_at: rows[job]&.due_at || schedule.due_at(job), row: rows[job]) }
    end

    # Where the reading of the listings that answered "not found" stands at
    # a moment (Stock::NotFoundCheck::Standing, one per supplier with such a
    # listing behind the kept stock): it is no job and has no row.
    def not_found(now = Time.current) = Stock::NotFoundCheck.new(now: now).standings

    # The jobs of the day other than the report that are not finished: what
    # the report names under "Problems".
    def unfinished
      Schedule::JOBS.filter_map { |job| rows[job] if job != "report" && rows.key?(job) && !FINISHED.include?(rows[job].status) }
    end
  end
end
