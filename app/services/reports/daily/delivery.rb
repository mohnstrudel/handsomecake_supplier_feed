# REFUSED names errors of net/smtp, which Action Mailer loads only once it is used.
require "net/smtp"

module Reports
  module Daily
    # The only way the daily report is sent (docs/IMPORT.md, "The daily
    # report"): the daily run calls it at REPORT_TIME (Daily::Run, job
    # report), and bin/rails report:send by hand. A business day gets one
    # report and at most one mail, however often and whenever it is called.
    #
    # 1. Under the report's lock (Lock): while another call holds it, nothing
    #    is done.
    # 2. The report of the day (FeedSettings.business_day). One found in
    #    "sending" belonged to a process that died during a delivery: it
    #    becomes "unknown".
    # 3. Without one, the content is built for the period
    #    (DailyReport.period_start_for) and stored as "built".
    # 4. Nothing more for a report that was sent; for one whose outcome is
    #    unknown, unless a person said so (again); for one that was refused
    #    MAX_ATTEMPTS times.
    # 5. Without a valid recipient, or without SMTP settings, the report
    #    stays stored and the delivery is never called: in production
    #    without SMTP, Action Mailer skips a delivery without an error, and
    #    that is never a sent report.
    # 6. "sending" and the attempt are committed before the delivery, which
    #    runs outside any transaction: whatever happens to the process
    #    afterwards, the row says that a delivery began.
    # 7. The server accepted it: "sent". It refused, or was not reached
    #    (REFUSED): "failed", and a later call of the same day sends the
    #    stored content again. Any other error after the delivery began:
    #    "unknown". It may have arrived, so nothing sends it again by itself.
    #
    # A report of an earlier day is never sent later: the next one names it
    # under "Problems". No job: a job can run twice.
    #
    # No address is stored or logged: the row keeps how many recipients the
    # report went to, and an error's message without any address.
    class Delivery
      # A refused delivery is tried again on the same day, up to this many
      # deliveries in all (owner's open decision, #23).
      MAX_ATTEMPTS = 3
      # The server refused the message, or no connection to it stood: nothing
      # was delivered. Anything else after the delivery began may have been.
      REFUSED = [
        Net::SMTPAuthenticationError, Net::SMTPServerBusy, Net::SMTPSyntaxError, Net::SMTPFatalError,
        Net::OpenTimeout, Errno::ECONNREFUSED, Errno::EHOSTUNREACH, SocketError
      ].freeze
      ADDRESS = /[[:alnum:].!#$%&'*+\/=?^_`{|}~-]+@[[:alnum:]-]+(?:\.[[:alnum:]-]+)*/
      ERROR_LENGTH = 300

      # A delivery inside a transaction could not mark its beginning first.
      class InTransaction < StandardError; end

      # outcome: :sent; :failed or :unknown, this call's delivery; :not_sent
      # (no recipient, no mail); :already_sent; :gave_up (refused
      # MAX_ATTEMPTS times); :not_again (the outcome of an earlier delivery is
      # unknown); :locked. report: the day's report, nil when locked. built:
      # this call built it. detail: why it was not sent, or the error's class.
      Result = Data.define(:outcome, :report, :built, :detail) do
        # The report ended refused or with an unknown outcome: a person looks.
        def trouble? = !report.nil? && (report.failed? || report.unknown?)

        # One line for a person: the day, the period and what became of the
        # report. No address.
        def summary
          return "Another delivery of the daily report is running: nothing was done." if report.nil?

          zone = FeedSettings.business_time_zone
          period = [ report.period_start, report.period_end ].map { |time| time.in_time_zone(zone).strftime("%d.%m.%Y %H:%M") }.join(" to ")
          "Daily report of #{report.day.strftime('%d.%m.%Y')} (#{period} #{zone.tzinfo.name}): #{what(zone)}."
        end

        private

        def what(zone)
          stored = built ? "built and stored" : "stored"
          attempts = report.attempts
          case outcome
          when :sent then "sent to #{recipients}"
          when :already_sent then "already sent at #{report.sent_at.in_time_zone(zone).strftime('%d.%m.%Y %H:%M')} to #{recipients}"
          when :not_sent then "#{stored}; not sent: #{not_sent}"
          when :failed
            "the server refused it or was not reached (#{detail}); attempt #{attempts} of #{MAX_ATTEMPTS}, " \
              "#{attempts < MAX_ATTEMPTS ? 'a later call today tries again' : 'no further attempt today'}"
          when :gave_up then "not sent: refused #{attempts} times today#{" (#{detail})" if detail}; no further attempt"
          when :unknown then "a delivery broke off after it began (#{detail}): it may have arrived; AGAIN=yes sends it again"
          when :not_again then "the outcome of its delivery is unknown: it may have arrived; AGAIN=yes sends it again"
          end
        end

        def recipients = "#{report.recipients} #{report.recipients == 1 ? 'recipient' : 'recipients'}"

        def not_sent
          case detail
          when "no_recipient" then FeedSettings.raw("REPORT_TO").to_s.strip.empty? ? "REPORT_TO is not set (the settings page)" : "REPORT_TO holds no valid address (the settings page)"
          when "mail_not_configured" then "mail is not configured (SMTP_ADDRESS)"
          end
        end
      end

      def initialize(now: Time.current, again: false, recipients: FeedSettings.report_recipients)
        @now = now
        @again = again
        @recipients = recipients
      end

      def call
        Lock.with_lock do |acquired|
          next deliver if acquired

          EventLog.info("report.skipped", reason: "locked")
          Result.new(outcome: :locked, report: nil, built: false, detail: nil)
        end
      end

      private

      def deliver
        day = FeedSettings.business_day(@now)
        report = DailyReport.find_by(day: day)
        report = broken_off(report) if report&.sending?
        built = report.nil?
        report ||= build(day)

        return skipped(report, built, :already_sent, "already_sent") if report.sent?
        return skipped(report, built, :not_again, "unknown") if report.unknown? && !@again
        return skipped(report, built, :gave_up, "gave_up") if report.failed? && report.attempts >= MAX_ATTEMPTS
        return not_sent(report, built, "no_recipient") if @recipients.empty?
        return not_sent(report, built, "mail_not_configured") unless mail_on?

        send_report(report, built)
      end

      def build(day)
        start = DailyReport.period_start_for(day, @now)
        content = Content.new(period_start: start, period_end: @now).call
        report = DailyReport.create!(day: day, period_start: start, period_end: @now, content: content)
        EventLog.info("report.built", day: day.iso8601, status: report.status, **sizes(content))
        report
      end

      def broken_off(report)
        report.update!(status: "unknown")
        EventLog.error("report.unknown", day: report.day.iso8601, status: report.status, attempt: report.attempts, reason: "left_sending")
        report
      end

      def send_report(report, built)
        delivery = DailyReportMailer.report(report, to: @recipients)
        # Rendered first: a template that breaks is no attempt.
        delivery.message
        raise InTransaction, "the daily report is never delivered inside a transaction" if in_transaction?

        report.update!(status: "sending", attempts: report.attempts + 1, not_sent_reason: nil, error: nil)
        begin
          delivery.deliver_now
        rescue *REFUSED => e
          return ended(report, built, :failed, e)
        rescue StandardError => e
          return ended(report, built, :unknown, e)
        end

        report.update!(status: "sent", sent_at: Time.current, recipients: @recipients.size)
        EventLog.info("report.sent", day: report.day.iso8601, status: report.status, attempt: report.attempts, recipients: report.recipients)
        Result.new(outcome: :sent, report: report, built: built, detail: nil)
      end

      def ended(report, built, outcome, error)
        report.update!(status: outcome.to_s, error: { "class" => error.class.name, "message" => scrubbed(error.message) })
        context = { day: report.day.iso8601, status: report.status, attempt: report.attempts, recipients: @recipients.size, error: error.class.name }
        outcome == :failed ? EventLog.warn("report.failed", **context) : EventLog.error("report.unknown", **context)
        Result.new(outcome: outcome, report: report, built: built, detail: error.class.name)
      end

      def not_sent(report, built, reason)
        report.update!(not_sent_reason: reason) if report.built? && report.not_sent_reason != reason
        EventLog.info("report.not_sent", day: report.day.iso8601, status: report.status, reason: reason)
        Result.new(outcome: :not_sent, report: report, built: built, detail: reason)
      end

      def skipped(report, built, outcome, reason)
        EventLog.info("report.skipped", day: report.day.iso8601, status: report.status, attempt: report.attempts, reason: reason)
        Result.new(outcome: outcome, report: report, built: built, detail: report.error&.dig("class"))
      end

      # A transaction the application opened. (The one a test runs in is not
      # joinable, and so not one of them.)
      def in_transaction? = DailyReport.with_connection { |connection| connection.current_transaction.joinable? }

      # Mail leaves only with SMTP settings, and only where Action Mailer
      # neither skips a delivery nor swallows its error: either would look
      # like a delivery the server accepted.
      def mail_on?
        FeedSettings.mail_configured? && ActionMailer::Base.perform_deliveries && ActionMailer::Base.raise_delivery_errors
      end

      # An error's message without any address: a server's reply often
      # quotes the recipient, in full or by the part before the "@".
      def scrubbed(message)
        text = message.to_s.gsub(ADDRESS, "[address]")
        @recipients.each do |address|
          local = address.split("@").first
          text = text.gsub(/(?<![[:alnum:]])#{Regexp.escape(local)}(?![[:alnum:]])/i, "[address]") if local.length >= 3
        end
        text.truncate(ERROR_LENGTH)
      end

      # The sizes of the lists, for the log: counts only.
      def sizes(content)
        {
          new_products: content.dig("new_products", "total"), review: content.dig("review", "count"),
          waiting: content.dig("waiting", "waiting", "total"), missing_metadata: content.dig("missing_metadata", "products"),
          stock_due: content.dig("stock", "due", "total")
        }
      end
    end
  end
end
