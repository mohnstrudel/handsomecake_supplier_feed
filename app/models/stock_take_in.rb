# What a person asked for one product of the shop on the page "Take in for
# the stock" (#51; docs/SHOPIFY.md, "Taken in for the stock"), and what came
# of it. One row per product of the shop:
#
#   asked      the page of its listing is to be read: the hourly
#              synchronisation does it, a portion an hour
#              (Synchronization::StockListings)
#   read       that page was read
#   confirmed  the pairs are to be written: StockTakeInJob does it at once
#   taken_in   it is linked and paired, on the hold "stock_only"
#   refused    not done; problem says why
#
# The row decides nothing: whether a product may be taken in is worked out
# each time (OlderProducts::TakeIns), and the link is the one of shop_products.
class StockTakeIn < ApplicationRecord
  STATES = %w[asked read confirmed taken_in refused].freeze
  # may_be_new:     nothing shows that the listing is old: read now it would stand among the new ones
  # not_read:       its page could not be read, FAILURES times
  # listing_gone:   the supplier's page is gone
  # shop_missing:   the shop no longer has the product
  # shop_changed:   the product or its variants are not what the page showed
  # listing_changed: the listing's variants are not what the page showed
  # shop_not_asked: the shop could not be asked, or another one is configured
  # busy:           somebody or something worked on the product at that moment
  # not_possible:   the decision was refused: the listing or the product is linked elsewhere
  PROBLEMS = %w[may_be_new not_read listing_gone shop_missing shop_changed listing_changed shop_not_asked busy not_possible].freeze
  FAILURES = 3
  # A confirmed row its job has not finished by then is not waited for.
  WAIT = 10.minutes

  belongs_to :supplier

  validates :shopify_product_id, format: { with: ShopProduct::ID }, uniqueness: true
  validates :state, inclusion: { in: STATES }
  validates :problem, inclusion: { in: PROBLEMS }, allow_nil: true
  validates :card_external_id, :product_title, :requested_by, :requested_at, presence: true

  STATES.each { |name| define_method(:"#{name}?") { state == name } }

  # The listings to read, those of products with units on offer first.
  scope :queue, -> { where(state: "asked").order(units: :desc, id: :asc) }

  # Whose listing, while its page was never read, StockListings alone reads:
  # those asked for, and those it gave up, until a person asks again.
  scope :reads_itself, -> { where(state: "asked").or(where(state: "refused", problem: "not_read")) }

  def pending?(now = Time.current) = confirmed? && requested_at > now - WAIT

  def finish!(state, problem: nil, now: Time.current) = update!(state: state, problem: problem, finished_at: now)
end
