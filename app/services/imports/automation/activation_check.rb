module Imports
  module Automation
    # Which drafts the scheduled run activates in the stage activate, and why
    # one waits (owner, 2026-12-17, #29; docs/IMPORT.md, "The
    # activations"). It reads the database and nothing else: no request, no
    # write. The writer (Activations), the page of the scheduled runs,
    # ops:check and the daily report all ask it, so that none of them counts
    # a second way.
    #
    #   check = Imports::Automation::ActivationCheck.new(now: Time.current)
    #   check.candidate_ids                    # the drafts of the scheduled run, oldest first
    #   check.refusal(prepared)                # => Refusal or nil
    #   check.write_refusal(prepared, preview, since: run.started_at, run: run)
    #   check.due_at(prepared)                 # when its waiting time ends
    #   check.summary                          # => { "would_activate" => n, "waiting" => { code => n }, "first" => [ids], "due" => [[id, time]] }
    #
    # What calls for a look is a state, not an event: a draft the scheduled
    # run created itself (shop_products: origin created, linked by the
    # scheduled run) that a push last read as a draft. A draft a person
    # pushed is a person's to activate (decision C of #29); one a person
    # activated or archived in the shop drops out at the next reading.
    # Oldest draft first: nothing waits behind a newer one.
    class ActivationCheck
      Refusal = Data.define(:code, :detail)

      # The refusals, in the order they are asked; the first that holds is
      # the reason.
      CODES = %w[
        attempted on_hold not_ready waiting_time draft_in_doubt person_at person_write_failed successor_open
        preparation_due stock_unknown supplier_unknown stock_to_lower nothing_on_offer activation_error looked_at
      ].freeze
      ACTIVATE = "would_activate".freeze
      # What each count says, in a few words, on the pages that show it.
      LABELS = {
        ACTIVATE => "would be activated", "attempted" => "attempted before", "on_hold" => "paused or held", "not_ready" => "not ready",
        "waiting_time" => "in its waiting time", "draft_in_doubt" => "its creation is in doubt", "person_at" => "a person is at it",
        "person_write_failed" => "a person's write failed", "successor_open" => "a successor is proposed", "preparation_due" => "its preparation is due",
        "stock_unknown" => "the shop's stock is not known", "supplier_unknown" => "the supplier's state is not known", "stock_to_lower" => "its stock is to be lowered", "nothing_on_offer" => "nothing on offer", "activation_error" => "an error today",
        "looked_at" => "waits for a person"
      }.freeze
      # Only for the writer: the dry run is not the run's own and fresh, or
      # not one an activation may rest on.
      NOT_OWN = "not_own_dry_run".freeze
      DRY_RUN_REFUSALS = %w[not_own_dry_run not_an_activation dry_run_blocked already_active not_status_alone notes_wait].freeze
      # How old the run's own activation dry run may be for a write.
      FRESH = 10.minutes

      # The notes of an activation dry run a draft may be activated with
      # (owner, 2026-12-17, #29): an allow-list, the two the drafts pass, so
      # that a note added later waits until somebody decided about it. Do not
      # add a code without the owner's word (AGENTS.md).
      NOTES_THAT_PASS = %w[selling_plan_through_seal other_statue_in_shop].freeze
      # Every other note Shopify::ProductPlan, Shopify::Completion and
      # Shopify::Push know of: the plan may have changed since the draft was
      # created, and a draft that would lack something is not what was
      # planned. Each holds the draft back for a person.
      NOTES_THAT_WAIT = DraftCheck::NOTES_THAT_WAIT

      # What a dry run of the scheduled run was blocked for without reading
      # the shop's product: no reason to leave the draft to a person.
      NOT_READ = DryRuns::NOT_READ

      # now: a time, or what tells it (the run's clock: a run takes minutes).
      def initialize(now: Time.current)
        @now = now
      end

      # The IDs of the prepared products whose shop product is a draft the
      # scheduled run created itself, as a push last read it, oldest draft
      # first (shop_products.created_at, then its ID).
      def candidate_ids
        links = ShopProduct.where(origin: "created", linked_by: BY).order(:created_at, :id).pluck(:prepared_product_id, :shopify_product_id)
        states = ShopPush.latest_states(links.map(&:first))
        links.filter_map { |id, shop_id| id if states[id]&.status_of(shop_id) == "DRAFT" }
      end

      # When the draft's waiting time ends (IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS
      # after its creation), or nil without a draft of the run.
      def due_at(prepared)
        link = prepared.shop_product or return nil
        link.created_at + FeedSettings.import_automation_activate_after_hours.hours
      end

      # Why the scheduled run does not activate the draft now, or nil. run:
      # the run that asks, whose own drafts are never activated in it.
      def refusal(prepared, run: nil)
        return refuse("attempted", "The scheduled run set out to activate it before: a second attempt is a person's activation.") if attempted?(prepared)
        return refuse("on_hold", "A person paused or excluded the product, or its listing was joined into another product.") if prepared.held?
        return refuse("not_ready", "The product is not ready, or not eligible.") if !prepared.ready? || prepared.eligibility != "eligible"
        if (waiting = waiting_time(prepared, run))
          return waiting
        end
        if draft_in_doubt?(prepared)
          return refuse("draft_in_doubt", "The scheduled run's creation of it failed, or its outcome is not known, and no push of a person completed it since: " \
                                          "a person looks at it first.")
        end
        return refuse("person_at", "A person is at the product.") if Automation.person_at?(prepared, now: now)
        return refuse("person_write_failed", "The product's latest write is a person's and failed: it is theirs to settle.") if person_write_failed?(prepared)
        return refuse("successor_open", "A successor listing is proposed for it: a person decides first.") if successor_open?(prepared)
        if (step = preparation_due(prepared))
          return refuse("preparation_due", "The step \"#{step}\" of its preparation is due again: the run prepares it first, and looks again in a later run.")
        end
        stock = stock_refusal(prepared)
        return stock if stock
        return refuse("activation_error", "The scheduled run's activation work for it broke off with an error this business day: it waits until the next one.") if errored?(prepared)
        return refuse("looked_at", "Its latest activation dry run found something only a person settles: it is looked at again after a day.") if looked_at?(prepared)

        nil
      end

      # The same, for the write itself: and its dry run is the run's own, of
      # this run (since: when the run started), at most FRESH old, an
      # activation that found nothing in the way, would send the status and
      # nothing else, and notes nothing but what NOTES_THAT_PASS names.
      def write_refusal(prepared, preview, since:, run: nil)
        refusal(prepared, run: run) || dry_run_refusal(prepared, preview, since)
      end

      # What the page of the scheduled runs, ops:check and the daily report
      # show: how many drafts the run would activate now, how many wait for
      # which reason, the first the next run would take, and the drafts in
      # their waiting time with the moment each is due, soonest first.
      def summary
        verdicts = self.verdicts
        taken = verdicts.filter_map { |prepared, found| prepared.id if found.nil? }
        waiting = verdicts.filter_map { |_prepared, found| found&.code }.tally
        due = verdicts.select { |_prepared, found| found&.code == "waiting_time" }.map { |prepared, _found| [ prepared.id, due_at(prepared) ] }
        { ACTIVATE => taken.size, "waiting" => CODES.filter_map { |code| [ code, waiting[code] ] if waiting[code] }.to_h,
          "first" => taken.first(FeedSettings.import_automation_activations_per_run), "due" => due.sort_by { |id, at| [ at, id ] } }
      end

      # The filters a list of prepared products takes: what the run would
      # activate, and each reason a draft waits.
      def self.filters = [ ACTIVATE, *CODES ]

      # The IDs of the drafts the run would activate (ACTIVATE), or that wait
      # for the refusal with the code.
      def ids_with(code) = verdicts.filter_map { |prepared, found| prepared.id if (found.nil? && code == ACTIVATE) || found&.code == code }

      # The drafts nothing holds back now, in the order the run takes them.
      def qualifying = verdicts.filter_map { |prepared, found| prepared.id if found.nil? }

      # [[PreparedProduct, its refusal or nil]], in the order of the candidates.
      def verdicts
        ids = candidate_ids
        loaded = PreparedProduct.where(id: ids).includes(:shop_product, :scheduled_draft, :scheduled_activation).index_by(&:id)
        ids.filter_map { |id| [ loaded[id], refusal(loaded[id]) ] if loaded[id] }
      end

      private

      def refuse(code, detail) = Refusal.new(code: code, detail: detail)

      def attempted?(prepared) = ScheduledActivation.exists?(prepared_product_id: prepared.id)

      # Never in the run that created the draft, and never before its
      # waiting time ended (there is no 0).
      def waiting_time(prepared, run)
        if run && prepared.scheduled_draft&.import_run_id == run.id
          return refuse("waiting_time", "The scheduled run created the draft in this run: it is activated by a later run, after its waiting time.")
        end
        at = due_at(prepared)
        refuse("waiting_time", "The draft waits until #{at.utc.iso8601} (IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS).") if at.nil? || at > now
      end

      # Its creation by the run ended failed or unknown, and no push of a
      # person ended done since. A creation that ended incomplete is no
      # doubt: the activation reads the draft itself.
      def draft_in_doubt?(prepared)
        attempt = prepared.scheduled_draft
        return true if attempt&.open?
        return false unless attempt && ScheduledDraft::DOUBTFUL.include?(attempt.status)

        !prepared.shop_pushes.written.where(status: "done").where.not(started_by: BY).where("created_at > ?", attempt.started_at).exists?
      end

      def person_write_failed?(prepared)
        latest = prepared.shop_pushes.written.order(:id).last
        latest.present? && !Automation.scheduled?(latest) && latest.failed?
      end

      def successor_open?(prepared)
        SuccessorCandidate.open.where(prepared_product_id: prepared.id).or(SuccessorCandidate.open.where(successor_id: prepared.id)).exists?
      end

      # A required step that is due again, as a push asks after a reading:
      # the optional steps are not waited for.
      def preparation_due(prepared) = Imports::Pipeline.new(prepared, now: now).due_step(required_only: true)

      # The stock rule, from the database (Stock::Status, the reader the
      # stock run and the report use; decision F of #29), over the variants
      # the import keeps, in this order: what is not known first, since a
      # cut and a unit on offer are judged on known numbers alone. A number
      # the shop never stated (stock_unknown), and a supplier's state that is
      # not known (supplier_unknown: never read, not read within
      # STOCK_SUPPLIER_MAX_AGE_HOURS, or its last reading failed), make the
      # draft wait: what the shop would offer customers cannot be told. Then
      # the rule wants no number lowered, and leaves at least one variant a
      # unit the shop states.
      def stock_refusal(prepared)
        rows = Stock::Status.rows(ShopVariant.managed.joins(:shop_product).where(shop_products: { prepared_product_id: prepared.id }), now: now)
        if rows.any? { |row| row.available.nil? }
          return refuse("stock_unknown", "The shop has not stated the stock of a variant yet: the daily run, or the stock run where it is released, reads it first.")
        end
        if rows.any? { |row| row.supplier.unknown? }
          return refuse("supplier_unknown", "What the supplier's listing says of a variant is not known (never read, not read recently, or its last reading failed): " \
                                            "the synchronisation reads it first.")
        end
        if rows.any? { |row| row.decision&.lowers?(row.available) }
          return refuse("stock_to_lower", "The stock rule wants a lower number for a variant than the shop last stated: the maintenance run lowers it first.")
        end
        return nil if rows.any? { |row| row.available.positive? }

        refuse("nothing_on_offer", "The stock rule leaves no variant a unit on offer (sold out, closed or gone at the supplier and no own units), or the import " \
                                   "keeps none of its variants: a person decides.")
      end

      def errored?(prepared)
        ImportRun.where(started_at: ScheduledDraft.business_day(FeedSettings.business_day(now))).where("? = ANY(activation_errors)", prepared.id).exists?
      end

      # The scheduled run's latest activation dry run of the draft, younger
      # than IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS, found something in the
      # way or noted something that waits, and no push of a person,
      # decision or preparation came after it: without this the draft would
      # get a dry run every hour for nothing.
      def looked_at?(prepared)
        latest = prepared.shop_pushes.where(started_by: BY, action: Shopify::Push::ACTIVATE, dry_run: true).order(:id).last
        return false if latest.nil? || latest.created_at < now - FeedSettings.import_automation_dry_run_after_hours.hours
        return false if prepared.shop_pushes.where("id > ?", latest.id).where.not(started_by: BY).exists?
        return false if prepared.decisions.where("created_at >= ?", latest.created_at).exists?
        return false if prepared.steps.where("finished_at > ?", latest.created_at).exists?

        blockers = latest.blockers.map { |problem| problem["code"] }
        return blockers.any? { |code| NOT_READ.exclude?(code) } if blockers.any?

        (latest.notes.map { |problem| problem["code"] } - NOTES_THAT_PASS).any?
      end

      def dry_run_refusal(prepared, preview, since)
        unless preview&.dry_run? && preview.prepared_product_id == prepared.id && Automation.scheduled?(preview) && preview.created_at >= now - FRESH && preview.created_at >= since
          return refuse(NOT_OWN, "The dry run is not the scheduled run's own of this run, or is older than #{FRESH.in_minutes.to_i} minutes.")
        end
        return refuse("not_an_activation", "The dry run is not an activation.") unless preview.activation?
        unless preview.planned?
          return refuse("dry_run_blocked", "Its dry run found something in the way: #{preview.blockers.map { |problem| problem['code'] }.uniq.join(', ').presence || 'unknown'}.")
        end
        return refuse("already_active", "Its dry run found nothing to send: the shop's product is active already.") unless Shopify::Preview.sends?(preview)

        steps = preview.steps_after_readings
        unless steps.size == 1 && steps.first["name"] == Shopify::Push::ACTIVATE && steps.first["status"] == "planned"
          return refuse("not_status_alone", "Its dry run would send more than the status: #{steps.map { |step| step['name'] }.uniq.join(', ')}.")
        end

        lacking = preview.notes.map { |problem| problem["code"] }.uniq - NOTES_THAT_PASS
        refuse("notes_wait", "Its dry run notes #{lacking.join(', ')}: a person looks first.") if lacking.any?
      end

      def now = @now.respond_to?(:call) ? @now.call : @now
    end
  end
end
