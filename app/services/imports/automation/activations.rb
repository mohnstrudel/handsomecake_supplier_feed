module Imports
  module Automation
    # Stage 3 of the scheduled run (IMPORT_AUTOMATION=activate; owner,
    # 2026-12-17, #29: a fourth stage, which does what drafts does and
    # activates; docs/IMPORT.md, "The activations"): the run activates the
    # drafts it created itself, once they have waited and are what was
    # planned, and writes nothing else of them.
    #
    # It writes through Writer, the third place a client that may write is
    # built (AGENTS.md), and through nothing else. Imports::Automation::Run
    # calls it and nothing else does: after the stock and before the
    # preparation, in the task's process, under the run's lock, one draft
    # after the other.
    #
    # In this order:
    #
    # 1. An attempt a process that died left open is closed as unknown.
    # 2. The gates (before the first draft and before each one): the stage,
    #    now and when the run started; the shop named; an administrator's
    #    stop; a doubt of the business day (an activation or a draft that
    #    failed, or whose outcome is not known); the shop and the supplier;
    #    the limits and the time. The first that holds ends the activations
    #    of the run.
    # 3. Per draft, oldest first, under its lock: what makes it wait
    #    (ActivationCheck#refusal), without a request; its activation dry
    #    run (DryRuns#activation_for), which reads the shop's product and
    #    asks the supplier and Seal nothing; the write's own checks
    #    (#write_refusal) and the gates again; the attempt row, committed
    #    before anything is sent; the write (Writer#activation), which
    #    Shopify::Push with activate checks again under the lock against the
    #    dry run, exactly as for a person's activation; its outcome.
    #
    # One attempt per product, ever (decision E of #29): whatever came of
    # it, a second attempt is a person's activation. A write that does not
    # read back as done ends the activations of the run; one that failed, or
    # whose outcome is not known, ends them for the business day.
    #
    # An error of one draft outside its write does not end the run: it is
    # noted by its class, the draft waits until the next business day
    # (import_runs.activation_errors, ActivationCheck: activation_error),
    # and the run goes on with the next.
    class Activations
      # No draft is begun later in a run, as for the drafts.
      LATEST_START = Drafts::LATEST_START
      # What a run notes, once, where a limit holds.
      LIMITS = {
        "activate_day_limit" => -> { "The scheduled run set out to activate as many drafts as a business day allows (IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY, " \
                                     "#{FeedSettings.import_automation_activations_per_day}): the rest wait for the next day." },
        "activate_run_limit" => -> { "The scheduled run set out to activate as many drafts as a run allows (IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN, " \
                                     "#{FeedSettings.import_automation_activations_per_run}): the rest wait for the next run." }
      }.freeze

      # stop: why the activations ended (ACTIVATE_STOPS), or nil;
      # out_of_time: the time ended them; closed_unknown: the run closed an
      # attempt a process that died left open; failed: a write failed;
      # errored: the work of a draft broke off with an error.
      Result = Data.define(:stop, :out_of_time, :closed_unknown, :failed, :errored) do
        def blocked? = failed || closed_unknown
      end

      # dry_runs: the run's DryRuns, whose reading clients and limit the dry
      # runs share. elapsed: the seconds since the run began.
      def initialize(run:, dry_runs:, now:, elapsed:)
        @run = run
        @dry_runs = dry_runs
        @now = now
        @elapsed = elapsed
        @check = ActivationCheck.new(now: now)
        @writer = Writer.new(now: now)
        @made = 0
        @left = []
      end

      def call
        close_open
        work unless gate
        waiting
        @run.save!
        Result.new(stop: @stop, out_of_time: @out_of_time == true, closed_unknown: @closed_unknown == true, failed: @failed == true, errored: @errored == true)
      end

      private

      def work
        @check.candidate_ids.each do |id|
          break if gate

          prepared = PreparedProduct.find_by(id: id) or next
          one(prepared)
          @run.save!
          break if @stop || @out_of_time
        end
      end

      # --- what a process that died left --------------------------------------------

      # The run holds its lock: an attempt without an outcome belongs to a
      # process that died during its write. What it sent is not known; a
      # person looks in the shop. The draft is never attempted again.
      def close_open
        ScheduledActivation.open.order(:id).each do |attempt|
          attempt.update!(status: "unknown", finished_at: @now.call)
          @closed_unknown = true
          @run.note("activation_unknown", "The scheduled run's activation of prepared product #{attempt.prepared_product_id} has no outcome: its process stopped " \
                                          "during the write. Look in the shop whether it is active.")
          EventLog.warn("import.automation_activation_unknown", run: @run.id, prepared_product: attempt.prepared_product_id, attempt: attempt.id)
        end
      end

      # --- the gates ----------------------------------------------------------------------

      # The first gate that holds, or nil; it ends the activations of the run.
      def gate
        code = gate_code or return nil
        case code
        # A limit is noted once a run.
        when "activate_day_limit", "activate_run_limit" then (@run.note(code, LIMITS.fetch(code).call) unless @run.noted?(code))
        when "time_box"
          @out_of_time = true
          @run.note("time_box", TIME_BOX) unless @run.noted?("time_box")
        else stop_activations(code, "No activation was begun: #{ACTIVATE_STOPS.fetch(code)}.")
        end
        code
      end

      def gate_code
        day = FeedSettings.business_day(@now.call)
        if !FeedSettings.import_automation_activates? || !@run.activates? then "stage_changed"
        elsif !FeedSettings.import_automation_shop_named? then "shop_not_named"
        elsif AutomationStop.active then "stopped_by_person"
        elsif doubt_today?(day) then "doubt_today"
        elsif @dry_runs.stop then "shop_stopped"
        elsif @dry_runs.reading_refused? then "supplier_refused"
        elsif ScheduledActivation.where(import_run_id: @run.id).count >= FeedSettings.import_automation_activations_per_run then "activate_run_limit"
        elsif ScheduledActivation.on_day(day).count >= FeedSettings.import_automation_activations_per_day then "activate_day_limit"
        elsif over_time? then "time_box"
        end
      end

      # An activation or a draft of the business day that failed, or whose
      # outcome is not known, or a draft a process that died left open
      # (decision E of #29).
      def doubt_today?(day)
        ScheduledActivation.doubtful.on_day(day, by: :finished_at).exists? || ScheduledDraft.doubtful.on_day(day, by: :finished_at).exists? || ScheduledDraft.open.exists?
      end

      def over_time?
        elapsed = @elapsed.call
        elapsed > FeedSettings.import_automation_max_runtime_seconds || elapsed > LATEST_START.to_i
      end

      def stop_activations(code, detail)
        @stop ||= code
        @run.activate_stop ||= code
        # Noted as activate_<code>: the drafts and the stock note their own stops of the same name.
        @run.note("activate_#{code}", detail)
        level = %w[write_failed doubt_today shop_stopped supplier_refused].include?(code) ? :warn : :info
        EventLog.public_send(level, "import.automation_activations_stopped", run: @run.id, code: code)
        code
      end

      # --- one draft -----------------------------------------------------------------------

      def one(prepared)
        Imports::Lock.with_prepared_product(prepared) do |acquired|
          next left(prepared) unless acquired

          prepared.reload
          # A draft that waits is skipped without a request: the page and
          # the report count it (ActivationCheck#summary).
          next if @check.refusal(prepared, run: @run)

          preview = own_dry_run(prepared)
          next left(prepared) if preview.nil?
          next @run.bump(:activations_nothing) if preview.planned? && !Shopify::Preview.sends?(preview)
          next left(prepared) if !preview.planned? || @check.write_refusal(prepared.reload, preview, since: @run.started_at, run: @run)
          next if gate

          write_once(prepared, preview)
        end
      rescue Imports::Busy
        left(prepared)
      rescue StandardError => e
        errored(prepared, e)
      end

      # An activation dry run made now, at most the run's limit of them
      # (IMPORT_AUTOMATION_LIMIT). The shop is asked first here, not before:
      # a run with no draft to look at sends it nothing for the activations.
      def own_dry_run(prepared)
        unless @dry_runs.ready?
          stop_activations("shop_stopped", "No activation was begun: #{SHOP_STOPS.fetch(@dry_runs.stop, 'the shop could not be read')}.")
          return nil
        end
        return nil if @made >= @run.batch_limit

        @made += 1
        preview = @dry_runs.activation_for(prepared)
        stop_activations("shop_stopped", "No further activation was begun: #{SHOP_STOPS.fetch(@dry_runs.stop, @dry_runs.stop)}.") if @dry_runs.stop
        preview
      end

      def left(prepared)
        @left << prepared.id
        @run.bump(:activations_left)
      end

      # An error of the draft's work that the write itself did not catch
      # (write_once does, and closes its attempt): noted by its class alone,
      # since a message may carry data. The draft waits until the next
      # business day, so that it does not come first again every hour.
      def errored(prepared, error)
        @errored = true
        @left << prepared.id
        @run.activation_errors = (@run.activation_errors + [ prepared.id ]).uniq
        @run.bump(:activations_left)
        unless @run.noted?("activation_error")
          @run.note("activation_error", "The activation work of a draft broke off with an error (#{error.class.name}): the draft waits until the next business day, " \
                                        "and the run went on with the next. import_runs.activation_errors names the products.")
        end
        EventLog.error("import.automation_activation_error", run: @run.id, prepared_product: prepared.id, error: error.class.name)
      end

      # The attempt row first, committed, outside any transaction: the guard
      # against a second attempt holds also when the process dies during the
      # write. Its outcome in the ensure: the push the write returned or
      # recorded, failed where the write raised or the shop's client met an
      # error (#88); a signal leaves it open for the next run.
      def write_once(prepared, preview)
        attempt = begin
          ScheduledActivation.create!(prepared_product: prepared, import_run: @run, preview: preview, shop_domain: FeedSettings.import_automation_shop, started_at: @now.call)
        rescue ActiveRecord::RecordNotUnique
          return left(prepared)
        end
        @run.save!

        push = error = nil
        begin
          push = @writer.activation(prepared, preview)
        rescue SignalException
          signalled = true
          raise
        rescue StandardError => e
          error = e
        ensure
          attempt.finish!(push || recorded(prepared, preview), now: @now.call, failed: error.present? || @writer.client&.error.present?) unless signalled
        end
        decide(prepared, push, error)
      end

      # The write of this product the push recorded when it raised.
      def recorded(prepared, preview) = prepared.shop_pushes.written.where("id > ?", preview.id).order(:id).last

      def decide(prepared, push, error)
        status = push&.status
        EventLog.public_send(
          status == "done" ? :info : :warn, "import.automation_activation",
          run: @run.id, prepared_product: prepared.id, status: status || "error", error: error&.class&.name,
          steps: push&.steps.to_a.map { |step| "#{step['name']}:#{step['status']}" }
        )
        client = @writer.client
        if error || client&.error || status == "failed" || status.nil?
          @run.bump(:activations_failed)
          @failed = true
          what = error ? "broke off (#{error.class.name})" : (client&.error ? "met an error of the shop (#{client.error.class.name})" : "failed")
          stop_activations("write_failed", "The activation of prepared product #{prepared.id} #{what}: no further draft is activated today. A person looks in the shop.")
        elsif status == "done"
          @run.bump(:activations_done)
        elsif status == "incomplete"
          @run.bump(:activations_incomplete)
          stop_activations("write_incomplete", "The shop does not show prepared product #{prepared.id} as active after the activation: no further draft is " \
                                               "activated in this run.")
        else
          @run.bump(:activations_blocked)
          stop_activations("write_blocked", "The activation of prepared product #{prepared.id} was blocked: no further draft is activated in this run.")
        end
      end

      # What the run would activate and did not reach (the limits, the time,
      # a stop), as ActivationCheck counts it; a draft it left is counted
      # there, not here. A draft whose check breaks off with an error (it is
      # in activation_errors then) is not counted: the count must not end
      # the run.
      def waiting
        check = ActivationCheck.new(now: @now)
        rest = PreparedProduct.where(id: check.candidate_ids - @left).to_a.count do |prepared|
          check.refusal(prepared).nil?
        rescue StandardError
          false
        end
        @run.bump(:activations_waiting, rest)
      end
    end
  end
end
