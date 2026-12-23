module Synchronization
  class CatalogueWalk
    # The one writer of catalog_cards: what a page's cards show, one row per
    # listing, and which complete walk saw a card last. A card seen again
    # keeps the walk that saw it first and takes what the card shows now; a
    # title, a picture or an address it no longer shows stays as it was; the
    # date of its picture moves earlier only, as a product's does
    # (Synchronization::FirstPicture).
    module Cards
      ON_SEEN_AGAIN = <<~SQL.squish.freeze
        url = COALESCE(EXCLUDED.url, catalog_cards.url),
        title = COALESCE(EXCLUDED.title, catalog_cards.title),
        thumbnail_url = COALESCE(EXCLUDED.thumbnail_url, catalog_cards.thumbnail_url),
        first_picture_at = LEAST(catalog_cards.first_picture_at, EXCLUDED.first_picture_at),
        kind = EXCLUDED.kind,
        button = EXCLUDED.button,
        last_seen_walk_id = EXCLUDED.last_seen_walk_id,
        last_seen_at = EXCLUDED.last_seen_at,
        updated_at = EXCLUDED.updated_at
      SQL

      module_function

      def upsert(supplier, walk, entries, now:)
        rows = entries.map do |entry|
          {
            supplier_id: supplier.id, external_id: entry.external_id, url: entry.url, title: entry.title,
            thumbnail_url: entry.thumbnail_url,
            first_picture_at: FirstPicture.read(supplier, external_id: entry.external_id, urls: [ entry.thumbnail_url ], now: now),
            kind: known(entry.raw["kind"], CatalogCard::KINDS), button: known(entry.raw["button"], CatalogCard::BUTTONS),
            first_seen_walk_id: walk.id, last_seen_walk_id: walk.id, last_seen_at: now, created_at: now, updated_at: now
          }
        end
        return if rows.empty?

        CatalogCard.upsert_all(rows, unique_by: %i[supplier_id external_id], record_timestamps: false, on_duplicate: Arel.sql(ON_SEEN_AGAIN))
      end

      # The walk became complete: its cards are what the catalogue shows.
      def complete(walk) = CatalogCard.seen_by(walk).update_all(last_complete_walk_id: walk.id)

      def known(value, values) = values.include?(value) ? value : nil
    end
  end
end
