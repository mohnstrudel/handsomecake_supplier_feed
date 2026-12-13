require "rails_helper"
# The transport is stubbed before Action Mailer may have loaded it.
require "mail"

# Sending the daily report: one report a business day, at most one mail,
# however often and whenever it is called.
RSpec.describe Reports::Daily::Delivery do
  # 06:30 in Berlin.
  let(:now) { Time.utc(2026, 12, 13, 5, 30) }
  let(:recipients) { %w[owner@example.com shop@example.com] }
  let(:mail_on) { { "SMTP_ADDRESS" => "smtp.example.com" } }
  let(:logged) { [] }

  around { |example| travel_to(now) { example.run } }

  before do
    %i[info warn error].each do |level|
      allow(EventLog).to receive(level).and_wrap_original do |original, event, **context|
        logged << [ level, event, context ]
        original.call(event, **context)
      end
    end
  end

  def deliver(at: now, again: false, to: recipients, env: mail_on)
    with_env(env) { described_class.new(now: at, again: again, recipients: to).call }
  end

  def deliveries = ActionMailer::Base.deliveries

  def smtp_reply(klass, text) = klass.new(Net::SMTP::Response.new(text[0, 3], text))

  def transport_raises(error) = allow_any_instance_of(Mail::TestMailer).to receive(:deliver!).and_raise(error)

  def other_session
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    connection = PG.connect({ dbname: config[:database], host: config[:host], port: config[:port], user: config[:username], password: config[:password] }.compact)
    yield connection
  ensure
    connection&.close
  end

  it "builds the report of the day, sends it, and sends nothing on a second call" do
    result = deliver

    report = DailyReport.sole
    expect(result).to have_attributes(outcome: :sent, report: report, built: true, trouble?: false)
    expect(report).to have_attributes(day: Date.new(2026, 12, 13), status: "sent", attempts: 1, recipients: 2, sent_at: now, error: nil, not_sent_reason: nil)
    expect(report.period_start).to eq(now - 24.hours)
    expect(report.period_end).to eq(now)
    expect(deliveries.size).to eq(1)
    expect(deliveries.last).to have_attributes(to: recipients, subject: "HandsomeCake | FNC-Neuzugänge | 13.12.2026")

    again = deliver(at: now + 3.hours)

    expect(again).to have_attributes(outcome: :already_sent, report: report, built: false)
    expect(deliveries.size).to eq(1)
    expect(DailyReport.count).to eq(1)
    expect(logged.map { |_, event, _| event }).to eq(%w[report.built report.sent report.skipped])
    expect(logged.last.last).to include(reason: "already_sent", status: "sent")
  end

  describe "without a recipient or without mail" do
    it "stores the report and does not call the delivery; a later call with both sends the stored content" do
      expect_any_instance_of(ActionMailer::MessageDelivery).not_to receive(:deliver_now)
      expect(deliver(to: [])).to have_attributes(outcome: :not_sent, built: true, detail: "no_recipient")
      expect(deliver(env: {})).to have_attributes(outcome: :not_sent, built: false, detail: "mail_not_configured")

      report = DailyReport.sole
      expect(report).to have_attributes(status: "built", attempts: 0, not_sent_reason: "mail_not_configured", sent_at: nil, recipients: nil)
      expect(deliveries).to be_empty
    end

    it "sends the content it stored, for the period it stored, once both are set" do
      deliver(to: [])
      stored = DailyReport.sole
      create(:prepared_product, title: "Taken in after the report was built", created_at: now + 1.hour)

      result = deliver(at: now + 2.hours)

      expect(result).to have_attributes(outcome: :sent, built: false)
      expect(stored.reload).to have_attributes(status: "sent", period_end: now, content: stored.content, not_sent_reason: nil)
      expect(deliveries.last.text_part.body.to_s).to include("Nothing new since the last report.")
    end

    it "never takes a delivery Action Mailer would skip or swallow for one the server accepted" do
      allow(ActionMailer::Base).to receive(:perform_deliveries).and_return(false)
      expect(deliver).to have_attributes(outcome: :not_sent, detail: "mail_not_configured")

      allow(ActionMailer::Base).to receive_messages(perform_deliveries: true, raise_delivery_errors: false)
      expect(deliver).to have_attributes(outcome: :not_sent, detail: "mail_not_configured")
      expect(DailyReport.sole).to have_attributes(status: "built", attempts: 0)
    end
  end

  describe "a delivery that did not end well" do
    it "is failed when the server refused it, tried again on the same day, and at most MAX_ATTEMPTS times" do
      transport_raises(smtp_reply(Net::SMTPAuthenticationError, "535 5.7.8 Authentication failed for owner@example.com"))

      first = deliver
      expect(first).to have_attributes(outcome: :failed, detail: "Net::SMTPAuthenticationError", trouble?: true)
      expect(DailyReport.sole).to have_attributes(status: "failed", attempts: 1, sent_at: nil, recipients: nil)

      expect(deliver(at: now + 1.hour)).to have_attributes(outcome: :failed)
      expect(deliver(at: now + 2.hours)).to have_attributes(outcome: :failed)
      expect(deliver(at: now + 3.hours)).to have_attributes(outcome: :gave_up, trouble?: true)
      expect(logged.last).to match([ :info, "report.skipped", hash_including(reason: "gave_up", attempt: 3) ])
      expect(DailyReport.sole).to have_attributes(status: "failed", attempts: described_class::MAX_ATTEMPTS)
    end

    it "is sent by a later call of the same day after the server refused it, with the content it has" do
      transport_raises(Errno::ECONNREFUSED.new("connect(2) for smtp.example.com port 587"))
      deliver
      allow_any_instance_of(Mail::TestMailer).to receive(:deliver!).and_call_original

      expect(deliver(at: now + 1.hour)).to have_attributes(outcome: :sent)
      expect(DailyReport.sole).to have_attributes(status: "sent", attempts: 2, error: nil, period_end: now)
    end

    [ Net::OpenTimeout.new("execution expired"), SocketError.new("getaddrinfo: nodename nor servname provided"), Errno::EHOSTUNREACH.new ].each do |error|
      it "is failed when no connection stood (#{error.class})" do
        transport_raises(error)

        expect(deliver).to have_attributes(outcome: :failed, detail: error.class.name)
      end
    end

    %w[Net::SMTPServerBusy Net::SMTPSyntaxError Net::SMTPFatalError].each do |name|
      it "is failed when the server answered #{name}" do
        transport_raises(smtp_reply(name.constantize, "550 5.1.1 <owner@example.com>: Recipient address rejected"))

        expect(deliver).to have_attributes(outcome: :failed, detail: name)
      end
    end

    it "is unknown when it broke off after it began, and is not tried again by itself" do
      transport_raises(Net::ReadTimeout.new)

      expect(deliver).to have_attributes(outcome: :unknown, detail: "Net::ReadTimeout", trouble?: true)
      expect(DailyReport.sole).to have_attributes(status: "unknown", attempts: 1)

      expect(deliver(at: now + 1.hour)).to have_attributes(outcome: :not_again, trouble?: true)
      expect(logged.last).to match([ :info, "report.skipped", hash_including(reason: "unknown") ])
      expect(DailyReport.sole.attempts).to eq(1)
    end

    it "is unknown when its process died during the delivery" do
      DailyReport.create!(day: Date.new(2026, 12, 13), period_start: now - 1.day, period_end: now - 1.hour, content: { "version" => 1 },
                          status: "sending", attempts: 1)

      expect(deliver).to have_attributes(outcome: :not_again, built: false)
      expect(DailyReport.sole).to have_attributes(status: "unknown", attempts: 1)
      expect(deliveries).to be_empty
      expect(logged).to include([ :error, "report.unknown", hash_including(reason: "left_sending") ])
    end

    it "is sent again when a person says so, if its outcome is unknown, and never once it was sent" do
      transport_raises(Errno::ECONNRESET.new)
      deliver
      allow_any_instance_of(Mail::TestMailer).to receive(:deliver!).and_call_original

      expect(deliver(at: now + 1.hour, again: true)).to have_attributes(outcome: :sent)
      expect(DailyReport.sole).to have_attributes(status: "sent", attempts: 2)
      expect(deliver(at: now + 2.hours, again: true)).to have_attributes(outcome: :already_sent)
      expect(deliveries.size).to eq(1)
    end

    it "keeps no address in the row or in any log line" do
      transport_raises(smtp_reply(Net::SMTPFatalError, "554 5.7.1 <Owner@Example.com>: relay denied for owner@example.com, shop and Shopify"))

      deliver

      error = DailyReport.sole.error
      expect(error).to eq("class" => "Net::SMTPFatalError", "message" => "554 5.7.1 <[address]>: relay denied for [address], [address] and Shopify")
      expect(logged.to_s).not_to include("@")
      expect(logged.to_s).not_to match(/owner/i)
      expect(logged).to include([ :warn, "report.failed", { day: "2026-12-13", status: "failed", attempt: 1, recipients: 2, error: "Net::SMTPFatalError" } ])
    end
  end

  it "does nothing while another delivery holds the lock" do
    other_session do |connection|
      connection.exec("SELECT pg_advisory_lock(#{Reports::Daily::Lock::NAMESPACE}, #{Reports::Daily::Lock::KEY})")

      expect(deliver).to have_attributes(outcome: :locked, report: nil, trouble?: false)
    end

    expect(DailyReport.count).to eq(0)
    expect(deliveries).to be_empty
    expect(logged).to eq([ [ :info, "report.skipped", { reason: "locked" } ] ])
  end

  it "never delivers inside a transaction" do
    expect { DailyReport.transaction { deliver } }.to raise_error(described_class::InTransaction)

    expect(deliveries).to be_empty
  end

  it "counts a template that breaks as no attempt" do
    DailyReport.create!(day: Date.new(2026, 12, 13), period_start: now - 1.day, period_end: now - 1.hour,
                        content: { "version" => 1, "period" => { "start" => "not a time", "end" => "never" } })

    expect { deliver }.to raise_error(ActionView::Template::Error)
    expect(DailyReport.sole).to have_attributes(status: "built", attempts: 0)
    expect(deliveries).to be_empty
  end

  describe "the day and the period" do
    it "takes the day in the business time zone, around midnight in Berlin" do
      # 23:59 and 00:00 in Berlin.
      deliver(at: Time.utc(2026, 12, 13, 22, 59))
      deliver(at: Time.utc(2026, 12, 13, 23, 0))

      expect(DailyReport.order(:day).pluck(:day)).to eq([ Date.new(2026, 12, 13), Date.new(2026, 12, 14) ])
      expect(DailyReport.find_by(day: Date.new(2026, 12, 14)).period_start).to eq(Time.utc(2026, 12, 13, 22, 59))
    end

    it "begins where the previous report's period ended, after a day without one too; the first covers 24 hours" do
      deliver(to: [])
      deliver(at: now + 2.days, to: [])

      first, second = DailyReport.order(:day).to_a
      expect(first.period_start).to eq(now - 24.hours)
      expect(second).to have_attributes(day: Date.new(2026, 12, 15), period_start: first.period_end, period_end: now + 2.days)
    end

    it "never sends the report of an earlier day" do
      transport_raises(Net::ReadTimeout.new)
      deliver
      allow_any_instance_of(Mail::TestMailer).to receive(:deliver!).and_call_original

      deliver(at: now + 1.day)

      expect(DailyReport.order(:day).pluck(:day, :status)).to eq([ [ Date.new(2026, 12, 13), "unknown" ], [ Date.new(2026, 12, 14), "sent" ] ])
      expect(deliveries.size).to eq(1)
      expect(DailyReport.find_by(day: Date.new(2026, 12, 14)).content["problems"]["previous_report"]).to include("day" => "2026-12-13", "status" => "unknown")
    end
  end

  describe "the mark before the delivery" do
    self.use_transactional_tests = false

    after { DailyReport.delete_all }

    it "is committed before the message leaves, so that another session sees a delivery began" do
      seen = nil
      allow_any_instance_of(Mail::TestMailer).to receive(:deliver!) do
        other_session { |connection| seen = connection.exec("SELECT status, attempts FROM daily_reports").to_a }
      end

      deliver

      expect(seen).to eq([ { "status" => "sending", "attempts" => "1" } ])
      expect(DailyReport.sole.status).to eq("sent")
    end
  end
end
