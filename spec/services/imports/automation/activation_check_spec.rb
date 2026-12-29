require "rails_helper"

# Which drafts the scheduled run activates in the stage activate (#29), and
# why one waits: read from the database alone. No request, no write.
RSpec.describe Imports::Automation::ActivationCheck do
  let(:now) { Time.utc(2026, 12, 12, 10) }
  let(:check) { described_class.new(now: now) }
  let(:by) { Imports::Automation::BY }
  let(:activate) { [ { "name" => "activate", "status" => "planned", "operation" => "UpdateProduct" } ] }

  around { |example| travel_to(now) { example.run } }

  # The preparation is not what this spec is about: no step is due, unless an example says so.
  before { allow_any_instance_of(Imports::Pipeline).to receive(:due_step).and_return(nil) }

  # A draft the scheduled run created at the time given, which a push last
  # read as a draft, with one variant the import keeps and the shop's number.
  def draft(sku = "dragon-studio-messmer", created: now - 49.hours, available: 2, linked_by: by, **listing)
    prepared = stocked_product(skus: [ sku ], origin: "created", managed: true, listing: { availability: "in_stock" }.merge(listing), now: created)
    prepared.update_columns(state: "ready", eligibility: "eligible")
    prepared.shop_product.update_columns(linked_by: linked_by, created_at: created)
    variant = prepared.shop_variants.sole
    started_with(variant)
    shop_stated(variant, available) unless available.nil?
    read_as(prepared, "DRAFT", at: created)
    prepared.reload
  end

  # A push of the product that read the shop's product with the status given.
  def read_as(prepared, status, at: now - 1.hour, by: self.by, dry_run: false, action: "create", push_status: "done", problems: [])
    prepared.shop_pushes.create!(dry_run: dry_run, status: push_status, action: action, started_by: by, shopify_product_id: prepared.shop_product.shopify_product_id,
                                 product_status: status, problems: problems, created_at: at, updated_at: at, finished_at: at)
  end

  def dry_run(prepared, at: now - 1.minute, by: self.by, status: "planned", action: "activate", steps: activate, problems: [])
    prepared.shop_pushes.create!(dry_run: true, status: status, action: action, started_by: by, steps: steps, problems: problems, product_status: "DRAFT",
                                 shopify_product_id: prepared.shop_product.shopify_product_id, created_at: at, updated_at: at, finished_at: at)
  end

  def run(at: now - 1.hour) = ImportRun.create!(stage: "activate", status: "done", trigger: "cli", started_at: at, finished_at: at + 1.minute, batch_limit: 10)

  def created_by_run(prepared, status: "done", import_run: run(at: prepared.shop_product.created_at))
    preview = prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "create", started_by: by, finished_at: prepared.shop_product.created_at,
                                           created_at: prepared.shop_product.created_at - 1.minute)
    ScheduledDraft.create!(prepared_product: prepared, import_run: import_run, preview: preview, shop_domain: ShopifyHelpers::SHOP,
                           started_at: prepared.shop_product.created_at, status: status, finished_at: (prepared.shop_product.created_at if status))
  end

  def note(code) = { "code" => code, "detail" => "…", "blocks" => false }
  def blocker(code) = { "code" => code, "detail" => "…", "blocks" => true }
  def refusal(prepared, **options) = check.refusal(prepared.reload, **options)&.code

  describe "the candidates" do
    it "are the drafts the scheduled run created itself that a push last read as drafts, oldest first" do
      newer = draft("a-1", created: now - 50.hours)
      older = draft("a-2", created: now - 60.hours)
      persons = draft("a-3", linked_by: "owner@example.com")
      active = draft("a-4")
      read_as(active, "ACTIVE")
      # Read as a draft, and gone when a push last looked (#171).
      gone = draft("a-6")
      looked(gone, :missing, action: "activate")
      had = stocked_product(skus: [ "a-5" ], origin: "existing")
      had.shop_product.update_columns(linked_by: by)
      read_as(had, "DRAFT")

      expect(check.candidate_ids).to eq([ older.id, newer.id ])
      expect(check.candidate_ids).not_to include(persons.id, active.id, had.id, gone.id)
    end
  end

  it "lets a draft through that waited, is ready, and whose stock is on offer" do
    prepared = draft
    created_by_run(prepared)

    expect(refusal(prepared)).to be_nil
    expect(check.write_refusal(prepared, dry_run(prepared), since: now - 5.minutes)).to be_nil
  end

  it "holds a draft back for each reason, in the order of CODES" do
    cases = {
      "attempted" => lambda do |prepared|
        ScheduledActivation.create!(prepared_product: prepared, import_run: run, preview: dry_run(prepared, at: now - 2.hours), shop_domain: ShopifyHelpers::SHOP,
                                    started_at: now - 2.hours, status: "blocked", finished_at: now - 2.hours)
      end,
      "on_hold" => ->(prepared) { prepared.update_columns(hold: "paused") },
      "not_ready" => ->(prepared) { prepared.update_columns(state: "review") },
      "waiting_time" => ->(prepared) { prepared.shop_product.update_columns(created_at: now - 47.hours) },
      # Its creation ended unknown (created_by_run below): a row that is never changed.
      "draft_in_doubt" => ->(_prepared) { },
      "person_at" => ->(prepared) { prepared.update_columns(run_requested_at: now - 1.minute) },
      "person_write_failed" => ->(prepared) { read_as(prepared, "DRAFT", by: "owner@example.com", push_status: "failed", action: "complete", at: now - 2.hours) },
      "successor_open" => ->(prepared) { SuccessorCandidate.create!(prepared_product: create(:prepared_product), successor: prepared) },
      "preparation_due" => ->(_prepared) { allow_any_instance_of(Imports::Pipeline).to receive(:due_step).and_return("product_analysis") },
      "stock_unknown" => ->(prepared) { prepared.shop_variants.sole.update_columns(shop_available: nil, shop_available_at: nil) },
      "supplier_unknown" => ->(prepared) { prepared.supplier_product.update_columns(last_error: "timeout") },
      "stock_to_lower" => ->(prepared) { prepared.supplier_product.update_columns(availability: "out_of_stock") },
      "nothing_on_offer" => ->(prepared) { shop_stated(prepared.shop_variants.sole, 0, at: now + 1.second) },
      "activation_error" => lambda do |prepared|
        ImportRun.create!(stage: "activate", status: "done", trigger: "cli", started_at: now - 30.minutes, finished_at: now - 29.minutes, batch_limit: 10, activation_errors: [ prepared.id ])
      end,
      "looked_at" => ->(prepared) { dry_run(prepared, at: now - 2.hours, status: "blocked", problems: [ blocker("draft_differs") ]) }
    }
    expect(cases.keys).to eq(described_class::CODES)

    cases.each_with_index do |(code, make), index|
      allow_any_instance_of(Imports::Pipeline).to receive(:due_step).and_return(nil)
      prepared = draft("b-#{index}")
      created_by_run(prepared, status: code == "draft_in_doubt" ? "unknown" : "done")
      make.call(prepared)
      expect(refusal(prepared)).to eq(code), code
      expect(check.refusal(prepared).detail).to be_present
    end
  end

  it "waits for an open successor proposal, whichever side of it the draft is, and for no other" do
    prepared = draft
    created_by_run(prepared)
    settled = SuccessorCandidate.create!(prepared_product: prepared, successor: create(:prepared_product), status: "refused", decided_by: "owner@example.com", decided_at: now)
    expect(refusal(prepared)).to be_nil

    settled.update!(status: "open", decided_by: nil, decided_at: nil)
    expect(refusal(prepared)).to eq("successor_open")
  end

  it "never activates a draft in the run that created it, whatever its age" do
    prepared = draft
    creating = run(at: now - 2.minutes)
    created_by_run(prepared, import_run: creating)

    expect(refusal(prepared, run: creating)).to eq("waiting_time")
    expect(refusal(prepared, run: run)).to be_nil
  end

  it "counts the waiting time from the creation of the draft, with the hours the owner set" do
    prepared = draft(created: now - 2.hours)

    expect(refusal(prepared)).to eq("waiting_time")
    expect(check.due_at(prepared)).to eq(now + 46.hours)
    with_env("IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS" => "1") { expect(refusal(prepared)).to be_nil }
    # There is no 0: the smallest waiting time is an hour.
    with_env("IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS" => "0") { expect(check.due_at(prepared)).to eq(now - 1.hour) }
    prepared.shop_product.update_columns(created_at: now - 30.minutes)
    with_env("IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS" => "0") { expect(refusal(prepared)).to eq("waiting_time") }
  end

  it "lets a creation that ended incomplete through, and one that failed once a person's push completed it" do
    incomplete = draft("c-1")
    created_by_run(incomplete, status: "incomplete")
    expect(refusal(incomplete)).to be_nil

    failed = draft("c-2")
    created_by_run(failed, status: "failed")
    expect(refusal(failed)).to eq("draft_in_doubt")
    read_as(failed, "DRAFT", by: "owner@example.com", action: "complete", at: now - 40.minutes)
    expect(refusal(failed)).to be_nil
  end

  # The conservative reading where something is not known (the review of
  # #29): a draft goes live only where both the shop's number and the
  # supplier's state are known, also where the rule would cut nothing.
  it "waits while the shop's number is not known, while the supplier's state is not known, and for a closed listing without own units" do
    unread = draft("d-1", available: nil)
    expect(refusal(unread)).to eq("stock_unknown")
    expect(check.refusal(unread).detail).to include("daily run")

    # Unknown at the supplier: the last reading failed, it is older than
    # STOCK_SUPPLIER_MAX_AGE_HOURS, or it never happened. The rule cuts
    # nothing then (supplier_unknown), and the shop's 2 would go live.
    failed = draft("d-3")
    expect(refusal(failed)).to be_nil
    failed.supplier_product.update_columns(last_error: "timeout")
    expect(refusal(failed)).to eq("supplier_unknown")
    expect(Stock::Status.rows(failed.shop_variants).sole.decision.reason).to eq("supplier_unknown")

    old = draft("d-4")
    old.supplier_product.update_columns(last_scraped_at: now - 73.hours)
    expect(refusal(old)).to eq("supplier_unknown")
    with_env("STOCK_SUPPLIER_MAX_AGE_HOURS" => "100") { expect(refusal(old)).to be_nil }

    never = draft("d-5")
    never.supplier_product.update_columns(last_scraped_at: nil)
    expect(refusal(never)).to eq("supplier_unknown")

    # The shop's number is asked first: both unknown is stock_unknown.
    both = draft("d-6", available: nil)
    both.supplier_product.update_columns(last_error: "timeout")
    expect(refusal(both)).to eq("stock_unknown")

    closed = draft("d-2", available: 0, availability: "out_of_stock")
    expect(refusal(closed)).to eq("nothing_on_offer")
  end

  it "looks at a draft again after a day, or once a person, a decision or a preparation came after its dry run" do
    day_old = draft("f-1")
    dry_run(day_old, at: now - 25.hours, problems: [ note("translation_missing") ])
    expect(refusal(day_old)).to be_nil

    prepared = draft
    dry_run(prepared, at: now - 2.hours, problems: [ note("translation_missing") ])
    expect(refusal(prepared)).to eq("looked_at")
    step = prepared.steps.create!(name: "pricing", status: "succeeded", finished_at: now - 1.hour)
    expect(refusal(prepared)).to be_nil
    step.destroy!
    Imports::Decisions.new(prepared, by: "owner@example.com").pause
    prepared.update_columns(hold: nil, state: "ready", eligibility: "eligible")
    expect(refusal(prepared)).to be_nil
    prepared.decisions.delete_all
    read_as(prepared, "DRAFT", by: "owner@example.com", dry_run: true, push_status: "planned", action: "activate", at: now - 1.hour)
    expect(refusal(prepared)).to be_nil

    # A dry run that did not get to read the product is no look.
    other = draft("e-1")
    dry_run(other, at: now - 2.hours, status: "blocked", problems: [ blocker("product_busy") ])
    expect(refusal(other)).to be_nil
  end

  describe "the write" do
    it "rests only on the run's own activation dry run of this run, ten minutes old at most, that sends the status alone" do
      prepared = draft
      since = now - 30.minutes
      # Asked of the write alone: a person's dry run would also make a person at it.
      allow(check).to receive(:refusal).and_return(nil)

      expect(check.write_refusal(prepared, dry_run(prepared, by: "owner@example.com"), since: since).code).to eq("not_own_dry_run")
      expect(check.write_refusal(prepared, dry_run(prepared, at: now - 11.minutes), since: since).code).to eq("not_own_dry_run")
      expect(check.write_refusal(prepared, dry_run(prepared, at: now - 9.minutes), since: now - 5.minutes).code).to eq("not_own_dry_run")
      expect(check.write_refusal(prepared, dry_run(prepared, action: "create"), since: since).code).to eq("not_an_activation")
      expect(check.write_refusal(prepared, dry_run(create(:prepared_product).tap { |other| other.create_shop_product!(shopify_product_id: "gid://shopify/Product/1", origin: "created", linked_by: by) }), since: since).code).to eq("not_own_dry_run")
    end

    {
      "dry_run_blocked" => { status: "blocked", problems: [ { "code" => "draft_differs", "detail" => "…", "blocks" => true } ] },
      "already_active" => { steps: [] },
      "not_status_alone" => { steps: [ { "name" => "activate", "status" => "planned" }, { "name" => "images", "status" => "planned" } ] },
      "notes_wait" => { problems: [ { "code" => "channels_pending", "detail" => "…", "blocks" => false } ] }
    }.each do |code, attributes|
      it "refuses a dry run that is #{code}" do
        prepared = draft
        # Asked of the write alone: the dry run is the one it would rest on.
        allow(check).to receive(:refusal).and_return(nil)
        expect(check.write_refusal(prepared, dry_run(prepared, **attributes), since: now - 30.minutes).code).to eq(code)
      end
    end
  end

  it "holds back every note but the two the owner let through" do
    (described_class::NOTES_THAT_WAIT + %w[a_note_added_later]).each do |code|
      prepared = draft("n-#{code}")
      allow(check).to receive(:refusal).and_return(nil)
      expect(check.write_refusal(prepared, dry_run(prepared, problems: [ note("selling_plan_through_seal"), note(code) ]), since: now - 1.hour).code).to eq("notes_wait"), code
    end
  end

  # #104: the shop has another product beside the draft that may be the same statue.
  it "leaves a draft to a person beside which the shop has a product whose name agrees" do
    prepared = draft("beside")
    allow(check).to receive(:refusal).and_return(nil)

    refused = check.write_refusal(prepared, dry_run(prepared, problems: [ note("similar_beside_link") ]), since: now - 1.hour)
    expect(refused).to have_attributes(code: "notes_wait", detail: "Something should be looked at first: Another product looks like this one. Activate it yourself if it is fine.")
    expect(check.write_refusal(prepared, dry_run(prepared, problems: [ note("other_statue_in_shop") ]), since: now - 1.hour)).to be_nil
  end

  # A note a later change adds must be decided about: it is in one of the
  # two lists, or this fails.
  it "knows every note a dry run can carry" do
    sources = %w[product_plan push completion].map { |name| File.read(Rails.root.join("app/services/shopify/#{name}.rb")) }
    codes = sources.flat_map { |source| source.scan(/\bnote\(\s*"([a-z_]+)"/).flatten }.uniq
    # What Shopify::ReleasedLines notes of released lines, and what a push adds to it (#117).
    lines = File.read(Rails.root.join("app/services/shopify/released_lines.rb")) + sources[1]
    codes |= lines.scan(/"(version_lines_[a-z_]+)"/).flatten - [ Shopify::ReleasedLines::TRANSLATIONS_STEP ]

    expect(codes.size).to be > 20
    expect(codes - described_class::NOTES_THAT_PASS - described_class::NOTES_THAT_WAIT).to eq([])
    expect(described_class::NOTES_THAT_PASS & described_class::NOTES_THAT_WAIT).to eq([])
    expect(described_class::NOTES_THAT_PASS).to eq(%w[selling_plan_through_seal other_statue_in_shop])
  end

  it "counts what the run would activate, what waits for which reason and when the young drafts are due, and filters by it" do
    taken = draft("s-1", created: now - 60.hours)
    young = draft("s-2", created: now - 10.hours)
    paused = draft("s-3")
    paused.update_columns(hold: "paused")

    expect(check.summary).to eq(
      "would_activate" => 1, "waiting" => { "on_hold" => 1, "waiting_time" => 1 }, "first" => [ taken.id ], "due" => [ [ young.id, now + 38.hours ] ]
    )
    expect([ check.ids_with("would_activate"), check.ids_with("on_hold"), check.ids_with("waiting_time"), check.ids_with("attempted") ]).to eq([ [ taken.id ], [ paused.id ], [ young.id ], [] ])
    expect(check.qualifying).to eq([ taken.id ])
    expect(described_class.filters).to eq([ "would_activate", *described_class::CODES ])
    # Every reason has its words on the page and in the filter.
    expect(described_class::LABELS.keys).to match_array(described_class.filters)
  end

  # The drafts are loaded a slice at a time (#151).
  it "says the same of its drafts, in the same order, whatever slices they are loaded in" do
    drafts = [ 60, 70, 2, 55, 5 ].each_with_index.map { |hours, index| draft("d-#{index}", created: now - hours.hours) }
    drafts[3].update_columns(hold: "paused")
    whole = [ check.summary, check.qualifying, check.verdicts ]

    expect(check.summary).to eq(
      "would_activate" => 2, "waiting" => { "on_hold" => 1, "waiting_time" => 2 }, "first" => [ drafts[1].id, drafts[0].id ],
      "due" => [ [ drafts[4].id, now + 43.hours ], [ drafts[2].id, now + 46.hours ] ]
    )
    expect(check.qualifying).to eq([ drafts[1].id, drafts[0].id ])
    [ 1, 2, 3 ].each do |size|
      stub_const("Imports::Automation::Selection::SLICE", size)
      expect([ check.summary, check.qualifying, check.verdicts ]).to eq(whole)
    end
  end

  it "loads what the pipeline is asked with for all its drafts at once" do
    allow_any_instance_of(Imports::Pipeline).to receive(:due_step).and_call_original
    read = -> { statements { check.verdicts }.grep(/FROM "(?:import_steps|prepared_images|prepared_variants|product_variants|product_images)"/) }
    2.times { |index| draft("e-#{index}", created: now - 60.hours) }
    expect(check.verdicts.map { |_id, found, _at| found.code }).to eq([ "preparation_due" ] * 2)
    two = read.call
    3.times { |index| draft("f-#{index}", created: now - 60.hours) }

    expect(check.verdicts.size).to eq(5)
    expect(read.call.size).to eq(two.size)
  end

  it "reads the database alone: no request, no row written" do
    draft
    counts = -> { [ ShopPush.count, ScheduledActivation.count, ImportRun.count, ImportDecision.count, PreparedProduct.maximum(:updated_at) ] }
    before = counts.call

    check.summary
    check.refusal(PreparedProduct.last)

    expect(counts.call).to eq(before)
    expect(a_request(:any, //)).not_to have_been_made
  end
end
