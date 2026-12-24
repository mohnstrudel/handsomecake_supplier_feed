module Imports
  module Automation
    # Stage 2 of the scheduled run (IMPORT_AUTOMATION=drafts, and activate,
    # which includes it; owner, 2026-12-10: the automation also pushes
    # products that have no problem; #28; docs/IMPORT.md, "The drafts"):
    # after its dry runs, the run creates the new products nothing stands in
    # the way of, as drafts, and nothing else. It never activates: that is
    # Activations', in the stage activate alone.
    #
    # It writes through Writer, the third place a client that may write is
    # built (AGENTS.md): from Shopify::WriteConfirmation, with the scheduled
    # run as who (BY), the product whose dry run the run has just made as
    # which, and IMPORT_AUTOMATION_SHOP, which must be the configured domain,
    # as which shop. Imports::Automation::Run calls it and nothing else does:
    # in the task's process, under the run's lock, one product after the other.
    #
    # A side product keeps a distance (#121; Spacing): where its turn has
    # not come, the run passes it over, without a dry run and without an
    # attempt, and goes on with the next candidate. The first time it does,
    # it writes the product's wait (DraftWait: this class is its only
    # writer); 14 days later the product is a person's to decide. The rule
    # only holds back, within the limits and every check below.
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
      NO_READING = Writer::NO_READING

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
        @writer = Writer.new(now: now)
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
        note_spaced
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
        if !FeedSettings.import_automation_creates_drafts? || !@run.creates_drafts? then "stage_changed"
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
          # the page and the report count it (DraftCheck#summary). So is a
          # side product whose turn has not come (#121): no dry run, no
          # reading of its listing, no attempt, nothing against a limit.
          found = @check.refusal(prepared, prepared.shop_pushes.order(:id).last)
          next spaced(prepared, found) if found

          preview = own_dry_run(prepared)
          next left(prepared) if preview.nil? || !this_run?(preview)

          # Asked again before the attempt's row, from the database: a
          # person may have pushed a side product while the dry run was made.
          found = @check.write_refusal(prepared.reload, preview)
          next spaced(prepared, found) || left(prepared) if found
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
      # returned or recorded, failed where the write raised or the shop's
      # client met an error (#88); a signal leaves it open for the next run.
      def write_once(prepared, preview)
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
          attempt.finish!(push || recorded(prepared, preview), now: @now.call, failed: error.present? || @writer.client&.error.present?) unless signalled
        end
        decide(prepared, push, error)
      end

      # The write: through the scheduled run's writer, the third place a
      # client that may write is built, for the creation of a draft.
      def write(prepared, preview) = @writer.draft(prepared, preview)

      # The write of this product the push recorded when it raised.
      def recorded(prepared, preview) = prepared.shop_pushes.written.where("id > ?", preview.id).order(:id).last

      def decide(prepared, push, error)
        status = push&.status
        EventLog.public_send(
          status == "done" ? :info : :warn, "import.automation_draft",
          run: @run.id, prepared_product: prepared.id, status: status || "error", error: error&.class&.name,
          steps: push&.steps.to_a.map { |step| "#{step['name']}:#{step['status']}" }
        )
        client = @writer.client
        if error || client&.error || status == "failed" || status.nil?
          @run.bump(:drafts_failed)
          what = error ? "broke off (#{error.class.name})" : (client&.error ? "met an error of the shop (#{client.error.class.name})" : "failed")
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

      # A side product the run passes over for the distance and for nothing
      # else (#121): counted, and the first time its wait is written, the
      # one row the 14 days count from. nil for every other refusal.
      def spaced(prepared, found)
        return nil unless found.code == DraftCheck::DISTANCE

        @run.bump(:drafts_spaced)
        return true if DraftWait.exists?(prepared_product_id: prepared.id)

        DraftWait.create!(prepared_product: prepared, import_run: @run, waiting_since: @now.call)
        EventLog.info("import.automation_draft_waits", run: @run.id, prepared_product: prepared.id)
        true
      end

      # What the run says of the side products it passed over.
      def note_spaced
        passed = @run.number(:drafts_spaced)
        return unless passed.positive?

        @run.note(DraftCheck::DISTANCE, "#{passed} side #{passed == 1 ? 'product was passed over: its' : 'products were passed over: their'} turn has not come. " \
                                        "The scheduled run creates a side product after #{Spacing::MAINS_BETWEEN} main products, or a day after the last side one. " \
                                        "Nothing is wrong. Push one yourself to send it now.")
      end

      # What the run would create and did not reach (the limits, the time,
      # a stop), as DraftCheck counts it; a product it left is counted there,
      # not here.
      def waiting = @run.bump(:drafts_waiting, (DraftCheck.new(now: @now).qualifying - @left).size)
    end
  end
end
