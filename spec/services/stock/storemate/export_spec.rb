require "rails_helper"

# StoreMate's purchases export as rows (#107): what is kept, what is left
# out and what is refused, and that no message holds a cell.
RSpec.describe Stock::Storemate::Export do
  def read(text) = described_class.new(Stock::Storemate::Table.new(text, columns: described_class::COLUMNS))
  def rows(*list, **options) = read(storemate_csv(list, **options)).rows
  def reason_of(row) = read(storemate_csv([ row, storemate_row(999) ])).unreadable.sole
  def refusal(text)
    read(text)
    nil
  rescue Stock::Storemate::Refused => e
    [ e.code, e.message ]
  end

  let(:row) { storemate_row(1, units: storemate_units(free: 2, linked: 1)) }

  it "keeps what is needed of a row" do
    kept = rows(storemate_row(71, units: storemate_units(free: 2, linked: 1), amount: 4, product_full_title: " Made-up   Statue ", variant_sku: "made-up-regular",
                                  shopify_product_id: "8001", shopify_variant_id: "49000000000001")).sole

    expect(kept).to eq(
      line: 2, storemate_purchase_id: 71, storemate_product_id: 40, storemate_variant_id: 60, shopify_product_id: "gid://shopify/Product/8001",
      shopify_variant_id: "gid://shopify/ProductVariant/49000000000001", sku: "made-up-regular", title: "Made-up Statue", variant_title: "Regular", deactivated: false,
      purchased_on: Date.new(2026, 10, 15), order_reference: "MADE-UP-71", amount: 4, units_count: 3,
      units: [ { "warehouse" => "Shelf N", "linked" => false, "closed" => false, "count" => 2 }, { "warehouse" => "Shelf N", "linked" => true, "closed" => false, "count" => 1 } ]
    )
  end

  it "takes a purchase without a variant, without the shop's numbers and without a unit" do
    kept = rows(storemate_row(71, amount: 4, variant_id: nil, variant: nil, order_reference: nil)).sole

    expect(kept).to include(storemate_variant_id: nil, shopify_product_id: nil, shopify_variant_id: nil, sku: nil, order_reference: nil, amount: 4, units_count: 0, units: [])
  end

  it "knows a deactivated variant" do
    expect(rows(storemate_row(71, variant_deactivated_at: "2026-05-01 10:00:00 UTC")).sole[:deactivated]).to be(true)
  end

  it "reads a semicolon file, a byte order mark, other line ends, and columns in another order and case" do
    plain = rows(row)

    expect(rows(row, col_sep: ";")).to eq(plain)
    expect(read("\uFEFF".b + storemate_csv([ row ]).b).rows).to eq(plain)
    expect(read(storemate_csv([ row ]).gsub("\n", "\r\n")).rows).to eq(plain)
    expect(rows(row.merge("something_new" => "x"), columns: [ "something_new", *StoremateHelpers::STOREMATE_COLUMNS.reverse ])).to eq(plain)
    expect(read(storemate_csv([ row ]).sub("purchase_id", " Purchase_ID ")).rows).to eq(plain)
    # Every cell quoted: read with a comma it would be malformed.
    quoted = CSV.generate(col_sep: ";", force_quotes: true) { |csv| [ StoremateHelpers::STOREMATE_COLUMNS, row.values_at(*StoremateHelpers::STOREMATE_COLUMNS) ].each { |cells| csv << cells } }
    expect(read(quoted).rows).to eq(plain)
  end

  it "names a row's line as a spreadsheet numbers it: a line break inside a cell does not count, a blank line does" do
    text = storemate_csv([ storemate_row(1, "sales" => "one\ntwo"), storemate_row(2) ]).sub(/\n2,/, "\n\n2,")

    expect(read(text).rows.map { |kept| kept[:line] }).to eq([ 2, 4 ])
    expect(read(text)).to have_attributes(unreadable: [])
    expect(read("#{text}\n\n")).to have_attributes(unreadable: [], rows: have_attributes(size: 2))
  end

  {
    "purchase" => [ { purchase_id: nil }, { purchase_id: "12a" }, { purchase_id: "1.0" } ],
    "date" => [ { purchase_date: nil }, { purchase_date: "15.10.2026" }, { purchase_date: "2026-02-30" } ],
    "amount" => [ { amount: nil }, { amount: "-1" }, { amount: "1.5" } ],
    "number" => [ { product_id: nil }, { variant_id: "x" }, { shopify_variant_id: "4.9E+13" }, { shopify_variant_id: "1.05E+13" }, { shopify_product_id: "9" * 19 } ],
    "units" => [ { units: "two of them" } ],
    "counts" => [ { units_count: 4 }, { units_count: nil }, { units_linked_to_sales: 0 }, { units_linked_to_sales: "one" }, { units: "" } ]
  }.each do |reason, changes|
    it "leaves a row out as #{reason}, and says its line" do
      changes.each { |change| expect(reason_of(row.merge(change.stringify_keys))).to eq({ "line" => 2, "reason" => reason }), change.inspect }
      expect(described_class::REASONS).to have_key(reason)
    end
  end

  it "leaves a row out by the class of an error it did not expect, and goes on" do
    allow(Stock::Storemate::Units).to receive(:read).and_wrap_original do |original, text|
      raise ArgumentError, "a message with #{text}" if text.present?

      original.call(text)
    end

    export = read(storemate_csv([ row, storemate_row(2) ]))
    expect(export.unreadable).to eq([ { "line" => 2, "reason" => "error", "error" => "ArgumentError" } ])
    expect(export.rows.size).to eq(1)
  end

  it "refuses a file as a whole, in a sentence of its own" do
    csv = storemate_csv([ row ])

    expect(refusal("")).to eq([ "columns", "These columns are missing: #{described_class::COLUMNS.join(', ')}. The export may have changed." ])
    expect(refusal(csv.sub("units_count", "count").sub("purchase_date", "day"))).to eq([ "columns", "These columns are missing: purchase_date, units_count. The export may have changed." ])
    expect(refusal(storemate_csv([]))).to eq([ "empty", "The file names no purchase." ])
    expect(refusal(storemate_csv([ storemate_row(7), storemate_row(8), storemate_row(7, amount: "x") ]))).to eq([ "twice", "The file names a purchase twice (lines 2 and 4)." ])
    expect(refusal(csv.encode("UTF-16LE"))&.first).to eq("encoding")
    expect(refusal(csv.sub("Made-up Statue", "Stätue").encode("ISO-8859-1"))).to eq(
      [ "encoding", "The file is not UTF-8 text. Export it again from StoreMate; a spreadsheet program may have saved it in another encoding." ]
    )
    expect(refusal("#{csv}3,\"unfinished")).to eq([ "malformed", "The file is not a readable CSV: line 3." ])
  end

  it "refuses a file that is too large before it reads it, and one with too many purchases" do
    large = instance_double(ActionDispatch::Http::UploadedFile, size: 20.megabytes + 1)
    expect { described_class.open(large) }.to raise_error(Stock::Storemate::Refused, "The file is larger than 20 MB.")

    stub_const("#{described_class}::MAX_PURCHASES", 2)
    expect(refusal(storemate_csv([ storemate_row(1), storemate_row(2) ]))).to be_nil
    expect(refusal(storemate_csv([ storemate_row(1), storemate_row(2), storemate_row(3) ]))).to eq([ "too_many", "The file has more than 2 purchases." ])
  end

  it "refuses a file that has a column it reads twice, and takes one with another column twice" do
    twice = storemate_csv([ row ], columns: StoremateHelpers::STOREMATE_COLUMNS + [ "units" ])
    expect(refusal(twice)).to eq([ "columns", "These columns stand more than once: units. The export may have changed." ])
    expect(refusal(twice.sub(/units$/, " UNITS "))&.first).to eq("columns")
    expect(rows(row, columns: StoremateHelpers::STOREMATE_COLUMNS + [ "sales" ]).size).to eq(1)
  end

  # The parser builds a row whole: 20 MB of commas would be 20 million cells.
  it "refuses a row that is too wide or too long and a file of too many lines before the parser builds one" do
    header = "#{described_class::COLUMNS.join(',')}\n"
    wide = "The file cannot be read: line %d has more than 200 columns."
    long = "The file cannot be read: line %d is longer than 1 MB."
    allow_any_instance_of(CSV).to receive(:shift).and_wrap_original do |original|
      cells = original.call
      raise "a row of #{cells.size} cells was built" if cells && cells.size > 200

      cells
    end

    {
      "," * 300 => format(wide, 1), ";" * 300 => format(wide, 1), "," * 2.megabytes => format(long, 1), "#{header}#{',' * 200}\n" => format(wide, 2), "#{header}\n#{',' * 2.megabytes}" => format(long, 3),
      "#{header}#{"\"a\nb\"," * 201}\n" => format(wide, 2), "#{header}\"#{"\n" * 2.megabytes}" => format(long, 2),
      "#{header}#{"\n" * 2.megabytes}" => "The file has more than 50,000 lines.", "\n" * 2.megabytes => "The file has more than 50,000 lines."
    }.each do |text, sentence|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      expect(refusal(text)&.last).to eq(sentence)
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 2
    end
  end

  it "counts no separator inside a cell, and takes 200 columns and 50,000 lines" do
    many = row.merge("product_full_title" => "a, b; \"c\", " * 15, "sales" => "x,y;\n" * 500)
    expect(rows(many).size).to eq(1)
    expect(rows(many, col_sep: ";").size).to eq(1)

    extra = Array.new(200 - StoremateHelpers::STOREMATE_COLUMNS.size) { |index| "more_#{index}" }
    expect(rows(row, columns: StoremateHelpers::STOREMATE_COLUMNS + extra).size).to eq(1)
    expect(refusal(storemate_csv([ row ], columns: StoremateHelpers::STOREMATE_COLUMNS + extra + [ "one_more" ]))&.first).to eq("too_wide")

    stub_const("Stock::Storemate::Table::MAX_ROWS", 3)
    expect(rows(storemate_row(1), storemate_row(2)).size).to eq(2)
    expect(refusal(storemate_csv([ storemate_row(1), storemate_row(2), storemate_row(3) ]))&.first).to eq("too_many")
  end

  # The parser and the conversions quote what they could not read.
  it "never lets an error's text hold a cell" do
    canary = "CANARY petra@example.test"
    everywhere = StoremateHelpers::STOREMATE_COLUMNS.index_with { canary }
    expect(read(storemate_csv([ everywhere, storemate_row(2) ])).unreadable.to_s).not_to include("CANARY")
    # The purchase reads, and one other cell at a time does not.
    StoremateHelpers::STOREMATE_COLUMNS.each do |column|
      expect(read(storemate_csv([ row.merge(column => canary), storemate_row(2) ])).unreadable.to_s).not_to include("CANARY"), column
    end

    broken = [ "#{storemate_csv([ row ])}\"#{canary}\" #{canary},\"#{canary}\n", "\"#{canary}\" #{canary}\n#{canary}", "#{canary},#{canary}\n",
               "#{storemate_csv([ row ])}\"#{canary * 10_000}\",\n", "#{storemate_csv([ row ])}#{canary}\xFF" ]
    broken.each do |text|
      read(text)
      raise "not refused"
    rescue Stock::Storemate::Refused => e
      expect(e.message).not_to include("CANARY")
      # A logger that writes the cause would write the parser's own message.
      expect(e.cause).to be_nil
    end

    # What a version of the parser that quotes a cell would do.
    good = Stock::Storemate::Table.new(storemate_csv([ row ]), columns: described_class::COLUMNS)
    allow_any_instance_of(CSV).to receive(:shift).and_raise(CSV::MalformedCSVError.new("Illegal quoting: #{canary}", 3))
    expect { described_class.new(good) }.to raise_error(Stock::Storemate::Refused, "The file is not a readable CSV: line 3.")
  end

  it "keeps nothing of a customer" do
    kept = rows(storemate_row(1, units: storemate_units(linked: 2, others: { StoremateHelpers::SENT => [ 0, 1 ] })))

    expect_no_canary(kept.to_s, "the rows")
  end
end
