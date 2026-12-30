# A product as the shop will offer it, prepared from one or more supplier
# listings. It belongs to the import layer: a model's answers and a person's
# corrections live here and never in the supplier data.
class PreparedProduct < ApplicationRecord
  include PreparedFields

  # new:      taken in, nothing prepared yet
  # waiting:  a step waits for something (a budget, a setting, a rate)
  # failed:   a step ended with an error
  # review:   prepared, a person has to look at it before it is offered
  # ready:    prepared, nothing stands in the way
  # excluded: not to be imported
  STATES = %w[new waiting failed review ready excluded].freeze
  ELIGIBILITIES = %w[undecided eligible manual_review excluded].freeze
  # A hold. paused: no run works on the product until it is resumed.
  # excluded: a person ruled it out. joined: the listing went into a
  # product of the shop as its successor (Imports::Decisions#join_successor):
  # only the undo ends it. stock_only: a product the shop had, taken in for
  # its stock alone (Imports::Decisions#take_in_for_stock; docs/SHOPIFY.md,
  # "Taken in for the stock").
  HOLDS = %w[paused excluded joined stock_only].freeze
  # first_image_sha256 and second_image_sha256: the first and the second
  # image in the shop, by the SHA-256 of their files (#80; docs/IMPORT.md,
  # "The image order"). Read through #shop_images only.
  PREPARED_FIELDS = %w[
    franchise_id character theme studio material title copy translations
    warehouse_location release_date release_date_basis dimensions packed_size edition_size
    first_image_sha256 second_image_sha256
  ].freeze

  belongs_to :franchise, optional: true
  has_many :sources, -> { order(:id) }, class_name: "PreparedProductSource", dependent: :destroy, inverse_of: :prepared_product
  has_one :primary_source, -> { where(role: "primary") }, class_name: "PreparedProductSource", inverse_of: :prepared_product
  has_one :supplier_product, through: :primary_source, source: :product
  has_many :supplier_products, through: :sources, source: :product
  has_many :variants, -> { order(:position, :id) }, class_name: "PreparedVariant", dependent: :destroy, inverse_of: :prepared_product
  has_many :images, -> { order(:position, :id) }, class_name: "PreparedImage", dependent: :destroy, inverse_of: :prepared_product
  # What the letters of its variants stand for (#117; docs/IMPORT.md, "What
  # the letters stand for"). Read through #version_lines_for only.
  has_many :version_lines, -> { order(:label, :id) }, class_name: "PreparedVersionLine", dependent: :destroy, inverse_of: :prepared_product
  # In the order the pipeline created them, which is the order they run in:
  # reasons are listed in that order.
  has_many :steps, -> { order(:id) }, class_name: "ImportStep", dependent: :destroy, inverse_of: :prepared_product
  has_many :decisions, class_name: "ImportDecision", dependent: :destroy, inverse_of: :prepared_product
  # The shop's product this one is. It outlives everything: without it the
  # import would create the product a second time.
  has_one :shop_product, dependent: :restrict_with_exception, inverse_of: :prepared_product
  has_many :shop_variants, through: :shop_product
  # The scheduled run's one attempt to create it (stage drafts, #28): kept
  # for good, so that the run never sets out to create it again.
  has_one :scheduled_draft, dependent: :restrict_with_exception, inverse_of: :prepared_product
  # Since when it waits for its turn as a side product (#121): one row,
  # written by the scheduled run and kept for good; it goes with the product.
  has_one :draft_wait, inverse_of: :prepared_product
  # The scheduled run's one attempt to activate it (stage activate, #29):
  # kept for good, so that the run never sends it a second status.
  has_one :scheduled_activation, dependent: :restrict_with_exception, inverse_of: :prepared_product
  # The scheduled run's attempts to keep its stock (#30), kept for good.
  has_many :scheduled_maintenances, dependent: :restrict_with_exception, inverse_of: :prepared_product
  # Products of the shop a person said are other statues than this one.
  # Losing them only brings back what they lifted.
  has_many :other_statues, -> { order(:id) }, dependent: :delete_all, inverse_of: :prepared_product
  # What was written to the shop for it, and every dry run.
  has_many :shop_pushes, dependent: :delete_all
  # What a person asked for in the admin interface (ShopPreviewJob, ShopPushJob).
  has_many :shop_push_requests, dependent: :delete_all
  # New listings that may be this product's successor, and products of the
  # shop this one's listing may succeed (docs/IMPORT.md, "A successor listing").
  has_many :successor_candidates, -> { order(:id) }, dependent: :delete_all, inverse_of: :prepared_product
  has_many :predecessor_candidates, -> { order(:id) }, class_name: "SuccessorCandidate", foreign_key: :successor_id,
                                                        dependent: :delete_all, inverse_of: :successor

  validates :import_key, presence: true, uniqueness: true
  validates :state, inclusion: { in: STATES }
  validates :eligibility, inclusion: { in: ELIGIBILITIES }
  validates :hold, inclusion: { in: HOLDS }, allow_nil: true
  # Main or side, where a person set the product apart from its franchise
  # (#121; Imports::Decisions#set_standing); nil: as its franchise. Read
  # through Imports::Standing only. No prepared field: no step writes it.
  validates :standing, inclusion: { in: Imports::Standing::VALUES }, allow_nil: true
  validates :first_image_sha256, :second_image_sha256, format: { with: /\A[0-9a-f]{64}\z/ }, allow_nil: true

  # What the import prepares, or did: every list and number about the
  # preparation leaves out the products taken in for their stock alone.
  scope :prepared_for_shop, -> { where("prepared_products.hold IS DISTINCT FROM 'stock_only'") }
  scope :in_state, ->(state) { where(state: state) }
  # In review although the shop sells it: once it is published there, what the
  # review said no longer waits for a person (owner, 2026-12-30, #180). The
  # state itself stays, and so does what follows from it.
  PUBLISHED_IN_REVIEW = "(prepared_products.state = 'review' AND EXISTS (SELECT 1 FROM shop_products " \
                        "WHERE shop_products.prepared_product_id = prepared_products.id AND #{ShopProduct::ACTIVE} IS TRUE))".freeze
  # What the tab of a state lists: the products in it, in "review" without those.
  scope :on_tab, ->(state) { state == "review" ? in_state(state).where("NOT #{PUBLISHED_IN_REVIEW}") : in_state(state) }

  # { state => number on its tab } of a scope, and how many it has in all, in one query.
  Tabs = Data.define(:counts, :total)
  def self.tabs
    rows = group(:state).pluck(:state, Arel.sql("COUNT(*)"), Arel.sql("COUNT(*) FILTER (WHERE NOT #{PUBLISHED_IN_REVIEW})"))
    Tabs.new(counts: rows.to_h { |state, _, shown| [ state, shown ] }.reject { |_, shown| shown.zero? }, total: rows.sum { |_, all, _| all })
  end

  # Either side of an open proposal of a successor listing.
  scope :successor_proposed, -> { where(id: SuccessorCandidate.open.select(:prepared_product_id)).or(where(id: SuccessorCandidate.open.select(:successor_id))) }

  STATES.each { |name| define_method(:"#{name}?") { state == name } }

  def held? = hold.present?
  def paused? = hold == "paused"
  def ruled_out? = hold == "excluded"
  def joined? = hold == "joined"
  def stock_only? = hold == "stock_only"

  # A preparation was asked for in the admin interface and has not ended.
  # A request nobody picked up for this long is not waited for any more.
  def run_pending?(now = Time.current) = run_requested_at.present? && run_requested_at > now - 10.minutes

  # Review reasons nobody accepted yet.
  def open_review_reasons = review_reasons.reject { |entry| entry["acknowledged"] }

  def step(name) = steps.detect { |step| step.name == name.to_s }
  def approved_images = images.select(&:approved?)

  # The approved images in the order the shop is to show them: the first
  # and the second where they are placed, the rest in the supplier's order
  # (Imports::ImageOrder.arrange, the one reader of that order).
  def shop_images = Imports::ImageOrder.arrange(images.to_a, first: first_image_sha256, second: second_image_sha256)
  def active_variants = variants.select(&:active?)

  # The lines that say what the letters of its variants stand for, as the
  # shop gets them in a language: [[label, text], …] for the labels its
  # active variants hold (Imports::VersionLines.shown, the one reader).
  def version_lines_for(language = "en") = Imports::VersionLines.shown(version_lines.to_a, active_variants.to_a, language: language)
end
