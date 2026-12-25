require "rails_helper"

# The supplier takes a variant out of a listing: its row goes, and with it
# what the prepared variant was made of (docs/SHOPIFY.md, "What the supplier
# says"; #51).
RSpec.describe "A kept variant the supplier's listing no longer has" do
  let(:supplier) { create(:fnc_supplier) }
  let(:prepared) { waiting_products({ "Mira" => { "mira" => 2 } }, supplier: supplier).values.sole }

  attr_reader :shop

  around { |example| travel_to(Time.utc(2026, 12, 16, 9, 30)) { with_env(TakeInHelpers::SHOP_ENV) { example.run } } }

  before do
    prepared
    read_waiting
    take_over(prepared, own: { "mira" => own })
    ProductVariant.where(product_id: listing.id).destroy_all
    travel(1.minute)
  end

  let(:own) { 0 }

  def listing = prepared.supplier_product
  def row = Stock::Status.rows.sole
  def automate = with_env(stock_released) { Imports::Automation::Run.new(workspaces: import_workspaces).call }

  it "keeps its stock while the listing is open, and is counted, also where nobody confirmed what its pair was made with" do
    automate
    expect(shop.stock_of("mira")).to eq(2)
    expect(row).to have_attributes(dropped?: true, supplier: have_attributes(kind: :unknown, detail: Stock::Supply::DROPPED, stale: []))
    expect(Stock::Status.counts).to include("dropped" => 1, "listings_closed" => 0)
    expect(Reports::Daily::Content.new(period_start: 1.day.ago, period_end: Time.current).call.dig("stock", "counts", "dropped")).to eq(1)
  end

  { "closed" => { availability: "discontinued" }, "gone" => { delisted_at: Time.utc(2026, 12, 16), last_error: { "class" => "Http::NotFoundError" } } }.each do |name, says|
    it "goes to 0 once the listing is #{name}" do
      listing.update_columns(says)
      expect(Stock::Status.may_lower(ShopVariant.managed).count).to eq(1)
      automate
      expect(shop.stock_of("mira")).to eq(0)
      expect(Stock::Status.counts).to include("dropped" => 0)
    end
  end

  it "is lowered by no reading that failed, also of a listing shown as closed before" do
    listing.update_columns(availability: "discontinued", last_error: { "class" => "Timeout" })
    automate
    expect(shop.stock_of("mira")).to eq(2)
  end

  it "is not taken for delivered because an add-on of another listing is" do
    addon = create(:product_variant, product: create(:product, supplier: supplier, availability: "in_stock", last_scraped_at: Time.current))
    variant_of("mira").prepared_variant.sources.create!(product_variant: addon, role: "addon")
    expect(row).to have_attributes(dropped?: true)
    listing.update_columns(availability: "discontinued")
    automate
    expect(shop.stock_of("mira")).to eq(0)
  end

  it "has its listing read again like that of any kept variant" do
    listing.update_columns(last_scraped_at: 3.days.ago)
    expect(Stock::SupplierCheck.new.due).to eq([ listing ])
    expect(Stock::SupplierCheck.managed_listings).to eq([ listing.id ])
  end

  context "with own units" do
    let(:own) { 1 }

    it "offers these once the listing is closed" do
      listing.update_columns(availability: "discontinued")
      automate
      expect(shop.stock_of("mira")).to eq(1)
    end
  end
end
