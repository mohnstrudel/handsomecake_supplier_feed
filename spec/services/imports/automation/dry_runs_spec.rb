require "rails_helper"

# The dry runs of the scheduled run: what a push would do, read through the
# path of a person's preview, with queries only, and never in a person's way.
RSpec.describe Imports::Automation::DryRuns do
  include ShopifyHelpers

  let(:supplier) { create(:fnc_supplier) }
  # The start of 2026-12-10 in the business time zone (Europe/Berlin).
  let(:midnight) { Time.utc(2026, 12, 9, 23) }
  let(:released) do
    { "IMPORT_AUTOMATION" => "dry_run", "IMPORT_AUTOMATION_SINCE" => "2026-12-10", "IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY,
      "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN }
  end
  let(:person) { "owner@example.com" }
  let(:seal_base) { "https://app.sealsubscriptions.com/shopify/merchant/api" }

  attr_reader :shop

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  # A listing in stock at the supplier: its product needs no instalment plan, so no Seal.
  def listing(number, **attributes)
    supplier_listing(
      supplier: supplier, original_title: "Elden Ring Statue #{number}", franchise: "Elden Ring", studio: "Studio #{number}",
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", first_seen_at: midnight + number.hours, availability: "in_stock", **attributes
    )
  end

  # Prepared before the run, as a person's run would have done it.
  def ready(number, **attributes) = prepare(listing(number, **attributes)).prepared.tap { |prepared| expect(prepared.state).to eq("ready") }

  # The stand-in shop, with its references read as the operator reads them.
  def open_shop(**options)
    @shop = WritableShop.new(self, **options)
    Shopify::ReferenceSync.call(client: shopify_client)
    shopify_requests.clear
    @shop
  end

  def automate(env = {}) = with_env(released.merge(env)) { Imports::Automation::Run.new(workspaces: import_workspaces).call.run }
  def scheduled = ShopPush.where(started_by: Imports::Automation::BY).order(:id)
  def sent_kinds = shopify_requests.flat_map { |body| Shopify::Document.operations(body["query"]) }.uniq
  def codes(run) = run.notes.map { |note| note["code"] }
  def age(scope, by) = scope.update_all(created_at: by.ago)
  # What the admin interface counts for the ready products (Admin::ShopLinks).
  def listed = Admin::ShopLinks.dry_run_counts(PreparedProduct.in_state("ready")).select { |_filter, count| count.positive? }

  describe "a run that prepared something" do
    it "reads what a push would do for each ready product, with the schedule as who, by queries only" do
      open_shop
      listing(1)
      listing(2)

      run = automate

      expect(run).to have_attributes(status: "done", shop_stop: nil)
      expect(run.counts).to include("listings_new" => 2, "dry_runs_create" => 2, "dry_runs_blocked" => 0, "dry_runs_waiting" => 0, "dry_runs_left" => 0)
      expect(scheduled.pluck(:status, :action, :dry_run, :started_by).uniq).to eq([ [ "planned", "create", true, "scheduled run" ] ])
      expect(scheduled.map(&:prepared_product_id)).to match_array(PreparedProduct.ids)
      # What the dry runs cost the shop: one query to see whether it answers, then per
      # new product the scopes, its SKUs, the shop's products (one page here), and the
      # definition of the entry it would create (its studio, which the shop lacks).
      expect(shopify_operations.tally).to eq("PushScopes" => 3, "ExistingVariants" => 2, "ShopCatalogue" => 2, "PushEntryType" => 2)
      expect(sent_kinds).to eq(%w[query])
      expect(shop.mutations).to be_empty
      expect(ShopProduct.count).to eq(0)
      expect(listed).to eq("would_create" => 2)
    end

    it "makes none again while nothing changed: the next run asks neither the shop nor a model" do
      open_shop
      listing(1)
      automate
      shopify_requests.clear
      requests = openai_requests.size

      run = automate

      expect(run.counts.select { |_name, count| count.positive? }).to be_empty
      expect(shopify_requests).to be_empty
      expect(openai_requests.size).to eq(requests)
      expect(scheduled.count).to eq(1)
    end

    # #76: the stage saved as off on the settings page during the dry runs.
    it "makes no further dry run once the stage was switched off on the settings page" do
      open_shop
      listing(1)
      listing(2)
      owner = create_owner
      allow_any_instance_of(Shopify::Push).to receive(:call).and_wrap_original do |call, *arguments|
        call.call(*arguments).tap { confirmed_save("IMPORT_AUTOMATION", "off", owner: owner) unless Setting.exists?(key: "IMPORT_AUTOMATION") }
      end

      run = automate

      expect(scheduled.count).to eq(1)
      expect(run.counts).to include("listings_new" => 2, "dry_runs_create" => 1, "dry_runs_waiting" => 1)
      expect(codes(run)).to include("stage_off")
      expect(shop.mutations).to be_empty
    end

    it "is not what a write may rest on" do
      open_shop
      listing(1)
      automate
      preview = scheduled.sole

      expect(Shopify::Preview.refusal(preview, preview.prepared_product)).to eq(Shopify::Preview::SCHEDULED)
    end
  end

  describe "when a dry run is due" do
    it "is after a day, after a preparation, a change or a decision, and when the latest push did not read the product" do
      open_shop
      prepared = ready(1)
      automate
      expect(scheduled.count).to eq(1)

      due = -> { described_class.new(run: ImportRun.new(batch_limit: 10), now: -> { Time.current }, over_time: -> { false }).due_ids }
      expect(due.call).to eq([])

      # Prepared two days ago; the dry run a little less or more than a day ago.
      prepared.steps.update_all(finished_at: 2.days.ago)
      prepared.update_columns(updated_at: 2.days.ago)
      age(scheduled, 23.hours)
      expect(due.call).to eq([])
      age(scheduled, 25.hours)
      expect(due.call).to eq([ prepared.id ])
      age(scheduled, 1.hour)
      expect(due.call).to eq([])

      prepared.steps.find_by!(name: "pricing").update_columns(finished_at: 1.minute.ago)
      expect(due.call).to eq([ prepared.id ])
      prepared.steps.update_all(finished_at: 2.days.ago)

      ImportDecision.create!(prepared_product: prepared, action: "acknowledge", decided_by: person)
      expect(due.call).to eq([ prepared.id ])
      ImportDecision.update_all(created_at: 2.days.ago)
      expect(due.call).to eq([])

      prepared.touch
      expect(due.call).to eq([ prepared.id ])
      prepared.update_columns(updated_at: 2.days.ago)
      expect(due.call).to eq([])

      ShopPush.refused!(prepared, by: person, dry_run: true, code: "product_busy", detail: "The product is being worked on right now.")
      expect(due.call).to eq([ prepared.id ])
    end

    # A maintenance run says nothing of what a push would do (#30): where it
    # became the product's latest push, the dry run is made again.
    it "is where the latest push is a maintenance run, also a dry one of the schedule" do
      open_shop
      prepared = ready(1)
      automate
      prepared.steps.update_all(finished_at: 2.days.ago)
      prepared.update_columns(updated_at: 2.days.ago)
      due = -> { described_class.new(run: ImportRun.new(batch_limit: 10), now: -> { Time.current }, over_time: -> { false }).due_ids }
      expect(due.call).to eq([])

      prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "maintain", started_by: Imports::Automation::BY, finished_at: Time.current)
      expect(due.call).to eq([ prepared.id ])
    end

    # Nor does an activation (#29): the dry run of a push is made again.
    it "is where the latest push is an activation, also a dry one of the schedule" do
      open_shop
      prepared = ready(1)
      automate
      prepared.steps.update_all(finished_at: 2.days.ago)
      prepared.update_columns(updated_at: 2.days.ago)
      due = -> { described_class.new(run: ImportRun.new(batch_limit: 10), now: -> { Time.current }, over_time: -> { false }).due_ids }
      expect(due.call).to eq([])

      prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "activate", started_by: Imports::Automation::BY, finished_at: Time.current)
      expect(due.call).to eq([ prepared.id ])
    end

    it "is for ready products nobody holds, those without a dry run first, then the oldest, at most the limit" do
      open_shop
      first, second, third = ready(1), ready(2), ready(3)
      ready(4).update!(hold: "paused")
      prepare(listing(5), model: false)
      [ first, third ].each { |prepared| Shopify::Push.new(by: person, client: shopify_client, seal: Seal::Client.new(token: nil)).call(prepared) }
      PreparedProduct.find_each { |prepared| prepared.steps.update_all(finished_at: 2.days.ago) && prepared.update_columns(updated_at: 2.days.ago) }
      age(ShopPush.where(prepared_product: first), 26.hours)
      age(ShopPush.where(prepared_product: third), 30.hours)
      without_model = { "IMPORT_AUTOMATION_LIMIT" => "2", "IMPORT_AI_ENABLED" => nil }

      run = automate(without_model)

      expect(scheduled.map(&:prepared_product_id)).to eq([ second.id, third.id ])
      expect(run.counts).to include("dry_runs_create" => 2, "dry_runs_waiting" => 1)
      expect(automate(without_model).counts).to include("dry_runs_create" => 1, "dry_runs_waiting" => 0)
      expect(scheduled.last.prepared_product_id).to eq(first.id)
    end
  end

  describe "a person" do
    it "comes first: a waiting request, a young push of theirs, or a preparation they queued leaves the product alone" do
      open_shop
      asked = ready(1)
      asked.shop_push_requests.create!(dry_run: true, requested_by: person, created_at: 1.minute.ago)
      previewed = ready(2)
      Shopify::Push.new(by: person, client: shopify_client, seal: Seal::Client.new(token: nil)).call(previewed)
      previewed.touch
      queued = ready(3)
      queued.update_columns(run_requested_at: 1.minute.ago)
      shopify_requests.clear

      run = automate

      expect(run.counts).to include("dry_runs_left" => 3, "dry_runs_create" => 0, "dry_runs_waiting" => 0)
      expect(scheduled).to be_empty
      expect(shopify_operations).to eq(%w[PushScopes])

      age(ShopPush.all, 31.minutes)
      asked.shop_push_requests.update_all(started_at: 1.minute.ago, finished_at: Time.current)
      queued.update_columns(run_requested_at: 11.minutes.ago)
      expect(automate.counts).to include("dry_runs_left" => 0, "dry_runs_create" => 3)
    end

    it "keeps their preview: a dry run of the schedule never comes after it while it may be confirmed" do
      open_shop
      prepared = ready(1)
      preview = Shopify::Push.new(by: person, client: shopify_client, seal: Seal::Client.new(token: nil)).call(prepared)
      prepared.touch

      automate

      expect(prepared.shop_pushes.order(:id).last).to eq(preview)
      expect(Shopify::Preview.refusal(preview, prepared.reload)).to be_nil
    end

    it "is left alone by a run that finds the product locked" do
      open_shop
      prepared = ready(1)
      config = ActiveRecord::Base.connection_db_config.configuration_hash
      connection = PG.connect({ dbname: config[:database], host: config[:host], port: config[:port], user: config[:username], password: config[:password] }.compact)
      connection.exec("SELECT pg_advisory_lock(#{Imports::Lock::NAMESPACE}, #{prepared.id})")

      run = automate

      expect(run.counts).to include("dry_runs_left" => 1, "dry_runs_create" => 0)
      expect(scheduled).to be_empty
    ensure
      connection&.close
    end
  end

  describe "what a dry run found" do
    it "is recorded as blocked where something stands in the way, and nothing is sent" do
      prepared = ready(1)
      sku = prepared.variants.sole.sku
      open_shop(products: [ shop_product(title: "Another statue", variants: [ shop_variant("sku" => sku) ]) ])

      run = automate

      expect(run).to have_attributes(status: "done")
      expect(run.counts).to include("dry_runs_blocked" => 1, "dry_runs_create" => 0)
      expect(scheduled.sole).to have_attributes(status: "blocked", action: "create")
      expect(scheduled.sole.problems).to include(a_hash_including("code" => "sku_in_shop", "blocks" => true))
      expect(shop.mutations).to be_empty
      expect(sent_kinds).to eq(%w[query])
      expect(listed).to eq("dry_run_blocked" => 1)
    end

    it "is what a product the shop has lacks, or that there is nothing to send" do
      open_shop
      prepared = ready(1)
      writer = Shopify::Push.new(by: person, client: shopify_client(allow_mutations: true), seal: Seal::Client.new(token: nil), write: true)
      # A person's write; the shop takes the sales channels and does not keep them.
      shop.forget("Publish")
      writer.call(prepared)
      expect(prepared.reload.shop_product).to be_created
      age(ShopPush.all, 2.hours)
      mutations = shop.mutations.size
      shopify_requests.clear

      run = automate

      expect(run.counts).to include("dry_runs_complete" => 1, "dry_runs_create" => 0, "dry_runs_nothing" => 0)
      expect(scheduled.sole).to have_attributes(status: "planned", action: "complete", shopify_product_id: prepared.shop_product.shopify_product_id)
      expect(scheduled.sole.steps.map { |step| step.values_at("name", "status") }).to eq([ %w[sales_channels planned] ])
      expect(shop.mutations.size).to eq(mutations)
      expect(sent_kinds).to eq(%w[query])
      expect(listed).to eq("would_complete" => 1)

      # The person writes again, and the shop keeps it this time.
      shop.instance_variable_get(:@forgotten).clear
      writer.call(prepared)
      age(ShopPush.all, 2.hours)

      expect(automate.counts).to include("dry_runs_nothing" => 1, "dry_runs_complete" => 0)
      expect(scheduled.last).to have_attributes(status: "planned", action: "complete", steps: [])
      expect(listed).to eq("nothing_to_send" => 1)
    end
  end

  describe "the shop" do
    it "is not asked without its credentials: the run prepares, makes no dry run and says so" do
      listing(1)

      run = automate("SHOPIFY_SHOP_DOMAIN" => nil, "SHOPIFY_ADMIN_TOKEN" => nil)

      expect(run).to have_attributes(status: "done", shop_stop: "shop_not_configured")
      expect(run.counts).to include("listings_new" => 1, "dry_runs_waiting" => 1, "dry_runs_create" => 0)
      expect(PreparedProduct.sole.state).to eq("ready")
      expect(a_request(:any, /myshopify/)).not_to have_been_made
    end

    it "ends the dry runs when it refuses access; the preparation is done and stays" do
      stub_shopify({ status: 401, body: "{}", headers: ShopifyHelpers::JSON_HEADERS })
      listing(1)

      run = automate

      expect(run).to have_attributes(status: "blocked", shop_stop: "shop_refused")
      expect(run.notes.sole["detail"]).to eq("No dry run was made: the shop refused access (Shopify::AuthenticationError). They wait for the next run.")
      expect(run.counts).to include("listings_new" => 1, "dry_runs_waiting" => 1)
      expect(PreparedProduct.sole.state).to eq("ready")
      expect(ShopPush.count).to eq(0)
      expect(shopify_operations).to eq(%w[PushScopes])
    end

    it "ends the dry runs when it keeps throttling" do
      stub_shopify(shopify_throttled)
      listing(1)

      run = automate

      expect(run).to have_attributes(status: "blocked", shop_stop: "shop_throttled")
      expect(ShopPush.count).to eq(0)
    end

    it "ends the dry runs at an answer the client cannot use; what was read stays recorded" do
      open_shop
      ready(1)
      ready(2)
      ready(3)
      answers = 0
      allow(shop).to receive(:answer).and_wrap_original do |original, body|
        next original.call(body) unless Shopify::Document.name(body["query"]) == "ExistingVariants" && (answers += 1) == 2

        shopify_failure({ "message" => "Internal error. Looks like something went wrong on our end." })
      end

      run = automate

      expect(run).to have_attributes(status: "blocked", shop_stop: "shop_unreadable")
      expect(run.counts).to include("dry_runs_create" => 1, "dry_runs_blocked" => 1, "dry_runs_waiting" => 1)
      expect(scheduled.last.steps.sole).to include("name" => "shop", "status" => "failed")
      expect(codes(run)).to eq(%w[shop_unreadable])
    end

    # #104: what one reading of the shop's products lacks, every product of the run would.
    it "makes no further dry run where the shop's products were not read completely, notes it, and makes them all at the next run" do
      open_shop
      (1..3).each { |number| ready(number) }
      shop.uncounted = 1

      run = automate

      expect(run).to have_attributes(status: "done", shop_stop: nil)
      expect(codes(run)).to eq(%w[shop_not_read])
      expect(run.counts).to include("dry_runs_create" => 0, "dry_runs_blocked" => 1, "dry_runs_waiting" => 2)
      expect(scheduled.sole.blockers.map { |problem| problem["code"] }).to eq(%w[shop_not_read])
      expect(shopify_operations.count("ShopCatalogue")).to eq(1)

      shop.uncounted = 0
      run = travel(1.hour) { automate }
      expect(run.counts).to include("dry_runs_create" => 3, "dry_runs_blocked" => 0, "dry_runs_waiting" => 0)
      expect(codes(run)).to eq([])
    end

    it "has its references read again before a plan would refuse them as too old, by queries" do
      open_shop
      ready(1)
      ShopReference.update_all(read_at: 23.5.hours.ago)

      run = automate

      expect(codes(run)).to eq(%w[references_read])
      expect(run.counts).to include("dry_runs_create" => 1)
      expect(ShopReference.minimum(:read_at)).to be > 1.minute.ago
      expect(shopify_operations).to include("ReferenceLocations", "ReferenceSellingPlanGroups")
      expect(sent_kinds).to eq(%w[query])
    end
  end

  # A push reads the shop's references again where they are too old for a
  # plan (owner, 2026-12-11). The scheduled run reads them once, before its
  # dry runs, with the margin of its time box, and its dry runs do not.
  describe "the shop's references" do
    def references_read = shopify_operations.count("ReferenceLocations")

    it "are read at most once in a run: its dry runs do not read them again" do
      open_shop
      ready(1)
      ready(2)
      ShopReference.update_all(read_at: 30.hours.ago)

      run = automate

      expect(codes(run)).to eq(%w[references_read])
      expect(run.counts).to include("dry_runs_create" => 2, "dry_runs_blocked" => 0)
      expect(references_read).to eq(1)
      expect(scheduled.flat_map { |push| push.steps.map { |step| step["name"] } }).not_to include("references")
      expect(sent_kinds).to eq(%w[query])
    end

    it "are not read by a dry run where they became too old during the run: it is blocked, says why, and is made again by the next run" do
      open_shop
      ready(1)
      # Young enough at the start of the run, with its margin.
      ShopReference.update_all(read_at: 23.hours.ago)
      # The run took longer than its time box: by the dry run, they are older than a day.
      overrun = true
      allow(Shopify::Push).to receive(:new).and_wrap_original do |original, **options|
        travel(2.hours) if overrun
        original.call(**options)
      end

      run = automate

      expect(codes(run)).not_to include("references_read")
      expect(run.counts).to include("dry_runs_blocked" => 1)
      push = scheduled.sole
      expect(push).to have_attributes(status: "blocked", action: "create")
      expect(push.problems.detect { |problem| problem["code"] == "references_outdated" }["detail"]).to end_with(
        "more than 24 hours ago. #{Imports::Automation::DryRuns::NO_REFERENCE_READING}"
      )
      expect(push.steps.map { |step| step.values_at("name", "status") }).to eq([ %w[references skipped] ])
      expect(push.steps.sole["about"]).to include("outcome" => "not_permitted")
      expect(references_read).to eq(0)
      expect(shopify_operations).to eq(%w[PushScopes])

      travel_back
      overrun = false
      ShopReference.update_all(read_at: 30.hours.ago)
      shopify_requests.clear

      expect(automate.counts).to include("dry_runs_create" => 1, "dry_runs_blocked" => 0)
      expect(references_read).to eq(1)
    end

    it "end the dry runs where the shop refuses the reading, though it answered the first query: the Watch sees the refusal" do
      open_shop
      ready(1)
      ShopReference.update_all(read_at: 30.hours.ago)
      stored = ShopReference.order(:id).pluck(:shop_id, :read_at)
      allow(shop).to receive(:answer).and_wrap_original do |original, body|
        Shopify::Document.name(body["query"]).start_with?("Reference") ? { status: 401, body: "{}", headers: ShopifyHelpers::JSON_HEADERS } : original.call(body)
      end
      watches = []
      allow(Imports::Automation::DryRuns::Watch).to receive(:new).and_wrap_original { |original, *arguments| original.call(*arguments).tap { |watch| watches << watch } }

      run = automate

      expect(run).to have_attributes(status: "blocked", shop_stop: "shop_refused")
      expect(run.notes.map { |note| note["detail"] }).to include(
        "No dry run was made: the shop's references could not be read, the shop refused access (Shopify::AuthenticationError). What was stored is unchanged."
      )
      expect(watches.sole.error).to be_a(Shopify::AuthenticationError)
      expect(shopify_operations).to eq(%w[PushScopes ReferenceMetafieldDefinitions])
      expect(ShopReference.order(:id).pluck(:shop_id, :read_at)).to eq(stored)
      expect(ShopPush.count).to eq(0)
    end

    it "fail the run, as before, where the reading breaks off for another reason than the shop's answer" do
      open_shop
      ready(1)
      ShopReference.update_all(read_at: 30.hours.ago)
      allow(Shopify::References).to receive(:refresh!).and_raise(ActiveRecord::Deadlocked, "deadlock detected")

      run = automate

      expect(run).to have_attributes(status: "failed")
      expect(run.notes).to include({ "code" => "error", "detail" => "The run broke off: ActiveRecord::Deadlocked." })
      expect(ShopPush.count).to eq(0)
    end
  end

  # A dry run of a product it would create reads the supplier's listing
  # again where its reading is too old for the starting stock, as a
  # person's does (owner, 2026-12-11): within the run's limit, and no
  # further after the supplier refused or another synchronisation of it
  # held its lock.
  describe "the supplier's listings" do
    let(:stale) { 4.days.ago }

    def undecided(push) = push.problems.detect { |problem| problem["code"] == "stock_undecided" }&.dig("detail")

    # The synchronisation as a reader would see it: the listings read, a
    # refusal of the supplier, or the lock another synchronisation holds.
    def supplier_answers(answer)
      asked = []
      allow(Shopify::Maintenance).to receive(:read_listings) do |ids|
        asked << ids
        at = Time.current
        case answer
        when :read
          Product.where(id: ids).update_all(last_scraped_at: at, last_attempted_at: at)
          []
        when :refused
          Product.where(id: ids.first).update_all(last_attempted_at: at)
          [ supplier.sync_runs.create!(mode: "refresh", trigger: "shop_push", status: "blocked", started_at: at, finished_at: at,
                                       error_summary: [ { "scope" => "product", "type" => "Http::BlockedError", "status" => 403, "message" => "refused", "product_id" => ids.first } ]) ]
        when :locked
          [ supplier.sync_runs.create!(mode: "refresh", trigger: "shop_push", status: "skipped", started_at: at, finished_at: at) ]
        end
      end
      asked
    end

    it "reads a listing through the synchronisation for a product it would create, counts it, and stays a dry run" do
      stub_fnc_robots
      stub_fnc_catalog_pages([ %w[messmer] ])
      stub_fnc_product("messmer")
      Synchronization::Runner.new(supplier, mode: "incremental", trigger: "spec").call
      prepared = prepare(supplier.products.sole).prepared
      expect(prepared.state).to eq("ready")
      supplier.products.update_all(last_scraped_at: stale)
      open_shop
      # The Messmer is a pre-order: its dry run asks Seal whether the rule lists it.
      rule = { "id" => 4711, "name" => "Partial Payments", "selling_plans" => [], "product_variants" => [] }
      seal = ->(payload) { { status: 200, body: JSON.generate({ "success" => true, "payload" => payload }), headers: ShopifyHelpers::JSON_HEADERS } }
      stub_request(:get, /#{Regexp.escape(seal_base)}\/subscription-rules\?page=\d+/).to_return { seal.call({ "subscription_rules" => [ rule ] }) }
      stub_request(:get, "#{seal_base}/subscription-rule?id=4711").to_return { seal.call(rule) }
      WebMock::RequestRegistry.instance.reset!

      run = automate("SEAL_API_TOKEN" => "seal_test_token")

      expect(run).to have_attributes(status: "done")
      expect(run.counts).to include("listings_read" => 1)
      expect(a_request(:get, fnc_url("messmer"))).to have_been_made.once
      expect(SyncRun.where(trigger: "shop_push").sole).to have_attributes(mode: "refresh", status: "succeeded")
      push = scheduled.sole
      expect(push.steps.first).to include("name" => "listings", "status" => "ok")
      expect(undecided(push)).to be_nil
      expect(Shopify::Preview.refusal(push, prepared)).to eq(Shopify::Preview::SCHEDULED)
      expect(shop.mutations).to be_empty
    end

    it "reads at most as many listings as the run's limit" do
      open_shop
      first = ready(1, last_scraped_at: stale)
      second = ready(2, last_scraped_at: stale)
      head = supplier_listing(supplier: supplier, original_title: "Elden Ring Statue 2 Head", first_seen_at: midnight - 2.days, availability: "in_stock",
                              last_scraped_at: stale, variants: [ { full_price: BigDecimal("40.00") } ])
      second.variants.sole.sources.create!(product_variant: head.variants.sole, role: "addon")
      expect(prepare(second).prepared.reload.state).to eq("ready")
      asked = supplier_answers(:read)

      run = automate("IMPORT_AUTOMATION_LIMIT" => "2")

      expect(asked).to eq([ [ first.supplier_product.id ] ])
      expect(run.counts).to include("listings_read" => 1, "dry_runs_create" => 1, "dry_runs_blocked" => 1)
      expect(codes(run)).to include("reading_limit")
      expect(undecided(scheduled.find_by!(prepared_product: second))).to end_with(Imports::Automation::DryRuns::NO_FURTHER_READING.fetch("reading_limit"))
    end

    it "reads no further listing once the supplier refused one, and says why on the run" do
      open_shop
      ready(1, last_scraped_at: stale)
      second = ready(2, last_scraped_at: stale)
      asked = supplier_answers(:refused)

      run = automate

      expect(asked.size).to eq(1)
      expect(run).to have_attributes(status: "blocked", shop_stop: nil)
      expect(run.counts).to include("listings_read" => 1, "dry_runs_blocked" => 2)
      expect(run.notes.detect { |note| note["code"] == "reading_refused" }["detail"]).to eq(
        "The supplier refused the reading of a listing (HTTP 403): the dry runs read no further listing in this run, and no push asks the supplier again until a synchronisation goes through."
      )
      expect(undecided(scheduled.find_by!(prepared_product: second))).to include("It is not read again now: the supplier refused the last synchronisation (HTTP 403")
    end

    it "reads no further listing once another synchronisation of the supplier held its lock, and is not blocked for it" do
      open_shop
      ready(1, last_scraped_at: stale)
      second = ready(2, last_scraped_at: stale)
      asked = supplier_answers(:locked)

      run = automate

      expect(asked.size).to eq(1)
      expect(run).to have_attributes(status: "done")
      expect(run.counts).to include("listings_read" => 0, "dry_runs_blocked" => 2)
      expect(codes(run)).to include("reading_busy")
      expect(undecided(scheduled.find_by!(prepared_product: second))).to end_with(Imports::Automation::DryRuns::NO_FURTHER_READING.fetch("reading_busy"))
    end
  end

  describe "Seal" do
    it "is needed for a pre-order: without its token the run makes no such dry run and says so" do
      open_shop
      ready(1, availability: "preorder")
      ready(2)

      run = automate

      expect(run.counts).to include("dry_runs_create" => 1, "dry_runs_waiting" => 1)
      expect(codes(run)).to eq(%w[seal_not_configured])
      expect(scheduled.sole.prepared_product.warehouse_location).to eq("Warehouse China")
    end

    it "is only read: whether its rule lists the product" do
      open_shop
      ready(1, availability: "preorder")
      answer = ->(body) { { status: 200, body: JSON.generate(body), headers: ShopifyHelpers::JSON_HEADERS } }
      stub_request(:get, /#{Regexp.escape(seal_base)}\/subscription-rules\?page=\d+/)
        .to_return { answer.call({ "success" => true, "payload" => { "subscription_rules" => [ { "id" => 4711, "name" => "Partial Payments", "selling_plans" => [], "product_variants" => [] } ] } }) }
      stub_request(:get, "#{seal_base}/subscription-rule?id=4711")
        .to_return { answer.call({ "success" => true, "payload" => { "id" => 4711, "name" => "Partial Payments", "selling_plans" => [], "product_variants" => [] } }) }

      run = automate("SEAL_API_TOKEN" => "seal_test_token")

      expect(run.counts).to include("dry_runs_create" => 1)
      expect(scheduled.sole.steps.detect { |step| step["name"] == "selling_plan" }).to include("status" => "planned", "operation" => "seal: append-product-variants")
      expect(a_request(:put, /sealsubscriptions/)).not_to have_been_made
    end

    it "ends the dry runs when it refuses" do
      open_shop
      ready(1, availability: "preorder")
      stub_request(:get, /sealsubscriptions/).to_return(status: 401, body: "{}")

      run = automate("SEAL_API_TOKEN" => "seal_test_token")

      expect(run).to have_attributes(status: "blocked", shop_stop: "seal_failed")
      # The dry run itself is recorded as it ended: the rest planned, the instalment plan failed.
      expect(scheduled.sole.steps.detect { |step| step["name"] == "selling_plan" }).to include("status" => "failed")
      expect(codes(run)).to eq(%w[seal_failed])
    end
  end
end
