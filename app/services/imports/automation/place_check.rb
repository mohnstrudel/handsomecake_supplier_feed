module Imports
  module Automation
    # The products the scheduled run sets from "In Production" to "Released
    # in China" by itself (owner, 2026-12-29, #168; docs/IMPORT.md, "Released
    # in China, by itself"), and those whose warehouse location it reads
    # first. Like MaintenanceCheck it reads the database and nothing else;
    # the writer (Maintenances), the page of the scheduled runs, ops:check
    # and the daily report ask it.
    #
    #   check = Imports::Automation::PlaceCheck.new(now: Time.current)
    #   check.due        # [ MaintenanceCheck::Due ], in the order the run takes them
    #   check.unread     # [ ShopProduct ], to be read first, in their order
    #   check.refusal(prepared, item)   # => MaintenanceCheck::Refusal or nil
    #   check.summary    # => { "due" => n, "waiting" => { code => n }, "unread" => n, "given_up" => [ids], "entries" => true }
    #   check.outlook(prepared)         # => MaintenanceCheck::Refusal: why the shop still says "In Production", or nil
    #
    # Only products whose stock the import keeps, and is not giving back:
    # the scheduled run writes the warehouse location where it keeps the
    # stock. What the shop has is what a run last read or wrote of it
    # (ShopProduct#record_place!). A product is read again once its goods
    # arrived after that reading, and not before: a person who changes the
    # value in the shop later is not looked after every hour.
    class PlaceCheck
      LOOKED_AT = "looked_at".freeze
      # Why a product whose goods arrived is not set now, in the order it is
      # asked: a person set "In Production" again (ShopProduct#place_set_back?),
      # today's try did not get there, it is paused or excluded
      # (Shopify::WarehousePlace.held), or what holds its stock back.
      CODES = %w[set_back tried_today paused excluded person_at stock_in_doubt restless stock_error looked_at].freeze
      # What each count says, in a few words.
      LABELS = MaintenanceCheck::LABELS.slice(*CODES).merge(
        "set_back" => "somebody set \"In Production\" again in the shop", "tried_today" => "tried today, and again on another day",
        "paused" => "paused", "excluded" => "excluded"
      ).freeze
      HELD = {
        "paused" => "The product is paused. The scheduled run does not change its warehouse location until it is resumed.",
        "excluded" => "The product is excluded from the import. The scheduled run does not change its warehouse location."
      }.freeze

      # now: a time, or what tells it (the run's clock).
      def initialize(now: Time.current, stock: MaintenanceCheck.new(now: now))
        @now = now
        @stock = stock
      end

      # The one the scheduled run looked at longest ago first, then by ID, so
      # that one it cannot write does not keep the others waiting.
      def due
        ids = arrived.select { |link, arrival| moves?(link, arrival) && link.place_by_itself?(arrival, now: now) }.map { |link, _| link.prepared_product_id }
        looked = ShopPush.where(prepared_product_id: ids, started_by: BY, action: Shopify::Maintenance::MAINTAIN).group(:prepared_product_id).maximum(:created_at)
        ids.sort_by { |id| [ looked[id] || Time.at(0), id ] }.map { |id| MaintenanceCheck::Due.place(id) }
      end

      # Whose goods arrived, and whose warehouse location no run read since,
      # but those last read with "In Production": they are due as it is, and
      # their dry run reads them.
      def unread
        return [] if entries.nil?

        unread_of(arrived)
      end

      # Why the run leaves a product alone that is due, or nil: it is paused
      # or excluded, what holds its stock back, or the run looked at it and
      # found something only a person, or time, settles.
      def refusal(prepared, item = MaintenanceCheck::Due.place(prepared.id))
        held = Shopify::WarehousePlace.held(prepared)
        return refuse(held, HELD.fetch(held)) if held

        found = @stock.refusal(prepared, item)
        return found if found

        refuse(LOOKED_AT, "The scheduled run looked at this product and could not write its warehouse location. Look at the latest push below.") if looked_at?(prepared)
      end

      # What the pages, ops:check and the report show: due, the products the
      # run would set now; waiting, how many it would not, by reason; unread,
      # those it reads first; given_up, those it tried as often as it may.
      def summary
        found = arrived
        moving = found.select { |link, arrival| moves?(link, arrival) }
        given_up, moving = moving.partition { |link, arrival| link.place_given_up?(arrival) }
        asked = suspects(moving.map { |link, _| link.prepared_product_id })
        reasons = moving.map { |link, arrival| reason(link, arrival, asked) }
        waiting = reasons.compact.tally
        { "due" => reasons.count(&:nil?), "waiting" => CODES.filter_map { |code| [ code, waiting[code] ] if waiting[code] }.to_h,
          "unread" => unread_of(found).size, "entries" => entries.present?, "given_up" => given_up.map { |link, _| link.prepared_product_id }.sort }
      end

      # For the product's page: why the shop's product still says "In
      # Production", though the supplier has it in stock, and what comes next;
      # nil where there is nothing to say (no product in the shop, not in
      # stock, another warehouse location).
      def outlook(prepared)
        link = prepared.shop_product or return
        return unless prepared.supplier_product&.availability == GoodsArrived::IN_STOCK && prepared.supplier_product.delisted_at.nil?

        known = link.warehouse_location_read_at.present?
        return refuse("entries_missing", "The app does not know the shop's warehouse locations \"In Production\" and \"Released in China\". Press \"Read the shop's entries again\" in the product import.") if entries.nil?
        return if known && link.warehouse_location != entries.from.shop_id

        arrival = GoodsArrived.of([ prepared.id ])[prepared.id]
        return refuse("not_arrived", "The listing could not be read the last time, or a version of it is a pre-order. The app sets \"Released in China\" only once all of it is in stock.") if arrival.nil?

        standing(prepared, link, arrival, known)
      end

      private

      def refuse(code, detail) = MaintenanceCheck::Refusal.new(code: code, detail: detail)

      def unread_of(found)
        return [] if entries.nil?

        found.reject { |link, arrival| arrival.after?(link.warehouse_location_read_at) || moves?(link, arrival) }.map(&:first).sort_by(&:prepared_product_id)
      end

      # The code of why the run does not set the product now, or nil.
      def reason(link, arrival, asked)
        return "set_back" if link.place_set_back?(arrival)
        return "tried_today" unless link.place_by_itself?(arrival, now: now)

        prepared = link.prepared_product
        Shopify::WarehousePlace.held(prepared) || (refusal(prepared)&.code if asked.include?(prepared.id))
      end

      # The products #refusal can have something to say about at all, in a
      # few queries for many: what it asks is asked of these alone. Whoever
      # adds a refusal there names its trace here.
      def suspects(ids)
        return Set.new if ids.empty?

        today = ScheduledAttempt.business_day(FeedSettings.business_day(now))
        since = now - [ FeedSettings.import_automation_dry_run_after_hours.hours, Shopify::Preview::MAX_AGE ].max
        [
          PreparedProduct.where(id: ids).where.not(run_requested_at: nil).pluck(:id),
          ShopPushRequest.where(prepared_product_id: ids, finished_at: nil).pluck(:prepared_product_id),
          ShopPush.where(prepared_product_id: ids, created_at: since..).distinct.pluck(:prepared_product_id),
          ScheduledMaintenance.of_stock.where(prepared_product_id: ids).merge(ScheduledMaintenance.where(started_at: today).or(ScheduledMaintenance.where(status: [ nil, *ScheduledMaintenance::DOUBTFUL, "incomplete" ])))
                              .distinct.pluck(:prepared_product_id),
          ImportRun.where(started_at: today).pluck(:stock_errors).flatten & ids
        ].flatten.to_set
      end

      # The sentence of a product whose goods arrived. known: whether a run
      # read the shop's warehouse location.
      def standing(prepared, link, arrival, known)
        unless link.stock_kept?
          todo = link.created? ? "Press \"Check stock and prices (dry run)\" and write it." : "Take the stock over below; then one of the next scheduled runs sets it."
          return refuse("not_taken_over", "By itself the app sets \"Released in China\" only where it keeps the stock, and it does not keep the stock of this product. #{todo}")
        end
        return refuse("place_locked", "A person set the warehouse location on this page, and the app leaves it.") if known && !moves?(link, arrival)
        return refuse("set_back", "The shop had \"Released in China\" already, and somebody set \"In Production\" again. The scheduled run leaves it until goods arrive again.") if known && link.place_set_back?(arrival)
        if known && link.place_given_up?(arrival)
          return refuse("given_up", "The scheduled run tried #{ShopProduct::PLACE_TRIES} times to set \"Released in China\", and it did not work. It does not try again. Set it in Shopify, or press \"Check stock and prices (dry run)\" and write it.")
        end
        return refuse("tried_today", "The scheduled run tried today to set \"Released in China\", and it did not work. It tries again on another day.") if known && !link.place_by_itself?(arrival, now: now)

        refusal(prepared) || released(known)
      end

      def released(known)
        if !FeedSettings.import_automation_keeps_stock? || !FeedSettings.import_automation_shop_named?
          refuse("not_released", "The scheduled run does not keep the stock now, so it does not set \"Released in China\" either. Press \"Check stock and prices (dry run)\" and write it.")
        elsif AutomationStop.active
          refuse("stopped", "An administrator stopped the scheduled run's writes. It sets \"Released in China\" once they go on.")
        elsif known
          refuse("next_run", "One of the next scheduled runs sets \"Released in China\".")
        else
          refuse("next_reading", "The app does not know yet what the shop says. One of the next scheduled runs reads it, and sets \"Released in China\" where the shop says \"In Production\".")
        end
      end

      # The links the run may write whose goods arrived, with the arrival.
      # Read anew by every call: a run reads and writes between them.
      def arrived
        links = ShopProduct.stock_kept.includes(:prepared_product).order(:id).to_a
        arrivals = GoodsArrived.of(links.map(&:prepared_product_id))
        links.filter_map { |link| [ link, arrivals[link.prepared_product_id] ] if arrivals.key?(link.prepared_product_id) }
      end

      # Every link of .arrived is one whose stock the import keeps: asked once here, not per product.
      def moves?(link, arrival) = Shopify::WarehousePlace.moves?(link, had: link.warehouse_location, entries: entries, arrival: arrival, kept: true)

      def entries
        return @entries if defined?(@entries)

        @entries = Shopify::WarehousePlace.entries(Shopify::References.latest)
      end

      # The run's latest maintenance run of the product, younger than
      # IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS and with nothing after it from a
      # person, met something in the way: what blocked it, or a note no write
      # may be made with. Not where the write found the shop changed since.
      def looked_at?(prepared)
        latest = prepared.shop_pushes.where(started_by: BY, action: Shopify::Maintenance::MAINTAIN).order(:id).last
        return false if latest.nil? || latest.created_at < now - FeedSettings.import_automation_dry_run_after_hours.hours
        return false if prepared.shop_pushes.where("id > ?", latest.id).where.not(started_by: BY).exists? || prepared.decisions.where("created_at >= ?", latest.created_at).exists?
        return latest.blockers.any? { |problem| problem["code"] != "preview_outdated" } unless latest.dry_run?

        latest.blockers.any? || latest.notes.any? { |note| MaintenanceCheck::NOTES_THAT_PASS.exclude?(note["code"]) }
      end

      def now = @now.respond_to?(:call) ? @now.call : @now
    end
  end
end
