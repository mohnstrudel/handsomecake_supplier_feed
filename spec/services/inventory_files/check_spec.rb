require "rails_helper"

# What a reading of the shop says about the stock file made before it
# (#51): each row's outcome, and the other variants that changed.
RSpec.describe InventoryFiles::Check do
  let(:now) { Time.utc(2026, 12, 25, 10) }
  let!(:supplier) { create(:fnc_supplier) }
  let(:file) { stock_maker.one_product("gid://shopify/Product/1") }
  let(:rest) { shop_rows.drop(1) }

  around do |example|
    travel_to(now) { with_env("SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN) { example.run } }
  end

  before do
    stock_file_basis(supplier)
    store_inventory(shop_rows)
    use_export(usual_purchases)
    file
    travel 1.minute
  end

  def orrin(level) = file_row(1, "Orrin", sku: "ORRIN", level: level)
  # What the next reading finds, a minute later.
  def found(*rows)
    read_shop_again(rows)
    travel 1.minute
    file.reload
  end

  it "says that a row is as the file said, with what is available, and that nothing else changed" do
    reading = read_shop_again([ orrin([ 0, 1, 1 ]), *rest ])

    expect(file.reload).to have_attributes(as_said?: true, worked?: true, others_changed_count: 0, others_changed: [], checked_reading: reading, checked_at: now + 1.minute, others: nil)
    expect(file.rows.sole).to have_attributes(outcome: "as_said", on_hand_read: 1, available_read: 0, committed_read: 1)
  end

  it "takes an order since for what it is: a unit moved from available to committed" do
    expect(found(orrin([ -1, 1, 2 ]), *rest)).to be_worked
  end

  it "does not call a row right whose number on hand is the file's while something else is available" do
    # One of the units was set aside.
    expect(found(orrin([ -1, 1, 1 ]), *rest).rows.sole.outcome).to eq("other")
    expect(file.reload).not_to be_worked
  end

  it "says that a row is not changed, is another number, or is gone" do
    { orrin([ 2, 3, 1 ]) => "not_changed", orrin([ 1, 2, 1 ]) => "other", orrin(nil) => "other", file_row(9, "Vale") => "gone" }.each do |row, outcome|
      expect(found(row, *rest).rows.sole.outcome).to eq(outcome)
      expect(file).not_to be_worked
    end
  end

  it "looks again with the next reading until every row was as the file said, and no longer then" do
    expect(found(orrin([ 2, 3, 1 ]), *rest)).to be_awaited
    expect(found(orrin([ 0, 1, 1 ]), *rest)).to have_attributes(worked?: true, awaited?: false)
    checked_at = file.checked_at

    # The unit is shipped, and Mira is sold and shipped: no fault of the import.
    expect(found(orrin([ 0, 0, 0 ]), *rest.first(2), file_row(3, "Mira", level: [ 0, 0, 0 ]))).to have_attributes(worked?: true, checked_at: checked_at, others_changed_count: 0)
  end

  it "keeps a row that was right once, while another of the file is still looked for" do
    store_inventory([ orrin([ 2, 3, 1 ]), *shop_rows(deluxe: [ 2, 2, 0 ]).drop(1) ])
    use_export(usual_purchases)
    both = stock_maker.one_product("gid://shopify/Product/2")
    travel 1.minute
    outcomes = ->(regular, deluxe) { read_shop_again([ orrin([ 2, 3, 1 ]), *shop_rows(regular: regular, deluxe: deluxe).drop(1) ]) .then { travel 1.minute } || both.reload.rows.map(&:outcome) }

    expect(outcomes.([ 1, 1, 0 ], [ 2, 2, 0 ])).to eq(%w[as_said not_changed])
    # The regular one is sold and shipped before the shop is read again.
    expect(outcomes.([ 0, 0, 0 ], [ 0, 0, 0 ])).to eq(%w[as_said as_said])
    expect(both).to be_worked
  end

  it "notes nothing for a file another one has taken the place of meanwhile" do
    InventoryFile.where(id: file.id).update_all(others: nil)
    store_inventory([ orrin([ 0, 1, 1 ]), *rest ])

    described_class.new(file, shop_list).note!
    expect(file.reload).not_to be_checked
  end

  it "takes no undo and no whole file for a try" do
    found(orrin([ 0, 1, 1 ]), *rest)
    worked = -> { InventoryFile.worked(shop_domain: file.shop_domain, location_id: file.location_id, location_name: file.location_name, columns: file.header.columns) }
    expect(worked.call).to eq(file)

    [ { kind: "whole" }, { kind: "reverse", reverse_of_id: file.id, storemate_upload_id: nil } ].each do |other|
      InventoryFile.where(id: file.id).update_all(other)
      expect(worked.call).to be_nil
    end
  end

  it "names every other variant with another number on hand, one that is gone included, and leaves one alone that was only ordered" do
    kept = file_row(3, "Mira", sku: "MIRA", level: [ 0, 0, 0 ])
    result = found(orrin([ 0, 1, 1 ]), file_row(21, "Tavi", product: 2, sku: "TAVI-R", options: { "Edition" => "Regular" }, level: [ 4, 5, 1 ]), kept)

    expect(result).to have_attributes(as_said?: true, worked?: false, others_changed_count: 2)
    expect(result.others_changed).to contain_exactly(
      { "variant" => "22", "product" => nil, "title" => nil, "options" => nil, "sku" => nil, "before" => 0, "now" => nil, "gone" => true, "kept" => false },
      { "variant" => "3", "product" => "3", "title" => "Made-up Saga - Mira | by Nimbus Studio", "options" => nil, "sku" => "MIRA", "before" => 4, "now" => 0, "gone" => false, "kept" => false }
    )
  end

  it "takes a person's word for the other changes only for the result they saw, and only where the file's own rows are right" do
    found(orrin([ 2, 3, 1 ]), *rest.first(2), file_row(3, "Mira", level: [ 3, 3, 0 ]))
    expect(file.confirm_others!(by: "anna@example.com", checked_reading_id: file.checked_reading_id)).to be(false)

    seen = file.checked_reading_id
    found(orrin([ 0, 1, 1 ]), *rest.first(2), file_row(3, "Mira", level: [ 3, 3, 0 ]))
    expect(file.confirm_others!(by: "anna@example.com", checked_reading_id: seen)).to be(false)
    expect(file.reload).not_to be_worked
    expect(file.confirm_others!(by: "anna@example.com", checked_reading_id: file.checked_reading_id)).to be(true)
    expect(file.reload).to have_attributes(worked?: true, others_confirmed_by: "anna@example.com")
    # Said once, by one person.
    expect(file.confirm_others!(by: "ben@example.com", checked_reading_id: file.checked_reading_id)).to be(false)
    expect(file.reload.others_confirmed_by).to eq("anna@example.com")
  end

  it "takes no such word where nothing else changed" do
    found(orrin([ 0, 1, 1 ]), *rest)

    expect(file.confirm_others!(by: "anna@example.com", checked_reading_id: file.checked_reading_id)).to be(false)
  end

  it "looks at the latest file only, and only with a reading started after it, of its shop and location" do
    read_shop_again([ orrin([ 0, 1, 1 ]), *rest ], at: file.created_at)
    expect(file.reload).not_to be_checked

    InventoryFile.where(id: file.id).update_all(location_id: "gid://shopify/Location/12")
    expect(found(orrin([ 0, 1, 1 ]), *rest)).not_to be_checked
    InventoryFile.where(id: file.id).update_all(location_id: "gid://shopify/Location/11")

    store_inventory(shop_rows)
    use_export(usual_purchases)
    other = stock_maker.one_product("gid://shopify/Product/2")
    travel 1.minute
    expect(found(orrin([ 0, 1, 1 ]), *rest)).not_to be_checked
    expect(other.reload).to be_checked
  end

  it "keeps the first hundred of the changed ones and counts them all" do
    stub_const("InventoryFile::CHANGED_LISTED", 1)

    expect(found(orrin([ 0, 1, 1 ]), file_row(3, "Mira", level: [ 1, 1, 0 ]))).to have_attributes(others_changed_count: 3, others_changed: [ include("variant" => "3") ])
  end
end
