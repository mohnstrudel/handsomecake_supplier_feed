# One file for Shopify's own inventory import (#51; docs/SHOPIFY.md, "The
# stock file"): what it said, kept for good, and what the readings of the
# shop after it found. A person downloads it and imports it in Shopify; the
# application sends it nowhere.
#
#   one_product  the rows of one product, the try before the whole
#   whole        every variant of the products no longer listed whose
#                number differs
#   reverse      puts back what was there before another file (reverse_of)
#
# Written by InventoryFiles::Maker; its check by InventoryFiles::Check, and
# a person's look at the check's result by #confirm_others!. What the file
# said is never changed.
class InventoryFile < ApplicationRecord
  KINDS = %w[one_product whole reverse].freeze
  # How many of the other variants that changed are kept with their numbers; the count names them all.
  CHANGED_LISTED = 100

  belongs_to :reading, class_name: "ShopInventoryReading", foreign_key: :shop_inventory_reading_id, inverse_of: false
  belongs_to :checked_reading, class_name: "ShopInventoryReading", optional: true
  belongs_to :storemate_upload, optional: true
  belongs_to :reverse_of, class_name: "InventoryFile", optional: true
  has_many :rows, -> { order(:id) }, class_name: "InventoryFileRow", inverse_of: :file

  attr_readonly :kind, :made_by, :shop_domain, :format, :shop_inventory_reading_id, :storemate_upload_id, :reverse_of_id, :location_id, :location_name,
                :rows_count, :beside, :postponed, :created_at

  validates :kind, inclusion: { in: KINDS }
  validates :made_by, presence: true

  before_destroy { raise ActiveRecord::ReadOnlyRecord, "What a file said is kept for good." }

  scope :recent, -> { order(id: :desc) }
  # The file whose import the next reading of the shop looks for: the latest one, until all its rows are as it said.
  scope :awaited, -> { where.not(others: nil) }

  KINDS.each { |name| define_method(:"#{name}?") { kind == name } }

  # The latest try that worked in this shop, at this location, with the columns a file has now, or nil.
  def self.worked(shop_domain:, location_id:, location_name:, format: InventoryFiles::Csv::FORMAT)
    where(kind: "one_product", shop_domain: shop_domain, location_id: location_id, location_name: location_name, format: format).recent.detect(&:worked?)
  end

  # { outcome => rows }, nil for the rows no reading was compared with yet.
  def outcomes = @outcomes ||= rows.unscope(:order).group(:outcome).count
  def reload(*) = super.tap { @outcomes = nil }

  def awaited? = !others.nil?
  def checked? = checked_at.present?
  # Every row stood in the shop as the file said, in one reading or another.
  def as_said? = outcomes.keys == [ "as_said" ]
  def others_confirmed? = others_confirmed_at.present?
  # The import did what the file said and nothing else, or a person said why the rest changed.
  def worked? = as_said? && (others_changed_count.zero? || others_confirmed?)
  def reversible? = !reverse?

  # A person looked at the other variants that changed since the file was
  # made and says that the import did not do it. Only for the result the page
  # showed, and only where every row is as the file said.
  def confirm_others!(by:, checked_reading_id:, now: Time.current)
    with_lock do
      next false unless as_said? && others_changed_count.positive? && !others_confirmed? && self.checked_reading_id == checked_reading_id

      update!(others_confirmed_by: by, others_confirmed_at: now)
    end
  end
end
