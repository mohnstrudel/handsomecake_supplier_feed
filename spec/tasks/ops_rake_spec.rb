require "rails_helper"
require "open3"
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

  # A scheduled run of every entry the guide lists, recent enough: the
  # daily run is seen by its jobs' rows.
  def scheduled_runs(supplier, sync_started: 20.minutes.ago)
    create(:sync_run, supplier: supplier, trigger: "scheduler", mode: "incremental", started_at: sync_started, finished_at: sync_started + 48.seconds)
    daily_jobs
    ImportRun.create!(
      stage: "dry_run", status: "done", trigger: "scheduler", started_at: 30.minutes.ago, finished_at: 25.minutes.ago, batch_limit: 10,
      counts: { "listings_new" => 3, "products_again" => 1, "dry_runs_create" => 2, "ai_requests" => 7 }, ai_cost_usd: BigDecimal("0.0421")
    )
  end

  # The daily run's jobs of a day, each done: begun at its time, or a few
  # minutes ago where that is still ahead, unless started says when.
  def daily_jobs(day: FeedSettings.business_day, started: nil)
    schedule = Daily::Schedule.new(day: day)
    Daily::Schedule::JOBS.each do |job|
      begun = started || [ schedule.due_at(job), 5.minutes.ago ].min
      DailyJobRun.create!(day: day, job: job, status: "done", attempts: 1, due_at: schedule.due_at(job), started_at: begun, finished_at: begun + 1.minute)
    end
  end

  describe "the verdict" do
    it "says that stage 1 is not ready with nothing set, and what is missing" do
      output = check

      expect(line(output, "Stage 1 (dry_run)")).to match(
        /\A!!  Stage 1 \(dry_run\)\s+not ready\. Missing: Active suppliers, SHOPIFY_SHOP_DOMAIN, SHOPIFY_CLIENT_ID, SHOPIFY_CLIENT_SECRET, SEAL_API_TOKEN, OPENAI_API_KEY, IMPORT_AI_ENABLED, AI_VISION_MODEL, AI_CONTENT_MODEL, AI_CLASSIFICATION_MODEL, AI_VARIANT_MODEL, AI_FALLBACK_MODEL, IMPORT_AUTOMATION_SINCE, suppliers:sync \(every hour\)\z/
      )
      expect(line(output, "SEAL_API_TOKEN")).to match(/\A!!  SEAL_API_TOKEN\s+not set: a pre-order, whose instalment plan belongs to Seal, gets no dry run\z/)
      expect(line(output, "suppliers:sync (every hour)")).to match(/never run by the Scheduler: the entry is missing, or the app is new\z/)
      expect(output).to include(
        "1. Set SHOPIFY_SHOP_DOMAIN, SHOPIFY_CLIENT_ID, SHOPIFY_CLIENT_SECRET, SEAL_API_TOKEN, OPENAI_API_KEY, each from where it is issued: " \
        "heroku config:set SHOPIFY_SHOP_DOMAIN=<value> SHOPIFY_CLIENT_ID=<value> SHOPIFY_CLIENT_SECRET=<value> SEAL_API_TOKEN=<value> OPENAI_API_KEY=<value> (step 1).",
        "2. Run heroku run bin/rails db:seed: it creates the FNC supplier row and copies the model prices",
        "3. Run heroku run bin/rails images:check PRODUCT=<supplier product ID> once",
        "4. Add or repair the Scheduler entries suppliers:sync (every hour) (step 5).",
        "5. Save the settings of stage 1 on the settings page (/admin/settings), or set them on the app: heroku config:set IMPORT_AI_ENABLED=true IMPORT_AUTOMATION_SINCE=<YYYY-MM-DD> (step 6)."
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
        "2. Add the Scheduler entry bin/rails imports:automate (every hour at :30) if it is not there, then set the stage on the settings page (/admin/settings), or on the app: heroku config:set IMPORT_AUTOMATION=dry_run (steps 5 and 6).",
        "3. Run it once by hand and read what it prints: heroku run bin/rails imports:automate (step 7)."
      )
    end

    it "lists the later stages, and names a value that is not a stage of this version" do
      output = check("IMPORT_AUTOMATION" => "publish")

      expect(line(output, "IMPORT_AUTOMATION")).to match(/\A!!  IMPORT_AUTOMATION\s+publish: not a stage of this version \(off, dry_run, drafts, activate\), so it counts as off\z/)
      expect(line(output, "Stage 2 (drafts)")).to match(/\A--  Stage 2 \(drafts\)\s+not ready\. Missing: .*IMPORT_AUTOMATION_SHOP\z/)
      expect(line(output, "Stage 3 (activate)")).to match(/\A--  Stage 3 \(activate\)\s+not ready\. Missing: .*IMPORT_AUTOMATION_SHOP\z/)
    end

    # #28: stage 2 needs what stage 1 needs, the shop named, no stop and no
    # missing scope; the shop's domain is never printed.
    describe "stage 2" do
      let(:supplier) { create(:fnc_supplier) }

      it "is ready to be switched on once stage 1 is and the shop is named, and says what it waits for otherwise" do
        seed_ai_prices
        scheduled_runs(supplier)

        output = check(stage_one)
        expect(line(output, "IMPORT_AUTOMATION_SHOP")).to match(/\A--  IMPORT_AUTOMATION_SHOP\s+not set: stage 2 creates no draft\z/)
        expect(line(output, "Stage 2 (drafts)")).to match(/\A--  Stage 2 \(drafts\)\s+not ready\. Missing: IMPORT_AUTOMATION_SHOP\z/)
        expect(line(output, "IMPORT_AUTOMATION_DRAFTS_PER_RUN")).to match(/\Aok  IMPORT_AUTOMATION_DRAFTS_PER_RUN\s+3 \(default\)\z/)
        expect(line(output, "IMPORT_AUTOMATION_DRAFTS_PER_DAY")).to match(/\Aok  IMPORT_AUTOMATION_DRAFTS_PER_DAY\s+10 \(default\)\z/)
        expect(line(output, "IMPORT_AUTOMATION_MODEL_VARIANTS")).to match(/\A--  IMPORT_AUTOMATION_MODEL_VARIANTS\s+off \(default\): a product whose edition or colour a model named, or whose letters it explained from the photos, waits for a person\z/)

        output = check(stage_one.merge("IMPORT_AUTOMATION_SHOP" => "https://another-shop.myshopify.com/"))
        expect(line(output, "IMPORT_AUTOMATION_SHOP")).to match(/\A--  IMPORT_AUTOMATION_SHOP\s+names another shop: stage 2 creates no draft\z/)
        expect(output).not_to include("another-shop")

        output = check(stage_one.merge("IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP, "IMPORT_AUTOMATION_DRAFTS_PER_RUN" => "1", "IMPORT_AUTOMATION_DRAFTS_PER_DAY" => "1"))
        expect(line(output, "IMPORT_AUTOMATION_SHOP")).to match(/\Aok  IMPORT_AUTOMATION_SHOP\s+names the configured shop\z/)
        expect(line(output, "Stage 2 (drafts)")).to match(/\Aok  Stage 2 \(drafts\)\s+ready to be switched on: the owner's word, then IMPORT_AUTOMATION=drafts/)
        expect(line(output, "IMPORT_AUTOMATION_DRAFTS_PER_RUN")).to match(/1 \(Heroku\)\z/)
        expect(output.lines.grep(/IMPORT_AUTOMATION_SHOP/).join).not_to include(ShopifyHelpers::SHOP)
      end

      # #121: the distance of side products, through the readers of the dashboard and the report.
      describe "the side products" do
        let(:directory) { Franchises::Directory.new }
        let(:side) { create(:franchise, name: "Side Story") }
        # A stage that creates drafts, with what a creation needs.
        let(:creating) { stage_one.merge("IMPORT_AUTOMATION" => "drafts", "IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP, "IMPORT_AUTOMATION_SINCE" => "2000-01-01") }

        def waited(ago)
          prepared = create(:prepared_product, franchise: side, state: "ready", eligibility: "eligible")
          run = ImportRun.create!(stage: "drafts", status: "done", trigger: "cli", started_at: 30.days.ago, finished_at: 30.days.ago, batch_limit: 1)
          DraftWait.create!(prepared_product: prepared, import_run: run, waiting_since: ago.ago)
          prepared
        end

        it "says that no distance is kept while no franchise is main, with no number of the sorting" do
          create_list(:franchise, 2)

          expect(line(check(stage_one), "Side products")).to match(/\A--  Side products\s+no distance is kept: no franchise is sorted as main \(page "Franchises"\)\z/)
        end

        it "names what waited out all the same: it is a person's whatever the rule does now" do
          waited(15.days)

          expect(line(check(stage_one), "Side products")).to end_with(
            "no distance is kept: no franchise is sorted as main (page \"Franchises\"); " \
            "1 waited 14 days and is a person's to decide (open the list from the dashboard, \"Side products that waited 14 days\")"
          )
        end

        it "says the rule and its numbers once a franchise is main: who waits, what waited out, what is not sorted" do
          directory.set_standing(create(:franchise, name: "Main Saga"), "main", by: "owner@example.com")
          directory.set_standing(side, "side", by: "owner@example.com")
          create_list(:franchise, 2)
          waited(15.days)
          waited(20.days)
          waited(13.days)
          # A side product went out an hour ago, and one candidate waits for its turn.
          gone = create(:prepared_product, franchise: side)
          ShopProduct.create!(prepared_product: gone, shopify_product_id: "gid://shopify/Product/51", origin: "created", linked_by: "owner@example.com", created_at: 1.hour.ago)
          candidate = create(:prepared_product, supplier_product: create(:product, :published, first_seen_at: 1.day.ago), franchise: side, state: "ready", eligibility: "eligible")
          create(:prepared_variant, prepared_product: candidate)
          candidate.shop_pushes.create!(dry_run: true, status: "planned", action: "create", started_by: Imports::Automation::BY, finished_at: 1.minute.ago,
                                        steps: [ { "name" => "create_product", "status" => "planned", "operation" => "CreateProduct" } ])

          expect(line(check(creating), "Side products")).to match(
            /\Aok  Side products\s+one after 3 main products, or a day after the last side one; 1 waiting for its turn; 2 waited 14 days and are a person's to decide \(open the list from the dashboard, "Side products that waited 14 days"\); 2 franchises not sorted \(page "Franchises"\)\z/
          )
        end

        it "counts nothing where nothing waits and every franchise is sorted" do
          directory.set_standing(side, "main", by: "owner@example.com")

          expect(line(check(creating), "Side products")).to end_with("0 waiting for their turn; none waited 14 days; 0 franchises not sorted (page \"Franchises\")")

          create(:franchise)
          expect(line(check(creating), "Side products")).to end_with("; 1 franchise not sorted (page \"Franchises\")")
        end

        it "says why the run creates no products instead of who waits for a turn, in the words of the page \"Franchises\"" do
          directory.set_standing(side, "main", by: "owner@example.com")
          turn = ->(env) { line(check(env), "Side products")[/last side one; (.*?); none waited 14 days/, 1] }

          resting = "the scheduled run creates no products by itself now: "
          expect(turn.call(stage_one)).to eq("#{resting}its stage creates none")
          expect(turn.call(creating.merge("IMPORT_AUTOMATION_SHOP" => nil))).to eq("#{resting}no shop is named for its writes")
          expect(turn.call(creating.merge("IMPORT_AUTOMATION_SINCE" => nil))).to eq("#{resting}the first day of new listings is not set")
          stop = AutomationStop.stop!(by: "owner@example.com")
          expect(turn.call(creating)).to eq("#{resting}an administrator stopped its writes")
          stop.release!(by: "owner@example.com")
          expect(turn.call(creating)).to eq("0 waiting for their turn")
        end

        it "names the row of the dashboard that opens the list, as the dashboard has it" do
          waited(15.days)
          page = Admin::DashboardController.new.tap { |controller| controller.request = ActionDispatch::TestRequest.create }.view_context
          rows = page.attention_rows(Admin::CatalogNumbers.new, Admin::ShopNumbers.new)
          row = rows.detect { |found| found.path.end_with?("draft=side_waited_out") }

          expect(line(check(stage_one), "Side products")).to include("(open the list from the dashboard, \"#{row.label}\")")
        end
      end

      it "is on in the stage drafts, and a stop, a missing scope or an unknown attempt is a !!" do
        seed_ai_prices
        scheduled_runs(supplier)
        released = stage_one.merge("IMPORT_AUTOMATION" => "drafts", "IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP)

        output = check(released)
        expect(line(output, "IMPORT_AUTOMATION")).to match(/\Aok  IMPORT_AUTOMATION\s+drafts: stage 2 is on\z/)
        expect(line(output, "Stage 1 (dry_run)")).to match(/ready: it is on, and the Scheduler runs it\z/)
        expect(line(output, "Stage 2 (drafts)")).to match(/\Aok  Stage 2 \(drafts\)\s+on: it creates drafts, at most 3 a run and 10 a business day\z/)
        expect(line(output, "Drafts today")).to match(/0 of 10 attempted\z/)
        expect(line(output, "Last draft")).to match(/none attempted yet\z/)

        AutomationStop.stop!(by: "owner@example.com")
        prepared = create(:prepared_product)
        preview = prepared.shop_pushes.create!(dry_run: true, status: "planned", started_by: Imports::Automation::BY, steps: [], finished_at: 1.hour.ago,
                                               problems: [ { "code" => "scopes_missing", "detail" => "write_products", "blocks" => false } ])
        ScheduledDraft.create!(prepared_product: prepared, import_run: ImportRun.last, preview: preview, shop_domain: ShopifyHelpers::SHOP,
                               started_at: 50.minutes.ago, status: "unknown", finished_at: 10.minutes.ago)

        output = check(released)
        expect(line(output, "Drafts stop")).to match(/\A!!  Drafts stop\s+in force since .*: no draft is created until an administrator releases it\z/)
        expect(line(output, "Scopes for a write")).to match(/\A!!  Scopes for a write\s+a dry run of the last day noted scopes_missing/)
        expect(line(output, "Last draft")).to match(/\A!!  Last draft\s+prepared product #{prepared.id}, unknown, begun/)
        expect(line(output, "Drafts not known")).to match(/prepared product #{prepared.id}: the process stopped during the write/)
        expect(line(output, "Stage 2 (drafts)")).to match(/\A!!  Stage 2 \(drafts\)\s+not ready\. Missing: Drafts stop, Scopes for a write: it creates no draft\z/)
        expect(output).not_to include("owner@example.com")
      end
    end

    # #29 (owner, 2026-12-17): stage 3 needs what stage 2 needs; its
    # attempts and the rollback are named, the shop's domain never.
    describe "stage 3" do
      let(:supplier) { create(:fnc_supplier) }

      it "is ready to be switched on once stage 2 runs, is on in the stage activate, and a stop or an unknown attempt is a !!" do
        # At noon: the example's rows are minutes and hours old, and at night that is another business day.
        travel_to(Time.current.noon)
        seed_ai_prices
        scheduled_runs(supplier)
        named = stage_one.merge("IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP)

        output = check(named)
        expect(line(output, "Stage 3 (activate)")).to match(/\A--  Stage 3 \(activate\)\s+ready to be switched on once stage 2 runs: the owner's word, then IMPORT_AUTOMATION=activate/)
        expect(line(output, "IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS")).to match(/\Aok  IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS\s+48 h \(default\)\z/)
        expect(line(output, "IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN")).to match(/\Aok  IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN\s+3 \(default\)\z/)
        expect(line(output, "IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY")).to match(/\Aok  IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY\s+10 \(default\)\z/)
        expect(output).not_to include("Rollback")
        expect(line(check(named.merge("IMPORT_AUTOMATION" => "drafts")), "Stage 3 (activate)")).to match(/\Aok  Stage 3 \(activate\)\s+ready to be switched on: the owner's word/)

        released = named.merge("IMPORT_AUTOMATION" => "activate", "IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN" => "1", "IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY" => "1")
        output = check(released)
        expect(line(output, "IMPORT_AUTOMATION")).to match(/\Aok  IMPORT_AUTOMATION\s+activate: stage 3 is on \(and stage 2 with it\)\z/)
        expect(line(output, "Stage 1 (dry_run)")).to match(/ready: it is on, and the Scheduler runs it\z/)
        expect(line(output, "Stage 2 (drafts)")).to match(/\Aok  Stage 2 \(drafts\)\s+on: it creates drafts/)
        expect(line(output, "Stage 3 (activate)")).to match(/\Aok  Stage 3 \(activate\)\s+on: it activates the drafts it created itself once they are 48 hours old, at most 1 a run and 1 a business day\z/)
        expect(line(output, "Activations today")).to match(/0 of 1 attempted\z/)
        expect(line(output, "Last activation")).to match(/none attempted yet\z/)
        expect(line(output, "Rollback")).to match(/\A--  Rollback\s+a release before #29 reads the stage activate as off; set it to drafts first\z/)

        AutomationStop.stop!(by: "owner@example.com")
        prepared = create(:prepared_product)
        preview = prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "activate", started_by: Imports::Automation::BY, steps: [], finished_at: 1.hour.ago)
        ScheduledActivation.create!(prepared_product: prepared, import_run: ImportRun.last, preview: preview, shop_domain: ShopifyHelpers::SHOP,
                                    started_at: 50.minutes.ago, status: "unknown", finished_at: 10.minutes.ago)

        output = check(released)
        expect(line(output, "Last activation")).to match(/\A!!  Last activation\s+prepared product #{prepared.id}, unknown, begun/)
        expect(line(output, "Activations not known")).to match(/prepared product #{prepared.id}: the process stopped during the write/)
        expect(line(output, "Activations today")).to match(/1 of 1 attempted\z/)
        expect(line(output, "Stage 3 (activate)")).to match(/\A!!  Stage 3 \(activate\)\s+not ready\. Missing: Drafts stop: it activates no draft\z/)
        expect(output).not_to include("owner@example.com")
        expect(output.lines.grep(/activat|Stage 3|Rollback/i).join).not_to include(ShopifyHelpers::SHOP)
      end
    end
  end

  # #30: the stock by itself needs what stage 1 needs, the shop named and
  # no stop; a product in doubt is named.
  describe "the stock by itself" do
    let(:supplier) { create(:fnc_supplier) }

    it "is off, ready to be switched on, on, or not ready, and names the products in doubt" do
      seed_ai_prices
      scheduled_runs(supplier)

      output = check(stage_one)
      expect(line(output, "IMPORT_AUTOMATION_STOCK")).to match(/\A--  IMPORT_AUTOMATION_STOCK\s+off \(default\): the scheduled run writes no stock\z/)
      expect(line(output, "IMPORT_AUTOMATION_STOCK_PER_RUN")).to match(/\Aok  IMPORT_AUTOMATION_STOCK_PER_RUN\s+10 \(default\)\z/)
      expect(line(output, "IMPORT_AUTOMATION_STOCK_PER_DAY")).to match(/\Aok  IMPORT_AUTOMATION_STOCK_PER_DAY\s+40 \(default\)\z/)
      expect(line(output, "Stock by itself")).to match(/\A--  Stock by itself\s+off; not ready\. Missing: Shop for the stock\z/)

      named = stage_one.merge("IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP)
      expect(line(check(named), "Stock by itself")).to match(/\Aok  Stock by itself\s+off; ready to be switched on: the owner's word, then IMPORT_AUTOMATION_STOCK=true/)

      output = check(named.merge("IMPORT_AUTOMATION_STOCK" => "true"))
      expect(line(output, "IMPORT_AUTOMATION_STOCK")).to match(/\Aok  IMPORT_AUTOMATION_STOCK\s+on: the scheduled run keeps the stock by itself, and sets goods that arrived to "Released in China"\z/)
      expect(line(output, "Released in China")).to match(/\A--  Released in China\s+the shop's warehouse locations .* are not among the entries read last: none is set\z/)
      store_place_entries
      output = check(named.merge("IMPORT_AUTOMATION_STOCK" => "true"))
      expect(line(output, "Stock by itself")).to start_with("ok")
      expect(line(output, "Released in China")).to match(/\Aok  Released in China\s+0 would be set now, 0 to be read first, 0 written alone today\z/)
      expect(line(output, "Stock by itself")).to match(/\Aok  Stock by itself\s+on: it keeps the stock, at most 10 products a run and 40 a business day, a cut to 0 not counted\z/)
      expect(line(output, "Stock writes today")).to match(/0 of 40 counted \(0 attempted, cuts to 0 included\)\z/)

      AutomationStop.stop!(by: "owner@example.com")
      prepared = stocked_product(origin: "created", managed: true, listing: { availability: "out_of_stock" })
      variant = prepared.shop_variants.sole
      preview = prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "maintain", started_by: Imports::Automation::BY, finished_at: 20.minutes.ago,
                                             steps: [ { "name" => "stock", "status" => "planned", "about" => { "from" => 2, "to" => 0 },
                                                        "variables" => { "input" => { "quantities" => [ { "inventoryItemId" => variant.inventory_item_id } ] } } } ])
      ScheduledMaintenance.create!(prepared_product: prepared, import_run: ImportRun.last, preview: preview, shop_domain: ShopifyHelpers::SHOP, lowers: true,
                                   started_at: 20.minutes.ago, status: "unknown", finished_at: 15.minutes.ago)
      shop_stated(variant, 1, at: 10.minutes.ago)

      output = check(named.merge("IMPORT_AUTOMATION_STOCK" => "true"))
      expect(line(output, "Writes stop (stock)")).to match(/\A!!  Writes stop \(stock\)\s+in force since .*: no stock is written until an administrator releases it\z/)
      expect(line(output, "Stock in doubt")).to match(/\A!!  Stock in doubt\s+prepared product #{prepared.id}: a stock write of the scheduled run failed/)
      expect(line(output, "Stock by itself")).to match(/\A!!  Stock by itself\s+not ready\. Missing: Writes stop \(stock\): it writes no stock\z/)
      expect(output.lines.grep(/stock/i).join).not_to include(ShopifyHelpers::SHOP, "owner@example.com")
    end
  end

  # The prices, by themselves (#30, part 2): off by default, and nothing without the stock's switch.
  describe "the prices by themselves" do
    let(:supplier) { create(:fnc_supplier) }

    it "are off, ready to be switched on, on, or not ready, and name the products in doubt" do
      seed_ai_prices
      scheduled_runs(supplier)
      stock = stage_one.merge("IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP, "IMPORT_AUTOMATION_STOCK" => "true")

      output = check(stage_one)
      expect(line(output, "IMPORT_AUTOMATION_PRICES")).to match(/\A--  IMPORT_AUTOMATION_PRICES\s+off \(default\): the scheduled run writes no price and no discount\z/)
      expect(line(output, "Prices by themselves")).to match(/\A--  Prices by themselves\s+off; not ready\. Missing: .*IMPORT_AUTOMATION_STOCK=true\z/)
      expect(line(check(stock), "Prices by themselves")).to match(/\Aok  Prices by themselves\s+off; ready to be switched on: the owner's word, then IMPORT_AUTOMATION_PRICES=true/)

      output = check(stage_one.merge("IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP, "IMPORT_AUTOMATION_PRICES" => "true"))
      expect(line(output, "IMPORT_AUTOMATION_PRICES")).to match(/\A!!  IMPORT_AUTOMATION_PRICES\s+on, but IMPORT_AUTOMATION_STOCK is off: no price is written\z/)
      expect(line(output, "Prices by themselves")).to match(/\A!!  .*it writes no price\z/)

      prepared = stocked_product(origin: "created", managed: true)
      push = lambda do |dry_run, **attributes|
        prepared.shop_pushes.create!(dry_run: dry_run, action: "maintain", started_by: Imports::Automation::BY, finished_at: 20.minutes.ago, created_at: 20.minutes.ago, **attributes)
      end
      ScheduledMaintenance.create!(prepared_product: prepared, import_run: ImportRun.last, preview: push.call(true, status: "planned"), shop_domain: ShopifyHelpers::SHOP, lowers: false, prices_only: true,
                                   shop_push: push.call(false, status: "incomplete", problems: [ { "code" => "differs_after_write", "detail" => "x", "blocks" => false } ]),
                                   started_at: 2.seconds.ago, status: "incomplete", finished_at: 1.second.ago) # Today's, also right after midnight.

      output = check(stock.merge("IMPORT_AUTOMATION_PRICES" => "true"))
      expect(line(output, "IMPORT_AUTOMATION_PRICES")).to match(/\Aok  IMPORT_AUTOMATION_PRICES\s+on: the scheduled run writes prices that rose/)
      expect(line(output, "Prices by themselves")).to match(/\Aok  Prices by themselves\s+on: it writes the prices, at most 10 products a run and 40 a business day, counted apart from the stock, the end of a discount not counted\z/)
      expect(line(output, "Price writes today")).to match(/1 of 40 counted \(1 attempted, ends of discounts included\)\z/)
      expect(line(output, "Prices in doubt")).to match(/\A!!  Prices in doubt\s+prepared product #{prepared.id}: a price write/)
      # And nothing of the stock.
      expect(line(output, "Stock writes today")).to match(/0 of 40 counted \(0 attempted/)
      expect(output).not_to include("Stock in doubt")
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

    it "takes one missed hourly run for chance, and the daily run by a day's interval" do
      create(:sync_run, supplier: supplier, trigger: "scheduler", mode: "incremental", started_at: 2.hours.ago - 10.minutes)
      create(:sync_run, supplier: supplier, trigger: "scheduler", mode: "refresh", started_at: 49.hours.ago)
      create(:sync_run, supplier: supplier, trigger: "cli", mode: "refresh", started_at: 1.hour.ago)
      daily_jobs(started: 49.hours.ago, day: FeedSettings.business_day - 2)

      output = check

      expect(line(output, "suppliers:sync (every hour)")).to start_with("ok")
      expect(line(output, "daily:run (every hour)")).to match(/\A!!  daily:run \(every hour\)\s+last job begun .*\(49 h ago\): longer ago than 48 h 15 min, so the entry is missing or failing\z/)
      expect(line(output, "Old daily entries")).to be_nil
      expect(Ops::Check.too_old_after(1.hour)).to eq(2.hours + 15.minutes)

      daily_jobs(started: 3.hours.ago)
      expect(line(check, "daily:run (every hour)")).to match(/\Aok  daily:run \(every hour\)\s+last job begun .*\(3 h ago\); the day's jobs are under Daily run\z/)
    end

    it "names the entries the daily run replaced that still run from the Scheduler, told apart by what their runs record" do
      create(:sync_run, supplier: supplier, trigger: "scheduler", mode: "refresh", options: { "product_ids" => [ 1 ], "detail_limit" => 1 }, started_at: 3.hours.ago)
      create(:sync_run, supplier: supplier, trigger: "scheduler", mode: "retry", status: "blocked", started_at: 2.hours.ago)
      create(:sync_run, supplier: supplier, trigger: "scheduler", mode: "refresh", started_at: 26.hours.ago)
      create(:sync_run, supplier: supplier, trigger: "daily", mode: "refresh", started_at: 1.hour.ago)
      create(:sync_run, supplier: supplier, trigger: "admin", mode: "incremental", started_at: 5.minutes.ago)

      output = check

      expect(line(output, "Old daily entries")).to match(
        /\A!!  Old daily entries\s+suppliers:retry_failed \(last .*\(2 h ago\)\), stock:check_suppliers \(last .*\(3 h ago\)\), suppliers:refresh_existing \(last .*\(26 h ago\)\): started by the Scheduler, although the daily run does this now; remove it \(step 5\)\z/
      )
      expect(line(output, "Needs a look")).to include("Old daily entries")
      expect(line(output, "suppliers:sync (every hour)")).to match(/\A!!  .*never run by the Scheduler: the entry is missing, or the app is new\z/)
      %w[suppliers:refresh_existing stock:check_suppliers suppliers:retry_failed stock:reconcile stock:status report:send].each do |command|
        expect(output).not_to match(/^(ok|!!|--)  #{command} \(/)
      end
    end
  end

  # #114, part 2: an unfinished walk of the catalogue, which the hourly
  # suppliers:sync reads on.
  describe "the catalogue walk" do
    let(:supplier) { create(:fnc_supplier) }

    it "has no line without an unfinished walk" do
      create(:catalog_walk, :complete, supplier: supplier)
      create(:catalog_walk, :stopped, supplier: supplier)

      expect(check).not_to include("Catalogue walk")
    end

    it "shows an open walk that moved within a day" do
      create(:catalog_walk, supplier: supplier, started_at: 30.hours.ago, last_read_at: 23.hours.ago, pages_read: 120)

      expect(line(check, "Catalogue walk (fnc)")).to match(/\Aok  Catalogue walk \(fnc\)\s+open, 120 pages read, last moved \d{4}-\d\d-\d\d \d\d:\d\d UTC \(23 h ago\)\z/)
    end

    it "names an open walk that has not moved for a day, by its last page or its start, with the class of its last error" do
      walk = create(:catalog_walk, supplier: supplier, started_at: 3.days.ago, last_read_at: 25.hours.ago, pages_read: 1, last_error: "Http::RateLimitedError", last_error_at: 2.hours.ago)

      output = check
      expect(line(output, "Catalogue walk (fnc)")).to match(
        /\A!!  Catalogue walk \(fnc\)\s+open, 1 page read, last moved .* \(25 h ago\): longer ago than 24 h, so nothing reads it on; last error Http::RateLimitedError \(suppliers:catalogue says where it stands\)\z/
      )
      expect(line(output, "Needs a look")).to include("Catalogue walk (fnc)")

      walk.update!(last_read_at: nil, started_at: 25.hours.ago, pages_read: 0, last_error: nil)
      expect(line(check, "Catalogue walk (fnc)")).to match(/\A!!  .*open, 0 pages read, last moved .*\(25 h ago\): longer ago than 24 h, so nothing reads it on \(suppliers/)
      walk.update!(started_at: 23.hours.ago)
      expect(line(check, "Catalogue walk (fnc)")).to start_with("ok")
    end

    it "names a blocked walk, and that a person resumes it" do
      create(:catalog_walk, :blocked, supplier: supplier, blocked_at: 3.hours.ago, started_at: 5.hours.ago)

      expect(line(check, "Catalogue walk (fnc)")).to match(
        /\A!!  Catalogue walk \(fnc\)\s+blocked since .* \(3 h ago\); last error Http::BlockedError: nothing is read until a person resumes it \(suppliers:catalogue, RESUME=yes\)\z/
      )
    end

    it "does not make stage 1 wait" do
      seed_ai_prices
      scheduled_runs(supplier)
      create(:catalog_walk, :blocked, supplier: supplier)

      expect(line(check(stage_one), "Stage 1 (dry_run)")).to match(/\Aok  Stage 1/)
    end

    it "shows nobody's name" do
      create(:catalog_walk, supplier: supplier, started_by: "somebody-who-started", started_at: 2.days.ago)

      expect(check).not_to include("somebody")
    end
  end

  # #110: the listings behind the kept stock whose last answer was "not
  # found" and that do not count as gone yet.
  describe "the listings that were not found" do
    let(:supplier) { create(:fnc_supplier) }

    def not_found_listing(asked)
      listing = create(:product, :published, supplier: supplier, consecutive_not_found: 1, consecutive_failures: 1, last_attempted_at: asked,
                                             not_found_counted_at: asked, last_error: { "class" => "Http::NotFoundError", "status" => 404 })
      kept = create(:prepared_variant, prepared_product: create(:prepared_product, supplier_product: listing))
      kept.sources.create!(product_variant: create(:product_variant, product: listing), role: "base")
      link = kept.prepared_product.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{listing.id}", origin: "created", linked_by: "owner@example.com")
      link.shop_variants.create!(
        prepared_variant: kept, shopify_variant_id: "gid://shopify/ProductVariant/#{listing.id}", inventory_item_id: "gid://shopify/InventoryItem/#{listing.id}",
        basis: "created", location_id: "gid://shopify/Location/11", managed_since: 1.week.ago, managed_by: "owner@example.com", purchases_count_from: 1.week.ago.to_date
      )
      listing
    end

    it "has no line while none is open, says where one stands, and names a problem where more than five are open at once" do
      # At noon: the example's rows are hours old, and at night that is another business day.
      travel_to(Time.current.noon)
      expect(line(check, "not_found")).to be_nil

      listings = [ not_found_listing(5.hours.ago) ]

      expect(line(check, "not_found")).to match(
        /\Aok  not_found\s+fnc: 1 listing behind the stock answered "not found": read again 4 hours after the last answer that counted \(1 due\), 0 of 10 further readings today\z/
      )

      listings += Array.new(5) { not_found_listing(1.hour.ago) }
      output = check

      expect(line(output, "not_found")).to match(
        /\A!!  not_found\s+fnc: 6 listings behind the stock answered "not found"; more than 5 were open at once today, which points to an outage or a change at the supplier: none is read again today, each is read once a day as before\z/
      )
      expect(line(output, "Needs a look")).to include("not_found")
      expect(a_request(:any, //)).not_to have_been_made
      listings.each { |listing| expect(output).not_to include(listing.source_url) }
      # The check reads: what it found is the daily run's to remember.
      expect(supplier.reload.not_found_held_at).to be_nil
    end

    it "names the problem of many at once also where the supplier refused, and a refusal alone as no problem of its own here" do
      create(:sync_run, supplier: supplier, mode: "incremental", trigger: "scheduler", status: "blocked", started_at: 2.hours.ago, finished_at: 2.hours.ago)
      listings = [ not_found_listing(5.hours.ago) ]

      expect(line(check, "not_found")).to match(/\Aok  not_found\s+fnc: 1 listing behind the stock answered "not found"; the supplier refused a synchronisation: /)

      listings += Array.new(5) { not_found_listing(1.hour.ago) }

      expect(listings.size).to eq(Stock::NotFoundCheck::MANY + 1)
      expect(line(check, "not_found")).to match(/\A!!  not_found\s+fnc: 6 listings behind the stock answered "not found"; more than 5 were open at once today/)
    end

    it "names it for the rest of the business day once the daily run found it, also with fewer open" do
      not_found_listing(5.hours.ago)
      supplier.update_columns(not_found_held_at: FeedSettings.business_time_zone.now.beginning_of_day, not_found_held_open: 6)

      expect(line(check, "not_found")).to match(/\A!!  not_found\s+fnc: 1 listing behind the stock answered "not found"; more than 5 were open at once today/)

      supplier.update_columns(not_found_held_at: FeedSettings.business_time_zone.now.beginning_of_day - 1.second)

      expect(line(check, "not_found")).to start_with("ok  not_found")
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
      expect(line(output, "daily:run (every hour)")).to match(/\A!!  daily:run \(every hour\)\s+no job begun yet: the entry is missing, or the app is new\z/)
      expect(line(output, "APP_HOST")).to match(/not set: host authorization is off \(recommended in production\), and links in mails point to localhost\z/)
      expect(output).to include(
        "--  For the daily report (#23), not for stage 1: the SMTP settings (SMTP_ADDRESS, SMTP_USERNAME, SMTP_PASSWORD), MAIL_FROM, REPORT_TO, " \
        "and the Scheduler entry bin/rails daily:run (every hour at :30) (section 15)."
      )
      expect(line(output, "Needs a look").to_s).not_to include("report")
    end

    it "counts the valid recipients without showing one, and says when a report was sent" do
      report(Date.current, status: "sent", attempts: 1, sent_at: 1.hour.ago, recipients: 2)

      output = check(mail_on)

      expect(line(output, "REPORT_TO")).to match(/\Aok  REPORT_TO\s+set\z/)
      expect(line(output, "Report recipients")).to match(/\Aok  Report recipients\s+2 valid addresses\z/)
      expect(line(output, "Last daily report")).to match(/\Aok  Last daily report\s+#{Date.current.iso8601}: sent at .* \(1 h ago\) to 2 recipients\z/)
      # Not an address of REPORT_TO (the line "Owners" of #76 names the word "owner" alone).
      expect(output).not_to match(/owner@|shop@|no address/i)
      expect(output).not_to include("For the daily report")
    end

    it "names a REPORT_TO without a valid address" do
      output = check("REPORT_TO" => "qwxzjk, zjkqwx@")

      expect(line(output, "REPORT_TO")).to match(/\Aok  REPORT_TO\s+set\z/)
      expect(line(output, "Report recipients")).to match(/\A!!  Report recipients\s+none of its entries is an address: the daily report is stored, not sent\z/)
      expect(line(output, "Needs a look")).to include("Report recipients")
      expect(output).not_to match(/qwxzjk|zjkqwx/)
    end

    it "says that the mailer can use the address in MAIL_FROM, and shows no part of it" do
      [ "qwxzjk@zjkqwx.example", "Qwxzjk <qwxzjk@zjkqwx.example>", '"Qwxzjk, Zjkqwx" <qwxzjk@zjkqwx.example>' ].each do |value|
        output = check(mail_on.merge("MAIL_FROM" => value))

        expect(line(output, "MAIL_FROM")).to match(/\Aok  MAIL_FROM\s+set\z/)
        expect(line(output, "Sender address")).to match(/\Aok  Sender address\s+one valid address\z/)
        expect(output).not_to match(/qwxzjk|zjkqwx/i)
      end
    end

    {
      '"Qwxzjk <qwxzjk@zjkqwx.example>"' => "there are quotes around the whole value, take them out (Heroku's dashboard keeps them)",
      "'qwxzjk@zjkqwx.example'" => "there are quotes around the whole value, take them out (Heroku's dashboard keeps them)",
      "“qwxzjk@zjkqwx.example”" => "there are quotes around the whole value, take them out (Heroku's dashboard keeps them)",
      "Qwxzjk" => "it has no @",
      "qwxzjk@zjkqwx.example, zjkqwx@zjkqwx.example" => "more than one is read from it, enter one (a name with a comma needs quotes around the name)",
      "Qwxzjk, Zjkqwx <qwxzjk@zjkqwx.example>" => "more than one is read from it, enter one (a name with a comma needs quotes around the name)",
      "Dr. Qwxzjk, Zjkqwx <qwxzjk@zjkqwx.example>" => "more than one is read from it, enter one (a name with a comma needs quotes around the name)",
      "Dr. Qwxzjk, Zjkqwx" => "it has no @",
      "Qwxzjk: Zjkqwx <qwxzjk@zjkqwx.example>" => "enter an address, or a name and an address in angle brackets; a name with a comma or a colon needs quotes around it",
      "qwxzjk@" => "enter an address, or a name and an address in angle brackets; a name with a comma or a colon needs quotes around it",
      "Qwxzjk <qwxzjk@zjkqwx.example" => "enter an address, or a name and an address in angle brackets; a name with a comma or a colon needs quotes around it"
    }.each do |value, fault|
      it "names the fault of the MAIL_FROM #{value.inspect}, and shows no part of it" do
        output = check(mail_on.merge("MAIL_FROM" => value))

        expect(line(output, "MAIL_FROM")).to match(/\Aok  MAIL_FROM\s+set\z/)
        expect(line(output, "Sender address")).to match(/\A!!  Sender address\s+MAIL_FROM holds no address the mailer can use: #{Regexp.escape(fault)}\z/)
        expect(line(output, "Needs a look")).to include("Sender address")
        expect(output).to match(/For the daily report \(#23\), not for stage 1: .*MAIL_FROM/)
        expect(output).not_to match(/qwxzjk|zjkqwx/i)
      end
    end

    # The mail gem comes with Action Mailer, which this process has loaded once
    # a mailer was used and `bin/rails ops:check` has not.
    it "reads the sender in a process of its own as well" do
      env = { "RAILS_ENV" => "test", "SMTP_ADDRESS" => "smtp.example.com", "MAIL_FROM" => "qwxzjk@zjkqwx.example" }
      output, status = Open3.capture2e(env, RbConfig.ruby, "bin/rails", "ops:check", chdir: Rails.root.to_s)

      expect(status).to be_success
      expect(line(output, "Sender address")).to match(/\Aok  Sender address\s+one valid address\z/)
    end

    it "judges the sender in effect: the page's before Heroku's, and none where nothing is set" do
      expect(line(check, "Sender address")).to be_nil

      save_setting("MAIL_FROM", "Qwxzjk <qwxzjk@zjkqwx.example>")
      expect(line(check("MAIL_FROM" => '"qwxzjk@zjkqwx.example"'), "Sender address")).to match(/\Aok  Sender address\s+one valid address\z/)

      Setting.where(key: "MAIL_FROM").update_all(value: "Qwxzjk")
      output = check("MAIL_FROM" => "zjkqwx@zjkqwx.example")
      expect(line(output, "Sender address")).to match(/\A!!  Sender address\s+the saved value is no longer accepted: the default sender is used\z/)
      expect(output).not_to match(/qwxzjk|zjkqwx/i)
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
      # At noon: the example's rows are minutes and hours old, and at night that is another business day.
      travel_to(Time.current.noon)
      report(Date.current - 3, not_sent_reason: "no_recipient", created_at: 3.days.ago)

      without = check
      expect(line(without, "Last daily report")).to match(/\A--|\Aok/)
      expect(line(without, "Last daily report")).to match(/#{(Date.current - 3).iso8601}: stored, not sent: no recipient\z/)

      output = check(mail_on)
      expect(line(output, "Last daily report")).to match(
        /\A!!  Last daily report\s+#{(Date.current - 3).iso8601}: stored, not sent: no recipient; none since, although mail and its recipients are set: is the Scheduler entry there\?\z/
      )
      expect(output).to include("--  For the daily report (#23), not for stage 1: the Scheduler entry bin/rails daily:run (every hour at :30) (section 15).")

      report(Date.current - 1, status: "sent", attempts: 1, sent_at: 1.day.ago, recipients: 2)
      expect(line(check(mail_on), "Last daily report")).to start_with("ok")
    end
  end

  describe "the daily run" do
    let(:berlin) { ActiveSupport::TimeZone["Europe/Berlin"] }
    let(:day) { Date.new(2027, 1, 15) }

    def at(local, on: day) = berlin.parse("#{on.iso8601} #{local}")

    def job(name, status, due:, begun: nil, ended: nil, on: day, **attributes)
      DailyJobRun.create!(day: on, job: name, status: status, due_at: at(due, on: on), attempts: begun ? 1 : 0, started_at: begun && at(begun, on: on),
                          finished_at: ended && at(ended, on: on), **attributes)
    end

    it "shows the report's time in the shop's zone and in UTC today, and each job of the day with its time, state and counts" do
      job("stock_listings", "done", due: "03:30", begun: "03:30", ended: "03:52",
          summary: { "runs" => 1, "read" => 38, "updated" => 2, "unchanged" => 35, "failed" => 1, "requests" => 120, "deferred" => 0, "skipped" => 0 })
      job("listings", "waiting", due: "03:30", begun: "03:52", attempts: 0,
          summary: { "runs" => 1, "read" => 4, "updated" => 0, "unchanged" => 4, "failed" => 0, "requests" => 12, "deferred" => 11, "skipped" => 0 })
      job("shop_stock", "not_configured", due: "05:30", begun: "05:30", ended: "05:30")

      output = travel_to(at("06:00")) { check }

      expect(line(output, "REPORT_TIME")).to match(/\Aok  REPORT_TIME\s+06:30 Europe\/Berlin, 05:30 UTC today \(default\)\z/)
      expect(line(output, "DAILY_MAX_RUNTIME_SECONDS")).to match(/\Aok  DAILY_MAX_RUNTIME_SECONDS\s+1500 s \(default\)\z/)
      expect(line(output, "stock_listings")).to match(
        /\Aok  stock_listings\s+due 03:30 \(02:30 UTC\): done, began 2027-01-15 02:30 UTC \(2 h 30 min ago\), read=38 updated=2 unchanged=35 failed=1 requests=120\z/
      )
      expect(line(output, "listings")).to match(
        /\Aok  listings\s+due 03:30 \(02:30 UTC\): waiting, began 2027-01-15 02:52 UTC \(2 h 8 min ago\), read=4 updated=0 unchanged=4 failed=0 requests=12; 11 left for the next tick\z/
      )
      expect(line(output, "shop_stock")).to match(/\A--  shop_stock\s+due 05:30 \(04:30 UTC\): not configured, began .*, the shop's settings are missing \(docs\/SHOPIFY.md\)\z/)
      expect(line(output, "report")).to match(/\Aok  report\s+due 06:30 \(05:30 UTC\): not yet\z/)
      expect(line(output, "Stage 1 (dry_run)").to_s).not_to include("listings")
    end

    it "says what REPORT_TIME is in UTC today, summer and winter, and that 06:30 is used for one that is not a time" do
      travel_to(at("12:00", on: Date.new(2027, 7, 15))) do
        expect(line(check, "REPORT_TIME")).to match(/\Aok  REPORT_TIME\s+06:30 Europe\/Berlin, 04:30 UTC today \(default\)\z/)
        expect(line(check("REPORT_TIME" => "7:15"), "REPORT_TIME")).to match(/\Aok  REPORT_TIME\s+07:15 Europe\/Berlin, 05:15 UTC today \(Heroku\)\z/)
        expect(line(check("REPORT_TIME" => "02:30"), "REPORT_TIME")).to match(
          /\A!!  REPORT_TIME\s+set to 02:30: not a time from 03:00 to 23:30, so 06:30 Europe\/Berlin, 04:30 UTC today is used\z/
        )
        expect(line(check("DAILY_MAX_RUNTIME_SECONDS" => "9000"), "DAILY_MAX_RUNTIME_SECONDS")).to match(/\A!!  .*set to 9000: in effect 3000 s \(60 to 3000\)\z/)
      end
    end

    it "says when the report began more than five minutes after its time" do
      job("report", "done", due: "06:30", begun: "06:41", ended: "06:41", summary: { "outcome" => "sent", "recipients" => 2 })

      output = travel_to(at("08:00")) { check }

      expect(line(output, "report")).to match(
        /\A!!  report\s+due 06:30 \(05:30 UTC\): done, began 2027-01-15 05:41 UTC \(1 h 19 min ago\), sent to 2 recipients; it began 11 min after its time: the Scheduler entry runs at another minute than :30, or a tick was skipped\z/
      )
      expect(line(output, "Needs a look")).to include("report")

      DailyJobRun.where(job: "report").update_all(started_at: at("06:34"), finished_at: at("06:34"))
      expect(line(travel_to(at("08:00")) { check }, "report")).to start_with("ok  report")
    end

    it "marks a job that failed or was refused, never as a need of stage 1" do
      job("listings", "blocked", due: "03:30", begun: "03:30", ended: "03:31",
          error: { "class" => "Http::BlockedError", "message" => "The supplier refused (HTTP 403): the daily run reads nothing more today." })
      job("shop_stock", "failed", due: "05:30", begun: "05:30", ended: "05:30", error: { "class" => "Shopify::Error", "message" => "The shop did not answer." })

      output = travel_to(at("06:00")) { check }

      expect(line(output, "listings")).to match(/\A!!  listings\s+due 03:30 .*: blocked, began .*, Http::BlockedError: The supplier refused \(HTTP 403\): the daily run reads nothing more today\.\z/)
      expect(line(output, "shop_stock")).to match(/\A!!  shop_stock\s+due 05:30 .*: failed, began .*, attempt 1 of 3, the next tick tries again: Shopify::Error: The shop did not answer\.\z/)
      expect(line(output, "Stage 1 (dry_run)").to_s).not_to include("shop_stock")
      expect(line(output, "Needs a look")).to include("listings, shop_stock")
    end

    it "shows a job that is running with when it began" do
      job("listings", "running", due: "03:30", begun: "03:30", summary: { "runs" => 1, "read" => 4, "requests" => 12 })

      output = travel_to(at("03:45")) { check }

      expect(line(output, "listings")).to match(/\Aok  listings\s+due 03:30 \(02:30 UTC\): running, began 2027-01-15 02:30 UTC \(15 min ago\)\z/)
      expect(line(output, "stock_listings")).to match(/\Aok  stock_listings\s+due 03:30 \(02:30 UTC\): the next tick begins it\z/)
      expect(line(output, "daily:run (every hour)")).to match(/\Aok  .*\(15 min ago\)/)
    end

    it "names a job no tick began although it is due, once the daily run ran on this app before" do
      travel_to(at("09:00")) do
        expect(line(check, "listings")).to match(/\A--  listings\s+due 03:30 \(02:30 UTC\): not begun, and the daily run has begun no job on this app before\z/)

        job("listings", "done", due: "03:30", begun: "03:30", ended: "03:40", on: day - 1)
        output = check

        expect(line(output, "listings")).to match(/\A!!  listings\s+due 03:30 \(02:30 UTC\): no tick has begun it since: is the Scheduler entry bin\/rails daily:run there\?\z/)
        expect(line(output, "report")).to match(/\A!!  report\s+due 06:30 \(05:30 UTC\): no tick has begun it since/)
      end
      travel_to(at("04:00")) { expect(line(check, "listings")).to match(/\Aok  listings\s+due 03:30 \(02:30 UTC\): the next tick begins it\z/) }
    end
  end

  describe "successor listings" do
    # Approved photos of a product in the shop; prints: how many of them have a visual fingerprint.
    def photos_in_shop(count, prints:)
      prepared = create(:prepared_product)
      prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{5000 + prepared.id}", origin: "existing", linked_by: "owner@example.com")
      create_list(:prepared_image, count, prepared_product: prepared).first(prints).each do |image|
        image.update!(visual_hash: FakeWorkspace.fingerprint(image.sha256).to_s)
      end
    end

    it "says whether the import joins a successor listing by itself" do
      expect(line(check, "IMPORT_JOIN_SUCCESSORS")).to match(/\A--  IMPORT_JOIN_SUCCESSORS\s+off \(default\): successor listings are proposed, and a person joins them\z/)
      expect(line(check("IMPORT_JOIN_SUCCESSORS" => "true"), "IMPORT_JOIN_SUCCESSORS"))
        .to match(/\Aok  IMPORT_JOIN_SUCCESSORS\s+on: a preparation joins a successor listing by itself where the rule and the evidence agree\z/)
    end

    it "counts the approved photos of products in the shop that have a visual fingerprint, and names the task for the rest" do
      expect(line(check, "Visual fingerprints")).to match(/\A--  Visual fingerprints\s+no approved photo of a product in the shop yet\z/)

      photos_in_shop(3, prints: 1)
      create(:prepared_image, status: "manual_review", reviewed_status: "manual_review")
      output = check

      expect(line(output, "Visual fingerprints")).to match(
        /\A--  Visual fingerprints\s+1 of 3 approved photos of products in the shop have one: bin\/rails imports:fingerprints makes the rest; identical files are found without them\z/
      )
      expect(output).to include("For successor listings (#20), not for stage 1: bin/rails imports:fingerprints, again with AFTER until nothing is left (2 photos lack a visual fingerprint).")

      PreparedImage.where(visual_hash: nil, status: "approved").find_each { |image| image.update!(visual_hash: FakeWorkspace.fingerprint(image.sha256).to_s) }
      output = check
      expect(line(output, "Visual fingerprints")).to match(/\Aok  Visual fingerprints\s+all 3 approved photos of products in the shop have one\z/)
      expect(output).not_to include("imports:fingerprints, again")
    end
  end

  # Whether StoreMate is read over its API, when it was last asked and what came of it (#21).
  describe "StoreMate" do
    let(:label) { "Last reading of StoreMate" }
    let(:api) { StoremateApiHelpers::API_ENV }

    def verdict(output) = line(output, "Needs a look").to_s

    it "is off, asks for nothing and needs no look, whatever is missing" do
      output = check

      expect(line(output, "STOREMATE_READING")).to match(/\A--  STOREMATE_READING\s+off \(default\): StoreMate is not asked\z/)
      expect(line(output, "STOREMATE_API_TOKEN")).to match(/\A--  STOREMATE_API_TOKEN\s+not set: StoreMate is not asked\z/)
      expect(line(output, "STOREMATE_API_HOST")).to match(/\A--  STOREMATE_API_HOST\s+not set: StoreMate is not asked\z/)
      expect(line(output, label)).to match(/\A--  #{label}\s+none yet: bin\/rails storemate:read makes one/)
      expect(verdict(output)).not_to include("STOREMATE", label)
    end

    it "names what is missing once it is on, and shows neither the token nor the host" do
      output = check("STOREMATE_READING" => "true")
      expect(verdict(output)).to include("STOREMATE_API_TOKEN", "STOREMATE_API_HOST", label)

      output = check(api)
      expect(line(output, "STOREMATE_API_TOKEN")).to match(/\Aok  STOREMATE_API_TOKEN\s+set\z/)
      expect(line(output, "STOREMATE_API_HOST")).to match(/\Aok  STOREMATE_API_HOST\s+set \(Heroku\)\z/)
      expect(output).not_to include(api["STOREMATE_API_HOST"], api["STOREMATE_API_TOKEN"])

      expect(line(check(api.merge("STOREMATE_API_HOST" => "10.0.0.7")), "STOREMATE_API_HOST")).to match(/\A!!  .*set, but not a public host name: StoreMate is not asked\z/)
    end

    it "says when the last reading was and what it had" do
      travel_to(Time.utc(2026, 12, 30, 10, 20)) { read_storemate(api_answer(failed_sales_count: 2, sales: [ api_sale ])) }

      travel_to(Time.utc(2026, 12, 30, 13, 20)) do
        expect(line(check(api), label)).to match(/\Aok  #{label}\s+2026-12-30 10:20 UTC.*, 1 units of 1 purchases, sales known until 2026-12-30 10:15 UTC, orders it could not load: 2\z/)
      end
      travel_to(Time.utc(2026, 12, 30, 13, 21)) do
        output = check(api)
        expect(line(output, label)).to match(/\A!!  .*: longer ago than 3 h, so the Scheduler entry is missing or failing\z/)
        expect(verdict(output)).to include(label)
      end
      travel_to(Time.utc(2027, 1, 5)) { expect(verdict(check)).not_to include(label) }
    end

    it "says why the last one was refused, and which good one stands" do
      travel_to(Time.utc(2026, 12, 30, 10, 20)) { read_storemate({ status: 401, body: "" }) }
      travel_to(Time.utc(2026, 12, 30, 10, 21)) do
        expect(line(check(api), label)).to match(/\A!!  .*refused: StoreMate refused the token \(HTTP 401\)\. It was not tried again\. There is no good one yet\z/)
      end
      travel_to(Time.utc(2026, 12, 30, 11, 20)) { read_storemate(api_answer(shopify_sales_synced_at: nil)) }
      travel_to(Time.utc(2026, 12, 30, 12, 20)) { read_storemate({ status: 500, body: "" }) }
      travel_to(Time.utc(2026, 12, 30, 12, 21)) do
        expect(line(check(api), label)).to match(/2026-12-30 12:20 UTC.*, refused: StoreMate answered HTTP 500\. The last good one 2026-12-30 11:20 UTC.*, 1 units of 1 purchases, not stated until when sales are known/)
      end
    end

    it "says which source counts, what is wrong with it, and that a reading waits" do
      chosen = api.merge("STOREMATE_SOURCE" => "api")
      source = ->(env) { line(check(env), "STOREMATE_SOURCE") }
      at = Time.utc(2026, 12, 30, 10, 20)
      travel_to(at) do
        expect(source.(api)).to match(/\Aok  STOREMATE_SOURCE\s+upload \(default\): proposals and stock files rest on the export a person uploaded\z/)
        expect(source.(chosen)).to match(/\A!!  .*rest on the readings, and there is no good reading\z/)
        read_storemate(api_answer)
        expect(source.(chosen)).to match(/\Aok  .*api \(Heroku\): proposals and stock files rest on the last good reading\z/)
        expect(source.(chosen.merge("STOREMATE_READING" => "false"))).to match(/\A!!  .*STOREMATE_READING is off/)
        expect(line(check(chosen), "Waiting reading of StoreMate")).to be_nil
      end
      travel_to(at + 24.hours) { expect(source.(chosen)).to match(/\A!!  .*StoreMate knew the sales until 2026-12-30 10:15 UTC.*, longer than a day ago\z/) }
      travel_to(at + 25.hours) do
        read_storemate(api_answer(units: Array.new(3) { |index| api_unit(101 + index) }))
        output = check(chosen)
        expect(line(output, "Waiting reading of StoreMate")).to match(/\A!!  .*read 2026-12-31 11:20 UTC.*, far from the one before it: a person answers on the page "Purchases"\z/)
        expect(verdict(output)).to include("Waiting reading of StoreMate", "STOREMATE_SOURCE")
        # The one that waits was a good answer all the same.
        expect(line(output, label)).to start_with("ok  ")
      end
    end

    # The counts are only shown: a difference is no fault, a count that stands still is one.
    it "says how many variants differ, are in doubt or have no count, and marks a count that stands still" do
      counts = "Own units by StoreMate"
      travel_to(clock("9:20")) do
        expect(line(check(api), counts)).to match(/\A--  #{counts}\s+the import keeps the stock of no variant\z/)
        decide_warehouses
        create(:fnc_supplier)
        fewer, doubt, late = %w[made-up-orrin made-up-tavi made-up-mira].map { |sku| storemate_variant(sku: sku) }
        expect(line(check, counts)).to match(/\A--  .*none of the 3 variants the import keeps is counted yet\z/)
        expect(line(check(api), counts)).to match(/\A!!  .*none of the 3 .* counted them in the last 3 h\z/)

        [ fewer, doubt ].each { |variant| shop_says(variant, 3, since: clock("7:30")) }
        shop_says(late, 3, since: clock("9:10"))
        counted({ units: [ *storemate_has(fewer, free: 2)[:units], *storemate_has(doubt, free: 3, undecided: 1)[:units] ] }, s: clock("8:55"))
      end
      travel_to(clock("12:20")) { expect(line(check(api), counts)).to match(/\Aok  .*counted last 2026-12-21 09:20 UTC.*: of 3 variants the import keeps, 1 differ from what it counts itself, 1 are in doubt, 1 have no count; only shown\z/) }
      travel_to(clock("12:21")) { expect(verdict(check(api))).to include(counts) }
    end
  end

  describe "the settings (#76)" do
    it "names the source of each value: the page, Heroku or the default" do
      save_setting("STOCK_CHECK_BATCH_SIZE", "40")
      save_setting("APP_HOST", "feed.example.com")

      output = check("IMPORT_AUTOMATION_LIMIT" => "20", "APP_HOST" => "old.example.com", "STOCK_CHECK_BATCH_SIZE" => "80")

      expect(line(output, "STOCK_CHECK_BATCH_SIZE")).to match(/\Aok  STOCK_CHECK_BATCH_SIZE\s+40 \(page\)\z/)
      expect(line(output, "IMPORT_AUTOMATION_LIMIT")).to match(/\Aok  IMPORT_AUTOMATION_LIMIT\s+20 \(Heroku\)\z/)
      expect(line(output, "STOCK_CHECK_AFTER_HOURS")).to match(/\Aok  STOCK_CHECK_AFTER_HOURS\s+\d+ h \(default\)\z/)
      expect(line(output, "APP_HOST")).to match(/\Aok  APP_HOST\s+feed\.example\.com \(page\)\z/)
      expect(line(output, "Sources")).to match(/\Aok  Sources\s+2 saved on the settings page, 1 from Heroku, \d+ at their default \(of 90\)\z/)
      expect(line(output, "Overridden in Heroku")).to match(/\A--  Overridden in Heroku\s+APP_HOST, STOCK_CHECK_BATCH_SIZE: a value saved on the page holds; the config vars can be removed\z/)
      expect(line(output, "Read at the start")).to match(/\Aok  Read at the start\s+outside production the process settings come from the environment\z/)
    end

    it "says where a saved value is no longer accepted, and that its default holds, not Heroku's value" do
      store_setting_row("STOCK_CHECK_BATCH_SIZE", "999")
      store_setting_row("BUSINESS_TIME_ZONE", "Mars/Olympus")

      output = check("STOCK_CHECK_BATCH_SIZE" => "80", "BUSINESS_TIME_ZONE" => "Asia/Tokyo")

      expect(line(output, "STOCK_CHECK_BATCH_SIZE")).to match(/\A!!  STOCK_CHECK_BATCH_SIZE\s+the saved value is no longer accepted: in effect \d+ \(default, 1 to 500\)\z/)
      expect(line(output, "BUSINESS_TIME_ZONE")).to match(%r{\Aok  BUSINESS_TIME_ZONE\s+Europe/Berlin \(default: the saved value is no longer accepted\)\z})
      expect(line(output, "Saved values")).to match(
        /\A!!  Saved values\s+(STOCK_CHECK_BATCH_SIZE, BUSINESS_TIME_ZONE|BUSINESS_TIME_ZONE, STOCK_CHECK_BATCH_SIZE): no longer accepted, so each one's default holds, not Heroku's value; save a valid one\z/
      )
      expect(output).not_to include("Mars", "Tokyo")
      expect(line(output, "Needs a look")).to include("STOCK_CHECK_BATCH_SIZE", "Saved values")
    end

    it "marks the Heroku values the page would not accept, by name only" do
      output = check("SYNC_MAX_PAGES" => "45", "SCRAPER_CONTACT" => "http://contact.example.com/(me)", "RAILS_LOG_LEVEL" => "debug")

      expect(line(output, "Heroku values")).to match(/\A--  Heroku values\s+the settings page would not accept SCRAPER_CONTACT, SYNC_MAX_PAGES, RAILS_LOG_LEVEL: each is read as before; save a valid value on the page\z/)
      expect(output).not_to include("contact.example.com")

      expect(line(check, "Heroku values")).to match(/\Aok  Heroku values\s+the settings page would accept each\z/)
    end

    it "counts the owners, names none of them, and says what it means to have none" do
      expect(line(check, "Owners")).to match(/\A--  Owners\s+none: owner switches can be changed in Heroku only \(bin\/rails admin:owner\)\z/)

      create_owner(email: "owner@example.com")
      create_owner(email: "second@example.com")
      create(:admin_user, email: "helper@example.com")
      output = check

      expect(line(output, "Owners")).to match(/\Aok  Owners\s+2\z/)
      expect(output).not_to include("owner@example.com", "second@example.com", "helper@example.com")
    end

    it "shows no personal value saved on the page, as it shows none from Heroku" do
      save_setting("REPORT_TO", "someone@example.com")
      save_setting("MAIL_FROM", "Feed <feed@example.com>")
      save_setting("SCRAPER_CONTACT", "contact@example.com")

      output = check

      expect(output).not_to include("someone@example.com", "feed@example.com", "contact@example.com")
      expect(line(output, "REPORT_TO")).to include("set")
    end

    it "says where Heroku's APP_HOST is set but names no host" do
      expect(line(check("APP_HOST" => " , "), "APP_HOST")).to match(/\A!!  APP_HOST\s+set, but names no host: every request is refused but \/up\z/)
    end

    it "says of a setting read at the start what this process started with, and from where" do
      expect(line(check("RAILS_MAX_THREADS" => "7"), "RAILS_MAX_THREADS")).to match(/\Aok  RAILS_MAX_THREADS\s+7 \(Heroku\)\z/)
      expect(line(check, "RAILS_MAX_THREADS")).to match(/\Aok  RAILS_MAX_THREADS\s+3 \(default\)\z/)
    end

    it "prints no saved secret or personal value either" do
      save_setting("REPORT_TO", "someone-private@example.com")
      save_setting("MAIL_FROM", "Private Sender <sender-private@example.com>")
      save_setting("SCRAPER_CONTACT", "https://private-contact.example.com/bot")

      output = check

      expect(output).not_to include("private")
      expect(line(output, "REPORT_TO")).to match(/\Aok  REPORT_TO\s+set\z/)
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
