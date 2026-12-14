module Imports
  module Successors
    # An open proposal that no longer stands lapses (#71; owner, 2026-12-14:
    # a pause or an exclusion of either listing ends a proposal, it comes
    # back at the next run of the step where the rule still names the pair,
    # and there is no time limit; docs/IMPORT.md, "When a proposal lapses").
    # The only code that sets a row "lapsed".
    #
    # * reason: why a row no longer stands, read from both prepared products
    #   as the database has them; nil while it stands. Each cause is defined
    #   here once, for every caller.
    # * call: lapses the open rows among those given that have a reason,
    #   records the reason and the time on the row, writes a log entry on
    #   both products and, unless told otherwise, makes the step "successor"
    #   of the row's new side due again. Deletes nothing.
    # * sweep: every open row, under the locks of both products; for the
    #   one-off task after the deploy (bin/rails imports:lapse_proposals).
    #
    # Its callers: Imports::Decisions (a pause, an exclusion, a link, an
    # unlink, an undo), Join (another proposal joined), Imports::Pipeline
    # (what the synchronisation or a step changed about the new listing) and
    # the step "successor" (a pair the rule no longer names). Only the step
    # opens a lapsed row again. It asks no model and contacts nobody.
    module Lapse
      ACTION = "lapse_successor".freeze

      # A hold of the product of the shop, and of the new listing's product.
      # A join on either side ends the other proposals of both.
      PRODUCT_HOLDS = { "paused" => "product_paused", "excluded" => "product_excluded", "joined" => "another_joined" }.freeze
      LISTING_HOLDS = { "paused" => "listing_paused", "excluded" => "listing_excluded", "joined" => "another_joined" }.freeze

      # lapsed: the rows that lapsed; standing: how many stay open; busy: how
      # many were left because a product of theirs is being worked on.
      Sweep = Data.define(:lapsed, :standing, :busy)

      module_function

      # The first cause that applies, or nil: the row stands. In this order:
      # the hold of the product of the shop; it has no product of the shop;
      # it reads another listing than the row names (only where the row
      # names one); the hold of the new listing's product; it has a product
      # of the shop; its listing is gone; a step excluded it. An exclusion
      # of the product of the shop is not read: once its listing is gone it
      # is excluded itself (supplier_delisted), and that is what a successor
      # is proposed for. The rule is not asked.
      def reason(row)
        product = PreparedProduct.includes(:shop_product, :supplier_product).find(row.prepared_product_id)
        successor = PreparedProduct.includes(:shop_product, :supplier_product).find(row.successor_id)

        PRODUCT_HOLDS[product.hold] ||
          ("product_unlinked" if product.shop_product.nil?) ||
          ("product_listing_changed" if row.former_product_id && product.supplier_product&.id != row.former_product_id) ||
          LISTING_HOLDS[successor.hold] ||
          ("listing_in_shop" if successor.shop_product) ||
          ("listing_gone" if successor.supplier_product&.delisted?) ||
          ("listing_ruled_out" if successor.exclusion_reasons.any?)
      end

      # rows: a relation. Its open rows are locked in ID order, inside the
      # caller's transaction or one of their own. reason: the cause for all
      # of them, where the caller knows it; else each row's own (#reason),
      # else fallback. A row without any stays open. by: who is logged;
      # cause: what made the call (a decision's action, "preparation",
      # "step", "sweep"). rearm: the step "successor" of each row's new side
      # is due again (its record forgets its input), so that a stop of that
      # step nobody can end does not stay; false only inside that step's own
      # run, which would otherwise be due after every lapse. Returns the
      # rows that lapsed; a second call lapses nothing and logs nothing.
      def call(rows, by:, cause:, reason: nil, fallback: nil, rearm: true, run_key: nil)
        SuccessorCandidate.transaction do
          rows.where(status: "open").order(:id).lock.to_a.filter_map do |row|
            code = reason || self.reason(row) || fallback
            next unless code

            lapse!(row, code, by: by, cause: cause, rearm: rearm, run_key: run_key)
            row
          end
        end
      end

      # Every open row, one at a time, under the locks of both products (the
      # lower ID first). A row a product of which is being worked on is left
      # for the next time.
      def sweep(by:)
        lapsed = []
        standing = 0
        busy = 0
        SuccessorCandidate.where(status: "open").order(:id).pluck(:id, :prepared_product_id, :successor_id).each do |id, product_id, successor_id|
          products = PreparedProduct.where(id: [ product_id, successor_id ]).order(:id).to_a
          outcome = both_locked(products) do
            done = call(SuccessorCandidate.where(id: id), by: by, cause: "sweep")
            lapsed.concat(done)
            done.any? ? :lapsed : :standing
          end
          standing += 1 if outcome == :standing
          busy += 1 if outcome == :busy
        end
        Sweep.new(lapsed: lapsed, standing: standing, busy: busy)
      end

      def lapse!(row, code, by:, cause:, rearm:, run_key:)
        now = Time.current
        row.update!(status: "lapsed", lapse_reason: code, lapsed_at: now)
        shared = {
          "candidate" => row.id, "reason" => code, "cause" => cause, "listing" => row.product_id, "former_listing" => row.former_product_id, "run" => run_key
        }
        shared["exclusions"] = PreparedProduct.find(row.successor_id).exclusion_reasons.map { |entry| entry["code"] } if code == "listing_ruled_out"
        shared.compact!
        ImportDecision.create!(prepared_product_id: row.prepared_product_id, action: ACTION, decided_by: by, details: shared.merge("successor" => row.successor_id), created_at: now)
        ImportDecision.create!(prepared_product_id: row.successor_id, action: ACTION, decided_by: by, details: shared.merge("product" => row.prepared_product_id), created_at: now)
        ImportStep.where(prepared_product_id: row.successor_id, name: Steps::CompareSuccessor.step_name).update_all(input_fingerprint: nil) if rearm
        EventLog.info("import.successor_lapsed", candidate: row.id, prepared_product: row.prepared_product_id, successor: row.successor_id, reason: code, cause: cause)
      end

      # Yields under the try-locks of the products, in their order; :busy
      # where one is not free.
      def both_locked(products, &block)
        return block.call if products.empty?

        first, *rest = products
        Lock.with_prepared_product(first) do |acquired|
          next :busy unless acquired

          both_locked(rest, &block)
        end
      end
    end
  end
end
