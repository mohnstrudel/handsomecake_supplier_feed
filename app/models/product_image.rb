class ProductImage < ApplicationRecord
  URL_ORIGINS = %w[page derived_verified].freeze
  VERIFICATION_STATUSES = %w[unverified verified failed].freeze

  belongs_to :product, inverse_of: :images
  has_many :variant_images, class_name: "ProductVariantImage", dependent: :destroy
  has_many :variants, through: :variant_images, source: :product_variant

  validates :image_key, presence: true, uniqueness: { scope: :product_id }
  validates :original_url, presence: true
  validate :original_url_is_https
  validates :url_origin, inclusion: { in: URL_ORIGINS }
  validates :verification_status, inclusion: { in: VERIFICATION_STATUSES }

  def verified? = verification_status == "verified"

  # The whole value must be one https URL with a host: nothing else is ever
  # handed to API consumers or rendered as a link.
  def self.https_url?(value)
    text = value.to_s
    return false if text.match?(/[\s<>"]/)

    uri = URI.parse(text)
    uri.is_a?(URI::HTTPS) && uri.host.present? && uri.userinfo.nil?
  rescue URI::InvalidURIError
    false
  end

  private

  def original_url_is_https
    errors.add(:original_url, "must be an https URL") if original_url.present? && !self.class.https_url?(original_url)
  end
end
