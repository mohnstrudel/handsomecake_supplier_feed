require "rails_helper"

# The text of a stock file (#51): the columns, every cell as the shop has
# it, and the cells that cannot be written.
RSpec.describe InventoryFiles::Csv do
  def row(title: "Made-up Saga - Orrin | by Nimbus Studio", options: [ { "name" => "Title", "value" => "Default Title" } ], sku: "ORRIN", current: 3, new: 1)
    InventoryFiles::Plan::Row.new(
      shopify_product_id: "gid://shopify/Product/1", shopify_variant_id: "gid://shopify/ProductVariant/1", handle: "made-up-orrin", product_title: title, options: options, sku: sku,
      free_units: 0, available: 2, committed: 1, unavailable: 0, on_hand_current: current, on_hand_new: new
    )
  end

  # Our own spelling, as an export with every column has it.
  def generate(rows, location: "Main Warehouse", columns: described_class::HEADERS.index_with(&:itself)) = described_class.generate(rows, location: location, columns: columns)
  def option(name, value) = { "name" => name, "value" => value }
  def writable?(**changes)
    described_class.writable?(**{ handle: "made-up-orrin", title: "Made-up", sku: nil, options: [ option("Title", "Default Title") ], location: "Main Warehouse" }.merge(changes))
  end

  it "writes Shopify's columns and a line per variant, without a byte order mark" do
    text = generate([ row ])

    expect(text).to eq(<<~CSV)
      Handle,Title,Option1 Name,Option1 Value,Option2 Name,Option2 Value,Option3 Name,Option3 Value,SKU,Location,Incoming (not editable),Unavailable (not editable),Committed (not editable),Available (not editable),On hand (current),On hand (new)
      made-up-orrin,Made-up Saga - Orrin | by Nimbus Studio,Title,Default Title,,,,,ORRIN,Main Warehouse,,0,1,2,3,1
    CSV
    expect(text.encoding).to eq(Encoding::UTF_8)
  end

  it "names the columns as the shop's own export does, and leaves out what that export lacks" do
    columns = InventoryFiles::Header.new(names: described_class::HEADERS.map { |name| name.sub(/Option(\d)/, 'Option \1') } - [ "Incoming (not editable)", "Available (not editable)" ]).columns
    lines = CSV.parse(generate([ row ], columns: columns))

    expect(lines.first).to eq([ "Handle", "Title", "Option 1 Name", "Option 1 Value", "Option 2 Name", "Option 2 Value", "Option 3 Name", "Option 3 Value", "SKU", "Location",
                                "Unavailable (not editable)", "Committed (not editable)", "On hand (current)", "On hand (new)" ])
    expect(lines.last).to eq([ "made-up-orrin", "Made-up Saga - Orrin | by Nimbus Studio", "Title", "Default Title", nil, nil, nil, nil, "ORRIN", "Main Warehouse", "0", "1", "3", "1" ])
  end

  it "leaves out the columns whose empty cell could clear what the shop has" do
    expect(described_class::HEADERS).not_to include("Bin name", "HS Code", "COO")
  end

  it "keeps quotes, commas, line breaks, umlauts and other scripts exactly as the shop has them" do
    title = "  Süße \"Grüße\", 1:6;\r\nレム – Größe é e\u0301 | by Nimbus Studio "
    read = CSV.parse(generate([ row(title: title, options: [ option("Größe", "1:6, \"groß\"") ]) ], location: "Lager, Süd"), headers: true).first

    expect(read["Title"]).to eq(title)
    expect(read.values_at("Option1 Name", "Option1 Value", "Location")).to eq([ "Größe", "1:6, \"groß\"", "Lager, Süd" ])
  end

  it "gives each option of a variant its two columns, in the shop's order" do
    options = [ option("Edition", "Deluxe"), option("Scale", "1:6"), option("Colour", "Red") ]
    two = CSV.parse(generate([ row(options: options.first(2)), row(options: options) ]), headers: true)

    expect(two.map { |line| line.fields.first(8).drop(2) }).to eq([ [ "Edition", "Deluxe", "Scale", "1:6", nil, nil ], [ "Edition", "Deluxe", "Scale", "1:6", "Colour", "Red" ] ])
  end

  it "takes no cell a spreadsheet program would run as a formula, wherever it stands" do
    bad = [ "=1+1", "+49", "-x", "@SUM(A1)", " =1", "\u200B=1", "\u00A0=1", "＝1", "＋1", "－1", "＠x", "\t=1", "Hero;=1+1", "Hero\n=1+1", "Hero; @x" ]

    bad.each do |cell|
      expect(writable?(title: cell)).to be(false), cell.inspect
      expect(writable?(sku: cell)).to be(false), cell.inspect
      expect(writable?(handle: cell)).to be(false), cell.inspect
      expect(writable?(location: cell)).to be(false), cell.inspect
      expect(writable?(options: [ option("Edition", cell) ])).to be(false), cell.inspect
      expect(writable?(options: [ option(cell, "Regular") ])).to be(false), cell.inspect
    end
    [ "Made-up Saga - Orrin = 1+1", "A-B", "1:6", "レム", "\"quoted\"", "Hero; Deluxe", "Hero\nDeluxe" ].each { |cell| expect(writable?(title: cell, sku: cell)).to be(true), cell.inspect }
  end

  it "takes a variant with one to three options" do
    expect((0..4).map { |count| writable?(options: Array.new(count) { |index| option("Option #{index}", "x") }) }).to eq([ false, true, true, true, false ])
  end
end
