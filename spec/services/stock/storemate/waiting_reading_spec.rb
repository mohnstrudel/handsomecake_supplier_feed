require "rails_helper"

# A reading of StoreMate's API far from the one before it waits for a person
# (#21): what far is, what the person's two answers do, and what comes after.
RSpec.describe Stock::Storemate::Reading do
  let(:now) { Time.utc(2026, 12, 30, 10, 20) }
  let(:readings) { described_class.new }

  around { |example| travel_to(now) { example.run } }

  before { decide_warehouses }

  # free units without a sale and sold ones, all of one variant; or as many variants as asked for.
  def answer(free:, sold: 0, sales: [], **meta)
    units = Array.new(free) { |index| api_unit(100 + index) } + Array.new(sold) { |index| api_unit(500 + index, sale_linked: true, sale_status: "completed") }
    api_answer(units: units, sales: sales, **meta)
  end

  def read(...) = travel(1.hour).then { read_storemate(answer(...)) }
  def states = StoremateUpload.order(:id).pluck(:state)
  def kept = StoremateUpload.reading
  def waiting = StoremateUpload.waiting

  it "is taken by itself up to 20 % away, more or fewer, and waits beyond" do
    { 12 => "stored", 8 => "stored", 13 => "waiting", 7 => "waiting" }.each do |free, status|
      StorematePurchase.delete_all
      StoremateUpload.delete_all
      read(free: 10)
      expect(read(free: free)).to have_attributes(status: status, trouble?: false), "#{free} units"
      expect(kept.summary["units"]).to eq(status == "stored" ? free : 10)
    end
  end

  it "waits where the units stay and the free ones move: sold, sold and not linked, or in a warehouse nobody decided about" do
    read(free: 5, sold: 5)
    expect(read(free: 3, sold: 7).status).to eq("waiting")
    expect(read(free: 5, sold: 5, sales: [ api_sale(quantity: 2) ]).status).to eq("waiting")
    travel 1.hour
    moved = Array.new(5) { |index| api_unit(100 + index, warehouse_id: 8, warehouse_name: "Shelf Z") } + Array.new(5) { |index| api_unit(500 + index, sale_linked: true, sale_status: "completed") }
    expect(read_storemate(api_answer(units: moved)).status).to eq("waiting")
    expect(kept.summary["without_sale"]).to eq(5)
  end

  it "waits where the free units stay and all units move" do
    read(free: 5, sold: 5)
    expect(read(free: 5, sold: 7).status).to eq("stored")
    expect(read(free: 5, sold: 10).status).to eq("waiting")
    expect(read(free: 5, sold: 4).status).to eq("waiting")
  end

  it "takes what is sold of one variant from that variant alone" do
    units = Array.new(5) { |index| api_unit(100 + index) } + [ api_unit(200, purchase_id: 2, variant_id: 61) ]
    read_storemate(api_answer(units: units))
    travel 1.hour
    # Nine sold of a variant with one unit: one free unit fewer, of six.
    expect(read_storemate(api_answer(units: units, sales: [ api_sale(variant_id: 61, quantity: 9) ])).status).to eq("stored")
    expect(Stock::Storemate::Figures.new(kept)).to have_attributes(units: 6, free: 6, left: 5)
  end

  it "takes the first reading, whatever it has" do
    expect(read(free: 0).status).to eq("stored")
    expect(read(free: 1).status).to eq("waiting")
  end

  it "keeps the reading before it in force, with its purchases, and its own beside them" do
    read(free: 10)
    before = kept
    result = read(free: 5)

    expect(result).to have_attributes(reading: waiting, message: include("wait for a person"))
    expect([ kept, kept.purchases.count, waiting.purchases.count, waiting.confirmed_at ]).to eq([ before, 1, 1, nil ])
    with_environment("STOREMATE_SOURCE" => "api") { expect(StoremateUpload.in_force).to eq(before) }
  end

  it "moves its times while StoreMate says the same, and not those of the one in force" do
    read(free: 10)
    read(free: 5)
    first = waiting
    expect(read(free: 5)).to have_attributes(status: "waiting", reading: first)

    expect(waiting).to have_attributes(id: first.id, last_read_at: now + 3.hours, generated_at: now + 3.hours)
    expect(kept.last_read_at).to eq(now + 1.hour)
  end

  it "gives way to the next good answer: another that waits, one near the one in force, or that one again" do
    read(free: 10)
    read(free: 5)
    read(free: 4)
    expect(states).to eq(%w[kept passed waiting])
    expect(waiting.summary["units"]).to eq(4)

    expect(read(free: 9).status).to eq("stored")
    expect(states).to eq(%w[passed passed passed kept])

    read(free: 4)
    expect(read(free: 9).status).to eq("unchanged")
    expect(states.last(2)).to eq(%w[kept passed])
    expect(StorematePurchase.distinct.pluck(:storemate_upload_id)).to eq([ kept.id ])
  end

  it "stays while StoreMate gives a bad answer" do
    read(free: 10)
    read(free: 5)
    travel 1.hour
    read_storemate({ status: 500, body: "" })

    expect(states).to eq(%w[kept waiting refused])
  end

  it "refuses an answer older than the one that waits" do
    read(free: 10)
    read(free: 5)
    expect(read_storemate(answer(free: 10, generated_at: 1.minute.ago.utc.iso8601))).to have_attributes(status: "refused", message: "StoreMate's answer is older than the last reading.")
  end

  describe "a person's answer" do
    before do
      read(free: 10)
      read(free: 5)
    end

    it "takes it into force, says who, and passes the one before" do
      asked = waiting
      expect(readings.use(asked.id, by: "anna@example.com")).to eq(asked)

      expect(states).to eq(%w[passed kept])
      expect(kept).to have_attributes(id: asked.id, confirmed_by: "anna@example.com", confirmed_at: Time.current)
      expect(StorematePurchase.distinct.pluck(:storemate_upload_id)).to eq([ asked.id ])
    end

    it "leaves it: its purchases go, its counts stay, and the one before stays in force" do
      before, asked = kept, waiting
      readings.leave(asked.id, by: "anna@example.com")

      expect(states).to eq(%w[kept left])
      expect(asked.reload).to have_attributes(confirmed_by: "anna@example.com", summary: include("units" => 5), unlinked_sales: {})
      expect([ kept, asked.purchases.count ]).to eq([ before, 0 ])
    end

    it "is not asked for again while StoreMate says the same, and is once it says something else" do
      left = waiting
      readings.leave(left.id, by: "anna@example.com")

      expect(read(free: 5)).to have_attributes(status: "left", reading: left, trouble?: false)
      expect(left.reload.last_read_at).to eq(Time.current)
      expect(states).to eq(%w[kept left])
      expect(read(free: 4).status).to eq("waiting")
      expect(read(free: 5).status).to eq("left")
      expect(states).to eq(%w[kept left passed])
    end

    it "is asked for again once the one in force is too old, or is another" do
      readings.leave(waiting.id, by: "anna@example.com")
      22.times { read(free: 5) }
      expect(waiting).to be_nil
      2.times { read(free: 5) }
      expect(waiting).to be_present

      readings.leave(waiting.id, by: "anna@example.com")
      kept.update_columns(sales_known_until: Time.current)
      expect(read(free: 9).status).to eq("stored")
      expect(read(free: 5).status).to eq("waiting")
    end

    it "changes nothing for another reading than the one that waits, or while StoreMate is read" do
      before = StoremateUpload.order(:id).map(&:attributes)
      expect([ readings.use(kept.id, by: "a"), readings.leave(kept.id, by: "a"), readings.use(waiting.id + 1, by: "a") ]).to eq([ nil, nil, nil ])
      allow(Stock::Storemate::ReadingLock).to receive(:hold).and_yield(false)
      expect([ readings.use(waiting.id, by: "a"), readings.leave(waiting.id, by: "a") ]).to eq([ nil, nil ])

      expect(StoremateUpload.order(:id).map(&:attributes)).to eq(before)
    end
  end

  it "has at most one that waits, and no answer without a name" do
    read(free: 10)
    read(free: 5)
    copy = waiting.attributes.except("id")

    expect { StoremateUpload.transaction(requires_new: true) { StoremateUpload.create!(copy) } }.to raise_error(ActiveRecord::RecordNotUnique)
    expect { StoremateUpload.transaction(requires_new: true) { StoremateUpload.create!(copy.merge("state" => "left")) } }.to raise_error(ActiveRecord::StatementInvalid, /left_says_who/)
    expect { kept.leave!(by: "a") }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect { kept.keep!(by: "a") }.to raise_error(ActiveRecord::ReadOnlyRecord)
  end
end
