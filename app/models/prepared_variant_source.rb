# What a prepared variant consists of at the supplier. "base" is the statue
# itself; an "addon" is something the supplier sells separately and the shop
# sells with it, so its price is added to the basis of the calculation.
class PreparedVariantSource < ApplicationRecord
  ROLES = %w[base addon].freeze

  belongs_to :prepared_variant, inverse_of: :sources
  belongs_to :product_variant

  validates :role, inclusion: { in: ROLES }
  validates :product_variant_id, uniqueness: { scope: :prepared_variant_id }
end
