require "rails_helper"

# The record of the daily report of one business day.
RSpec.describe DailyReport do
  let(:now) { Time.utc(2026, 12, 13, 5, 30) }
  let(:content) { { "version" => 1, "new_products" => { "total" => 0, "items" => [] } } }

  def report(day: Date.new(2026, 12, 13), **attributes)
    described_class.create!(day: day, period_start: now - 24.hours, period_end: now, content: content, **attributes)
  end

  it "is one row a day" do
    report

    expect { report }.to raise_error(ActiveRecord::RecordInvalid, /Day has already been taken/)
    expect { described_class.insert_all!([ { day: Date.new(2026, 12, 13), period_start: now - 1.hour, period_end: now, content: content } ]) }
      .to raise_error(ActiveRecord::RecordNotUnique)
  end

  it "never changes its day, its period or its content once it was added" do
    stored = report

    expect { stored.update!(content: { "version" => 1, "new_products" => { "total" => 9 } }) }.to raise_error(ActiveRecord::ReadonlyAttributeError)
    expect { stored.update!(period_start: now - 48.hours) }.to raise_error(ActiveRecord::ReadonlyAttributeError)
    expect { stored.update!(day: Date.new(2026, 12, 14)) }.to raise_error(ActiveRecord::ReadonlyAttributeError)
    expect { stored.update_columns(period_end: now + 1.hour) }.to raise_error(ActiveRecord::ActiveRecordError, /readonly/)
    expect(stored.reload).to have_attributes(day: Date.new(2026, 12, 13), period_start: now - 24.hours, period_end: now, content: content)
  end

  it "is read-only once it was sent" do
    stored = report
    stored.update!(status: "sending", attempts: 1)
    stored.update!(status: "sent", sent_at: now, recipients: 2)

    expect { stored.update!(status: "unknown") }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect(stored.reload).to have_attributes(status: "sent", attempts: 1, recipients: 2)
  end

  it "is what the database allows" do
    id = report.id
    refused = lambda do |changes, constraint|
      expect { described_class.transaction(requires_new: true) { described_class.where(id: id).update_all(changes) } }
        .to raise_error(ActiveRecord::StatementInvalid, /#{constraint}/)
    end

    refused.call({ status: "maybe", attempts: 1 }, "daily_reports_status_known")
    refused.call({ status: "sent", attempts: 1, recipients: 1 }, "daily_reports_sent_when_accepted")
    refused.call({ status: "failed", attempts: 1, sent_at: now }, "daily_reports_sent_when_accepted")
    refused.call({ status: "sent", attempts: 1, sent_at: now }, "daily_reports_sent_to_someone")
    refused.call({ status: "sent", attempts: 1, sent_at: now, recipients: 0 }, "daily_reports_sent_to_someone")
    refused.call({ period_end: now - 24.hours }, "daily_reports_period_in_order")
    refused.call({ content: [] }, "daily_reports_content_shape")
    refused.call({ attempts: -1 }, "daily_reports_attempts_counted")
    refused.call({ status: "failed" }, "daily_reports_attempts_counted")
    refused.call({ attempts: 1 }, "daily_reports_attempts_counted")
    refused.call({ not_sent_reason: "on_holiday" }, "daily_reports_not_sent_reason_known")
    refused.call({ status: "failed", attempts: 1, not_sent_reason: "no_recipient" }, "daily_reports_not_sent_reason_known")

    expect(described_class.new(day: nil, period_start: now, period_end: now, status: "maybe", content: "text")).not_to be_valid
  end

  describe "the period" do
    it "begins where the previous report's period ended, sent or not, also after a day without a report" do
      report(day: Date.new(2026, 12, 10), period_start: now - 4.days, period_end: now - 3.days, status: "sending", attempts: 1)
      report(day: Date.new(2026, 12, 11), period_start: now - 3.days, period_end: now - 2.days)

      expect(described_class.period_start_for(Date.new(2026, 12, 13), now)).to eq(now - 2.days)
      expect(described_class.period_start_for(Date.new(2026, 12, 11), now)).to eq(now - 3.days)
      expect(described_class.before(Date.new(2026, 12, 13)).day).to eq(Date.new(2026, 12, 11))
    end

    it "covers the 24 hours before when there is no previous report" do
      report(day: Date.new(2026, 12, 14))

      expect(described_class.period_start_for(Date.new(2026, 12, 13), now)).to eq(now - 24.hours)
    end
  end
end
