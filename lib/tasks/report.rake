# The daily report (docs/IMPORT.md, "The daily report").
#
#   bin/rails report:show [DAY=2026-12-13 | HOURS=24] [FORMAT=html]   prints it; writes and sends nothing
#   bin/rails report:send [AGAIN=yes]                                   sends today's, at most once a day
#
# Heroku Scheduler starts report:send once a day (docs/HEROKU_DEPLOYMENT.md,
# section 15). Neither task prints an address.
namespace :report do
  desc "Print the daily report: today's stored one, else a preview built now. DAY=YYYY-MM-DD prints a stored one, HOURS=n (1 to 168) " \
       "a preview of the last n hours, FORMAT=html the HTML part. Writes nothing and sends nothing"
  task show: :environment do
    day = ENV["DAY"].to_s.strip
    hours = ENV["HOURS"].to_s.strip
    format = ENV["FORMAT"].to_s.strip.downcase
    abort "Give DAY or HOURS, not both." if day.present? && hours.present?
    abort "FORMAT is html, or not given for the text part." unless format.in?([ "", "text", "html" ])

    now = Time.current
    preview = lambda do |from|
      content = Reports::Daily::Content.new(period_start: from, period_end: now).call
      DailyReport.new(day: FeedSettings.business_day(now), period_start: from, period_end: now, content: content)
    end
    stored = ->(report) { "Stored report of #{report.day.strftime('%d.%m.%Y')}: #{report.status}, #{report.attempts} #{report.attempts == 1 ? 'delivery' : 'deliveries'} begun." }

    if day.present?
      date = begin
        Date.iso8601(day)
      rescue Date::Error
        abort "DAY is a date: DAY=2026-12-13"
      end
      report = DailyReport.find_by(day: date) or abort "No report is stored for #{date.iso8601}."
      note = stored.call(report)
    elsif hours.present?
      abort "HOURS is a whole number from 1 to 168." unless hours.match?(/\A\d+\z/) && hours.to_i.between?(1, 168)
      report = preview.call(now - hours.to_i.hours)
      note = "A preview of the last #{hours.to_i} hours, built now: nothing is stored or sent."
    else
      today = FeedSettings.business_day(now)
      report = DailyReport.find_by(day: today)
      note = report ? stored.call(report) : "No report is stored for today. A preview of what it would cover, built now: nothing is stored or sent."
      report ||= preview.call(DailyReport.period_start_for(today, now))
    end

    mail = DailyReportMailer.report(report, to: nil).message
    puts "Subject: #{mail.subject}", note, ""
    puts format == "html" ? mail.html_part.decoded : mail.text_part.decoded
  end

  desc "Send today's daily report to REPORT_TO, at most once a day. Without a recipient or SMTP settings it is built and stored, not sent. " \
       "AGAIN=yes sends it again when the outcome of its delivery is unknown, and only then"
  task send: :environment do
    result = Reports::Daily::Delivery.new(again: ENV["AGAIN"] == "yes").call
    puts result.summary
    exit 1 if result.trouble?
  end
end
