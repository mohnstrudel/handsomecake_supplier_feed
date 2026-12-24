require "rails_helper"

# Why the scheduled run does not create a product by itself in the stage
# drafts (#28), read from the database alone.
RSpec.describe Imports::Automation::DraftCheck do
  let(:now) { Time.utc(2026, 12, 15, 12) }
  let(:since) { Date.new(2026, 12, 1) }
  let(:check) { described_class.new(now: now, since: since) }
  let(:created) { [ { "name" => "create_product", "status" => "planned", "operation" => "CreateProduct" } ] }

  around { |example| travel_to(now) { example.run } }

  def ready(first_seen: now - 1.day, **attributes)
    prepared = create(:prepared_product, supplier_product: create(:product, :published, first_seen_at: first_seen), state: "ready", eligibility: "eligible", **attributes)
    create(:prepared_variant, prepared_product: prepared)
    prepared
  end

  def dry_run(prepared, by: Imports::Automation::BY, at: now - 1.minute, status: "planned", action: "create", steps: created, problems: [])
    prepared.shop_pushes.create!(dry_run: true, status: status, action: action, started_by: by, steps: steps, problems: problems, created_at: at, updated_at: at, finished_at: at)
  end

  def note(code) = { "code" => code, "detail" => "…", "blocks" => false }

  # Main and side (#121). A franchise a person sorted, and a product of it the import created so long ago.
  def sort_as(standing, name: "#{standing.capitalize} Saga")
    create(:franchise, name: name).tap { |franchise| Franchises::Directory.new.set_standing(franchise, standing, by: "anna@example.com") }
  end

  def went_out(standing, ago, by: Imports::Automation::BY)
    prepared = create(:prepared_product, standing: standing)
    ShopProduct.create!(prepared_product: prepared, shopify_product_id: "gid://shopify/Product/#{8000 + prepared.id}", origin: "created", linked_by: by, created_at: now - ago)
  end

  def a_run = ImportRun.create!(stage: "drafts", status: "done", trigger: "cli", started_at: now - 20.days, finished_at: now - 20.days, batch_limit: 1)
  def waiting_since(prepared, ago) = DraftWait.create!(prepared_product: prepared, import_run: a_run, waiting_since: now - ago)
  def detail(prepared) = check.refusal(prepared.reload, prepared.shop_pushes.order(:id).last)&.detail
  def refusal(prepared) = check.refusal(prepared.reload, prepared.shop_pushes.order(:id).last)&.code

  it "lets a ready product through whose own dry run would create and noted nothing but what passes" do
    prepared = ready
    dry_run(prepared, problems: [ note("selling_plan_through_seal"), note("other_statue_in_shop") ])

    expect(refusal(prepared)).to be_nil
    expect(check.write_refusal(prepared, prepared.shop_pushes.last)).to be_nil
  end

  it "holds a product back for each reason, in the order of CODES" do
    cases = {
      "not_ready" => ->(prepared) { prepared.update!(hold: "paused") },
      "old_at_first_sight" => ->(prepared) { prepared.supplier_product.update_columns(first_picture_at: now - 1.year) },
      "in_shop" => ->(prepared) { ShopProduct.create!(prepared_product: prepared, shopify_product_id: "gid://shopify/Product/9#{prepared.id}", origin: "existing", linked_by: "owner@example.com") },
      "attempted" => lambda do |prepared|
        run = ImportRun.create!(stage: "drafts", status: "running", trigger: "cli", started_at: now, batch_limit: 1)
        ScheduledDraft.create!(prepared_product: prepared, import_run: run, preview: prepared.shop_pushes.last, shop_domain: "test-shop.myshopify.com", started_at: now)
      end,
      "person_at" => ->(prepared) { prepared.update_columns(run_requested_at: now - 1.minute) },
      "person_write_failed" => lambda do |prepared|
        prepared.shop_pushes.create!(dry_run: false, status: "failed", action: "create", started_by: "owner@example.com", finished_at: now - 2.hours, created_at: now - 2.hours)
        dry_run(prepared)
      end,
      "successor_open" => ->(prepared) { SuccessorCandidate.create!(prepared_product: ready, successor: prepared) },
      "variant_values_from_model" => ->(prepared) { prepared.variants.sole.update_columns(field_origins: { "edition" => "model" }) },
      "no_dry_run" => ->(prepared) { prepared.shop_pushes.create!(dry_run: false, status: "blocked", started_by: "owner@example.com", finished_at: now - 1.hour, created_at: now - 1.hour) },
      "dry_run_blocked" => ->(prepared) { dry_run(prepared, status: "blocked", problems: [ { "code" => "sku_in_shop", "detail" => "…", "blocks" => true } ]) },
      "not_a_creation" => ->(prepared) { dry_run(prepared, action: "complete", steps: [ { "name" => "sales_channels", "status" => "planned" } ]) },
      "step_not_planned" => ->(prepared) { dry_run(prepared, steps: created + [ { "name" => "selling_plan", "status" => "skipped" } ]) },
      "draft_would_lack" => ->(prepared) { dry_run(prepared, problems: [ note("translation_missing") ]) },
      # A step whose result is created with the product would run now (spec/services/imports/version_lines_creation_spec.rb).
      "preparation_due" => lambda do |prepared|
        allow(Imports::Pipeline).to receive(:new).and_wrap_original do |original, row, **options|
          original.call(row, **options).tap { |pipeline| allow(pipeline).to receive(:due_for_creation).and_return("version_lines") if row.id == prepared.id }
        end
      end,
      # The distance of side products (#121), with a main franchise and a side product that went out an hour ago.
      "side_waited_out" => ->(prepared) { DraftWait.create!(prepared_product: prepared, import_run: a_run, waiting_since: now - 14.days) },
      "side_distance" => ->(_prepared) { }
    }
    sort_as("main")
    went_out("side", 1.hour)
    expect(cases.keys).to eq(described_class::CODES)

    cases.each do |code, make|
      prepared = ready
      dry_run(prepared, at: now - 2.minutes)
      make.call(prepared)
      expect(refusal(prepared)).to eq(code), "#{code}: #{refusal(prepared).inspect}"
    end
  end

  it "asks first what comes first: a product the shop has is in_shop, whatever its dry run says" do
    prepared = ready
    dry_run(prepared, status: "blocked")
    ShopProduct.create!(prepared_product: prepared, shopify_product_id: "gid://shopify/Product/77", origin: "created", linked_by: Imports::Automation::BY)

    expect(refusal(prepared)).to eq("in_shop")
  end

  it "takes a value a person set, or one the supplier stated, and one a model named only under the owner's switch" do
    prepared = ready
    dry_run(prepared)
    variant = prepared.variants.sole

    variant.update_columns(field_origins: { "edition" => "manual", "color" => "supplier" })
    expect(refusal(prepared)).to be_nil
    variant.update_columns(field_origins: { "color" => "model" })
    expect(refusal(prepared)).to eq("variant_values_from_model")
    with_env("IMPORT_AUTOMATION_MODEL_VARIANTS" => "true") { expect(refusal(prepared)).to be_nil }
  end

  it "holds back every note but the two the owner let through" do
    (described_class::NOTES_THAT_WAIT + %w[a_note_added_later]).each do |code|
      prepared = ready
      dry_run(prepared, problems: [ note("selling_plan_through_seal"), note(code) ])
      expect(refusal(prepared)).to eq("draft_would_lack"), code
    end
  end

  # A note a later change adds must be decided about: it is in one of the
  # two lists, or this fails.
  it "knows every note a dry run can carry" do
    sources = %w[product_plan push completion].map { |name| File.read(Rails.root.join("app/services/shopify/#{name}.rb")) }
    codes = sources.flat_map { |source| source.scan(/\bnote\(\s*"([a-z_]+)"/).flatten }.uniq
    expect(sources.join.scan(/(?<!def )\bnote\(\s*[^"\s]/)).to eq([])

    expect(codes.size).to be > 20
    expect(codes - described_class::NOTES_THAT_PASS - described_class::NOTES_THAT_WAIT).to eq([])
    expect(described_class::NOTES_THAT_PASS & described_class::NOTES_THAT_WAIT).to eq([])
    expect(described_class::NOTES_THAT_PASS).to eq(%w[selling_plan_through_seal other_statue_in_shop])
  end

  it "lets the writer rest only on the run's own dry run of the last ten minutes" do
    prepared = ready
    persons = dry_run(prepared, by: "owner@example.com", at: now - 31.minutes)
    expect(refusal(prepared)).to be_nil
    expect(check.write_refusal(prepared, persons).code).to eq("not_own_dry_run")

    old = dry_run(prepared, at: now - 11.minutes)
    expect(check.write_refusal(prepared.reload, old).code).to eq("not_own_dry_run")
    fresh = dry_run(prepared, at: now - 9.minutes)
    expect(check.write_refusal(prepared.reload, fresh)).to be_nil
  end

  it "never lets the writer rest on a person's dry run, also one of a few minutes" do
    prepared = ready
    persons = dry_run(prepared, by: "owner@example.com", at: now - 5.minutes)
    expect(check.write_refusal(prepared.reload, persons).code).to eq("person_at")

    # Where nobody counted as being at the product, it is still not the run's own.
    allow(Imports::Automation).to receive(:person_at?).and_return(false)
    expect(check.write_refusal(prepared, persons).code).to eq("not_own_dry_run")
  end

  it "counts what stage 2 would create and what waits for which reason, newest listing first" do
    older = ready(first_seen: now - 3.days)
    newer = ready(first_seen: now - 1.day)
    [ older, newer ].each { |prepared| dry_run(prepared) }
    lacking = ready
    dry_run(lacking, problems: [ note("studio_to_create") ])
    blocked = ready
    dry_run(blocked, status: "blocked")
    held = ready(hold: "paused")
    dry_run(held)

    expect(check.candidates.pluck(:id)).to eq([ newer.id, lacking.id, older.id ].sort_by { |id| [ -PreparedProduct.find(id).supplier_product.first_seen_at.to_i, id ] })
    expect(check.summary).to eq("would_create" => 2, "waiting" => { "draft_would_lack" => 1 }, "first" => [ newer.id, older.id ])
    with_env("IMPORT_AUTOMATION_DRAFTS_PER_RUN" => "1") { expect(check.summary["first"]).to eq([ newer.id ]) }
    expect(check.ids_with("would_create")).to eq([ newer.id, older.id ])
    expect(check.ids_with("draft_would_lack")).to eq([ lacking.id ])
  end

  # #114: such a product was prepared by a person, or before its date was known.
  it "leaves a product to a person whose listing was old at first sight" do
    seen = now - 1.day
    old, week, undated = [ seen - 7.days - 1.second, seen - 7.days, nil ].map do |picture|
      ready(first_seen: seen).tap { |prepared| prepared.supplier_product.update_columns(first_picture_at: picture) && dry_run(prepared) }
    end

    expect(check.candidates.pluck(:id)).to eq([ week.id, undated.id ])
    expect(check.summary).to include("would_create" => 2, "waiting" => {})
    expect(check.qualifying).not_to include(old.id)
    expect(described_class.filters).to eq([ "would_create" ] + described_class::CODES - described_class::NO_CANDIDATE)
  end

  # The run's own dry run may read the listing again, and that may date it.
  it "refuses a product whose listing was dated as old after it became a candidate" do
    prepared = ready
    preview = dry_run(prepared)
    expect(check.candidates.pluck(:id)).to eq([ prepared.id ])
    expect(check.write_refusal(prepared.reload, preview)).to be_nil

    prepared.supplier_product.update_columns(first_picture_at: now - 1.day - 7.days)
    expect(check.write_refusal(prepared.reload, preview)).to be_nil
    prepared.supplier_product.update_columns(first_picture_at: now - 1.day - 7.days - 1.second)
    expect(check.write_refusal(prepared.reload, preview).code).to eq("old_at_first_sight")
  end

  # Like the new listings the run prepares: from the start date on, in the business time zone (#28).
  it "takes only listings the feed first saw on or after IMPORT_AUTOMATION_SINCE, and none without it" do
    before = ready(first_seen: Time.utc(2026, 11, 30, 22, 59)) # 23:59 on 30 November in Berlin
    on_the_day = ready(first_seen: Time.utc(2026, 11, 30, 23, 0)) # 00:00 on 1 December in Berlin
    [ before, on_the_day ].each { |prepared| dry_run(prepared) }

    expect(check.candidates.pluck(:id)).to eq([ on_the_day.id ])
    expect(check.summary).to include("would_create" => 1, "first" => [ on_the_day.id ])
    expect(described_class.new(now: now, since: nil).candidates).to be_empty
    expect(described_class.new(now: now, since: nil).summary).to include("would_create" => 0, "waiting" => {})
    with_env("IMPORT_AUTOMATION_SINCE" => "2026-12-01") { expect(described_class.new(now: now).candidates.pluck(:id)).to eq([ on_the_day.id ]) }
    with_env("IMPORT_AUTOMATION_SINCE" => "not a day") { expect(described_class.new(now: now).candidates).to be_empty }
  end
  # The distance of side products (#121; docs/IMPORT.md, "The distance of
  # side products"): the last two reasons, read from the database.
  describe "a side product" do
    let!(:main) { sort_as("main") }
    let!(:side) { sort_as("side") }

    # Candidates by the order the run takes them in: the newest listing first.
    def candidate(franchise, hours_ago, **attributes)
      ready(first_seen: now - hours_ago.hours, franchise: franchise, **attributes).tap { |prepared| dry_run(prepared) }
    end

    def verdicts = check.verdicts.to_h.transform_values { |found| found&.code }

    it "goes while no side product went out in the last day, and waits its turn after one" do
      prepared = candidate(side, 1)
      expect(refusal(prepared)).to be_nil

      went_out("side", 5.hours)
      went_out("main", 2.hours)
      expect(refusal(prepared)).to eq("side_distance")
      expect(detail(prepared)).to eq(
        "Waits its turn. It is a side product, and the last side product went out 5 hours and 1 main product ago. " \
        "The scheduled run creates it after 3 main products, or a day after the last side one. Push it yourself to send it now."
      )
    end

    it "goes after three main products, and a main product is never held" do
      prepared = candidate(side, 1)
      went_out("side", 50.minutes)
      2.times { |index| went_out("main", (40 - index).minutes) }
      expect(detail(prepared)).to start_with("Waits its turn. It is a side product, and the last side product went out 50 minutes and 2 main products ago.")
      expect(refusal(candidate(main, 2))).to be_nil

      went_out("main", 10.minutes)
      expect(refusal(prepared)).to be_nil
    end

    it "words a moment ago as a minute, and an hour as one hour" do
      prepared = candidate(side, 1)
      row = went_out("side", 20.seconds)
      expect(detail(prepared)).to include("went out 1 minute and 0 main products ago")
      row.update_columns(created_at: now - 119.minutes)
      expect(detail(prepared)).to include("went out 1 hour and 0 main products ago")
    end

    it "says why a product counts as side where nobody said so, and where that is settled" do
      went_out("side", 1.hour)
      unsorted = candidate(create(:franchise, name: "New Arrival"), 1)
      without = candidate(nil, 2)
      apart = candidate(main, 3, standing: "side")

      expect(detail(unsorted)).to end_with("Push it yourself to send it now. It counts as a side product because nobody sorted its franchise \"New Arrival\" yet: sort it on the page \"Franchises\".")
      expect(detail(without)).to end_with("Push it yourself to send it now. It counts as a side product because it has no franchise: choose one on its page.")
      expect(detail(apart)).to end_with("Push it yourself to send it now.")
    end

    it "holds nothing while no franchise is main: the run creates as before" do
      Franchise.update_all(standing: "side")
      went_out("side", 1.minute)
      first, second = candidate(side, 1), candidate(side, 2)

      expect(verdicts).to eq(first.id => nil, second.id => nil)
      expect(check.summary).to include("would_create" => 2, "waiting" => {})
    end

    it "is named last: every other reason of the product comes first, a blocked dry run of a closed pre-order too" do
      went_out("side", 1.hour)
      prepared = ready(franchise: side)
      waiting_since(prepared, 20.days)
      dry_run(prepared, status: "blocked", problems: [ { "code" => "stock_undecided", "detail" => "…", "blocks" => true } ])
      expect(refusal(prepared)).to eq("dry_run_blocked")

      dry_run(prepared, problems: [ note("translation_missing") ])
      expect(refusal(prepared)).to eq("draft_would_lack")
      expect(described_class::CODES.last(2)).to eq(%w[side_waited_out side_distance])
    end

    # The walk: what the page, the report and the filters show is what the next runs would do.
    describe "in the line of candidates" do
      it "follows three main products that stand before it" do
        went_out("side", 1.hour)
        mains = [ candidate(main, 1), candidate(main, 2), candidate(main, 3) ]
        last = candidate(side, 4)

        expect(verdicts).to eq(mains.to_h { |prepared| [ prepared.id, nil ] }.merge(last.id => nil))
        expect(check.qualifying).to eq([ *mains.map(&:id), last.id ])
      end

      it "waits behind two main products, which is one too few" do
        went_out("side", 1.hour)
        mains = [ candidate(main, 1), candidate(main, 2) ]
        last = candidate(side, 3)

        expect(verdicts).to eq(mains[0].id => nil, mains[1].id => nil, last.id => "side_distance")
      end

      it "is passed over where it is first in line, and the main products behind it go" do
        went_out("side", 1.hour)
        first = candidate(side, 1)
        mains = [ candidate(main, 2), candidate(main, 3), candidate(main, 4) ]

        expect(verdicts).to eq(first.id => "side_distance", mains[0].id => nil, mains[1].id => nil, mains[2].id => nil)
        expect(check.summary).to eq("would_create" => 3, "waiting" => { "side_distance" => 1 }, "first" => mains.map(&:id))
        expect(check.ids_with("side_distance")).to eq([ first.id ])
        expect(check.ids_with("would_create")).to eq(mains.map(&:id))
      end

      it "lets one of several side products go, the newest, and the others wait behind it" do
        sides = [ candidate(side, 1), candidate(side, 2), candidate(side, 3), candidate(side, 4) ]

        expect(verdicts).to eq(sides[0].id => nil, sides[1].id => "side_distance", sides[2].id => "side_distance", sides[3].id => "side_distance")
        expect(check.summary).to eq("would_create" => 1, "waiting" => { "side_distance" => 3 }, "first" => [ sides[0].id ])
        expect(check.verdicts.to_h[sides[1].id].detail).to eq(
          "Waits its turn. It is a side product, and another side product is ahead of it in line: the scheduled run creates that one first, " \
          "and this one after 3 main products, or a day after the last side one. Push it yourself to send it now."
        )
      end

      it "does not count a product that another reason holds: it is no main product on the way" do
        went_out("side", 1.hour)
        mains = [ candidate(main, 1), candidate(main, 2) ]
        held = ready(first_seen: now - 150.minutes, franchise: main)
        dry_run(held, problems: [ note("translation_missing") ])
        last = candidate(side, 3)

        expect(verdicts).to eq(mains[0].id => nil, mains[1].id => nil, held.id => "draft_would_lack", last.id => "side_distance")
      end
    end

    describe "that waited 14 days" do
      it "is no longer created by the run, and is a person's to decide, from the fourteenth day on" do
        prepared = candidate(side, 1)
        wait = waiting_since(prepared, 14.days - 1.minute)
        expect(refusal(prepared)).to be_nil

        DraftWait.where(id: wait.id).update_all(waiting_since: now - 14.days)
        expect(refusal(prepared)).to eq("side_waited_out")
        expect(detail(prepared)).to eq(
          "Waited 14 days for its turn, since 1 December. The scheduled run no longer creates it. Push it yourself, exclude it, or mark it as a main product."
        )
      end

      it "stays so whatever the distance says, and while no franchise is main" do
        prepared = candidate(side, 1)
        waiting_since(prepared, 30.days)
        expect(Imports::Automation::Spacing.new(now: now).gate.open?).to be(true)
        expect(refusal(prepared)).to eq("side_waited_out")

        Franchise.update_all(standing: "side")
        expect(refusal(prepared)).to eq("side_waited_out")
        expect(check.summary).to include("would_create" => 0, "waiting" => { "side_waited_out" => 1 })
        expect(check.ids_with("side_waited_out")).to eq([ prepared.id ])
      end

      it "does not stand in the line: the next side product goes" do
        waited = candidate(side, 1)
        waiting_since(waited, 15.days)
        following = candidate(side, 2)

        expect(verdicts).to eq(waited.id => "side_waited_out", following.id => nil)
      end

      it "comes back only as a main product: its franchise sorted as main, or the product marked main, and holds again where it is side again" do
        prepared = candidate(side, 1)
        waiting_since(prepared, 15.days)

        # A person's word for this product alone (Imports::Decisions#set_standing).
        prepared.update_columns(standing: "main")
        expect(refusal(prepared)).to be_nil
        prepared.update_columns(standing: nil)
        expect(refusal(prepared)).to eq("side_waited_out")

        Franchises::Directory.new.set_standing(side, "main", by: "anna@example.com")
        expect(refusal(prepared)).to be_nil
        Franchises::Directory.new.set_standing(side, "side", by: "anna@example.com")
        expect(refusal(prepared)).to eq("side_waited_out")
      end

      it "names the day in the shop's time zone, and says where nobody sorted the franchise" do
        prepared = candidate(create(:franchise, name: "New Arrival"), 1)
        # 23:30 UTC on 30 November is 00:30 on 1 December in Berlin.
        DraftWait.create!(prepared_product: prepared, import_run: a_run, waiting_since: Time.utc(2026, 11, 30, 23, 30))

        expect(detail(prepared)).to eq(
          "Waited 14 days for its turn, since 1 December. The scheduled run no longer creates it. Push it yourself, exclude it, or mark it as a main product. " \
          "It counts as a side product because nobody sorted its franchise \"New Arrival\" yet: sort it on the page \"Franchises\"."
        )
      end
    end

    it "lets the writer rest on the run's own dry run only, and keeps the distance as the last word" do
      went_out("side", 1.hour)
      prepared = candidate(side, 1)
      expect(check.write_refusal(prepared.reload, prepared.shop_pushes.last).code).to eq("side_distance")

      old = dry_run(prepared, at: now - 11.minutes)
      expect(check.write_refusal(prepared.reload, old).code).to eq("not_own_dry_run")
    end

    it "gives a product's page the reason it waits its turn for, as the line of candidates has it, and nothing else" do
      first, second = candidate(side, 1), candidate(side, 2)
      waited = candidate(side, 3)
      waiting_since(waited, 14.days)
      lacking = ready(franchise: side)
      dry_run(lacking, problems: [ note("translation_missing") ])
      in_shop = candidate(side, 4)
      ShopProduct.create!(prepared_product: in_shop, shopify_product_id: "gid://shopify/Product/5", origin: "existing", basis: "manual", linked_by: "owner@example.com")

      expect(check.turn(first.reload)).to be_nil
      expect(check.turn(second.reload)).to have_attributes(code: "side_distance", detail: a_string_including("another side product is ahead of it in line"))
      expect(check.turn(waited.reload).code).to eq("side_waited_out")
      expect([ lacking, in_shop, candidate(main, 5), create(:prepared_product, franchise: side, state: "review") ].map { |prepared| check.turn(prepared.reload) }).to eq([ nil ] * 4)
    end

    it "does not walk the line for a product that is no candidate: one the shop has, or one that is not ready" do
      in_shop = candidate(side, 1)
      ShopProduct.create!(prepared_product: in_shop, shopify_product_id: "gid://shopify/Product/5", origin: "created", linked_by: "owner@example.com")
      in_review = create(:prepared_product, franchise: side, state: "review")
      expect(check).not_to receive(:verdicts)

      expect([ check.turn(in_shop.reload), check.turn(in_review) ]).to eq([ nil, nil ])
    end

    it "has words for every reason a list filters by" do
      expect(described_class::LABELS.keys).to match_array(described_class.filters)
      expect(described_class::LABELS.values_at("side_waited_out", "side_distance")).to eq([ "side product that waited 14 days, yours to decide", "side product, its turn has not come" ])
    end

    it "reads the database and writes nothing" do
      went_out("side", 1.hour)
      waiting_since(candidate(side, 1), 15.days)
      candidate(side, 2)
      before = [ PreparedProduct, DraftWait, ShopProduct, ShopPush, Franchise, ScheduledDraft ].map { |model| model.order(:id).map(&:attributes) }

      check.summary
      check.verdicts

      expect([ PreparedProduct, DraftWait, ShopProduct, ShopPush, Franchise, ScheduledDraft ].map { |model| model.order(:id).map(&:attributes) }).to eq(before)
    end
  end
end
