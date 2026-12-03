class ProductVariantImage < ApplicationRecord
  belongs_to :product_variant
  belongs_to :product_image

  validates :product_image_id, uniqueness: { scope: :product_variant_id }
end
