class Product < ApplicationRecord
  EXTRACTION_STATUSES = %w[pending complete partial failed].freeze
  PUBLISHED_STATUSES = %w[complete partial].freeze
  AVAILABILITIES = Normalization::Availability::VALUES

  # A listing is old at first sight where its first picture was uploaded
  # more than this before the app first saw it (#114). A supplier's new
  # listing is met within hours of its pictures; the days are room for a
  # synchronisation that stood still. A rule, not a setting. The one
  # condition, in SQL and in Ruby (#old_at_first_sight?); a listing whose
  # first picture has no known time is not old.
  OLD_AFTER = 7.days
  OLD_AT_FIRST_SIGHT = "products.first_picture_at < products.first_seen_at - INTERVAL '#{OLD_AFTER.to_i} seconds'".freeze
  # Where a listing stands in the supplier's time: when its first picture
  # was uploaded, without one when the app first saw it (LEAST ignores a
  # null). Never later than the first sight: a listing whose pictures were
  # all replaced afterwards was there before them. An index serves it
  # (index_products_on_supplier_time_and_id).
  SUPPLIER_TIME = "LEAST(products.first_picture_at, products.first_seen_at)".freeze

  belongs_to :supplier
  has_many :variants, -> { order(:position, :id) }, class_name: "ProductVariant", dependent: :destroy, inverse_of: :product
  has_many :images, -> { order(:position, :id) }, class_name: "ProductImage", dependent: :destroy, inverse_of: :product
  has_many :changes_log, -> { order(detected_at: :desc, id: :desc) }, class_name: "ProductChange", dependent: :destroy, inverse_of: :product
  has_one :snapshot, class_name: "ProductSnapshot", dependent: :destroy, inverse_of: :product

  validates :source_url, presence: true, uniqueness: { scope: :supplier_id }
  validates :external_id, uniqueness: { scope: :supplier_id }, allow_nil: true
  validates :extraction_status, inclusion: { in: EXTRACTION_STATUSES }
  validates :availability, inclusion: { in: AVAILABILITIES }
  validates :first_seen_at, :last_seen_at, presence: true
  # nil: the supplier states no quantity. 0 only when the supplier says zero.
  validates :stock_quantity, numericality: { only_integer: true, greater_than_or_equal_to: 0 }, allow_nil: true

  before_validation :normalize_blank_external_id
  before_validation :default_seen_timestamps, on: :create

  scope :published, -> { where.not(published_at: nil) }
  scope :unpublished, -> { where(published_at: nil) }
  scope :pending, -> { where(extraction_status: "pending") }
  scope :failed, -> { where(extraction_status: "failed") }
  scope :needing_review, -> { where(needs_review: true) }
  scope :not_delisted, -> { where(delisted_at: nil) }
  scope :old_at_first_sight, -> { where(OLD_AT_FIRST_SIGHT) }
  # Every other listing, those without a known time included.
  scope :new_at_first_sight, -> { where("(#{OLD_AT_FIRST_SIGHT}) IS NOT TRUE") }
  # New at the supplier since a time: the one condition behind the list's
  # periods and the dashboard's "new" numbers.
  scope :new_at_supplier_since, ->(time) { where("#{SUPPLIER_TIME} >= ?", time) }
  scope :without_images, -> { published.where.missing(:images) }
  scope :with_unknown_full_price, lambda {
    published.where(
      "NOT EXISTS (SELECT 1 FROM product_variants pv WHERE pv.product_id = products.id) " \
      "OR EXISTS (SELECT 1 FROM product_variants pv WHERE pv.product_id = products.id AND pv.full_price IS NULL)"
    )
  }
  scope :for_supplier_slug, ->(slug) { joins(:supplier).where(suppliers: { slug: slug }) }
  scope :search, lambda { |term|
    pattern = "%#{sanitize_sql_like(term.to_s.strip)}%"
    where("products.original_title ILIKE :p OR products.studio ILIKE :p OR products.character ILIKE :p " \
          "OR products.franchise ILIKE :p OR products.external_id = :exact", p: pattern, exact: term.to_s.strip)
  }

  def published? = published_at.present?
  def pending? = extraction_status == "pending"
  def failed? = extraction_status == "failed"
  def delisted? = delisted_at.present?
  def old_at_first_sight? = first_picture_at.present? && first_picture_at < first_seen_at - OLD_AFTER

  def primary_image
    images.detect(&:primary) || images.first
  end

  def title
    original_title.presence || source_url
  end

  def warnings
    Array(extraction_warnings)
  end

  def source_values
    raw_data.fetch("source_values", {})
  end

  # Source values the import layer reads and the feed does not deliver. The
  # shipping costs a page states are for the person who prepares a product
  # for the shop (owner, 2026-12-11); the API and the MCP endpoint deliver
  # the source values they delivered before.
  IMPORT_ONLY_SOURCE_VALUES = %w[shipping_costs].freeze

  def delivered_source_values
    source_values.except(*IMPORT_ONLY_SOURCE_VALUES)
  end

  private

  def normalize_blank_external_id
    self.external_id = external_id.to_s.strip.presence
  end

  def default_seen_timestamps
    now = Time.current
    self.first_seen_at ||= now
    self.last_seen_at ||= first_seen_at
  end
end
