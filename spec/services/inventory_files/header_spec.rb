require "rails_helper"

# The first line of the shop's own export as a person pastes it (#51): the
# spelling of each column the file needs, and what is no such line.
RSpec.describe InventoryFiles::Header do
  let(:ours) { InventoryFiles::Csv::HEADERS }
  let(:sample) { ours.map { |name| name.sub(/Option(\d)/, 'Option \1') } }

  def read(names, by: ",") = described_class.read(names.join(by))
  def refused(text)
    described_class.read(text)
    nil
  rescue InventoryFiles::Refused => e
    [ *e.codes, *e.missing ]
  end

  it "takes the spelling of the export, whatever the order of its columns, and names what the file leaves out" do
    header = read([ *sample.reverse, "HS Code", "COO", "Bin name", "Variant Packed Length" ])

    expect(header.columns.keys).to eq(ours)
    expect(header.columns.slice("Option1 Name", "Option3 Value", "On hand (new)")).to eq("Option1 Name" => "Option 1 Name", "Option3 Value" => "Option 3 Value", "On hand (new)" => "On hand (new)")
    expect(header.left_out).to eq([ "HS Code", "COO", "Bin name", "Variant Packed Length" ])
    expect(read(ours).columns).to eq(ours.index_with(&:itself))
  end

  it "takes a line copied from a spreadsheet program, with a byte order mark, quotes and a line break at its end" do
    expect(read(ours, by: "\t").names).to eq(ours)
    expect(read(ours, by: ";").names).to eq(ours)
    expect(described_class.read("\uFEFF#{ours.map { |name| "\"#{name}\"" }.join(',')}\r\n").names).to eq(ours)
  end

  it "needs every column but those for the reader, and names what is missing in our words" do
    expect(read(InventoryFiles::Csv::NEEDED).columns.keys).to eq(InventoryFiles::Csv::NEEDED)
    expect(ours - InventoryFiles::Csv::NEEDED).to eq([ "Incoming (not editable)", "Unavailable (not editable)", "Committed (not editable)", "Available (not editable)" ])
    InventoryFiles::Csv::NEEDED.each { |name| expect(refused((ours - [ name ]).join(","))).to eq([ :header_missing, name ]) }
    expect(refused("made-up-orrin,Made-up,Title,Default Title").first).to eq(:header_missing)
  end

  it "refuses what is more or less than one line of names" do
    expect(refused(nil)).to eq([ :header_empty ])
    expect(refused(" \n ")).to eq([ :header_empty ])
    [ "\n", "\r", "\r\n", "\u2028" ].each { |break_| expect(refused("#{ours.join(',')}#{break_}made-up,Made-up")).to eq([ :header_lines ]) }
    expect(refused("#{ours.join(',')},#{'x' * 2_000}")).to eq([ :header_long ])
    expect(refused("#{ours.join(',')},\"x")).to eq([ :header_data ])
  end

  it "refuses a header with data behind it: an empty cell, a number, a name twice, one too long or too many" do
    [ ",", ",3", ",-1.5", ",Handle", ",On Hand (New)", ",#{'x' * 81}", ",===", ",#{(1..50).map { |number| "x#{number}" }.join(',')}" ].each do |rest|
      expect(refused(ours.join(",") + rest)).to eq([ :header_data ]), rest[0, 20]
    end
  end

  it "takes no spelling a spreadsheet program would run as a formula" do
    expect(refused(ours.map { |name| name == "Handle" ? "=Handle" : name }.join(","))).to eq([ :header_missing, "Handle" ])
  end
end
