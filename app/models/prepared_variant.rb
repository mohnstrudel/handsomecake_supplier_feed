# One physical variant the shop will offer: what distinguishes it (scale,
# edition, colour), its SKU and its price calculation.
class PreparedVariant < ApplicationRecord
  include PreparedFields

  # active:    offered
  # excluded:  not offered, by a rule (status_reasons says which)
  # withdrawn: the supplier no longer lists it; kept for the record
  STATUSES = %w[active excluded withdrawn].freeze
  # pending:         not calculated yet
  # calculated:      by the price rules
  # manual:          set by a person
  # manual_required: the rules do not apply; a person has to set the price
  # unavailable:     there is no basis for a price
  PRICE_STATUSES = %w[pending calculated manual manual_required unavailable].freeze
  PREPARED_FIELDS = %w[name scale edition color dimensions sku price_eur].freeze

  belongs_to :prepared_product, inverse_of: :variants
  has_many :sources, class_name: "PreparedVariantSource", dependent: :destroy, inverse_of: :prepared_variant
  has_one :base_source, -> { where(role: "base") }, class_name: "PreparedVariantSource", inverse_of: :prepared_variant
  has_one :supplier_variant, through: :base_source, source: :product_variant
  # The shop's variant this one is, once it is known (docs/SHOPIFY.md, "Stock").
  has_one :shop_variant, dependent: :restrict_with_exception, inverse_of: :prepared_variant

  validates :variant_key, presence: true, uniqueness: { scope: :prepared_product_id }
  validates :status, inclusion: { in: STATUSES }
  validates :price_status, inclusion: { in: PRICE_STATUSES }
  validates :sku, uniqueness: { case_sensitive: false }, allow_nil: true
  validates :price_surcharge_eur, inclusion: { in: Pricing::Rules::SURCHARGES }, allow_nil: true
  validates :price_eur, :cost_per_item_eur, :supplier_price_usd, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true

  scope :active, -> { where(status: "active") }

  STATUSES.each { |name| define_method(:"#{name}?") { status == name } }

  def priced? = %w[calculated manual].include?(price_status) && price_eur.present?
end
