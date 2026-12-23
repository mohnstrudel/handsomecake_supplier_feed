module Synchronization
  class CatalogueWalk
    # The two checks a complete walk is counted for, once, when it completes.
    # They read the database and decide nothing.
    module Counts
      # A listing counts as read lately where its page was read within this
      # time before the walk started.
      READ_WITHIN = 7.days
      NUMERIC_ID = "catalog_cards.external_id ~ '^[0-9]{1,18}$'".freeze
      EARLIEST_ABOVE = "MIN(catalog_cards.first_picture_at) OVER (ORDER BY CAST(catalog_cards.external_id AS bigint) DESC " \
                       "ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING)".freeze
      NO_CARD = "NOT EXISTS (SELECT 1 FROM catalog_cards WHERE catalog_cards.supplier_id = products.supplier_id " \
                "AND catalog_cards.external_id = products.external_id AND catalog_cards.last_seen_walk_id = ?)".freeze

      module_function

      # The listings the app knew before the walk and has read lately, found
      # each time, whose card the walk did not see. Near 0 where the
      # catalogue the walk reads holds every listing.
      def known_not_seen(walk)
        Product.where(supplier_id: walk.supplier_id, delisted_at: nil, consecutive_not_found: 0)
               .where.not(external_id: nil)
               .where(first_seen_at: ...walk.started_at, last_scraped_at: (walk.started_at - READ_WITHIN)..)
               .where(NO_CARD, walk.id).count
      end

      # The cards whose picture is later than that of a card with a higher
      # ID. The supplier's IDs ascend, so such a card's pictures were
      # replaced: its date is that of the replacement (the known limit of
      # first_picture_at).
      def dates_out_of_order(walk)
        dated = CatalogCard.seen_by(walk).where.not(first_picture_at: nil).where(NUMERIC_ID)
                           .select(:first_picture_at, "#{EARLIEST_ABOVE} AS earliest_above")
        CatalogCard.unscoped.from(dated, :dated).where("dated.first_picture_at > dated.earliest_above").count
      end
    end
  end
end
