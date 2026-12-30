module Imports
  module Automation
    # The scheduled run keeps the stock by itself where the owner switched
    # that on (IMPORT_AUTOMATION_STOCK, in a stage that runs; owner,
    # 2026-12-16, #30, part 1; docs/IMPORT.md, "The stock, by itself"):
    # maintenance runs of the stock, each on a maintenance dry run of
    # the same run, for the products MaintenanceCheck says are due. With it,
    # and also where no stock is due, it sets the warehouse location of goods
    # that arrived from "In Production" to "Released in China" (owner,
    # 2026-12-29, #168). It writes no price, cost or discount and no other
    # warehouse location, sends Seal nothing, and creates, completes and
    # activates nothing.
    #
    # Imports::Automation::Run calls it, first in the run, and nothing else
    # does: in the task's process, under the run's lock. It writes through
    # Writer, the third place a client that may write is built (AGENTS.md).
    #
    # In this order:
    #
    # 1. An attempt a process that died left open is closed as unknown.
    # 2. The gates (before the first product and before each one): the
    #    switch and the stage, the shop named, an administrator's stop, the
    #    doubts of the business day, the shop and the supplier, the limits
    #    and the time. The first that holds ends the stock writes of the run.
    # 3. The shop's numbers of the variants the import keeps are read
    #    (Stock::Reconciliation, queries only), so that what is due rests on
    #    numbers minutes old.
    # 4. A product taken in for its stock whose variant lost its pair with the
    #    supplier's listing is paired again where that is certain
    #    (OlderProducts::PairAgain): import tables only, nothing is sent.
    # 5. Per due product, under its lock: what makes it wait
    #    (MaintenanceCheck#refusal); its dry run (DryRuns#maintenance_for),
    #    which reads no listing for a product the rule lowers and at most the
    #    run's limit of listings for a refill; the write's own checks
    #    (#write_refusal) and the gates again; the attempt row, committed
    #    before anything is sent; the write (Writer#stock), which the push
    #    checks again under the lock against the dry run; its outcome.
    # 6. After the stock, and only where nothing ended it: the warehouse
    #    locations no run read since the goods arrived, PLACES_READ at once by
    #    one query; then "Released in China" for the products PlaceCheck says
    #    are due and no stock write took along, one by one like a stock write,
    #    at most PLACES_A_RUN, while the run's time allows. They count for no
    #    limit of the stock, and come also where the stock used its limit of
    #    the run or the day up. What goes wrong there is no doubt
    #    about the stock and ends no stock write; it ends these writes for the
    #    run, and the product is tried again on another day, a few times
    #    (ShopProduct#place_by_itself?).
    #
    # A write that failed, or whose outcome is not known, ends the stock
    # writes of the run and leaves the product in doubt; so does one the
    # shop does not show as written. The third such write of a business day
    # ends them for the day. One a sale came between is no doubt:
    # nothing was overwritten, and the next run reads again.
    #
    # An error of one product outside its write (its dry run, the checks)
    # does not end the run: it is noted by its class, the product waits
    # until the next business day (import_runs.stock_errors,
    # MaintenanceCheck: stock_error), and the run goes on with the next.
    class Maintenances
      include OneWrite

      # The stock writes a business day takes that failed, whose outcome is
      # not known, or that the shop did not show as written, before it ends
      # the day's stock writes (decision D of #30).
      DOUBTS_A_DAY = 3
      # The products whose warehouse location a run reads first at most: one
      # request, so that many products taken over at once spread over the next runs.
      PLACES_READ = Shopify::WarehousePlace::BATCH
      # The products a run sets to "Released in China" at most where no stock
      # is due, whatever the stock's limits: the preparation and the drafts wait.
      PLACES_A_RUN = 10
      # What a run notes, once, where a limit holds.
      LIMITS = {
        "stock_day_limit" => -> { "The scheduled run wrote the stock of as many products as a business day allows, cuts to 0 aside " \
                                  "(IMPORT_AUTOMATION_STOCK_PER_DAY, #{FeedSettings.import_automation_stock_per_day}): the rest wait for the next day." },
        "stock_run_limit" => -> { "The scheduled run wrote the stock of as many products as a run allows (IMPORT_AUTOMATION_STOCK_PER_RUN, " \
                                  "#{FeedSettings.import_automation_stock_per_run}): the rest wait for the next run." }
      }.freeze

      # stop: why the stock writes ended (STOCK_STOPS), or nil; out_of_time:
      # the time ended them; closed_unknown: the run closed an attempt a
      # process that died left open; failed: a write failed; errored: the
      # work of a product broke off with an error.
      Result = Data.define(:stop, :out_of_time, :closed_unknown, :failed, :errored) do
        def blocked? = failed || closed_unknown
      end

      # dry_runs: the run's DryRuns, whose reading clients and limit of
      # listings the dry runs share. elapsed: the seconds since the run began.
      def initialize(run:, dry_runs:, now:, elapsed:)
        @run = run
        @dry_runs = dry_runs
        @now = now
        @elapsed = elapsed
        @check = MaintenanceCheck.new(now: now)
        @places = PlaceCheck.new(now: now, stock: @check)
        @writer = Writer.new(now: now)
        @waiting = Set.new
      end

      def call
        @run.keeps_stock = true
        close_open
        work unless gate
        @run.bump(:stock_waiting, @waiting.size)
        @run.save!
        Result.new(stop: @stop, out_of_time: @out_of_time == true, closed_unknown: @closed_unknown == true, failed: @failed == true, errored: @errored == true)
      end

      private

      def work
        return stop_stock("shop_stopped", "No stock was written: #{SHOP_STOPS.fetch(@dry_runs.stop, 'the shop could not be read')}.") unless @dry_runs.ready?
        return unless levels_read?

        OlderProducts::PairAgain.call(by: BY, now: @now.call)
        items = @check.due
        items.each_with_index do |item, index|
          if gate(item)
            @waiting.merge(items.drop(index).map(&:prepared_id))
            break
          end
          prepared = PreparedProduct.find_by(id: item.prepared_id) or next
          one(prepared, item)
          @run.save!
          if @stop || @out_of_time
            @waiting.merge(items.drop(index + 1).map(&:prepared_id))
            break
          end
        end
        places unless @stop || @out_of_time
      end

      # --- what a process that died left --------------------------------------------

      # The run holds its lock: an attempt without an outcome belongs to a
      # process that died during its write. What it sent is not known: the
      # product is in doubt until a person looked, and nothing is sent again.
      def close_open
        ScheduledMaintenance.open.order(:id).each do |attempt|
          attempt.update!(status: "unknown", finished_at: @now.call)
          next place_failed(attempt.prepared_product_id, "has no outcome: its process stopped during the write") if attempt.place_only?
          next prices_unknown(attempt) if attempt.prices_only?

          @closed_unknown = true
          @run.note("stock_unknown", "The scheduled run's stock write of prepared product #{attempt.prepared_product_id} has no outcome: its process stopped " \
                                     "during the write. It waits for a person (\"Check stock and prices\").")
          EventLog.warn("import.automation_stock_unknown", run: @run.id, prepared_product: attempt.prepared_product_id, attempt: attempt.id)
        end
      end

      # One of the prices (Prices), closed here whatever its switch says: an open one
      # would keep the product's stock from being written. It says nothing of the stock.
      def prices_unknown(attempt)
        @run.bump(:prices_failed)
        @run.note("prices_unknown", "The scheduled run's write of the prices of prepared product #{attempt.prepared_product_id} has no outcome: its process stopped during the write. " \
                                    "A later run reads the shop again. The stock is not in doubt.")
        EventLog.warn("import.automation_prices_unknown", run: @run.id, prepared_product: attempt.prepared_product_id, attempt: attempt.id)
      end

      # --- the gates ----------------------------------------------------------------------

      # The first gate that holds, or nil; it ends the stock writes of the
      # run. item: the product about to be begun (the day's limit counts no
      # product the rule only cuts to 0; those come first, MaintenanceCheck#due).
      def gate(item = nil)
        code = gate_code(item) or return nil
        case code
        # A limit is noted once a run, however often it is met.
        when *LIMITS.keys then note_limit(code)
        when "time_box"
          @out_of_time = true
          @run.note("time_box", TIME_BOX) unless @run.noted?("time_box")
        else stop_stock(code, "No stock write was begun: #{STOCK_STOPS.fetch(code)}.")
        end
        code
      end

      def note_limit(code) = (@run.note(code, LIMITS.fetch(code).call) unless @run.noted?(code))

      def gate_code(item)
        day = FeedSettings.business_day(@now.call)
        if !FeedSettings.import_automation_keeps_stock? then "stock_not_released"
        elsif !FeedSettings.import_automation_shop_named? then "shop_not_named"
        elsif AutomationStop.active then "stopped_by_person"
        elsif ScheduledMaintenance.doubts_on(day) >= DOUBTS_A_DAY then "doubts_today"
        elsif @dry_runs.stop then "shop_stopped"
        elsif @dry_runs.reading_refused? then "supplier_refused"
        # The warehouse location alone counts for no limit of the stock: PLACES_A_RUN and the time bound it.
        elsif !item&.place_only && ScheduledMaintenance.of_stock.where(import_run_id: @run.id).count >= FeedSettings.import_automation_stock_per_run then "stock_run_limit"
        elsif item && !item.place_only && !item.cuts_to_zero && ScheduledMaintenance.day_limit_used_up?(day) then "stock_day_limit"
        elsif over_time? then "time_box"
        end
      end

      def stop_stock(code, detail)
        @stop ||= code
        @run.stock_stop ||= code
        @run.note(code == "supplier_refused" ? "stock_supplier_refused" : code, detail)
        level = %w[write_failed write_differs doubts_today shop_stopped supplier_refused].include?(code) ? :warn : :info
        EventLog.public_send(level, "import.automation_stock_stopped", run: @run.id, code: code)
        code
      end

      # --- the shop's numbers ------------------------------------------------------------

      # The levels of every variant the import keeps, read with the run's
      # reading client: what is due rests on numbers minutes old, with or
      # without a webhook subscription.
      def levels_read?
        Stock::Reconciliation.new(client: @dry_runs.reading_client, now: @now.call).call(ShopVariant.managed)
        true
      rescue Shopify::Error => e
        stop_stock("shop_stopped", "No stock was written: the shop's stock could not be read (#{e.class.name}).")
        # Nothing further is asked of the shop in this run: no dry run, no draft.
        @dry_runs.shop_failed(e)
        false
      end

      # --- one product -------------------------------------------------------------------

      def one(prepared, item)
        Imports::Lock.with_prepared_product(prepared) do |acquired|
          next left(item) unless acquired

          prepared.reload
          check = item.place_only ? @places : @check
          # A product that waits for a person is skipped without a request:
          # the page and the report count it (MaintenanceCheck#summary).
          next wait(prepared, item) if check.refusal(prepared, item)

          # A lowering asks the supplier nothing: it rests on the last reading.
          # The warehouse location alone asks it nothing either.
          preview = @dry_runs.maintenance_for(prepared, reading: !item.lowers && !item.place_only)
          next left(item) if preview.nil? || !preview.planned?
          next (@run.bump(:stock_nothing) unless item.place_only) unless Shopify::Preview.sends?(preview)

          # What the dry run plans says which limits it counts for: a stock
          # that moved since is the next run's, in its order.
          stock = preview.steps.any? { |step| step["name"] == "stock" }
          next left(item) if item.place_only && stock

          item = MaintenanceCheck::Due.place(prepared.id) unless stock
          next left(item) if @check.write_refusal(prepared.reload, preview, since: @run.started_at, item: item)
          next if gate(item)

          write_once(prepared, preview, item)
        end
      rescue Imports::Busy
        left(item)
      rescue StandardError => e
        item.place_only ? place_errored(prepared, e) : errored(prepared, e)
      end

      def left(item) = @run.bump(item.place_only ? :places_waiting : :stock_left)
      def wait(prepared, item) = item.place_only ? left(item) : @waiting << prepared.id

      # An error of the product's work that the write itself did not catch
      # (write_once does, and closes its attempt): noted by its class alone,
      # since a message may carry data. The product waits until the next
      # business day (MaintenanceCheck, stock_error), so that it does not
      # come first again every hour; the run goes on with the next.
      def errored(prepared, error)
        @errored = true
        @run.stock_errors = (@run.stock_errors + [ prepared.id ]).uniq
        @run.bump(:stock_left)
        @run.note("stock_error", "The stock work of a product broke off with an error (#{error.class.name}): the product waits until the next business day, " \
                                 "and the run went on with the next. import_runs.stock_errors names the products.") unless @run.noted?("stock_error")
        EventLog.error("import.automation_stock_error", run: @run.id, prepared_product: prepared.id, error: error.class.name)
      end

      # The attempt row first, committed, outside any transaction: the
      # limits and the doubts count it also when the process dies during
      # the write.
      def write_once(prepared, preview, item)
        attempt = begin
          ScheduledMaintenance.create!(prepared_product: prepared, import_run: @run, preview: preview, shop_domain: FeedSettings.import_automation_shop,
                                       lowers: item.lowers, cuts_to_zero: item.cuts_to_zero, place_only: item.place_only, started_at: @now.call)
        rescue ActiveRecord::RecordNotUnique
          return left(item)
        end
        @attempt = attempt
        with_outcome(attempt) { @writer.stock(prepared, preview) }
      end

      def decide(prepared, push, error)
        log_write("import.automation_stock", prepared, push, error)
        place_decided(prepared, push, error)
        return if @attempt.place_only?

        status = @attempt.stock_status
        codes = Array(push&.problems).map { |problem| problem["code"] }
        differs = codes.include?("differs_after_write")
        if (what = breakage(push, error)) && !differs && !@attempt.only_the_place_failed?
          @run.bump(:stock_failed)
          @failed = true
          stop_stock("write_failed", "The stock write of prepared product #{prepared.id} #{what}: no further stock is written in this run, and the product waits " \
                                     "for a person unless the shop still shows the number the write started from.")
        elsif status == "done"
          @run.bump(:stock_written)
        elsif status == "incomplete" || differs
          @run.bump(:stock_incomplete)
          if differs
            stop_stock("write_differs", "The shop does not show what the stock write of prepared product #{prepared.id} wrote: no further stock is written " \
                                        "in this run, and the product waits for a person.")
          end
        else
          @run.bump(:stock_blocked)
          # A sale between the dry run and the write: nothing was sent, and the next run reads again.
          unless push.blockers.map { |problem| problem["code"] }.uniq == [ "preview_outdated" ]
            stop_stock("write_blocked", "The stock write of prepared product #{prepared.id} was blocked: no further stock is written in this run.")
          end
        end
      end

      # --- the warehouse location of goods that arrived -----------------------------------

      # After the stock: what is not known yet is read, then written one by
      # one. A product that waits costs no request, and none of PLACES_A_RUN.
      def places
        read_places
        begun = 0
        items = @places.due
        items.each_with_index do |item, index|
          if begun >= PLACES_A_RUN || @places_ended || gate(item)
            @run.bump(:places_waiting, items.size - index)
            break
          end
          prepared = PreparedProduct.find_by(id: item.prepared_id) or next
          next left(item) if @places.refusal(prepared, item)

          begun += 1
          one(prepared, item)
          @run.save!
        end
      end

      # A reading that fails is told and leaves the rest of the run as it is,
      # but where the shop refuses to be asked at all.
      def read_places
        links = @places.unread.first(PLACES_READ)
        return if links.empty?

        found = Shopify::WarehousePlace.read(links.map(&:shopify_product_id), client: @dry_runs.reading_client)
        released = Shopify::WarehousePlace.entries(Shopify::References.latest)&.to&.shop_id
        links.each { |link| link.record_place!(found[link.shopify_product_id], released: released, now: @now.call) }
        @run.bump(:places_read, links.size)
      rescue Shopify::Error => e
        @run.note("places_not_read", "The warehouse locations of the shop's products could not be read (#{e.class.name}): the next run reads them.")
        @dry_runs.shop_failed(e) unless Shopify::WarehousePlace::FAILURES.any? { |failure| e.is_a?(failure) }
      end

      # What became of the step, whether it was sent with a stock write or alone.
      def place_decided(prepared, push, error)
        if @attempt.place_written? then @run.bump(:places_written)
        elsif @attempt.place_failed? then place_failed(prepared.id, breakage(push, error) || (@attempt.place_refused? ? "was refused by the shop" : "is not shown by the shop"))
        # Blocked, nothing was sent: the shop changed since the dry run, or something is in the way.
        elsif @attempt.place_only? then @run.bump(:places_waiting)
        end
      end

      def place_failed(id, what)
        @places_ended = true
        @run.bump(:places_failed)
        @run.note("place_failed", "The write of the warehouse location (\"Released in China\") of prepared product #{id} #{what}. Its stock is not in doubt; no further " \
                                  "warehouse location is written alone in this run, and the product is tried again on another day, #{ShopProduct::PLACE_TRIES} times in all.")
        EventLog.warn("import.automation_place_failed", run: @run.id, prepared_product: id)
      end

      # An error of the work on a product whose warehouse location alone was
      # due: it counts as an attempt, so that it does not come first every hour.
      def place_errored(prepared, error)
        link = prepared.reload.shop_product
        arrival = GoodsArrived.of([ prepared.id ])[prepared.id]
        link.place_tried!(arrival, now: @now.call) if link && arrival && !link.warehouse_location_tried_at&.>=(@run.started_at)
        @run.bump(:places_failed)
        @run.note("place_error", "The work on a warehouse location broke off with an error (#{error.class.name}): the run went on with the next product.") unless @run.noted?("place_error")
        EventLog.error("import.automation_place_error", run: @run.id, prepared_product: prepared.id, error: error.class.name)
      end
    end
  end
end
