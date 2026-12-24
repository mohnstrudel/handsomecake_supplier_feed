# Which variant of the shop a prepared variant is, and what the import knows
# about its stock there (docs/SHOPIFY.md, "Stock").
#
# basis: created, the import created the variant with the product; paired,
# the shop had it and the completion paired it with the prepared variant
# unambiguously (Shopify::Completion).
#
# A variant is managed from managed_since on, at location_id: the import
# writes its stock there, and nobody else is meant to. A variant the import
# created is managed from its creation; one of a product the shop had is
# observed only, until a person took its stock over (Imports::Decisions).
#
# shop_available is the latest quantity the shop stated at the location,
# shop_available_at the time the shop gives for it. An older statement never
# replaces a newer one: a webhook can arrive after a reading that already
# knew more.
class ShopVariant < ApplicationRecord
  ID = %r{\Agid://shopify/ProductVariant/\d+\z}
  ITEM = %r{\Agid://shopify/InventoryItem/\d+\z}
  BASES = %w[created paired].freeze
  READ_VIA = %w[reading webhook push].freeze

  belongs_to :prepared_variant
  belongs_to :shop_product
  has_many :stock_entries, -> { order(:id) }, dependent: :restrict_with_exception, inverse_of: :shop_variant
  has_many :purchases, -> { order(:id) }, dependent: :restrict_with_exception, inverse_of: :shop_variant
  has_many :discounts, -> { order(:id) }, dependent: :restrict_with_exception, inverse_of: :shop_variant

  validates :shopify_variant_id, format: { with: ID }, uniqueness: true
  validates :inventory_item_id, format: { with: ITEM }, uniqueness: true
  validates :prepared_variant_id, uniqueness: true
  validates :basis, inclusion: { in: BASES }
  validates :shop_read_via, inclusion: { in: READ_VIA }, allow_nil: true

  scope :managed, -> { where.not(managed_since: nil) }

  def managed? = managed_since.present?

  # What the import offered: the sum of what it wrote and what it took over.
  def offered = stock_entries.sum(:change)

  # Whether the import created the variant with its product. Then the shop
  # never had a unit of it the import does not know of.
  def created? = basis == "created"

  # The units bought that count (Purchase). For a variant the import
  # created: every purchase, whatever its date, because nothing was in the
  # shop before that a purchase could be counted twice against. For one
  # that was taken over: the units a person stated then, and every other
  # purchase from purchases_count_from on; an older one is in the stated
  # number already. Nothing counts while the import does not manage the
  # variant.
  def purchased = managed? ? purchases.counting.sum(:quantity) : 0

  # { variant ID => { purchased:, offered: } } of many variants, by the
  # rules of the two methods above, in two queries whatever their number.
  def self.ledger(ids)
    purchased = Purchase.counting.where(shop_variant_id: ids).group(:shop_variant_id).sum(:quantity)
    offered = StockEntry.where(shop_variant_id: ids).group(:shop_variant_id).sum(:change)
    ids.index_with { |id| { purchased: purchased.fetch(id, 0), offered: offered.fetch(id, 0) } }
  end

  # Whether a purchase of that day would count.
  def counts_from?(date) = managed? && (created? || date >= purchases_count_from)

  # What the stock rule says this variant's stock should be, from what the
  # shop last stated (Stock::Policy). A list hands in the numbers of the
  # ledger it read for all its variants at once (.ledger).
  def decision(supplier, may_refill: true, purchased: self.purchased, offered: self.offered)
    Stock::Policy.call(purchased: purchased, offered: offered, available: shop_available, supplier: supplier, may_refill: may_refill)
  end

  # A quantity the shop stated. Returns false, and keeps what it has, when
  # it knows a newer one, or when the quantity is another location's than
  # the one the import manages the variant at. location: where it was read;
  # for a variant that is only observed it becomes the variant's.
  #
  # Under the row's lock: a webhook and a reading of the same variant may
  # arrive at once.
  def record_shop_quantity!(available, at:, via:, location: nil, read_at: Time.current)
    raise ArgumentError, "unknown source #{via}" unless READ_VIA.include?(via)

    with_lock do
      if at.nil? || (shop_available_at && at < shop_available_at) || (managed? && location && location != location_id)
        false
      else
        attributes = { shop_available: available, shop_available_at: at, shop_read_at: read_at, shop_read_via: via }
        attributes[:location_id] = location if location && !managed?
        update!(attributes)
        true
      end
    end
  end

  # The variant's number, as the shop shows it in its admin.
  def number = shopify_variant_id[/\d+\z/]
end
