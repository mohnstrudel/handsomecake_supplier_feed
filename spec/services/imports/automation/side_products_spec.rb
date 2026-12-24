require "rails_helper"

# The distance of side products in the scheduled run (#121; docs/IMPORT.md,
# "The distance of side products"): a side product goes out after three main
# products or a day after the last side one, the run passes it over until
# then, and after 14 days it is a person's to decide. Against the stand-in
# shop only: no key, no shop. The boundaries of the rule are in
# spacing_spec.rb and draft_check_spec.rb; here the run itself is watched.
RSpec.describe "The scheduled run and side products" do
  CHARACTERS = %w[Messmer Malenia Radahn Godrick Rennala Ranni Morgott Mohg Rykard Melina].freeze unless const_defined?(:CHARACTERS)

  FeedSettings::IMPORT_AUTOMATION_DRAFT_STAGES.each do |stage|
    context "in the stage #{stage}" do
      let(:supplier) { create(:fnc_supplier) }
      # The start of 2026-12-10 in the business time zone (Europe/Berlin).
      let(:midnight) { Time.utc(2026, 12, 9, 23) }
      let(:released) do
        { "IMPORT_AUTOMATION" => stage, "IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP, "IMPORT_AUTOMATION_SINCE" => "2026-12-10",
          "IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY,
          "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN }
      end
      let(:person) { "owner@example.com" }
      let!(:franchise) { create(:franchise, name: "Elden Ring") }

      attr_reader :shop

      before do
        seed_ai_prices
        store_rate
        stub_openai_pipeline("product_analysis" => lambda do |body|
          number = openai_text(body)[/Statue (\d+)/, 1].to_i
          openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge("characters" => [ { "name" => CHARACTERS.fetch(number), "confidence" => "high" } ])))
        end)
      end

      # A prepared product of a listing first seen on 2026-12-10: the higher
      # its number, the newer its listing, and the earlier the run takes it.
      def product(number, standing = nil)
        listing = supplier_listing(
          supplier: supplier, original_title: "Elden Ring Statue #{number}", franchise: "Elden Ring", studio: "Studio #{number}",
          release_date: Date.new(2027, 6, 30), release_date_precision: "day", first_seen_at: midnight + number.hours, availability: "in_stock"
        )
        prepare(listing).prepared.tap do |prepared|
          expect(prepared.state).to eq("ready")
          # A person's word for this product alone (Imports::Decisions#set_standing).
          prepared.update_columns(standing: standing) if standing
        end
      end

      def main(number) = product(number)
      def side(number) = product(number, "side")

      def open_shop
        @shop = WritableShop.new(self)
        (1..9).each do |number|
          shop.entries << { "id" => "gid://shopify/Metaobject/#{2100 + number}", "handle" => "studio-#{number}", "displayName" => "Studio #{number}", "type" => "vendor_manufacturer" }
        end
        Shopify::ReferenceSync.call(client: shopify_client)
        shopify_requests.clear
        @shop
      end

      # A person says which franchise is main: from then on the rule holds.
      def rule_in_force = Franchises::Directory.new.set_standing(franchise, "main", by: person)

      # A side product the import created so long ago, which is more than the
      # hour a new product is looked for in the shop's list.
      def side_went_out(ago = 2.hours, standing: "side")
        prepared = create(:prepared_product, standing: standing)
        ShopProduct.create!(prepared_product: prepared, shopify_product_id: "gid://shopify/Product/#{700_000 + prepared.id}", origin: "created", linked_by: person, created_at: Time.current - ago)
      end

      def automate(env = {}) = with_env(released.merge(env)) { Imports::Automation::Run.new(workspaces: import_workspaces).call.run }
      def created_products = ScheduledDraft.where(status: "done").order(:id).map(&:prepared_product)
      def in_shop?(prepared) = ShopProduct.exists?(prepared_product_id: prepared.id)
      def dry_runs_of(prepared) = prepared.shop_pushes.where(dry_run: true).count
      def codes(run) = run.notes.map { |note| note["code"] }
      # Why the run does not create it now, as the pages and the report read it.
      def verdict(prepared) = with_env(released) { Imports::Automation::DraftCheck.new.verdicts.to_h.fetch(prepared.id)&.code }
      def note(run, code) = run.notes.detect { |entry| entry["code"] == code }&.fetch("detail")

      it "creates as before while no franchise is main: two side products in one run, and nobody waits" do
        open_shop
        first, second = side(2), side(1)
        side_went_out

        run = automate

        expect(created_products).to eq([ first, second ])
        expect(run.counts).to include("drafts_created" => 2, "drafts_spaced" => 0, "drafts_waiting" => 0)
        expect(DraftWait.count).to eq(0)
        expect(codes(run)).not_to include("side_distance")
      end

      it "never creates two side products in one run: the newest goes, the other is passed over and waits from then on" do
        open_shop
        rule_in_force
        newest, other, behind = side(3), side(2), main(1)

        run = automate

        expect(created_products).to eq([ newest, behind ])
        expect(in_shop?(other)).to be(false)
        expect(run).to have_attributes(status: "done", write_stop: nil)
        expect(run.counts).to include("drafts_created" => 2, "drafts_spaced" => 1, "drafts_left" => 0, "drafts_waiting" => 0, "dry_runs_create" => 3)
        expect(note(run, "side_distance")).to eq(
          "1 side product was passed over: its turn has not come. The scheduled run creates a side product after 3 main products, " \
          "or a day after the last side one. Nothing is wrong. Push one yourself to send it now."
        )
        # Passed over: the dry run every ready product gets, and nothing of the drafts. No attempt, nothing against a limit.
        expect(dry_runs_of(other)).to eq(1)
        expect(ScheduledDraft.where(prepared_product_id: other.id)).to be_empty
        expect(ScheduledDraft.count).to eq(2)
        expect(DraftWait.sole).to have_attributes(prepared_product_id: other.id, import_run_id: run.id, waiting_since: be_within(1.minute).of(Time.current))
      end

      it "passes a side product over where it is first in line, creates the three main products behind it, and then the side product" do
        open_shop
        rule_in_force
        side_went_out
        first = side(4)
        mains = [ main(3), main(2), main(1) ]

        run = automate

        expect(created_products).to eq(mains)
        expect(run.counts).to include("drafts_created" => 3, "drafts_spaced" => 1)
        wait = DraftWait.sole
        expect(wait.prepared_product_id).to eq(first.id)
        requests = shopify_requests.size

        # Three main products lie behind the last side one now.
        again = automate
        expect(created_products).to eq([ *mains, first ])
        expect(again.counts).to include("drafts_created" => 1, "drafts_spaced" => 0)
        expect(shopify_requests.size).to be > requests
        # The wait is written once and stays as it was, also once the product went out.
        expect(DraftWait.sole.attributes).to eq(wait.attributes)
      end

      it "creates a side product in the run in which the third main product before it is created" do
        open_shop
        rule_in_force
        side_went_out
        mains = [ main(4), main(3), main(2) ]
        last = side(1)

        run = automate("IMPORT_AUTOMATION_DRAFTS_PER_RUN" => "4")

        expect(created_products).to eq([ *mains, last ])
        expect(run.counts).to include("drafts_created" => 4, "drafts_spaced" => 0)
        expect(DraftWait.count).to eq(0)
      end

      it "asks the shop and the supplier nothing for a side product that waits, run after run, and keeps its wait as it was written" do
        open_shop
        rule_in_force
        side_went_out
        waiting = side(1)
        first = automate
        expect(first.counts).to include("drafts_created" => 0, "drafts_spaced" => 1)
        wait = DraftWait.sole.attributes
        requests = shopify_requests.size

        second = automate

        expect(second).to have_attributes(status: "done", write_stop: nil)
        expect(codes(second)).to eq([ "side_distance" ])
        expect(second.counts).to include("drafts_created" => 0, "drafts_spaced" => 1, "dry_runs_create" => 0, "listings_read" => 0)
        expect(shopify_requests.size).to eq(requests)
        expect(dry_runs_of(waiting)).to eq(1)
        expect(DraftWait.sole.attributes).to eq(wait)
        expect(ScheduledDraft.count).to eq(0)
        expect(a_request(:any, /fanaticanimestore/)).not_to have_been_made
      end

      it "counts nothing against a limit for a product it passes over, and writes no wait where a limit ended the run first" do
        open_shop
        rule_in_force
        side_went_out
        first, behind, last = side(3), main(2), side(1)

        run = automate("IMPORT_AUTOMATION_DRAFTS_PER_RUN" => "1")

        # The side product first in line took no place: the main product behind it is the run's one draft.
        expect(created_products).to eq([ behind ])
        expect(codes(run)).to include("drafts_run_limit", "side_distance")
        expect(run.counts).to include("drafts_created" => 1, "drafts_spaced" => 1)
        # The run ended at its limit before it came to the last one: nothing says since when that one waits.
        expect(DraftWait.pluck(:prepared_product_id)).to eq([ first.id ])
        expect(in_shop?(last)).to be(false)
      end

      it "writes a wait for the distance alone: a side product another reason holds gets none" do
        open_shop
        rule_in_force
        side_went_out
        lacking = side(1)
        # The shop has no entry for its studio: the draft would lack something, and a person looks first.
        lacking.update_columns(studio: "Studio Unknown")
        ShopReference.where(name: "Studio 1").delete_all

        run = automate

        expect(verdict(lacking)).to be_in(%w[dry_run_blocked draft_would_lack])
        expect(run.counts).to include("drafts_created" => 0, "drafts_spaced" => 0)
        expect(DraftWait.count).to eq(0)
      end

      it "never holds back what a person pushes, and counts it: a side product a person pushed closes the turn for the next" do
        open_shop
        rule_in_force
        side_went_out
        pushed, following = side(2), side(1)
        first = automate
        expect(first.counts).to include("drafts_created" => 0, "drafts_spaced" => 2)
        expect(note(first, "side_distance")).to start_with("2 side products were passed over: their turn has not come. The scheduled run creates")

        push = Shopify::Push.new(by: person, client: shopify_client(allow_mutations: true), seal: Seal::Client.new(token: nil), write: true).call(pushed.reload)

        expect(push).to have_attributes(status: "done", action: "create", dry_run: false)
        expect(pushed.reload.shop_product).to have_attributes(origin: "created", linked_by: person)
        gate = Imports::Automation::Spacing.new.gate
        expect(gate).to have_attributes(open?: false, mains_since: 0)
        expect(gate.last_side_at).to be_within(1.minute).of(Time.current)
        expect(automate.counts).to include("drafts_created" => 0, "drafts_spaced" => 1)
        expect(in_shop?(following)).to be(false)
      end

      # The distance is asked again before the attempt's row, from the database.
      it "passes a side product over where a person pushed another side product while the run was at its dry run" do
        open_shop
        rule_in_force
        waiting = side(1)
        allow_any_instance_of(Imports::Automation::Drafts).to receive(:own_dry_run).and_wrap_original do |original, prepared|
          original.call(prepared).tap { side_went_out(0.minutes) }
        end

        run = automate

        expect(run.counts).to include("drafts_created" => 0, "drafts_spaced" => 1, "drafts_left" => 0)
        expect(ScheduledDraft.count).to eq(0)
        expect(shop.mutations).to be_empty
        expect(DraftWait.sole.prepared_product_id).to eq(waiting.id)
      end

      describe "a side product that waited 14 days" do
        it "is no longer created by the run, though its turn has come, and is created once a person marks it as a main product" do
          open_shop
          rule_in_force
          waited = side(1)
          run = ImportRun.create!(stage: "drafts", status: "done", trigger: "cli", started_at: 15.days.ago, finished_at: 15.days.ago, batch_limit: 1)
          DraftWait.create!(prepared_product: waited, import_run: run, waiting_since: 14.days.ago - 1.minute)
          expect(Imports::Automation::Spacing.new.gate.open?).to be(true)

          first = automate

          expect(first.counts).to include("drafts_created" => 0, "drafts_spaced" => 0, "drafts_waiting" => 0)
          expect(in_shop?(waited)).to be(false)
          expect(ScheduledDraft.count).to eq(0)
          expect(verdict(waited)).to eq("side_waited_out")
          expect(with_env(released) { Imports::Automation::DraftCheck.new.summary }).to include("would_create" => 0, "waiting" => { "side_waited_out" => 1 })

          Imports::Decisions.new(waited, by: person).set_standing("main")
          second = automate

          expect(second.counts).to include("drafts_created" => 1)
          expect(created_products).to eq([ waited ])
          expect(DraftWait.count).to eq(1)
        end

        it "is created by a person's push like any product" do
          open_shop
          rule_in_force
          waited = side(1)
          run = ImportRun.create!(stage: "drafts", status: "done", trigger: "cli", started_at: 15.days.ago, finished_at: 15.days.ago, batch_limit: 1)
          DraftWait.create!(prepared_product: waited, import_run: run, waiting_since: 20.days.ago)

          push = Shopify::Push.new(by: person, client: shopify_client(allow_mutations: true), seal: Seal::Client.new(token: nil), write: true).call(waited)

          expect(push).to have_attributes(status: "done", action: "create")
          expect(in_shop?(waited)).to be(true)
        end
      end

      it "leaves a main product alone, whatever side products went out" do
        open_shop
        rule_in_force
        3.times { side_went_out }
        mains = [ main(2), main(1) ]

        run = automate

        expect(created_products).to eq(mains)
        expect(run.counts).to include("drafts_created" => 2, "drafts_spaced" => 0)
        expect(DraftWait.count).to eq(0)
      end
    end
  end

  # The run's dry runs (#121, review): a side product that waits does not cost another product its dry run.
  describe "the dry runs that are due" do
    let(:now) { Time.utc(2026, 12, 15, 12) }
    let(:old_run) { ImportRun.create!(stage: "drafts", status: "done", trigger: "cli", started_at: now - 20.days, finished_at: now - 20.days, batch_limit: 1) }
    let!(:main) { create(:franchise, name: "Main Saga", standing: "main", standing_set_by: "anna@example.com", standing_set_at: now - 30.days) }
    let!(:side) { create(:franchise, name: "Side Story", standing: "side", standing_set_by: "anna@example.com", standing_set_at: now - 30.days) }

    around { |example| travel_to(now) { example.run } }

    def due = Imports::Automation::DryRuns.new(run: ImportRun.new(batch_limit: 10), now: -> { now }, over_time: -> { false }).due_ids

    # A ready product, prepared long ago, whose dry run is so old (nil: it has none).
    def product(franchise, dry_run_age, waiting: nil, **attributes)
      prepared = create(:prepared_product, franchise: franchise, state: "ready", eligibility: "eligible", updated_at: now - 60.days, **attributes)
      prepared.update_columns(updated_at: now - 60.days)
      if dry_run_age
        at = now - dry_run_age
        prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "create", started_by: Imports::Automation::BY, created_at: at, updated_at: at, finished_at: at)
      end
      DraftWait.create!(prepared_product: prepared, import_run: old_run, waiting_since: now - waiting) if waiting
      prepared
    end

    it "puts a side product the run passed over after every other product, however old its dry run is" do
      passed_over = product(side, 5.days, waiting: 3.days)
      without_wait = product(side, 3.days)
      of_main = product(main, 2.days)
      fresh = product(main, nil)

      expect(due).to eq([ fresh.id, without_wait.id, of_main.id, passed_over.id ])
    end

    it "orders the passed-over products among themselves as before, and takes one back that counts as main or is in the shop" do
      older = product(side, 5.days, waiting: 3.days)
      newer = product(side, 4.days, waiting: 3.days)
      now_main = product(main, 3.days, waiting: 3.days)
      set_main = product(side, 2.days, waiting: 3.days, standing: "main")
      in_shop = product(side, 26.hours, waiting: 3.days)
      ShopProduct.create!(prepared_product: in_shop, shopify_product_id: "gid://shopify/Product/31", origin: "created", linked_by: "owner@example.com")

      expect(due).to eq([ now_main.id, set_main.id, in_shop.id, older.id, newer.id ])
    end

    it "makes no dry run for a product that waited out: it is a person's, and their button makes one" do
      waited = product(side, 5.days, waiting: 14.days)
      almost = product(side, 5.days, waiting: 14.days - 1.minute)
      never_had = product(side, nil, waiting: 20.days)

      expect(due).to eq([ almost.id ])
      expect(Imports::Automation::DraftCheck.waited_out(now).pluck(:id)).to match_array([ waited.id, never_had.id ])
    end

    it "goes on with the dry runs of a product that waited out once a person marked the product as main, or pushed it" do
      marked = product(side, 5.days, waiting: 20.days, standing: "main")
      pushed = product(side, 4.days, waiting: 20.days)
      ShopProduct.create!(prepared_product: pushed, shopify_product_id: "gid://shopify/Product/32", origin: "created", linked_by: "owner@example.com")
      of_main_franchise = product(main, 3.days, waiting: 20.days)

      expect(due).to eq([ marked.id, pushed.id ])
      expect(Imports::Automation::DraftCheck.waited_out(now).pluck(:id)).to eq([ of_main_franchise.id ])
    end
  end

  # Only Drafts writes a wait, and nothing changes, deletes or reopens one (AGENTS.md).
  describe "the wait" do
    it "has one writer" do
      writers = Rails.root.glob("{app,lib}/**/*.{rb,rake,erb}").select { |path| path.read.match?(/DraftWait\.(create|new|insert|upsert|update|delete|destroy)|draft_waits?\.(create|build|update|delete|destroy)|create_draft_wait|build_draft_wait/) }
      expect(writers.map { |path| path.relative_path_from(Rails.root).to_s }).to eq([ "app/services/imports/automation/drafts.rb" ])
    end

    it "is never changed or deleted, and there is one per product" do
      prepared = create(:prepared_product)
      run = ImportRun.create!(stage: "drafts", status: "done", trigger: "cli", started_at: 1.day.ago, finished_at: 1.day.ago, batch_limit: 1)
      wait = DraftWait.create!(prepared_product: prepared, import_run: run, waiting_since: 1.day.ago)

      expect { wait.update!(waiting_since: Time.current) }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect { wait.destroy! }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect { DraftWait.create!(prepared_product: prepared, import_run: run, waiting_since: Time.current) }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "tells its 14 days from the moment it was written, to the minute" do
      now = Time.utc(2026, 12, 15, 12)
      wait = DraftWait.new(waiting_since: now - 14.days)

      expect(wait.over?(now)).to be(true)
      expect(wait.over?(now - 1.minute)).to be(false)
    end
  end
end
