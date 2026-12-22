require "rails_helper"

# The one list of the tab "History" (#77, PR 4b; owner, decision AJ): three
# kinds of entries by time, newest first. The helper orders what it is given
# and reads nothing else.
RSpec.describe Admin::HistoryHelper, type: :helper do
  let(:noon) { Time.utc(2026, 12, 1, 12, 0, 0) }

  # Stand-ins with what the helper reads of a row: its id and its time.
  def change(id, at) = Struct.new(:id, :detected_at).new(id, at)
  def decision(id, at) = Struct.new(:id, :created_at).new(id, at)
  def step(id, at, name = "step_#{id}") = Struct.new(:id, :finished_at, :name).new(id, at, name)

  def entries(changes: [], decisions: [], steps: []) = helper.history_entries(changes, decisions, steps)
  def shape(list) = list.map { |entry| [ entry.kind, entry.at, entry.rows.map(&:id) ] }

  it "orders a change, a decision and a step by their times, newest first, whatever their kind and the order they came in" do
    list = entries(changes: [ change(1, noon) ], decisions: [ decision(1, noon + 2.hours) ], steps: [ step(1, noon + 1.hour) ])
    expect(shape(list)).to eq([ [ :decision, noon + 2.hours, [ 1 ] ], [ :preparation, noon + 1.hour, [ 1 ] ], [ :supplier, noon, [ 1 ] ] ])

    list = entries(changes: [ change(1, noon + 2.hours), change(2, noon - 1.hour) ], decisions: [ decision(1, noon) ], steps: [ step(1, noon + 1.hour) ])
    expect(shape(list)).to eq(
      [ [ :supplier, noon + 2.hours, [ 1 ] ], [ :preparation, noon + 1.hour, [ 1 ] ], [ :decision, noon, [ 1 ] ], [ :supplier, noon - 1.hour, [ 2 ] ] ]
    )
    expect(list.first.row.id).to eq(1)
  end

  it "puts the later cause first at the same time: a decision, the preparation, the supplier's change; and the later row of one kind" do
    list = entries(changes: [ change(1, noon), change(2, noon) ], decisions: [ decision(1, noon), decision(2, noon) ], steps: [ step(1, noon) ])

    expect(shape(list)).to eq(
      [ [ :decision, noon, [ 2 ] ], [ :decision, noon, [ 1 ] ], [ :preparation, noon, [ 1 ] ], [ :supplier, noon, [ 2 ] ], [ :supplier, noon, [ 1 ] ] ]
    )
  end

  it "makes one entry of steps that finished one after another, at the time of the latest, in the order they finished" do
    steps = [ step(1, noon), step(2, noon + 2.seconds), step(3, noon + 1.second) ]

    list = entries(steps: steps)
    expect(shape(list)).to eq([ [ :preparation, noon + 2.seconds, [ 1, 3, 2 ] ] ])
    expect(list.sole.steps.map(&:name)).to eq(%w[step_1 step_3 step_2])
  end

  it "makes two entries of steps with a decision or a change between them, and never joins two changes or two decisions" do
    steps = [ step(1, noon), step(2, noon + 1.second), step(3, noon + 10.seconds) ]

    expect(shape(entries(steps: steps, decisions: [ decision(1, noon + 5.seconds) ]))).to eq(
      [ [ :preparation, noon + 10.seconds, [ 3 ] ], [ :decision, noon + 5.seconds, [ 1 ] ], [ :preparation, noon + 1.second, [ 1, 2 ] ] ]
    )
    expect(shape(entries(steps: steps, changes: [ change(1, noon + 5.seconds) ])).map(&:first)).to eq(%i[preparation supplier preparation])
    expect(shape(entries(changes: [ change(1, noon), change(2, noon + 1.second) ], decisions: [ decision(1, noon + 2.seconds), decision(2, noon + 3.seconds) ])).map(&:first))
      .to eq(%i[decision decision supplier supplier])
  end

  it "takes a step that never finished for no entry" do
    list = entries(steps: [ step(1, nil), step(2, noon), step(3, nil) ])

    expect(shape(list)).to eq([ [ :preparation, noon, [ 2 ] ] ])
    expect(entries(steps: [ step(1, nil) ])).to eq([])
  end

  it "gives nothing for nothing" do
    expect(entries).to eq([])
  end

  it "writes a decision's details as one line, a list with commas, and cuts a long one" do
    details = Struct.new(:details)

    expect(helper.decision_details_text(details.new({ "decision" => "excluded", "codes" => %w[a b] }))).to eq("decision: excluded · codes: a, b")
    expect(helper.decision_details_text(details.new({ "note" => "x" * 400 })).size).to eq(300)
    expect(helper.decision_details_text(details.new({}))).to eq("")
  end

  # #107: what StoreMate's export proposed stands beside each variant in the log, and must not push a number out.
  it "writes every variant's stated units of a take-over first and in full, and the proposals behind them" do
    variants = (1..8).map { |n| { "shop_variant" => "gid://shopify/ProductVariant/4900000000000#{n}", "shop_had" => 5, "own_units" => n, "export" => { "upload" => 3, "free" => 4, "unlinked_sales" => 1, "proposed" => 3 } } }
    variants[7] = variants[7].except("export")
    variants[6]["export"].merge!("unlinked_sales" => nil, "proposed" => nil)

    text = helper.decision_details_text(Struct.new(:details).new({ "location" => "gid://shopify/Location/11", "variants" => variants }))

    stated, proposed, location = text.split(" · ")
    expect(stated).to eq("the owner's own units: #{(1..8).map { |n| "4900000000000#{n}: #{n} (the shop had 5)" }.join(', ')}")
    expect(proposed).to start_with("proposed by StoreMate's export: 49000000000001: 3 (4 free, 1 sold and not linked), ").and end_with("49000000000007: nothing (4 free, not known how many sold and not linked)")
    expect(location).to eq("location: gid://shopify/Location/11")
  end
end
