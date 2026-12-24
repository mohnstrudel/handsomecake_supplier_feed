# When a complete reading of the shop's inventory first found a product of
# the shop (#51): one row per product, written when a reading is kept, never
# changed. The comparison with the supplier's catalogue asks it whether a
# product was in the shop before the catalogue's walks began: one that was
# first read later may be of a listing newer than the walks, which no card
# shows yet (OlderProducts::Classes).
class ShopProductSighting < ApplicationRecord
  validates :shopify_product_id, format: { with: ShopProduct::ID }, uniqueness: true
  validates :first_read_at, presence: true

  def readonly? = persisted?

  # Notes the products a reading found, at its time. One that is known keeps its time.
  def self.note!(product_ids, at:)
    rows = product_ids.uniq.map { |id| { shopify_product_id: id, first_read_at: at } }
    insert_all(rows, unique_by: :shopify_product_id) if rows.any?
  end

  # { the shop's ID of a product => when it was first read }
  def self.times = pluck(:shopify_product_id, :first_read_at).to_h
end
