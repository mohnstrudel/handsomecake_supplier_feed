# A fixed amount in euros a person took off the price of a variant of the
# shop (owner, 2026-12-10; docs/SHOPIFY.md, "Discounts"). Entered, changed
# and ended through Imports::Decisions; written to the shop by the
# maintenance run alone (Discounts::Policy), which records here what it
# wrote: regular_price_eur as the compare-at price, sale_price_eur as the
# price.
#
# ends_on is the last day the discount holds, in BUSINESS_TIME_ZONE: it is
# over from the next day on. What a row says follows from the database and
# the business day alone, so that a list or a later scheduled run can ask
# it without the shop.
#
# A closed row is not changed, and no row is deleted.
class Discount < ApplicationRecord
  STATES = %w[waiting in_shop over_in_shop lapsed closed].freeze

  belongs_to :shop_variant, inverse_of: :discounts

  validates :amount_eur, numericality: { greater_than: 0 }
  validates :entered_by, presence: true
  validates :shop_variant_id, uniqueness: { conditions: -> { where(closed_at: nil) }, message: "has an open discount already" }, if: -> { closed_at.nil? }

  scope :not_closed, -> { where(closed_at: nil) }
  scope :closed, -> { where.not(closed_at: nil) }

  def readonly? = persisted? && closed_at_in_database.present?
  def destroy = raise(ActiveRecord::ReadOnlyRecord, "A discount is ended, never deleted.")
  def delete = destroy

  # Whether the discount holds on that day: no person took it back, and its
  # last day, if it has one, has not passed.
  def on?(day) = ended_at.nil? && (ends_on.nil? || day <= ends_on)

  def ended? = ended_at.present?
  def written? = written_at.present?
  def closed? = closed_at.present?

  # waiting: on, and no run wrote it yet. in_shop: on, and written.
  # over_in_shop: no longer on, and the shop still has it: a run puts the
  # price back. lapsed: over before any run wrote it. closed: out of the
  # shop, or never in it.
  def state(day)
    if closed? then "closed"
    elsif on?(day) then written? ? "in_shop" : "waiting"
    else written? ? "over_in_shop" : "lapsed"
    end
  end

  # Whether a maintenance run would write something for it, as far as the
  # database knows: a discount to start, one to end, or another amount
  # than the one written. What the shop and the plan say now is the run's
  # to read.
  def run_due?(day)
    case state(day)
    when "waiting", "over_in_shop" then true
    when "in_shop" then sale_price_eur != regular_price_eur - amount_eur
    else false
    end
  end

  # The first day the discount does not hold: the day a person took it
  # back, or the day after its last day, whichever came first. Nil while
  # neither is set.
  def over_from
    [ (FeedSettings.business_day(ended_at) if ended_at), (ends_on + 1 if ends_on) ].compact.min
  end
end
