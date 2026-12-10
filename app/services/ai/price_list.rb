module Ai
  # Model prices: versioned in config/ai_model_prices.yml, kept in the
  # ai_model_prices table. A call needs a price, otherwise neither a
  # reservation nor a cost record could be made for it.
  module PriceList
    FILE = Rails.root.join("config/ai_model_prices.yml")
    RATES = AiModelPrice::RATES.map(&:to_s).freeze

    module_function

    # Adds the entries that are missing. Existing rows are left alone, also
    # when the file says something else: history must not be rewritten.
    # Returns the rows it created.
    def sync!(file = FILE)
      entries(file).filter_map do |entry|
        key = { provider: entry.fetch("provider"), model: entry.fetch("model"), valid_from: Date.iso8601(entry.fetch("valid_from").to_s) }
        next if AiModelPrice.exists?(key)

        rates = RATES.to_h { |rate| [ rate, BigDecimal(entry.fetch(rate).to_s) ] }
        AiModelPrice.create!(key.merge(rates).merge(currency: entry.fetch("currency", "USD"), source: entry["source"]))
      end
    end

    def entries(file = FILE)
      Array(YAML.safe_load_file(file).fetch("prices"))
    end

    def price_for(provider, model, on: today)
      AiModelPrice.valid_on(provider: provider, model: model, date: on)
    end

    # Every model of the provider with a price for the day, each with that
    # price, by name: what a person may choose for the descriptions
    # (DescriptionInstruction).
    def current(provider = PROVIDER, on: today)
      AiModelPrice.where(provider: provider, valid_from: ..on).order(valid_from: :desc).to_a.uniq(&:model).sort_by(&:model)
    end

    def price_for!(provider, model, on: today)
      price_for(provider, model, on: on) or raise UnknownPriceError,
        "No price is known for #{provider} model #{model.inspect} on #{on}. Add it to config/ai_model_prices.yml and run bin/rails db:seed; " \
        "a model without a price is not called."
    end

    def today = Time.current.in_time_zone(FeedSettings.business_time_zone).to_date
  end
end
