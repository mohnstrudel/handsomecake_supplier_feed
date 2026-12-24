# The product of the shop a prepared product is. With this row the import
# completes that product and never creates a second one, also when the
# product has since been deleted in the shop (docs/SHOPIFY.md).
class ShopProduct < ApplicationRecord
  # existing: the shop had the product when the import met it.
  # created:  the import created it.
  ORIGINS = %w[existing created].freeze
  # How an existing product was recognised.
  BASES = %w[sku title similar manual].freeze
  ID = %r{\Agid://shopify/Product/\d+\z}

  belongs_to :prepared_product, inverse_of: :shop_product
  has_many :shop_variants, -> { order(:id) }, dependent: :restrict_with_exception, inverse_of: :shop_product

  validates :shopify_product_id, format: { with: ID }, uniqueness: true
  validates :prepared_product_id, uniqueness: true
  validates :origin, inclusion: { in: ORIGINS }
  validates :basis, inclusion: { in: BASES }, allow_nil: true
  validates :linked_by, presence: true

  # Taken in for its stock alone, and the stock is the shop's until a person
  # takes it over (#51; docs/SHOPIFY.md, "Taken in for the stock"): the
  # comparison and the stock file go on with it.
  scope :awaiting_take_over, lambda {
    joins(:prepared_product).where(prepared_products: { hold: "stock_only" })
                            .where.not(id: ShopVariant.managed.select(:shop_product_id))
  }

  ORIGINS.each { |name| define_method(:"#{name}?") { origin == name } }

  # "10575761310025" or a gid, as a person or the shop writes it.
  def self.gid(id)
    id = id.to_s.strip
    id.match?(/\A\d+\z/) ? "gid://shopify/Product/#{id}" : id
  end

  def number = shopify_product_id[/\d+\z/]
end
