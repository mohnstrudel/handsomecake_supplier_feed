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

  # The dashboard's chart (docs/AI.md, "Where the costs are shown"): the
  # days of the budget's zone, counted as the daily limit counts them.
  describe "#daily" do
    def days_at(now, days = 7) = budget.daily(days, now)
    def by_date(days) = days.index_by(&:date)

    it "gives one day per day, oldest first, the last being the business day" do
      create(:ai_request, estimated_cost: "0.01", started_at: 40.days.ago)

      expect(days_at(Time.current).map(&:date)).to eq((Date.new(2026, 12, 9)..Date.new(2026, 12, 15)).to_a)
      expect(days_at(Time.current, 30).map(&:date)).to eq((Date.new(2026, 11, 16)..Date.new(2026, 12, 15)).to_a)
      # 23:30 UTC is the next day in Europe/Berlin.
      expect(days_at(Time.utc(2026, 12, 15, 23, 30)).last.date).to eq(Date.new(2026, 12, 16))
    end

    it "counts each day as the daily limit does: a call at 23:30 UTC belongs to the next day, a reservation counts, a cached answer costs nothing" do
      create(:ai_request, estimated_cost: "0.01", started_at: 40.days.ago)
      create(:ai_request, estimated_cost: "0.40", started_at: Time.utc(2026, 12, 13, 23, 30))
      create(:ai_request, estimated_cost: "0.10", status: "refused", started_at: Time.utc(2026, 12, 14, 9, 0))
      create(:ai_request, :reserved, reserved_cost: "0.05", started_at: Time.utc(2026, 12, 14, 22, 59, 59))
      create(:ai_request, status: "cached", estimated_cost: "0", cost_basis: "none", started_at: Time.utc(2026, 12, 14, 10, 0))
      create(:ai_request, estimated_cost: "1.00", started_at: Time.utc(2026, 12, 13, 22, 59, 59))
      create(:ai_request, estimated_cost: "2.00", status: "failed", started_at: Time.utc(2026, 12, 14, 23, 0))

      days = by_date(days_at(Time.current))

      days.each_value { |day| expect(day.cost).to eq(budget.spent_on(day.date)), day.date.to_s }
      expect(days[Date.new(2026, 12, 14)]).to have_attributes(cost: BigDecimal("0.55"), paid: 2, cached: 1, recorded: true)
      expect(days[Date.new(2026, 12, 13)]).to have_attributes(cost: BigDecimal("1.00"), paid: 1, cached: 0)
      expect(days[Date.new(2026, 12, 15)]).to have_attributes(cost: BigDecimal("2.00"), paid: 1, cached: 0)
    end

    # The night of 2026-10-25 has 25 hours in Europe/Berlin, that of 2027-03-28 has 23.
    {
      "the clocks go back" => [ Time.utc(2026, 10, 27, 12), [ Time.utc(2026, 10, 24, 21, 59, 59), Time.utc(2026, 10, 24, 22, 0), Time.utc(2026, 10, 25, 22, 59, 59), Time.utc(2026, 10, 25, 23, 0) ] ],
      "the clocks go forward" => [ Time.utc(2027, 3, 30, 12), [ Time.utc(2027, 3, 27, 22, 59, 59), Time.utc(2027, 3, 27, 23, 0), Time.utc(2027, 3, 28, 21, 59, 59), Time.utc(2027, 3, 28, 22, 0) ] ]
    }.each do |change, (now, calls)|
      it "keeps the days of the zone where #{change}" do
        create(:ai_request, status: "cached", estimated_cost: "0", cost_basis: "none", started_at: now - 40.days)
        calls.each_with_index { |at, index| create(:ai_request, estimated_cost: BigDecimal("0.01") * (10**index), started_at: at) }

        days = days_at(now)

        expect(days.filter_map(&:cost).sum).to eq(BigDecimal("11.11"))
        days.each { |day| expect(day.cost).to eq(budget.spent_on(day.date)), day.date.to_s }
        expect(days.map { |day| day.cost.to_s("F") }).to eq(%w[0.0 0.0 0.0 0.01 1.1 10.0 0.0])
      end
    end

    it "sums to the month's spending where the thirty days are the month" do
      now = Time.utc(2026, 11, 30, 18, 0)
      create(:ai_request, estimated_cost: "0.31", started_at: Time.utc(2026, 10, 31, 23, 0))
      create(:ai_request, estimated_cost: "0.12", started_at: Time.utc(2026, 11, 14, 8, 0))
      create(:ai_request, :reserved, reserved_cost: "0.07", started_at: Time.utc(2026, 11, 30, 17, 59))
      create(:ai_request, estimated_cost: "5.00", started_at: Time.utc(2026, 10, 31, 22, 59))

      days = budget.daily(30, now)

      expect(days.first.date).to eq(Date.new(2026, 11, 1))
      expect(days.filter_map(&:cost).sum).to eq(budget.summary(now)[:month][:spent]).and eq(BigDecimal("0.50"))
    end

    it "says of a day before the first recorded call that it has no record, which is not 0" do
      expect(days_at(Time.current)).to all(have_attributes(cost: nil, paid: nil, cached: nil, recorded: false))

      create(:ai_request, estimated_cost: "0.02", started_at: Time.utc(2026, 12, 12, 10, 0))
      days = by_date(days_at(Time.current))

      expect(days.values_at(Date.new(2026, 12, 9), Date.new(2026, 12, 10), Date.new(2026, 12, 11))).to all(have_attributes(cost: nil, recorded: false))
      expect(days[Date.new(2026, 12, 12)]).to have_attributes(cost: BigDecimal("0.02"), paid: 1, cached: 0, recorded: true)
    end

    # The first day with a record is the day of the first call in the budget's zone, as the days themselves are
    # counted. Taken in UTC, the first call ever at 23:30 UTC (00:30 in Berlin, the next day) would make its UTC day a
    # recorded day on which nothing was spent: "0.0000 USD, 0 paid calls" for a day nobody recorded anything on.
    it "takes the first recorded day in the budget's zone: the UTC day of a first call at 23:30 UTC has no record" do
      create(:ai_request, estimated_cost: "0.02", started_at: Time.utc(2026, 12, 13, 23, 30))

      days = by_date(days_at(Time.current))

      expect(days[Date.new(2026, 12, 13)]).to have_attributes(cost: nil, paid: nil, cached: nil, recorded: false)
      expect(days[Date.new(2026, 12, 14)]).to have_attributes(cost: BigDecimal("0.02"), paid: 1, cached: 0, recorded: true)
      expect(days[Date.new(2026, 12, 15)]).to have_attributes(cost: BigDecimal("0"), paid: 0, cached: 0, recorded: true)
      expect(days.values.select(&:recorded).map(&:date)).to eq([ Date.new(2026, 12, 14), Date.new(2026, 12, 15) ])
    end

    # West of UTC it is the other way round: a first call at 02:00 UTC is a call of the evening before, and that day
    # keeps its cost.
    it "takes the first recorded day in a zone west of UTC too: a first call at 02:00 UTC belongs to the day before, with its cost" do
      create(:ai_request, estimated_cost: "0.02", started_at: Time.utc(2026, 12, 14, 2, 0))
      western = described_class.new(daily: BigDecimal("3"), monthly: BigDecimal("30"), per_product: BigDecimal("0.50"), zone: ActiveSupport::TimeZone["America/New_York"])

      days = by_date(western.daily(7, Time.current))

      expect(days[Date.new(2026, 12, 12)]).to have_attributes(cost: nil, recorded: false)
      expect(days[Date.new(2026, 12, 13)]).to have_attributes(cost: BigDecimal("0.02"), paid: 1, cached: 0, recorded: true)
      expect(days[Date.new(2026, 12, 14)]).to have_attributes(cost: BigDecimal("0"), paid: 0, recorded: true)
    end

    it "takes a day without a row after the first call for a day on which no model was asked" do
      create(:ai_request, estimated_cost: "0.02", started_at: Time.utc(2026, 12, 10, 10, 0))
      create(:ai_request, estimated_cost: "0.03", started_at: Time.utc(2026, 12, 14, 10, 0))

      gap = by_date(days_at(Time.current)).values_at(Date.new(2026, 12, 11), Date.new(2026, 12, 12), Date.new(2026, 12, 13))

      expect(gap).to all(have_attributes(cost: BigDecimal("0"), paid: 0, cached: 0, recorded: true))
    end

    it "reads seven days and thirty days in two queries each" do
      create_list(:ai_request, 5, started_at: 3.days.ago)
      create_list(:ai_request, 5, started_at: 20.days.ago)

      # Built before the count: the zone is a setting, read once a request.
      reader = budget

      expect(count_queries { reader.daily(7) }).to eq(2)
      expect(count_queries { reader.daily(30) }).to eq(2)
    end

    it "knows the two periods of the dashboard and no other" do
      expect { budget.daily(8) }.to raise_error(ArgumentError, /7 or 30 days, not 8/)
      expect { budget.daily("7") }.to raise_error(ArgumentError)
    end

    it "keeps every cost a BigDecimal" do
      create(:ai_request, estimated_cost: "0.1412", started_at: 2.days.ago)
      create(:ai_request, :reserved, reserved_cost: "0.05", started_at: 10.days.ago)

      expect(budget.daily(7).map(&:cost)).to all(be_a(BigDecimal))
    end
  end
end
