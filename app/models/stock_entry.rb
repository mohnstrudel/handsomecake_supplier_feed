# One quantity the import put on a variant of the shop, or took over from a
# person (docs/SHOPIFY.md, "Stock"). The sum of `change` is what the import
# offered; what the shop has now is subtracted from it to find what was sold.
#
# starting_stock: the creating call; refill, cut_back, sold_out,
# listing_closed, own_goods: a maintenance run, for the reason
# Stock::Policy gave (Shopify::Maintenance::ENTRY_REASONS); take_over: the
# quantity the shop had when a person took the variant's stock over
# (nothing was written: quantity_before is empty); put_back: a maintenance
# run undid a take-over (Imports::Decisions#give_stock_back).
#
# run_id is the run that wrote it (shop_pushes.run_id). Written once, right
# after the shop accepted the write, and never changed.
class StockEntry < ApplicationRecord
  REASONS = %w[starting_stock refill cut_back sold_out listing_closed own_goods take_over put_back].freeze

  belongs_to :shop_variant, inverse_of: :stock_entries

  validates :reason, inclusion: { in: REASONS }
  validates :quantity_after, :change, numericality: { only_integer: true }
  validates :recorded_by, :location_id, presence: true

  # What counts as offered: the entries from a variant's latest take-over on,
  # so that one after an undo starts clean; every entry where nothing was
  # taken over. The one rule, for a variant and for many (ShopVariant).
  scope :counting, lambda {
    where("stock_entries.id >= COALESCE((SELECT MAX(taken.id) FROM stock_entries taken WHERE taken.shop_variant_id = stock_entries.shop_variant_id AND taken.reason = 'take_over'), 0)")
  }

  def readonly? = persisted?
  def take_over? = reason == "take_over"
end
