module Imports
  module Automation
    # One scheduled run of the import (bin/rails imports:automate, which
    # Heroku Scheduler starts every hour; docs/IMPORT.md, "The scheduled run").
    #
    # What it does is the stage an owner set on the settings page or on the
    # app (IMPORT_AUTOMATION):
    #
    # * off, the default, and every value that is not a stage of this
    #   version: nothing. It says so, and records no run.
    # * dry_run: it prepares what Selection takes, new listings and products
    #   whose steps are due again, through Imports::Runner, with model work
    #   only under IMPORT_AI_ENABLED and within the budgets. Then it reads
    #   what a push would do for the ready products whose dry run is due
    #   (DryRuns), and the supplier's listing of a product it would create
    #   where its reading is too old for the starting stock, within its
    #   limit. It writes nothing to the shop.
    # * drafts (#28): what dry_run does, and then, where its dry runs did not
    #   stop and the supplier did not refuse, it creates the new products
    #   nothing stands in the way of as drafts (Drafts), within its limits:
    #   through Writer, the third place a client that may write is built,
    #   called from here and from nowhere else. It completes and activates
    #   nothing.
    # * activate (owner, 2026-12-17, #29): what drafts does, and first, after
    #   the stock and before the preparation, it activates the drafts it
    #   created itself once they have waited and are what was planned
    #   (Activations), within its limits, through Writer as well. In this
    #   stage the run sends, where no draft is due, what it sends in drafts.
    #
    # The stock is no stage (#30, part 1): where an owner switched
    # IMPORT_AUTOMATION_STOCK on, a run in any stage first keeps the
    # stock (Maintenances), before anything else: maintenance runs of the
    # stock, and of "Released in China" for goods that arrived (#168), each
    # on a dry run of the run, within its own limits, through Writer as well. A refusal of the supplier during a refill's
    # reading ends the run there, as one during the preparation does. With
    # the switch off the run is what it was, request for request.
    #
    # The stage and the model work are read again before each product and
    # before each dry run (#76: an owner may change them on the settings page
    # while a run works): off ends the run there (stage_off), and model work
    # switched off holds from the next product on. Drafts reads the stage
    # again before each draft.
    #
    # One run at a time (Lock): a run that finds another one working is
    # recorded as skipped and does nothing. A run is time-boxed
    # (IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS) and may be stopped at any point:
    # every step is committed by itself, and what was not reached is taken by
    # the next run. A run that is stopped records that itself where it still
    # can (a signal); one whose process died is closed by the next run.
    #
    # Every run is an import_runs row: added when it starts, finished when it
    # ends, never changed afterwards.
    class Run
      Result = Data.define(:stage, :unknown, :run)

      def initialize(trigger: "cli", workspaces: Images::Workspace, now: -> { Time.current },
                     clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
        @trigger = trigger
        @workspaces = workspaces
        @now = now
        @clock = clock
      end

      def call
        stage = FeedSettings.import_automation_stage
        return off(FeedSettings.import_automation_unknown) if stage == "off"

        run = Lock.with_run_lock do |acquired|
          next skipped(stage) unless acquired

          close_stale_runs
          work(stage)
        end
        Result.new(stage: stage, unknown: nil, run: run)
      end

      private

      def off(unknown)
        if unknown
          EventLog.warn("import.automation_off", setting: unknown, stages: FeedSettings::IMPORT_AUTOMATION_STAGES)
        else
          EventLog.info("import.automation_off")
        end
        Result.new(stage: "off", unknown: unknown, run: nil)
      end

      def work(stage)
        @started = @clock.call
        @run = ImportRun.create!(
          stage: stage, status: "running", trigger: @trigger, started_at: @now.call, counts: ImportRun::COUNTS.index_with(0),
          since: FeedSettings.import_automation_since, batch_limit: FeedSettings.import_automation_limit
        )
        EventLog.info("import.automation_started", run: @run.id, stage: stage, trigger: @trigger, since: @run.since&.iso8601, limit: @run.batch_limit)
        finish(outcome)
      rescue SignalException
        # SIGTERM (Heroku stops a one-off dyno at a restart) or Ctrl-C: the
        # step that was running is left as running, and the next run takes it.
        interrupted(@run, "The run was stopped by a signal; the next run takes up what was left.", @now.call) if @run&.running?
        raise
      end

      def outcome
        # The stock first: it must not wait behind the model work (#30).
        stock = keep_stock if FeedSettings.import_automation_keeps_stock?
        # The prices after it, in runs of their own (#30, part 2): nothing about a price holds the stock back.
        prices = keep_prices if FeedSettings.import_automation_keeps_prices?
        # The activations next (#29): a draft that waited goes before new work.
        activations = activate if activations?
        prepare unless @supplier_refused
        # A run the supplier refused ends there (AGENTS.md, rule 7).
        unless @supplier_refused || @stage_off
          made = dry_runs.call
          # The drafts rest on dry runs of this run: none after the shop, Seal or the supplier refused.
          drafts = Drafts.new(run: @run, dry_runs: dry_runs, now: @now, elapsed: -> { elapsed }).call if drafts?(made)
        end
        if @supplier_refused || @dry_runs&.blocked? || drafts&.blocked? || stock&.blocked? || prices&.blocked? || activations&.blocked? then "blocked"
        # The rest of the run went on; the record says which class.
        elsif @stock_broke_off || stock&.errored || @prices_broke_off || prices&.errored || @activations_broke_off || activations&.errored then "failed"
        elsif @out_of_time || made&.out_of_time || drafts&.out_of_time || stock&.out_of_time || prices&.out_of_time || activations&.out_of_time then "time_box"
        else "done"
        end
      rescue StandardError => e
        @run.note("error", "The run broke off: #{e.class.name}.")
        EventLog.error("import.automation_failed", run: @run.id, error: e.class.name, message: e.message.to_s.truncate(200), backtrace: e.backtrace&.first(5))
        "failed"
      end

      # The run's dry runs: the shop's reading clients, its readiness and its
      # limit of listings, which the stock, the dry runs and the drafts share.
      def dry_runs = @dry_runs ||= DryRuns.new(run: @run, now: @now, over_time: -> { over_time? }, stage_off: -> { stage_off? })

      # --- the stock ----------------------------------------------------------------

      def keep_stock
        stock = begin
          Maintenances.new(run: @run, dry_runs: dry_runs, now: @now, elapsed: -> { elapsed }).call
        rescue StandardError => e
          stock_broke_off(e)
        end
        refused("The supplier refused the reading of a listing for a refill.") if dry_runs.reading_refused?
        @run.save!
        stock
      end

      # An error of the stock work outside a product's (Maintenances notes
      # those): the run goes on with the preparation, the dry runs and the
      # drafts, and ends as failed. Its class alone: a message may carry data.
      def stock_broke_off(error)
        @stock_broke_off = true
        @run.stock_stop ||= "stock_error"
        @run.note("stock_error", "The stock work broke off with an error (#{error.class.name}): the run went on without it.")
        EventLog.error("import.automation_stock_failed", run: @run.id, error: error.class.name)
        nil
      end

      # --- the prices ---------------------------------------------------------------

      # After the stock's writes ended for a doubt or an error of their own
      # (STOCK_DOUBTS), the discounts that are over still end, and nothing
      # else of the prices is written: the end of a discount is always written
      # (owner, 2026-12-13; that it holds here is as built). A stop by a
      # person, a release taken back and a shop that refused end these writes
      # too. A refusal of the supplier does not: a run of the prices asks the
      # supplier nothing.
      STOCK_DOUBTS = %w[write_failed write_differs write_blocked doubts_today stock_error].freeze

      def keep_prices
        stop = @run.stock_stop
        full = [ nil, "supplier_refused" ].include?(stop)
        prices = Prices.new(run: @run, dry_runs: dry_runs, now: @now, elapsed: -> { elapsed }, ends_alone: !full).call if full || STOCK_DOUBTS.include?(stop)
        unless full
          @run.keeps_prices = true
          @run.price_stop ||= "stock_ended"
          @run.save!
        end
        prices
      rescue StandardError => e
        # Outside a product's work (Prices notes those): the run goes on. Its class alone: a message may carry data.
        @prices_broke_off = true
        @run.price_stop ||= "price_error"
        @run.note("price_error", "The work on the prices broke off with an error (#{e.class.name}): the run went on without it.") unless @run.noted?("price_error")
        @run.save!
        EventLog.error("import.automation_prices_failed", run: @run.id, error: e.class.name)
        nil
      end

      # --- the activations --------------------------------------------------------

      # In a run that started in the stage activate, which it still is, and
      # that the supplier did not refuse.
      def activations? = @run.activates? && FeedSettings.import_automation_activates? && !@supplier_refused

      def activate
        activations = begin
          Activations.new(run: @run, dry_runs: dry_runs, now: @now, elapsed: -> { elapsed }).call
        rescue StandardError => e
          activations_broke_off(e)
        end
        @run.save!
        activations
      end

      # An error of the activations outside a draft's work (Activations notes
      # those): the run goes on with the preparation, the dry runs and the
      # drafts, and ends as failed. Its class alone: a message may carry data.
      def activations_broke_off(error)
        @activations_broke_off = true
        @run.activate_stop ||= "activation_error"
        @run.note("activation_error", "The activation work broke off with an error (#{error.class.name}): the run went on without it.") unless @run.noted?("activation_error")
        EventLog.error("import.automation_activations_failed", run: @run.id, error: error.class.name)
        nil
      end

      # --- the preparation ------------------------------------------------------

      def prepare
        @first_blocker = @blocker = Imports::Pipeline.ai_blocker || budget_blocker
        @run.note("no_start_date", "IMPORT_AUTOMATION_SINCE is not set to a day (YYYY-MM-DD): no new listing was taken in.") unless @run.since
        batch = Selection.new(since: @run.since, limit: @run.batch_limit, ai_blocker: @blocker, now: @now.call).call
        @run.bump(:listings_waiting, batch.listings_waiting)
        @run.bump(:products_waiting, batch.prepared_waiting)
        @run.bump(:products_left, batch.left_to_person)
        @run.save!

        queue = batch.listings.map { |listing| [ :listings, listing ] } + batch.prepared.map { |prepared| [ :products, prepared ] }
        queue.each_with_index do |(kind, item), index|
          if stage_off?
            wait(queue.drop(index), "stage_off", STAGE_OFF)
            break
          end
          if over_time?
            wait(queue.drop(index))
            break
          end
          @blocker ||= Imports::Pipeline.ai_blocker
          prepare_one(kind, item)
          @run.save!
          break if @supplier_refused
        end
      ensure
        model_work
      end

      def prepare_one(kind, item)
        # A person who queued a run for the product since it was selected comes first.
        return @run.bump(:products_left) if kind == :products && item.reload.run_pending?(@now.call)

        result = Runner.new(products: [ item ], workspaces: @workspaces, run_key: run_key, now: @now.call, ai_blocker: @blocker).call
        row = result.rows.sole
        @blocker = result.ai_stop
        if row.error then @run.bump(:products_failed)
        elsif row.locked then @run.bump(:products_left)
        else
          @run.bump(kind == :listings ? :listings_new : :products_again)
          @run.bump(:steps_run, row.ran.size)
        end
        refused(result.stopped) if result.stopped
      end

      def refused(sentence)
        @supplier_refused = true
        @run.note("supplier_refused", "#{sentence} The run ended there; the next one asks again.")
        EventLog.error("import.automation_refused", run: @run.id)
      end

      # What the time box, or the stage switched off, left: for the next run.
      def wait(rest, code = "time_box", detail = TIME_BOX)
        code == "time_box" ? @out_of_time = true : @stage_off = true
        rest.each { |kind, _item| @run.bump(kind == :listings ? :listings_waiting : :products_waiting) }
        @run.note(code, detail) unless @run.noted?(code)
      end

      # The stage as it is saved now: off ends the run (#76).
      def stage_off?
        return true if @stage_off

        @stage_off = FeedSettings.import_automation_stage == "off"
        @run.note("stage_off", STAGE_OFF) if @stage_off && !@run.noted?("stage_off")
        @stage_off
      end

      # A budget that is used up when the run starts: no model is asked at all,
      # which is what the first refused call would have said.
      def budget_blocker
        "ai_budget" if Ai::Budget.new.summary(@now.call).values.any? { |entry| entry[:spent] >= entry[:limit] }
      end

      # What the run's model work came to, and why it stopped, if it did.
      def model_work
        requests = AiRequest.for_run(run_key)
        @run.bump(:ai_requests, requests.paid.count)
        @run.ai_cost_usd = requests.committed_cost
        return unless @blocker

        @run.ai_stop = @blocker
        start = @blocker == @first_blocker ? "No model was asked" : "Model work stopped during the run"
        @run.note(@blocker, "#{start}: #{MODEL_STOPS.fetch(@blocker, @blocker)}. The steps that need a model wait for a later run.")
      end

      def run_key = "automation-#{@run.id}"
      def elapsed = @clock.call - @started
      def over_time? = elapsed > FeedSettings.import_automation_max_runtime_seconds

      # A stage that creates drafts writes them after dry runs that did not stop.
      def drafts?(made) = @run.creates_drafts? && !@stage_off && made.stop.nil? && !made.refused

      # --- the record -------------------------------------------------------------

      def finish(status)
        @run.update!(status: status, finished_at: @now.call)
        level = %w[blocked failed].include?(status) ? :warn : :info
        EventLog.public_send(
          level, "import.automation_finished",
          run: @run.id, stage: @run.stage, status: status, duration_ms: (@run.duration * 1000).round, ai_stop: @run.ai_stop, shop_stop: @run.shop_stop,
          write_stop: @run.write_stop, stock_stop: @run.stock_stop, price_stop: @run.price_stop, activate_stop: @run.activate_stop,
          ai_cost_usd: @run.ai_cost_usd.to_s("F"), **@run.counts.symbolize_keys
        )
        @run
      end

      # We hold the lock: a run still "running" belongs to a process that died.
      def close_stale_runs
        ImportRun.where(status: "running").find_each do |stale|
          interrupted(stale, "The process running it stopped before it finished; the next run took up what was left.", [ stale.updated_at, stale.started_at ].max)
        end
      end

      def interrupted(run, detail, at)
        run.note("interrupted", detail)
        run.update!(status: "interrupted", finished_at: at)
        EventLog.warn("import.automation_interrupted", run: run.id)
      end

      def skipped(stage)
        at = @now.call
        run = ImportRun.create!(
          stage: stage, status: "skipped", trigger: @trigger, started_at: at, finished_at: at,
          since: FeedSettings.import_automation_since, batch_limit: FeedSettings.import_automation_limit,
          notes: [ { "code" => "locked", "detail" => "Another scheduled run was working; this one did nothing." } ]
        )
        EventLog.warn("import.automation_skipped", run: run.id)
        run
      end
    end
  end
end
