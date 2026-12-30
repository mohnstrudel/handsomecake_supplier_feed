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

  it "is taken into use as a whole: where that fails, the one before stays with its rows" do
    first = upload.tap { |created| created.use!(by: "anna@example.com") }
    second = upload
    allow(second).to receive(:update!).and_raise(ActiveRecord::StatementInvalid, "gone")

    expect { second.use!(by: "bert@example.com") }.to raise_error(ActiveRecord::StatementInvalid)
    expect(first.reload).to be_in_use
    expect(first.purchases.count).to eq(2)
  end

  it "is not taken into use without one purchase that was read" do
    empty = upload(rows: 0, unreadable_count: 3)

    expect(empty).not_to be_usable
    expect { empty.use!(by: "owner@example.com") }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect(empty.reload).to be_read
  end

  it "is as old as the older of its two files, and old after 24 hours" do
    now = Time.current.change(usec: 0)
    alone = described_class.new(created_at: now)
    expect([ alone.as_of, alone.old?(now + 24.hours), alone.old?(now + 24.hours + 1.second), alone.files_apart? ]).to eq([ now, false, true, false ])

    older = described_class.new(created_at: now, sales_exported_at: now - 25.hours)
    expect([ older.as_of, older.old?(now), older.files_apart? ]).to eq([ now - 25.hours, true, true ])
    later = described_class.new(created_at: now, sales_exported_at: now + 25.hours)
    expect([ later.as_of, later.old?(now), later.files_apart? ]).to eq([ now, false, true ])
    expect(described_class.new(created_at: now, sales_exported_at: now - 24.hours)).not_to be_files_apart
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

  # The readings of StoreMate's API (#21): rows of the same table in states of their own.
  describe "a reading" do
    def reading(state: "kept", **attributes)
      described_class.create!({ source: "api", state: state, uploaded_by: "x", last_read_at: Time.current, generated_at: Time.current, failed_sales_count: 0, digest: "d" }.merge(attributes))
    end

    def refused_by_the_database(record, **wrong)
      expect { described_class.transaction(requires_new: true) { record.update_columns(wrong) } }.to raise_error(ActiveRecord::StatementInvalid)
    end

    it "is never the upload in use or the one that waits, in the database too" do
      kept = reading
      expect([ described_class.current, described_class.preview, described_class.reading ]).to eq([ nil, nil, kept ])

      described_class.where(source: "api").delete_all
      described_class::STATES["upload"].each { |state| expect { described_class.transaction(requires_new: true) { reading(state: "kept").update_columns(state: state) } }.to raise_error(ActiveRecord::StatementInvalid) }
      described_class::STATES["api"].each { |state| refused_by_the_database(upload(rows: 0).tap { |created| created.update_columns(state: "discarded") }, state: state) }
      expect(described_class.new(source: "api", state: "read", uploaded_by: "x")).not_to be_valid
    end

    it "is kept once, and has its answer, its time and, where it was refused, its reason" do
      kept = reading
      expect { described_class.transaction(requires_new: true) { reading } }.to raise_error(ActiveRecord::RecordNotUnique)

      [ { generated_at: nil }, { failed_sales_count: nil }, { digest: nil }, { last_read_at: nil }, { refusal: "x" }, { state: "refused" } ].each { |wrong| refused_by_the_database(kept, **wrong) }
    end

    it "is neither confirmed nor discarded, and passes with its counts alone" do
      kept = reading(purchases_count: 1, unlinked_sales: { "40" => { "60" => 1 } }, unlinked_sales_titles: [ { "product" => 40 } ])
      StorematePurchase.create!(upload: kept, line: 1, storemate_purchase_id: 1, storemate_product_id: 40, amount: 1, units_count: 0)
      expect { kept.use!(by: "owner@example.com") }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect { kept.discard! }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect { upload.pass! }.to raise_error(ActiveRecord::ReadOnlyRecord)

      kept.pass!
      expect(kept.reload).to have_attributes(state: "passed", purchases_count: 1, unlinked_sales: {}, unlinked_sales_titles: [])
      expect(kept.purchases).to be_empty
    end

    it "may lack a purchase's date only where the purchase has no unit" do
      row = { upload: reading, line: 1, storemate_purchase_id: 1, storemate_product_id: 40, amount: 1 }

      expect { StorematePurchase.transaction(requires_new: true) { StorematePurchase.create!(**row, units_count: 1) } }.to raise_error(ActiveRecord::StatementInvalid, /units_have_a_date/)
      expect(StorematePurchase.create!(**row, units_count: 0)).to be_persisted
    end
  end

  describe StoremateWarehouse do
    it "preselects the owner's two names by their letters alone, and any other only while nobody has decided" do
      left_out = [ "An Kunden verschickt & archiviert", "An Kunden verschickt &amp; archiviert", "an kunden  verschickt archiviert", "AN KUNDEN VERSCHICKT &AMP; ARCHIVIERT", "Waiting for Payment", "waiting for payment " ]
      left_out.each { |name| expect([ true, false ].map { |first| described_class.preselected(name, first: first) }).to eq([ false, false ]), name }
      [ "Shelf N", "Payment", "An Kunden verschickt", "&" ].each { |name| expect([ true, false ].map { |first| described_class.preselected(name, first: first) }).to eq([ true, nil ]), name }
    end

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
