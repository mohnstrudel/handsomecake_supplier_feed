# The daily report (docs/IMPORT.md, "The daily report"): rendered from the
# content stored with the report and from nothing else, so that a later
# delivery and bin/rails report:show show what was built. Only
# Reports::Daily::Delivery sends it, and bin/rails report:show prints it.
class DailyReportMailer < ApplicationMailer
  # The owner's wording (#23), with the report's day as DD.MM.YYYY. The body
  # is in English, like the reasons and notes it quotes (owner's open
  # decision, #23).
  SUBJECT = "HandsomeCake | FNC-Neuzugänge | %s".freeze

  helper Reports::Daily::Format

  def self.subject_for(day) = format(SUBJECT, day.strftime("%d.%m.%Y"))

  # to: the recipients (FeedSettings.report_recipients); nil to render it only.
  def report(daily_report, to:)
    @report = daily_report
    @content = daily_report.content.to_h
    mail(to: to, subject: self.class.subject_for(daily_report.day))
  end
end
