require "rails_helper"

RSpec.describe Ai::Budget do
  let(:attributes) do
    { provider: "openai", model: "gpt-6-luna", purpose: "content_review", prompt_version: "1", fingerprint: Digest::SHA256.hexdigest("x") }
  end
  let(:product) { create(:product) }

  def budget(daily: "3", monthly: "30", per_product: "0.50")
    described_class.new(daily: BigDecimal(daily), monthly: BigDecimal(monthly), per_product: BigDecimal(per_product))
  end

  def reserve(budget, cost, **options)
    budget.reserve!(attributes, cost: BigDecimal(cost), **options)
  end

  around { |example| travel_to(Time.zone.parse("2026-12-15 12:00:00 UTC")) { example.run } }

  it "reserves the amount before the call is sent" do
    record = reserve(budget, "0.02", product: product, run_key: "run-1")

    expect(record).to be_persisted
    expect(record).to have_attributes(
      status: "reserved", reserved_cost: BigDecimal("0.02"), estimated_cost: nil, product: product, run_key: "run-1",
      started_at: Time.current, model: "gpt-6-luna"
    )
  end

  it "refuses a call that would exceed the daily budget, and writes nothing" do
    create(:ai_request, estimated_cost: "2.99")

    expect { reserve(budget, "0.02") }
      .to raise_error(Ai::BudgetExceededError, /daily AI budget is used up: 2\.9900 of 3\.0000 USD.*AI_DAILY_BUDGET_USD.*up to 0\.0200 USD, was not sent/)
    expect(AiRequest.count).to eq(1)
  end

  it "allows a call that fits exactly" do
    create(:ai_request, estimated_cost: "2.98")

    expect(reserve(budget, "0.02")).to be_persisted
  end

  it "names the limit that stopped the call" do
    create(:ai_request, estimated_cost: "1", started_at: 3.days.ago)

    error = begin
      reserve(budget(monthly: "1"), "0.02")
    rescue Ai::BudgetExceededError => e
      e
    end

    expect(error.limit).to eq(:monthly)
    expect(error.message).to include("AI_MONTHLY_BUDGET_USD")
  end

  it "counts running reservations of other calls, so that parallel jobs cannot spend the same money" do
    create(:ai_request, :reserved, reserved_cost: "2.99")

    expect { reserve(budget, "0.02") }.to raise_error(Ai::BudgetExceededError)
  end

  it "counts a finished call with what it cost, not with what was reserved for it" do
    create(:ai_request, reserved_cost: "2.99", estimated_cost: "0.01")

    expect(reserve(budget, "0.02")).to be_persisted
  end

  it "releases a reservation whose process died" do
    stale = create(:ai_request, :reserved, reserved_cost: "2.99", started_at: 16.minutes.ago)

    expect(reserve(budget, "0.02")).to be_persisted
    expect(stale.reload).to have_attributes(status: "failed", finished_at: Time.current)
    expect(stale.error["message"]).to include("reservation was released")
  end

  it "does not charge calls answered from the cache" do
    create_list(:ai_request, 3, status: "cached", estimated_cost: 0)

    expect(reserve(budget(daily: "0.02"), "0.02")).to be_persisted
  end

  it "allows nothing with a budget of zero" do
    expect { reserve(budget(daily: "0"), "0.00000001") }.to raise_error(Ai::BudgetExceededError)
  end

  describe "the day and the month" do
    it "begin at midnight in the shop's time zone, not in UTC" do
      # 23:30 UTC on the 14th is 00:30 on the 15th in Berlin: today.
      create(:ai_request, estimated_cost: "2.99", started_at: Time.utc(2026, 12, 14, 23, 30))
      expect { reserve(budget, "0.02") }.to raise_error(Ai::BudgetExceededError)

      AiRequest.delete_all
      # 22:30 UTC on the 14th is 23:30 on the 14th in Berlin: yesterday.
      create(:ai_request, estimated_cost: "2.99", started_at: Time.utc(2026, 12, 14, 22, 30))
      expect(reserve(budget, "0.02")).to be_persisted
    end

    it "start the month's budget afresh on the first" do
      create(:ai_request, estimated_cost: "29.99", started_at: Time.utc(2026, 11, 30, 22, 0))

      expect(reserve(budget, "0.02")).to be_persisted
    end
  end

  describe "the limit per product" do
    it "stops work on a product that has already cost its share" do
      create(:ai_request, product: product, estimated_cost: "0.49", started_at: 10.days.ago)

      expect { reserve(budget, "0.02", product: product) }
        .to raise_error(Ai::BudgetExceededError, /AI budget for this product is used up.*AI_MAX_COST_PER_PRODUCT_USD/)
    end

    it "does not hold one product's cost against another, or against a call without a product" do
      create(:ai_request, product: product, estimated_cost: "0.49")

      expect(reserve(budget, "0.02", product: create(:product))).to be_persisted
      expect(reserve(budget, "0.02")).to be_persisted
    end

    it "forgets what a product cost more than 30 days ago" do
      create(:ai_request, product: product, estimated_cost: "0.49", started_at: 31.days.ago)

      expect(reserve(budget, "0.02", product: product)).to be_persisted
    end
  end

  describe "the cap of a run" do
    it "stops the run that reached it and no other" do
      create(:ai_request, run_key: "benchmark-1", estimated_cost: "0.99", started_at: 2.days.ago)

      expect { reserve(budget, "0.02", run_key: "benchmark-1", run_limit: BigDecimal("1")) }
        .to raise_error(Ai::BudgetExceededError, /cost cap of this run is used up: 0\.9900 of 1\.0000 USD/)
      expect(reserve(budget, "0.02", run_key: "benchmark-2", run_limit: BigDecimal("1"))).to be_persisted
    end

    it "does not apply without a limit" do
      create(:ai_request, run_key: "import-1", estimated_cost: "2")

      expect(reserve(budget, "0.02", run_key: "import-1")).to be_persisted
    end
  end

  describe "#summary" do
    it "reports what the day and the month have used" do
      create(:ai_request, estimated_cost: "0.25")
      create(:ai_request, :reserved, reserved_cost: "0.05")
      create(:ai_request, estimated_cost: "1.50", started_at: 5.days.ago)

      expect(budget.summary).to eq(
        day: { spent: BigDecimal("0.30"), limit: BigDecimal("3") },
        month: { spent: BigDecimal("1.80"), limit: BigDecimal("30") }
      )
    end
  end

  describe "#spent_on" do
    it "is what one whole day in the business time zone used, reservations included" do
      # 2026-12-14 in Europe/Berlin runs from 23:00 UTC the day before to 23:00 UTC.
      create(:ai_request, estimated_cost: "0.40", started_at: Time.utc(2026, 12, 13, 23, 0))
      create(:ai_request, :reserved, reserved_cost: "0.05", started_at: Time.utc(2026, 12, 14, 22, 59, 59))
      create(:ai_request, estimated_cost: "1.00", started_at: Time.utc(2026, 12, 13, 22, 59, 59))
      create(:ai_request, estimated_cost: "2.00", started_at: Time.utc(2026, 12, 14, 23, 0))

      expect(budget.spent_on(Date.new(2026, 12, 14))).to eq(BigDecimal("0.45"))
      expect(budget.spent_on(Date.new(2026, 12, 13))).to eq(BigDecimal("1.00"))
      expect(budget.spent_on(Date.new(2026, 12, 15))).to eq(BigDecimal("2.00"))
    end
  end
end
