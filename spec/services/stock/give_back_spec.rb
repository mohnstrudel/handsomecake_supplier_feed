require "rails_helper"

# The undo of a take-over (#51; docs/SHOPIFY.md, "Giving the stock back"):
# what a person's word changes in the database, what one later run writes,
# and what neither touches. Against the stand-in shop.
RSpec.describe "Giving a stock that was taken over back" do
  let(:supplier) { create(:fnc_supplier) }

  attr_reader :shop

  around { |example| travel_to(Time.utc(2026, 12, 16, 9, 30)) { with_env(TakeInHelpers::SHOP_ENV) { example.run } } }

  # Mira with this many units in the shop, taken over with these of the owner's own.
  def mira(had, own: 0, says: {})
    prepared = waiting_products({ "Mira" => { "mira" => had } }, supplier: supplier, says: { "Mira" => says }).values.sole
    read_waiting
    expect(take_over(prepared, own: { "mira" => own }).saved.size).to eq(1)
    prepared
  end

  def variant = variant_of("mira")
  def written = shop.sent("SetStock").map { |sent| sent.dig("input", "quantities").sole.values_at("changeFromQuantity", "quantity") }
  def automate(minutes = 1)
    travel(minutes.minutes)
    allow(Shopify::Maintenance).to receive(:read_listings) { |ids| Product.where(id: ids).update_all(last_scraped_at: Time.current) && [] }
    with_env(stock_released) { Imports::Automation::Run.new(workspaces: import_workspaces).call.run }
  end

  it "is the shop's at once where the app had changed nothing, also after a sale, and writes nothing" do
    prepared = mira(2, own: 2)
    shop.sell("mira")
    read = Stock::Reconciliation.new(client: shopify_client).call
    expect(read.recorded).to eq(1)

    give_back(prepared)

    expect(variant).to have_attributes(managed?: false, giving_back?: false, purchases_count_from: nil, purchased: 0)
    expect(variant.purchases.sole).to be_voided
    expect(prepared.decisions.last).to have_attributes(action: "give_stock_back", details: { "variants" => [ { "shop_variant" => variant.shopify_variant_id, "shop_had" => 2, "changed_by_app" => 0 } ] })
    automate
    expect(shop.mutations).to be_empty
    expect(ShopProduct.awaiting_take_over).to eq([ prepared.shop_product ])
  end

  it "puts back what the shop had less what was sold since, once, by the scheduled run, and leaves the stock to the shop then" do
    prepared = mira(6)
    automate
    travel(1.hour)
    shop.sell("mira", 2)
    automate
    expect(written).to eq([ [ 6, 2 ], [ 0, 2 ] ])

    travel(1.minute)
    give_back(prepared)
    expect(variant).to have_attributes(managed?: true, giving_back?: true, giving_back_by: "owner@example.com")
    expect(Stock::Status.rows.sole).to have_attributes(due?: true, decision: have_attributes(target: 4, reason: "put_back", sold: 2))
    # A sale until the run is counted, and the supplier has no say any more.
    shop.sell("mira")
    prepared.supplier_product.update_columns(availability: "out_of_stock")
    automate

    expect(written.last).to eq([ 1, 3 ])
    expect(variant).to have_attributes(managed?: false, giving_back?: false, shop_available: 3)
    expect(variant.stock_entries.last).to have_attributes(reason: "put_back", quantity_before: 1, quantity_after: 3, recorded_by: Imports::Automation::BY)
    automate(60)
    expect(written.size).to eq(3)
    expect(shop.mutations.map(&:first).uniq).to eq([ "SetStock" ])
  end

  it "puts it back in a person's run as well, also while something blocks the plan" do
    prepared = mira(6)
    maintain(prepared)
    give_back(prepared)
    prepared.reload.update!(hold: "paused")

    expect(maintain(prepared).status).to eq("done")
    expect(shop.stock_of("mira")).to eq(6)
    expect(variant).not_to be_managed
  end

  it "takes a stock down again that the owner's own units had raised, and never puts more than the shop had" do
    prepared = mira(1, own: 5)
    automate
    expect(shop.stock_of("mira")).to eq(5)
    shop.stock!("mira", 9)
    travel(1.minute)
    give_back(prepared)
    automate
    expect(shop.stock_of("mira")).to eq(1)
  end

  { 0 => 1, 1 => 11 }.each do |had, now|
    it "leaves units alone that the app never touched: #{had} at the take-over, #{now} now" do
      prepared = mira(had, own: had, says: { availability: "out_of_stock" })
      automate
      shop.stock!("mira", now)
      Stock::Reconciliation.new(client: shopify_client).call
      give_back(prepared)
      automate
      expect([ shop.stock_of("mira"), written, variant.managed? ]).to eq([ now, [], false ])
    end
  end

  it "is done as soon as the shop states the number, whoever set it" do
    prepared = mira(6)
    automate
    travel(1.minute)
    give_back(prepared)
    shop.stock!("mira", 6)
    automate
    expect(written).to eq([ [ 6, 2 ] ])
    expect(variant).not_to be_managed
  end

  it "starts clean when the stock is taken over again: what was before counts no more" do
    prepared = mira(6, own: 1)
    automate
    travel(1.minute)
    give_back(prepared)
    automate
    expect(shop.stock_of("mira")).to eq(6)
    read_waiting
    travel(1.minute)
    take_over(prepared, own: { "mira" => 4 })

    expect(variant).to have_attributes(offered: 6, purchased: 4, had_at_take_over: 6)
    expect(ShopVariant.ledger([ variant.id ])).to eq(variant.id => { purchased: 4, offered: 6 })
    automate
    expect(shop.stock_of("mira")).to eq(4)
  end

  it "takes no purchase and no discount meanwhile, and waits for a discount that is still open" do
    prepared = mira(6)
    automate
    travel(1.minute)
    decisions = -> { Imports::Decisions.new(prepared.reload, by: "owner@example.com") }
    decisions.call.set_discount(variant, amount: 5)
    expect { give_back(prepared) }.to raise_error(Imports::Error, /has a discount. End it first/)
    decisions.call.end_discount(variant)
    give_back(prepared)
    expect { decisions.call.record_purchase(variant, quantity: 1, purchased_on: Date.current) }.to raise_error(Imports::Error, /being given back/)
    expect { decisions.call.set_discount(variant, amount: 5) }.to raise_error(Imports::Error, /being given back/)
    expect(give_back(prepared)).to be(false)
  end

  # What the ledger cannot explain is said, not hidden: a sale behind such a number is not seen.
  it "counts a kept variant whose number somebody else raised, and none that is being given back or is the shop's" do
    prepared = mira(2)
    count = -> { Stock::Status.counts.fetch("raised_elsewhere") }
    mail = lambda do
      content = Reports::Daily::Content.new(period_start: 1.day.ago, period_end: Time.current).call
      content.dig("stock", "counts", "raised_elsewhere")
    end
    shop.sell("mira")
    Stock::Reconciliation.new(client: shopify_client).call
    expect(count.call).to eq(0)
    shop.stock!("mira", 3)
    Stock::Reconciliation.new(client: shopify_client).call
    expect([ count.call, mail.call ]).to eq([ 1, 1 ])
    variant.update!(giving_back_since: Time.current, giving_back_by: "owner@example.com")
    expect(count.call).to eq(0)
    variant.update!(giving_back_since: nil, giving_back_by: nil)
    give_back(prepared)
    expect(count.call).to eq(0)
  end

  it "is not for a product the app created" do
    created = stocked_product(origin: "created", managed: true)
    expect { give_back(created) }.to raise_error(Imports::Error, /created this product/)
    expect(created.shop_variants.sole).to be_managed
  end
end
