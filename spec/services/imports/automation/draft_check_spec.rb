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
      end
    }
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
end
