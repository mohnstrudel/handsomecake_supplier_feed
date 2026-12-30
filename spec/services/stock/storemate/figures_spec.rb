require "rails_helper"

# The numbers added up in the database (#21) are those Holdings counts
# purchase by purchase, for an upload and for a reading.
RSpec.describe Stock::Storemate::Figures do
  around { |example| travel_to(Time.utc(2026, 12, 25, 10)) { example.run } }

  def expect_the_same(upload)
    figures, holdings = described_class.new(upload), Stock::Storemate::Holdings.new(upload)
    totals = holdings.totals
    expect(figures).to have_attributes(units: totals.units, free: totals.free, undecided: totals.undecided)
    figures
  end

  it "is what the purchases say" do
    sent = StoremateHelpers::SENT
    upload = use_export([
      storemate_row(1, units: storemate_units(free: 3, linked: 2, closed: 1, others: { sent => [ 2, 1 ], "New shelf" => [ 1, 1 ] })), storemate_row(2, units: storemate_units(free: 1)),
      storemate_row(3, variant_id: 61, units: storemate_units(free: 1)), storemate_row(4, variant_id: nil, units: storemate_units(free: 1)), storemate_row(5)
    ], sales: [ [ 40, 60, 2 ], [ 40, 61, 5 ], [ 40, nil, 7 ] ])

    figures = expect_the_same(upload)
    expect(figures).to have_attributes(units: 14, free: 6, undecided: 1, left: 3, variants_held_up: 1)
    expect(figures.warehouses.map { |one| [ one.name, one.units, one.without_sale, one.counts, one.number ] }).to eq([ [ "Shelf N", 9, 6, true, nil ], [ sent, 3, 2, false, nil ], [ "New shelf", 2, 1, nil, nil ] ])
    expect(figures.undecided_warehouses.map(&:name)).to eq([ "New shelf" ])
  end

  it "tells two warehouses of a reading with one name apart by their number" do
    decide_warehouses("Shelf N" => true)
    reading = read_storemate(api_answer(units: [ api_unit(1), api_unit(2, warehouse_id: 9), api_unit(3, sale_linked: true, sale_status: "completed") ])).reading
    StoremateWarehouse.decide_numbers!({ "3" => "true" }, by: "anna@example.com")

    expect(expect_the_same(reading)).to have_attributes(units: 3, free: 1, undecided: 1)
    expect(described_class.new(reading).warehouses.map { |one| [ one.number, one.units, one.counts ] }).to eq([ [ 3, 2, true ], [ 9, 1, nil ] ])
  end

  it "loads no purchase" do
    upload = use_export([ storemate_row(1, units: storemate_units(free: 1)) ])
    expect(StorematePurchase).not_to receive(:instantiate)
    described_class.new(upload).then { |figures| [ figures.units, figures.left, figures.warehouses ] }
  end
end
