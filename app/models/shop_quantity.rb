# One number the shop stated of a variant whose stock the import keeps, and
# since when the shop has it, by the shop's clock (#21; docs/SHOPIFY.md,
# "What StoreMate says, variant by variant"). Written by
# ShopVariant#record_shop_quantity! and nowhere else, never changed.
#
# sold: what the import had offered less the number, as the ledger was then.
# A write of the import moves both and not the difference: only a sale, a
# unit that came back, or a person who changed the number in the shop does.
# Below 0 where the shop has more than was offered. The stock rule reads that
# as "nothing sold"; here it is kept as it is, so that a sale behind such a
# number is seen.
#
# lowest_only: a number that came late, or while a write had no answer. It
# counts for the lowest "sold" since a time, never for what is sold now.
#
# Only the rows written since the import keeps the variant count: after an
# undo and a second take-over the ledger starts anew, and an older `sold` is
# of another one.
class ShopQuantity < ApplicationRecord
  # A variant StoreMate has said nothing of, or not for long: rows are kept as
  # they are for this long. Older ones are thinned out (.outdated).
  KEPT = 2.days

  belongs_to :shop_variant, inverse_of: :shop_quantities

  scope :in_order, -> { order(:held_since, :id) }

  def readonly? = persisted?

  # Of the variant's rows, those nothing asks for any more. as_of: until when
  # StoreMate knew the sales at the count in force, nil without one.
  #
  # Kept are the row that held then and every later one. Of what is older than
  # KEPT only that one and the one with the fewest sold stay, so that a
  # StoreMate that is silent for months costs two rows and not all: the lowest
  # "sold" since then stays what it was, and for a later time it comes out the
  # same or lower, which offers too few and never too many.
  def self.outdated(rows, managed_since:, as_of:, now: Time.current)
    rows, gone = rows.partition { |row| row.created_at >= managed_since }
    old_from = held_at(rows, now - KEPT)
    first = as_of ? held_at(rows, as_of) : old_from
    old = rows[first...[ old_from, first ].max]
    # What is sold now is known by the last of these alone.
    now = rows.reverse_each.detect { |row| !row.lowest_only }
    gone + (rows[0...first] + (old - [ old.first, old.min_by(&:sold) ]) - [ now ])
  end

  # The place of the first row with the time of the number that held then; 0 where none did.
  def self.held_at(rows, time)
    held = rows.reverse_each.detect { |row| row.held_since <= time } or return 0
    rows.index { |row| row.held_since == held.held_since }
  end
  private_class_method :held_at

  # SQL, for a row of shop_variants: how many units the shop sold that
  # StoreMate may not know when it knows the sales until `time` (SQL too).
  # NULL where no number is known that held then: nothing can be said.
  #
  # It is what is sold now less the lowest "sold" from the number that held
  # then until now. The lowest and not the first: where a sale was cancelled
  # and another one followed, StoreMate may know the first alone.
  #
  # Two numbers of the same second whose order is not known (two webhooks)
  # both count, now as the higher, then as the lower "sold". The next
  # reading of the shop leaves one of them.
  #
  # Where the newest row is for the lowest only, "sold now" is that of the last
  # other one, or its own where that is more: at least so many are sold.
  def self.sold_since(time)
    mine = ->(row) { "#{row}.shop_variant_id = shop_variants.id AND #{row}.created_at >= shop_variants.managed_since" }
    <<~SQL.squish
      (SELECT now.sold + GREATEST(now.newest - now.sold, 0) - now.lowest FROM
        (SELECT (ARRAY_AGG(log.sold ORDER BY log.held_since DESC, log.sold DESC) FILTER (WHERE NOT log.lowest_only))[1] AS sold,
                (ARRAY_AGG(log.sold ORDER BY log.held_since DESC, log.sold DESC))[1] AS newest,
                MIN(log.sold) FILTER (WHERE log.held_since >= (SELECT MAX(held.held_since) FROM shop_quantities held WHERE #{mine.call('held')} AND held.held_since <= #{time})) AS lowest
         FROM shop_quantities log WHERE #{mine.call('log')}) now)
    SQL
  end

  # The same as a node, for a time that is known.
  def self.sold_since_at(time) = Arel::Nodes::Grouping.new(Arel.sql(sold_since(connection.quote(time))))
end
