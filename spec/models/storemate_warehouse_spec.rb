require "rails_helper"

# Decisions about StoreMate's warehouses (#107, #21): by the name for the
# uploads, by StoreMate's number for the readings of the API, and one taken
# over from the other once.
RSpec.describe StoremateWarehouse do
  let(:now) { Time.utc(2026, 12, 30, 10, 20) }

  around { |example| travel_to(now) { example.run } }

  def read(**warehouses)
    travel 1.hour
    read_storemate(api_answer(units: warehouses.map.with_index { |(number, name), index| api_unit(100 + index, warehouse_id: number.to_s.delete("w").to_i, warehouse_name: name) }))
  end

  def by_number = described_class.by_number.order(:warehouse_id).map { |one| [ one.warehouse_id, one.name, one.counts, one.taken_over ] }

  it "takes a decision by name over for the warehouse with exactly that name" do
    decide_warehouses("Shelf N" => true, "Sent" => false)
    read(w3: "Shelf N", w4: "Sent", w5: "shelf n", w6: "New shelf")

    expect(by_number).to eq([ [ 3, "Shelf N", true, true ], [ 4, "Sent", false, true ] ])
    expect(described_class.by_number.pluck(:decided_by).uniq).to eq([ "owner@example.com" ])
    expect(described_class.decisions).to eq("Shelf N" => true, "Sent" => false)
  end

  it "takes none over where two warehouses have the name, or one that had it is decided already" do
    decide_warehouses("Shelf N" => true)
    read(w3: "Shelf N", w4: "Shelf N")
    expect(by_number).to eq([])

    described_class.decide_numbers!({ "3" => "false" }, by: "anna@example.com")
    read(w4: "Shelf N")
    expect(by_number).to eq([ [ 3, "Shelf N", false, false ] ])
  end

  it "keeps the decision when the warehouse gets another name, and gives its old name to no other" do
    decide_warehouses("Shelf N" => true)
    read(w3: "Shelf N")
    read(w3: "Shelf North", w4: "Shelf N")

    expect(by_number).to eq([ [ 3, "Shelf N", true, false ] ])
    warehouses = Stock::Storemate::Figures.new(StoremateUpload.waiting || StoremateUpload.reading).warehouses.to_h { |one| [ one.number, [ one.counts, one.renamed?, one.before ] ] }
    expect(warehouses).to eq(3 => [ true, true, "Shelf N" ], 4 => [ nil, false, nil ])
    decide_warehouses("Shelf N" => false)
    expect(by_number.first.third).to be(true)
  end

  it "follows a later decision by name until a person decides for the warehouse itself" do
    use_export([ storemate_row(1, units: storemate_units(free: 1)) ])
    read(w3: "Shelf N")
    described_class.decide!({ "Shelf N" => "false" }, by: "anna@example.com")
    expect(by_number).to eq([ [ 3, "Shelf N", false, true ] ])

    described_class.decide_numbers!({ "3" => "true" }, by: "bert@example.com")
    described_class.decide!({ "Shelf N" => "true" }, by: "anna@example.com")
    described_class.decide!({ "Shelf N" => "false" }, by: "anna@example.com")
    expect(by_number).to eq([ [ 3, "Shelf N", true, false ] ])
    expect(described_class.by_number.sole.decided_by).to eq("bert@example.com")
  end

  it "takes one over also where it is made after the reading" do
    Stock::Storemate::Intake.new(by: "owner@example.com").call(purchases: storemate_file(storemate_csv([ storemate_row(1, units: storemate_units(free: 1)) ])))
    read(w3: "Shelf N")
    expect(by_number).to eq([])

    described_class.decide!({ "Shelf N" => "true" }, by: "anna@example.com")
    expect(by_number).to eq([ [ 3, "Shelf N", true, true ] ])
  end

  it "takes one over with an answer that says the same as before, also for a reading kept without that" do
    decide_warehouses("Shelf N" => false)
    answer = -> { api_answer(units: [ api_unit(100) ]) }
    kept = read_storemate(answer.call).reading
    described_class.by_number.delete_all

    travel 1.hour
    expect(read_storemate(answer.call).reading).to eq(kept)
    expect(by_number).to eq([ [ 3, "Shelf N", false, true ] ])
  end

  it "decides only about a number a reading names, with one of the two choices, and changes no decision by name" do
    decide_warehouses("Shelf N" => true)
    read(w3: "Shelf N", w4: "New shelf")

    decided = described_class.decide_numbers!({ "3" => "maybe", "4" => "", "9" => "true", "x" => "true" }, by: "anna@example.com")
    expect([ decided, by_number ]).to eq([ [], [ [ 3, "Shelf N", true, true ] ] ])
    decided = described_class.decide_numbers!({ "4" => "false" }, by: "anna@example.com")
    expect(decided.map(&:warehouse_id)).to eq([ 4 ])
    expect(described_class.decisions).to eq("Shelf N" => true)
    expect(described_class.known_names).to eq([ "Shelf N" ])
    # Saved as it is, a decision taken over is the person's own from then on.
    described_class.decide_numbers!({ "3" => "true" }, by: "anna@example.com")
    expect(by_number.first).to eq([ 3, "Shelf N", true, false ])
    expect(described_class.decide_numbers!({ "3" => "true" }, by: "bert@example.com")).to eq([])
  end
end
