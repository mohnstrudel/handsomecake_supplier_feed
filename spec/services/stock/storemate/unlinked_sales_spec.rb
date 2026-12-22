require "rails_helper"

# The second file: units sold and not linked to a bought unit yet (#107).
RSpec.describe Stock::Storemate::UnlinkedSales do
  def read(text) = described_class.new(Stock::Storemate::Table.new(text, columns: described_class::COLUMNS, name: described_class::NAME))
  def refusal(text)
    read(text)
    nil
  rescue Stock::Storemate::Refused => e
    e.message
  end

  it "adds up per product and variant, a sale without a variant under its own key" do
    sales = read(unlinked_sales_csv([ [ 40, 60, 2 ], [ 40, nil, 1 ], [ 41, 65, 3 ] ], at: "2026-12-22T10:00:00+01:00"))

    expect(sales.units).to eq("40" => { "60" => 2, "0" => 1 }, "41" => { "65" => 3 })
    expect(sales.exported_at).to eq(Time.utc(2026, 12, 22, 9))
  end

  it "says that nothing is open where the file has its header alone" do
    expect(read(unlinked_sales_csv([]))).to have_attributes(units: {}, exported_at: nil)
  end

  it "refuses a wrong value with its line, and nothing of the value" do
    good = [ 40, 60, 2 ]
    [ [ "x", 60, 2 ], [ 41, "CANARY", 2 ], [ 41, 60, 0 ], [ 41, 60, "-1" ], [ 41, 60, "1.5" ], [ 41, 60, nil ], good ].each do |wrong|
      expect(refusal(unlinked_sales_csv([ good, wrong ]))).to eq("The sales file has a value that cannot be read: line 3."), wrong.inspect
    end
    [ "yesterday", "2026-12-22", "2026-13-40T10:00:00Z", nil ].each do |at|
      expect(refusal(unlinked_sales_csv([ good ], at: at))).to eq("The sales file has a value that cannot be read: line 2."), at.inspect
    end
    expect(refusal("#{unlinked_sales_csv([ good ])}41,60,1,2026-12-22T11:00:00Z\n")).to eq("The sales file has a value that cannot be read: line 3.")
  end

  it "refuses another file under its own name" do
    expect(refusal(storemate_csv([ storemate_row(1) ]))).to eq("These columns are missing in the sales file: sold_not_linked, exported_at. The export may have changed.")
    expect(refusal("\xFF\xFE")).to start_with("The sales file is not UTF-8 text.")
    expect(refusal("#{unlinked_sales_csv([ [ 40, 60, 2 ] ])}\"open")).to eq("The sales file is not a readable CSV: line 3.")
    large = instance_double(ActionDispatch::Http::UploadedFile, size: 21.megabytes)
    expect { described_class.open(large) }.to raise_error(Stock::Storemate::Refused, "The sales file is larger than 20 MB.")
  end
end
