module Imports
  module Automation
    # What calls for a run of the prices by the scheduled run, and why a
    # product waits (IMPORT_AUTOMATION_PRICES, #30, part 2; docs/IMPORT.md,
    # "The prices, by themselves"). Like MaintenanceCheck it reads the
    # database and nothing else; the writer (Prices), the page of the
    # scheduled runs, ops:check and the daily report ask it.
    #
    #   check = Imports::Automation::PriceCheck.new(now: Time.current)
    #   check.due                                  # [ Due ], in the order the run takes them
    #   check.refusal(prepared, item)              # => MaintenanceCheck::Refusal or nil
    #   check.plan_refusal(prepared, item)         # the same, asked of the whole plan: for the run
    #   check.write_refusal(prepared, preview, since: run.started_at, item: item)
    #   check.summary                              # => { "ends" => n, "discounts" => n, "values" => n, "waiting" => { code => n }, "in_doubt" => [ids] }
    #
    # Due is a state of the database, and three things make a product due:
    #
    # * a discount that is over and still in the shop (ends);
    # * a discount a person entered that no run wrote yet, or another amount
    #   than the one written, or one whose last write got no answer
    #   (discounts; Discount#run_due?);
    # * for a product the import created, whose stock it keeps and whose
    #   preparation is complete: other prepared values than those the
    #   scheduled run last compared with the shop (values;
    #   shop_products.prices_seen). The database does not know the shop's
    #   price. Whether anything is to be written the run's dry run says.
    #
    # It cannot loop: what was looked at is recorded, whatever came of it
    # (ShopProduct#prices_looked!). Values that were compared are not due
    # again before they change. A look that wrote nothing is not made again
    # for the same reason before IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS, or
    # before a person did something (looked_at).
    #
    # The order: a discount that ends first, then the discounts, then the
    # values; within each, the one looked at longest ago, then by ID.
    class PriceCheck
      # ends, discounts: the IDs of the discounts to end, and to start or
      # follow; values: the digest of the values to compare, or nil; created:
      # whether the import created the product; looked_at: the last look.
      Due = Data.define(:prepared_id, :ends, :discounts, :values, :created, :looked_at, :looked_for, :signature) do
        def ends? = ends.any?
        # What the counts and the list call it: the first that holds.
        def kind = ends? ? ENDS : (discounts.any? ? DISCOUNTS : VALUES)
      end
      ENDS = "ends".freeze
      DISCOUNTS = "discounts".freeze
      VALUES = "values".freeze
      KINDS = [ ENDS, DISCOUNTS, VALUES ].freeze

      # How often a write of a product's prices that failed is made anew, by
      # a later run on what it reads then, before a person looks.
      TRIES = 3
      # The refusals of a product that is due, in the order they are asked.
      CODES = %w[person_at prices_in_doubt restless plan_blocked looked_at].freeze
      LABELS = {
        ENDS => "discounts would end", DISCOUNTS => "discounts would start or change", VALUES => "to be compared with the shop",
        "person_at" => MaintenanceCheck::LABELS.fetch("person_at"), "prices_in_doubt" => "the price in the shop may be wrong",
        "restless" => MaintenanceCheck::LABELS.fetch("restless"), "plan_blocked" => "something is in the way of the product", "looked_at" => MaintenanceCheck::LABELS.fetch("looked_at")
      }.freeze

      # The steps a write of the prices may make.
      WRITES = [ "prices", Shopify::WarehousePlace::STEP ].freeze
      # The notes such a write may be made with: an allow-list, as
      # MaintenanceCheck::NOTES_THAT_PASS is. Each says one value was left
      # alone, which must not keep a discount of another variant from ending.
      # Do not add a code without the owner's word (AGENTS.md).
      NOTES_THAT_PASS = (%w[stock_left prices_wait price_kept cost_kept place_kept discount_variant_missing] + Discounts::Policy::STOPS).freeze

      # What the plan would write of a product the import created, as a
      # digest: the prices and costs of its active variants, and the
      # warehouse location where a person set it.
      WANTED = <<~SQL.squish.freeze
        md5((SELECT string_agg(variant.id || ':' || variant.price_status || ':' || coalesce(variant.price_eur::text, '') || ':' || coalesce(variant.cost_per_item_eur::text, ''), '|' ORDER BY variant.id)
             FROM prepared_variants variant WHERE variant.prepared_product_id = prepared_products.id AND variant.status = 'active')
            || '#' || CASE WHEN '#{Shopify::WarehousePlace::KEY}' = ANY (prepared_products.locked_fields) THEN coalesce(prepared_products.warehouse_location, '') ELSE '' END)
      SQL

      # Notes after which the plan's values do not count as compared with the
      # shop: a run left a price out that is due once the note is settled.
      # price_kept, cost_kept and place_kept are the outcome of a comparison
      # (the shop's value stays until the plan's is another one), and a
      # variant the shop no longer has has no price to compare.
      NOT_COMPARED = (%w[prices_wait discount_unanswered] + Discounts::Policy::STOPS).freeze

      # now: a time, or what tells it (the run's clock). ends_only: only the
      # discounts that end are due, and nothing else of their products.
      def initialize(now: Time.current, ends_only: false)
        @now = now
        @ends_only = ends_only
      end

      # only: the ID of one prepared product, read anew under its lock.
      def due(only: nil)
        today = FeedSettings.business_day(now)
        discounts = discounts_due(only, today)
        discounts = discounts.transform_values { |rows| rows.select { |discount| over?(discount, today) } }.reject { |_id, rows| rows.empty? } if @ends_only
        values = @ends_only ? {} : values_due(only)
        links = ShopProduct.where(prepared_product_id: discounts.keys | values.keys).pluck(:prepared_product_id, :origin, :prices_looked_at, :prices_looked_for)
        found = links.map do |id, origin, looked_at, looked_for|
          ends, goes = discounts.fetch(id, []).partition { |discount| over?(discount, today) }
          Due.new(prepared_id: id, ends: ends.map(&:id), discounts: goes.map(&:id), values: values[id], created: origin == "created", looked_at: looked_at, looked_for: looked_for,
                  signature: signature(ends, goes, values[id]))
        end
        found.sort_by { |item| [ KINDS.index(item.kind), item.looked_at || Time.at(0), item.prepared_id ] }
      end

      # Why the scheduled run does not write the product's prices now, or nil.
      def refusal(prepared, item) = verdict(item, facts([ prepared.id ]))

      # What only the whole plan says, built from the database for one
      # product at a time: a page does not ask it. A plan that is blocked
      # lets a discount end, and plays no part for a product the shop had.
      def plan_refusal(prepared, item)
        return if item.ends? || !item.created
        return unless Shopify::ProductPlan.call(prepared, now: now).blocked?

        refuse("plan_blocked", "Something is in the way of this product, so no price is raised and no discount starts. Look under \"Shop\".")
      end

      # Why the scheduled run does not write this discount now, or nil: for
      # the product's page, which says who writes it. The run may take the
      # product for another reason and leave this discount.
      def discount_refusal(prepared, discount)
        item = due(only: prepared.id).first
        return refuse("not_due", "Nothing of this discount is to be written.") unless item && (item.ends + item.discounts).include?(discount.id)

        ends = item.ends.include?(discount.id)
        item = item.with(ends: ends ? [ discount.id ] : [], discounts: ends ? [] : [ discount.id ])
        refusal(prepared, item) || plan_refusal(prepared, item)
      end

      # The write itself: nothing makes it wait, and its dry run is the run's
      # own, of this run (since), at most MaintenanceCheck::FRESH old, a run of
      # the prices that found nothing in the way, would send prices, discounts
      # or the warehouse location and nothing else, and notes nothing but what
      # NOTES_THAT_PASS names.
      def write_refusal(prepared, preview, since:, item:) = refusal(prepared, item) || dry_run_refusal(prepared, preview, since)

      # What the page of the scheduled runs, ops:check and the daily report
      # show. A fixed number of queries, whatever the number of products.
      def summary
        verdicts = self.verdicts
        taken = verdicts.filter_map { |item, found| item if found.nil? }.group_by(&:kind)
        waiting = verdicts.filter_map { |_item, found| found&.code }.tally
        KINDS.to_h { |kind| [ kind, taken.fetch(kind, []).size ] }
             .merge("waiting" => CODES.filter_map { |code| [ code, waiting[code] ] if waiting[code] }.to_h, "in_doubt" => in_doubt)
      end

      # [[Due, its refusal or nil]], in the order the run takes them.
      def verdicts
        items = due
        known = facts(items.map(&:prepared_id))
        items.map { |item| [ item, verdict(item, known) ] }
      end

      # The products whose prices wait for a person: a write of the scheduled
      # run did not read back as written, or failed TRIES times in a row, and
      # no maintenance run of a person came after it.
      def in_doubt
        ids = ScheduledMaintenance.of_prices.where(status: [ nil, *ScheduledMaintenance::DOUBTFUL, "incomplete" ]).distinct.pluck(:prepared_product_id)
        known = facts(ids)
        ids.sort.select { |id| doubt?(id, known) }
      end

      # Of one product: most have no such write, and cost one query.
      def in_doubt?(prepared)
        prepared.scheduled_maintenances.of_prices.exists? && doubt?(prepared.id, facts([ prepared.id ]))
      end

      private

      def over?(discount, today) = discount.state(today) == "over_in_shop"

      # { prepared product => its discounts a run would write }. One of a
      # product taken in for its stock alone waits until that stock is taken
      # over: the run would leave it.
      def discounts_due(only, today)
        scope = Discount.not_closed.joins(shop_variant: { shop_product: :prepared_product }).includes(shop_variant: :shop_product)
                        .where("prepared_products.hold IS DISTINCT FROM 'stock_only' OR shop_variants.managed_since IS NOT NULL").order(:id)
        scope = scope.where(shop_products: { prepared_product_id: only }) if only
        scope.select { |discount| discount.run_due?(today) }.group_by { |discount| discount.shop_variant.shop_product.prepared_product_id }
      end

      # { prepared product => the digest of its values } where the scheduled run has not compared them yet.
      def values_due(only)
        scope = ShopProduct.stock_kept.where(origin: "created").joins(:prepared_product)
                           .where(prepared_products: { state: "ready", hold: nil, eligibility: "eligible" })
                           .where("shop_products.prices_seen IS DISTINCT FROM #{WANTED} AND #{WANTED} IS NOT NULL")
        scope = scope.where(prepared_product_id: only) if only
        scope.pluck(:prepared_product_id, Arel.sql(WANTED)).to_h
      end

      # What is due, so that a look made for one reason does not stand for another.
      def signature(ends, discounts, values)
        Digest::SHA256.hexdigest(JSON.generate([ ends.map(&:id), discounts.map { |discount| [ discount.id, discount.amount_eur.to_s("F"), discount.ends_on&.iso8601 ] }, values, *(ends + discounts).filter_map { |discount| discount.sent_at&.to_f } ]))
      end

      # What the refusals rest on, for many products at once.
      def facts(ids)
        pushes = ShopPush.where(prepared_product_id: ids)
        persons = pushes.where.not(started_by: BY)
        attempts = ScheduledMaintenance.of_prices.where(prepared_product_id: ids).order(id: :desc).pluck(:prepared_product_id, :status, :started_at, :shop_push_id)
        unclear = ShopPush.where(id: attempts.filter_map(&:last)).where(NOT_AS_WRITTEN).pluck(:id).to_set
        {
          # The settings once, not once a product.
          today: ScheduledAttempt.business_day(FeedSettings.business_day(now)), again_from: now - FeedSettings.import_automation_dry_run_after_hours.hours,
          # Without the texts and the analysis: after the switch-on every created product is due, and the page reads them all.
          prepared: PreparedProduct.where(id: ids).select(:id, :state, :hold, :eligibility, :run_requested_at).index_by(&:id),
          requests: ShopPushRequest.where(prepared_product_id: ids, finished_at: nil).group_by(&:prepared_product_id),
          latest: ShopPush.latest_of(pushes).select(:id, :prepared_product_id, :started_by, :created_at).index_by(&:prepared_product_id),
          acted: persons.group(:prepared_product_id).maximum(:created_at).merge(ImportDecision.where(prepared_product_id: ids).group(:prepared_product_id).maximum(:created_at)) { |_, *times| times.max },
          maintained: persons.where(action: Shopify::Maintenance::MAINTAIN).group(:prepared_product_id).maximum(:created_at),
          attempts: attempts.map { |id, status, at, push| Attempt.new(id: id, status: status, at: at, differed: unclear.include?(push)) }.group_by(&:id)
        }
      end
      Attempt = Data.define(:id, :status, :at, :differed) do
        def doubt? = differed || status.nil? || ScheduledMaintenance::DOUBTFUL.include?(status)
      end
      NOT_AS_WRITTEN = ScheduledMaintenance::NOT_AS_WRITTEN.map { |code| "problems @> '[{\"code\": \"#{code}\"}]'" }.join(" OR ").freeze
      private_constant :Attempt, :NOT_AS_WRITTEN

      def verdict(item, known)
        id = item.prepared_id
        prepared = known[:prepared].fetch(id)
        if Automation.person_at?(prepared, now: now, requests: known[:requests].fetch(id, []), latest: known[:latest][id])
          return refuse("person_at", "Somebody is working on this product. The scheduled run waits until they are done.")
        end
        return refuse("prices_in_doubt", "The scheduled run may have written a wrong price. Press \"Check stock and prices (dry run)\": the app then shows the real ones.") if doubt?(id, known)
        return refuse("restless", "The scheduled run set out to write these prices #{MaintenanceCheck::PER_PRODUCT} times today and goes on tomorrow.") if restless?(id, known)
        if item.created && !item.ends? && !Shopify::ProductPlan.plannable?(prepared)
          return refuse("plan_blocked", "The product is not ready, or it is held: no discount starts or changes until it is.")
        end

        refuse("looked_at", "The scheduled run looked at these prices and found something the app cannot settle. Look at it under \"Shop\".") if looked_at?(item, known)
      end

      def refuse(code, detail) = MaintenanceCheck::Refusal.new(code: code, detail: detail)

      # A write the shop does not show, or whose latest TRIES all failed. A
      # maintenance run of a person after it lifts it, a dry run included. One
      # that failed less often is made anew by a later run, on what the shop
      # says then: a price goes up only, and a discount is written only over
      # the prices the run recorded.
      def doubt?(id, known)
        attempts = known[:attempts].fetch(id, [])
        attempts = attempts.take_while { |attempt| attempt.at > known[:maintained][id] } if known[:maintained][id]
        attempts.first&.differed || (attempts.size >= TRIES && attempts.first(TRIES).all?(&:doubt?))
      end

      def restless?(id, known)
        known[:attempts].fetch(id, []).count { |attempt| known[:today].cover?(attempt.at) } >= MaintenanceCheck::PER_PRODUCT
      end

      # The latest look was for the same, is younger than
      # IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS, and no person did anything since.
      def looked_at?(item, known)
        return false unless item.looked_at && item.looked_for == item.signature && item.looked_at >= known[:again_from]

        acted = known[:acted][item.prepared_id]
        acted.nil? || acted < item.looked_at
      end

      def dry_run_refusal(prepared, preview, since)
        unless preview&.dry_run? && preview.prepared_product_id == prepared.id && Automation.scheduled?(preview) && preview.created_at >= now - MaintenanceCheck::FRESH && preview.created_at >= since
          return refuse(MaintenanceCheck::NOT_OWN, "The dry run is not from this run, or is older than #{MaintenanceCheck::FRESH.in_minutes.to_i} minutes. The scheduled run makes a new one.")
        end
        unless preview.prices_alone?
          return refuse("not_a_maintenance", "The dry run was not made for the prices.")
        end
        return refuse("dry_run_blocked", "Something is in the way: #{Automation.in_words(preview.blockers)}. Look under \"Shop\".") unless preview.planned?
        return refuse("nothing_to_send", "The shop's prices are right. There is nothing to do.") unless Shopify::Preview.sends?(preview)
        if preview.steps_after_readings.any? { |step| WRITES.exclude?(step["name"]) || step["status"] != "planned" }
          return refuse("not_prices_alone", "More would change than the prices, the cost, the discounts and the warehouse location.")
        end

        lacking = preview.notes.reject { |problem| NOTES_THAT_PASS.include?(problem["code"]) }
        refuse("notes_wait", "Something should be looked at first: #{Automation.in_words(lacking)}. Look under \"Shop\".") if lacking.any?
      end

      def now = @now.respond_to?(:call) ? @now.call : @now
    end
  end
end
