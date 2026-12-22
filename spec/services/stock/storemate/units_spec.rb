require "rails_helper"

# The units of a purchase as StoreMate's export writes them (#107).
RSpec.describe Stock::Storemate::Units do
  def tally(warehouse, count, linked: false, closed: false) = { "warehouse" => warehouse, "linked" => linked, "closed" => closed, "count" => count }

  it "counts the units per warehouse, with and without a sale" do
    text = units_text([ {}, {}, { sale: "processing" }, { warehouse: "Shelf B", sale: "completed" }, { warehouse: "Shelf B" } ])

    expect(described_class.read(text)).to eq(
      [ tally("Shelf N", 2), tally("Shelf N", 1, linked: true), tally("Shelf B", 1, linked: true), tally("Shelf B", 1) ]
    )
  end

  it "reads a unit with and without its shipping, its expenses and its sale" do
    [ {}, { shipped: true }, { expenses: true }, { shipped: true, expenses: true } ].each do |shape|
      expect(described_class.read(units_text([ shape ]))).to eq([ tally("Shelf N", 1) ])
      expect(described_class.read(units_text([ shape.merge(sale: "pre-ordered") ]))).to eq([ tally("Shelf N", 1, linked: true) ])
    end
    expect(described_class.read("#7 | warehouse: Shelf N | arrived: 2026-11-01")).to eq([ tally("Shelf N", 1) ])
    expect(described_class.read("#7 | warehouse: Shelf N | arrived: 2026-11-01 | sale: X | sale status: processing | sale price: ")).to eq([ tally("Shelf N", 1, linked: true) ])
  end

  it "takes a warehouse's name as it is written, spaces squeezed" do
    [ "Goods in & out", "Hall 2: left/right", "A | B", "Sent; archived" ].each do |name|
      expect(described_class.read(units_text([ { warehouse: name } ]))).to eq([ tally(name, 1) ])
    end
    expect(described_class.read(units_text([ { warehouse: "Shelf   N " } ]))).to eq([ tally("Shelf N", 1) ])
    expect(described_class.read(units_text([ { warehouse: "x" * 100 } ]))).to eq([ tally("x" * 100, 1) ])
  end

  it "marks the sales StoreMate closed" do
    described_class::CLOSED.each { |status| expect(described_class.read(units_text([ { sale: status } ]))).to eq([ tally("Shelf N", 1, linked: true, closed: true) ]) }
    expect(described_class.read(units_text([ { sale: "completed" }, { sale: "refunded" } ]))).to eq([ tally("Shelf N", 1, linked: true), tally("Shelf N", 1, linked: true, closed: true) ])
  end

  it "has no unit where the text is empty, and says nil where one unit does not read" do
    expect(described_class.read("")).to eq([])
    expect(described_class.read(nil)).to eq([])
    good = units_text([ {} ])
    [ "two units", "#{good}; #8 | warehouse: Shelf N | arrived: soon", "#7 | warehouse: Shelf N", "#7 | warehouse: Shelf N | arrived: soon", "#x | warehouse: Shelf N | arrived: 2026-11-01",
      units_text([ { warehouse: "x" * 101 } ]), "#7 | warehouse:   | arrived: 2026-11-01" ].each do |text|
      expect(described_class.read(text)).to be_nil, text.truncate(80)
    end
  end

  it "does not read a unit that names a sale in a form it does not know: it would look free" do
    unit = "#7 | warehouse: Shelf N | arrived: 2026-11-01"
    [ " | sale: X", " | sale: X | sale status: On hold | sale price: 5", " | sale: X | sale price: 5", " | sale: X | sale status: processing", " | Sale: X | Sale status: processing | Sale price: 5",
      " | shipped: 2026-11-20 | sale status: processing", " | expenses: 3.00 |sale X", " | expenses: 3.00; sale: X", " | sales: X, Y", " | sale: X | sale status: processing | sale price: 5 | note: z" ].each do |rest|
      expect(described_class.read("#{unit}#{rest}")).to be_nil, rest
      expect(described_class.read("#{unit}; #{unit}#{rest}")).to be_nil, rest
    end
    # A word that only holds the letters names none, and neither does a warehouse.
    expect(described_class.read("#{unit} | carrier: Wholesale | tracking: SALE1")).to eq([ tally("Shelf N", 1) ])
    expect(described_class.read(units_text([ { warehouse: "Sale | sale shelf" } ]))).to eq([ tally("Sale | sale shelf", 1) ])
  end

  it "keeps nothing of a sale or a parcel" do
    expect_no_canary(described_class.read(units_text([ { sale: "processing", shipped: true } ])).to_s, "a tally")
  end

  it "reads a long text in no time, also one that does not end as a unit does" do
    long = "#7 | warehouse: Shelf N | arrived: 2026-11-01#{' | sale: x | sale status: y' * 4_000}"
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    described_class.read(long)
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 2
  end
end
