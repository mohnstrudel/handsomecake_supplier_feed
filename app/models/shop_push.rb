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
  # create:   a new draft
  # complete: what a product the shop has still lacks
  # activate: the status of a draft the import created, and nothing else
  # maintain: the stock the stock rule wants, and for a product the import
  #           created its price, cost and warehouse location
  ACTIONS = %w[create complete activate maintain].freeze

  belongs_to :prepared_product

  validates :status, inclusion: { in: STATUSES }
  validates :action, inclusion: { in: ACTIONS }, allow_nil: true
  validates :started_by, presence: true

  scope :recent, -> { order(id: :desc) }
  scope :written, -> { where(dry_run: false) }

  STATUSES.each { |name| define_method(:"#{name}?") { status == name } }

  # A push that was refused before it began (ShopPreviewJob, ShopPushJob):
  # nothing was sent, and the reason is recorded like any other.
  def self.refused!(prepared, by:, dry_run:, code:, detail:, now: Time.current)
    prepared.shop_pushes.create!(
      dry_run: dry_run, status: "blocked", started_by: by, shopify_product_id: prepared.shop_product&.shopify_product_id,
      problems: [ { "code" => code, "detail" => detail, "blocks" => true } ], finished_at: now
    )
  end

  # The latest push that read what the shop has for the product: the
  # matches a person decides about.
  def self.latest_reading(prepared) = prepared.shop_pushes.where.not(matches: nil).order(:id).last

  # The latest push that read the shop's product: what its status was then
  # (product_status), without asking the shop.
  def self.latest_state(prepared) = prepared.shop_pushes.where.not(product_status: nil).order(:id).last

  def activation? = action == "activate"
  def maintenance? = action == "maintain"

  def blockers = problems.select { |problem| problem["blocks"] }
  def notes = problems.reject { |problem| problem["blocks"] }

  # The SKUs the import itself put on a product of the shop: with the call
  # that created it, or with a later one that set a variant's SKU.
  def self.skus_sent_to(shop_product_id)
    written.where(shopify_product_id: shop_product_id).order(:id).flat_map(&:skus_sent).uniq
  end

  # The variants of the shop this push set a SKU on, after their creation
  # (Stock::Mapping): a step the shop accepted, in a write.
  def variants_given_skus
    return [] if dry_run?

    steps.select { |step| step["status"] == "ok" && step["operation"] == "UpdateVariants" }.flat_map do |step|
      Array(step.dig("variables", "variants")).filter_map { |variant| variant["id"] if variant.dig("inventoryItem", "sku").present? }
    end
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
