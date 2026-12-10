# A webhook of the shop about the stock of an inventory item at a location
# (Stock::Webhook): what it said, when, and what came of it. Nothing else
# of the delivery is kept.
class StockWebhookEvent < ApplicationRecord
  OUTCOMES = %w[recorded older unknown_item other_location].freeze

  validates :webhook_id, :inventory_item_id, :location_id, :shop_updated_at, :received_at, presence: true
  validates :available, numericality: { only_integer: true }
  validates :outcome, inclusion: { in: OUTCOMES }, allow_nil: true
end
