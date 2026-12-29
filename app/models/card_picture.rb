# The visual fingerprint of a picture a card of the supplier's catalogue
# shows or showed (#165; docs/SHOPIFY.md, "The pictures of the comparison"):
# the listing's ID, the stored address of the picture as it is, and
# Images::Fingerprint as text. No picture is kept.
#
# A row per address. Rows are only added: a card that gets another picture
# keeps the fingerprint of the one before. Written by the hourly portion
# (Synchronization::CardPictures) alone, read by the page "Shop inventory".
#
# A row is written before its picture is asked for, with the failure
# "Interrupted", so that a file that ends the process is not asked for again
# and again. What may go well another time (AGAIN) is asked for once more a
# day later, ATTEMPTS times in all; a file that is gone, is refused, is no
# picture or is too large is not, unless the card gets another address. A fingerprint of
# an earlier version is due again.
class CardPicture < ApplicationRecord
  AGAIN = [ "Interrupted", *Images::SmallFile::UNANSWERED.map(&:name), "Http::RateLimitedError" ].freeze
  AGAIN_AFTER = 1.day
  ATTEMPTS = 3
  # A longer address does not fit an index, and no supplier has one.
  LONGEST = 2_000

  belongs_to :supplier

  # The addresses of the pictures the supplier's cards show: those of the
  # catalogue walks' cards, and of the listings the synchronisation met
  # that have no card.
  SHOWN = <<~SQL.squish.freeze
    SELECT external_id, thumbnail_url AS url, last_seen_at FROM catalog_cards
    WHERE supplier_id = :supplier AND thumbnail_url <> '' AND length(thumbnail_url) <= #{LONGEST}
    UNION ALL
    SELECT external_id, thumbnail_url, last_seen_at FROM products
    WHERE supplier_id = :supplier AND external_id IS NOT NULL AND delisted_at IS NULL AND thumbnail_url <> '' AND length(thumbnail_url) <= #{LONGEST}
      AND NOT EXISTS (SELECT 1 FROM catalog_cards WHERE catalog_cards.supplier_id = products.supplier_id AND catalog_cards.external_id = products.external_id)
  SQL

  Figures = Data.define(:cards, :read, :failed, :latest)

  class << self
    # [ [ a listing's ID, the address ] ] of the pictures to ask for, those
    # seen on the catalogue last first.
    def due(supplier, now: Time.current)
      connection.select_rows(sanitize_sql_array([ <<~SQL.squish, { supplier: supplier.id, again: AGAIN, attempts: ATTEMPTS, before: now - AGAIN_AFTER, current: "#{Images::Fingerprint::VERSION}:%" } ]))
        SELECT shown.external_id, shown.url FROM (#{SHOWN}) shown
        LEFT JOIN card_pictures pictures ON pictures.supplier_id = :supplier AND pictures.external_id = shown.external_id AND pictures.url = shown.url
        WHERE pictures.id IS NULL OR (pictures.failure IN (:again) AND pictures.attempts < :attempts AND pictures.read_at < :before) OR pictures.fingerprint NOT LIKE :current
        ORDER BY shown.last_seen_at DESC NULLS LAST, shown.external_id DESC
      SQL
    end

    # Whether an address was asked for and is not due again (.due), but for
    # what may go well a day later: read, or not to be had.
    def settled?(fingerprint, failure, attempts)
      return !(AGAIN.include?(failure) && attempts < ATTEMPTS) if failure

      fingerprint.to_s.start_with?("#{Images::Fingerprint::VERSION}:")
    end

    # How many cards show a picture, of how many it was read, why the others
    # could not be ({ class => number }), and when one was read last.
    def figures(supplier)
      rows = connection.select_rows(sanitize_sql_array([ <<~SQL.squish, { supplier: supplier.id } ]))
        SELECT CASE WHEN pictures.id IS NULL THEN 'due' WHEN pictures.failure IS NULL THEN 'read' ELSE pictures.failure END, COUNT(*), MAX(pictures.read_at) FROM (#{SHOWN}) shown
        LEFT JOIN card_pictures pictures ON pictures.supplier_id = :supplier AND pictures.external_id = shown.external_id AND pictures.url = shown.url
        GROUP BY 1
      SQL
      counts = rows.to_h { |state, count, _| [ state, count ] }
      Figures.new(cards: counts.values.sum, read: counts.fetch("read", 0), failed: counts.except("read", "due"), latest: rows.filter_map(&:last).max)
    end
  end
end
