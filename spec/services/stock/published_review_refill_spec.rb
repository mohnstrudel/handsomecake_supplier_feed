require "rails_helper"

# A product that is active in the shop is refilled although its review is
# open (owner, 2026-12-30, #182), and nothing else of it is written. Against
# the stand-in shop.
RSpec.describe "The refill of a published product in review" do
  let(:supplier) { create(:fnc_supplier) }
  let(:prepared) { waiting_products({ "Mira" => { "mira" => 2 } }, supplier: supplier).values.sole }

  attr_reader :shop

  around { |example| travel_to(Time.utc(2026, 12, 16, 9, 30)) { with_env(TakeInHelpers::SHOP_ENV) { example.run } } }

  before do
    store_rate
    prepared
    read_waiting
    take_over(prepared)
    # As if the import had created it, and a later run found something to look at.
    prepared.shop_product.update!(origin: "created")
    prepared.update!(hold: nil, state: "review", eligibility: "manual_review", review_reasons: [ { "code" => "model_concerns" } ])
    looked("ACTIVE")
    travel(1.minute)
    shop.sell("mira", 2)
  end

  # A push that read the product's status in the shop.
  def looked(status)
    prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "complete", started_by: Imports::Automation::BY,
                                 shopify_product_id: prepared.shop_product.shopify_product_id, product_status: status, finished_at: Time.current)
  end

  def read_ok = ->(ids) { Product.where(id: ids).update_all(last_scraped_at: Time.current) && [] }
  def plan = Shopify::ProductPlan.call(prepared.reload)
  def codes(push) = push.problems.map { |problem| problem["code"] }

  # What this product lacks of a whole preparation blocks its plan too; here the review alone is asked about.
  def review_alone
    allow(Shopify::ProductPlan).to receive(:call).and_wrap_original do |original, *arguments, **options|
      built = original.call(*arguments, **options)
      built.with(problems: built.problems.select { |problem| %w[review_open not_ready on_hold references_outdated].include?(problem.code) })
    end
  end

  def automate
    allow(Shopify::Maintenance).to receive(:read_listings, &read_ok)
    with_env(stock_released) { Imports::Automation::Run.new(workspaces: import_workspaces).call.run }
  end

  it "is written by the scheduled run" do
    review_alone
    automate

    expect(shop.stock_of("mira")).to eq(2)
    expect(shop.mutations.map(&:first)).to eq([ "SetStock" ])
  end

  it "is written by a person's run, which says that nothing else is" do
    review_alone
    push = maintain(prepared, reader: read_ok)

    expect(push.status).to eq("done")
    expect(codes(push)).to eq([ "review_open" ])
    expect(shop.mutations.map(&:first)).to eq([ "SetStock" ])
  end

  it "passes the open review alone: whatever else blocks the plan holds it back" do
    expect(plan.blockers.map(&:code)).to include("review_open")
    expect(plan.blockers.map(&:code)).not_to include("not_ready")
    others = plan.blockers.reject { |problem| problem.code == "review_open" }

    expect(plan.with(problems: plan.problems - others)).to have_attributes(blocked?: true, refills?: true)
    expect(plan.with(problems: plan.problems - others + [ Shopify::ProductPlan::Problem.new(code: "similar_in_shop", detail: "", blocks: true) ]).refills?).to be(false)
  end

  it "waits for a draft, a product the shop no longer has active, one that failed or waits, and one a person holds" do
    review_alone
    changes = {
      "a draft" => -> { looked("DRAFT") }, "archived" => -> { looked("ARCHIVED") }, "failed" => -> { prepared.update!(state: "failed") },
      "waiting" => -> { prepared.update!(state: "waiting") }, "paused" => -> { prepared.update!(hold: "paused") },
      "excluded" => -> { prepared.update!(state: "excluded", eligibility: "excluded") }, "old entries" => -> { ShopReference.update_all(read_at: 1.year.ago) }
    }
    changes.each do |name, change|
      ApplicationRecord.transaction do
        change.call
        expect(plan.refills?).to be(false), name
        with_env(stock_released) { expect(Imports::Automation::MaintenanceCheck.new.due).to be_empty, name }
        raise ActiveRecord::Rollback
      end
      prepared.reload
    end
  end
end
