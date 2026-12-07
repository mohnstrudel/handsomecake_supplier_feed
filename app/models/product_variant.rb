class ProductVariant < ApplicationRecord
  belongs_to :product, inverse_of: :variants
  has_many :variant_images, class_name: "ProductVariantImage", dependent: :destroy
  has_many :images, through: :variant_images, source: :product_image

  validates :variant_key, presence: true, uniqueness: { scope: :product_id }
  validates :name, presence: true
  validates :full_price, :deposit_price, :remaining_balance, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true
  validates :currency, format: { with: /\A[A-Z]{3}\z/ }, allow_nil: true
  validates :stock_quantity, numericality: { only_integer: true, greater_than_or_equal_to: 0 }, allow_nil: true

  def full_price_known? = full_price.present?
end
