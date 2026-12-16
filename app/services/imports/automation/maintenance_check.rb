module Imports
  module Automation
    # What calls for a maintenance run of the scheduled run, and why a
    # product waits (IMPORT_AUTOMATION_STOCK, #30; docs/IMPORT.md, "The
    # stock, by itself"). It reads the database and nothing else: no request,
    # no write. The writer (Maintenances), the page of the scheduled runs,
    # ops:check and the daily report all ask it, so that none of them counts
    # a second way.
    #
    #   check = Imports::Automation::MaintenanceCheck.new(now: Time.current)
    #   check.due                                 # [ Due ], in the order the run takes them
    #   check.refusal(prepared)                   # => Refusal or nil
    #   check.write_refusal(prepared, preview, since: run.started_at)
    #   check.summary                             # => { "lowers" => n, "raises" => n, "waiting" => { code => n }, "first" => [ids] }
    #
    # What calls for a run is a state, not an event: a product is due where
    # a variant the import keeps (ShopVariant.managed) has another number by
    # the stock rule than the shop last stated (Stock::Status, Row#due?). A
    # refill counts only where the product's plan, built from the database
    # without asking the shop, is not blocked: a refill the run would refuse
    # is no reason to look. A sale, a purchase, a new reading of the
    # supplier, a successor proposal: each changes that comparison, and none
    # needs a signal of its own. A webhook starts nothing.
    #
    # The order: what only cuts to 0 first, then what else lowers, then the
    # rest; within each, the product the scheduled run looked at longest ago
    # first, then by ID. A cut to 0 does not count against the day's limit,
    # so it goes before every product that does (decision A of #30).
    class MaintenanceCheck
      # prepared_id: the prepared product; lowers: the rule lowers a variant
      # of it; cuts_to_zero: the rule takes every variant due of it to 0 and
      # raises none (the day's limit does not count it); reasons: the rule's
      # reasons of the variants due; skus: their SKUs; listings: the
      # supplier's listings behind a refill.
      Due = Data.define(:prepared_id, :lowers, :cuts_to_zero, :reasons, :skus, :listings) do
        def refills_only? = reasons.all?("refill")
      end
      Refusal = Data.define(:code, :detail)

      # How old the run's own dry run may be for a write.
      FRESH = 10.minutes
      # How often the scheduled run writes one product's stock a business
      # day at most: something else changes the number back, and a person
      # looks (restless).
      PER_PRODUCT = 6

      # The refusals of a product that is due, in the order they are asked;
      # the first that holds is the reason.
      CODES = %w[person_at stock_in_doubt restless stock_error looked_at supplier_refused].freeze
      # What each count says, in a few words, on the pages that show it.
      LABELS = {
        "lowers" => "would be lowered", "raises" => "would be raised", "person_at" => "a person is at it", "stock_in_doubt" => "stock in doubt",
        "restless" => "written #{PER_PRODUCT} times today", "stock_error" => "an error today", "looked_at" => "waits for a person", "supplier_refused" => "the supplier refused"
      }.freeze
      LOWERS = "lowers".freeze
      RAISES = "raises".freeze
      # Only for the writer: the dry run is not the run's own and fresh, or
      # not one a stock write may rest on.
      NOT_OWN = "not_own_dry_run".freeze
      DRY_RUN_REFUSALS = %w[not_own_dry_run not_a_maintenance dry_run_blocked nothing_to_send not_stock_alone notes_wait].freeze

      # The notes of a maintenance dry run a stock write may be made with
      # (owner, 2026-12-16, #30): an allow-list, so that a note added later
      # waits until somebody decided about it. Each says a variant or a value
      # was left alone, which must not keep a cut of another variant from
      # being written. Do not add a code without the owner's word (AGENTS.md).
      NOTES_THAT_PASS = %w[
        plan_blocked stock_not_taken_over stock_not_recorded stock_location_changed stock_item_missing stock_not_at_location
        refill_waits supplier_unknown successor_proposed still_in_instalment_plan values_left
      ].freeze
      # Every other note a maintenance run can make: a write would be refused
      # (scopes_missing), or a note a run of the stock alone cannot make (the
      # price and discount notes) or that only a write makes. Each holds the
      # product back for a person.
      NOTES_THAT_WAIT = (%w[scopes_missing price_kept discount_variant_missing stock_changed_meanwhile differs_after_write] + Discounts::Policy::STOPS).freeze

      # What a dry run of the scheduled run was blocked for, or noted, that
      # only a person lifts: such a product is not looked at again before
      # IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS (looked_at).
      LOOKED_AT_BLOCKERS = %w[shop_product_missing stock_location_unclear].freeze
      LOOKED_AT_NOTES = %w[stock_location_changed stock_item_missing stock_not_at_location].freeze

      # now: a time, or what tells it (the run's clock: a run takes minutes).
      def initialize(now: Time.current)
        @now = now
      end

      # The products whose stock a maintenance run would write, in the order
      # the run takes them.
      def due
        rows = Stock::Status.rows(ShopVariant.managed, now: now).select(&:due?)
        by_product = rows.group_by { |row| row.variant.prepared_variant.prepared_product_id }
        prepared = PreparedProduct.where(id: by_product.keys).index_by(&:id)
        found = by_product.filter_map do |id, own|
          product = prepared[id] or next
          refills = own.select { |row| row.decision.reason == "refill" }
          # A refill the run would refuse is no reason to look: the plan, from the database.
          own -= refills if refills.any? && Shopify::ProductPlan.call(product, now: now).blocked?
          next if own.empty?

          Due.new(prepared_id: id, lowers: own.any? { |row| row.decision.lowers?(row.available) },
                  cuts_to_zero: own.all? { |row| row.decision.target.zero? && row.decision.lowers?(row.available) }, reasons: own.map { |row| row.decision.reason }.uniq,
                  skus: own.map(&:sku), listings: own.select { |row| row.decision.reason == "refill" }.flat_map { |row| row.supplier.listings }.uniq)
        end
        looked = ShopPush.where(prepared_product_id: found.map(&:prepared_id), started_by: BY, action: "maintain").group(:prepared_product_id).maximum(:created_at)
        found.sort_by { |item| [ (if item.cuts_to_zero then 0 elsif item.lowers then 1 else 2 end), looked[item.prepared_id] || Time.at(0), item.prepared_id ] }
      end

      # Why the scheduled run does not keep the product's stock now, though
      # something is due, or nil. item: what is due of it (#due).
      def refusal(prepared, item = due.detect { |entry| entry.prepared_id == prepared.id })
        return refuse("person_at", "A person is at the product.") if Automation.person_at?(prepared, now: now)
        if in_doubt?(prepared)
          return refuse("stock_in_doubt", "A stock write of the scheduled run failed, did not read back, or has no outcome, and the shop does not show the number " \
                                          "it started from: a person runs \"Check stock and prices\" for it first.")
        end
        return refuse("restless", "The scheduled run wrote its stock #{PER_PRODUCT} times this business day: something changes the number back, and a person looks.") if restless?(prepared)
        return refuse("stock_error", "The scheduled run's stock work for it broke off with an error this business day: it waits until the next one.") if errored?(prepared)
        return refuse("looked_at", "Its latest dry run found something only a person settles: it is looked at again after a day.") if looked_at?(prepared, item)
        return refuse("supplier_refused", "Only a refill is due, and the supplier refused its latest synchronisation: nothing asks it again until one goes through.") if refused?(item)

        nil
      end

      # The same, for the write itself: and its dry run is the run's own, of
      # this run (since: when the run started), at most FRESH old, a
      # maintenance run that found nothing in the way, would send stock steps
      # and nothing else, and notes nothing but what NOTES_THAT_PASS names.
      def write_refusal(prepared, preview, since:, item: due.detect { |entry| entry.prepared_id == prepared.id })
        refusal(prepared, item) || dry_run_refusal(prepared, preview, since)
      end

      # What the page of the scheduled runs, ops:check and the daily report
      # show: how many products the run would lower and raise now, how many
      # wait for which reason, and the first the next run would take.
      def summary
        verdicts = self.verdicts
        taken = verdicts.filter_map { |item, found| item if found.nil? }
        waiting = verdicts.filter_map { |_item, found| found&.code }.tally
        { LOWERS => taken.count(&:lowers), RAISES => taken.count { |item| !item.lowers },
          "waiting" => CODES.filter_map { |code| [ code, waiting[code] ] if waiting[code] }.to_h,
          "first" => taken.first(FeedSettings.import_automation_stock_per_run).map(&:prepared_id) }
      end

      # The filters a list of prepared products takes: what the run would
      # lower or raise, and each reason a product waits.
      def self.filters = [ LOWERS, RAISES, *CODES ]

      # The IDs of the products the run would lower (LOWERS) or raise
      # (RAISES), or that wait for the refusal with the code.
      def ids_with(code)
        verdicts.filter_map do |item, found|
          item.prepared_id if (found.nil? && code == (item.lowers ? LOWERS : RAISES)) || found&.code == code
        end
      end

      # [[Due, its refusal or nil]], in the order the run takes them.
      def verdicts
        items = due
        loaded = PreparedProduct.where(id: items.map(&:prepared_id)).index_by(&:id)
        items.filter_map { |item| [ item, refusal(loaded[item.prepared_id], item) ] if loaded[item.prepared_id] }
      end

      # The prepared products whose stock is in doubt: a write of the
      # scheduled run failed, did not read back, or has no outcome, and
      # nothing lifted it yet. For the page, ops:check and the report.
      def in_doubt
        ids = ScheduledMaintenance.where(status: [ nil, *ScheduledMaintenance::DOUBTFUL, "incomplete" ]).distinct.pluck(:prepared_product_id)
        PreparedProduct.where(id: ids).order(:id).select { |prepared| in_doubt?(prepared) }.map(&:id)
      end

      # Whether the product's latest stock write of the scheduled run left
      # it in doubt (decision D of #30): it failed, has no outcome, or the
      # shop did not show what it wrote. A maintenance run of a person after
      # it lifts it; and where it failed or has no known outcome, a reading
      # of the shop after it that shows every number the write started from
      # does (nothing arrived), so that the next run writes it anew.
      def in_doubt?(prepared)
        attempt = prepared.scheduled_maintenances.order(:id).last or return false
        return false unless attempt.open? || attempt.doubtful? || differed?(attempt)
        return false if person_after?(prepared, attempt)

        !(attempt.doubtful? && starting_numbers_shown?(attempt))
      end

      private

      def refuse(code, detail) = Refusal.new(code: code, detail: detail)

      def restless?(prepared) = prepared.scheduled_maintenances.on_day(FeedSettings.business_day(now)).count >= PER_PRODUCT

      # A run of this business day noted an error of the product's stock work.
      def errored?(prepared)
        ImportRun.where(started_at: ScheduledDraft.business_day(FeedSettings.business_day(now))).where("? = ANY(stock_errors)", prepared.id).exists?
      end

      def differed?(attempt)
        attempt.status == "incomplete" && Array(attempt.shop_push&.problems).any? { |problem| problem["code"] == "differs_after_write" }
      end

      def person_after?(prepared, attempt)
        prepared.shop_pushes.where(action: Shopify::Maintenance::MAINTAIN).where.not(started_by: BY).where("created_at > ?", attempt.started_at).exists?
      end

      # Every stock step of the dry run the write rested on, and a reading of
      # the shop after the write that shows the number the step started from.
      def starting_numbers_shown?(attempt)
        steps = attempt.preview.steps.select { |step| step["name"] == "stock" }
        after = attempt.finished_at || attempt.started_at
        steps.any? && steps.all? do |step|
          variant = ShopVariant.find_by(inventory_item_id: step.dig("variables", "input", "quantities", 0, "inventoryItemId"))
          variant&.shop_read_at.present? && variant.shop_read_at > after && variant.shop_available == step.dig("about", "from")
        end
      end

      # The scheduled run's latest maintenance dry run of the product, younger
      # than IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS and with nothing after it
      # from a person, had nothing to send for a reason only a person lifts.
      def looked_at?(prepared, item)
        latest = prepared.shop_pushes.where(started_by: BY, action: Shopify::Maintenance::MAINTAIN, dry_run: true).order(:id).last
        return false if latest.nil? || latest.created_at < now - FeedSettings.import_automation_dry_run_after_hours.hours || Shopify::Preview.sends?(latest)
        return false if prepared.shop_pushes.where("id > ?", latest.id).where.not(started_by: BY).exists?
        return false if prepared.decisions.where("created_at >= ?", latest.created_at).exists?
        return true if latest.blockers.any? { |problem| LOOKED_AT_BLOCKERS.include?(problem["code"]) }

        latest.notes.any? do |note|
          note["code"] == "scopes_missing" ||
            (LOOKED_AT_NOTES.include?(note["code"]) && Array(item&.skus).any? { |sku| note["detail"].to_s.start_with?("#{sku}:") })
        end
      end

      # Only a refill is due, and a supplier behind it is switched off or
      # refused its latest synchronisation (rule 7).
      def refused?(item)
        return false unless item&.refills_only? && item.listings.any?

        Supplier.where(id: Product.where(id: item.listings).select(:supplier_id)).any? { |supplier| Shopify::ListingReading.held_back(supplier) }
      end

      def dry_run_refusal(prepared, preview, since)
        unless preview&.dry_run? && preview.prepared_product_id == prepared.id && Automation.scheduled?(preview) && preview.created_at >= now - FRESH && preview.created_at >= since
          return refuse(NOT_OWN, "The dry run is not the scheduled run's own of this run, or is older than #{FRESH.in_minutes.to_i} minutes.")
        end
        return refuse("not_a_maintenance", "The dry run is not a maintenance run.") unless preview.action == Shopify::Maintenance::MAINTAIN
        unless preview.planned?
          return refuse("dry_run_blocked", "Its dry run found something in the way: #{preview.blockers.map { |problem| problem['code'] }.uniq.join(', ').presence || 'unknown'}.")
        end
        return refuse("nothing_to_send", "Its dry run found nothing to send.") unless Shopify::Preview.sends?(preview)

        other = preview.steps_after_readings.reject { |step| step["name"] == "stock" && step["status"] == "planned" }
        return refuse("not_stock_alone", "Its dry run would send more than the stock: #{other.map { |step| step['name'] }.uniq.join(', ')}.") if other.any?

        lacking = preview.notes.map { |problem| problem["code"] }.uniq - NOTES_THAT_PASS
        refuse("notes_wait", "Its dry run notes #{lacking.join(', ')}: a person looks first.") if lacking.any?
      end

      def now = @now.respond_to?(:call) ? @now.call : @now
    end
  end
end
