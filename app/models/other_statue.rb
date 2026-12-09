# A product of the shop that a person said is another statue than the
# prepared product (Imports::Decisions#declare_other_statue). Being found in
# the shop then no longer stands in the way of creating the prepared one,
# and the SKUs the shop's product has are taken for it (docs/SHOPIFY.md).
# Nothing but a person's word makes such a row.
class OtherStatue < ApplicationRecord
  # How the shop's product was found (Shopify::ExistingProducts).
  BASES = %w[sku title similar].freeze

  belongs_to :prepared_product, inverse_of: :other_statues

  validates :shopify_product_id, format: { with: ShopProduct::ID }, uniqueness: { scope: :prepared_product_id }
  validates :basis, inclusion: { in: BASES }
  validates :decided_by, presence: true

  def number = shopify_product_id[/\d+\z/]
end
