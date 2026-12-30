require "rails_helper"

# How much of the limits of the business day the scheduled run used (#111):
# the dashboard and the page of the scheduled runs read it. From the
# database and the settings alone.
RSpec.describe Admin::AutomationNumbers do
  let(:now) { Time.utc(2026, 12, 18, 11, 0) }
  let(:numbers) { described_class.new }
  let(:run) { ImportRun.create!(stage: "activate", status: "done", trigger: "scheduler", started_at: now, finished_at: now, batch_limit: 10) }

  around { |example| travel_to(now) { example.run } }

  def attempt(model, started_at: now - 1.hour, **attributes)
    prepared = create(:prepared_product)
    preview = prepared.shop_pushes.create!(dry_run: true, status: "planned", started_by: Imports::Automation::BY, finished_at: started_at)
    model.create!(prepared_product: prepared, import_run: run, preview: preview, status: "done", shop_domain: ShopifyHelpers::SHOP, started_at: started_at, finished_at: started_at, **attributes)
  end

  def stock_write(**attributes) = attempt(ScheduledMaintenance, lowers: true, cuts_to_zero: false, **attributes)

  it "counts today's attempts of each kind against the limits in force" do
    2.times { attempt(ScheduledDraft) }
    attempt(ScheduledActivation)
    3.times { stock_write }

    with_environment("IMPORT_AUTOMATION_DRAFTS_PER_DAY" => "2", "IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY" => "4", "IMPORT_AUTOMATION_STOCK_PER_DAY" => "30") do
      expect(numbers.limits.map { |limit| [ limit.kind, limit.used, limit.limit, limit.used_up? ] }).to eq([ [ :drafts, 2, 2, true ], [ :activations, 1, 4, false ], [ :stock, 3, 30, false ], [ :prices, 0, 30, false ] ])
    end
  end

  it "counts the business day, not the UTC day" do
    attempt(ScheduledDraft, started_at: Time.utc(2026, 12, 17, 23, 5))
    attempt(ScheduledDraft, started_at: Time.utc(2026, 12, 17, 22, 55))

    expect(numbers.drafts.used).to eq(1)
  end

  it "leaves a cut to 0 out of the stock's limit, and has it among the writes of the day" do
    stock_write
    stock_write(cuts_to_zero: true)

    expect(numbers.stock.used).to eq(1)
    expect(numbers.stock_attempts.count).to eq(2)
  end

  it "says which limits are in force: those of what the stage and the switch release" do
    released = lambda do |stage, stock, prices = "false"|
      with_environment("IMPORT_AUTOMATION" => stage, "IMPORT_AUTOMATION_STOCK" => stock, "IMPORT_AUTOMATION_PRICES" => prices) { described_class.new.limits.map(&:released?) }
    end

    expect(released.call("off", "true")).to eq([ false, false, false, false ])
    expect(released.call("dry_run", "false", "true")).to eq([ false, false, false, false ])
    expect(released.call("dry_run", "true")).to eq([ false, false, true, false ])
    expect(released.call("dry_run", "true", "true")).to eq([ false, false, true, true ])
    expect(released.call("drafts", "false")).to eq([ true, false, false, false ])
    expect(released.call("activate", "true")).to eq([ true, true, true, false ])
  end

  it "counts the prices apart from the stock, and leaves the end of a discount out of their limit" do
    stock_write
    attempt(ScheduledMaintenance, lowers: false, prices_only: true)
    attempt(ScheduledMaintenance, lowers: false, prices_only: true, ends_discount: true)

    expect([ numbers.stock.used, numbers.stock_attempts.count ]).to eq([ 1, 1 ])
    expect([ numbers.prices.used, numbers.price_attempts.count ]).to eq([ 1, 2 ])
  end

  it "says that the stock writes of the day ended once as many as the rule takes were left in doubt" do
    allow(ScheduledMaintenance).to receive(:doubts_on).with(Date.new(2026, 12, 18)).and_return(Imports::Automation::Maintenances::DOUBTS_A_DAY - 1, Imports::Automation::Maintenances::DOUBTS_A_DAY)

    expect(numbers.stock_ended?).to be(false)
    expect(described_class.new.stock_ended?).to be(true)
  end
end
