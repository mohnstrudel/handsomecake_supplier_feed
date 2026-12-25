module Imports
  # Prepares one product: runs the steps in order, each at most once per
  # input, and records how each ended.
  #
  #   Imports::Pipeline.new(prepared).run
  #
  # * A step that succeeded for its present input is not run again. That is
  #   what makes a run cheap when nothing changed, and safe to repeat after
  #   an interruption.
  # * A step that reports an exclusion ends the preparation: the steps after
  #   it are skipped, so that no model is asked about a product the shop
  #   does not sell. A step that reports a stop ends it the same way until a
  #   person decided (Steps::CompareSuccessor).
  # * A step that cannot run now (no budget, model work switched off, no
  #   exchange rate) is blocked and tried again on the next run. The steps
  #   that do not depend on it still run: a price needs no model.
  # * A step that fails is tried again on later runs, IMPORT_STEP_MAX_ATTEMPTS
  #   times for the same input. Then it waits for a person.
  # * A step that waited because a step it requires was not done keeps the
  #   input its record was taken with and what it reported. Once that step
  #   is done and the input is the same, the record stands again as it
  #   was: nothing is executed and nobody is asked (#120). A wait is no
  #   reason to do the work twice: a record of an earlier shape of the
  #   input holds across it, and so does the record of the products
  #   prepared before the image order.
  # * A step that was to show a model a photo and found another file than
  #   the one the content review approved (Images::ChangedError) has not
  #   failed: the picture is not shown, the content review of the product
  #   is due again, and the step waits for it (#120). The next run reviews
  #   what the supplier has now and goes on from there.
  # * A product a person paused or ruled out, or one that was joined into a
  #   product of the shop, is not worked on at all, whoever starts the run;
  #   a product that becomes held while its steps run (a step joined it) is
  #   not worked on further.
  # * At the end of every run, after its state, a successor proposal the
  #   product is the new listing of lapses where it no longer stands: the
  #   listing is gone, a step excluded it, or what a person changed was not
  #   lapsed by their decision (Successors::Lapse; #71). Only the rows of
  #   the new side: the run holds that product's lock and no other.
  #
  # #due_step says, without running anything, whether a run would do
  # something now: what the scheduled run takes a product up again for.
  # With required_only it leaves the optional steps out: what a push asks
  # before it creates a product.
  class Pipeline
    STEPS = [
      Steps::CheckEligibility, Steps::ReadVariants, Steps::CalculatePrices, Steps::ReviewImages, Steps::ProposeVariantValues, Steps::ExplainVersions,
      Steps::CompareSuccessor, Steps::Analyze, Steps::FindFranchise, Steps::BuildIdentity, Steps::WriteDescription, Steps::TranslateDescription,
      Steps::OrderImages
    ].freeze
    STEP_NAMES = STEPS.map(&:step_name).freeze
    # Steps whose state never keeps a product from ready (Steps::Base.optional).
    OPTIONAL = STEPS.select(&:optional?).map(&:step_name).freeze
    # Reasons a model cannot be asked that hold for every product alike.
    AI_STOPS = %w[ai_disabled ai_not_configured ai_budget ai_account ai_price_unknown].freeze
    # The product's own budget (AI_MAX_COST_PER_PRODUCT_USD, 30 days) is used
    # up: that holds for this product only, and the next one may be worked on.
    PRODUCT_BUDGET = "ai_product_budget".freeze
    # A step that asks a model only after the content review waits for it
    # (Steps::ProposeVariantValues): with the same input it waits on, and
    # its input names whether the review succeeded.
    WAITING_FOR_REVIEW = "waiting_for_image_review".freeze
    # A step found a photo that is no longer the file the content review
    # approved (Images::ChangedError): the review is due again, and the
    # step runs after it. Not one of the waits that stay: a run tries it
    # again, and where the picture still is another, the review is due
    # once more.
    PICTURE_CHANGED = "picture_changed".freeze
    # The parts of a result only a step that succeeded leaves (Steps::Outcome#to_h).
    OUTCOME = %w[review exclusion notes].freeze

    # ran: the names of the steps that were executed. locked: another
    # process is working on the product. ai_stop: why no model can be asked
    # any more in this run, if that is so. supplier_refused: the supplier's
    # host refused access; it must not be asked again in this run.
    Result = Data.define(:prepared, :ran, :locked, :ai_stop, :supplier_refused)

    def self.optional?(name) = OPTIONAL.include?(name.to_s)

    # The steps whose result is sent with the write that creates a product
    # and that nothing adds to a product the shop has afterwards: the lines
    # of the letters, which are part of the description (#117). A creation
    # waits while one of them would run. Not every step: any due step would
    # hold back every product whenever the shop's entries were read again.
    CREATED_WITH = %w[version_lines].freeze
    REVIEW = "image_review".freeze

    def self.ai_blocker
      return "ai_disabled" unless FeedSettings.import_ai_enabled?

      "ai_not_configured" unless FeedSettings.ai_configured?
    end

    # ai_blocker: pass a reason to keep this run from asking a model.
    # force: names of steps to run again although their input is unchanged.
    def initialize(prepared, client: nil, workspaces: Images::Workspace, ai_blocker: self.class.ai_blocker, now: Time.current, random: SecureRandom, run_key: nil)
      @prepared = prepared
      @client = client
      @workspaces = workspaces
      @ai_blocker = ai_blocker
      @now = now
      @random = random
      @run_key = run_key
    end

    def run(force: [])
      Lock.with_prepared_product(@prepared) do |acquired|
        next Result.new(prepared: @prepared, ran: [], locked: true, ai_stop: nil, supplier_refused: false) unless acquired

        @prepared.reload
        @ai_stop = nil
        @supplier_refused = false
        @held_now = false
        product = @prepared.supplier_product
        ran = product && !@prepared.held? ? work(product, Array(force).map(&:to_s)) : []
        # A step that joined the product held it through another object.
        @prepared.reload if @held_now
        State.refresh!(@prepared)
        # After the state: an exclusion a step reported this run is read from it.
        Successors::Lapse.call(SuccessorCandidate.where(successor_id: @prepared.id), by: Successors::AUTOMATIC, cause: "preparation", run_key: @run_key)
        EventLog.info("import.prepared", prepared_product: @prepared.id, state: @prepared.state, ran: ran)
        Result.new(prepared: @prepared, ran: ran, locked: false, ai_stop: @ai_stop, supplier_refused: @supplier_refused)
      end
    end

    # The name of the first step a run would execute now, or nil when a run
    # would do nothing but bookkeeping: every step succeeded for its present
    # input, failed as often as allowed for it, waits for a step that cannot
    # run, waits for model work while none may be asked (ai_blocker), or
    # waits for its product's own budget. The same walk as a run, with the
    # records as they are; it reads and changes nothing, and asks nobody.
    # required_only: an optional step that would run is not named (it keeps
    # no product from ready, and a push does not wait for it).
    def due_step(required_only: false)
      survey do |step|
        return step.class.step_name unless required_only && step.class.optional?
      end
      nil
    end

    # Whether a run would execute this one step now, whatever is due before
    # it: the same walk, with the records as they are. For what must not
    # be sent without what the step writes (the lines of the letters with
    # the description of a new product, #117), where waiting for every step
    # would hold back products the step has nothing to write for.
    def due?(name)
      survey(only: [ name.to_s ]) { return true }
      false
    end

    # The first of CREATED_WITH a run would execute now, or nil: a product
    # is not created while it is due (Shopify::Push, Automation::DraftCheck).
    # Nor while the content review would run (#120): a picture that is not
    # the reviewed file, or a listing whose images changed, is reviewed
    # before the product's images are sent with the creating write. The
    # review's record stays a success until a run gets to it, and a step
    # that found such a picture may be the optional one, whose wait leaves
    # the product ready: so the record's input is asked, not the state.
    def due_for_creation = (CREATED_WITH + [ REVIEW ]).detect { |name| due?(name) }

    private

    # Yields every step a run would execute now, in the pipeline's order:
    # the walk of a run, with the records as they are. It reads and changes
    # nothing, and asks nobody. only: the names of the steps that are asked
    # about; the input of no other step is read.
    def survey(only: nil)
      product = @prepared.supplier_product
      return if product.nil? || @prepared.held?

      records = @prepared.steps.index_by(&:name)
      context = Context.new(
        prepared: @prepared, product: product, client: nil, workspace: nil, ai_blocker: @ai_blocker, now: @now, random: @random, directory: nil, records: records
      )
      walk(context, [], ->(name) { records[name] }, only: only) do |verdict, record, step, fingerprint, _reason|
        yield step if verdict == :restore || (verdict == :run && !stays_blocked?(record, fingerprint))
        record
      end
    end

    def work(product, force)
      ran = []
      @workspaces.open(product.supplier) do |workspace|
        context = Context.new(
          prepared: @prepared, product: product, client: @client || Ai::Client.new(run_key: @run_key), workspace: workspace,
          ai_blocker: @ai_blocker, now: @now, random: @random, directory: Franchises::Directory.new, run_key: @run_key
        )
        records = ->(name) { ImportStep.find_or_create_by!(prepared_product: @prepared, name: name) }
        walk(context, force, records) do |verdict, record, step, fingerprint, reason|
          case verdict
          when :skip then skip(record, step)
          when :wait then wait(record, reason, forced: force.include?(record.name))
          when :restore then restore(record)
          when :run
            execute(step, record, fingerprint)
            ran << record.name
            @held_now = held_now?
          end
          record
        end
      end
      ran
    end

    # Goes through the steps in their order and yields what a run does with
    # each: :skip (an earlier step excluded the product), :wait (a step it
    # requires is not done; the reason says which), :current (it succeeded
    # for its present input), :restore (it had succeeded for its present
    # input and waited since for a step that is done now), :given_up (it
    # failed as often as allowed for that input) or :run. The block returns
    # the step's record as it stands afterwards. records: the record of a
    # step by its name.
    # only: the steps whose verdict is asked for (a survey of some steps);
    # the record of any other counts as it is, and its input is not read.
    def walk(context, force, records, only: nil)
      done = {}
      ended = false

      STEPS.each do |step_class|
        record = records.call(step_class.step_name)
        next yield(:skip, record, step_class.new(context), nil, nil) if ended

        missing = step_class.required.find { |name| !done[name] }
        next yield(:wait, record, nil, nil, "waiting_for_#{missing}") if missing

        if only.nil? || only.include?(step_class.step_name)
          step = step_class.new(context)
          fingerprint = held(record, step) || step.fingerprint
          verdict =
            if record&.succeeded? && record.input_fingerprint == fingerprint && !force.include?(record.name) then :current
            elsif record && waited?(record, step_class, fingerprint) && !force.include?(record.name) then :restore
            elsif record && given_up?(record, fingerprint, force) then :given_up
            else :run
            end
          record = yield(verdict, record, step, fingerprint, nil)
          break if @supplier_refused || @held_now
        end
        next unless record&.succeeded?

        done[record.name] = true
        ended = record.reasons("exclusion").any? || record.reasons("stop").any?
      end
    end

    # The digest a step's record was taken with, where it is that of the
    # present input in another of the shapes the input can take
    # (Steps::Base#alternate_fingerprints): such a record holds as it is.
    def held(record, step)
      recorded = record&.input_fingerprint
      recorded if recorded && step.alternate_fingerprints.include?(recorded)
    end

    # A step that waits for model work waits on while none may be asked, and
    # one its product's own budget stopped waits for a person or another
    # input: running it again would end the same way. So does a step that
    # waits for the content review, which its input says has not succeeded.
    def stays_blocked?(record, fingerprint)
      return false unless record&.blocked? && record.input_fingerprint == fingerprint

      [ PRODUCT_BUDGET, WAITING_FOR_REVIEW ].include?(record.blocked_reason) || (@ai_blocker.present? && AI_STOPS.include?(record.blocked_reason))
    end

    def skip(record, step)
      return if record.skipped?

      record.update!(status: "skipped", blocked_reason: nil, error: nil, result: { "details" => step.carried_details }.compact_blank)
    end

    # The record keeps its input and its result: what #waited? reads. Not
    # the record of a step a person asked to run again (forced): it loses
    # its input, as after a decision that makes a step due, so that the
    # step runs once the one it waits for is done, whoever starts that run
    # and without having to remember the wish.
    def wait(record, reason, forced: false)
      record.update!(input_fingerprint: nil) if forced && record.input_fingerprint
      record.update!(status: "blocked", blocked_reason: reason, error: nil) unless record.blocked? && record.blocked_reason == reason
    end

    # Whether the record is one that succeeded for the present input and
    # was then made to wait by #wait, for a step this one requires: the
    # reason names such a step, the input is the one recorded, and the
    # result is a whole outcome. Only a success leaves one: a run that
    # starts a step empties its result first, and so does a skip, so a
    # record that failed, was blocked for a reason of its own or never ran
    # has none.
    def waited?(record, step_class, fingerprint)
      return false unless record.blocked? && fingerprint.present? && record.input_fingerprint == fingerprint
      return false unless step_class.required.any? { |name| record.blocked_reason == "waiting_for_#{name}" }

      OUTCOME.all? { |part| record.result[part].is_a?(Array) } && record.finished_at.present?
    end

    # The record stands again as it stood before the wait. Nothing is
    # executed: the step succeeded for exactly this input.
    def restore(record)
      record.update!(status: "succeeded", blocked_reason: nil)
    end

    # No uncontrolled retries: after the last attempt the step stays failed
    # until its input changes or a person asks for another try.
    def given_up?(record, fingerprint, force)
      record.failed? && record.input_fingerprint == fingerprint && record.attempts >= FeedSettings.import_step_max_attempts && !force.include?(record.name)
    end

    # The record takes the input in the shape the step reads it in now, also
    # where one in another shape held (a forced run, a retry).
    def execute(step, record, fingerprint)
      attempts = record.failed? && record.input_fingerprint == fingerprint ? record.attempts + 1 : 1
      record.update!(
        status: "running", input_fingerprint: step.fingerprint, attempts: attempts, started_at: Time.current, finished_at: nil,
        error: nil, blocked_reason: nil, result: { "details" => step.carried_details }.compact_blank
      )
      outcome = step.call
      @supplier_refused = true if outcome.refused
      record.update!(status: "succeeded", result: outcome.to_h, finished_at: Time.current)
    rescue Blocked => e
      block(record, e.reason, attempts)
    rescue Ai::BudgetExceededError => e
      block(record, e.limit == :product ? PRODUCT_BUDGET : "ai_budget", attempts)
    rescue Ai::NotConfiguredError
      block(record, "ai_not_configured", attempts)
    rescue Ai::UnknownPriceError
      block(record, "ai_price_unknown", attempts)
    rescue Ai::AuthenticationError, Ai::QuotaError
      block(record, "ai_account", attempts)
    rescue Http::BlockedError, Http::RobotsDisallowedError => e
      # The supplier refuses access (AGENTS.md, rule 7): the run ends here,
      # and the step is not tried again by itself.
      @supplier_refused = true
      failed(record, e, FeedSettings.import_step_max_attempts)
    rescue Images::ChangedError => e
      review_again(e.image) ? block(record, PICTURE_CHANGED, attempts) : failed(record, e, attempts)
    rescue StandardError => e
      failed(record, e, attempts)
    end

    # A photo of the product is no longer the file its content review
    # approved, by its bytes and by what the origin says (Images::ReviewedFile):
    # the review's record no longer holds for its input, as after a
    # decision that makes a step due, and the next run reviews the files
    # the supplier has now. Only for an image of this product, whose lock
    # the run holds, and only where a review stands. Whether it was so.
    def review_again(image)
      return false unless image.product_id == @prepared.supplier_product&.id

      due = ImportStep.where(prepared_product_id: @prepared.id, name: Steps::ReviewImages.step_name, status: "succeeded").update_all(input_fingerprint: nil)
      EventLog.info("import.review_due", prepared_product: @prepared.id, image: image.id) if due.positive?
      due.positive?
    end

    # Whether the product is held now, as the database has it: a step may
    # have joined it into a product of the shop.
    def held_now? = PreparedProduct.where(id: @prepared.id).where.not(hold: nil).exists?

    # Waiting is not failing: the attempt does not count.
    def block(record, reason, attempts)
      @ai_stop ||= reason if AI_STOPS.include?(reason)
      record.update!(status: "blocked", blocked_reason: reason, attempts: [ attempts - 1, 0 ].max, finished_at: Time.current)
    end

    def failed(record, error, attempts)
      record.update!(
        status: "failed", attempts: attempts, finished_at: Time.current,
        error: { "class" => error.class.name, "message" => error.message.to_s.truncate(500) }
      )
      EventLog.error("import.step_failed", prepared_product: @prepared.id, step: record.name, attempt: attempts, error: error.class.name, message: error.message.to_s.truncate(200))
    end
  end
end
