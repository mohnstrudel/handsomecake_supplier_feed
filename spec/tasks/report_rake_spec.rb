require "rails_helper"
require "rake"
# The transport is stubbed before Action Mailer may have loaded it.
require "mail"

# report:show prints the daily report and changes nothing; report:send sends
# today's at most once and says in one line what became of it.
RSpec.describe "rake report" do
  # 06:30 in Berlin.
  let(:now) { Time.utc(2026, 12, 13, 5, 30) }
  let(:mail_on) { { "SMTP_ADDRESS" => "smtp.example.com", "REPORT_TO" => "owner@example.com, shop@example.com" } }

  before(:all) do
    Rake.application = Rake::Application.new
    Rails.application.load_tasks
  end

  around { |example| travel_to(now) { example.run } }

  # The output, and the SystemExit the task raised, if any; the environment is as it was afterwards.
  def run_task(name, env = {})
    output = StringIO.new
    original_stdout = $stdout
    $stdout = output
    exit_status = nil
    with_env(env) do
      Rake::Task[name].reenable
      Rake::Task[name].invoke
    rescue SystemExit => e
      exit_status = e.status
    end
    [ output.string, exit_status ]
  ensure
    $stdout = original_stdout
  end

  def stored(day: Date.new(2026, 12, 12), **attributes)
    content = Reports::Daily::Content.new(period_start: now - 48.hours, period_end: now - 24.hours).call
    DailyReport.create!(day: day, period_start: now - 48.hours, period_end: now - 24.hours, content: content, **attributes)
  end

  # Every statement that writes, while the block runs.
  def writes
    written = []
    collect = ->(*, payload) { written << payload[:sql] if payload[:sql].match?(/\A\s*(INSERT|UPDATE|DELETE)\b/i) }
    ActiveSupport::Notifications.subscribed(collect, "sql.active_record") { yield }
    written
  end

  describe "report:show" do
    it "prints a preview of today's report when none is stored, and writes and sends nothing" do
      create(:prepared_product, title: "Elden Ring - Messmer | 1:6 Statue", state: "ready", created_at: now - 1.hour)
      output = nil

      expect(writes { output, = run_task("report:show", mail_on) }).to eq([])

      expect(output).to start_with("Subject: HandsomeCake | FNC-Neuzugänge | 13.12.2026\nNo report is stored for today.")
      expect(output).to include("FNC DAILY REPORT, 13.12.2026", "From 12.12.2026 06:30 to 13.12.2026 06:30 (Europe/Berlin).",
                                "NEW PRODUCTS (1)", "Elden Ring - Messmer | 1:6 Statue")
      expect(DailyReport.count).to eq(0)
      expect(ActionMailer::Base.deliveries).to be_empty
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "prints a preview of what today's report would cover: from the end of the previous one" do
      stored

      output, = run_task("report:show")

      expect(output).to include("From 12.12.2026 06:30 to 13.12.2026 06:30 (Europe/Berlin).")
      expect(DailyReport.count).to eq(1)
    end

    it "prints today's stored report as it was built" do
      report = stored(day: Date.new(2026, 12, 13), status: "sent", attempts: 1, sent_at: now, recipients: 2)
      create(:prepared_product, title: "Taken in afterwards", created_at: now - 1.hour)

      output, = run_task("report:show")

      expect(output).to include("Stored report of 13.12.2026: sent, 1 delivery begun.", "Nothing new since the last report.")
      expect(output).not_to include("Taken in afterwards")
      expect(report.reload.status).to eq("sent")
    end

    it "prints the stored report of a day, or says that none is stored" do
      stored(not_sent_reason: "no_recipient")

      output, status = run_task("report:show", "DAY" => "2026-12-12")
      expect(output).to include("Subject: HandsomeCake | FNC-Neuzugänge | 12.12.2026", "Stored report of 12.12.2026: built, 0 deliveries begun.")
      expect(status).to be_nil

      expect { run_task("report:show", "DAY" => "2026-12-01") }.to output("No report is stored for 2026-12-01.\n").to_stderr
      expect { run_task("report:show", "DAY" => "12.12.2026") }.to output(/DAY is a date: DAY=2026-12-13/).to_stderr
    end

    it "prints a preview of the last HOURS hours, between 1 and 168" do
      output, = run_task("report:show", "HOURS" => "6")

      expect(output).to include("A preview of the last 6 hours, built now: nothing is stored or sent.", "From 13.12.2026 00:30 to 13.12.2026 06:30")
      %w[0 169 six].each do |hours|
        expect { run_task("report:show", "HOURS" => hours) }.to output(/HOURS is a whole number from 1 to 168/).to_stderr
      end
      expect { run_task("report:show", "HOURS" => "6", "DAY" => "2026-12-12") }.to output(/Give DAY or HOURS, not both/).to_stderr
    end

    it "prints the HTML part with FORMAT=html" do
      create(:prepared_product, title: "Reze <b>bold</b>", created_at: now - 1.hour)

      output, = run_task("report:show", "FORMAT" => "html")

      expect(output).to include("<h1>FNC daily report, 13.12.2026</h1>", "Reze &lt;b&gt;bold&lt;/b&gt;")
      expect { run_task("report:show", "FORMAT" => "pdf") }.to output(/FORMAT is html/).to_stderr
    end
  end

  describe "report:send" do
    it "sends today's report once and says so in one line without an address" do
      first, status = run_task("report:send", mail_on)

      expect(first).to eq("Daily report of 13.12.2026 (12.12.2026 06:30 to 13.12.2026 06:30 Europe/Berlin): sent to 2 recipients.\n")
      expect(status).to be_nil
      expect(ActionMailer::Base.deliveries.size).to eq(1)

      again, = run_task("report:send", mail_on)
      expect(again).to eq("Daily report of 13.12.2026 (12.12.2026 06:30 to 13.12.2026 06:30 Europe/Berlin): already sent at 13.12.2026 06:30 to 2 recipients.\n")
      expect(ActionMailer::Base.deliveries.size).to eq(1)
    end

    it "builds and stores the report without a recipient or without mail, and says why it was not sent" do
      output, status = run_task("report:send", "SMTP_ADDRESS" => "smtp.example.com")
      expect(output).to end_with(": built and stored; not sent: REPORT_TO is not set (the settings page).\n")
      expect(status).to be_nil

      output, = run_task("report:send", "SMTP_ADDRESS" => "smtp.example.com", "REPORT_TO" => "owner, nobody@")
      expect(output).to end_with(": stored; not sent: REPORT_TO holds no valid address (the settings page).\n")

      output, = run_task("report:send", "REPORT_TO" => "owner@example.com")
      expect(output).to end_with(": stored; not sent: mail is not configured (SMTP_ADDRESS).\n")
      expect(ActionMailer::Base.deliveries).to be_empty
      expect(DailyReport.sole).to have_attributes(status: "built", not_sent_reason: "mail_not_configured")
    end

    it "ends with status 1 when the server refused the report, and prints no address" do
      allow_any_instance_of(Mail::TestMailer).to receive(:deliver!)
        .and_raise(Net::SMTPAuthenticationError.new(Net::SMTP::Response.new("535", "535 5.7.8 Authentication failed for owner@example.com")))

      output, status = run_task("report:send", mail_on)

      expect(status).to eq(1)
      expect(output).to end_with(": the server refused it or was not reached (Net::SMTPAuthenticationError); attempt 1 of 3, a later call today tries again.\n")
      expect(output).not_to include("@")
    end

    it "ends with status 1 while the outcome of a delivery is unknown, and sends it again only with AGAIN=yes" do
      allow_any_instance_of(Mail::TestMailer).to receive(:deliver!).and_raise(Net::ReadTimeout)
      output, status = run_task("report:send", mail_on)
      expect(output).to end_with(": a delivery broke off after it began (Net::ReadTimeout): it may have arrived; AGAIN=yes sends it again.\n")
      expect(status).to eq(1)

      allow_any_instance_of(Mail::TestMailer).to receive(:deliver!).and_call_original
      output, status = run_task("report:send", mail_on)
      expect(output).to end_with(": the outcome of its delivery is unknown: it may have arrived; AGAIN=yes sends it again.\n")
      expect(status).to eq(1)
      expect(ActionMailer::Base.deliveries).to be_empty

      output, status = run_task("report:send", mail_on.merge("AGAIN" => "yes"))
      expect(output).to end_with(": sent to 2 recipients.\n")
      expect(status).to be_nil
      expect(ActionMailer::Base.deliveries.size).to eq(1)
    end
  end
end
