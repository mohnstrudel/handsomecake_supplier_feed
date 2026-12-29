require "rails_helper"
require Rails.root.join("db/migrate/20261228100000_add_words_to_vendor_decisions")

# The deploy of the two further words about a vendor (#162): a row written
# before keeps its meaning, and so does one the version before this one
# writes while the release runs. The migration marks no vendor.
RSpec.describe AddWordsToVendorDecisions do
  let(:migration) { described_class.new.tap { |instance| instance.verbose = false } }
  let(:connection) { ApplicationRecord.connection }

  after { VendorDecision.reset_column_information }

  # As the version before this one writes a row: it knows no other column.
  def written_before(vendor, not_suppliers)
    connection.execute("INSERT INTO vendor_decisions (vendor, not_suppliers, decided_by, created_at) VALUES (#{connection.quote(vendor)}, #{not_suppliers}, 'anna@example.com', '2026-12-26 10:00')")
  end

  # As that version reads the rows that hold: by not_suppliers alone.
  def read_before = connection.select_rows("SELECT vendor, not_suppliers FROM vendor_decisions WHERE id IN (SELECT MAX(id) FROM vendor_decisions GROUP BY vendor) ORDER BY vendor").to_h

  it "gives every existing row the word it said, and changes nothing else of it" do
    migration.migrate(:down)
    expect(connection.columns("vendor_decisions").map(&:name)).to eq(%w[id vendor not_suppliers decided_by created_at])
    written_before("Other Works", true)
    written_before("Nimbus Studio", true)
    written_before("Nimbus Studio", false)
    before = connection.select_rows("SELECT id, vendor, not_suppliers, decided_by, created_at FROM vendor_decisions ORDER BY id")

    migration.migrate(:up)
    VendorDecision.reset_column_information

    expect(connection.select_rows("SELECT id, vendor, not_suppliers, decided_by, created_at FROM vendor_decisions ORDER BY id")).to eq(before)
    expect(connection.select_rows("SELECT vendor, word, known_as, products FROM vendor_decisions ORDER BY id"))
      .to eq([ [ "Other Works", "not_suppliers", nil, "[]" ], [ "Nimbus Studio", "not_suppliers", nil, "[]" ], [ "Nimbus Studio", "taken_back", nil, "[]" ] ])
    expect(VendorDecision.current.transform_values(&:word)).to eq("Other Works" => "not_suppliers", "Nimbus Studio" => "taken_back")
  end

  it "writes no row where there is none" do
    migration.migrate(:down)
    migration.migrate(:up)

    expect(connection.select_value("SELECT COUNT(*) FROM vendor_decisions")).to eq(0)
  end

  it "takes a row the version before this one writes after it ran, which is read as it was meant" do
    written_before("Other Works", true)
    written_before("Nimbus Studio", false)

    expect(connection.select_values("SELECT word FROM vendor_decisions")).to eq([ nil, nil ])
    expect(VendorDecision.current.transform_values(&:word)).to eq("Other Works" => "not_suppliers", "Nimbus Studio" => "taken_back")
    expect(VendorDecision.current.values).to all(have_attributes(nothing_listed?: false, known_as?: false))
  end

  it "leaves the version before this one with what it knows: the two further words are none to it" do
    said = { vendor: "Made-up Works", decided_by: "anna@example.com" }
    VendorDecision.create!(word: "nothing_listed", products: [ { "id" => "gid://shopify/Product/1", "title" => "A" } ], **said)
    VendorDecision.create!(word: "known_as", known_as: "Nimbus Studio", **said, vendor: "Nimbuz")
    VendorDecision.create!(word: "not_suppliers", **said, vendor: "Other Works")

    expect(read_before).to eq("Made-up Works" => false, "Nimbuz" => false, "Other Works" => true)
  end
end
