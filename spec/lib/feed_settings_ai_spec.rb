require "rails_helper"

RSpec.describe FeedSettings do
  describe "model API settings" do
    it "calls no model without a key" do
      expect(described_class.openai_api_key).to be_nil
      expect(described_class).not_to be_ai_configured
    end

    it "takes the key from the environment" do
      with_env("OPENAI_API_KEY" => "  sk-test-key  ") do
        expect(described_class.openai_api_key).to eq("sk-test-key")
        expect(described_class).to be_ai_configured
      end
    end

    it "defaults to the cheapest model for all work and a stronger one as fallback" do
      expect(described_class.ai_vision_model).to eq("gpt-6-luna")
      expect(described_class.ai_content_model).to eq("gpt-6-luna")
      expect(described_class.ai_classification_model).to eq("gpt-6-luna")
      expect(described_class.ai_fallback_model).to eq("gpt-6.1-terra")
      expect(described_class.ai_reasoning_effort).to eq("low")
    end

    it "can go without a fallback model" do
      with_env("AI_FALLBACK_MODEL" => "none") { expect(described_class.ai_fallback_model).to be_nil }
    end

    it "ignores a reasoning effort the API does not know" do
      with_env("AI_REASONING_EFFORT" => "extreme") { expect(described_class.ai_reasoning_effort).to eq("low") }
      with_env("AI_REASONING_EFFORT" => "Medium") { expect(described_class.ai_reasoning_effort).to eq("medium") }
    end

    it "bounds the number of retries" do
      with_env("AI_MAX_RETRIES" => "50") { expect(described_class.ai_max_retries).to eq(5) }
      with_env("AI_MAX_RETRIES" => "-1") { expect(described_class.ai_max_retries).to eq(0) }
    end
  end

  describe "budgets" do
    it "are decimals with conservative defaults" do
      expect(described_class.ai_daily_budget_usd).to eq(BigDecimal("3"))
      expect(described_class.ai_monthly_budget_usd).to eq(BigDecimal("30"))
      expect(described_class.ai_max_cost_per_product_usd).to eq(BigDecimal("0.50"))
      expect(described_class.ai_benchmark_max_cost_usd).to eq(BigDecimal("5"))
      expect(described_class.ai_daily_budget_usd).to be_a(BigDecimal)
    end

    it "read the environment exactly, without a detour through Float" do
      with_env("AI_DAILY_BUDGET_USD" => "0.1", "AI_MONTHLY_BUDGET_USD" => "12.345") do
        expect(described_class.ai_daily_budget_usd).to eq(BigDecimal("0.1"))
        expect(described_class.ai_monthly_budget_usd).to eq(BigDecimal("12.345"))
      end
    end

    it "accept zero as 'no paid call at all'" do
      with_env("AI_DAILY_BUDGET_USD" => "0") { expect(described_class.ai_daily_budget_usd).to eq(0) }
    end

    it "fall back to the default for anything that is not a plain amount" do
      %w[-5 unlimited 1e3 3,50].each do |value|
        with_env("AI_DAILY_BUDGET_USD" => value) { expect(described_class.ai_daily_budget_usd).to eq(BigDecimal("3")) }
      end
    end
  end

  describe ".business_time_zone" do
    it "is the shop's time zone" do
      expect(described_class.business_time_zone.name).to eq("Europe/Berlin")
    end

    it "can be set, and survives a name that does not exist" do
      with_env("BUSINESS_TIME_ZONE" => "Europe/Vienna") { expect(described_class.business_time_zone.name).to eq("Europe/Vienna") }
      with_env("BUSINESS_TIME_ZONE" => "Mars/Olympus") { expect(described_class.business_time_zone.name).to eq("Europe/Berlin") }
    end
  end

  # Times are UTC (config.time_zone); a day of the business is the day in
  # the shop's time zone, which begins an hour (winter) or two (summer)
  # before the UTC day.
  describe ".business_day" do
    it "is the day in the shop's time zone, also in the hour in which the UTC day is still the one before" do
      {
        Time.utc(2026, 12, 10, 22, 59) => Date.new(2026, 12, 10), Time.utc(2026, 12, 10, 23, 30) => Date.new(2026, 12, 11),
        Time.utc(2027, 7, 10, 21, 59) => Date.new(2027, 7, 10), Time.utc(2027, 7, 10, 22, 30) => Date.new(2027, 7, 11),
        Time.utc(2026, 12, 31, 23, 30) => Date.new(2027, 1, 1)
      }.each do |now, day|
        travel_to(now) { expect([ now, described_class.business_day ]).to eq([ now, day ]) }
      end
    end

    it "is the day of the moment it is given" do
      expect(described_class.business_day(Time.utc(2026, 12, 10, 23, 30))).to eq(Date.new(2026, 12, 11))
      expect(described_class.business_day(Time.utc(2026, 12, 10, 12, 0).in_time_zone("Pacific/Auckland"))).to eq(Date.new(2026, 12, 10))
    end

    it "follows the configured time zone" do
      with_env("BUSINESS_TIME_ZONE" => "America/New_York") { expect(described_class.business_day(Time.utc(2026, 12, 11, 3, 0))).to eq(Date.new(2026, 12, 10)) }
    end
  end
end
