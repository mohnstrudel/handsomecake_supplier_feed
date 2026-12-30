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
  #           created its price, cost and warehouse location; "Released
  #           in China" also for one whose stock was taken over (#168)
  ACTIONS = %w[create complete activate maintain].freeze
  # The steps a run takes before its plan, to read what the plan rests on:
  # the supplier's listings (Shopify::ListingReading), the shop's references
  # (Shopify::ReferenceReading), and the shop's products where they were not
  # read completely (Shopify::Catalogue). They change nothing in the shop: a
  # run with no other step had nothing to send.
  READINGS = [ Shopify::ListingReading::STEP, Shopify::ReferenceReading::STEP, Shopify::Catalogue::STEP ].freeze

  belongs_to :prepared_product

  validates :status, inclusion: { in: STATUSES }
  validates :action, inclusion: { in: ACTIONS }, allow_nil: true
  validates :started_by, presence: true

  scope :recent, -> { order(id: :desc) }
  scope :written, -> { where(dry_run: false) }
  # The code of a push that looked for the shop's product and did not find it.
  MISSING = "shop_product_missing".freeze
  # The pushes that looked at the shop's product: they read its status, or
  # found that the shop no longer has it (#171). Not the push that creates a
  # product and does not find it right afterwards: the shop may not show it yet.
  LOOKED = "(shop_pushes.product_status IS NOT NULL OR (shop_pushes.action IS DISTINCT FROM 'create' " \
           "AND shop_pushes.problems @> '[{\"code\": \"#{MISSING}\"}]'))".freeze
  scope :looked, -> { where(LOOKED) }

  # The maintenance runs but those of the prices alone (Shopify::Maintenance::BY_ITSELF),
  # which say of themselves that they left the stock.
  KEEPING_STOCK = "shop_pushes.action = 'maintain' AND NOT shop_pushes.problems @> '[{\"code\": \"#{Shopify::Maintenance::STOCK_LEFT}\"}]'".freeze
  scope :keeping_stock, -> { where(KEEPING_STOCK) }
  def prices_alone? = maintenance? && problems.any? { |problem| problem["code"] == Shopify::Maintenance::STOCK_LEFT }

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

  # The latest push that looked at the shop's product: what its status was
  # then (#status_of), or that it was gone (#missing?), without asking the shop.
  def self.latest_state(prepared) = prepared.shop_pushes.looked.order(:id).last

  # The same for the prepared products of a list, in one query:
  # { prepared product ID => push }. Of each push only what it read and
  # when is loaded, not its steps: the list may be every product the shop
  # has.
  def self.latest_states(prepared_ids)
    return {} if prepared_ids.empty?

    latest_of(looked.where(prepared_product_id: prepared_ids))
      .select(:id, :prepared_product_id, :shopify_product_id, :product_status, :action, :problems, :finished_at, :created_at).index_by(&:prepared_product_id)
  end

  # Of each prepared product the latest push of a scope, as a table of its
  # own to filter, count or read: the one with the highest ID, dry runs
  # included, as the section "Shop" takes the latest.
  def self.latest_of(scope)
    from(scope.select("DISTINCT ON (shop_pushes.prepared_product_id) shop_pushes.*").reorder(:prepared_product_id, id: :desc), :shop_pushes)
  end

  # The latest push of each of these prepared products, with what it came to:
  # of a step its name and its status alone. What a step sent is a whole
  # product with its texts, and a page that counts thousands of products reads
  # none of it. { prepared product ID => push }
  def self.latest_outcomes(prepared_ids)
    steps = "ARRAY(SELECT jsonb_build_object('name', step.value->'name', 'status', step.value->'status') " \
            "FROM jsonb_array_elements(shop_pushes.steps) WITH ORDINALITY AS step(value, position) ORDER BY step.position)"
    latest_of(where(prepared_product_id: prepared_ids))
      .select(:id, :prepared_product_id, :dry_run, :status, :action, :started_by, :problems, :created_at, "to_jsonb(#{steps}) AS steps").index_by(&:prepared_product_id)
  end

  def activation? = action == "activate"
  def maintenance? = action == "maintain"

  # The status this push read of the shop's product with that ID. A push
  # from before the link changed read another product and says nothing
  # about this one.
  def status_of(shopify_product_id) = (product_status if self.shopify_product_id == shopify_product_id)

  # Whether this push found that the shop no longer has the product with that
  # ID. A later one that reads its status says it is back.
  def missing?(shopify_product_id)
    product_status.nil? && action != "create" && self.shopify_product_id == shopify_product_id && problems.any? { |problem| problem["code"] == MISSING }
  end

  # When it read the shop.
  def read_at = finished_at || created_at

  def blockers = problems.select { |problem| problem["blocks"] }
  def notes = problems.reject { |problem| problem["blocks"] }

  # The steps other than the readings (READINGS): what the run sent, or
  # would send, or could not.
  def steps_after_readings = steps.reject { |step| READINGS.include?(step["name"]) }

  # Whether the run could not read the shop's products completely.
  def shop_not_read? = steps.any? { |step| step["name"] == Shopify::Catalogue::STEP }

  # The SKUs the import itself put on a product of the shop: with the call
  # that created it, or with a later one that set a variant's SKU.
  def self.skus_sent_to(shop_product_id)
    written.where(shopify_product_id: shop_product_id).order(:id).flat_map(&:skus_sent).uniq
  end

  # The cost the import wrote last for each variant of a product it created,
  # by the shop's variant: { variant ID => "312.50" }, from the steps the shop
  # accepted. What the creating call sent is known by the SKU it gave the
  # variant (ShopVariant#sku). A person's pushes count too: what the app
  # wrote is the import's.
  def self.costs_sent_to(link)
    ids = link.shop_variants.filter_map { |variant| [ variant.sku.downcase, variant.shopify_variant_id ] if variant.sku.present? }.to_h
    accepted_steps_for(link).each_with_object({}) do |step, costs|
      case step["operation"]
      when "CreateProduct"
        Array(step.dig("variables", "input", "variants")).each { |sent| (id = ids[sent["sku"].to_s.downcase]) && costs[id] = sent.dig("inventoryItem", "cost") }
      when "UpdateVariants"
        Array(step.dig("variables", "variants")).each { |sent| costs[sent["id"]] = sent["inventoryItem"]["cost"] if sent["inventoryItem"]&.key?("cost") }
      end
    end
  end

  # The warehouse location the import wrote last for the product, by the ID
  # of the shop's entry; nil where it never wrote one.
  def self.place_sent_to(link)
    sent = accepted_steps_for(link).flat_map do |step|
      case step["operation"]
      when "CreateProduct" then Array(step.dig("variables", "input", "metafields"))
      when "SetMetafields" then Array(step.dig("variables", "metafields"))
      else []
      end
    end
    sent.select { |field| field["key"] == Shopify::WarehousePlace::KEY && field["namespace"] == Shopify::References::NAMESPACE }.last&.fetch("value", nil)
  end

  def self.accepted_steps_for(link)
    written.where(shopify_product_id: link.shopify_product_id).order(:id).pluck(:steps).flat_map { |steps| steps.select { |step| step["status"] == "ok" } }
  end
  private_class_method :accepted_steps_for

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
