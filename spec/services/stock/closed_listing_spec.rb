require "rails_helper"

# The acceptance test of the owner's rule for a listing that closed or is
# gone (owner, 2026-12-11, confirmed 2026-12-13; issue #51): like one that
# sold out, the shop offers the owner's own units, otherwise 0, and nobody
# has to say so. Gone is NOT_FOUND_THRESHOLD "not found" answers and nothing
# less (AGENTS.md, rule 9); a listing that could not be read is unknown and
# lowers nothing (rule 2). The listing is the recorded page of the Messmer,
# read by the synchronisation and answered by WebMock; what is due is what
# Stock::Status says, from the database, as the admin interface, the daily
# report and bin/rails stock:status show it.
RSpec.describe "A closed or gone listing and the stock" do
  let(:supplier) { create(:fnc_supplier) }

  before do
    stub_fnc_robots
    stub_fnc_catalog_pages([ %w[messmer] ])
    stub_fnc_product("messmer")
    Synchronization::Runner.new(supplier, mode: "incremental", trigger: "spec").call
  end

  def listing = supplier.products.find_by!(external_id: fnc_id("messmer"))

  # The Messmer as a product of the shop the import created and keeps the
  # stock of: two on offer, as the shop last stated.
  let!(:variant) do
    prepared = create(:prepared_product, supplier_product: listing)
    prepared_variant = create(:prepared_variant, prepared_product: prepared, sku: "dragon-studio-messmer")
    prepared_variant.sources.create!(product_variant: listing.variants.order(:position).first, role: "base")
    link = prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{7000 + prepared.id}", origin: "created", linked_by: "owner@example.com")
    shop_variant = link.shop_variants.create!(
      prepared_variant: prepared_variant, shopify_variant_id: "gid://shopify/ProductVariant/#{72_000 + prepared_variant.id}",
      inventory_item_id: "gid://shopify/InventoryItem/#{72_000 + prepared_variant.id}", basis: "created", sku: "dragon-studio-messmer",
      location_id: StockHelpers::STOCK_LOCATION, managed_since: 1.day.ago, managed_by: "owner@example.com", purchases_count_from: 1.day.ago.to_date
    )
    started_with(shop_variant)
    shop_stated(shop_variant, 2)
  end

  # The listing read again, as a maintenance run or the daily run reads it: through the synchronisation.
  def read_again = Synchronization::Runner.new(supplier, mode: "refresh", trigger: "spec", options: { product_ids: [ listing.id ], detail_limit: 1 }).call

  def row = Stock::Status.rows(ShopVariant.where(id: variant.id)).sole
  def page_gone = stub_request(:get, fnc_url("messmer")).to_return(status: 404, body: "")
  def page_closed = stub_fnc_product("messmer", body: fnc_fixture("messmer.html").sub("schema.org/InStock", "schema.org/Discontinued"))

  it "delivers and is not due while the listing takes orders" do
    expect(row.supplier).to be_can_deliver
    expect(row).not_to be_due
    expect(row.decision.reason).to eq("on_offer")
  end

  it "makes nothing due on one or two \"not found\" answers, and is due for 0 on the third, when the listing is gone" do
    page_gone

    # An answer counts four hours after the one before it (Synchronization::NotFoundCount).
    travel_to(8.hours.ago) { read_again }
    expect(listing).to have_attributes(consecutive_not_found: 1, delisted_at: nil)
    expect(row.supplier).to be_unknown
    expect(row).not_to be_due
    expect(row.decision).to have_attributes(target: nil, reason: "supplier_unknown")
    expect(row).not_to be_listing_closed

    travel_to(4.hours.ago) { read_again }
    expect(listing).to have_attributes(consecutive_not_found: 2, delisted_at: nil)
    expect(row.supplier).to be_unknown
    expect(row).not_to be_due

    read_again
    expect(listing.consecutive_not_found).to eq(FeedSettings.not_found_threshold)
    expect(listing.delisted_at).to be_present
    expect(row.supplier).to have_attributes(kind: :closed, detail: include("The listing is gone"))
    expect(row).to be_due
    expect(row.decision).to have_attributes(target: 0, reason: "listing_closed")
    expect(row).to be_listing_closed
    expect(Stock::Status.line(row)).to include("WRITE 2 -> 0 (listing_closed)")
  end

  it "is due for 0 once the listing is read as closed" do
    page_closed

    read_again

    expect(listing.availability).to eq("discontinued")
    expect(row.supplier).to have_attributes(kind: :closed, detail: "The listing is closed.")
    expect(row).to be_due
    expect(row.decision).to have_attributes(target: 0, reason: "listing_closed")
  end

  it "takes a listing shown as closed whose next reading failed for unknown: nothing is due until it is read" do
    page_closed
    read_again
    expect(row).to be_due

    page_gone
    read_again

    expect(listing).to have_attributes(availability: "discontinued", consecutive_not_found: 1, delisted_at: nil)
    expect(row.supplier).to have_attributes(kind: :unknown, detail: "The last reading of the listing failed.")
    expect(row).not_to be_due
    expect(row).not_to be_listing_closed
  end

  it "makes nothing due when the supplier refuses the reading" do
    stub_request(:get, fnc_url("messmer")).to_return(status: 403, body: "Access denied")

    run = read_again

    expect(run.status).to eq("blocked")
    expect(row.supplier).not_to be_closed
    expect(row).not_to be_due
    expect(listing.delisted_at).to be_nil
  end

  it "leaves the count of closed listings once the shop states 0" do
    page_closed
    read_again
    expect(Stock::Status.counts(Stock::Status.rows)).to include("listings_closed" => 1, "not_at_target" => 1)

    shop_stated(variant, 0)

    expect(row).not_to be_due
    expect(Stock::Status.counts(Stock::Status.rows)).to include("listings_closed" => 0, "not_at_target" => 0)
  end
end
