require "rails_helper"

RSpec.describe Ai::Cost do
  let(:luna) { build(:ai_model_price) }
  let(:terra) { build(:ai_model_price, model: "gpt-6.1-terra", input_per_million: "1.00", cached_input_per_million: "0.05", cache_write_per_million: "1.25", output_per_million: "5.00") }

  def usage(**counts) = Ai::Usage.from_counts(**counts)

  describe ".for_usage" do
    it "prices input and output per million tokens" do
      expect(described_class.for_usage(luna, usage(input: 3_000, output: 400))).to eq(BigDecimal("0.0005"))
      expect(described_class.for_usage(terra, usage(input: 3_000, output: 400))).to eq(BigDecimal("0.005"))
    end

    it "is a BigDecimal and keeps amounts far below a cent" do
      cost = described_class.for_usage(luna, usage(input: 7, output: 1))

      expect(cost).to be_a(BigDecimal)
      expect(cost).to eq(BigDecimal("0.0000012"))
    end

    it "bills cached and cache-written input at their own rates, not on top of the input rate" do
      # 12,000 input tokens, of which 4,000 read from and 7,000 written to the cache: 1,000 plain.
      cost = described_class.for_usage(terra, usage(input: 12_000, cached: 4_000, cache_write: 7_000, output: 0))

      expect(cost).to eq(BigDecimal("0.001") + BigDecimal("0.0002") + BigDecimal("0.00875"))
    end

    it "does not bill reasoning tokens a second time: they are part of the output count" do
      with_reasoning = described_class.for_usage(luna, usage(input: 100, output: 1_186, reasoning: 1_024))
      without = described_class.for_usage(luna, usage(input: 100, output: 1_186))

      expect(with_reasoning).to eq(without)
    end

    it "never goes negative when the details exceed the total" do
      expect(described_class.for_usage(luna, usage(input: 100, cached: 500, output: 0))).to eq(BigDecimal("0.000005"))
    end
  end

  describe ".worst_case" do
    it "assumes the dearest input rate and a full-length answer, rounded up" do
      cost = described_class.worst_case(luna, input_tokens: 3_001, max_output_tokens: 4_000)

      # 3,001 x 0.125 + 4,000 x 0.50 = 2,375.125 per million
      expect(cost).to eq(BigDecimal("0.00237513"))
    end

    it "is never below what the same usage costs" do
      spent = described_class.for_usage(terra, usage(input: 3_000, cache_write: 3_000, output: 4_000))

      expect(described_class.worst_case(terra, input_tokens: 3_000, max_output_tokens: 4_000)).to be >= spent
    end
  end

  describe ".format" do
    it "writes an amount with fixed decimals" do
      expect(described_class.format(BigDecimal("3"))).to eq("3.0000")
      expect(described_class.format(BigDecimal("0.00237513"))).to eq("0.0024")
      expect(described_class.format(BigDecimal("0.00237513"), 6)).to eq("0.002375")
      expect(described_class.format(BigDecimal("12.5"), 2)).to eq("12.50")
    end
  end
end
