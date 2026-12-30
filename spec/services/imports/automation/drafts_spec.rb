require "rails_helper"

# Stage 2 of the scheduled run (#28): after its dry runs, it creates the new
# products nothing stands in the way of as drafts, on its own dry runs, once
# per product, within its limits, and stops at the first doubt. Against the
# stand-in shop and Seal only: no key, no shop.
RSpec.describe Imports::Automation::Drafts do
  CHARACTERS = %w[Messmer Malenia Radahn Godrick Rennala Ranni Morgott Mohg Rykard Melina].freeze

  # Every stage that creates drafts creates them alike (#29: activate is drafts
  # wherever drafts are concerned).
  FeedSettings::IMPORT_AUTOMATION_DRAFT_STAGES.each do |stage|
    context "in the stage #{stage}" do
      let(:stage) { stage }

      let(:supplier) { create(:fnc_supplier) }
      # The start of 2026-12-10 in the business time zone (Europe/Berlin).
      let(:midnight) { Time.utc(2026, 12, 9, 23) }
      let(:released) do
        { "IMPORT_AUTOMATION" => stage, "IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP, "IMPORT_AUTOMATION_SINCE" => "2026-12-10",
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
        # Each listing is another character, so that no draft looks like another to the shop's search.
        stub_openai_pipeline("product_analysis" => lambda do |body|
          number = openai_text(body)[/Statue (\d+)/, 1].to_i
          openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge("characters" => [ { "name" => CHARACTERS.fetch(number), "confidence" => "high" } ])))
        end)
        allow(EventLog).to receive(:write).and_wrap_original do |original, level, event, context|
          logged << [ level, event, context ]
          original.call(level, event, context)
        end
      end

      # A listing in stock at the supplier, first seen on 2026-12-10, of a
      # studio the shop has (open_shop), unless its number is above 6.
      def listing(number, **attributes)
        supplier_listing(
          supplier: supplier, original_title: "Elden Ring Statue #{number}", franchise: "Elden Ring", studio: "Studio #{number}",
          release_date: Date.new(2027, 6, 30), release_date_precision: "day", first_seen_at: midnight + number.hours, availability: "in_stock", **attributes
        )
      end

      def ready(number, **attributes) = prepare(listing(number, **attributes)).prepared.tap { |prepared| expect(prepared.state).to eq("ready") }

      # The stand-in shop, with a manufacturer entry for studios 1 to 6, read as the operator reads it.
      def open_shop(**options)
        @shop = WritableShop.new(self, **options)
        (1..6).each do |number|
          shop.entries << { "id" => "gid://shopify/Metaobject/#{2100 + number}", "handle" => "studio-#{number}", "displayName" => "Studio #{number}", "type" => "vendor_manufacturer" }
        end
        Shopify::ReferenceSync.call(client: shopify_client)
        shopify_requests.clear
        @shop
      end

      # The same shop with the letters A and B among its editions.
      def open_shop_with_letters
        open_shop
        %w[A B].each_with_index { |name, index| shop.entries << { "id" => "gid://shopify/Metaobject/#{4900 + index}", "handle" => name.downcase, "displayName" => name, "type" => "edition" } }
        Shopify::ReferenceSync.call(client: shopify_client)
        shopify_requests.clear
      end

      def automate(env = {}) = run_with(env)
      def run_with(env, **options) = with_env(released.merge(env)) { Imports::Automation::Run.new(workspaces: import_workspaces, **options).call.run }
      def scheduled = ShopPush.where(started_by: Imports::Automation::BY).order(:id)
      def writes = ShopPush.where(dry_run: false).order(:id)
      def created = shop.mutations.count { |name, _| name == "CreateProduct" }
      def attempts = ScheduledDraft.order(:id)
      def codes(run) = run.notes.map { |note| note["code"] }
      def events(name) = logged.select { |_level, event, _context| event == name }
      def operations(from = 0) = shop.mutations.drop(from).map(&:first)

      # The products a business day counts: attempts of other products, begun at the times given.
      def earlier_attempts(*times, status: "done")
        run = ImportRun.create!(stage: "drafts", status: "done", trigger: "cli", started_at: times.min, finished_at: times.max, batch_limit: 1)
        times.each do |at|
          prepared = create(:prepared_product)
          preview = prepared.shop_pushes.create!(dry_run: true, status: "planned", started_by: Imports::Automation::BY, finished_at: at)
          ScheduledDraft.create!(prepared_product: prepared, import_run: run, preview: preview, shop_domain: ShopifyHelpers::SHOP, started_at: at, status: status, finished_at: at)
        end
      end

      describe "a ready listing" do
        it "is created as a draft on the run's own dry run, as a person's push creates it, and linked" do
          open_shop
          listing(1)

          run = automate

          expect(run).to have_attributes(status: "done", stage: stage, write_stop: nil)
          expect(run.counts).to include("dry_runs_create" => 1, "drafts_created" => 1, "drafts_failed" => 0, "drafts_left" => 0, "drafts_waiting" => 0)
          preview, write = scheduled.to_a
          expect(preview).to have_attributes(dry_run: true, status: "planned", action: "create")
          expect(write).to have_attributes(dry_run: false, status: "done", action: "create", started_by: "scheduled run")
          prepared = write.prepared_product
          expect(prepared.shop_product).to have_attributes(origin: "created", linked_by: "scheduled run", shopify_product_id: shop.product["id"])
          expect(shop.product["status"]).to eq("DRAFT")
          expect(StockEntry.where(reason: "starting_stock").sum(:quantity_after)).to eq(2)
          expect(attempts.sole).to have_attributes(prepared_product_id: prepared.id, import_run_id: run.id, preview_id: preview.id, shop_push_id: write.id,
                                                   status: "done", shop_domain: ShopifyHelpers::SHOP)
          expect(attempts.sole.finished_at).to be_present
          # Only approved images are sent.
          expect(shop.product["media"].size).to eq(prepared.images.where(status: "approved").count)
          expect(events("import.automation_draft").sole).to match([ :info, "import.automation_draft", a_hash_including(run: run.id, prepared_product: prepared.id, status: "done") ])

          # A person's push of another such listing sends the same mutations, in the same order.
          sent = shop.mutations.size
          other = ready(2)
          Shopify::Push.new(by: person, client: shopify_client(allow_mutations: true), seal: Seal::Client.new(token: nil), write: true).call(other)
          expect(operations(sent)).to eq(operations.first(sent))
        end

        # #117: what the letters stand for is part of the description the creating write sends,
        # and nothing adds it afterwards. A product prepared before the step existed has no
        # lines yet: the run writes them first.
        it "is prepared first where the lines of its letters are due, and created with its list" do
          store_shop_values(editions: %w[A B Regular])
          values = [ "A: Tokomaki", "B: Sufolaki" ]
          prepared = ready(1, variants: values.each_with_index.map { |value, index| { variant_key: "v#{index}", name: value, options: { "Version" => value }, full_price: BigDecimal("300") } })
          PreparedVersionLine.where(prepared_product: prepared).delete_all
          prepared.steps.where(name: "version_lines").delete_all
          open_shop_with_letters

          run = automate

          expect(run.counts).to include("drafts_created" => 1)
          expect(prepared.steps.find_by!(name: "version_lines")).to be_succeeded
          expect(shop.sent("CreateProduct").sole["input"]["descriptionHtml"]).to end_with("<h4>Versions</h4>\n<ul>\n  <li>A: Tokomaki</li>\n  <li>B: Sufolaki</li>\n</ul>")
        end

        # The run's preparation did not get to it (its limit, its time): no dry run of the run
        # plans it, and it is not created without its list.
        it "is not created while the lines of its letters are due and the run did not prepare it" do
          store_shop_values(editions: %w[A B Regular])
          values = [ "A: Tokomaki", "B: Sufolaki" ]
          prepared = ready(1, variants: values.each_with_index.map { |value, index| { variant_key: "v#{index}", name: value, options: { "Version" => value }, full_price: BigDecimal("300") } })
          PreparedVersionLine.where(prepared_product: prepared).delete_all
          prepared.steps.where(name: "version_lines").delete_all
          open_shop_with_letters
          nothing = Imports::Automation::Selection::Batch.new(listings: [], prepared: [], listings_waiting: 0, prepared_waiting: 1, left_to_person: 0, since: Date.new(2026, 12, 10))
          allow_any_instance_of(Imports::Automation::Selection).to receive(:call).and_return(nothing)

          run = automate

          expect(created).to eq(0)
          expect(attempts).to be_empty
          expect(scheduled.sole).to have_attributes(dry_run: true, status: "blocked")
          expect(scheduled.sole.problems.map { |problem| problem["code"] }).to eq(%w[preparation_due])
          expect(Imports::Automation::DraftCheck.new(since: Date.new(2026, 12, 10)).refusal(prepared.reload, scheduled.sole).code).to eq("dry_run_blocked")
          expect(run.status).to eq("done")
        end

        it "gets its instalment plan from Seal where it is a pre-order" do
          open_shop
          listing(1, availability: "preorder")
          seal_with

          run = automate("SEAL_API_TOKEN" => SealHelpers::SEAL_TOKEN)

          expect(run.counts).to include("drafts_created" => 1)
          expect(writes.sole.steps.detect { |step| step["name"] == "selling_plan" }).to include("status" => "ok")
          expect(@seal_append).to have_been_made.once
        end

        it "is not created by the stage dry_run, which builds no writing client and sends what stage 1 sent" do
          open_shop
          listing(1)
          allow(Shopify::Client).to receive(:new).and_call_original
          allow(Seal::Client).to receive(:new).and_call_original

          run = automate("IMPORT_AUTOMATION" => "dry_run")

          expect(run).to have_attributes(status: "done", stage: "dry_run", write_stop: nil)
          expect(shop.mutations).to be_empty
          expect(attempts).to be_empty
          expect(run.counts).to include("dry_runs_create" => 1, "drafts_created" => 0)
          expect(Shopify::Client).not_to have_received(:new).with(hash_including(allow_mutations: true))
          expect(Seal::Client).not_to have_received(:new).with(hash_including(allow_writes: true))
          expect(shopify_requests.flat_map { |body| Shopify::Document.operations(body["query"]) }.uniq).to eq(%w[query])
        end

        it "is created only in a stage that creates drafts, whatever its spelling, and nothing else writes" do
          open_shop
          listing(1)
          %w[publish draft activated yes on dry_run off].each do |value|
            automate("IMPORT_AUTOMATION" => value)
            expect(shop.mutations).to be_empty, value
          end
          expect(attempts).to be_empty

          automate("IMPORT_AUTOMATION" => " #{stage.upcase} ")
          expect(created).to eq(1)
        end

        it "is created only for the shop the owner named, which must be the configured one" do
          open_shop
          listing(1)

          [ nil, "another-shop.myshopify.com", "handsomecake.com" ].each do |value|
            run = automate("IMPORT_AUTOMATION_SHOP" => value)
            expect(run).to have_attributes(status: "done", write_stop: "shop_not_named")
            expect(codes(run)).to include("shop_not_named")
          end
          expect(shop.mutations).to be_empty
          expect(attempts).to be_empty

          automate("IMPORT_AUTOMATION_SHOP" => " https://#{ShopifyHelpers::SHOP.upcase}/ ")
          expect(created).to eq(1)
          expect(attempts.sole.shop_domain).to eq(ShopifyHelpers::SHOP)
        end
      end

      describe "what holds a product back" do
        it "is each reason a person settles: nothing is sent, and nothing is attempted" do
          open_shop
          held = ready(1)
          held.update!(hold: "paused")
          asked = ready(2)
          asked.shop_push_requests.create!(dry_run: true, requested_by: person, created_at: 1.minute.ago)
          queued = ready(3)
          queued.update_columns(run_requested_at: 1.minute.ago)
          proposed = ready(4)
          SuccessorCandidate.create!(prepared_product: create(:prepared_product), successor: proposed)
          named = ready(5)
          named.variants.each { |variant| variant.update_columns(field_origins: variant.field_origins.merge("edition" => "model")) }
          studio = ready(9, studio: "Dragn Studio")

          run = automate

          expect(shop.mutations).to be_empty
          expect(attempts).to be_empty
          expect(run.counts).to include("drafts_created" => 0, "drafts_waiting" => 0)
          expect(Imports::Automation::DraftCheck.new(since: Date.new(2026, 12, 10)).summary["waiting"]).to include("successor_open" => 1, "variant_values_from_model" => 1, "studio_alike" => 1)
          expect(scheduled.where(prepared_product: studio).last.notes.map { |note| note["code"] }).to include("studio_to_create", "studio_alike")
        end

        it "takes a value a model named under the owner's switch, and one a person set" do
          open_shop
          named = ready(1)
          named.variants.each { |variant| variant.update_columns(field_origins: variant.field_origins.merge("color" => "model")) }
          corrected = ready(2)
          corrected.variants.each { |variant| variant.update_columns(field_origins: variant.field_origins.merge("color" => "manual")) }

          automate
          expect(writes.map(&:prepared_product_id)).to eq([ corrected.id ])

          automate("IMPORT_AUTOMATION_MODEL_VARIANTS" => "true")
          expect(writes.map(&:prepared_product_id)).to eq([ corrected.id, named.id ])
        end

        it "is a letter a model explained from the photos, until the owner's switch is on or a person wrote the line" do
          store_shop_values(editions: %w[A B Regular])
          stub_openai_pipeline("version_lines" => ->(body) { openai_version_lines(body, { "A" => "red dress", "B" => "blue dress" }) })
          lettered = %w[A B].map { |value| { variant_key: value.downcase, name: value, options: { "Version" => value }, full_price: BigDecimal("300") } }
          read = ready(1, variants: lettered)
          expect(read.version_lines.map { |row| row.origin_of("text") }).to eq(%w[model model])
          open_shop_with_letters

          run = automate
          expect(shop.mutations).to be_empty
          expect(attempts).to be_empty
          expect(run.counts).to include("drafts_created" => 0)
          expect(Imports::Automation::DraftCheck.new(since: Date.new(2026, 12, 10)).summary["waiting"]).to include("version_lines_from_model" => 1)

          automate("IMPORT_AUTOMATION_MODEL_VARIANTS" => "true")
          expect(writes.map(&:prepared_product_id)).to eq([ read.id ])
        end

        it "is a dry run that found the product in the shop, and a step it could not plan" do
          prepared = ready(1)
          sku = prepared.variants.sole.sku
          open_shop(products: [ shop_product(title: "Another statue", variants: [ shop_variant("sku" => sku) ]) ])
          listing(2, availability: "preorder")
          seal_with(name: "Another rule")

          run = automate("SEAL_API_TOKEN" => SealHelpers::SEAL_TOKEN)

          expect(scheduled.where(prepared_product: prepared).last).to have_attributes(status: "blocked")
          expect(shop.mutations).to be_empty
          expect(attempts).to be_empty
          expect(run.counts).to include("drafts_created" => 0)
          expect(Imports::Automation::DraftCheck.new(since: Date.new(2026, 12, 10)).summary["waiting"]).to include("step_not_planned" => 1)
        end

        # #104: the shop has it under a shorter name.
        it "is a product of the shop whose shorter name agrees: its dry run is blocked, and nothing is attempted" do
          stub_const("CHARACTERS", [ nil, "Malenia Blade of Miquella" ])
          prepared = ready(1)
          open_shop(products: [ shop_product(title: "Elden Ring - Malenia | 1:4 Resin Statue | by Studio 1", vendor: "Studio 1") ])

          run = automate

          expect(run.counts).to include("dry_runs_blocked" => 1, "drafts_created" => 0)
          blocked = scheduled.where(prepared_product: prepared).last
          expect(blocked.problems.select { |problem| problem["blocks"] }.sole).to include("code" => "similar_in_shop", "detail" => a_string_including("may be this statue"))
          expect(Imports::Automation::DraftCheck.new(since: Date.new(2026, 12, 10)).refusal(prepared.reload, blocked).code).to eq("dry_run_blocked")
          expect(shop.mutations).to be_empty
          expect(attempts).to be_empty
        end

        it "is the draft the run created a moment before for the same statue: the second write reads the shop itself" do
          stub_const("CHARACTERS", [ nil, "Malenia", "Malenia Blade of Miquella" ])
          open_shop
          listing(1, studio: "Studio 1")
          listing(2, studio: "Studio 1")

          run = automate

          expect(run.counts).to include("dry_runs_create" => 2, "drafts_created" => 1)
          expect(created).to eq(1)
          expect(shop.products.size).to eq(1)
          second = writes.last
          expect(writes.map(&:status)).to eq(%w[done blocked])
          expect(second.problems.select { |problem| problem["blocks"] }.sole).to include("code" => "similar_in_shop", "detail" => a_string_including(shop.product["id"]))
        end

        # That a new product is listed at once is assumed (Shopify::ExistingProducts::RECENT).
        it "is any other product while the shop's list lacks the draft the run created a moment before" do
          open_shop
          listing(1)
          listing(2)
          shop.on("CreateProduct") { shop.unlisted.replace(shop.products.keys) }

          run = automate

          expect(run.counts).to include("dry_runs_create" => 2, "drafts_created" => 1, "drafts_blocked" => 1)
          expect(run).to have_attributes(status: "done", write_stop: "write_blocked")
          expect(created).to eq(1)
          expect(writes.last.blockers.sole).to include("code" => "shop_not_read", "detail" => a_string_including("#{shop.product['id']}, which the import created"))
        end

        it "is a pre-order without Seal: it gets no dry run, so no draft" do
          open_shop
          listing(1, availability: "preorder")

          run = automate

          expect(codes(run)).to include("seal_not_configured")
          expect(shop.mutations).to be_empty
          expect(attempts).to be_empty
        end

        it "is a product a person pushed: the run completes nothing and creates nothing beside it" do
          open_shop
          prepared = ready(1)
          Shopify::Push.new(by: person, client: shopify_client(allow_mutations: true), seal: Seal::Client.new(token: nil), write: true).call(prepared)
          ShopPush.update_all(created_at: 2.hours.ago)
          sent = shop.mutations.size

          run = automate

          expect(shop.mutations.size).to eq(sent)
          expect(shop.products.size).to eq(1)
          expect(attempts).to be_empty
          expect(scheduled.sole).to have_attributes(dry_run: true, action: "complete")
          expect(run.counts).to include("drafts_created" => 0)
        end

        # #114: the run's own dry run may read the listing again, which may date it.
        { "the candidates were read" => [ Imports::Automation::DraftCheck, :candidates ], "its dry run" => [ described_class, :own_dry_run ] }.each do |moment, (owner, step)|
          it "is a listing dated as old at first sight after #{moment}" do
            open_shop
            ready(1)
            dated = 0
            allow_any_instance_of(owner).to receive(step).and_wrap_original do |original, *arguments|
              original.call(*arguments).tap do |found|
                found.load if found.is_a?(ActiveRecord::Relation)
                dated += Product.update_all(first_picture_at: midnight - 1.year)
              end
            end

            automate

            expect(dated).to be_positive
            expect(scheduled.where(dry_run: true)).to be_present
            expect(shop.mutations).to be_empty
            expect(writes).to be_empty
            expect(attempts).to be_empty
          end
        end

        it "is a product another session holds: the run leaves it, and nothing is created twice" do
          open_shop
          prepared = ready(1)
          automate("IMPORT_AUTOMATION" => "dry_run")
          expect(scheduled.sole).to have_attributes(status: "planned", action: "create")

          other_session do |connection|
            connection.exec("SELECT pg_advisory_lock(#{Imports::Lock::NAMESPACE}, #{prepared.id})")
            run = automate
            expect(run.counts).to include("drafts_left" => 1, "drafts_created" => 0, "drafts_waiting" => 0)
          end
          expect(shop.mutations).to be_empty
          expect(attempts).to be_empty
        end
      end

      describe "the dry run a write rests on" do
        it "is the run's own: a person's dry run is followed by one of the run" do
          open_shop
          prepared = ready(1)
          persons = Shopify::Push.new(by: person, client: shopify_client, seal: Seal::Client.new(token: nil)).call(prepared)
          ShopPush.where(id: persons.id).update_all(created_at: 31.minutes.ago)

          automate

          write = writes.sole
          expect(attempts.sole.preview).to have_attributes(started_by: "scheduled run", dry_run: true)
          expect(attempts.sole.preview_id).to be > persons.id
          expect(write.status).to eq("done")
        end

        it "is one of this run: a dry run of an earlier run, minutes old, is not written on" do
          open_shop
          prepared = ready(1)
          automate("IMPORT_AUTOMATION" => "dry_run")
          earlier = scheduled.where(prepared_product: prepared).sole
          # Younger than a day and than the product's last change: the dry runs of the run do not make it again.
          ShopPush.where(id: earlier.id).update_all(created_at: 5.minutes.ago)
          PreparedProduct.update_all(updated_at: 10.minutes.ago)
          ImportStep.update_all(finished_at: 10.minutes.ago)

          run = automate

          expect(writes.sole.status).to eq("done")
          expect(attempts.sole.preview_id).not_to eq(earlier.id)
          expect(attempts.sole.preview).to have_attributes(started_by: "scheduled run", dry_run: true)
          expect(attempts.sole.preview.created_at).to be >= run.started_at
        end

        it "is never a person's, also one of a few minutes that nothing else would hold back" do
          open_shop
          prepared = ready(1)
          persons = Shopify::Push.new(by: person, client: shopify_client, seal: Seal::Client.new(token: nil)).call(prepared)
          ShopPush.where(id: persons.id).update_all(created_at: 5.minutes.ago)
          allow(Imports::Automation).to receive(:person_at?).and_return(false)

          # Where the person's dry run is the latest push, the drafts make their own.
          run = ImportRun.create!(stage: "drafts", status: "running", trigger: "cli", started_at: Time.current, batch_limit: 1)
          own = instance_double(Imports::Automation::DryRuns)
          expect(own).to receive(:make_for).with(prepared).and_return(:made_by_the_run)
          drafts = described_class.new(run: run, dry_runs: own, now: -> { Time.current }, elapsed: -> { 0 })
          expect(with_env(released) { drafts.send(:own_dry_run, prepared.reload) }).to eq(:made_by_the_run)
          run.destroy!

          automate

          expect(attempts.sole.preview).to have_attributes(started_by: "scheduled run", dry_run: true)
          expect(attempts.sole.preview_id).to be > persons.id
          expect(writes.sole.status).to eq("done")
        end

        it "is checked by the write itself: another product's dry run, or another shop, sends nothing" do
          open_shop
          first = ready(1)
          second = ready(2)
          automate("IMPORT_AUTOMATION" => "dry_run")
          run = ImportRun.order(:id).last
          drafts = described_class.new(run: run, dry_runs: nil, now: -> { Time.current }, elapsed: -> { 0 })
          own = scheduled.where(prepared_product: first).last
          others = scheduled.where(prepared_product: second).last
          expect([ own, others ]).to all(have_attributes(dry_run: true, status: "planned"))

          refused = with_env(released) { drafts.send(:write, first, others) }
          elsewhere = with_env(released.merge("IMPORT_AUTOMATION_SHOP" => "another-shop.myshopify.com")) { drafts.send(:write, first, own) }

          [ refused, elsewhere ].each do |push|
            expect(push).to have_attributes(dry_run: false, status: "blocked", prepared_product_id: first.id)
            expect(push.problems.map { |problem| problem["code"] }).to eq([ "push_not_confirmed" ])
          end
          expect(shop.mutations).to be_empty
        end

        it "is outdated by a decision made after it: the write is blocked and sends nothing" do
          open_shop
          prepared = ready(1)
          allow_any_instance_of(Imports::Automation::DraftCheck).to receive(:write_refusal).and_wrap_original do |original, *arguments|
            original.call(*arguments).tap { ImportDecision.create!(prepared_product: prepared, action: "note", decided_by: person, created_at: Time.current) }
          end

          run = automate

          expect(shop.mutations).to be_empty
          expect(writes.sole).to have_attributes(status: "blocked")
          expect(writes.sole.problems.map { |problem| problem["code"] }).to include("preview_outdated")
          expect(attempts.sole.status).to eq("blocked")
          expect(run).to have_attributes(write_stop: "write_blocked", status: "done")
          expect(run.counts).to include("drafts_blocked" => 1)
        end

        it "sends the supplier nothing in the write, also where the listing's reading became too old after the dry run" do
          open_shop
          listing(1)
          allow_any_instance_of(Imports::Automation::DraftCheck).to receive(:write_refusal).and_wrap_original do |original, *arguments|
            original.call(*arguments).tap { Product.update_all(last_scraped_at: 3.days.ago) }
          end

          run = automate

          expect(shop.mutations).to be_empty
          expect(writes.sole).to have_attributes(status: "blocked")
          expect(writes.sole.problems.map { |problem| problem["code"] }).to include("stock_undecided")
          expect(run).to have_attributes(write_stop: "write_blocked")
          expect(a_request(:any, /fanaticanimestore/)).not_to have_been_made
          expect(SyncRun.count).to eq(0)
        end
      end

      # The scheduled run creates a studio the shop lacks, with its product (owner, 2026-12-27, #159).
      describe "a studio the shop does not have" do
        def entries = shop.sent("CreateEntry").map { |input| input.dig("metaobject", "fields", 0, "value") }
        def manufacturers = shop.products.values.map { |product| product["metafields"]["nodes"].detect { |field| field["key"] == "manufacturer" }["value"] }
        def reason(prepared) = with_env(released) { Imports::Automation::DraftCheck.new.verdicts.to_h[prepared.id]&.code }
        # An entry a person creates in the shop after the run's dry runs, before the drafts.
        def meanwhile(name)
          allow_any_instance_of(Imports::Automation::DraftCheck).to receive(:candidates).and_wrap_original do |original|
            shop.add_entry("vendor_manufacturer", name) if shop.entries.none? { |entry| entry["displayName"] == name }
            original.call
          end
        end

        it "is created with its name, right before the product, after the shop's studios were read anew" do
          open_shop
          listing(1, studio: "Wonder Moon Studio")

          run = automate

          expect(run).to have_attributes(status: "done", write_stop: nil)
          expect(run.counts).to include("drafts_created" => 1, "drafts_left" => 0)
          expect(operations.first(2)).to eq(%w[CreateEntry CreateProduct])
          expect(shop.sent("CreateEntry").sole).to eq("metaobject" => {
            "type" => "vendor_manufacturer", "fields" => [ { "key" => "name", "value" => "Wonder Moon Studio" } ], "capabilities" => { "publishable" => { "status" => "ACTIVE" } }
          })
          expect(manufacturers).to eq([ shop.entries.last["id"] ])
          # Once before the attempt, and once more as the last request before the creation.
          names = shopify_operations
          expect(names.count("PushEntries")).to eq(2)
          expect(names[names.index("CreateEntry") - 1]).to eq("PushEntries")
          expect(attempts.sole.status).to eq("done")
        end

        it "is one entry for two products of it: the second takes the first one's, in the same run, and keeps its attempt until then" do
          open_shop
          listing(1, studio: "Wonder Moon Studio")
          listing(2, studio: "Wonder Moon Studio")

          run = automate

          expect(entries).to eq([ "Wonder Moon Studio" ])
          expect(run).to have_attributes(status: "done", write_stop: nil)
          expect(run.counts).to include("drafts_created" => 2, "drafts_blocked" => 0, "drafts_left" => 0)
          expect(manufacturers.uniq).to eq([ shop.entries.last["id"] ])
          expect(attempts.map(&:status)).to eq(%w[done done])
          expect(attempts.last.preview.steps.map { |step| step["name"] }).not_to include("create_entry")
        end

        it "is one entry for two products of it in two runs" do
          open_shop
          listing(1, studio: "Wonder Moon Studio")
          listing(2, studio: "Wonder Moon Studio")

          2.times { automate("IMPORT_AUTOMATION_DRAFTS_PER_RUN" => "1") }

          expect(entries).to eq([ "Wonder Moon Studio" ])
          expect(attempts.map(&:status)).to eq(%w[done done])
        end

        it "waits for a person where the shop has one with nearly the same name, also one the run itself has just created" do
          open_shop
          older = ready(1, studio: "Badger (BGX) Studio")
          listing(2, studio: "Badger Studio")

          run = automate

          expect(entries).to eq([ "Badger Studio" ])
          expect(run.counts).to include("drafts_created" => 1, "drafts_left" => 1)
          expect(attempts.pluck(:prepared_product_id)).not_to include(older.id)
          expect(reason(older)).to eq("studio_alike")
          # A person who says it is another studio pushes it: nothing keeps them from it.
          push = Shopify::Push.new(by: person, client: shopify_client(allow_mutations: true), seal: Seal::Client.new(token: nil), write: true).call(older)
          expect(push.status).to eq("done")
          expect(entries).to eq([ "Badger Studio", "Badger (BGX) Studio" ])
        end

        it "is the shop's own where a person created it meanwhile: found before the attempt, and none is created" do
          open_shop
          listing(1, studio: "Wonder Moon Studio")
          meanwhile("Wonder-Moon Studio")

          run = automate

          expect(entries).to be_empty
          expect(run.counts).to include("drafts_created" => 1)
          expect(manufacturers).to eq([ shop.entries.last["id"] ])
          expect(ShopReference.find_by!(shop_id: shop.entries.last["id"]).data).to eq("created_by_import" => false)
        end

        it "waits where one with nearly the same name was created meanwhile: nothing is sent, no attempt is used" do
          open_shop
          prepared = ready(1, studio: "Wonder Moon Studio")
          meanwhile("Wonder Mon Studio")

          run = automate

          expect(shop.mutations).to be_empty
          expect(attempts).to be_empty
          expect(run).to have_attributes(status: "done", write_stop: nil)
          expect(run.counts).to include("drafts_left" => 1, "drafts_waiting" => 0)
          expect(reason(prepared)).to eq("studio_alike")
        end

        it "is not created where the shop's studios are not read to the end: no attempt is used, and other products go on" do
          open_shop
          first = ready(2, studio: "Wonder Moon Studio")
          second = ready(3, studio: "Silver Otter Studio")
          other = ready(1)
          cut = shopify_ok({ "metaobjects" => { "nodes" => [], "pageInfo" => nil } })
          endless = shopify_ok({ "metaobjects" => ShopifyHelpers.page([ ShopifyHelpers.entry(1, "a", "A") ], more: true, cursor: "again") })
          [ cut, endless ].each_with_index do |answer, index|
            shop.respond("PushEntries", answer)
            shopify_requests.clear
            run = automate

            expect(entries).to be_empty
            expect(codes(run).count("studios_not_read")).to eq(1)
            expect(run).to have_attributes(status: "done", write_stop: nil)
            expect(run.counts).to include("drafts_left" => 2, "drafts_created" => index.zero? ? 1 : 0)
            # Once a run: the second product with a new studio does not ask again.
            expect(shopify_operations.count("PushEntries")).to eq(index.zero? ? 1 : 40)
          end
          expect(attempts.map(&:prepared_product_id)).to eq([ other.id ])

          shop.respond("PushEntries", nil)
          automate
          expect(attempts.map(&:prepared_product_id)).to match_array([ other.id, first.id, second.id ])
        end

        it "is not created where the shop fails while they are read: the run sends nothing further, and no attempt is used" do
          open_shop
          listing(1, studio: "Wonder Moon Studio")
          shop.respond("PushEntries", shopify_denied("metaobjects", "read_metaobjects"))

          run = automate

          expect(shop.mutations).to be_empty
          expect(attempts).to be_empty
          expect(run).to have_attributes(status: "blocked", shop_stop: "shop_refused")
        end

        it "is not created where one was found right before the request: the write is blocked, and says which" do
          open_shop
          listing(1, studio: "Wonder Moon Studio")
          asked = 0
          # The dry run asks for the type once, and the write once more before it reads the studios.
          shop.on("PushEntryType") { shop.add_entry("vendor_manufacturer", "Wonder Moons Studio") if (asked += 1) == 2 }

          run = automate

          expect(shop.mutations).to be_empty
          expect(writes.sole).to have_attributes(status: "blocked")
          expect(writes.sole.blockers.sole).to include("code" => "studio_in_shop", "detail" => "The shop has \"Wonder Moons Studio\", read right before \"Wonder Moon Studio\" was to be created. Nothing was sent.")
          expect(run).to have_attributes(write_stop: "write_blocked", status: "done")
        end

        it "is not created where the reading right before the request does not end: the write is blocked, and says so" do
          open_shop
          listing(1, studio: "Wonder Moon Studio")
          asked = 0
          shop.respond("PushEntries") { shopify_ok({ "metaobjects" => { "nodes" => [], "pageInfo" => ((asked += 1) == 1 ? { "hasNextPage" => false } : nil) } }) }

          automate

          expect(shop.mutations).to be_empty
          expect(writes.sole.blockers.sole).to include("code" => "studio_in_shop", "detail" => a_string_starting_with("The shop's list of studios came without its end"))
          expect(PlainWords::Pushes.call(writes.sole.blockers).sole.sentences.join(" ")).to start_with("The scheduled run created no studio, because it could not read all studios of the shop first. Nothing was sent.")
        end

        # Nothing was sent, so nothing is in doubt (#88 is about a write whose request went out).
        it "is not created where the shop fails at the reading right before the request: blocked, no doubt for the day, and a person may push" do
          { "a 503" => { status: 503, body: "" }, "a refusal" => shopify_denied("metaobjects", "read_metaobjects") }.each_with_index do |(what, answer), index|
            open_shop
            prepared = ready(index + 1, studio: "#{%w[Wonder Silver][index]} Otter Studio")
            asked = 0
            # The first reading, before the attempt, is answered; every later one is not.
            shop.respond("PushEntries") { (asked += 1) == 1 ? shopify_ok({ "metaobjects" => ShopifyHelpers.page([]) }) : answer }

            run = automate

            expect(asked).to be > 1, what
            expect(shop.mutations).to be_empty, what
            push = writes.last
            expect(push).to have_attributes(prepared_product_id: prepared.id, status: "blocked"), what
            expect(push.blockers.sole).to include("code" => "studio_in_shop", "detail" => a_string_matching(/\AThe shop's studios could not be read \(.+\): ".+ Otter Studio" was not created\. Nothing was sent\.\z/)), what
            expect(ScheduledDraft.find_by!(prepared_product_id: prepared.id)).to have_attributes(status: "blocked", doubtful?: false), what
            expect(run).to have_attributes(status: "done", write_stop: "write_blocked"), what
            expect(run.counts).to include("drafts_blocked" => 1, "drafts_failed" => 0), what
            expect(ScheduledDraft.doubtful).to be_empty, what
            expect(Shopify::PushAndActivate.doubt(prepared.reload)).to be_nil, what
          end
        end

        it "is in doubt after all where the write had sent a change before that reading" do
          open_shop
          shop.respond("PushEntries", { status: 503, body: "" })
          writer = Imports::Automation::Writer.new(now: -> { Time.current })
          writer.instance_variable_set(:@client, Imports::Automation::DryRuns::Watch.new(shopify_client))
          entry = { "type" => "vendor_manufacturer", "name" => "Wonder Moon Studio" }

          expect(writer.send(:studio_in_shop, entry, sent: false)).to start_with("The shop's studios could not be read")
          expect { writer.send(:studio_in_shop, entry, sent: true) }.to raise_error(Shopify::Error)
        end

        it "is not created once a person pressed the stop, while the dry run was made or while the studios were read" do
          open_shop
          listing(1, studio: "Wonder Moon Studio")
          stop = -> { AutomationStop.create!(stopped_by: person) }

          # During the dry run, seen before the studios are read: they are not asked for.
          pressed = false
          allow_any_instance_of(Imports::Automation::DraftCheck).to receive(:write_refusal).and_wrap_original do |original, *arguments|
            original.call(*arguments).tap { pressed ||= stop.call }
          end
          run = automate
          expect(pressed).to be_truthy
          expect(shopify_operations).not_to include("PushEntries")
          expect(run.write_stop).to eq("stopped_by_person")
          expect(attempts).to be_empty

          # During the reading, seen before the attempt's row.
          AutomationStop.active.release!(by: person)
          shopify_requests.clear
          shop.on("PushEntries") { stop.call if AutomationStop.active.nil? }
          run = automate
          expect(shopify_operations.count("PushEntries")).to eq(1)
          expect(run.write_stop).to eq("stopped_by_person")
          expect(attempts).to be_empty
          expect(shop.mutations).to be_empty
        end

        it "stays where its product then failed, named in the push, and no later push creates it again" do
          open_shop
          prepared = ready(1, studio: "Wonder Moon Studio")
          shop.refuse("CreateProduct", "Title is invalid")

          run = automate

          expect(run.write_stop).to eq("write_failed")
          expect(attempts.sole.status).to eq("failed")
          expect(writes.sole.steps.first).to include("name" => "create_entry", "status" => "ok", "variables" => { "metaobject" => a_hash_including("fields" => [ { "key" => "name", "value" => "Wonder Moon Studio" } ]) })

          shop.accept("CreateProduct")
          push = Shopify::Push.new(by: person, client: shopify_client(allow_mutations: true), seal: Seal::Client.new(token: nil), write: true).call(prepared)
          expect(push.status).to eq("done")
          expect(entries).to eq([ "Wonder Moon Studio" ])
          expect(manufacturers).to eq([ shop.entries.last["id"] ])
        end

        it "waits before an attempt where the app may not create entries" do
          open_shop(scopes: Shopify::Scopes::INSPECTION + Shopify::Scopes::WRITING)
          prepared = ready(1, studio: "Wonder Moon Studio")
          automate
          expect(reason(prepared)).to eq("draft_would_lack")
          expect(scheduled.last.notes.map { |note| note["code"] }).to include("scopes_missing")
          expect(shop.mutations).to be_empty
          expect(attempts).to be_empty
        end

        it "waits before an attempt where the shop's entries need more than a name" do
          open_shop
          shop.required_fields = %w[country]
          prepared = ready(1, studio: "Wonder Moon Studio")

          automate

          expect(scheduled.last).to have_attributes(dry_run: true)
          expect(scheduled.last.steps.detect { |step| step["name"] == "create_entry" }).to include("status" => "failed", "errors" => [ { "message" => a_string_including("more than a name (country)") } ])
          # Its dry run would not create it: no candidate of the run (DraftCheck#candidates).
          expect(prepared.reload.state).to eq("ready")
          expect(with_env(released) { Imports::Automation::DraftCheck.new.candidates }).to be_empty
          expect(shop.mutations).to be_empty
          expect(attempts).to be_empty
        end
      end

      describe "the limits" do
        it "are a number of attempts a run: what qualified and was not reached waits" do
          open_shop
          (1..4).each { |number| listing(number) }

          run = automate

          expect(created).to eq(3)
          expect(run.counts).to include("drafts_created" => 3, "drafts_waiting" => 1)
          expect(codes(run)).to include("drafts_run_limit")
          expect(run.write_stop).to be_nil

          expect(automate.counts).to include("drafts_created" => 1, "drafts_waiting" => 0)
        end

        it "are a number of attempts a business day, failed ones included, and yesterday's do not count" do
          # Noon of a business day: "two minutes ago" is the same day (#179).
          travel_to(midnight + 1.day + 12.hours) do
            open_shop
            listing(1)
            listing(2)
            today = FeedSettings.business_time_zone.now.beginning_of_day
            earlier_attempts(today + 1.minute, *Array.new(7) { Time.current - 1.minute })
            earlier_attempts(Time.current - 2.minutes, status: "incomplete")
            earlier_attempts(today - 1.minute, today - 2.hours)

            run = automate

            expect(created).to eq(1)
            expect(codes(run)).to include("drafts_day_limit")
            expect(run.counts).to include("drafts_created" => 1, "drafts_waiting" => 1)
          end
        end

        it "is never more than a run or a day may: the time and LATEST_START end the writes" do
          open_shop
          listing(1)
          automate("IMPORT_AUTOMATION" => "dry_run")
          # The run begins at 0; everything after it reads 46 minutes later.
          calls = 0
          clock = -> { (calls += 1) == 1 ? 0 : (described_class::LATEST_START + 1.minute).to_i }

          run = run_with({ "IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS" => "3300" }, clock: clock)

          expect(shop.mutations).to be_empty
          expect(run).to have_attributes(status: "time_box")
          expect(run.counts).to include("drafts_waiting" => 1)
          expect(attempts).to be_empty
        end
      end

      describe "a write that does not read back as done" do
        it "ends the run's writes when the draft is incomplete; the next run writes again" do
          open_shop
          listing(1)
          listing(2)
          shop.images_arrive("PROCESSING")

          run = automate

          expect(created).to eq(1)
          expect(run).to have_attributes(write_stop: "write_incomplete", status: "done")
          expect(run.counts).to include("drafts_incomplete" => 1, "drafts_waiting" => 1)
          expect(attempts.sole.status).to eq("incomplete")

          shop.images_arrive("READY")
          expect(automate.counts).to include("drafts_created" => 1)
          expect(created).to eq(2)
        end

        it "ends the writes for the business day when it failed, and the run is blocked" do
          open_shop
          listing(1)
          listing(2)
          shop.refuse("CreateProduct", "Something went wrong")

          run = automate

          expect(run).to have_attributes(status: "blocked", write_stop: "write_failed")
          expect(run.counts).to include("drafts_failed" => 1)
          expect(attempts.sole.status).to eq("failed")
          expect(events("import.automation_drafts_stopped").last).to eq([ :warn, "import.automation_drafts_stopped", { run: run.id, code: "write_failed" } ])

          shop.instance_variable_get(:@refused).clear
          again = automate
          expect(again).to have_attributes(status: "done", write_stop: "doubt_today")
          expect(attempts.count).to eq(1)

          # The next business day the other product is created; the failed one is never attempted again.
          ScheduledDraft.update_all(started_at: 1.day.ago, finished_at: 1.day.ago)
          later = automate
          expect(later.counts).to include("drafts_created" => 1)
          expect(attempts.count).to eq(2)
          expect(automate.counts).to include("drafts_created" => 0)
          expect(attempts.count).to eq(2)
        end

        it "ends the writes for the day when Seal failed after the creation" do
          open_shop
          listing(1)
          listing(2, availability: "preorder")
          seal_with
          stub_request(:put, %r{sealsubscriptions.*append-product-variants}).to_return(status: 500, body: "{}")

          run = automate("SEAL_API_TOKEN" => SealHelpers::SEAL_TOKEN)

          expect(created).to eq(1)
          expect(run).to have_attributes(status: "blocked", write_stop: "write_failed")
          expect(attempts.sole.status).to eq("failed")
          expect(attempts.sole.prepared_product.shop_product).to be_created
        end
        it "holds for the business day, not the day in UTC: a failure after midnight in Berlin holds a run after midnight in UTC" do
          travel_to(Time.utc(2026, 12, 10, 0, 45)) do
            open_shop
            listing(1)
            # 00:30 on 2026-12-10 in the business time zone; 2026-12-09 in UTC.
            earlier_attempts(Time.utc(2026, 12, 9, 23, 30), status: "failed")

            run = automate

            expect(shop.mutations).to be_empty
            expect(run).to have_attributes(write_stop: "doubt_today")
            expect(attempts.count).to eq(1)
          end
        end
      end

      describe "the shop's client" do
        it "ends the writes for the day when it met an error, whatever the push says" do
          open_shop
          listing(1)
          listing(2)
          shop.on("Publish") { raise Faraday::ConnectionFailed, "reset" }

          run = automate

          expect(created).to eq(1)
          expect(run).to have_attributes(status: "blocked", write_stop: "write_failed")
          expect(run.counts).to include("drafts_failed" => 1)
          expect(attempts.sole.prepared_product.shop_product).to be_created
          expect(run.notes.find { |note| note["code"] == "write_failed" }["detail"]).to include("met an error of the shop (Shopify::RequestError)")
        end

        it "ends the writes for the day where it met an error, also when the push says incomplete" do
          open_shop
          listing(1)
          listing(2)
          shop.images_arrive("PROCESSING")
          allow_any_instance_of(Imports::Automation::Writer).to receive(:draft).and_wrap_original do |original, *arguments|
            original.call(*arguments).tap { original.receiver.client.instance_variable_set(:@error, Shopify::RequestError.new("The request to Shopify failed: ConnectionFailed.")) }
          end

          run = automate

          expect(created).to eq(1)
          # The push read the draft back as incomplete; the attempt is failed, so that the next runs of the day hold (#88).
          expect(writes.last.status).to eq("incomplete")
          expect(attempts.sole).to have_attributes(status: "failed", shop_push_id: writes.last.id)
          expect(run).to have_attributes(status: "blocked", write_stop: "write_failed")
          expect(run.counts).to include("drafts_failed" => 1, "drafts_incomplete" => 0)

          expect(automate.write_stop).to eq("doubt_today")
          expect(created).to eq(1)
        end

        it "is failed where the write raised after its push was recorded, and the next run of the day holds (#88)" do
          open_shop
          listing(1)
          listing(2)
          allow_any_instance_of(Imports::Automation::Writer).to receive(:draft).and_wrap_original do |original, *arguments|
            original.call(*arguments)
            raise ArgumentError, "after the write"
          end

          run = automate

          expect(created).to eq(1)
          expect(attempts.sole).to have_attributes(status: "failed", shop_push_id: writes.last.id)
          expect(run).to have_attributes(status: "blocked", write_stop: "write_failed")
          expect(run.notes.find { |note| note["code"] == "write_failed" }["detail"]).to include("broke off (ArgumentError)")

          expect(automate.write_stop).to eq("doubt_today")
          expect(created).to eq(1)
        end
      end

      describe "one attempt per product" do
        # The shop carried the creation out, and its answer never came.
        it "is a create that timed out: sent once, the attempt closed, nothing created a second time" do
          open_shop
          listing(1)
          shop.on("CreateProduct") { raise Faraday::TimeoutError, "execution expired" }

          run = automate

          expect(created).to eq(1)
          expect(shop.products.size).to eq(1)
          expect(run).to have_attributes(status: "blocked", write_stop: "write_failed")
          expect(attempts.sole).to have_attributes(status: "failed", finished_at: be_present)
          expect(attempts.sole.prepared_product.shop_product).to be_nil

          # The next business day nothing is sent for it: the attempt was made, and the draft stands in the way of its plan.
          shop.on("CreateProduct") { }
          ScheduledDraft.update_all(started_at: 1.day.ago, finished_at: 1.day.ago)
          automate
          expect(created).to eq(1)
          expect(attempts.count).to eq(1)
          expect(scheduled.where(prepared_product: attempts.sole.prepared_product, dry_run: true).last.blockers.map { |problem| problem["code"] })
            .to include("sku_in_shop").or include("title_in_shop")
        end

        it "is all there is: the database refuses a second" do
          open_shop
          listing(1)
          automate
          attempt = attempts.sole

          expect do
            ScheduledDraft.transaction(requires_new: true) do
              ScheduledDraft.create!(prepared_product: attempt.prepared_product, import_run: attempt.import_run, preview: ShopPush.first,
                                     shop_domain: ShopifyHelpers::SHOP, started_at: Time.current)
            end
          end.to raise_error(ActiveRecord::RecordNotUnique)
          expect { attempt.update!(status: "failed") }.to raise_error(ActiveRecord::ReadOnlyRecord)
          expect { attempt.destroy }.to raise_error(ActiveRecord::ReadOnlyRecord)
        end

        it "is closed as unknown by the next run where its process died, and holds the day's writes" do
          open_shop
          listing(1)
          listing(2)
          shop.on("CreateProduct") { raise SignalException, "TERM" }

          expect { automate }.to raise_error(SignalException)

          expect(ImportRun.sole).to have_attributes(status: "interrupted")
          expect(writes.sole).to have_attributes(status: "failed")
          expect(attempts.sole).to have_attributes(status: nil, finished_at: nil, shop_push_id: nil)
          expect(shop.products.size).to eq(1)

          shop.on("CreateProduct") { }
          run = automate

          expect(attempts.sole.status).to eq("unknown")
          expect(run).to have_attributes(status: "blocked", write_stop: "doubt_today")
          expect(codes(run)).to include("draft_unknown", "doubt_today")
          expect(events("import.automation_draft_unknown").sole.last).to include(prepared_product: attempts.sole.prepared_product_id)
          expect(shop.products.size).to eq(1)
          # The draft that exists without a link stands in the way of its product's next plan.
          expect(scheduled.where(prepared_product: attempts.sole.prepared_product, dry_run: true).last.status).to eq("blocked")
        end
      end

      describe "the stop" do
        it "of an administrator holds before the run and between two products, until it is released" do
          open_shop
          listing(1)
          listing(2)
          AutomationStop.stop!(by: person)

          run = automate
          expect(run).to have_attributes(write_stop: "stopped_by_person", status: "done")
          expect(shop.mutations).to be_empty

          AutomationStop.active.release!(by: person)
          shop.on("CreateProduct") { AutomationStop.stop!(by: person) }
          run = automate
          expect(created).to eq(1)
          expect(run.write_stop).to eq("stopped_by_person")

          AutomationStop.active.release!(by: person)
          shop.on("CreateProduct") { }
          expect(automate.counts).to include("drafts_created" => 1)
          expect(logged.to_s).not_to include(person)
        end

        it "of the stage, changed while a run is going, holds before the next product" do
          open_shop
          listing(1)
          listing(2)
          shop.on("CreateProduct") { ENV["IMPORT_AUTOMATION"] = "dry_run" }

          run = automate

          expect(created).to eq(1)
          expect(run.write_stop).to eq("stage_changed")
        end

        # #76: the same, saved on the settings page by an owner while the run is going.
        it "of the stage, set back to dry_run on the settings page while a run is going, holds before the next product" do
          open_shop
          listing(1)
          listing(2)
          shop.on("CreateProduct") { confirmed_save("IMPORT_AUTOMATION", "dry_run", owner: create_owner) unless Setting.exists?(key: "IMPORT_AUTOMATION") }

          run = automate

          expect(created).to eq(1)
          expect(run.write_stop).to eq("stage_changed")
          expect(ScheduledDraft.count).to eq(1)
        end

        it "of the stage, switched off on the settings page while a run is going, ends the run before the next draft" do
          open_shop
          listing(1)
          listing(2)
          shop.on("CreateProduct") { confirmed_save("IMPORT_AUTOMATION", "off", owner: create_owner) unless Setting.exists?(key: "IMPORT_AUTOMATION") }

          run = automate

          expect(created).to eq(1)
          expect(run.write_stop).to eq("stage_changed")
        end

        # The dry runs of the drafts themselves: each product's last one is an hour old, younger than a day, so the run makes them now.
        def dry_runs_an_hour_ago(*numbers)
          numbers.each { |number| listing(number) }
          automate("IMPORT_AUTOMATION" => "dry_run")
          ShopPush.where(dry_run: true).update_all(created_at: 1.hour.ago)
          PreparedProduct.update_all(updated_at: 2.hours.ago)
          ImportStep.update_all(finished_at: 2.hours.ago)
        end

        it "of the supplier, refusing a reading in the middle of the run, ends the writes there" do
          open_shop
          dry_runs_an_hour_ago(1, 2, 3)
          # The newest listing comes first; its reading is too old for a starting stock and is asked again.
          Product.find_by!(original_title: "Elden Ring Statue 3").update_columns(last_scraped_at: 4.days.ago)
          asked = []
          allow(Shopify::Maintenance).to receive(:read_listings) do |ids|
            asked << ids
            at = Time.current
            Product.where(id: ids.first).update_all(last_attempted_at: at)
            [ supplier.sync_runs.create!(mode: "refresh", trigger: "shop_push", status: "blocked", started_at: at, finished_at: at,
                                         error_summary: [ { "scope" => "product", "type" => "Http::BlockedError", "status" => 403, "message" => "refused", "product_id" => ids.first } ]) ]
          end

          run = automate

          expect(asked.size).to eq(1)
          expect(shop.mutations).to be_empty
          expect(attempts).to be_empty
          expect(run).to have_attributes(status: "blocked", write_stop: "supplier_refused")
          expect(run.counts).to include("drafts_left" => 1, "drafts_created" => 0)
          expect(events("import.automation_drafts_stopped").last).to eq([ :warn, "import.automation_drafts_stopped", { run: run.id, code: "supplier_refused" } ])
        end

        it "of the shop, met by a dry run of the drafts, ends the writes before the next product" do
          open_shop
          dry_runs_an_hour_ago(1, 2, 3)
          shop.on("ShopCatalogue") { raise Faraday::ConnectionFailed, "reset" }

          run = automate

          expect(shop.mutations).to be_empty
          expect(attempts).to be_empty
          expect(run).to have_attributes(status: "blocked", shop_stop: "shop_unreadable", write_stop: "shop_stopped")
          expect(run.counts).to include("drafts_left" => 1)
        end

        # #104
        it "to give the shop's products completely creates nothing, and is no doubt: the next run creates" do
          open_shop
          dry_runs_an_hour_ago(1, 2)
          shop.uncounted = 1
          dry_runs = scheduled.count

          run = automate

          expect(run).to have_attributes(status: "done", shop_stop: nil, write_stop: nil)
          # The first found it out; the second would only say so again.
          expect(scheduled.count).to eq(dry_runs + 1)
          expect(run.counts).to include("drafts_created" => 0, "drafts_left" => 2)
          expect(codes(run)).to eq(%w[shop_not_read])
          expect(attempts).to be_empty
          expect(shop.mutations).to be_empty

          shop.uncounted = 0
          expect(travel(1.hour) { automate }.counts["drafts_created"]).to be_positive
        end

        it "of the shop's dry runs means no draft at all" do
          open_shop
          listing(1)
          stub_shopify_with { |_body| { status: 401, body: "{}" } }

          run = automate

          expect(run.shop_stop).to be_present
          expect(run.write_stop).to be_nil
          expect(attempts).to be_empty
          expect(run.counts).to include("drafts_created" => 0)
        end
      end
    end
  end
end
