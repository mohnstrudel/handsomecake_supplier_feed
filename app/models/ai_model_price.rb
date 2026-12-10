# What a model costs from a given day on, per 1,000,000 tokens. Rows come from
# config/ai_model_prices.yml (Ai::PriceList.sync!); a price change is a new
# row with a later valid_from, so earlier requests keep the price they had.
class AiModelPrice < ApplicationRecord
  RATES = %i[input_per_million cached_input_per_million cache_write_per_million output_per_million].freeze

  validates :provider, :model, :valid_from, presence: true
  validates :valid_from, uniqueness: { scope: %i[provider model] }
  validates(*RATES, numericality: { greater_than_or_equal_to: 0 })
  validates :currency, format: { with: /\A[A-Z]{3}\z/ }

  def self.valid_on(provider:, model:, date:)
    where(provider: provider, model: model).where(valid_from: ..date).order(valid_from: :desc).first
  end
end
