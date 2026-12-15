module Imports
  module Automation
    # Stage 2 of the scheduled run (IMPORT_AUTOMATION=drafts; owner,
    # 2026-12-10: the automation also pushes products that have no problem;
    # #28; docs/IMPORT.md, "The drafts"): after its dry runs, the run creates
    # the new products nothing stands in the way of, as drafts, and nothing
    # else.
    #
    # The third place a client that may write is built (AGENTS.md): from
    # Shopify::WriteConfirmation, with the scheduled run as who (BY), the
    # product whose dry run the run has just made as which, and
    # IMPORT_AUTOMATION_SHOP, which must be the configured domain, as which
    # shop. Imports::Automation::Run calls it and nothing else does: in the
    # task's process, under the run's lock, one product after the other.
    #
    # Each product is checked under its lock (DraftCheck): ready, not held,
    # not in the shop, nobody at it, no open successor proposal, no value a
    # model named while IMPORT_AUTOMATION_MODEL_VARIANTS is off, never set
    # out to create before, and a dry run of this run, minutes old, that
    # would create, found nothing in the way, plans every step and notes
    # nothing but what DraftCheck::NOTES_THAT_PASS names. The write is
    # Shopify::Push as it is, told which dry run it rests on (confirms:), so
    # that the push checks it again under the lock (Shopify::Preview).
    #
    # One attempt per product, ever: its scheduled_drafts row is committed
    # before anything is sent and gets its outcome in an ensure. A process
    # that dies during a write leaves the row open; the next run closes it as
    # unknown, and nothing is created twice.
    #
    # At most IMPORT_AUTOMATION_DRAFTS_PER_RUN a run and
    # IMPORT_AUTOMATION_DRAFTS_PER_DAY a business day, counted by attempts.
    # Before every product the gates are read again: the stage, the shop, an
    # administrator's stop (AutomationStop, from the database), a doubt of
    # the day, the limits, the time. A write that does not read back as done
    # ends the writes of the run; one that failed, or whose outcome is not
    # known, ends them for the business day.
    class Drafts
      # How old a dry run of this run may be for a write.
      FRESH = 10.minutes
      # No product is begun later in a run: a dry run with a reading of the
      # listing and a write must end before the Scheduler ends the dyno, also
      # with the time box at its longest.
      LATEST_START = 45.minutes
      # What the write's plan says where a listing became too old for the
      # starting stock after the dry run: the write asks the supplier nothing.
      NO_READING = "The scheduled run's write reads no listing: its dry run did, and the next run reads it again.".freeze

      # stop: why the writes ended (WRITE_STOPS), or nil; out_of_time: the
      # time ended them; closed_unknown: the run closed an attempt a process
      # that died left open.
      Result = Data.define(:stop, :out_of_time, :closed_unknown) do
        def blocked? = stop == "write_failed" || closed_unknown
      end

      # dry_runs: the run's DryRuns, which makes a dry run where a product
      # has none of this run that is fresh. elapsed: the seconds since the
      # run began.
      def initialize(run:, dry_runs:, now:, elapsed:)
        @run = run
        @dry_runs = dry_runs
        @now = now
        @elapsed = elapsed
        @check = DraftCheck.new(now: now)
        @made = 0
        @left = []
      end

      def call
        close_open
        ids = @check.candidates.pluck(:id)
        ids.each do |id|
          break if gate

          prepared = PreparedProduct.find_by(id: id) or next
          attempt_one(prepared)
          @run.save!
          break if @stop || @out_of_time
        end
        gate if ids.empty?
        waiting
        @run.save!
        Result.new(stop: @stop, out_of_time: @out_of_time == true, closed_unknown: @closed_unknown == true)
      end

      private

      # --- what a process that died left --------------------------------------------

      # The run holds its lock: an attempt without an outcome belongs to a
      # process that died during its write. What it sent is not known; a
      # person looks in the shop. The product is never attempted again.
      def close_open
        ScheduledDraft.open.order(:id).each do |attempt|
          attempt.update!(status: "unknown", finished_at: @now.call)
          @closed_unknown = true
          @run.note("draft_unknown", "The scheduled run's attempt to create prepared product #{attempt.prepared_product_id} has no outcome: its process stopped " \
                                     "during the write. Look in the shop for it before anything is pushed.")
          EventLog.warn("import.automation_draft_unknown", run: @run.id, prepared_product: attempt.prepared_product_id, attempt: attempt.id)
        end
      end

      # --- the gates --------------------------------------------------------------------

      # The first gate that holds, or nil; it ends the writes of the run.
      def gate
        code = gate_code or return nil
        case code
        when "drafts_day_limit"
          @run.note(code, "The scheduled run created as many drafts as a business day allows (IMPORT_AUTOMATION_DRAFTS_PER_DAY, " \
                          "#{FeedSettings.import_automation_drafts_per_day}): the rest wait for the next day.")
        when "drafts_run_limit"
          @run.note(code, "The scheduled run created as many drafts as a run allows (IMPORT_AUTOMATION_DRAFTS_PER_RUN, " \
                          "#{FeedSettings.import_automation_drafts_per_run}): the rest wait for the next run.")
        when "time_box"
          @out_of_time = true
          @run.note("time_box", TIME_BOX) unless @run.noted?("time_box")
        else stop_writes(code, "No draft was begun: #{WRITE_STOPS.fetch(code)}.")
        end
        code
      end

      def gate_code
        day = FeedSettings.business_day(@now.call)
        if !FeedSettings.import_automation_writes? || @run.stage != "drafts" then "stage_changed"
        elsif !FeedSettings.import_automation_shop_named? then "shop_not_named"
        elsif AutomationStop.active then "stopped_by_person"
        elsif ScheduledDraft.doubtful.on_day(day, by: :finished_at).exists? then "doubt_today"
        elsif ScheduledDraft.on_day(day).count >= FeedSettings.import_automation_drafts_per_day then "drafts_day_limit"
        elsif ScheduledDraft.where(import_run_id: @run.id).count >= FeedSettings.import_automation_drafts_per_run then "drafts_run_limit"
        elsif over_time? then "time_box"
        elsif @dry_runs.stop then "shop_stopped"
        elsif @dry_runs.reading_refused? then "supplier_refused"
        end
      end

      def over_time?
        elapsed = @elapsed.call
        elapsed > FeedSettings.import_automation_max_runtime_seconds || elapsed > LATEST_START.to_i
      end

      def stop_writes(code, detail)
        @stop ||= code
        @run.write_stop ||= code
        @run.note(code, detail)
        level = %w[write_failed doubt_today supplier_refused].include?(code) ? :warn : :info
        EventLog.public_send(level, "import.automation_drafts_stopped", run: @run.id, code: code)
      end

      # --- one product -----------------------------------------------------------------

      def attempt_one(prepared)
        Imports::Lock.with_prepared_product(prepared) do |acquired|
          next left(prepared) unless acquired

          prepared.reload
          # A product that waits for a person is skipped without a request:
          # the page and the report count it (DraftCheck#summary).
          next if @check.refusal(prepared, prepared.shop_pushes.order(:id).last)

          preview = own_dry_run(prepared)
          next left(prepared) if preview.nil? || !this_run?(preview) || @check.write_refusal(prepared.reload, preview)
          next if gate

          write_once(prepared, preview)
        end
      rescue Imports::Busy
        left(prepared)
      end

      # The latest push where it is a dry run of this run, made at most FRESH
      # ago; otherwise one made now, at most the run's limit of them. One of
      # an earlier run, however young, is not taken: the write rests on what
      # this run read.
      def own_dry_run(prepared)
        latest = prepared.shop_pushes.order(:id).last
        return latest if latest&.dry_run? && Automation.scheduled?(latest) && latest.created_at >= @now.call - FRESH && this_run?(latest)
        return nil if @made >= @run.batch_limit

        @made += 1
        @dry_runs.make_for(prepared)
      end

      def this_run?(push) = push.created_at >= @run.started_at

      # The attempt row first, committed, outside any transaction: the
      # guard against a second attempt holds also when the process dies
      # during the write. Its outcome in the ensure: the push the write
      # returned or recorded; a signal leaves it open for the next run.
      def write_once(prepared, preview)
        @client = nil
        attempt = begin
          ScheduledDraft.create!(prepared_product: prepared, import_run: @run, preview: preview, shop_domain: FeedSettings.import_automation_shop, started_at: @now.call)
        rescue ActiveRecord::RecordNotUnique
          return
        end
        @run.save!

        push = error = nil
        begin
          push = write(prepared, preview)
        rescue SignalException
          signalled = true
          raise
        rescue StandardError => e
          error = e
        ensure
          attempt.finish!(push || recorded(prepared, preview), now: @now.call) unless signalled
        end
        decide(prepared, push, error)
      end

      # The only lines that build a writing client in the scheduled run.
      def write(prepared, preview)
        confirmation = Shopify::WriteConfirmation.new(by: BY, products: [ prepared.id ] & [ preview.prepared_product_id ], shop: FeedSettings.import_automation_shop)
        # The third place a client that may write is built (AGENTS.md): for this product only, in the stage drafts.
        confirmed = FeedSettings.import_automation_writes? && confirmation.confirmed?
        return unconfirmed(prepared, confirmation) unless confirmed

        @client = DryRuns::Watch.new(Shopify::Client.new(allow_mutations: confirmed))
        Shopify::Push.new(by: BY, client: @client, seal: Seal::Client.new(allow_writes: confirmed), write: confirmed, now: @now,
                          may_read: ->(_ids) { NO_READING }, may_read_references: -> { DryRuns::NO_REFERENCE_READING }).call(prepared, confirms: preview)
      end

      # Nothing is sent, not even a query.
      def unconfirmed(prepared, confirmation)
        detail = case confirmation.missing
        when :products then "The dry run is of another product. Nothing was sent."
        when :shop then "IMPORT_AUTOMATION_SHOP does not name the configured shop. Nothing was sent."
        else "The write was not confirmed. Nothing was sent."
        end
        ShopPush.refused!(prepared, by: BY, dry_run: false, code: "push_not_confirmed", detail: detail, now: @now.call)
      end

      # The write of this product the push recorded when it raised.
      def recorded(prepared, preview) = prepared.shop_pushes.written.where("id > ?", preview.id).order(:id).last

      def decide(prepared, push, error)
        status = push&.status
        EventLog.public_send(
          status == "done" ? :info : :warn, "import.automation_draft",
          run: @run.id, prepared_product: prepared.id, status: status || "error", error: error&.class&.name,
          steps: push&.steps.to_a.map { |step| "#{step['name']}:#{step['status']}" }
        )
        if error || @client&.error || status == "failed" || status.nil?
          @run.bump(:drafts_failed)
          what = error ? "broke off (#{error.class.name})" : (@client&.error ? "met an error of the shop (#{@client.error.class.name})" : "failed")
          stop_writes("write_failed", "The draft of prepared product #{prepared.id} #{what}: no further draft is created today. A person looks at it first.")
        elsif status == "done"
          @run.bump(:drafts_created)
        elsif status == "incomplete"
          @run.bump(:drafts_incomplete)
          stop_writes("write_incomplete", "The draft of prepared product #{prepared.id} does not read back as complete: no further draft is created in this run.")
        else
          @run.bump(:drafts_blocked)
          stop_writes("write_blocked", "The write of prepared product #{prepared.id} was blocked: no further draft is created in this run.")
        end
      end

      def left(prepared)
        @left << prepared.id
        @run.bump(:drafts_left)
      end

      # What the run would create and did not reach (the limits, the time,
      # a stop), as DraftCheck counts it; a product it left is counted there,
      # not here.
      def waiting = @run.bump(:drafts_waiting, (DraftCheck.new(now: @now).qualifying - @left).size)
    end
  end
end
