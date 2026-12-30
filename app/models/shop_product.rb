# The product of the shop a prepared product is. With this row the import
# completes that product and never creates a second one, also when the
# product has since been deleted in the shop (docs/SHOPIFY.md).
#
# warehouse_location is the entry the shop's product had as its warehouse
# location when a run last read or wrote it (#168; docs/SHOPIFY.md,
# "Released in China"), so that the scheduled run knows from the database
# what is due. The other three say what it does by itself: released_at, when
# the shop was last seen with "Released in China"; tried_at and tries, the
# scheduled run's writes of it since the goods arrived.
#
# prices_seen, prices_looked_at and prices_looked_for say what the scheduled
# run last looked at of the prices (#30, part 2; #prices_looked!).
class ShopProduct < ApplicationRecord
  # existing: the shop had the product when the import met it.
  # created:  the import created it.
  ORIGINS = %w[existing created].freeze
  # How an existing product was recognised.
  BASES = %w[sku title similar manual].freeze
  ID = %r{\Agid://shopify/Product/\d+\z}
  # How often the scheduled run sets out to write the warehouse location of
  # one product after its goods arrived, one attempt a business day.
  PLACE_TRIES = 3

  belongs_to :prepared_product, inverse_of: :shop_product
  has_many :shop_variants, -> { order(:id) }, dependent: :restrict_with_exception, inverse_of: :shop_product

  validates :shopify_product_id, format: { with: ID }, uniqueness: true
  validates :prepared_product_id, uniqueness: true
  validates :origin, inclusion: { in: ORIGINS }
  validates :basis, inclusion: { in: BASES }, allow_nil: true
  validates :linked_by, presence: true

  # Taken in for its stock alone (#51), whoever keeps the stock.
  scope :taken_in, -> { joins(:prepared_product).where(prepared_products: { hold: "stock_only" }) }

  # Taken in for its stock alone, and the stock is the shop's until a person
  # takes it over (#51; docs/SHOPIFY.md, "Taken in for the stock"): the
  # comparison and the stock file go on with it.
  scope :awaiting_take_over, lambda {
    taken_in.where.not(id: ShopVariant.managed.select(:shop_product_id))
  }

  # Whose latest push that looked did not find the product in the shop (#171;
  # ShopPush.looked, #missing?): from the database, nothing is asked of the shop.
  MISSING = "(SELECT shop_pushes.product_status IS NULL AND shop_pushes.shopify_product_id = shop_products.shopify_product_id FROM shop_pushes " \
            "WHERE shop_pushes.prepared_product_id = shop_products.prepared_product_id AND #{ShopPush::LOOKED} ORDER BY shop_pushes.id DESC LIMIT 1)".freeze
  scope :missing, -> { where("#{MISSING} IS TRUE") }
  scope :not_missing, -> { where("#{MISSING} IS NOT TRUE") }

  # Published: active in the shop when a push last looked. From the database,
  # as above.
  ACTIVE = "(SELECT shop_pushes.product_status = 'ACTIVE' AND shop_pushes.shopify_product_id = shop_products.shopify_product_id FROM shop_pushes " \
           "WHERE shop_pushes.prepared_product_id = shop_products.prepared_product_id AND #{ShopPush::LOOKED} ORDER BY shop_pushes.id DESC LIMIT 1)".freeze
  scope :active, -> { where("#{ACTIVE} IS TRUE") }
  def missing? = self.class.missing.exists?(id)
  def active? = self.class.active.exists?(id)

  # Whose stock the import keeps in the shop, and is not giving back.
  scope :stock_kept, -> { where(id: ShopVariant.managed.where(giving_back_since: nil).select(:shop_product_id)) }

  ORIGINS.each { |name| define_method(:"#{name}?") { origin == name } }

  # "10575761310025" or a gid, as a person or the shop writes it.
  def self.gid(id)
    id = id.to_s.strip
    id.match?(/\A\d+\z/) ? "gid://shopify/Product/#{id}" : id
  end

  def stock_kept? = shop_variants.managed.where(giving_back_since: nil).exists?

  # What the shop has as the warehouse location, read or written just now.
  # released: the ID of the entry "Released in China", nil where it is not known.
  def record_place!(value, released:, now: Time.current)
    self.warehouse_location_released_at = now if value.present? && value == released
    update!(warehouse_location: value, warehouse_location_read_at: now)
  end

  # Whether the scheduled run may write the warehouse location by itself, for
  # goods that arrived (Imports::GoodsArrived::Arrival): once the shop had
  # "Released in China" since then, whoever set it back meant it. And a write
  # that did not get there is made again the next business day at the
  # earliest, PLACE_TRIES times in all.
  def place_by_itself?(arrival, now: Time.current)
    return false if place_set_back?(arrival)
    return true unless arrival.after?(warehouse_location_tried_at)

    warehouse_location_tries < PLACE_TRIES && FeedSettings.business_day(warehouse_location_tried_at) < FeedSettings.business_day(now)
  end

  # Whether the shop had "Released in China" since the goods arrived: another value was set after it.
  def place_set_back?(arrival) = arrival.after?(warehouse_location_released_at)

  # Whether the scheduled run gave the warehouse location up for these goods.
  def place_given_up?(arrival)
    !place_set_back?(arrival) && arrival.after?(warehouse_location_tried_at) && warehouse_location_tries >= PLACE_TRIES
  end

  # Right before the scheduled run sends the write, committed on its own.
  # Returns what stood there before: where the shop refused the write because
  # its value had changed since it was read, nothing was tried.
  def place_tried!(arrival, now: Time.current)
    tries = arrival.after?(warehouse_location_tried_at) ? warehouse_location_tries + 1 : 1
    before = { warehouse_location_tried_at: warehouse_location_tried_at, warehouse_location_tries: warehouse_location_tries }
    update!(warehouse_location_tried_at: now, warehouse_location_tries: tries)
    before
  end

  # The scheduled run looked at the prices (Imports::Automation::Prices): what
  # was due then, and, where it could compare them with the shop, the prepared
  # values it saw (Imports::Automation::PriceCheck::WANTED).
  def prices_looked!(signature, seen: nil, now: Time.current)
    update!({ prices_looked_at: now, prices_looked_for: signature, prices_seen: seen }.compact)
  end

  def number = shopify_product_id[/\d+\z/]
end
