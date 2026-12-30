module Imports
  module Automation
    # The scheduled run writes the prices by itself where the owner switched
    # that on (IMPORT_AUTOMATION_PRICES, which needs IMPORT_AUTOMATION_STOCK;
    # owner, 2026-12-16, #30, decisions B and E; docs/IMPORT.md, "The prices,
    # by themselves"): for a product the import created and whose stock it
    # keeps, a price that rose, the cost and the warehouse location a person
    # set; and for a linked product of either origin the discounts a person
    # entered, which start, change and end by themselves. It writes no stock,
    # sends Seal and the supplier nothing, and creates, completes and
    # activates nothing.
    #
    # Imports::Automation::Run calls it, after the stock (Maintenances), and
    # nothing else does: in the task's process, under the run's lock. It
    # writes through Writer, the third place a client that may write is
    # built (AGENTS.md).
    #
    # Each write is a maintenance run of its own that leaves the stock
    # (Shopify::Maintenance::BY_ITSELF). So nothing about a price, a note
    # that waits for a person or a write that failed, holds a cut of the
    # stock back or leaves the stock in doubt, and the runs of the stock send
    # what they sent before.
    #
    # Per due product (PriceCheck#due: a discount that ends first), under its
    # lock: what is due, read anew; what makes it wait; its dry run, a look,
    # at most LOOKS_A_RUN of them; the write's own checks and the gates
    # again; the attempt row, committed before anything is sent; the write
    # (Writer#prices), which the push checks again under the lock against the
    # dry run; its outcome. What was looked at is recorded, so that it is not
    # looked at again before it changes (ShopProduct#prices_looked!).
    #
    # The limits are the stock's numbers (IMPORT_AUTOMATION_STOCK_PER_RUN and
    # _PER_DAY), counted apart, by attempts: a price takes no place of the
    # stock, and the first live run's 1 and 1 hold for both. The day's limit
    # neither counts nor holds back a product of which a discount ends.
    #
    # A write that failed, whose outcome is not known, or that the shop does
    # not show as written ends the writes of the prices of the run, the third
    # of a business day for the day. One that failed is made anew by a later
    # run on what it reads then, PriceCheck::TRIES times; one the shop does
    # not show waits for a person.
    #
    # ends_alone: after a stock write that left a doubt the run ends the
    # discounts that are over and writes nothing else of the prices.
    class Prices
      include OneWrite

      # The doubts a business day takes, as for the stock.
      DOUBTS_A_DAY = Maintenances::DOUBTS_A_DAY
      # The dry runs a run makes for the prices at most, whatever came of
      # them: the first runs look at every product, and the preparation waits.
      LOOKS_A_RUN = 10
      LIMITS = {
        "price_day_limit" => -> { "The scheduled run wrote the prices of as many products as a business day allows, those whose discount ends aside " \
                                  "(IMPORT_AUTOMATION_STOCK_PER_DAY, #{FeedSettings.import_automation_stock_per_day}, counted apart from the stock): the rest wait for the next day." },
        "price_run_limit" => -> { "The scheduled run wrote the prices of as many products as a run allows (IMPORT_AUTOMATION_STOCK_PER_RUN, " \
                                  "#{FeedSettings.import_automation_stock_per_run}, counted apart from the stock): the rest wait for the next run." }
      }.freeze
      # The stops that say something went wrong.
      WARN = %w[write_failed write_differs doubts_today shop_stopped].freeze

      # stop: why the writes ended (PRICE_STOPS), or nil; failed: a write
      # failed; errored: the work of a product broke off with an error.
      Result = Data.define(:stop, :out_of_time, :failed, :errored) do
        def blocked? = failed
      end

      # dry_runs: the run's DryRuns. elapsed: the seconds since the run began.
      def initialize(run:, dry_runs:, now:, elapsed:, ends_alone: false)
        @run = run
        @dry_runs = dry_runs
        @now = now
        @elapsed = elapsed
        @ends_alone = ends_alone
        @check = PriceCheck.new(now: now, ends_only: ends_alone)
        @writer = Writer.new(now: now)
        @looks = 0
      end

      def call
        @run.keeps_prices = true
        work unless gate
        @run.save!
        Result.new(stop: @stop, out_of_time: @out_of_time == true, failed: @failed == true, errored: @errored == true)
      end

      private

      def work
        items = @check.due
        @run.bump(:prices_waiting, PriceCheck.new(now: @now).due.size - items.size) if @ends_alone
        items.each_with_index do |item, index|
          # A limit ends the run's looks: the day's holds for every product after the ends.
          if @stop || @looks >= LOOKS_A_RUN || gate(item)
            @run.bump(:prices_waiting, items.size - index)
            break
          end
          prepared = PreparedProduct.find_by(id: item.prepared_id) or next
          one(prepared, item)
          @run.save!
        end
      end

      # --- the gates ----------------------------------------------------------------

      # The first gate that holds, or nil; it ends the writes of the prices of the run.
      def gate(item = nil)
        code = gate_code(item) or return nil
        case code
        when *LIMITS.keys then @run.note(code, LIMITS.fetch(code).call) unless @run.noted?(code)
        when "time_box"
          @out_of_time = true
          @run.note("time_box", TIME_BOX) unless @run.noted?("time_box")
        else stop_prices(code, "No price was written: #{PRICE_STOPS.fetch(code)}.")
        end
        code
      end

      def gate_code(item)
        day = FeedSettings.business_day(@now.call)
        if !FeedSettings.import_automation_keeps_prices? then "prices_not_released"
        elsif !FeedSettings.import_automation_shop_named? then "shop_not_named"
        elsif AutomationStop.active then "stopped_by_person"
        elsif ScheduledMaintenance.price_doubts_on(day) >= DOUBTS_A_DAY then "doubts_today"
        elsif !@dry_runs.ready? || @dry_runs.stop then "shop_stopped"
        elsif ScheduledMaintenance.of_prices.where(import_run_id: @run.id).count >= FeedSettings.import_automation_stock_per_run then "price_run_limit"
        elsif item && !item.ends? && ScheduledMaintenance.price_limit_used_up?(day) then "price_day_limit"
        elsif over_time? then "time_box"
        end
      end

      def stop_prices(code, detail)
        @stop ||= code
        @run.price_stop ||= code
        @run.note("prices_#{code}", detail)
        EventLog.public_send(WARN.include?(code) ? :warn : :info, "import.automation_prices_stopped", run: @run.id, code: code)
        code
      end

      # --- one product ----------------------------------------------------------------

      def one(prepared, listed)
        Imports::Lock.with_prepared_product(prepared) do |acquired|
          next left unless acquired

          prepared.reload
          # What is due now: a person may have changed a discount since the list was made.
          item = @check.due(only: prepared.id).first or next left
          next @run.bump(:prices_waiting) if @check.refusal(prepared, item) || @check.plan_refusal(prepared, item)
          # Without the shop's products a plan is blocked: only the end of a discount, and what needs no plan, goes on.
          next left if @dry_runs.shop_unread? && item.created && !item.ends?

          @looks += 1
          preview = @dry_runs.prices_for(prepared, ends_alone: @ends_alone)
          next left if preview.nil? || @dry_runs.stop
          next nothing(prepared, item, preview) if preview.planned? && !Shopify::Preview.sends?(preview)
          if @check.write_refusal(prepared.reload, preview, since: @run.started_at, item: item)
            looked(prepared, item) unless preview.shop_not_read?
            next left
          end
          next if gate(item)

          write_once(prepared, preview, item)
        end
      rescue Imports::Busy
        left
      rescue StandardError => e
        errored(prepared, listed, e)
      end

      def left = @run.bump(:prices_left)

      def nothing(prepared, item, preview)
        @run.bump(:prices_nothing)
        looked(prepared, item, preview)
      end

      # Records the look. The values count as compared only where the dry run
      # left no price out that is still due (PriceCheck::NOT_COMPARED). A dry
      # run that did not get to read the shop's products says nothing at all,
      # and neither does one that found a write that may still arrive.
      def looked(prepared, item, preview = nil)
        noted = Array(preview&.notes).map { |note| note["code"] }
        return if preview&.shop_not_read? || noted.include?("discount_unanswered")

        compared = preview && (noted & PriceCheck::NOT_COMPARED).empty?
        prepared.shop_product.prices_looked!(item.signature, seen: (item.values if compared), now: @now.call)
      end

      # An error the write itself did not catch: noted by its class alone. The
      # look is recorded, so that the product does not come first every hour.
      def errored(prepared, item, error)
        @errored = true
        left
        @run.note("price_error", "The work on the prices of a product broke off with an error (#{error.class.name}): the product waits, and the run went on with the next.") unless @run.noted?("price_error")
        EventLog.error("import.automation_price_error", run: @run.id, prepared_product: prepared.id, error: error.class.name)
        looked(prepared, item)
      end

      def write_once(prepared, preview, item)
        attempt = begin
          ScheduledMaintenance.create!(prepared_product: prepared, import_run: @run, preview: preview, shop_domain: FeedSettings.import_automation_shop, lowers: false,
                                       prices_only: true, ends_discount: ends_discount?(preview), started_at: @now.call)
        rescue ActiveRecord::RecordNotUnique
          return left
        end
        @item, @preview, @attempt = item, preview, attempt
        with_outcome(attempt) { @writer.prices(prepared, preview, ends_alone: @ends_alone) }
      end

      # From what the dry run shows, not from what was due: the day's limit counts the rest.
      def ends_discount?(preview)
        preview.steps.any? { |step| Array(step.dig("about", "variants")).any? { |variant| variant.dig("discount", "change") == "ends" } }
      end

      def decide(prepared, push, error)
        log_write("import.automation_prices", prepared, push, error)
        if @attempt.differed?
          @run.bump(:prices_incomplete)
          stop_prices("write_differs", "The shop does not show the prices the scheduled run wrote of prepared product #{prepared.id}: no further price is written in this run, and the product waits for a person.")
        elsif (what = breakage(push, error))
          @run.bump(:prices_failed)
          @failed = true
          stop_prices("write_failed", "The write of the prices of prepared product #{prepared.id} #{what}: no further price is written in this run. A later run reads the shop " \
                                      "again and tries it anew, #{PriceCheck::TRIES} times in all. The stock is not in doubt.")
        elsif push.status == "done"
          @run.bump(:prices_written)
          looked(prepared, @item, @preview)
        # The warehouse location was refused or had changed: not again before the hours are over.
        elsif push.status == "incomplete"
          @run.bump(:prices_incomplete)
          looked(prepared, @item)
        else
          @run.bump(:prices_blocked)
          unless push.blockers.map { |problem| problem["code"] }.uniq == [ "preview_outdated" ]
            stop_prices("write_blocked", "The write of the prices of prepared product #{prepared.id} was blocked: no further price is written in this run.")
          end
        end
      end
    end
  end
end
