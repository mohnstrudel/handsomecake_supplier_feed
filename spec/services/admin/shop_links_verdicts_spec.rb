require "rails_helper"

# What the latest dry run of each prepared product of a list says, as the
# filters of the list of prepared products read it (Admin::ShopLinks).
RSpec.describe Admin::ShopLinks, ".dry_run_verdicts" do
  let(:now) { Time.utc(2026, 12, 10, 12, 0) }

  around { |example| travel_to(now) { example.run } }

  def prepared = create(:prepared_product, supplier_product: create(:product, :published))

  def pushed(record, status:, action: "create", dry_run: true, steps: [], at: now - 1.hour, problems: [])
    record.shop_pushes.create!(dry_run: dry_run, status: status, action: action, started_by: "owner@example.com", steps: steps, problems: problems, finished_at: at)
    record
  end

  let(:sending) { [ { "name" => "create_product", "status" => "planned" } ] }

  it "is the filter each product's latest dry run of a push falls under, and nothing for the others" do
    create_it = pushed(prepared, status: "planned", steps: sending)
    complete_it = pushed(prepared, status: "planned", action: "complete", steps: sending)
    nothing = pushed(prepared, status: "planned", action: "complete", steps: [ { "name" => "images", "status" => "ok" } ])
    blocked = pushed(prepared, status: "blocked", problems: [ { "code" => "franchise_not_in_shop", "blocks" => true } ])
    refused_early = pushed(prepared, status: "blocked", action: nil)
    written = pushed(pushed(prepared, status: "planned", steps: sending, at: now - 2.hours), status: "done", dry_run: false, steps: [ { "name" => "create_product", "status" => "ok" } ])
    activation = pushed(prepared, status: "planned", action: "activate", steps: [ { "name" => "activate", "status" => "planned" } ])
    untouched = prepared
    # A newer dry run decides, not the older one.
    changed = pushed(pushed(prepared, status: "planned", steps: sending, at: now - 2.hours), status: "blocked")
    ids = [ create_it, complete_it, nothing, blocked, refused_early, written, activation, untouched, changed ].map(&:id)

    verdicts = nil
    expect(count_queries { verdicts = described_class.dry_run_verdicts(ids) }).to eq(described_class::DRY_RUNS.size)

    expect(verdicts).to eq(
      create_it.id => "would_create", complete_it.id => "would_complete", nothing.id => "nothing_to_send",
      blocked.id => "dry_run_blocked", refused_early.id => "dry_run_blocked", changed.id => "dry_run_blocked"
    )
    # The same as the filters count them.
    scope = PreparedProduct.where(id: ids)
    expect(verdicts.values.tally).to eq(described_class.dry_run_counts(scope).reject { |_filter, count| count.zero? })
  end

  it "says nothing about a product outside the list, and needs no query for an empty one" do
    pushed(prepared, status: "planned", steps: sending)
    listed = pushed(prepared, status: "blocked")

    expect(described_class.dry_run_verdicts([ listed.id ])).to eq(listed.id => "dry_run_blocked")
    expect(count_queries { expect(described_class.dry_run_verdicts([])).to eq({}) }).to eq(0)
  end
end
