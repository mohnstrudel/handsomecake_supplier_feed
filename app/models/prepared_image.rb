# One image of a prepared product's gallery with the outcome of its content
# review. Only "approved" images are ever shown, uploaded or analysed.
class PreparedImage < ApplicationRecord
  STATUSES = ImageReview::STATUSES

  belongs_to :prepared_product, inverse_of: :images
  belongs_to :product_image
  belongs_to :image_review, optional: true

  validates :status, inclusion: { in: STATUSES }
  validates :product_image_id, uniqueness: { scope: :prepared_product_id }
  validates :sha256, format: { with: /\A[0-9a-f]{64}\z/ }, allow_nil: true

  scope :approved, -> { where(status: "approved") }

  STATUSES.each { |name| define_method(:"#{name}?") { status == name } }
end
