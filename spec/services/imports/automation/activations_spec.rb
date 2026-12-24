require "rails_helper"

# Stage 3 of the scheduled run (owner, 2026-12-17, #29): it activates the
# drafts it created itself, once they have waited and are what was
# planned, on its own dry runs, once per product, within its limits, and
# stops at the first doubt. Against the stand-in shop only: no key, no shop.
RSpec.describe Imports::Automation::Activations do
  let(:supplier) { create(:fnc_supplier) }
  # Day 1 is 2026-12-10; 10:30 in the business time zone (Europe/Berlin) is 09:30 UTC.
  let(:day1) { Time.utc(2026, 12, 10, 9, 30) }
  let(:released) do
    { "IMPORT_AUTOMATION" => "activate", "IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP, "IMPORT_AUTOMATION_SINCE" => "2026-12-10",
      "IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY,
      "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN }
  end
  let(:person) { "owner@example.com" }
  let(:logged) { [] }

  attr_reader :shop

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    characters = %w[Messmer Malenia Radahn Godrick Rennala Ranni Morgott Mohg Rykard Melina]
    stub_openai_pipeline("product_analysis" => lambda do |body|
      number = openai_text(body)[/Statue (\d+)/, 1].to_i
      openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge("characters" => [ { "name" => characters.fetch(number), "confidence" => "high" } ])))
    end)
    allow(EventLog).to receive(:write).and_wrap_original do |original, level, event, context|
      logged << [ level, event, context ]
      original.call(level, event, context)
    end
    open_shop
  end

  def listing(number, **attributes)
    supplier_listing(
      supplier: supplier, original_title: "Elden Ring Statue #{number}", franchise: "Elden Ring", studio: "Studio #{number}",
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", first_seen_at: Time.utc(2026, 12, 9, 23) + number.hours, availability: "in_stock",
      **attributes
    )
  end

  def open_shop(**options)
    @shop = WritableShop.new(self, **options)
    (1..9).each do |number|
      shop.entries << { "id" => "gid://shopify/Metaobject/#{2100 + number}", "handle" => "studio-#{number}", "displayName" => "Studio #{number}", "type" => "vendor_manufacturer" }
    end
    Shopify::ReferenceSync.call(client: shopify_client)
    shopify_requests.clear
    @shop
  end

  def automate(at, env: {}, **options)
    travel_to(at) { with_env(released.merge(env)) { Imports::Automation::Run.new(workspaces: import_workspaces, **options).call.run } }
  end

  # Drafts the scheduled run created at the time given, one per listing
  # number, in a run of the stage drafts; the shop's numbers read as the
  # daily run reads them. The step variant_values is due once a product is
  # in the shop (its variants are the shop's then): the next hour's run
  # prepares it, as in production.
  def drafts!(*numbers, at: day1)
    numbers.each { |number| listing(number) }
    run = automate(at, env: { "IMPORT_AUTOMATION" => "drafts", "IMPORT_AUTOMATION_DRAFTS_PER_RUN" => "10", "IMPORT_AUTOMATION_DRAFTS_PER_DAY" => "40" })
    expect(run.counts["drafts_created"]).to eq(numbers.size)
    automate(at + 1.hour, env: { "IMPORT_AUTOMATION" => "dry_run" })
    read_levels(at + 80.minutes)
    created = ScheduledDraft.order(:id).last(numbers.size).map(&:prepared_product)
    shop.mutations.clear
    shopify_requests.clear
    created
  end

  # The shop times out on the status: it carried it out, and its answer never came.
  def time_out_on_status! = shop.on("UpdateProduct") { |variables| raise Faraday::TimeoutError, "execution expired" if variables.dig("product", "status") == "ACTIVE" }

  def read_levels(at) = travel_to(at) { Stock::Reconciliation.new(client: shopify_client, now: at).call }

  def status_of(prepared) = shop.products.fetch(prepared.reload.shop_product.shopify_product_id)["status"]
  def attempts = ScheduledActivation.order(:id)
  def activations(of = nil) = ShopPush.where(action: "activate", **({ prepared_product_id: of.id } if of).to_h).order(:id)
  def operations = shop.mutations.map(&:first)
  def codes(run) = run.notes.map { |note| note["code"] }
  def events(name) = logged.select { |_level, event, _context| event == name }

  # The lines of the letters in a description the shop has (#117) are a
  # person's to release and to push: the scheduled run neither writes them
  # nor waits for them where nobody released any.
  describe "a draft whose description does not explain its letters" do
    let!(:draft) do
      store_shop_values(editions: %w[A B], colours: [])
      %w[A B].each { |edition| shop.entries << { "id" => "gid://shopify/Metaobject/#{edition.ord}", "handle" => edition.downcase, "displayName" => edition, "type" => "edition" } }
      Shopify::ReferenceSync.call(client: shopify_client)
      allow(self).to receive(:listing).and_wrap_original do |original, number|
        original.call(number, variants: [ "A: Tokomaki", "B: Sufolaki" ].map { |value| { variant_key: value[0].downcase, name: value, options: { "Version" => value }, full_price: BigDecimal("300") } })
      end
      drafts!(1).sole.tap do |prepared|
        shop.product["descriptionHtml"] = "<p>Our own words.</p>"
        shopify_requests.clear
        expect(prepared.version_lines_for).to eq([ %w[A Tokomaki], %w[B Sufolaki] ])
      end
    end

    it "is activated as before, without a question about its description, and the text stays" do
      run = automate(day1 + 2.days + 1.hour)

      expect(run.counts).to include("activations_done" => 1)
      expect(shop.mutations.sole.last["product"].keys).to eq(%w[id status])
      expect(shop.product["descriptionHtml"]).to eq("<p>Our own words.</p>")
      expect(shopify_requests.map { |body| Shopify::Document.name(body["query"]) }.grep(/PushDescription/)).to be_empty
    end

    it "is not written by the scheduled run after a release either: a person's push does that" do
      travel_to(day1 + 1.day) { Imports::Decisions.new(draft, by: person).release_version_lines(shown: Imports::VersionLineRelease.new(draft).digest) }
      run = automate(day1 + 2.days + 1.hour, env: { "IMPORT_AUTOMATION_STOCK" => "true" })

      expect(run.counts).to include("activations_done" => 0, "activations_failed" => 0)
      expect(operations).to be_empty
      expect(shop.product["descriptionHtml"]).to eq("<p>Our own words.</p>")
    end
  end

  describe "a draft that waited" do
    it "is activated on day 3 after its 48 hours, on the run's own dry run, with the status and nothing else, once" do
      draft = drafts!(1).sole
      expect(status_of(draft)).to eq("DRAFT")

      # Day 2, and day 3 twenty minutes early: no request for it.
      [ day1 + 1.day, day1 + 2.days - 20.minutes ].each do |at|
        run = automate(at)
        expect(run.counts).to include("activations_done" => 0, "activations_left" => 0)
        expect(activations(draft)).to be_empty
        expect(operations).to be_empty
      end

      run = automate(day1 + 2.days + 1.hour)

      expect(run).to have_attributes(status: "done", stage: "activate", activate_stop: nil)
      expect(run.counts).to include("activations_done" => 1, "activations_failed" => 0, "activations_left" => 0, "activations_waiting" => 0)
      preview, write = activations(draft).to_a
      expect(preview).to have_attributes(dry_run: true, status: "planned", started_by: "scheduled run")
      expect(preview.steps_after_readings.map { |step| step["name"] }).to eq(%w[activate])
      expect(write).to have_attributes(dry_run: false, status: "done", started_by: "scheduled run", product_status: "ACTIVE")
      expect(operations).to eq(%w[UpdateProduct])
      expect(shop.mutations.sole.last).to eq("product" => { "id" => draft.shop_product.shopify_product_id, "status" => "ACTIVE" })
      expect(status_of(draft)).to eq("ACTIVE")
      expect(attempts.sole).to have_attributes(prepared_product_id: draft.id, import_run_id: run.id, preview_id: preview.id, shop_push_id: write.id, status: "done",
                                               shop_domain: ShopifyHelpers::SHOP)
      expect(events("import.automation_activation").sole).to match([ :info, "import.automation_activation", a_hash_including(prepared_product: draft.id, status: "done") ])

      # The next hour it is no candidate: the shop's status is ACTIVE.
      shop.mutations.clear
      later = automate(day1 + 2.days + 2.hours)
      expect(later.counts).to include("activations_done" => 0, "activations_nothing" => 0)
      expect(operations).to be_empty
      expect(attempts.count).to eq(1)
    end
  end

  # Day 3, 11:30 in the business time zone: the draft of day 1 has waited.
  let(:due) { day1 + 2.days + 1.hour }

  describe "a draft that waits for a person" do
    it "is a paused product: no request, and released on day 4 it is the run's again" do
      draft = drafts!(1).sole
      travel_to(day1 + 1.day) { Imports::Decisions.new(draft, by: person).pause }

      run = automate(due)
      expect(run.counts).to include("activations_done" => 0, "activations_left" => 0, "activations_nothing" => 0)
      expect(activations(draft)).to be_empty
      expect(operations).to be_empty

      travel_to(due + 21.hours) { Imports::Decisions.new(draft.reload, by: person).release }
      run = automate(due + 22.hours)
      expect(run.counts).to include("activations_done" => 1)
      expect(status_of(draft)).to eq("ACTIVE")
    end

    it "is a draft that differs from the plan in the shop: its dry run is blocked, nothing is attempted, and it is looked at again after a day" do
      draft = drafts!(1).sole
      shop.products.fetch(draft.shop_product.shopify_product_id)["title"] = "Changed in the shop"

      run = automate(due)

      expect(run).to have_attributes(status: "done", activate_stop: nil)
      expect(run.counts).to include("activations_done" => 0, "activations_left" => 1)
      expect(activations(draft).sole).to have_attributes(dry_run: true, status: "blocked")
      expect(activations(draft).sole.blockers.map { |problem| problem["code"] }).to include("draft_differs")
      expect(operations).to be_empty
      expect(attempts).to be_empty

      # Looked at: the next run makes no activation dry run of it.
      automate(due + 1.hour)
      expect(activations(draft).count).to eq(1)
      travel_to(due + 1.hour) { expect(Imports::Automation::ActivationCheck.new.refusal(draft.reload)&.code).to eq("looked_at") }
    end

    # #104
    it "is one while the shop's products are not read completely: nothing is attempted, one reading, and the next run activates it" do
      drafts!(1, 2)
      shop.uncounted = 1

      run = automate(due)

      expect(run).to have_attributes(status: "done", activate_stop: nil, shop_stop: nil)
      expect(run.counts).to include("activations_done" => 0, "activations_left" => 2)
      expect(codes(run)).to include("shop_not_read")
      expect(shopify_operations.count("ShopCatalogue")).to eq(1)
      expect(activations.count).to eq(1)
      expect(attempts).to be_empty
      expect(operations).to be_empty

      shop.uncounted = 0
      expect(automate(due + 1.hour).counts["activations_done"]).to be_positive
    end

    it "is an image the shop failed to process: blocked, never activated" do
      draft = drafts!(1).sole
      shop.products.fetch(draft.shop_product.shopify_product_id)["media"].first["status"] = "FAILED"

      run = automate(due)

      expect(run.counts).to include("activations_done" => 0, "activations_left" => 1)
      expect(activations(draft).sole.blockers.map { |problem| problem["code"] }).to include("images_not_ready")
      expect(operations).to be_empty
    end

    it "is a draft a person activated in the shop: nothing to send, no attempt, and it drops out" do
      draft = drafts!(1).sole
      shop.products.fetch(draft.shop_product.shopify_product_id)["status"] = "ACTIVE"

      run = automate(due)

      expect(run.counts).to include("activations_done" => 0, "activations_nothing" => 1)
      expect(operations).to be_empty
      expect(attempts).to be_empty
      travel_to(due) { expect(Imports::Automation::ActivationCheck.new.candidate_ids).to eq([]) }
    end

    it "is a listing that closed: its stock is lowered first, and with nothing on offer it waits; no request" do
      draft = drafts!(1).sole
      draft.supplier_product.update_columns(availability: "out_of_stock", last_scraped_at: due - 10.minutes)

      run = automate(due)
      expect(run.counts).to include("activations_done" => 0, "activations_left" => 0)
      expect(activations(draft)).to be_empty
      travel_to(due) { expect(Imports::Automation::ActivationCheck.new.refusal(draft.reload)&.code).to eq("stock_to_lower") }

      sku = draft.shop_variants.sole.sku
      shop.stock!(sku, 0)
      read_levels(due + 5.minutes)
      travel_to(due + 10.minutes) { expect(Imports::Automation::ActivationCheck.new.refusal(draft.reload)&.code).to eq("nothing_on_offer") }
      automate(due + 1.hour)
      expect(activations(draft)).to be_empty
      expect(operations).to be_empty
    end

    it "is never a draft of this run, whatever the waiting time and the clock say" do
      listing(1)
      run = automate(day1, env: { "IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS" => "1" })

      expect(run.counts).to include("drafts_created" => 1, "activations_done" => 0)
      expect(activations).to be_empty
      expect(attempts).to be_empty
      draft = ScheduledDraft.sole.prepared_product
      read_levels(day1 + 2.hours)
      travel_to(day1 + 2.hours) do
        with_env("IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS" => "1") do
          expect(Imports::Automation::ActivationCheck.new.refusal(draft.reload, run: run)&.code).to eq("waiting_time")
          expect(Imports::Automation::ActivationCheck.new.refusal(draft)&.code).not_to eq("waiting_time")
        end
      end
    end
  end

  describe "the stage and the gates" do
    it "activates in the stage activate only, and not in a run that started in another stage" do
      draft = drafts!(1).sole

      [ "off", nil, "dry_run", "drafts", "publish" ].each do |stage|
        automate(due, env: { "IMPORT_AUTOMATION" => stage })
        expect(operations).to be_empty, stage.inspect
      end
      expect(activations(draft)).to be_empty

      # A run that started in drafts activates nothing after the stage was saved as activate.
      allow(FeedSettings).to receive(:import_automation_activates?).and_return(true)
      run = automate(due + 10.minutes, env: { "IMPORT_AUTOMATION" => "drafts" })
      expect(run).to have_attributes(stage: "drafts", activate_stop: nil)
      expect(activations(draft)).to be_empty
      expect(attempts).to be_empty

      # Its own gate holds too, for a caller that does not ask first: the stage
      # the run started with is read, not only the stage now.
      travel_to(due + 20.minutes) do
        with_env(released) do
          run = ImportRun.create!(stage: "drafts", status: "running", trigger: "cli", started_at: Time.current, batch_limit: 10)
          now = -> { Time.current }
          dry_runs = Imports::Automation::DryRuns.new(run: run, now: now, over_time: -> { false })
          result = described_class.new(run: run, dry_runs: dry_runs, now: now, elapsed: -> { 0 }).call
          expect(result.stop).to eq("stage_changed")
          expect(run.activate_stop).to eq("stage_changed")
        end
      end
      expect(activations(draft)).to be_empty
      expect(attempts).to be_empty
    end

    it "sends nothing where the shop is not named, or another" do
      draft = drafts!(1).sole

      [ nil, "another-shop.myshopify.com" ].each do |value|
        run = automate(due, env: { "IMPORT_AUTOMATION_SHOP" => value })
        expect(run.activate_stop).to eq("shop_not_named")
        expect(codes(run)).to include("activate_shop_not_named")
      end
      expect(activations(draft)).to be_empty
      expect(operations).to be_empty
    end

    it "sends nothing while an administrator's stop holds" do
      draft = drafts!(1).sole
      AutomationStop.stop!(by: person)

      run = automate(due)

      expect(run.activate_stop).to eq("stopped_by_person")
      expect(activations(draft)).to be_empty
      expect(operations).to be_empty
    end

    it "asks the gates again between two drafts: the stop pressed, or the stage set back, ends the activations" do
      [ -> { AutomationStop.stop!(by: person) }, -> { save_setting("IMPORT_AUTOMATION", "drafts") },
        -> { save_setting("IMPORT_AUTOMATION", "dry_run") }, -> { save_setting("IMPORT_AUTOMATION", "off") } ].each_with_index do |press, index|
        # Two drafts more each time: one is activated, the press ends the run's activations before the next.
        drafts!(2 * index + 1, 2 * index + 2, at: day1 + index.days)
        shop.on("UpdateProduct") { press.call }

        run = automate(due + index.days)

        expect(attempts.count).to eq(index + 1)
        expect(shop.sent("UpdateProduct").size).to eq(1)
        expect(run.activate_stop).to eq(index.zero? ? "stopped_by_person" : "stage_changed")
        shop.on("UpdateProduct") { }
        Setting.delete_all
        travel_to(due + index.days) { AutomationStop.active&.release!(by: person) }
      end
    end

    it "activates nothing on a day an activation or a draft of the day failed, or whose outcome is not known" do
      first, second = drafts!(1, 2)
      earlier = ImportRun.create!(stage: "activate", status: "done", trigger: "cli", started_at: due - 2.hours, finished_at: due - 2.hours, batch_limit: 1)
      ScheduledActivation.create!(prepared_product: create(:prepared_product), import_run: earlier, preview: ShopPush.first, shop_domain: ShopifyHelpers::SHOP,
                                  started_at: due - 2.hours, status: "failed", finished_at: due - 2.hours)

      run = automate(due)
      expect(run.activate_stop).to eq("doubt_today")
      expect([ status_of(first), status_of(second) ]).to eq(%w[DRAFT DRAFT])

      # The next business day: a failed draft of that day holds them as well.
      other = create(:prepared_product)
      preview = other.shop_pushes.create!(dry_run: true, status: "planned", action: "create", started_by: "scheduled run", finished_at: due)
      ScheduledDraft.create!(prepared_product: other, import_run: earlier, preview: preview, shop_domain: ShopifyHelpers::SHOP,
                             started_at: due + 1.day - 1.hour, status: "failed", finished_at: due + 1.day - 1.hour)
      run = automate(due + 1.day)
      expect(run.activate_stop).to eq("doubt_today")
      expect(operations).to be_empty
    end

    it "activates nothing while a draft's attempt is open: a process that died during the write left it" do
      draft = drafts!(1).sole
      other = create(:prepared_product)
      preview = other.shop_pushes.create!(dry_run: true, status: "planned", action: "create", started_by: "scheduled run", finished_at: due - 3.hours)
      earlier = ImportRun.create!(stage: "drafts", status: "done", trigger: "cli", started_at: due - 3.hours, finished_at: due - 3.hours, batch_limit: 1)
      ScheduledDraft.create!(prepared_product: other, import_run: earlier, preview: preview, shop_domain: ShopifyHelpers::SHOP, started_at: due - 3.hours)

      run = automate(due)

      expect(run.activate_stop).to eq("doubt_today")
      expect(activations(draft)).to be_empty
      expect(operations).to be_empty
    end

    # The gates are asked again after the run's own dry run, right before
    # the attempt: a stop pressed, or a limit reached, in those seconds holds.
    it "asks the gates again after its own dry run: a stop pressed while it is made, or the day's limit reached, writes nothing" do
      first, second = drafts!(1, 2)
      allow_any_instance_of(Imports::Automation::DryRuns).to receive(:activation_for).and_wrap_original do |original, prepared|
        original.call(prepared).tap { AutomationStop.stop!(by: person) if prepared.id == first.id }
      end

      run = automate(due)

      expect(run.activate_stop).to eq("stopped_by_person")
      expect(activations(first).map(&:dry_run)).to eq([ true ])
      expect(attempts).to be_empty
      expect(operations).to be_empty
      travel_to(due) { AutomationStop.active.release!(by: person) }

      # Another day: an attempt of another product lands while the dry run of the second is made.
      allow_any_instance_of(Imports::Automation::DryRuns).to receive(:activation_for).and_wrap_original do |original, prepared|
        original.call(prepared).tap do |preview|
          next unless prepared.id == second.id

          other = create(:prepared_product)
          ScheduledActivation.create!(prepared_product: other, import_run: ImportRun.last, preview: preview, shop_domain: ShopifyHelpers::SHOP,
                                      started_at: Time.current, status: "done", finished_at: Time.current)
        end
      end
      run = automate(due + 1.day, env: { "IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY" => "2" })

      expect(status_of(first)).to eq("ACTIVE")
      expect(status_of(second)).to eq("DRAFT")
      expect(codes(run)).to include("activate_day_limit")
      expect(attempts.where(prepared_product: second)).to be_empty
      expect(shop.sent("UpdateProduct").size).to eq(1)
    end

    it "makes at most the run's limit of activation dry runs (IMPORT_AUTOMATION_LIMIT)" do
      first, second = drafts!(1, 2)

      run = automate(due, env: { "IMPORT_AUTOMATION_LIMIT" => "1" })

      expect(activations(first).map(&:dry_run)).to eq([ true, false ])
      expect(activations(second)).to be_empty
      expect(run.counts).to include("activations_done" => 1, "activations_left" => 1)
      expect(status_of(second)).to eq("DRAFT")
    end

    # Rule 7: after a refusal of the supplier nothing further is written in
    # the run. Run#activations? and the gate supplier_refused both hold it.
    it "activates nothing after the supplier refused a reading in the run" do
      draft = drafts!(1).sole
      allow_any_instance_of(Imports::Automation::DryRuns).to receive(:reading_refused?).and_return(true)

      # The refusal of a refill's reading in the run's stock work: the run ends there.
      run = automate(due, env: { "IMPORT_AUTOMATION_STOCK" => "true" })
      expect(run).to have_attributes(status: "blocked")
      expect(codes(run)).to include("supplier_refused")
      expect(activations(draft)).to be_empty

      # Without the stock work the activations' own gate holds.
      run = automate(due + 10.minutes)
      expect(run.activate_stop).to eq("supplier_refused")
      expect(activations(draft)).to be_empty
      expect(attempts).to be_empty
      expect(operations).to be_empty
    end
  end

  describe "the limits" do
    it "takes the oldest draft first, at most the run's number, counted by attempts" do
      newer = drafts!(2, at: day1 + 1.hour).sole
      older = drafts!(1, at: day1 - 1.hour).sole

      run = automate(due + 1.hour, env: { "IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN" => "1" })

      expect(run.counts).to include("activations_done" => 1, "activations_waiting" => 1)
      expect(codes(run)).to include("activate_run_limit")
      expect([ status_of(older), status_of(newer) ]).to eq(%w[ACTIVE DRAFT])
    end

    it "takes at most the day's number, attempts that did not end done included, by the business day and not the UTC day" do
      first = drafts!(1).sole
      # 23:30 in Berlin on day 3; an attempt of another product an hour before, blocked.
      late = Time.utc(2026, 12, 12, 22, 30)
      earlier = ImportRun.create!(stage: "activate", status: "done", trigger: "cli", started_at: late - 1.hour, finished_at: late - 1.hour, batch_limit: 1)
      ScheduledActivation.create!(prepared_product: create(:prepared_product), import_run: earlier, preview: ShopPush.first, shop_domain: ShopifyHelpers::SHOP,
                                  started_at: late - 1.hour, status: "blocked", finished_at: late - 1.hour)

      run = automate(late, env: { "IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY" => "1" })
      expect(run.counts).to include("activations_done" => 0, "activations_waiting" => 1)
      expect(codes(run)).to include("activate_day_limit")

      # 00:30 in Berlin is day 4, while it is still day 3 in UTC.
      run = automate(late + 1.hour, env: { "IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY" => "1" })
      expect(run.counts).to include("activations_done" => 1)
      expect(status_of(first)).to eq("ACTIVE")
    end

    it "notes the day's limit once it holds" do
      first, second = drafts!(1, 2)

      run = automate(due, env: { "IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY" => "1" })

      expect(run.counts).to include("activations_done" => 1, "activations_waiting" => 1)
      expect(codes(run)).to include("activate_day_limit")
      expect([ status_of(first), status_of(second) ]).to eq(%w[ACTIVE DRAFT])
      run = automate(due + 1.hour, env: { "IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY" => "1" })
      expect(run.counts).to include("activations_done" => 0)
      expect(status_of(second)).to eq("DRAFT")
    end
  end

  describe "one attempt per product" do
    it "is a status the shop timed out on: sent once, failed, the day's activations end, the run is blocked, and the draft is never attempted again" do
      first, second = drafts!(1, 2)
      time_out_on_status!

      run = automate(due)

      expect(operations).to eq(%w[UpdateProduct])
      expect(run).to have_attributes(status: "blocked", activate_stop: "write_failed")
      expect(run.counts).to include("activations_failed" => 1, "activations_done" => 0)
      expect(attempts.sole).to have_attributes(prepared_product_id: first.id, status: "failed")
      expect(events("import.automation_activations_stopped").last).to eq([ :warn, "import.automation_activations_stopped", { run: run.id, code: "write_failed" } ])

      shop.on("UpdateProduct") { }
      automate(due + 1.hour)
      expect(attempts.count).to eq(1)

      # The next business day the other draft is activated; the first never again.
      run = automate(due + 1.day)
      expect(run.counts).to include("activations_done" => 1)
      expect(attempts.order(:id).pluck(:prepared_product_id)).to eq([ first.id, second.id ])
      expect(status_of(second)).to eq("ACTIVE")
      expect(shop.sent("UpdateProduct").size).to eq(2)
    end

    it "is closed as unknown by the next run where its process died, which activates nothing that day" do
      first, second = drafts!(1, 2)
      shop.on("UpdateProduct") { raise SignalException, "TERM" }

      expect { automate(due) }.to raise_error(SignalException)
      expect(attempts.sole).to have_attributes(prepared_product_id: first.id, status: nil)

      shop.on("UpdateProduct") { }
      run = automate(due + 1.hour)
      expect(run).to have_attributes(status: "blocked")
      expect(codes(run)).to include("activation_unknown")
      expect(attempts.sole.status).to eq("unknown")
      expect(status_of(second)).to eq("DRAFT")
      expect(events("import.automation_activation_unknown").size).to eq(1)
    end

    it "is a status the shop accepted and does not show: incomplete ends the run's activations, and the next run goes on" do
      first, second = drafts!(1, 2)
      shop.forget("UpdateProduct")

      run = automate(due)

      expect(run).to have_attributes(status: "done", activate_stop: "write_incomplete")
      expect(run.counts).to include("activations_incomplete" => 1, "activations_done" => 0)
      expect(attempts.sole).to have_attributes(prepared_product_id: first.id, status: "incomplete")
      expect(shop.sent("UpdateProduct").size).to eq(1)

      shop.instance_variable_get(:@forgotten).clear
      later = automate(due + 1.hour)
      expect(later.activate_stop).to be_nil
      expect(later.counts).to include("activations_done" => 1)
      expect(status_of(second)).to eq("ACTIVE")
      expect(attempts.count).to eq(2)
    end

    it "ends the day's activations where the shop's client met an error, also when the push says incomplete" do
      first, second = drafts!(1, 2)
      shop.forget("UpdateProduct")
      allow_any_instance_of(Imports::Automation::Writer).to receive(:activation).and_wrap_original do |original, *arguments|
        original.call(*arguments).tap { original.receiver.client.instance_variable_set(:@error, Shopify::RequestError.new("The request to Shopify failed: ConnectionFailed.")) }
      end

      run = automate(due)

      # The push read the status back as missing; the attempt is failed, so that the next runs of the day hold.
      expect(activations(first).last).to have_attributes(dry_run: false, status: "incomplete")
      expect(attempts.sole).to have_attributes(prepared_product_id: first.id, status: "failed")
      expect(run).to have_attributes(status: "blocked", activate_stop: "write_failed")
      expect(run.counts).to include("activations_failed" => 1, "activations_incomplete" => 0)
      expect(run.notes.find { |note| note["code"] == "activate_write_failed" }["detail"]).to include("met an error of the shop (Shopify::RequestError)")

      shop.instance_variable_get(:@forgotten).clear
      expect(automate(due + 1.hour).activate_stop).to eq("doubt_today")
      expect(status_of(second)).to eq("DRAFT")
    end

    it "is failed where the write raised after its push was recorded, and the next run of the day holds (#88)" do
      first, second = drafts!(1, 2)
      allow_any_instance_of(Imports::Automation::Writer).to receive(:activation).and_wrap_original do |original, *arguments|
        original.call(*arguments)
        raise ArgumentError, "after the write"
      end

      run = automate(due)

      expect(status_of(first)).to eq("ACTIVE")
      expect(attempts.sole).to have_attributes(prepared_product_id: first.id, status: "failed", shop_push_id: activations(first).last.id)
      expect(run.activate_stop).to eq("write_failed")
      expect(run.notes.find { |note| note["code"] == "activate_write_failed" }["detail"]).to include("broke off (ArgumentError)")

      expect(automate(due + 1.hour).activate_stop).to eq("doubt_today")
      expect(status_of(second)).to eq("DRAFT")
    end

    it "is refused by the database a second time" do
      draft = drafts!(1).sole
      automate(due)
      attempt = attempts.sole

      expect do
        ScheduledActivation.transaction(requires_new: true) do
          ScheduledActivation.create!(prepared_product: draft, import_run: attempt.import_run, preview: ShopPush.last, shop_domain: ShopifyHelpers::SHOP, started_at: Time.current)
        end
      end.to raise_error(ActiveRecord::RecordNotUnique)
      expect { attempt.update!(status: "failed") }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect { attempt.destroy }.to raise_error(ActiveRecord::ReadOnlyRecord)
    end
  end

  describe "its own dry run" do
    it "is the one the write rests on: a decision after it blocks the write" do
      draft = drafts!(1).sole
      allow_any_instance_of(Imports::Automation::DryRuns).to receive(:activation_for).and_wrap_original do |original, prepared|
        original.call(prepared).tap { travel(1.second) { Imports::Decisions.new(prepared, by: person).pause && Imports::Decisions.new(prepared, by: person).release } }
      end

      run = automate(due)

      expect(operations).to be_empty
      expect(run.counts).to include("activations_done" => 0)
      expect(status_of(draft)).to eq("DRAFT")
    end

    it "is never a person's, nor an earlier run's" do
      draft = drafts!(1).sole
      check = Imports::Automation::ActivationCheck.new(now: due)
      persons = draft.shop_pushes.create!(dry_run: true, status: "planned", action: "activate", started_by: person, finished_at: due - 10.minutes, created_at: due - 10.minutes,
                                          steps: [ { "name" => "activate", "status" => "planned" } ])
      earlier = draft.shop_pushes.create!(dry_run: true, status: "planned", action: "activate", started_by: "scheduled run", finished_at: due - 2.minutes,
                                          created_at: due - 2.minutes, steps: [ { "name" => "activate", "status" => "planned" } ])
      allow(check).to receive(:refusal).and_return(nil)

      expect(check.write_refusal(draft, persons, since: due - 1.minute).code).to eq("not_own_dry_run")
      expect(check.write_refusal(draft, earlier, since: due - 1.minute).code).to eq("not_own_dry_run")
    end
  end

  describe "an error" do
    it "of one draft's work leaves that draft to the next business day, and the run goes on with the next" do
      first, second = drafts!(1, 2)
      allow(Stock::Status).to receive(:rows).and_wrap_original do |original, scope, **options|
        raise ArgumentError, "secret detail" if scope.to_sql.include?(%("prepared_product_id" = #{first.id}))

        original.call(scope, **options)
      end

      run = automate(due)

      expect(run).to have_attributes(status: "failed", activate_stop: nil, activation_errors: [ first.id ])
      expect(run.counts).to include("activations_done" => 1)
      expect([ status_of(first), status_of(second) ]).to eq(%w[DRAFT ACTIVE])
      expect(codes(run)).to include("activation_error")
      expect(run.notes.to_s).not_to include("secret detail")
      expect(events("import.automation_activation_error").sole.last).to eq(run: run.id, prepared_product: first.id, error: "ArgumentError")

      allow(Stock::Status).to receive(:rows).and_call_original
      travel_to(due + 1.hour) { expect(Imports::Automation::ActivationCheck.new.refusal(first.reload)&.code).to eq("activation_error") }
      run = automate(due + 1.day)
      expect(run.counts).to include("activations_done" => 1)
      expect(status_of(first)).to eq("ACTIVE")
    end

    it "of the activations as a whole is noted, and the run goes on with the preparation, the dry runs and the drafts" do
      drafts!(1)
      listing(2)
      allow_any_instance_of(Imports::Automation::ActivationCheck).to receive(:candidate_ids).and_raise(ArgumentError, "secret detail")

      run = automate(due)

      expect(run).to have_attributes(status: "failed", activate_stop: "activation_error")
      expect(run.counts).to include("drafts_created" => 1)
      expect(run.notes.to_s).not_to include("secret detail")
      expect(events("import.automation_activations_failed").sole.last).to eq(run: run.id, error: "ArgumentError")
    end
  end

  describe "beside the drafts" do
    it "a failed activation does not end the drafts: their own gates decide" do
      drafts!(1)
      listing(2)
      time_out_on_status!

      run = automate(due)

      expect(run).to have_attributes(status: "blocked", activate_stop: "write_failed", write_stop: nil)
      expect(run.counts).to include("activations_failed" => 1, "drafts_created" => 1)
    end

    it "sends Seal nothing and no mutation but the status, and builds the writing clients from the confirmation" do
      drafts!(1)
      allow(Seal::Client).to receive(:new).and_call_original

      automate(due)

      expect(operations).to eq(%w[UpdateProduct])
      expect(Seal::Client).not_to have_received(:new).with(hash_including(allow_writes: true))
      expect(a_request(:any, /seal/)).not_to have_been_made
    end
  end
end
