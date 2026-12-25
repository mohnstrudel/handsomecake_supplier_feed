require "rails_helper"

# A product taken in for its stock follows the same stock rule as one the
# import created, refills included (owner, 2026-12-24, #51), and what
# still holds a refill of it back. Against the stand-in shop.
RSpec.describe "The refill of a product taken in for its stock" do
  let(:supplier) { create(:fnc_supplier) }
  let(:prepared) { waiting_products({ "Mira" => { "mira" => 2 } }, supplier: supplier).values.sole }

  attr_reader :shop

  around { |example| travel_to(Time.utc(2026, 12, 16, 9, 30)) { with_env(TakeInHelpers::SHOP_ENV) { example.run } } }

  before do
    prepared
    read_waiting
    take_over(prepared)
    travel(1.minute)
    shop.sell("mira", 2)
  end

  def listing = prepared.supplier_product
  def read_ok = ->(ids) { Product.where(id: ids).update_all(last_scraped_at: Time.current) && [] }
  def codes(push) = push.problems.map { |problem| problem["code"] }

  def automate(answer = read_ok)
    allow(Shopify::Maintenance).to receive(:read_listings, &answer)
    with_env(stock_released) { Imports::Automation::Run.new(workspaces: import_workspaces).call.run }
  end

  it "is written by a person's run and nothing else is, though the hold blocks the plan" do
    plan = Shopify::ProductPlan.call(prepared.reload)
    expect(plan).to have_attributes(blocked?: true, refills?: true)
    expect(plan.blockers.map(&:code)).to eq([ "stock_only" ])

    push = maintain(prepared, reader: read_ok)
    expect(push.status).to eq("done")
    expect(codes(push)).to eq([])
    expect(shop.mutations.map(&:first)).to eq([ "SetStock" ])
    expect(shop.stock_of("mira")).to eq(2)
  end

  it "is written by the scheduled run" do
    run = automate
    expect(run.number(:listings_read)).to eq(1)
    expect(shop.stock_of("mira")).to eq(2)
    expect(variant_of("mira").stock_entries.last).to have_attributes(reason: "refill", recorded_by: Imports::Automation::BY)
  end

  it "waits where the listing could not be read" do
    failing = ->(ids) { Product.where(id: ids).update_all(last_error: { "class" => "Timeout" }) && [] }
    push = maintain(prepared, reader: failing)
    expect(codes(push)).to eq([ "supplier_unknown" ])
    automate(failing)
    expect(shop.mutations).to be_empty
  end

  it "waits where the shop's entries are too old, or another hold keeps the product back" do
    { "references" => -> { ShopReference.update_all(read_at: 1.year.ago) }, "paused" => -> { prepared.reload.update!(hold: "paused") }, "excluded" => -> { prepared.reload.update!(hold: "excluded") } }.each do |name, change|
      ApplicationRecord.transaction do
        change.call
        expect(Shopify::ProductPlan.call(prepared.reload).refills?).to be(false), name
        with_env(stock_released) { expect(Imports::Automation::MaintenanceCheck.new.due).to be_empty }
        raise ActiveRecord::Rollback
      end
    end
  end

  it "lets no price, cost, warehouse location or activation through with it" do
    prepared.shop_product.update!(origin: "created")
    prepared.update!(warehouse_location: Imports::WarehouseLocation::WAREHOUSE_CHINA)
    maintain(prepared, reader: read_ok)
    expect(shop.mutations.map(&:first)).to eq([ "SetStock" ])
    Shopify::Push.new(by: "owner@example.com", client: shopify_client(allow_mutations: true), seal: Seal::Client.new(token: nil), write: true, activate: true).call(prepared.reload)
    Shopify::Push.new(by: "owner@example.com", client: shopify_client(allow_mutations: true), seal: Seal::Client.new(token: nil), write: true).call(prepared.reload)
    expect(shop.mutations.map(&:first)).to eq([ "SetStock" ])
  end
end
