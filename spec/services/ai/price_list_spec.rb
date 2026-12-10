require "rails_helper"

RSpec.describe Ai::PriceList do
  def price_file(entries)
    file = Tempfile.new([ "prices", ".yml" ])
    file.write({ "prices" => entries }.to_yaml)
    file.close
    file.path
  end

  let(:entry) do
    {
      "provider" => "openai", "model" => "gpt-test", "valid_from" => "2026-12-07", "currency" => "USD",
      "input_per_million" => "0.10", "cached_input_per_million" => "0.01", "cache_write_per_million" => "0.125",
      "output_per_million" => "0.50", "source" => "test"
    }
  end

  describe ".sync!" do
    it "loads the versioned price file" do
      created = described_class.sync!

      expect(created.map(&:model)).to include("gpt-6-luna", "gpt-6.1-terra", "gpt-6.2-sol", "gpt-6.2-astra")
      expect(AiModelPrice.find_by!(model: "gpt-6-luna")).to have_attributes(
        provider: "openai", currency: "USD", valid_from: Date.new(2026, 12, 7),
        input_per_million: BigDecimal("0.10"), cached_input_per_million: BigDecimal("0.01"),
        cache_write_per_million: BigDecimal("0.125"), output_per_million: BigDecimal("0.50")
      )
    end

    it "adds nothing the second time" do
      described_class.sync!

      expect { expect(described_class.sync!).to be_empty }.not_to change(AiModelPrice, :count)
    end

    it "never rewrites a price that is already in the table" do
      described_class.sync!(price_file([ entry ]))

      described_class.sync!(price_file([ entry.merge("input_per_million" => "9.99") ]))

      expect(AiModelPrice.find_by!(model: "gpt-test").input_per_million).to eq(BigDecimal("0.10"))
    end

    it "adds a later price as a new row" do
      described_class.sync!(price_file([ entry ]))

      described_class.sync!(price_file([ entry, entry.merge("valid_from" => "2027-02-01", "input_per_million" => "0.20") ]))

      expect(AiModelPrice.where(model: "gpt-test").order(:valid_from).pluck(:input_per_million)).to eq([ BigDecimal("0.10"), BigDecimal("0.20") ])
    end
  end

  describe ".price_for!" do
    before do
      create(:ai_model_price, model: "gpt-test", valid_from: Date.new(2026, 12, 7), input_per_million: "0.10")
      create(:ai_model_price, model: "gpt-test", valid_from: Date.new(2027, 2, 1), input_per_million: "0.20")
    end

    it "returns the price valid on the day" do
      expect(described_class.price_for!("openai", "gpt-test", on: Date.new(2027, 1, 31)).input_per_million).to eq(BigDecimal("0.10"))
      expect(described_class.price_for!("openai", "gpt-test", on: Date.new(2027, 2, 1)).input_per_million).to eq(BigDecimal("0.20"))
    end

    it "refuses a model without a price" do
      expect { described_class.price_for!("openai", "gpt-unknown") }
        .to raise_error(Ai::UnknownPriceError, /No price is known for openai model "gpt-unknown".*config\/ai_model_prices\.yml/)
    end

    it "refuses a day before the first known price" do
      expect { described_class.price_for!("openai", "gpt-test", on: Date.new(2026, 12, 6)) }.to raise_error(Ai::UnknownPriceError)
    end
  end

  # What a person may choose for the descriptions (#42).
  describe ".current" do
    it "lists every model of the provider with a price for the day, each with the price of that day, by name" do
      create(:ai_model_price, model: "gpt-test", valid_from: Date.new(2026, 12, 7), input_per_million: "0.10")
      create(:ai_model_price, model: "gpt-test", valid_from: Date.new(2027, 2, 1), input_per_million: "0.20")
      create(:ai_model_price, model: "gpt-6.2-sol", valid_from: Date.new(2026, 12, 7), input_per_million: "2.00")
      create(:ai_model_price, model: "gpt-6-luna", valid_from: Date.new(2026, 12, 7), input_per_million: "0.10")
      create(:ai_model_price, model: "gpt-later", valid_from: Date.new(2027, 3, 1))
      create(:ai_model_price, provider: "other", model: "elsewhere", valid_from: Date.new(2026, 12, 7))

      on = ->(day) { described_class.current(on: day).map { |price| [ price.model, price.input_per_million.to_s("F") ] } }
      expect(on.call(Date.new(2027, 1, 31))).to eq([ %w[gpt-6-luna 0.1], %w[gpt-6.2-sol 2.0], %w[gpt-test 0.1] ])
      expect(on.call(Date.new(2027, 2, 1))).to eq([ %w[gpt-6-luna 0.1], %w[gpt-6.2-sol 2.0], %w[gpt-test 0.2] ])
      expect(on.call(Date.new(2027, 3, 1)).map(&:first)).to eq(%w[gpt-6-luna gpt-6.2-sol gpt-later gpt-test])
      expect(on.call(Date.new(2026, 12, 6))).to eq([])
    end
  end
end
