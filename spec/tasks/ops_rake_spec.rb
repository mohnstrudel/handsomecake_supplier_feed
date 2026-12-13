require "rails_helper"
require "rake"

# ops:check against the test database, with WebMock and no stub: a request
# would raise.
RSpec.describe "rake ops:check" do
  before(:all) do
    Rake.application = Rake::Application.new
    Rails.application.load_tasks
  end

  # What stage 1 needs, as the owner sets it on the app.
  let(:stage_one) do
    {
      "IMPORT_AUTOMATION" => "dry_run", "IMPORT_AUTOMATION_SINCE" => "2026-12-10", "IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY,
      "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_CLIENT_ID" => "client-id", "SHOPIFY_CLIENT_SECRET" => "client-secret", "SEAL_API_TOKEN" => "seal-token"
    }
  end

  # The output; the environment is as it was afterwards (rails_helper's API_TOKEN included).
  def check(env = {})
    output = StringIO.new
    original_stdout = $stdout
    original_env = env.keys.to_h { |key| [ key, ENV[key] ] }
    env.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    $stdout = output
    Rake::Task["ops:check"].reenable
    Rake::Task["ops:check"].invoke
    output.string
  ensure
    $stdout = original_stdout
    original_env&.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  end

  def line(output, label) = output.lines.find { |row| row.match?(/\A(ok|!!|--)  #{Regexp.escape(label)}\s/) }&.chomp

  # A scheduled run of every entry stage 1 needs, recent enough.
  def scheduled_runs(supplier, sync_started: 20.minutes.ago)
    create(:sync_run, supplier: supplier, trigger: "scheduler", mode: "incremental", started_at: sync_started, finished_at: sync_started + 48.seconds)
    create(:sync_run, supplier: supplier, trigger: "scheduler", mode: "refresh", started_at: 5.hours.ago, finished_at: 5.hours.ago + 3.minutes)
    ImportRun.create!(
      stage: "dry_run", status: "done", trigger: "scheduler", started_at: 30.minutes.ago, finished_at: 25.minutes.ago, batch_limit: 10,
      counts: { "listings_new" => 3, "products_again" => 1, "dry_runs_create" => 2, "ai_requests" => 7 }, ai_cost_usd: BigDecimal("0.0421")
    )
  end

  describe "the verdict" do
    it "says that stage 1 is not ready with nothing set, and what is missing" do
      output = check

      expect(line(output, "Stage 1 (dry_run)")).to match(
        /\A!!  Stage 1 \(dry_run\)\s+not ready\. Missing: Active suppliers, SHOPIFY_SHOP_DOMAIN, SHOPIFY_CLIENT_ID, SHOPIFY_CLIENT_SECRET, SEAL_API_TOKEN, OPENAI_API_KEY, IMPORT_AI_ENABLED, AI_VISION_MODEL, AI_CONTENT_MODEL, AI_CLASSIFICATION_MODEL, AI_FALLBACK_MODEL, IMPORT_AUTOMATION_SINCE, suppliers:sync \(every hour\)\z/
      )
      expect(line(output, "SEAL_API_TOKEN")).to match(/\A!!  SEAL_API_TOKEN\s+not set: a pre-order, whose instalment plan belongs to Seal, gets no dry run\z/)
      expect(line(output, "suppliers:sync (every hour)")).to match(/never run by the Scheduler: the entry is missing, or the app is new\z/)
      expect(output).to include(
        "1. Set SHOPIFY_SHOP_DOMAIN, SHOPIFY_CLIENT_ID, SHOPIFY_CLIENT_SECRET, SEAL_API_TOKEN, OPENAI_API_KEY, each from where it is issued: " \
        "heroku config:set SHOPIFY_SHOP_DOMAIN=<value> SHOPIFY_CLIENT_ID=<value> SHOPIFY_CLIENT_SECRET=<value> SEAL_API_TOKEN=<value> OPENAI_API_KEY=<value> (step 1).",
        "2. Run heroku run bin/rails db:seed: it creates the FNC supplier row and copies the model prices",
        "3. Run heroku run bin/rails images:check PRODUCT=<supplier product ID> once",
        "4. Add or repair the Scheduler entries suppliers:sync (every hour) (step 5).",
        "5. Set the settings of stage 1: heroku config:set IMPORT_AI_ENABLED=true IMPORT_AUTOMATION_SINCE=<YYYY-MM-DD> (step 6)."
      )
    end

    it "does not hold stage 1 back for what it does not need: the webhook, mail, jobs, an administrator" do
      supplier = create(:fnc_supplier)
      seed_ai_prices
      scheduled_runs(supplier)

      output = check(stage_one)

      expect(line(output, "Stage 1 (dry_run)")).to match(/\Aok  Stage 1 \(dry_run\)\s+ready: it is on, and the Scheduler runs it\z/)
      expect(line(output, "Needs a look")).to match(/Administrators, Job processes \(not needed for stage 1\)\z/)
      expect(line(output, "SMTP_ADDRESS")).to match(/\A--  SMTP_ADDRESS\s+not set: no mail is sent \(not needed for stage 1/)
      expect(line(output, "Last delivery")).to match(/\A--  Last delivery\s+none yet: .*#30 needs one, stage 1 does not\)\z/)
      expect(output).to include("1. Watch it: heroku logs --tail --process-type scheduler, and /admin/import_runs (step 8).")
    end

    it "says ready with everything set and recent runs, and marks nothing as missing" do
      supplier = create(:fnc_supplier)
      seed_ai_prices
      scheduled_runs(supplier)
      create(:admin_user)
      SolidQueue::Process.create!(kind: "Supervisor(async)", name: "supervisor-1", pid: 4242, hostname: "dyno", last_heartbeat_at: 1.minute.ago)

      output = check(stage_one)

      expect(output.lines.grep(/\A!!/)).to eq([])
      expect(line(output, "Stage 1 (dry_run)")).to match(/ready: it is on, and the Scheduler runs it\z/)
      expect(line(output, "suppliers:sync (every hour)")).to match(/\Aok  suppliers:sync \(every hour\)\s+last succeeded in 48 s, started \d{4}-\d\d-\d\d \d\d:\d\d UTC \(20 min ago\)\z/)
      expect(line(output, "imports:automate (every hour)")).to match(/\Aok  .*last done in 5 min, started .* \(30 min ago\)\z/)
      expect(line(output, "Last run")).to match(/scheduler, done in 5 min, started .*: new 3, again 1, dry runs 2, model calls 7, 0\.0421 USD\z/)
      expect(line(output, "libvips")).to match(/\Aok  libvips\s+\d+\.\d+\.\d+: loads and reads an image here/)
    end

    it "is ready to be switched on when everything is in place but the stage" do
      supplier = create(:fnc_supplier)
      seed_ai_prices
      scheduled_runs(supplier)

      output = check(stage_one.merge("IMPORT_AUTOMATION" => nil))

      expect(line(output, "Stage 1 (dry_run)")).to match(/ready to be switched on: IMPORT_AUTOMATION is off\z/)
      expect(line(output, "IMPORT_AUTOMATION")).to match(/\A--  IMPORT_AUTOMATION\s+off \(default\): the stage is set last/)
      expect(line(output, "imports:automate (every hour)")).to match(/\A--  .*cannot be seen from here while the stage is off/)
      expect(output).to include(
        "1. Run heroku run bin/rails images:check PRODUCT=<supplier product ID> once",
        "2. Add the Scheduler entry bin/rails imports:automate (every hour at :30) if it is not there, then set the stage: heroku config:set IMPORT_AUTOMATION=dry_run (steps 5 and 6).",
        "3. Run it once by hand and read what it prints: heroku run bin/rails imports:automate (step 7)."
      )
    end

    it "lists the later stages, and names a value that is not a stage of this version" do
      output = check("IMPORT_AUTOMATION" => "drafts")

      expect(line(output, "IMPORT_AUTOMATION")).to match(/\A!!  IMPORT_AUTOMATION\s+drafts: not a stage of this version \(off, dry_run\), so it counts as off\z/)
      expect(line(output, "Stage 2 (drafts)")).to match(/\A--  Stage 2 \(drafts\)\s+not a stage of this version \(#28\): IMPORT_AUTOMATION=drafts counts as off\z/)
      expect(line(output, "Stage 3 (activate)")).to match(/\A--  Stage 3 \(activate\)\s+not a stage of this version \(#29\): IMPORT_AUTOMATION=activate counts as off\z/)
    end
  end

  describe "the Scheduler entries" do
    let(:supplier) { create(:fnc_supplier) }

    it "names a scheduled sync that is older than an hourly entry allows" do
      seed_ai_prices
      scheduled_runs(supplier, sync_started: 3.hours.ago)

      output = check(stage_one)

      expect(line(output, "suppliers:sync (every hour)")).to match(
        /\A!!  suppliers:sync \(every hour\)\s+last succeeded in 48 s, started .* \(3 h ago\): longer ago than 2 h 15 min, so the entry is missing or failing\z/
      )
      expect(line(output, "Stage 1 (dry_run)")).to match(/not ready\. Missing: suppliers:sync \(every hour\)\z/)
      expect(output).to include("1. Add or repair the Scheduler entries suppliers:sync (every hour) (step 5).")
    end

    it "takes one missed hourly run for chance, and a daily entry by its own interval" do
      create(:sync_run, supplier: supplier, trigger: "scheduler", mode: "incremental", started_at: 2.hours.ago - 10.minutes)
      create(:sync_run, supplier: supplier, trigger: "scheduler", mode: "refresh", started_at: 49.hours.ago)
      create(:sync_run, supplier: supplier, trigger: "cli", mode: "refresh", started_at: 1.hour.ago)

      output = check

      expect(line(output, "suppliers:sync (every hour)")).to start_with("ok")
      expect(line(output, "suppliers:refresh_existing (every day)")).to match(/\A!!  .*\(49 h ago\): longer ago than 48 h 15 min, so the entry is missing or failing\z/)
      expect(Ops::Check.too_old_after(1.hour)).to eq(2.hours + 15.minutes)
    end

    it "tells the entries apart by what their runs record" do
      create(:sync_run, supplier: supplier, trigger: "scheduler", mode: "refresh", options: { "product_ids" => [ 1 ], "detail_limit" => 1 }, started_at: 3.hours.ago)
      create(:sync_run, supplier: supplier, trigger: "scheduler", mode: "retry", status: "blocked", started_at: 2.hours.ago)
      create(:sync_run, supplier: supplier, trigger: "admin", mode: "incremental", started_at: 5.minutes.ago)

      output = check

      expect(line(output, "stock:check_suppliers (optional)")).to match(/\Aok  .*\(3 h ago\)\z/)
      expect(line(output, "suppliers:refresh_existing (every day)")).to match(/never run by the Scheduler/)
      expect(line(output, "suppliers:retry_failed (optional)")).to match(/\A!!  .*last blocked/)
      expect(line(output, "suppliers:sync (every hour)")).to match(/\A!!  .*never run by the Scheduler: the entry is missing, or the app is new\z/)
    end
  end

  describe "the daily report" do
    let(:mail_on) { { "SMTP_ADDRESS" => "smtp.example.com", "MAIL_FROM" => "feed@example.com", "REPORT_TO" => "owner@example.com, Owner@example.com, shop@example.com, no address" } }

    def report(day, **attributes)
      DailyReport.create!(day: day, period_start: day.in_time_zone(FeedSettings.business_time_zone) - 1.day,
                          period_end: day.in_time_zone(FeedSettings.business_time_zone) + 6.hours, content: { "version" => 1 }, **attributes)
    end

    it "says what it needs before it can be sent, and holds nothing back for it" do
      output = check

      expect(line(output, "REPORT_TO")).to match(/\A--  REPORT_TO\s+not set\z/)
      expect(line(output, "Report recipients")).to match(/\A--  Report recipients\s+none: the daily report is stored, not sent\z/)
      expect(line(output, "Last daily report")).to match(/\A--  Last daily report\s+none stored yet: bin\/rails report:send builds and stores one, also without mail\z/)
      expect(line(output, "report:send (every day)")).to match(/\A--  .*no daily report stored yet: the entry is missing, or the app is new \(not needed for stage 1\)\z/)
      expect(line(output, "APP_HOST")).to match(/not set: host authorization is off \(recommended in production\), and links in mails point to localhost\z/)
      expect(output).to include(
        "--  For the daily report (#23), not for stage 1: the SMTP settings (SMTP_ADDRESS, SMTP_USERNAME, SMTP_PASSWORD), MAIL_FROM, REPORT_TO, " \
        "and the Scheduler entry bin/rails report:send (every day) (section 15)."
      )
      expect(line(output, "Needs a look").to_s).not_to include("report")
    end

    it "counts the valid recipients without showing one, and says when a report was sent" do
      report(Date.current, status: "sent", attempts: 1, sent_at: 1.hour.ago, recipients: 2)

      output = check(mail_on)

      expect(line(output, "REPORT_TO")).to match(/\Aok  REPORT_TO\s+set\z/)
      expect(line(output, "Report recipients")).to match(/\Aok  Report recipients\s+2 valid addresses\z/)
      expect(line(output, "Last daily report")).to match(/\Aok  Last daily report\s+#{Date.current.iso8601}: sent at .* \(1 h ago\) to 2 recipients\z/)
      expect(line(output, "report:send (every day)")).to match(/\Aok  .*last report built .*; whether it was sent is under Mail\z/)
      expect(output).not_to match(/owner|shop@|no address/i)
      expect(output).not_to include("For the daily report")
    end

    it "names a REPORT_TO without a valid address" do
      output = check("REPORT_TO" => "qwxzjk, zjkqwx@")

      expect(line(output, "REPORT_TO")).to match(/\Aok  REPORT_TO\s+set\z/)
      expect(line(output, "Report recipients")).to match(/\A!!  Report recipients\s+none of its entries is an address: the daily report is stored, not sent\z/)
      expect(line(output, "Needs a look")).to include("Report recipients")
      expect(output).not_to match(/qwxzjk|zjkqwx/)
    end

    it "marks a report that was refused or whose delivery is unknown, never as a need of stage 1" do
      supplier = create(:fnc_supplier)
      seed_ai_prices
      scheduled_runs(supplier)
      report(Date.current - 1, status: "failed", attempts: 3, error: { "class" => "Net::SMTPAuthenticationError", "message" => "535 [address]" })

      output = check(stage_one)

      expect(line(output, "Last daily report")).to match(/\A!!  Last daily report\s+#{(Date.current - 1).iso8601}: refused after 3 attempts \(Net::SMTPAuthenticationError\)\z/)
      expect(line(output, "Stage 1 (dry_run)")).to match(/ready: it is on, and the Scheduler runs it\z/)
      expect(line(output, "Needs a look")).to include("Last daily report")

      report(Date.current, status: "unknown", attempts: 1, error: { "class" => "Net::ReadTimeout", "message" => "Net::ReadTimeout" })
      expect(line(check, "Last daily report")).to match(
        /\A!!  Last daily report\s+#{Date.current.iso8601}: the outcome of its delivery is unknown: it may have arrived \(bin\/rails report:send AGAIN=yes sends it again\)\z/
      )
    end

    it "marks a last report older than yesterday only when mail and its recipients are set" do
      report(Date.current - 3, not_sent_reason: "no_recipient", created_at: 3.days.ago)

      without = check
      expect(line(without, "Last daily report")).to match(/\A--|\Aok/)
      expect(line(without, "Last daily report")).to match(/#{(Date.current - 3).iso8601}: stored, not sent: no recipient\z/)
      expect(line(without, "report:send (every day)")).to match(/\A--  .*\(3 days ago\): longer ago than 48 h 15 min, so the entry is missing or failing \(not needed for stage 1\)\z/)

      output = check(mail_on)
      expect(line(output, "Last daily report")).to match(
        /\A!!  Last daily report\s+#{(Date.current - 3).iso8601}: stored, not sent: no recipient; none since, although mail and its recipients are set: is the Scheduler entry there\?\z/
      )
      expect(output).to include("--  For the daily report (#23), not for stage 1: the Scheduler entry bin/rails report:send (every day) (section 15).")

      report(Date.current - 1, status: "sent", attempts: 1, sent_at: 1.day.ago, recipients: 2)
      expect(line(check(mail_on), "Last daily report")).to start_with("ok")
    end
  end

  describe "what it reads" do
    it "prints no secret and nothing personal: no value, no part of one" do
      names = Ops::Check::SECRETS.keys + Ops::Check::PERSONAL.keys
      # Letters that no line of the report is made of, so that any six of a
      # value in a row would be a leak; and a length no line has either.
      values = names.to_h do |name|
        [ name, (Digest::SHA256.hexdigest(name) * 2).chars.map { |digit| "JKQWXZ"[digit.to_i(16) % 6] }.join[0, 73] ]
      end
      supplier = create(:fnc_supplier)
      seed_ai_prices
      scheduled_runs(supplier)

      output = check(stage_one.merge(values).merge("SMTP_ADDRESS" => "smtp.example.com"))

      expect(output).to include("== Mail (not needed for stage 1)")
      expect(output).not_to match(/(?<!\d)73(?!\d)/)
      values.each do |name, value|
        leaks = value.chars.each_cons(6).map(&:join).uniq.select { |part| output.include?(part) }
        expect(leaks).to eq([]), "#{name} appears in the output"
        expect(line(output, name)).to match(/\A(ok|--)  #{name}\s+set(: used instead of the client credentials|, not used)?\z/)
      end
    end

    it "takes every setting the code reads as a credential for a secret" do
      read = Rails.root.glob("{app,config,lib,db}/**/*.{rb,rake,yml}").reject { |path| path.to_s.end_with?("app/services/ops/check.rb") }
                  .flat_map { |path| File.read(path).scan(/"([A-Z][A-Z0-9_]*(?:TOKENS?|SECRET|PASSWORD|API_KEY|KEY_BASE|DATABASE_URL|USERNAME))"/).flatten }

      expect(read.uniq - Ops::Check::SECRETS.keys).to eq([])
      expect(read).to include("SHOPIFY_CLIENT_SECRET", "SEAL_API_TOKEN", "OPENAI_API_KEY", "SMTP_PASSWORD")
    end

    it "sends no request, builds no client that could, and changes nothing" do
      create(:fnc_supplier)
      [ Shopify::Client, Seal::Client, Ai::Client, Http::Client ].each { |client| expect(client).not_to receive(:new) }
      written = []
      collect = ->(*, payload) { written << payload[:sql] if payload[:sql].match?(/\A\s*(INSERT|UPDATE|DELETE)\b/i) }

      output = ActiveSupport::Notifications.subscribed(collect, "sql.active_record") { check(stage_one) }

      expect(output).to include("== Verdict", "== Next steps")
      expect(written).to eq([])
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "says what it could not read and goes on, and always ends with status 0" do
      allow(SolidQueue::Process).to receive(:where).and_raise(ActiveRecord::StatementInvalid, "PG::UndefinedTable: no such table")

      output = nil
      expect { output = check }.not_to raise_error

      expect(output).to match(/^!!  \(this part\)\s+could not be read \(ActiveRecord::StatementInvalid\); the rest was checked$/)
      expect(output).not_to include("no such table")
      expect(output).to include("== Mail (not needed for stage 1)", "== Verdict")
    end
  end
end
