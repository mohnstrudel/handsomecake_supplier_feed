# One attempt to bring a prepared product into the shop, or a dry run of it
# (Shopify::Push): the steps with what was sent and what came back. Written
# once, never changed afterwards.
class ShopPush < ApplicationRecord
  # blocked:    something stands in the way; nothing was sent
  # planned:    a dry run; the steps are what would be sent
  # done:       written, read back, and nothing is missing
  # incomplete: written, and the shop's product still lacks something
  # failed:     a step was refused or broke
  STATUSES = %w[blocked planned done incomplete failed].freeze
  ACTIONS = %w[create complete].freeze

  belongs_to :prepared_product

  validates :status, inclusion: { in: STATUSES }
  validates :action, inclusion: { in: ACTIONS }, allow_nil: true
  validates :started_by, presence: true

  scope :recent, -> { order(id: :desc) }
  scope :written, -> { where(dry_run: false) }

  STATUSES.each { |name| define_method(:"#{name}?") { status == name } }

  # The SKUs the import itself put on a product of the shop: with the call
  # that created it, or with a later one that set a variant's SKU.
  def self.skus_sent_to(shop_product_id)
    written.where(shopify_product_id: shop_product_id).order(:id).flat_map(&:skus_sent).uniq
  end

  # A step the shop refused, or that was only planned, put nothing there.
  def skus_sent
    return [] if dry_run?

    steps.select { |step| step["status"] == "ok" }.flat_map do |step|
      variables = step["variables"].to_h
      case step["operation"]
      when "CreateProduct" then Array(variables.dig("input", "variants")).map { |variant| variant["sku"] }
      when "UpdateVariants" then Array(variables["variants"]).map { |variant| variant.dig("inventoryItem", "sku") }
      else []
      end
    end.compact
  end

  def readonly? = persisted? && finished_at_in_database.present?
end
