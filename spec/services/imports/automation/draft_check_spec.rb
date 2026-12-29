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
    dry_run(prepared, problems: [ note("selling_plan_through_seal"), note("other_statue_in_shop"), note("studio_to_create") ])

    expect(refusal(prepared)).to be_nil
    expect(check.write_refusal(prepared, prepared.shop_pushes.last)).to be_nil
  end

  # A step whose result is created with the product would run now, of these products
  # (spec/services/imports/version_lines_creation_spec.rb).
  def prepare_again(prepared)
    unless @due
      @due = Set.new
      allow(Imports::Pipeline).to receive(:new).and_wrap_original do |original, row, **options|
        original.call(row, **options).tap { |pipeline| allow(pipeline).to receive(:due_for_creation).and_return("version_lines") if @due.include?(row.id) }
      end
    end
    @due << prepared.id
  end

  # { a code of CODES => what makes a product that nothing else holds wait for it }, with a main franchise and a side product that went out an hour ago.
  def reasons
    {
    "not_ready" => ->(prepared) { prepared.update!(hold: "paused") },
    # The distance of side products (#121): a product that waited out its 14 days is a person's, whatever else is open.
    "side_waited_out" => ->(prepared) { DraftWait.create!(prepared_product: prepared, import_run: a_run, waiting_since: now - 14.days) },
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
    "version_lines_from_model" => lambda do |prepared|
      prepared.variants.sole.update_columns(edition: "A")
      prepared.version_lines.create!(label: "A", text: "red dress", source: "photos", field_origins: { "text" => "model" })
    end,
    "no_dry_run" => ->(prepared) { prepared.shop_pushes.create!(dry_run: false, status: "blocked", started_by: "owner@example.com", finished_at: now - 1.hour, created_at: now - 1.hour) },
    "dry_run_blocked" => ->(prepared) { dry_run(prepared, status: "blocked", problems: [ { "code" => "sku_in_shop", "detail" => "…", "blocks" => true } ]) },
    "not_a_creation" => ->(prepared) { dry_run(prepared, action: "complete", steps: [ { "name" => "sales_channels", "status" => "planned" } ]) },
    "step_not_planned" => ->(prepared) { dry_run(prepared, steps: created + [ { "name" => "selling_plan", "status" => "skipped" } ]) },
    "draft_would_lack" => ->(prepared) { dry_run(prepared, problems: [ note("translation_missing") ]) },
    "studio_alike" => ->(prepared) { dry_run(prepared, problems: [ note("studio_to_create"), note("studio_alike") ]) },
    # A step whose result is created with the product would run now (spec/services/imports/version_lines_creation_spec.rb).
    "preparation_due" => ->(prepared) { prepare_again(prepared) },
    # The distance itself, with a main franchise and a side product that went out an hour ago.
    "side_distance" => ->(_prepared) { }
  }
  end

  it "holds a product back for each reason, in the order of CODES" do
    cases = reasons
    sort_as("main")
    went_out("side", 1.hour)
    expect(cases.keys).to eq(described_class::CODES)

    cases.each do |code, make|
      prepared = ready
      dry_run(prepared, at: now - 2.minutes)
      make.call(prepared)
      expect(refusal(prepared)).to eq(code), "#{code}: #{refusal(prepared).inspect}"
      # What a person reads names no code (#118); a setting is named as the settings page names it.
      expect(detail(prepared)).to end_with(".").and(satisfy { |text| !text.match?(/\b[a-z]+_[a-z_]+\b|\bdigest\b|\bthe plan\b/) }), "#{code}: #{detail(prepared)}"
    end
  end

  # A line a model read from the photos (#117): a person looks at it first.
  it "holds back a product with a line from the photos while the switch is off, and none with a line that is not in use, a person's or the supplier's" do
    prepared = ready
    prepared.variants.sole.update_columns(edition: "Regular A")
    dry_run(prepared)
    line = prepared.version_lines.create!(label: "A", text: "red dress", source: "photos", field_origins: { "text" => "model" })

    expect(refusal(prepared)).to eq("version_lines_from_model")
    expect(detail(prepared)).to start_with("The AI read from the photos what A stands for, and the scheduled run does not create such a product")
    expect(check.verdicts.to_h[prepared.id].code).to eq("version_lines_from_model")
    with_env("IMPORT_AUTOMATION_MODEL_VARIANTS" => "true") { expect(refusal(prepared)).to be_nil }

    line.update!(label: "B")
    expect(refusal(prepared)).to be_nil
    line.update!(label: "A", field_origins: { "text" => "supplier" })
    expect(refusal(prepared)).to be_nil
    line.update!(field_origins: { "text" => "manual" }, locked_fields: %w[text], details: { "held_by" => prepared.variants.map(&:variant_key) })
    expect(refusal(prepared)).to be_nil
  end

  # The walk over the candidates reads these facts for all of them at once (#121, review): it says of each what the question about one product says.
  it "says of every candidate in the walk what it says of the product alone" do
    run = ImportRun.create!(stage: "drafts", status: "running", trigger: "cli", started_at: now, batch_limit: 1)
    cases = {
      "nothing" => [ nil, ->(_prepared) { } ],
      "an attempt" => [ "attempted", ->(prepared) { ScheduledDraft.create!(prepared_product: prepared, import_run: run, preview: prepared.shop_pushes.last, shop_domain: "test-shop.myshopify.com", started_at: now) } ],
      "a queued preparation" => [ "person_at", ->(prepared) { prepared.update_columns(run_requested_at: now - 1.minute) } ],
      "a waiting request" => [ "person_at", ->(prepared) { ShopPushRequest.create!(prepared_product: prepared, requested_by: "owner@example.com", dry_run: true, created_at: now - 1.minute) } ],
      "a request that finished" => [ nil, ->(prepared) { ShopPushRequest.create!(prepared_product: prepared, requested_by: "owner@example.com", dry_run: true, created_at: now - 1.minute, started_at: now - 1.minute, finished_at: now) } ],
      "a request that waited too long" => [ nil, ->(prepared) { ShopPushRequest.create!(prepared_product: prepared, requested_by: "owner@example.com", dry_run: true, created_at: now - 1.hour) } ],
      "a person's dry run of minutes ago" => [ "person_at", ->(prepared) { dry_run(prepared, by: "owner@example.com", at: now - 5.minutes) } ],
      "a person's dry run of an hour ago" => [ nil, ->(prepared) { dry_run(prepared, by: "owner@example.com", at: now - 1.hour) } ],
      "a person's failed write" => [ "person_write_failed", lambda do |prepared|
        prepared.shop_pushes.create!(dry_run: false, status: "failed", action: "create", started_by: "owner@example.com", finished_at: now - 2.hours, created_at: now - 2.hours)
        dry_run(prepared)
      end ],
      "the run's failed write" => [ nil, lambda do |prepared|
        prepared.shop_pushes.create!(dry_run: false, status: "failed", action: "create", started_by: Imports::Automation::BY, finished_at: now - 2.hours, created_at: now - 2.hours)
        dry_run(prepared)
      end ],
      "a person's write that went through" => [ nil, lambda do |prepared|
        prepared.shop_pushes.create!(dry_run: false, status: "done", action: "create", started_by: "owner@example.com", finished_at: now - 2.hours, created_at: now - 2.hours)
        dry_run(prepared)
      end ],
      "an open successor, as the old side" => [ "successor_open", ->(prepared) { SuccessorCandidate.create!(prepared_product: prepared, successor: create(:prepared_product)) } ],
      "an open successor, as the new side" => [ "successor_open", ->(prepared) { SuccessorCandidate.create!(prepared_product: create(:prepared_product), successor: prepared) } ],
      "a refused successor" => [ nil, ->(prepared) { SuccessorCandidate.create!(prepared_product: prepared, successor: create(:prepared_product), status: "refused", decided_by: "owner@example.com", decided_at: now) } ]
    }
    products = cases.to_h do |name, (_code, make)|
      prepared = ready
      dry_run(prepared, at: now - 2.minutes)
      make.call(prepared)
      [ name, prepared ]
    end
    walk = check.verdicts.to_h.transform_values { |found| found&.code }

    cases.each do |name, (code, _make)|
      expect(walk.fetch(products[name].id)).to eq(code), "#{name}: the walk says #{walk[products[name].id].inspect}"
      expect(refusal(products[name])).to eq(code), "#{name}: alone it is #{refusal(products[name]).inspect}"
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

  it "holds back every note but the three the owner let through" do
    (described_class::NOTES_THAT_WAIT + %w[a_note_added_later]).each do |code|
      prepared = ready
      dry_run(prepared, problems: [ note("selling_plan_through_seal"), note(code) ])
      expect(refusal(prepared)).to eq(code == "studio_alike" ? code : "draft_would_lack"), code
    end
  end

  # #159: the reason names the shop's studio and says what to do; what the draft would lack besides comes first.
  it "names the shop's studio that may be the new one" do
    prepared = ready
    alike = note("studio_alike").merge("detail" => "The shop has the studio \"BonLia\", which may be \"BanLia\": one letter is different.")
    dry_run(prepared, problems: [ note("studio_to_create"), alike ])

    expect(detail(prepared)).to eq(
      "The shop has the studio \"BonLia\". That may be the studio of this product, written a little differently. If it is the same studio, write it in the field " \
      "\"Studio / manufacturer\" as the shop does, and save. If it is another one, push the product yourself: that creates the studio."
    )
    second = alike.merge("detail" => "The shop has the studio \"BanLiaa\", which may be \"BanLia\": one letter is different.")
    dry_run(prepared, problems: [ alike, second ])
    expect(detail(prepared)).to start_with("The shop has the studios \"BonLia\" and \"BanLiaa\". One of them may be the studio of this product")
    dry_run(prepared, problems: [ alike, note("translation_missing") ])
    expect(refusal(prepared)).to eq("draft_would_lack")
    expect(detail(prepared)).to include("Translation missing, Studio maybe in the shop already")
  end

  # A note a later change adds must be decided about: it is in one of the
  # two lists, or this fails.
  it "knows every note a dry run can carry" do
    sources = %w[product_plan push completion].map { |name| File.read(Rails.root.join("app/services/shopify/#{name}.rb")) }
    codes = sources.flat_map { |source| source.scan(/\bnote\(\s*"([a-z_]+)"/).flatten }.uniq
    # What Shopify::ReleasedLines notes of released lines, and what a push adds to it (#117).
    lines = File.read(Rails.root.join("app/services/shopify/released_lines.rb")) + sources[1]
    codes |= lines.scan(/"(version_lines_[a-z_]+)"/).flatten - [ Shopify::ReleasedLines::TRANSLATIONS_STEP ]
    expect(sources.join.scan(/(?<!def )\bnote\(\s*[^"\s]/)).to eq([])

    expect(codes.size).to be > 20
    expect(codes - described_class::NOTES_THAT_PASS - described_class::NOTES_THAT_WAIT).to eq([])
    expect(described_class::NOTES_THAT_PASS & described_class::NOTES_THAT_WAIT).to eq([])
    expect(described_class::NOTES_THAT_PASS).to eq(%w[selling_plan_through_seal other_statue_in_shop studio_to_create])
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
    dry_run(lacking, problems: [ note("translation_missing") ])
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

  # What the lists say of a product that is not in the shop rests on these (#158; Admin::ShopOutlook).
  describe "the line of the lists" do
    def blocker(code) = { "code" => code, "detail" => "…", "blocks" => true }

    it "names the refusals that end without a person: four, each a reason of a candidate" do
      expect(described_class::BY_ITSELF).to eq(%w[person_at no_dry_run preparation_due side_distance])
      expect(described_class::BY_ITSELF - described_class.filters).to eq([])
      expect(described_class::APART.keys & described_class.filters).to eq([])
      refusals = described_class::CODES.to_h { |code| [ code, described_class::Refusal.new(code: code, detail: "…") ] }
      expect(refusals.select { |_code, found| described_class.by_itself?(found) }.keys).to match_array(described_class::BY_ITSELF)
      expect(described_class.by_itself?(nil)).to be(true)
      # A reason that is added later waits for a person until somebody named it.
      expect(described_class.by_itself?(described_class::Refusal.new(code: "added_later", detail: "…"))).to be(false)
    end

    it "begins with what the run's walk says and goes on with the ready products that are no candidates, newest listing first" do
      sort_as("main")
      went_out("side", 1.hour)
      main = ready(first_seen: now - 5.hours, standing: "main").tap { |prepared| dry_run(prepared) }
      unread = ready(first_seen: now - 4.hours, standing: "main")
      side = ready(first_seen: now - 3.hours, standing: "side").tap { |prepared| dry_run(prepared) }
      blocked = ready(first_seen: now - 2.hours, standing: "main").tap { |prepared| dry_run(prepared, status: "blocked", problems: [ blocker("sku_in_shop") ]) }
      waited = ready(first_seen: now - 90.minutes, standing: "side").tap do |prepared|
        dry_run(prepared, status: "blocked", problems: [ blocker("stock_undecided") ])
        waiting_since(prepared, 15.days)
      end
      [ ready(hold: "paused"), ready(first_seen: since.to_time - 1.day), create(:prepared_product, state: "review") ].each { |prepared| dry_run(prepared) }
      run = check.verdicts

      expect(run.map { |id, found| [ id, found&.code ] }).to eq([ [ side.id, "side_distance" ], [ main.id, nil ], [ waited.id, "side_waited_out" ] ])
      expect(check.line_verdicts.first(3)).to eq(run)
      expect(check.line_verdicts.drop(3).map { |id, found| [ id, found.code ] }).to eq([ [ blocked.id, "dry_run_blocked" ], [ unread.id, "no_dry_run" ] ])
      expect(check.line_among(PreparedProduct.ids)).to match_array(check.line_verdicts.map(&:first))
      everything = PreparedProduct.ids
      expect(statements { check.line_among(everything) }.size).to eq(1)
      expect(count_queries { expect(check.line_among([])).to eq([]) }).to eq(0)
    end

    it "lets a product without a dry run stand in nobody's way: it takes no side product's turn and is no main product ahead of one" do
      sort_as("main")
      went_out("side", 1.hour)
      3.times { |index| ready(first_seen: now - (index + 1).hours, standing: "main") }
      last = ready(first_seen: now - 6.hours, standing: "side").tap { |prepared| dry_run(prepared) }

      expect(check.line_verdicts.first.last.code).to eq("side_distance")
      expect(check.line_verdicts.to_h[last.id]).to eq(check.verdicts.to_h[last.id])
    end

    # "Somebody is working on it" ends by itself; what they found does not. The run's own walk names the first reason, as before.
    it "names what a person has to settle behind a reason that ends by itself, and leaves the run's walk as it is" do
      persons = ->(prepared, **options) { dry_run(prepared, by: "owner@example.com", at: now - 5.minutes, **options) }
      lacking = ready.tap { |prepared| persons.call(prepared, problems: [ note("translation_missing") ]) }
      nothing = ready.tap { |prepared| persons.call(prepared) }
      blocked = ready.tap { |prepared| persons.call(prepared, status: "blocked", problems: [ blocker("title_in_shop") ]) }
      stopped = ready.tap do |prepared|
        prepared.shop_pushes.create!(dry_run: false, status: "blocked", started_by: "owner@example.com", problems: [ blocker("title_in_shop") ], finished_at: now - 1.hour, created_at: now - 1.hour)
      end
      queued = ready.tap { |prepared| prepared.update_columns(run_requested_at: now - 1.minute) }
      line = check.line_verdicts.to_h

      # What ends by itself behind another that does is no news: the first reason stays.
      expect(line.delete(queued.id).code).to eq("person_at")
      expect(check.verdicts.to_h.transform_values(&:code)).to eq(lacking.id => "person_at", nothing.id => "person_at")
      expect(line.transform_values(&:code)).to eq(lacking.id => "draft_would_lack", nothing.id => "person_at", blocked.id => "dry_run_blocked", stopped.id => "dry_run_blocked")
      expect(line[stopped.id]).to have_attributes(named: "Title already in the shop", detail: "Something is in the way: Title already in the shop. Look under \"Shop\".")
      expect([ refusal(blocked), refusal(stopped) ]).to eq(%w[person_at no_dry_run])
    end

    it "goes by what a person's refused write says of the product, not by a write that was not carried out" do
      write = lambda do |*codes|
        ready.tap do |prepared|
          prepared.shop_pushes.create!(dry_run: false, status: "blocked", started_by: "owner@example.com", problems: codes.map { |code| blocker(code) },
                                       finished_at: now - 1.hour, created_at: now - 1.hour)
        end
      end
      refused = %w[preview_outdated product_busy push_not_confirmed push_not_released].map { |code| write.call(code) }
      found = write.call("preview_outdated", "title_in_shop")
      line = check.line_verdicts.to_h

      expect(refused.map { |prepared| line[prepared.id].code }.uniq).to eq(%w[no_dry_run])
      expect(line[found.id].code).to eq("dry_run_blocked")
    end

    it "leaves a product whose studio may be in the shop to a person, and one whose studio is new to the run" do
      alike = ready.tap { |prepared| dry_run(prepared, problems: [ note("studio_to_create"), note("studio_alike") ]) }
      fresh = ready.tap { |prepared| dry_run(prepared, problems: [ note("studio_to_create") ]) }
      line = check.line_verdicts.to_h

      expect(line[alike.id].code).to eq("studio_alike")
      expect(described_class.by_itself?(line[alike.id])).to be(false)
      expect(line[fresh.id]).to be_nil
    end

    it "says why the run never takes a ready product, at the boundary of the first day and of the listing's age, with the same queries for one and for many" do
      before = ready(first_seen: Time.utc(2026, 11, 30, 22, 59)) # 23:59 on 30 November in Berlin
      on_the_day = ready(first_seen: Time.utc(2026, 11, 30, 23, 0)) # 00:00 on 1 December in Berlin
      old, week = [ now - 8.days - 1.second, now - 8.days ].map { |picture| ready.tap { |prepared| prepared.supplier_product.update_columns(first_picture_at: picture) } }
      gone = ready.tap { |prepared| prepared.sources.delete_all }
      all = [ before, on_the_day, old, week, gone ]

      expect(check.line_among(all.map(&:id))).to match_array([ on_the_day.id, week.id ])
      expect(check.apart(all.map(&:id))).to eq(before.id => "before_first_day", on_the_day.id => nil, old.id => "old_at_first_sight", week.id => nil, gone.id => "no_listing")
      expect(count_queries { check.apart([ on_the_day.id ]) }).to eq(count_queries { check.apart(all.map(&:id)) })
      expect(check.apart([])).to eq({})
      # Without a first day there is no line, and nobody asks it (DraftCheck.resting).
      without = described_class.new(now: now, since: nil)
      expect(without.line_verdicts).to eq([])
      expect(without.line_among(all.map(&:id))).to eq([])
      expect(without.apart([ before.id ])).to eq(before.id => nil)
    end

    it "carries what is in the way or lacking in words of its own, for these two reasons alone" do
      blocked = ready.tap { |prepared| dry_run(prepared, status: "blocked", problems: [ blocker("sku_in_shop"), blocker("scale_not_in_shop") ]) }
      lacking = ready.tap { |prepared| dry_run(prepared, problems: [ note("selling_plan_through_seal"), note("translation_missing") ]) }
      other = ready
      named = ->(prepared) { check.refusal(prepared.reload, prepared.shop_pushes.last).named }

      expect(named.call(blocked)).to eq("SKU already in the shop, Scale not in the shop")
      expect(named.call(lacking)).to eq("Translation missing")
      [ blocked, lacking ].each { |prepared| expect(detail(prepared)).to include(": #{named.call(prepared)}. ") }
      expect(named.call(other)).to be_nil
    end
  end

  # #171: the numbers of the supplier catalog's tabs. It leaves out the two refusals that are asked last, since each ends by itself.
  describe "the IDs of what the run goes on with, without the reasons" do
    def by_the_walk = check.line_verdicts.filter_map { |id, found| id if described_class.by_itself?(found) }

    it "are those of the walk, for every refusal: alone, behind somebody at the product, with the preparation due, and of a main product" do
      sort_as("main")
      went_out("side", 1.hour)
      with = { "alone" => ->(_prepared) { }, "a person" => ->(prepared) { prepared.update_columns(run_requested_at: now - 1.minute) }, "due" => ->(prepared) { prepare_again(prepared) } }
      products = reasons.flat_map do |code, make|
        with.flat_map do |name, more|
          %w[side main].map do |standing|
            prepared = ready(standing: standing)
            dry_run(prepared, at: now - 2.minutes)
            make.call(prepared)
            more.call(prepared)
            [ [ code, name, standing ], prepared.id ]
          end
        end
      end.to_h
      line = check.line_verdicts.to_h

      # Every refusal of a candidate is among them, and both answers.
      expect(line.values.map { |found| found&.code }.uniq).to match_array([ nil, *described_class::CODES - described_class::NO_CANDIDATE - %w[in_shop] ])
      expect(check.going_on).to match_array(by_the_walk)
      # A product a person marked as main never waits out: it goes on.
      expect(products.select { |(_, _, standing), id| standing == "side" && check.going_on.include?(id) }.keys.map(&:first).uniq).to eq(described_class::BY_ITSELF)
      expect(products.values_at([ "preparation_due", "alone", "main" ], [ "side_distance", "alone", "side" ]) - check.going_on).to eq([])
      with_env("IMPORT_AUTOMATION_MODEL_VARIANTS" => "true") { expect(check.going_on).to match_array(by_the_walk) }
    end

    it "rest on the two refusals that are left out being the last that are asked, and ending without a person" do
      expect(described_class::CODES.last(2)).to eq(%w[preparation_due side_distance])
      expect(described_class::BY_ITSELF).to include(*described_class::CODES.last(2))
    end

    it "are none without a start date but what waited out, and none of that" do
      dry_run(ready)
      waiting_since(ready, 15.days)

      expect(described_class.new(now: now, since: nil).going_on).to eq([])
      expect(check.going_on.size).to eq(1)
    end

    it "ask no step of the preparation, and the same statements for one product and for many, whatever they have" do
      one_more = lambda do |number|
        prepared = ready
        number.times { create(:prepared_variant, prepared_product: prepared, edition: "A") }
        prepared.version_lines.create!(label: "A", text: "red dress", source: "photos", field_origins: { "text" => "supplier" })
        dry_run(prepared, steps: created + [ { "name" => "images", "status" => "planned", "variables" => { "text" => "long" } } ])
      end
      one_more.call(1)
      check.going_on
      expect(Imports::Pipeline).not_to receive(:new)
      one = statements { check.going_on }
      5.times { one_more.call(3) }

      expect(statements { expect(check.going_on.size).to eq(6) }.size).to eq(one.size)
    end
  end

  it "asks about many products with the statements of one, whatever images and variants they have" do
    with_images_and_variants = lambda do |number|
      prepared = ready
      number.times { |index| create(:product_image, product: prepared.supplier_product, position: index) }
      number.times do
        variant = create(:product_variant, product: prepared.supplier_product)
        create(:prepared_variant, prepared_product: prepared).sources.create!(product_variant: variant)
      end
      dry_run(prepared)
    end
    with_images_and_variants.call(1)
    check.verdicts
    one = statements { check.verdicts }
    3.times { with_images_and_variants.call(3) }

    expect(statements { expect(check.verdicts.size).to eq(4) }.size).to eq(one.size)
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
        "Waits its turn. It is a side product, and the last side product went out 5 hours ago. Since then 1 main product was created. " \
        "The scheduled run creates it after 3 main products, or a day after the last side one. Push it yourself to send it now."
      )
    end

    it "goes after three main products, and a main product is never held" do
      prepared = candidate(side, 1)
      went_out("side", 50.minutes)
      2.times { |index| went_out("main", (40 - index).minutes) }
      expect(detail(prepared)).to start_with("Waits its turn. It is a side product, and the last side product went out 50 minutes ago. Since then 2 main products were created. The")
      expect(refusal(candidate(main, 2))).to be_nil

      went_out("main", 10.minutes)
      expect(refusal(prepared)).to be_nil
    end

    it "words a moment ago as a minute, and an hour as one hour" do
      prepared = candidate(side, 1)
      row = went_out("side", 20.seconds)
      expect(detail(prepared)).to include("went out 1 minute ago. Since then no main product was created. The")
      row.update_columns(created_at: now - 119.minutes)
      expect(detail(prepared)).to include("went out 1 hour ago. Since then no main product was created. The")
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

    it "names the distance last: every other reason of the product comes first" do
      went_out("side", 1.hour)
      prepared = ready(franchise: side)
      dry_run(prepared, status: "blocked", problems: [ { "code" => "stock_undecided", "detail" => "…", "blocks" => true } ])
      expect(refusal(prepared)).to eq("dry_run_blocked")

      dry_run(prepared, problems: [ note("translation_missing") ])
      expect(refusal(prepared)).to eq("draft_would_lack")
      expect(described_class::CODES.last).to eq("side_distance")
    end

    # Only what is true (#121, review): a product in line is not one that went out.
    describe "the sentence of a product that waits" do
      it "says of the main products in line that they are in line, and counts as created only what was created" do
        went_out("side", 2.hours)
        mains = [ candidate(main, 1), candidate(main, 2) ]
        last = candidate(side, 3)
        expect(ShopProduct.where(origin: "created").count).to eq(1)

        found = check.turn(last.reload)

        expect(found.detail).to eq(
          "Waits its turn. It is a side product, and the last side product went out 2 hours ago. Since then no main product was created, " \
          "and 2 main products are ahead of it in line. The scheduled run creates it after 3 main products, or a day after the last side one. " \
          "Push it yourself to send it now."
        )
        expect(mains.map { |prepared| check.turn(prepared.reload) }).to eq([ nil, nil ])
      end

      it "counts apart what was created and what is in line" do
        went_out("side", 3.hours)
        went_out("main", 2.hours)
        candidate(main, 1)
        last = candidate(side, 2)

        expect(check.turn(last.reload).detail).to include("went out 3 hours ago. Since then 1 main product was created, and 1 main product is ahead of it in line. The")
      end

      it "says of an attempt nobody knows the outcome of that it is one, not that a product went out" do
        attempted = create(:prepared_product, franchise: side)
        preview = attempted.shop_pushes.create!(dry_run: true, status: "planned", started_by: Imports::Automation::BY, finished_at: now - 2.hours)
        ScheduledDraft.create!(prepared_product: attempted, import_run: a_run, preview: preview, shop_domain: "test-shop.myshopify.com", started_at: now - 2.hours,
                               status: "failed", finished_at: now - 2.hours)
        prepared = candidate(side, 1)

        expect(detail(prepared)).to eq(
          "Waits its turn. It is a side product, and the scheduled run set out to create a side product 2 hours ago and nobody knows what came of it, " \
          "so it counts as gone out. Since then no main product was created. The scheduled run creates it after 3 main products, " \
          "or a day after the last side one. Push it yourself to send it now."
        )
        expect(detail(prepared)).not_to include("went out")
      end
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

    # The walk loads a slice of the candidates at a time (#151); the line is one line.
    it "keeps its place in the line across the slices the candidates are loaded in" do
      went_out("side", 1.hour)
      waited = candidate(side, 1)
      waiting_since(waited, 15.days)
      early = candidate(side, 2)
      mains = [ candidate(main, 3), candidate(main, 4), candidate(main, 5) ]
      turn = candidate(side, 6)
      behind = candidate(side, 7)
      closed = candidate(side, 8)
      waiting_since(closed, 16.days)
      dry_run(closed, status: "blocked", problems: [ { "code" => "stock_undecided", "detail" => "…", "blocks" => true } ])
      whole = check.verdicts.map { |id, found| [ id, found&.code, found&.detail ] }

      expect(whole.map { |id, code, _detail| [ id, code ] }).to eq(
        [ [ waited.id, "side_waited_out" ], [ early.id, "side_distance" ], *mains.map { |prepared| [ prepared.id, nil ] }, [ turn.id, nil ], [ behind.id, "side_distance" ],
          [ closed.id, "side_waited_out" ] ]
      )
      (1..4).each do |size|
        stub_const("Imports::Automation::Selection::SLICE", size)
        expect(check.verdicts.map { |id, found| [ id, found&.code, found&.detail ] }).to eq(whole)
      end
    end

    describe "that waited 14 days" do
      def sentence(since = "1 December")
        "Waited 14 days for its turn, since #{since}. The scheduled run no longer creates it, also if its franchise is sorted as main. " \
          "Push it yourself, exclude it, or mark this product itself as a main product."
      end

      it "is no longer created by the run, and is a person's to decide, from the fourteenth day on" do
        prepared = candidate(side, 1)
        wait = waiting_since(prepared, 14.days - 1.minute)
        expect(refusal(prepared)).to be_nil

        DraftWait.where(id: wait.id).update_all(waiting_since: now - 14.days)
        expect(refusal(prepared)).to eq("side_waited_out")
        expect(detail(prepared)).to eq(sentence)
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

      # The owner, 2026-12-23: "Und aus der Stau-Liste nichts veröffentlichen, das entscheide ich dann manuell".
      it "is not handed back to the run in bulk: not by its franchise sorted as main, a merge into a main franchise or another franchise" do
        waited = [ candidate(side, 1), candidate(side, 2), candidate(side, 3) ]
        waited.each { |prepared| waiting_since(prepared, 15.days) }
        directory = Franchises::Directory.new

        directory.set_standing(side, "main", by: "anna@example.com")
        expect(waited.map { |prepared| refusal(prepared) }).to eq([ "side_waited_out" ] * 3)
        expect(check.summary).to include("would_create" => 0, "waiting" => { "side_waited_out" => 3 })

        directory.set_standing(side, "side", by: "anna@example.com")
        directory.merge(side, into: main)
        expect(waited.map { |prepared| Imports::Standing.of(prepared.reload).value }).to eq([ "main" ] * 3)
        expect(waited.map { |prepared| refusal(prepared) }).to eq([ "side_waited_out" ] * 3)

        waited.first.update_columns(franchise_id: create(:franchise, name: "Another Main", standing: "main", standing_set_by: "anna@example.com", standing_set_at: now).id)
        expect(refusal(waited.first)).to eq("side_waited_out")
      end

      it "comes back to the run only where a person marks the product itself as main, and is a person's again once that word is taken back" do
        prepared = candidate(side, 1)
        waiting_since(prepared, 15.days)

        # A person's word for this product alone (Imports::Decisions#set_standing).
        prepared.update_columns(standing: "main")
        expect(refusal(prepared)).to be_nil
        expect(check.summary).to include("would_create" => 1, "waiting" => {})
        prepared.update_columns(standing: "side")
        expect(refusal(prepared)).to eq("side_waited_out")
        prepared.update_columns(standing: nil)
        expect(refusal(prepared)).to eq("side_waited_out")
      end

      it "names the day in the shop's time zone" do
        prepared = candidate(create(:franchise, name: "New Arrival"), 1)
        # 23:30 UTC on 30 November is 00:30 on 1 December in Berlin.
        DraftWait.create!(prepared_product: prepared, import_run: a_run, waiting_since: Time.utc(2026, 11, 30, 23, 30))

        expect(detail(prepared)).to eq(sentence)
      end

      # A closed pre-order: its dry run is blocked, and it is no candidate any more.
      describe "and has something else open" do
        let(:blocked) { { "code" => "stock_undecided", "detail" => "…", "blocks" => true } }

        it "stays on its list with that reason, until a person decides" do
          prepared = candidate(side, 1)
          waiting_since(prepared, 15.days)
          dry_run(prepared, status: "blocked", problems: [ blocked ])
          expect(check.candidates.pluck(:id)).to eq([])

          expect(refusal(prepared)).to eq("side_waited_out")
          expect(detail(prepared)).to eq("#{sentence('30 November')} Something else is open too: Something is in the way: Starting stock not known. Look under \"Shop\".")
          expect(verdicts).to eq(prepared.id => "side_waited_out")
          expect(check.summary).to eq("would_create" => 0, "waiting" => { "side_waited_out" => 1 }, "first" => [])
          expect(check.ids_with("side_waited_out")).to eq([ prepared.id ])
          expect(check.turn(prepared.reload).detail).to end_with("Something else is open too: Something is in the way: Starting stock not known. Look under \"Shop\".")
        end

        it "names every other reason the same way, and comes after the candidates in the list" do
          closed = candidate(side, 1)
          waiting_since(closed, 15.days)
          dry_run(closed, status: "blocked", problems: [ blocked ])
          lacking = candidate(side, 2)
          waiting_since(lacking, 15.days)
          dry_run(lacking, problems: [ note("translation_missing") ])
          busy = candidate(side, 3)
          waiting_since(busy, 15.days)
          busy.update_columns(run_requested_at: now - 1.minute)
          of_main = candidate(main, 4)

          expect(detail(lacking)).to end_with("Something else is open too: The draft would not be complete: Translation missing. Look at it and push it yourself.")
          expect(detail(busy)).to end_with("Something else is open too: Somebody is working on this product. The scheduled run waits until they are done.")
          # The candidates in the run's order, then the product that is none any more.
          expect(verdicts.to_a).to eq([ [ lacking.id, "side_waited_out" ], [ busy.id, "side_waited_out" ], [ of_main.id, nil ], [ closed.id, "side_waited_out" ] ])
        end

        # The dashboard's row and the daily report count and name them through #waited.
        it "gives the same products as one query, whatever else is open with them, and none whose days are not over" do
          closed = candidate(side, 1)
          waiting_since(closed, 15.days)
          dry_run(closed, status: "blocked", problems: [ blocked ])
          in_line = candidate(side, 2)
          waiting_since(in_line, 14.days)
          dry_run(in_line)
          not_yet = candidate(side, 3)
          waiting_since(not_yet, 14.days - 1.second)
          dry_run(not_yet)
          candidate(main, 4)

          expect(check.waited.pluck(:id)).to match_array([ closed.id, in_line.id ])
          expect(check.waited.pluck(:id)).to match_array(check.ids_with("side_waited_out"))
          expect(count_queries { check.waited.count }).to eq(1)

          ShopProduct.create!(prepared_product: closed, shopify_product_id: "gid://shopify/Product/7", origin: "created", linked_by: "owner@example.com")
          in_line.update_columns(hold: "paused")
          expect(check.waited.pluck(:id)).to eq([]).and eq(check.ids_with("side_waited_out"))
        end

        it "leaves the list once a person decided: pushed, paused, excluded, or the product marked as main" do
          pushed, paused, excluded, marked = Array.new(4) do |index|
            candidate(side, index + 1).tap do |prepared|
              waiting_since(prepared, 15.days)
              dry_run(prepared, status: "blocked", problems: [ blocked ])
            end
          end
          expect(check.ids_with("side_waited_out")).to match_array([ pushed, paused, excluded, marked ].map(&:id))

          ShopProduct.create!(prepared_product: pushed, shopify_product_id: "gid://shopify/Product/6", origin: "created", linked_by: "owner@example.com")
          paused.update_columns(hold: "paused")
          excluded.update_columns(state: "excluded")
          marked.update_columns(standing: "main")

          expect(check.ids_with("side_waited_out")).to eq([])
          # None of them is in the line any more: not as held, not as blocked.
          expect(verdicts).to eq({})
          expect(refusal(marked)).to eq("dry_run_blocked")
        end

        it "does not list a product whose wait is younger, or that never waited" do
          young = candidate(side, 1)
          waiting_since(young, 13.days)
          never = candidate(side, 2)
          [ young, never ].each { |prepared| dry_run(prepared, status: "blocked", problems: [ blocked ]) }

          expect(verdicts).to eq({})
        end
      end
    end

    it "lets the writer rest on the run's own dry run only, and keeps the distance as the last word" do
      went_out("side", 1.hour)
      prepared = candidate(side, 1)
      expect(check.write_refusal(prepared.reload, prepared.shop_pushes.last).code).to eq("side_distance")

      old = dry_run(prepared, at: now - 11.minutes)
      expect(check.write_refusal(prepared.reload, old).code).to eq("not_own_dry_run")

      # A product that waited out is said to be that, whatever its dry run is.
      waiting_since(prepared, 15.days)
      expect(check.write_refusal(prepared.reload, old).code).to eq("side_waited_out")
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

    # The page of a product (#121, review): the line is walked only for a side product that may wait for its turn.
    describe "for a product's page" do
      it "does not walk the line for a product that is no side candidate: in the shop, not ready, held, not eligible, main, or waited out" do
        in_shop = candidate(side, 1)
        ShopProduct.create!(prepared_product: in_shop, shopify_product_id: "gid://shopify/Product/5", origin: "created", linked_by: "owner@example.com")
        in_review = create(:prepared_product, franchise: side, state: "review")
        held = candidate(side, 2, hold: "paused")
        ineligible = candidate(side, 3, eligibility: "manual_review")
        of_main = candidate(main, 4)
        waited = candidate(side, 5)
        waiting_since(waited, 15.days)
        expect(check).not_to receive(:verdicts)

        expect([ in_shop, in_review, held, ineligible, of_main ].map { |prepared| check.turn(prepared.reload) }).to eq([ nil ] * 5)
        expect(check.turn(waited.reload).code).to eq("side_waited_out")
      end

      it "says only that a product waited out where it is asked not to walk the line, and looks the wait up for a product in any state" do
        went_out("side", 1.hour)
        waits = candidate(side, 1)
        waited = candidate(side, 2)
        waiting_since(waited, 15.days)
        in_review = create(:prepared_product, franchise: side, state: "review")
        expect(check).not_to receive(:verdicts)

        expect(check.turn(waits.reload, walk: false)).to be_nil
        expect(check.turn(waited.reload, walk: false).code).to eq("side_waited_out")
        # The same lookups for a ready product and for one in review: a product's page costs the same in every state.
        lookups = lambda do |prepared|
          found = []
          counter = ->(*, payload) { found << payload[:sql][/FROM "(\w+)"/, 1] unless payload[:name].in?(%w[SCHEMA TRANSACTION]) || payload[:cached] }
          FeedSettings::Store.with_snapshot { ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { check.turn(prepared, walk: false) } }
          found
        end
        expect(lookups.call(PreparedProduct.find(waits.id))).to eq(lookups.call(PreparedProduct.find(in_review.id)))
      end

      it "does not walk the line while no franchise is main" do
        Franchise.update_all(standing: "side")
        prepared = candidate(side, 1)
        expect(check).not_to receive(:verdicts)

        expect(check.turn(prepared.reload)).to be_nil
      end

      it "asks the same number of queries for a line of 4 and a line of 24" do
        went_out("side", 1.hour)
        count = lambda do |prepared|
          queries = 0
          counter = ->(*, payload) { queries += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) || payload[:cached] }
          # As in a request, which reads the settings once (FeedSettings::Store.memoize!).
          FeedSettings::Store.with_snapshot do
            ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { described_class.new(now: now, since: since).turn(prepared) }
          end
          queries
        end
        4.times { |index| candidate(index.even? ? main : side, index + 1) }
        last = candidate(side, 100)
        few = count.call(PreparedProduct.find(last.id))

        20.times { |index| candidate(index.even? ? main : side, index + 10) }
        many = count.call(PreparedProduct.find(last.id))

        expect(described_class.new(now: now, since: since).turn(PreparedProduct.find(last.id)).code).to eq("side_distance")
        expect(many).to eq(few)
      end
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
      check.line_verdicts
      check.apart(check.line_among(PreparedProduct.ids))

      expect([ PreparedProduct, DraftWait, ShopProduct, ShopPush, Franchise, ScheduledDraft ].map { |model| model.order(:id).map(&:attributes) }).to eq(before)
    end
  end
end
