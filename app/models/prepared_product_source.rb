# A supplier listing a prepared product is made from. Exactly one is the
# primary source: the listing that is read. The others are former or
# parallel listings of the same product.
class PreparedProductSource < ApplicationRecord
  ROLES = %w[primary alias].freeze

  belongs_to :prepared_product, inverse_of: :sources
  belongs_to :product

  validates :role, inclusion: { in: ROLES }
  validates :source_url, presence: true
  validates :product_id, uniqueness: { scope: :prepared_product_id }

  def primary? = role == "primary"
end
