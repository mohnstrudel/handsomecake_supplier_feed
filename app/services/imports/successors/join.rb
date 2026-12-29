module Imports
  module Successors
    # What a join changes in the import tables, and what its undo puts back
    # (Imports::Decisions#join_successor, #undo_join). It runs under the
    # locks of both prepared products and inside their transaction; it
    # writes import tables only: no step runs, no model is asked, nothing of
    # the shop and nothing of the supplier is touched.
    #
    # A join:
    # 1. the product's primary listing becomes an alias, and the new listing
    #    its primary listing;
    # 2. each paired variant of the product takes the key of the new
    #    listing's variant, and its base source points to that variant
    #    (replaced, not added); a variant without a pair keeps its source and
    #    gets a key no listing has (#tombstone), so that the step "variants"
    #    never takes it for a variant of the new listing. Keys are written in
    #    two passes, so that no two rows share one at any moment. The shop's
    #    variants, the ledger, prices and surcharges stay with the same rows;
    # 3. the prepared product of the new listing loses its source and is
    #    held "joined"; its variants are withdrawn and give up a SKU a person
    #    did not set.
    #
    # A product taken in for its stock keeps its hold ("stock_only"; #170):
    # its stock follows the new listing and nothing is prepared, so the names
    # of its variants stay what they were, and a variant without a pair that
    # the shop does not have is withdrawn here, since no step does it. The
    # log keeps what the new listing said of its variants, so that a pair the
    # supplier's page loses for a while is made again
    # (OlderProducts::PairAgain). A variant of the shop without a pair stays
    # with the old listing for good, whether the supplier's row behind it is
    # there or not: its key names that listing (.listing_of), and the stock
    # rule follows it there (Stock::Supply), never to the new listing.
    #
    # The details it returns are the product's log entry: everything the
    # undo needs.
    class Join
      PREFIX = "former".freeze

      # A key no listing has: the variant of a listing that is not read any
      # more.
      def self.tombstone(listing_id, key) = "#{PREFIX}:#{listing_id}:#{key}"
      def self.tombstone?(key) = key.to_s.start_with?("#{PREFIX}:")
      # The ID of the listing such a key names, nil for every other key.
      def self.listing_of(key) = key.to_s[/\A#{PREFIX}:(\d+):/, 1]&.to_i
      # Whether a variant with this key stayed with another listing than this one.
      def self.left?(key, listing_id) = listing_of(key).then { |id| !id.nil? && id != listing_id }

      # The key once the pair with a variant of this listing is released
      # (Decisions#release_pair). One that had stayed with an earlier listing
      # and was paired with this one afterwards names the earlier one again:
      # as this one's, which is open, its units would stay on offer for good.
      # Every other key stays as it is.
      def self.released(key, listing_id)
        earlier = key.to_s.delete_prefix("#{PREFIX}:#{listing_id}:")
        tombstone?(earlier) ? earlier : key
      end

      def initialize(product, successor)
        @product = product
        @successor = successor
      end

      # pairs: Rule::Pair. Returns [details of the product's log entry,
      # details of the successor's].
      def join(candidate, pairs:, carried_by:, by:, automatic:, run_key:)
        old_listing = @product.supplier_product
        new_listing = @successor.supplier_product
        existing = @product.variants.reload.map(&:id)
        moved = pairs.map do |pair|
          source = pair.old.base_source
          { "id" => pair.old.id, "key" => pair.old.variant_key, "new_key" => pair.new.variant_key, "source" => source&.id,
            "product_variant" => source&.product_variant_id, "new_product_variant" => supplier_variant(new_listing, pair.new) }
        end
        paired = moved.map { |entry| entry["id"] }
        # One an earlier join left behind keeps its key. For a product taken in for its stock it is logged all the
        # same, with what every other one reads: a person may pair it with the new listing later (Decisions#pair_again).
        buried = @product.variants.reject { |variant| paired.include?(variant.id) || (self.class.tombstone?(variant.variant_key) && !@product.stock_only?) }
                         .map { |variant| { "id" => variant.id, "key" => variant.variant_key, "new_key" => buried_key(old_listing, variant.variant_key) } }

        buried_sources(buried) if @product.stock_only?
        rekey(moved + buried)
        withdraw_unlisted(buried) if @product.stock_only?
        moved.each { |entry| point(entry["id"], entry["source"], entry["new_product_variant"]) }
        sources = move_listing(old_listing, new_listing)
        withdrawn = withdraw_successor(new_listing)

        candidate.update!(status: "joined", carried_by: carried_by, decided_by: by, decided_at: Time.current)
        # The other proposals of both no longer stand. Their third products
        # are not locked: the join changes what their step reads, so it is
        # due anyway, and the lapse makes it due also should the join be
        # undone before it ran.
        Lapse.call(
          SuccessorCandidate.where("prepared_product_id = :product OR successor_id = :successor", product: @product.id, successor: @successor.id).where.not(id: candidate.id),
          by: by, cause: "join_successor", reason: "another_joined", run_key: run_key
        )

        shared = {
          "candidate" => candidate.id, "listing" => new_listing.id, "former_listing" => old_listing.id, "automatic" => automatic,
          "run" => run_key, "carried_by" => carried_by
        }
        [
          shared.merge(
            "successor" => @successor.id, "basis" => candidate.basis, "evidence" => candidate.evidence, "answer" => candidate.answer,
            "variants" => moved, "tombstones" => buried, "existing" => existing, "sources" => sources, "successor_state" => withdrawn,
            "listed" => (OlderProducts::TakeIns.listed(new_listing) if @product.stock_only?)
          ).compact,
          shared.merge("product" => @product.id).compact
        ]
      end

      # Puts back what the join logged: the product's sources, keys and base
      # sources (a variant created since gets a key no listing has first and
      # is withdrawn), and the new product's source, hold and variants. The
      # new product's SKUs are given again by its step "identity". Returns
      # [details of the product's log entry, details of the successor's].
      def undo(candidate, log, by:)
        details = log.details
        new_listing_id = details.fetch("listing")
        former = details.fetch("variants").filter_map { |entry| entry["product_variant"] }.uniq
        gone = former - ProductVariant.where(id: former).pluck(:id)
        # Conservative: a base source is put back exactly or not at all.
        raise Imports::Error, "A variant of the former listing is gone (#{gone.join(', ')}): the join cannot be undone exactly." if gone.any?

        known = details.fetch("existing")
        logged = (details.fetch("variants") + details.fetch("tombstones")).map { |entry| { "id" => entry["id"], "new_key" => entry["key"] } }
        since = @product.variants.reload.reject { |variant| known.include?(variant.id) }
                        .map { |variant| { "id" => variant.id, "new_key" => self.class.tombstone(new_listing_id, variant.variant_key) } }
        rekey(logged + since)
        PreparedVariant.where(id: since.map { |entry| entry["id"] }).find_each { |variant| variant.update!(status: "withdrawn", status_reasons: [ "join_undone" ]) }
        details.fetch("variants").each do |entry|
          next unless PreparedVariant.exists?(id: entry["id"])

          point(entry["id"], entry["source"], entry["product_variant"])
        end
        details.fetch("tombstones").each do |entry|
          next unless PreparedVariant.exists?(id: entry["id"])

          # Where the supplier's row is gone since, the variant has no pair, as without the join.
          point(entry["id"], entry["source"], ProductVariant.where(id: entry["product_variant"]).pick(:id)) if entry.key?("product_variant")
          PreparedVariant.find(entry["id"]).update!(entry.slice("status", "status_reasons")) if entry["status"]
        end
        restore_listing(details)
        restore_successor(details.fetch("successor_state"), new_listing_id)

        candidate.update!(status: "refused", carried_by: nil, decided_by: by, decided_at: Time.current)
        shared = { "candidate" => candidate.id, "listing" => new_listing_id, "former_listing" => details["former_listing"], "join" => log.id }
        [ shared.merge("successor" => @successor.id), shared.merge("product" => @product.id) ]
      end

      private

      # The new listing's variant a prepared variant of it reads: its base
      # source, else the one with its key.
      def supplier_variant(listing, variant)
        variant.base_source&.product_variant_id || listing.variants.detect { |row| row.variant_key == variant.variant_key }&.id or
          raise Imports::Error, "The new listing's variant \"#{variant.variant_key}\" has not been read: prepare the new listing first."
      end

      # entries: { "id" => variant ID, "new_key" => key }. Two passes: first a
      # key no other row has, then the one it takes.
      def rekey(entries)
        changing = entries.reject { |entry| PreparedVariant.where(id: entry["id"], variant_key: entry["new_key"]).exists? }
        changing.each { |entry| PreparedVariant.where(id: entry["id"]).update_all(variant_key: "joining:#{entry['id']}", updated_at: Time.current) }
        changing.each { |entry| PreparedVariant.where(id: entry["id"]).update_all(variant_key: entry["new_key"], updated_at: Time.current) }
        @product.variants.reset
      end

      def buried_key(old_listing, key) = self.class.tombstone?(key) ? key : self.class.tombstone(old_listing.id, key)

      def buried_sources(buried)
        sources = PreparedVariantSource.where(prepared_variant_id: buried.pluck("id"), role: "base").index_by(&:prepared_variant_id)
        buried.each { |entry| sources[entry["id"]].then { |source| entry.merge!("source" => source&.id, "product_variant" => source&.product_variant_id) } }
      end

      # Of those without a pair the ones the shop does not have, with what they were for the undo.
      def withdraw_unlisted(buried)
        @product.variants.reload.each do |variant|
          entry = buried.detect { |one| one["id"] == variant.id }
          next if entry.nil? || variant.shop_variant || variant.withdrawn?

          entry.merge!("status" => variant.status, "status_reasons" => variant.status_reasons)
          variant.update!(status: "withdrawn", status_reasons: [ "not_listed" ])
        end
      end

      # The variant's base source points to product_variant_id: the row is
      # replaced in place, never a second one added.
      def point(variant_id, source_id, product_variant_id)
        # The undo of a join that gave a variant its first pair: it had none before.
        return PreparedVariantSource.where(prepared_variant_id: variant_id, role: "base").destroy_all if product_variant_id.nil?

        source = PreparedVariantSource.find_by(id: source_id, prepared_variant_id: variant_id) ||
                 PreparedVariantSource.find_by(prepared_variant_id: variant_id, role: "base")
        if source
          source.update!(product_variant_id: product_variant_id)
        else
          PreparedVariantSource.create!(prepared_variant_id: variant_id, product_variant_id: product_variant_id, role: "base")
        end
      end

      def move_listing(old_listing, new_listing)
        former = @product.primary_source
        former.update!(role: "alias")
        row = @product.sources.find_by(product_id: new_listing.id)
        before = row&.role
        if row
          row.update!(role: "primary")
        else
          row = @product.sources.create!(product: new_listing, role: "primary", source_url: new_listing.source_url)
        end
        @product.association(:primary_source).reset
        @product.association(:supplier_product).reset
        { "former_primary" => former.id, "former_listing" => old_listing.id, "listing_source" => row.id, "role_before" => before }
      end

      def withdraw_successor(new_listing)
        source = @successor.primary_source
        state = {
          "hold" => @successor.hold, "hold_note" => @successor.hold_note,
          "source" => { "product" => new_listing.id, "role" => source.role, "source_url" => source.source_url },
          "variants" => @successor.variants.map { |variant| { "id" => variant.id, "status" => variant.status, "status_reasons" => variant.status_reasons, "sku" => variant.sku } }
        }
        source.destroy!
        @successor.variants.each do |variant|
          variant.prepare("derived", sku: nil)
          variant.update!(status: "withdrawn", status_reasons: [ "joined" ])
        end
        note = "Joined into prepared product #{@product.id} (\"#{Successors.title_of(@product) || @product.import_key}\"): its listing is read there."
        @successor.update!(hold: "joined", hold_note: note.truncate(500))
        @successor.association(:primary_source).reset
        @successor.association(:supplier_product).reset
        state
      end

      def restore_listing(details)
        sources = details.fetch("sources")
        row = @product.sources.find_by(id: sources["listing_source"])
        if row && sources["role_before"]
          row.update!(role: sources["role_before"])
        elsif row
          row.destroy!
        end
        former = @product.sources.find_by(id: sources["former_primary"])
        if former
          former.update!(role: "primary")
        else
          listing = Product.find(sources.fetch("former_listing"))
          @product.sources.create!(product: listing, role: "primary", source_url: listing.source_url)
        end
        @product.association(:primary_source).reset
        @product.association(:supplier_product).reset
      end

      def restore_successor(state, new_listing_id)
        source = state.fetch("source")
        @successor.sources.create!(product_id: new_listing_id, role: source.fetch("role"), source_url: source.fetch("source_url"))
        state.fetch("variants").each do |entry|
          PreparedVariant.where(id: entry["id"]).find_each { |variant| variant.update!(status: entry["status"], status_reasons: entry["status_reasons"]) }
        end
        @successor.update!(hold: state["hold"], hold_note: state["hold_note"])
        # The SKUs it gave up are given again, by the rule, not taken back
        # from the log: another product may have one of them by now.
        @successor.steps.where(name: "identity").update_all(input_fingerprint: nil)
        @successor.association(:primary_source).reset
        @successor.association(:supplier_product).reset
      end
    end
  end
end
