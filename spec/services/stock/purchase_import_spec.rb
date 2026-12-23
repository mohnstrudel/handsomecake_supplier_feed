require "rails_helper"

# Purchases from a file, until StoreMate is connected.
RSpec.describe Stock::PurchaseImport do
  let(:by) { "owner@example.com" }
  let!(:prepared) { stocked_product(skus: %w[messmer-regular messmer-deluxe], origin: "created", managed: true) }
  let(:regular) { prepared.shop_variants.find_by!(sku: "messmer-regular") }
  let(:deluxe) { prepared.shop_variants.find_by!(sku: "messmer-deluxe") }
  let(:today) { Date.current.iso8601 }

  def csv(*lines) = described_class.new(([ "shopify_variant_id,sku,amount,purchase_date,order_reference" ] + lines).join("\n"))
  def statuses(rows) = rows.map { |row| [ row.line, row.status ] }

  it "reads StoreMate's columns and finds the variant by the shop's number or gid" do
    rows = csv("#{regular.number},,3,#{today},SM-1", "#{deluxe.shopify_variant_id},,1,#{today} 10:00:00,SM-2").rows

    expect(rows.map { |row| [ row.shop_variant, row.quantity, row.purchased_on, row.reference, row.status ] }).to eq(
      [ [ regular, 3, Date.current, "SM-1", "new" ], [ deluxe, 1, Date.current, "SM-2", "new" ] ]
    )
  end

  it "finds the variant by its SKU only where exactly one has it" do
    # The shop's SKU of another product's variant, as a person changed it there.
    stocked_product(skus: %w[other-statue]).shop_variants.sole.update!(sku: "messmer-regular")

    rows = csv(",messmer-deluxe,1,#{today},SM-1", ",messmer-regular,1,#{today},SM-2", ",unknown,1,#{today},SM-3").rows

    expect(statuses(rows)).to eq([ [ 2, "new" ], [ 3, "unmatched" ], [ 4, "unmatched" ] ])
    expect(rows[1].detail).to eq("2 variants have the SKU messmer-regular")
  end

  it "does not take a number and a SKU that name two variants" do
    expect(csv("#{regular.number},messmer-deluxe,1,#{today},SM-1").rows.sole).to have_attributes(status: "unmatched", detail: /has the SKU "messmer-regular"/)
  end

  it "leaves out what it cannot read: units, dates, a missing reference" do
    rows = csv("#{regular.number},,0,#{today},SM-1", "#{regular.number},,1.5,#{today},SM-2", "#{regular.number},,1,10.12.2026,SM-3",
               "#{regular.number},,1,#{(FeedSettings.business_day + 1).iso8601},SM-4", "#{regular.number},,1,#{today},").rows

    expect(rows.map(&:status).uniq).to eq([ "invalid" ])
    expect(rows.last.detail).to start_with("no reference")
  end

  # The file's dates are the owner's days, in the shop's time zone, whose
  # day begins an hour (winter) or two (summer) before the UTC day.
  it "takes today as the day in the shop's time zone, also in the first hour of its day" do
    { Time.utc(2026, 12, 10, 23, 30) => Date.new(2026, 12, 11), Time.utc(2027, 7, 10, 22, 30) => Date.new(2027, 7, 11) }.each do |now, today|
      travel_to(now) do
        file = csv("#{regular.number},,1,#{today},SM-#{today}", "#{regular.number},,1,#{today + 1},SM-later")

        expect(file.rows.map { |row| [ row.status, row.detail ] }).to eq([ [ "new", nil ], [ "invalid", "date #{today + 1} is in the future" ] ])
        expect(file.write!(by: by).map(&:status)).to eq(%w[written invalid])
      end
    end
    expect(regular.purchases.order(:id).pluck(:purchased_on)).to eq([ Date.new(2026, 12, 11), Date.new(2027, 7, 11) ])
  end

  it "says what is recorded already, and what is under the same reference with other numbers" do
    Imports::Decisions.new(prepared, by: by).record_purchase(regular, quantity: 3, purchased_on: Date.current, reference: "SM-1", source: "file")

    rows = csv("#{regular.number},,3,#{today},SM-1", "#{regular.number},,4,#{today},SM-1", "#{deluxe.number},,1,#{today},SM-1", "#{deluxe.number},,2,#{today},SM-1").rows

    expect(statuses(rows)).to eq([ [ 2, "recorded" ], [ 3, "conflict" ], [ 4, "new" ], [ 5, "conflict" ] ])
  end

  it "says which purchase is kept and not counted: one dated before the stock was taken over" do
    had = stocked_product(skus: %w[rebecca], origin: "existing", managed: true).shop_variants.sole
    old = 1.month.ago.to_date.iso8601

    expect(csv("#{had.number},,3,#{old},SM-1").rows.sole.detail).to start_with("kept, and not counted")
    expect(csv("#{regular.number},,3,#{old},SM-2").rows.sole.detail).to be_nil
  end

  it "reads JSON as well" do
    json = JSON.generate([ { "shopify_id" => regular.number.to_i, "quantity" => "2", "purchased_on" => today, "reference" => "SM-9" } ])
    expect(described_class.new(json, format: "json").rows.sole).to have_attributes(shop_variant: regular, quantity: 2, status: "new")
  end

  it "refuses a file it cannot read" do
    expect { described_class.new("{", format: "json") }.to raise_error(ArgumentError, /cannot be read/)
    expect { described_class.new(JSON.generate({ "a" => 1 }), format: "json") }.to raise_error(ArgumentError, /no list/)
  end

  # #107: that export is counted unit by unit on the page "Purchases". Its
  # header is enough, so that a parser's message never quotes a customer.
  it "refuses StoreMate's own export, also one that is not a readable CSV, and points to the page" do
    export = storemate_csv([ storemate_row_for(regular, 1, units: storemate_units(free: 1)) ])

    [ export, "\uFEFF#{export}", storemate_csv([], col_sep: ";"), "#{export}\"#{StoremateHelpers::CANARIES[:sale]}\" x," ].each do |text|
      expect { described_class.new(text) }.to raise_error(ArgumentError, "This is StoreMate's export. Upload it under Synchronisation → Purchases: it is counted unit by unit there.")
    end
  end

  it "knows that export by quoted names too, and reads a hand-made file that has a column of its own called units" do
    quoted = CSV.generate(force_quotes: true) { |csv| csv << StoremateHelpers::STOREMATE_COLUMNS }
    expect { described_class.new(quoted) }.to raise_error(ArgumentError, described_class::STOREMATE_EXPORT)

    by_hand = "shopify_variant_id,quantity,purchased_on,reference,units\n#{regular.number},3,#{today},SM-1,boxes\n"
    expect(described_class.new(by_hand).rows.map { |row| [ row.status, row.quantity ] }).to eq([ [ "new", 3 ] ])
  end

  it "writes nothing unless told to, and then records every new row as a decision" do
    import = csv("#{regular.number},,3,#{today},SM-1", ",unknown,1,#{today},SM-2")
    import.rows
    expect(Purchase.count).to eq(0)

    rows = import.write!(by: by)

    expect(statuses(rows)).to eq([ [ 2, "written" ], [ 3, "unmatched" ] ])
    expect(regular.purchases.sole).to have_attributes(quantity: 3, source: "file", reference: "SM-1", entered_by: by)
    expect(prepared.decisions.sole).to have_attributes(action: "record_purchase", decided_by: by)
    expect(statuses(import.write!(by: by))).to eq([ [ 2, "recorded" ], [ 3, "unmatched" ] ])
    expect(Purchase.count).to eq(1)
  end
end
