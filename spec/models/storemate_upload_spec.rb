require "rails_helper"

# An uploaded export of StoreMate and its rows (#107, part 1): at most one
# preview and one in use, and rows for these two only.
RSpec.describe StoremateUpload do
  def upload(rows: 2, **attributes)
    described_class.create!(uploaded_by: "owner@example.com", purchases_count: rows, **attributes).tap do |created|
      rows.times do |index|
        StorematePurchase.create!(upload: created, line: index + 2, storemate_purchase_id: 500 + index, storemate_product_id: 40, purchased_on: Date.new(2026, 11, 1), amount: 1, units_count: 0)
      end
    end
  end

  it "has one preview and one in use at most" do
    upload.use!(by: "owner@example.com")
    upload

    expect { described_class.transaction(requires_new: true) { upload } }.to raise_error(ActiveRecord::RecordNotUnique)
    expect(described_class.pluck(:state)).to contain_exactly("in_use", "read")
    expect([ described_class.current.state, described_class.preview.state ]).to eq(%w[in_use read])
  end

  it "takes a preview into use, says who, and leaves the one before without its rows" do
    first = upload
    first.use!(by: "anna@example.com")
    second = upload(rows: 3)

    second.use!(by: "bert@example.com")

    expect(first.reload).to have_attributes(state: "replaced", confirmed_by: "anna@example.com", purchases_count: 2)
    expect(first.purchases).to be_empty
    expect(second.reload).to have_attributes(state: "in_use", confirmed_by: "bert@example.com", confirmed_at: be_present)
    expect(second.purchases.count).to eq(3)
    expect([ first.rows?, second.rows? ]).to eq([ false, true ])
  end

  it "discards a preview: its rows go, its row and its counts stay" do
    preview = upload
    preview.discard!

    expect(preview.reload).to have_attributes(state: "discarded", purchases_count: 2, confirmed_at: nil)
    expect(StorematePurchase.count).to eq(0)
  end

  it "neither discards nor confirms anything but a preview" do
    used = upload.tap { |created| created.use!(by: "owner@example.com") }

    expect { used.discard! }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect { used.use!(by: "owner@example.com") }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect(used.purchases.count).to eq(2)
  end

  it "keeps a row as it was written, and once per upload" do
    row = upload.purchases.first

    expect { row.update!(amount: 9) }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect { StorematePurchase.transaction(requires_new: true) { StorematePurchase.create!(row.attributes.except("id")) } }.to raise_error(ActiveRecord::RecordNotUnique)
  end

  it "refuses in the database what no upload is" do
    created = upload(rows: 0)

    [ { state: "in_use" }, { state: "waiting" }, { confirmed_by: "owner@example.com" } ].each do |wrong|
      expect { described_class.transaction(requires_new: true) { created.update_columns(wrong) } }.to raise_error(ActiveRecord::StatementInvalid)
    end
  end

  describe StoremateWarehouse do
    it "is one decision per name, by someone, and says whether the warehouse counts" do
      described_class.create!(name: "Shelf A", counts: true, decided_by: "owner@example.com")
      described_class.create!(name: "Sent", counts: false, decided_by: "owner@example.com")

      expect(described_class.decisions).to eq("Shelf A" => true, "Sent" => false)
      expect(described_class.new(name: "Shelf A", counts: true, decided_by: "x")).not_to be_valid
      expect(described_class.new(name: "Shelf B", decided_by: "x")).not_to be_valid
      expect(described_class.new(name: "Shelf B", counts: false)).not_to be_valid
    end
  end
end
