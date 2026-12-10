# A reference rate as its publisher stated it: one unit of the base currency
# in units of the quote currency, for one day.
class ExchangeRate < ApplicationRecord
  validates :base_currency, :quote_currency, format: { with: /\A[A-Z]{3}\z/ }
  validates :rate, numericality: { greater_than: 0 }
  validates :rate_date, :source, :fetched_at, presence: true
  validates :rate_date, uniqueness: { scope: %i[source base_currency quote_currency] }

  scope :for_pair, ->(base, quote) { where(base_currency: base, quote_currency: quote) }

  def self.latest(base:, quote:)
    for_pair(base, quote).order(rate_date: :desc, id: :desc).first
  end
end
