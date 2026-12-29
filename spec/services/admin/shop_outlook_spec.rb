require "rails_helper"

# What a list says of a prepared product that is not in the shop (#158):
# where its preparation stands, and of a ready one whether the scheduled run
# goes on by itself. "Planned" stands on nothing that needs a person.
RSpec.describe Admin::ShopOutlook do
  let(:now) { Time.utc(2026, 12, 18, 12, 0) }
  let(:check_class) { Imports::Automation::DraftCheck }

  around { |example| travel_to(now) { example.run } }

  # The listings with that word, as the supplier catalog lists them (Admin::ShopStates).
  def listings(reader, word) = Admin::ShopStates.new(planned: -> { reader.planned_ids }).products(Product.all, word)
  def outlooks(*records, reader: described_class.new) = reader.for(Admin::ShopLinks.for_prepared(records.map(&:id)).values)
  def outlook(prepared) = outlooks(prepared)[prepared.id]
  def said(prepared) = outlook(prepared)&.then { |found| [ found.kind, found.why ] }
  def import_run = @import_run ||= ImportRun.create!(stage: "drafts", status: "done", trigger: "cli", started_at: now - 20.days, finished_at: now - 20.days, batch_limit: 1)

  def link(prepared, number = prepared.id)
    ShopProduct.create!(prepared_product: prepared, shopify_product_id: "gid://shopify/Product/#{number}", origin: "created", linked_by: "owner@example.com")
  end

  # Side products wait for their turn: a franchise is main, and a side product went out an hour ago.
  def distance_holds
    create(:franchise, name: "Main Saga", standing: "main", standing_set_by: "owner@example.com", standing_set_at: now)
    link(create(:prepared_product, standing: "side"), 9001).update_columns(linked_by: Imports::Automation::BY, created_at: now - 1.hour)
  end

  describe "a product that is not ready" do
    it "says where its preparation stands, the hold before the state, joined before excluded and excluded before paused" do
      excluded = [ { "code" => "not_a_statue", "detail" => "…" }, { "code" => "supplier_delisted", "detail" => "…" } ]
      {
        { state: "new" } => [ "preparing", nil ],
        { state: "waiting" } => [ "preparing", nil ],
        { state: "failed" } => [ "failed", nil ],
        { state: "review" } => [ "review", nil ],
        { state: "excluded", exclusion_reasons: excluded } => [ "excluded", "not_a_statue" ],
        { state: "excluded" } => [ "excluded", nil ],
        # A person's exclusion the state does not have yet, and a pause of a product a step excluded.
        { state: "review", hold: "excluded" } => [ "excluded", nil ],
        { state: "excluded", hold: "paused", exclusion_reasons: excluded } => [ "excluded", "not_a_statue" ],
        { state: "excluded", hold: "joined", exclusion_reasons: [ { "code" => "joined", "detail" => "…" } ] } => [ "joined", nil ],
        # A pause says more than what the preparation left, a ready product included.
        { state: "ready", hold: "paused" } => [ "paused", nil ],
        { state: "failed", hold: "paused" } => [ "paused", nil ],
        # Taken in for its stock alone: it has a link, and without one nothing is said of it.
        { state: "ready", hold: "stock_only" } => nil
      }.each do |attributes, expected|
        prepared = create(:prepared_product, **attributes)
        stands = -> { outlook(prepared)&.then { |found| [ found.kind, found.code ] } }
        while_creating_drafts { expect(stands.call).to eq(expected), attributes.to_s }
        expect(stands.call).to eq(expected), "resting: #{attributes}"
      end
    end

    it "asks the database nothing more, and nobody about the scheduled run" do
      records = %w[new waiting failed review excluded].map { |state| create(:prepared_product, state: state) }
      entries = Admin::ShopLinks.for_prepared(records.map(&:id)).values
      check = check_class.new
      expect(check).not_to receive(:line_verdicts)

      while_creating_drafts { expect(count_queries { expect(described_class.new(check: check).for(entries).size).to eq(5) }).to eq(0) }
    end
  end

  it "says nothing of a listing that is in the shop, that was in it, or that is not prepared" do
    linked = ready_unlinked.tap { |prepared| link(prepared) }
    not_prepared = create(:product, :published)

    while_creating_drafts do
      expect(outlooks(linked)).to eq({})
      # No longer in the shop (#171) is the word itself; excluded since, it is an excluded product.
      expect(outlooks(in_the_shop(:missing))).to eq({})
      expect(said(in_the_shop(:missing, state: "excluded"))).to eq([ "excluded", nil ])
      expect(described_class.new.for(Admin::ShopLinks.for([ not_prepared, linked.supplier_product ]).values)).to eq({})
    end
  end

  # The ticket's four, and the order in which the run asks them (DraftCheck.resting).
  describe "while the scheduled run creates no products" do
    let!(:prepared) { ready_unlinked }

    def expect_waiting(why)
      check = check_class.new
      expect(check).not_to receive(:line_verdicts)
      reader = described_class.new(check: check)

      expect(outlooks(prepared, reader: reader)[prepared.id]).to have_attributes(kind: "waits", why: why)
      expect(reader.prepared(PreparedProduct.all, "planned")).to be_empty
      expect(reader.prepared(PreparedProduct.all, "waits")).to eq([ prepared ])
      expect(listings(reader, "planned")).to be_empty
      expect(listings(reader, "waits")).to eq([ prepared.supplier_product ])
    end

    it "calls no ready product planned, for each of the four reasons, and does not walk the line" do
      {
        { IMPORT_AUTOMATION: "dry_run" } => [ "stage", "its stage creates none" ],
        { IMPORT_AUTOMATION: "off" } => [ "stage", "its stage creates none" ],
        { IMPORT_AUTOMATION_SHOP: "another-shop.myshopify.com" } => [ "shop_not_named", "no shop is named for its writes" ],
        { IMPORT_AUTOMATION_SINCE: nil } => [ "no_start_date", "the first day of new listings is not set" ]
      }.each do |changes, (code, words)|
        while_creating_drafts(**changes) do
          expect(check_class.resting).to eq(code)
          expect_waiting("Scheduled run: #{words}")
        end
      end
      AutomationStop.stop!(by: "owner@example.com")
      while_creating_drafts { expect_waiting("Scheduled run: an administrator stopped its writes") }
    end

    it "calls it planned as soon as none holds" do
      while_creating_drafts { expect(said(prepared)).to eq([ "planned", nil ]) }
    end
  end

  describe "a ready product" do
    # What makes a product wait for each refusal of DraftCheck, and what the row says then.
    def cases
      {
        "person_at" => [ "planned", "somebody is working on it", ->(prepared) { prepared.update_columns(run_requested_at: now - 1.minute) } ],
        "no_dry_run" => [ "planned", "no dry run yet", ->(prepared) { prepared.shop_pushes.delete_all } ],
        "preparation_due" => [ "planned", "has to be prepared again", lambda do |prepared|
          allow(Imports::Pipeline).to receive(:new).and_wrap_original do |original, row, **options|
            original.call(row, **options).tap { |pipeline| allow(pipeline).to receive(:due_for_creation).and_return("version_lines") if row.id == prepared.id }
          end
        end ],
        "side_distance" => [ "planned", "side product, its turn has not come", ->(prepared) { prepared.update_columns(standing: "side") } ],
        "side_waited_out" => [ "waits", "side product that waited 14 days, yours to decide", lambda do |prepared|
          prepared.update_columns(standing: "side")
          DraftWait.create!(prepared_product: prepared, import_run: import_run, waiting_since: now - 14.days)
        end ],
        "attempted" => [ "waits", "tried once already", lambda do |prepared|
          ScheduledDraft.create!(prepared_product: prepared, import_run: import_run, preview: prepared.shop_pushes.last, shop_domain: ShopifyHelpers::SHOP, started_at: now)
        end ],
        "person_write_failed" => [ "waits", "your last push failed", lambda do |prepared|
          read_by_run(prepared, by: "owner@example.com", at: now - 2.hours, dry_run: false, status: "failed")
          read_by_run(prepared)
        end ],
        "successor_open" => [ "waits", "maybe in the shop already", ->(prepared) { SuccessorCandidate.create!(prepared_product: create(:prepared_product), successor: prepared) } ],
        "variant_values_from_model" => [ "waits", "the AI chose an edition or colour", ->(prepared) { prepared.variants.sole.update_columns(field_origins: { "edition" => "model" }) } ],
        "version_lines_from_model" => [ "waits", "the AI says what a letter stands for", lambda do |prepared|
          prepared.variants.sole.update_columns(edition: "A")
          prepared.version_lines.create!(label: "A", text: "red dress", source: "photos", field_origins: { "text" => "model" })
        end ],
        # The words of what is in the way or lacking, not the label that says only that something is.
        "dry_run_blocked" => [ "waits", "SKU already in the shop, Scale not in the shop", ->(prepared) { read_by_run(prepared, blocked: %w[sku_in_shop scale_not_in_shop]) } ],
        "not_a_creation" => [ "waits", "its dry run would not create it", ->(prepared) { read_by_run(prepared, action: "complete") } ],
        "step_not_planned" => [ "waits", "its dry run is not complete", lambda do |prepared|
          read_by_run(prepared).then { |push| ShopPush.where(id: push.id).update_all(steps: push.steps + [ { "name" => "selling_plan", "status" => "skipped" } ]) }
        end ],
        "draft_would_lack" => [ "waits", "Translation missing", ->(prepared) { read_by_run(prepared, noted: %w[selling_plan_through_seal translation_missing]) } ],
        "studio_alike" => [ "waits", "its studio may be in the shop under another spelling", ->(prepared) { read_by_run(prepared, noted: %w[studio_to_create studio_alike]) } ]
      }
    end

    it "is planned while nothing holds it or only what ends by itself, and waits for every other reason, with its words" do
      distance_holds
      expect(cases.keys).to match_array(check_class::CODES - check_class::NO_CANDIDATE - %w[in_shop])
      expect(cases.filter_map { |code, (kind, _)| code if kind == "planned" }).to match_array(check_class::BY_ITSELF)

      while_creating_drafts do
        expect(said(ready_unlinked(standing: "main"))).to eq([ "planned", nil ])
        cases.each do |code, (kind, why, make)|
          prepared = ready_unlinked(standing: "main").tap(&make)
          expect(outlook(prepared)).to have_attributes(kind: kind, code: code, why: why), "#{code}: #{outlook(prepared).inspect}"
        end
      end
    end

    # Somebody looked at the shop a moment ago, and what they found needs them: that they are at it is no plan.
    it "is not planned while somebody is at it where something behind that waits for them" do
      while_creating_drafts do
        {
          "SKU already in the shop" => ->(prepared) { read_by_run(prepared, by: "owner@example.com", at: now - 5.minutes, blocked: "sku_in_shop") },
          "Translation missing" => ->(prepared) { read_by_run(prepared, by: "owner@example.com", at: now - 5.minutes, noted: "translation_missing") },
          "maybe in the shop already" => lambda do |prepared|
            prepared.update_columns(run_requested_at: now - 1.minute)
            SuccessorCandidate.create!(prepared_product: create(:prepared_product), successor: prepared)
          end
        }.each do |why, make|
          prepared = ready_unlinked.tap(&make)
          expect(check_class.new.verdicts.to_h[prepared.id]&.code).to eq("person_at").or be_nil
          expect(said(prepared)).to eq([ "waits", why ])
        end

        # A person's dry run that found nothing: the run goes on in half an hour.
        found_nothing = ready_unlinked.tap { |prepared| read_by_run(prepared, by: "owner@example.com", at: now - 5.minutes) }
        expect(said(found_nothing)).to eq([ "planned", "somebody is working on it" ])
      end
    end

    it "is not planned after a write that something stood in the way of, though no dry run says so yet" do
      stopped = ready_unlinked.tap { |prepared| read_by_run(prepared, by: "owner@example.com", at: now - 2.hours, dry_run: false, blocked: "title_in_shop") }
      moments_ago = ready_unlinked.tap { |prepared| read_by_run(prepared, by: "owner@example.com", at: now - 2.minutes, dry_run: false, blocked: "title_in_shop") }

      while_creating_drafts { expect([ said(stopped), said(moments_ago) ]).to eq([ [ "waits", "Title already in the shop" ] ] * 2) }
    end

    # No refusal holds such a product, and still the run never takes it.
    it "waits where the run never takes it: listed before the first day, old at first sight, or without a listing" do
      before = ready_unlinked(first_seen: Time.utc(2026, 11, 30, 22, 59)) # 23:59 on 30 November in Berlin
      on_the_day = ready_unlinked(first_seen: Time.utc(2026, 11, 30, 23, 0)) # 00:00 on 1 December in Berlin
      old = ready_unlinked.tap { |prepared| prepared.supplier_product.update_columns(first_picture_at: now - 1.day - 7.days - 1.second) }
      week = ready_unlinked.tap { |prepared| prepared.supplier_product.update_columns(first_picture_at: now - 1.day - 7.days) }
      gone = ready_unlinked.tap { |prepared| prepared.sources.delete_all }
      undecided = ready_unlinked(eligibility: "undecided")

      while_creating_drafts(IMPORT_AUTOMATION_SINCE: "2026-12-01") do
        expect(check_class.new.refusal(before.reload, before.shop_pushes.last)).to be_nil
        expect([ before, on_the_day, old, week, gone, undecided ].map { |prepared| said(prepared.reload) }).to eq([
          [ "waits", "listed before the scheduled run's first day" ], [ "planned", nil ], [ "waits", "listing was old when the app first saw it" ], [ "planned", nil ],
          [ "waits", "no listing of the supplier" ], [ "waits", nil ]
        ])
      end
    end

    it "names the days a side product waited, also where its listing is from before the first day" do
      waited = ready_unlinked(first_seen: now - 40.days, standing: "side").tap { |prepared| DraftWait.create!(prepared_product: prepared, import_run: import_run, waiting_since: now - 15.days) }

      while_creating_drafts(IMPORT_AUTOMATION_SINCE: "2026-12-01") { expect(said(waited)).to eq([ "waits", "side product that waited 14 days, yours to decide" ]) }
    end

    it "lets one of several side products go, as the walk of the run does, whichever row the page shows" do
      create(:franchise, name: "Main Saga", standing: "main", standing_set_by: "owner@example.com", standing_set_at: now)
      first, second = [ 1, 2 ].map { |hours| ready_unlinked(first_seen: now - hours.hours, standing: "side") }

      while_creating_drafts do
        expect(said(second)).to eq([ "planned", "side product, its turn has not come" ])
        expect(said(first)).to eq([ "planned", nil ])
      end
    end
  end

  # A world with every case, the rows of a page and the filters beside each other.
  describe "the rows and the filters" do
    def world
      distance_holds
      in_every_state = shop_in_every_state(now: now)
      settled = [ ready_unlinked(standing: "main"), ready_unlinked(standing: "side"), ready_unlinked(standing: "main", dry_run: false) ]
      waiting = [
        ready_unlinked(standing: "main").tap { |prepared| read_by_run(prepared, blocked: "similar_in_shop") },
        ready_unlinked(standing: "main").tap { |prepared| read_by_run(prepared, by: "owner@example.com", noted: "translation_missing") },
        ready_unlinked(first_seen: now - 400.days, standing: "main"),
        ready_unlinked(standing: "main").tap { |prepared| SuccessorCandidate.create!(prepared_product: in_every_state[:created], successor: prepared) }
      ]
      ready_unlinked(hold: "paused")
      ready_unlinked.tap { |prepared| link(prepared) }
      [ settled, waiting ]
    end

    it "say the same: a filter lists exactly the rows with its word, in Shop import and in the supplier catalog" do
      settled, waiting = world

      while_creating_drafts(IMPORT_AUTOMATION_SINCE: "2026-01-01") do
        reader = described_class.new
        said = reader.for(Admin::ShopLinks.for_prepared(PreparedProduct.ids).values)
        listed = reader.for(Admin::ShopLinks.for(Product.all.to_a).values)
        by_kind = ->(kind) { said.filter_map { |id, found| id if found.kind == kind } }

        expect(listed).to eq(said)
        expect(by_kind.call("planned")).to include(*settled.map(&:id))
        expect(by_kind.call("waits")).to include(*waiting.map(&:id))
        described_class::FILTERS.each do |filter|
          rows = reader.prepared(PreparedProduct.all, filter)
          expect(rows.pluck(:id)).to match_array(by_kind.call(filter)), filter
          expect(listings(reader, filter).pluck(:id)).to match_array(rows.map { |prepared| prepared.supplier_product.id }), filter
        end
        expect(reader.prepared(PreparedProduct.where(id: settled.first.id), "waits")).to be_empty
        expect { reader.prepared(PreparedProduct.all, "maybe") }.to raise_error(ArgumentError)
      end
    end

    # What must hold (#158): a "Planned" product is one the run would create, or that waits for nothing but time or the run.
    it "call only a product planned that the check lets through, or holds for what ends by itself" do
      world

      while_creating_drafts(IMPORT_AUTOMATION_SINCE: "2026-01-01") do
        planned = described_class.new.prepared(PreparedProduct.all, "planned").to_a
        walked = check_class.new.verdicts.to_h

        expect(planned.size).to be >= 3
        planned.each do |prepared|
          alone = check_class.new.refusal(prepared, prepared.shop_pushes.order(:id).last)
          expect(check_class::BY_ITSELF).to include(alone.code) if alone
          expect(check_class::BY_ITSELF).to include(walked[prepared.id].code) if walked[prepared.id]
          expect(prepared).to have_attributes(state: "ready", hold: nil, shop_product: nil)
        end
        # And the run's own candidates that nothing holds are among them, all of them.
        expect(planned.map(&:id)).to include(*check_class.new.qualifying)
      end
    end

    it "show a listing by the prepared product it belongs to, as the shop's link does" do
      prepared = ready_unlinked
      former = create(:product, :published)
      prepared.sources.create!(product: former, role: "alias", source_url: former.source_url)

      while_creating_drafts { expect(listings(described_class.new, "planned")).to contain_exactly(prepared.supplier_product, former) }
    end
  end

  describe "what it costs" do
    it "asks the same number of queries for 5 and for 25 rows, whatever holds them" do
      build = lambda do |number|
        number.times do
          ready_unlinked
          ready_unlinked.tap { |prepared| read_by_run(prepared, blocked: "sku_in_shop") }
          ready_unlinked(dry_run: false)
          ready_unlinked(first_seen: now - 400.days)
          create(:prepared_product, state: "review")
        end
      end
      asked = lambda do
        entries = Admin::ShopLinks.for_prepared(PreparedProduct.ids).values
        FeedSettings::Store.with_snapshot { count_queries { expect(described_class.new.for(entries).size).to eq(entries.size) } }
      end

      while_creating_drafts(IMPORT_AUTOMATION_SINCE: "2026-01-01") do
        build.call(1)
        few = asked.call
        build.call(4)
        expect(PreparedProduct.count).to eq(25)
        expect(asked.call).to eq(few)
      end
    end

    it "walks the line once for the rows and both filters, and not at all where no row is in it" do
      in_line = ready_unlinked
      before = ready_unlinked(first_seen: now - 400.days)

      while_creating_drafts(IMPORT_AUTOMATION_SINCE: "2026-01-01") do
        check = check_class.new
        allow(check).to receive(:line_verdicts).and_call_original
        reader = described_class.new(check: check)

        expect(outlooks(before, reader: reader)[before.id].kind).to eq("waits")
        expect(check).not_to have_received(:line_verdicts)
        outlooks(in_line, before, reader: reader)
        described_class::FILTERS.each { |filter| reader.prepared(PreparedProduct.all, filter).to_a }
        expect(check).to have_received(:line_verdicts).once
      end
    end

    # #171: the tabs count what is planned on every page of the catalog.
    it "gives the planned IDs without the walk where no row needs its reasons, and from the walk where it was made or will be" do
      in_line = ready_unlinked

      while_creating_drafts do
        check = check_class.new
        %i[line_verdicts going_on].each { |name| allow(check).to receive(name).and_call_original }
        reader = described_class.new(check: check)
        2.times { expect(reader.planned_ids).to eq([ in_line.id ]) }
        expect(check).to have_received(:going_on).once
        expect(check).not_to have_received(:line_verdicts)

        [ described_class.new(check: check).tap { |other| outlooks(in_line, reader: other) }.planned_ids, described_class.new(check: check).planned_ids(rows: true) ].each { |ids| expect(ids).to eq([ in_line.id ]) }
        expect(check).to have_received(:going_on).once
        expect(check).to have_received(:line_verdicts).twice
      end
      expect(described_class.new.planned_ids).to eq([])
    end

    it "writes nothing" do
      distance_holds
      ready_unlinked(standing: "side")
      writes = []
      callback = ->(*, payload) { writes << payload[:sql] if payload[:sql].match?(/\A\s*(INSERT|UPDATE|DELETE)/i) }

      while_creating_drafts do
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          reader = described_class.new
          reader.for(Admin::ShopLinks.for_prepared(PreparedProduct.ids).values)
          described_class::FILTERS.each { |filter| listings(reader, filter).to_a }
        end
      end
      expect(writes).to eq([])
      expect(a_request(:any, /.*/)).not_to have_been_made
    end
  end
end
