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
# sent, sent_at: the write that was sent and whose answer is not known,
# recorded before it is sent (#sent!). Until a reading of the shop said what
# became of it (#settle!), the discount is a run's to settle: it is due,
# never lapsed, and stays open where a person ends it.
#
# A closed row is not changed, and no row is deleted.
class Discount < ApplicationRecord
  STATES = %w[waiting in_shop over_in_shop lapsed closed].freeze

  # How long after a write without an answer a reading that shows the values
  # from before says that it did not arrive: longer than a request takes.
  SETTLES_AFTER = ShopVariant::SETTLES_AFTER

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
  # Whether no run can take it out of the shop: the shop no longer had the
  # product when a push last looked, or not the variant when a run last looked
  # at the discounts. From the database; a person closes it
  # (Imports::Decisions#end_discount).
  def out_of_shop?
    link = shop_variant.shop_product
    return true if link.missing?

    look = ShopPush.looked_at_discounts.where(prepared_product_id: link.prepared_product_id).order(:id).last
    look.present? && look.created_at >= created_at && look.notes.any? { |note| note["code"] == VARIANT_MISSING && note["detail"].to_s.start_with?("#{shop_variant.sku || shop_variant.shopify_variant_id}: ") }
  end
  VARIANT_MISSING = "discount_variant_missing".freeze

  # A write was sent, and neither an answer nor a reading said what became of it.
  def unanswered? = !sent.nil?
  # The regular price as far as a run knows it: recorded, or sent.
  def known_regular = regular_price_eur || (BigDecimal(sent["regular"]) if sent)

  # waiting: on, and no run wrote it yet. in_shop: on, and written.
  # over_in_shop: no longer on, and the shop still has it, or may have it
  # (unanswered?): a run puts the price back. lapsed: over before any run
  # wrote it. closed: out of the
  # shop, or never in it.
  def state(day)
    if closed? then "closed"
    elsif on?(day) then written? ? "in_shop" : "waiting"
    else written? || unanswered? ? "over_in_shop" : "lapsed"
    end
  end

  # Whether a maintenance run would write something for it, as far as the
  # database knows: a discount to start, one to end, or another amount
  # than the one written; and always while a write got no answer. What the
  # shop and the plan say now is the run's to read.
  def run_due?(day)
    return true if unanswered?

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

  # --- a write and its answer (docs/SHOPIFY.md, "Discounts") ---------------------

  # Right before the prices are sent, committed on its own: what came of
  # them is not known until the shop answered. from_*: what the shop had.
  def sent!(decision, from_price:, from_compare_at:, run_id:, now:)
    amounts = { "regular" => decision.regular, "price" => decision.price, "compare_at" => decision.compare_at, "from_price" => from_price, "from_compare_at" => from_compare_at }
    update!(sent: { "change" => decision.intent, "run_id" => run_id }.merge(amounts.transform_values { |amount| amount&.to_s("F") }), sent_at: now)
  end

  # The shop took what was sent: an end closes the row, every other change is
  # recorded. at: when it was sent, or answered. A discount a person wants
  # again although its end was sent starts anew: the shop has nothing of it.
  def took!(day, at:)
    regular, price, run = BigDecimal(sent["regular"]), BigDecimal(sent["price"]), sent["run_id"]
    if sent["change"] != "end" then update!(regular_price_eur: regular, sale_price_eur: price, written_at: written_at || at, written_run_id: run, sent: nil, sent_at: nil)
    elsif on?(day) then update!(regular_price_eur: nil, sale_price_eur: nil, written_at: nil, written_run_id: nil, sent: nil, sent_at: nil)
    else update!(closed_at: at, closed_run_id: run, sent: nil, sent_at: nil)
    end
  end

  # The shop refused it, or a reading shows that it did not arrive: the row
  # says what it said before. One a person ended meanwhile, and that never
  # was in the shop, is closed.
  def not_taken!(now:)
    update!(sent: nil, sent_at: nil, closed_at: (now if ended? && !written?))
  end

  # What a reading of the shop says of a write without an answer
  # (Discounts::Policy.answer): exactly what was sent, and it arrived;
  # exactly what the shop had before, and it did not, once a request cannot
  # be under way any more. Returns "arrived" or "not_arrived" where it is
  # settled, "waits" where it is too early to say, and "unclear" where the
  # shop has something else: a person's to settle.
  def settle!(day, price:, compare_at:, now:)
    answer = Discounts::Policy.answer(sent, shop_price: price, shop_compare_at: compare_at)
    return answer if answer == "unclear"
    return "waits" if answer == "not_arrived" && now < sent_at + SETTLES_AFTER

    EventLog.warn("shopify.discount_answer_lost", shop_variant: shop_variant.shopify_variant_id, change: sent["change"], answer: answer)
    answer == "arrived" ? took!(day, at: sent_at) : not_taken!(now: now)
    answer
  end
end
