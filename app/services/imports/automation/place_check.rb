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
    #   check.summary    # => { "due" => n, "unread" => n, "given_up" => [ids], "entries" => true }
    #
    # Only products whose stock the import keeps, and is not giving back:
    # the scheduled run writes the warehouse location where it keeps the
    # stock. What the shop has is what a run last read or wrote of it
    # (ShopProduct#record_place!). A product is read again once its goods
    # arrived after that reading, and not before: a person who changes the
    # value in the shop later is not looked after every hour.
    class PlaceCheck
      LOOKED_AT = "looked_at".freeze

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

        arrived.reject { |link, arrival| arrival.after?(link.warehouse_location_read_at) || moves?(link, arrival) }.map(&:first).sort_by(&:prepared_product_id)
      end

      # Why the run leaves a product alone that is due, or nil: what holds
      # its stock back, or that the run looked at it and found something only
      # a person, or time, settles.
      def refusal(prepared, item)
        found = @stock.refusal(prepared, item)
        return found if found

        MaintenanceCheck::Refusal.new(code: LOOKED_AT, detail: "The scheduled run looked at this product and could not write its warehouse location. Look at it under \"Shop\".") if looked_at?(prepared)
      end

      # What the pages, ops:check and the report show. given_up: products the
      # run tried as often as it may.
      def summary
        { "due" => due.size, "unread" => unread.size, "entries" => entries.present?,
          "given_up" => arrived.select { |link, arrival| moves?(link, arrival) && link.place_given_up?(arrival) }.map { |link, _| link.prepared_product_id }.sort }
      end

      private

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
