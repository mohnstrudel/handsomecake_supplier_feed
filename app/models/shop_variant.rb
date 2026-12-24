# Which variant of the shop a prepared variant is, and what the import knows
# about its stock there (docs/SHOPIFY.md, "Stock").
#
# basis: created, the import created the variant with the product; paired,
# the shop had it and the completion paired it with the prepared variant
# unambiguously (Shopify::Completion).
#
# A variant is managed from managed_since on, at location_id: the import
# writes its stock there, and nobody else is meant to. A variant the import
# created is managed from its creation; one of a product the shop had is
# observed only, until a person took its stock over (Imports::Decisions).
#
# giving_back_since: a person gave the stock back to the shop (the undo of a
# take-over, Imports::Decisions#give_stock_back). The variant stays managed
# until what the import changed is put back; then it is only observed again.
#
# stock_sent, stock_sent_at: the stock write that was sent and whose answer
# is not known, recorded before it is sent (Shopify::Maintenance). See
# #stock_sent!.
#
# shop_available is the latest quantity the shop stated at the location,
# shop_available_at the time the shop gives for it. An older statement never
# replaces a newer one: a webhook can arrive after a reading that already
# knew more.
class ShopVariant < ApplicationRecord
  ID = %r{\Agid://shopify/ProductVariant/\d+\z}
  ITEM = %r{\Agid://shopify/InventoryItem/\d+\z}
  BASES = %w[created paired].freeze
  READ_VIA = %w[reading webhook push].freeze

  # How long after a stock write without an answer the shop is asked what
  # became of it: longer than a request takes. And how far the shop's clock
  # may be off when its time says that nothing changed since.
  SETTLES_AFTER = 1.minute

  belongs_to :prepared_variant
  belongs_to :shop_product
  has_many :stock_entries, -> { order(:id) }, dependent: :restrict_with_exception, inverse_of: :shop_variant
  has_many :purchases, -> { order(:id) }, dependent: :restrict_with_exception, inverse_of: :shop_variant
  has_many :discounts, -> { order(:id) }, dependent: :restrict_with_exception, inverse_of: :shop_variant

  validates :shopify_variant_id, format: { with: ID }, uniqueness: true
  validates :inventory_item_id, format: { with: ITEM }, uniqueness: true
  validates :prepared_variant_id, uniqueness: true
  validates :basis, inclusion: { in: BASES }
  validates :shop_read_via, inclusion: { in: READ_VIA }, allow_nil: true

  scope :managed, -> { where.not(managed_since: nil) }

  def managed? = managed_since.present?

  # Given back by a person, and not put back in the shop yet.
  def giving_back? = giving_back_since.present?

  # What the import offered: the sum of what it wrote and what it took over
  # (StockEntry.counting: from the latest take-over on).
  def offered = stock_entries.counting.sum(:change)

  # What the shop had when a person took the stock over; nil where nobody did.
  def had_at_take_over = stock_entries.where(reason: "take_over").last&.quantity_after

  # Whether the import created the variant with its product. Then the shop
  # never had a unit of it the import does not know of.
  def created? = basis == "created"

  # The units bought that count (Purchase). For a variant the import
  # created: every purchase, whatever its date, because nothing was in the
  # shop before that a purchase could be counted twice against. For one
  # that was taken over: the units a person stated then, and every other
  # purchase from purchases_count_from on; an older one is in the stated
  # number already. Nothing counts while the import does not manage the
  # variant.
  def purchased = managed? ? purchases.counting.sum(:quantity) : 0

  # { variant ID => { purchased:, offered: } } of many variants, by the
  # rules of the two methods above, in two queries whatever their number.
  def self.ledger(ids)
    purchased = Purchase.counting.where(shop_variant_id: ids).group(:shop_variant_id).sum(:quantity)
    offered = StockEntry.counting.where(shop_variant_id: ids).group(:shop_variant_id).sum(:change)
    ids.index_with { |id| { purchased: purchased.fetch(id, 0), offered: offered.fetch(id, 0) } }
  end

  # Whether a purchase of that day would count.
  def counts_from?(date) = managed? && (created? || date >= purchases_count_from)

  # What the stock rule says this variant's stock should be, from what the
  # shop last stated (Stock::Policy). A list hands in the numbers of the
  # ledger it read for all its variants at once (.ledger). A variant that is
  # being given back follows no rule any more, whatever the supplier says.
  def decision(supplier, may_refill: true, available: shop_available, purchased: self.purchased, offered: self.offered)
    return Stock::Policy.unanswered if stock_unanswered?
    return Stock::Policy.put_back(had: had_at_take_over, offered: offered, available: available) if giving_back?

    Stock::Policy.call(purchased: purchased, offered: offered, available: available, supplier: supplier, may_refill: may_refill)
  end

  # --- a stock write and its answer (docs/SHOPIFY.md, "A write without an answer") ---

  # Right before a stock write is sent, committed on its own: what came of
  # it is not known until the shop answered.
  def stock_sent!(from:, to:, reason:, run_id:, by:, now:)
    update!(stock_sent: { "from" => from, "to" => to, "reason" => reason, "run_id" => run_id, "by" => by }, stock_sent_at: now)
  end

  # The shop answered: it took the write, or refused it and wrote nothing.
  def stock_answered! = update!(stock_sent: nil, stock_sent_at: nil)

  # A write was sent, and neither an answer nor a reading said what became
  # of it: until then nothing is written.
  def stock_unanswered? = managed? && !stock_sent.nil? && !stock_sent.key?("settled")

  # A write without an answer that no reading could settle, or that was to
  # put the stock back: what a person is told (Admin::StockHelper).
  def stock_answer_lost? = !stock_sent.nil?

  # What the import changed nothing of since the take-over, by the ledger,
  # by the shop's number read after its last write, and with no write open:
  # giving it back needs no write.
  def as_taken_over?
    had = had_at_take_over
    last = stock_entries.where.not(reason: "take_over").counting.maximum(:created_at)
    !had.nil? && offered == had && !stock_unanswered? && !shop_available.nil? && shop_available <= had && (last.nil? || (!shop_read_at.nil? && shop_read_at >= last))
  end

  # The stock is the shop's again: nothing is left to put back.
  def given_back!
    update!(managed_since: nil, managed_by: nil, purchases_count_from: nil, giving_back_since: nil, giving_back_by: nil)
    EventLog.info("stock.given_back", shop_variant: shopify_variant_id)
  end

  # A quantity the shop stated. Returns false, and keeps what it has, when
  # it knows a newer one, or when the quantity is another location's than
  # the one the import manages the variant at. location: where it was read;
  # for a variant that is only observed it becomes the variant's.
  #
  # A stock that is being given back is the shop's once the shop states the
  # number it is to get, whoever set it.
  #
  # A reading, not a webhook (one may come late), also settles a write that
  # got no answer (#settle_stock_sent).
  #
  # Under the row's lock: a webhook and a reading of the same variant may
  # arrive at once.
  def record_shop_quantity!(available, at:, via:, location: nil, read_at: Time.current)
    raise ArgumentError, "unknown source #{via}" unless READ_VIA.include?(via)

    with_lock do
      if at.nil? || (shop_available_at && at < shop_available_at) || (managed? && location && location != location_id)
        false
      else
        attributes = { shop_available: available, shop_available_at: at, shop_read_at: read_at, shop_read_via: via }
        attributes[:location_id] = location if location && !managed?
        update!(attributes)
        settle_stock_sent(available, at: at, read_at: read_at) if stock_unanswered? && via != "webhook" && read_at >= stock_sent_at + SETTLES_AFTER
        given_back! if giving_back? && !stock_unanswered? && !decision(nil).write?(available)
        true
      end
    end
  end

  # The variant's number, as the shop shows it in its admin.
  def number = shopify_variant_id[/\d+\z/]

  private

  # What became of a write without an answer, from the number the shop
  # states now and since when it has it.
  #
  # * A write that puts a stock back is sent once, whatever became of it:
  #   the stock is the shop's now, and the page says what was sent.
  # * The shop's number is older than the write: nothing arrived.
  # * A raise counts as offered. Either the shop has more than before, so it
  #   arrived; or it has not, and the units may have arrived and been sold.
  #   Counted as offered they count as sold, and are not offered again.
  # * A lowering is not entered: where the shop has as few as it asked for or
  #   fewer, what it may have taken away counts as sold.
  #   Both ways the import may offer too few of the owner's units, never too
  #   many; the page says so.
  def settle_stock_sent(available, at:, read_at:)
    from, to = stock_sent.values_at("from", "to")
    EventLog.warn("stock.answer_lost", shop_variant: shopify_variant_id, from: from, to: to, shop: available)
    if stock_sent["reason"] == "put_back"
      update!(stock_sent: stock_sent.merge("settled" => "once"))
      return given_back!
    end
    return stock_answered! if at < stock_sent_at - SETTLES_AFTER

    if to > from
      stock_entries.create!(reason: stock_sent["reason"], quantity_before: from, quantity_after: to, change: to - from, location_id: location_id, run_id: stock_sent["run_id"],
                            recorded_by: stock_sent["by"], details: { "answer" => "lost", "shop" => available }, created_at: stock_sent_at)
      return stock_answered! if available > from
    elsif available > to
      return stock_answered!
    end
    update!(stock_sent: stock_sent.merge("settled" => "assumed"))
  end
end
