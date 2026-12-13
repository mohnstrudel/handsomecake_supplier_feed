# The daily report (docs/IMPORT.md, "The daily report"): one row per business
# day, with the period it covers, what the mail shows and what became of its
# delivery. The row is stored whether or not it can be sent, and the mail is
# rendered from its content alone. No address is stored: only how many it
# went to. The day, the period and the content never change after the row
# was added (DailyReport), and a sent row not at all.
class CreateDailyReports < ActiveRecord::Migration[8.1]
  def change
    create_table :daily_reports do |t|
      # The business day (BUSINESS_TIME_ZONE) on which it was built: the date
      # in the subject.
      t.date :day, null: false
      # [period_start, period_end): from the end of the previous report's
      # period to the moment it was built.
      t.datetime :period_start, null: false
      t.datetime :period_end, null: false
      # built:   stored, no delivery begun
      # sending: a delivery has begun and not ended
      # sent:    the server accepted it
      # failed:  the server refused it, or was not reached
      # unknown: a delivery broke off after it began; it may have arrived
      t.string :status, null: false, default: "built"
      # Why nothing was tried yet: no_recipient, mail_not_configured.
      t.string :not_sent_reason
      # Deliveries begun.
      t.integer :attempts, null: false, default: 0
      # How many addresses it went to, once sent.
      t.integer :recipients
      t.datetime :sent_at
      # { "class", "message" } of the last delivery that did not end well,
      # the message without any address.
      t.jsonb :error
      # Everything the mail shows (Reports::Daily::Content).
      t.jsonb :content, null: false
      t.timestamps

      t.index :day, unique: true
      t.check_constraint "status IN ('built', 'sending', 'sent', 'failed', 'unknown')", name: "daily_reports_status_known"
      t.check_constraint "(status = 'sent') = (sent_at IS NOT NULL)", name: "daily_reports_sent_when_accepted"
      t.check_constraint "(status = 'sent') = (recipients IS NOT NULL) AND (recipients IS NULL OR recipients > 0)", name: "daily_reports_sent_to_someone"
      t.check_constraint "period_start < period_end", name: "daily_reports_period_in_order"
      t.check_constraint "jsonb_typeof(content) = 'object'", name: "daily_reports_content_shape"
      t.check_constraint "attempts >= 0 AND (status = 'built') = (attempts = 0)", name: "daily_reports_attempts_counted"
      t.check_constraint "not_sent_reason IS NULL OR (status = 'built' AND not_sent_reason IN ('no_recipient', 'mail_not_configured'))",
                         name: "daily_reports_not_sent_reason_known"
    end
  end
end
