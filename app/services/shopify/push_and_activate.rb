module Shopify
  # "Push & activate" (#97; owner, 2026-12-21: "Finish review und Push to
  # shop - das soll alles machen, anlegen, aktivieren"; 2026-12-23: one
  # button for dry run, push and activation; docs/SHOPIFY.md, "Push &
  # activate"): one confirmation of a person, and then up to four runs of
  # Shopify::Push in one job, each a row of shop_pushes as ever:
  #
  # 1. the dry run of the push,
  # 2. the push, resting on it (confirms:),
  # 3. the dry run of the activation,
  # 4. the activation, resting on that (confirms:).
  #
  # What the person confirmed is the product, the shop's domain, and the
  # product's latest push as the page showed it (the basis) with the digest
  # of the plan (ShopPushRequest#confirms, #plan_digest). Shopify::Push,
  # Shopify::Preview and the conditions of an activation are what they
  # were: every write rests on a dry run made for that person minutes
  # before, checked by Shopify::Preview under the product's lock, and an
  # activation is a run of its own, after the push was read back.
  #
  # A run of the chain is made only where the one before carries it:
  #
  # * A dry run carries a write where it found nothing in the way, has the
  #   digest the person confirmed, and notes no code the push shown did not
  #   note. Otherwise the chain ends there: that dry run is the product's
  #   latest push, the page shows it, and the next click confirms it.
  #   The dry run of the push is not made where the push shown is itself a
  #   person's dry run that still holds; nor is that of the activation.
  # * A push carries the activation's dry run where it read back done, or
  #   incomplete for nothing but images the shop is still processing: then
  #   the chain looks once more after IMAGES_WAIT, in the same job. A push
  #   that created the product changes the plan in one thing, the product
  #   it now names: the digest the activation's dry run must have is the
  #   plan's right after that push.
  # * Nothing was sent where the dry run of the push found nothing to send
  #   (a draft that lacks nothing): the chain goes on to the activation.
  #
  # Before each run the chain looks again: the request is not older than
  # BUDGET allows, no decision was made, no preparation ran or waits since
  # the click; and before each write the job says again whether it may
  # write (the switch, the administrator, the product, the domain). What
  # ends the chain without a run of Shopify::Push is recorded as a blocked
  # write (CODES), so that the page says why.
  #
  # It never sends a request twice, queues nothing and schedules nothing.
  # A process that dies between two runs leaves the rows of the runs that
  # finished and a request that never finished; the chain is then offered
  # again only after a dry run a person asked for (.doubt).
  #
  # The clients that may write are built by ShopPushJob, once per request,
  # and handed in; the dry runs use clients built to read.
  class PushAndActivate
    # What the chain is offered on: the push shown, the plan's digest and
    # the words of the button; or why it is not offered (refusal).
    Offer = Data.define(:basis, :digest, :kind, :refusal) do
      def offered? = refusal.nil?
      def label(domain) = "#{LABELS.fetch(kind)} in #{domain}"
    end

    LABELS = { push: "Push & activate", complete: "Complete & activate", activate: "Activate" }.freeze
    # What the button does, in a sentence the page shows beside it.
    SENTENCES = {
      push: "Creates the product as a draft with its starting stock, adds what it lacks, and then makes it visible to customers",
      complete: "Adds what the draft lacks and then makes it visible to customers",
      activate: "Makes the draft visible to customers"
    }.freeze
    # The runs that create or complete: neither an activation nor a maintenance run.
    PUSHES = %w[create complete].freeze
    # The notes of a write that leave it incomplete (Shopify::Push#verified).
    LEFT_OPEN = %w[still_missing differs_after_write image_failed images_processing].freeze
    PROCESSING = "images_processing".freeze
    NOT_READY = "images_not_ready".freeze
    # Seconds before the chain looks once more at images the shop was still
    # processing when the push read the product back.
    IMAGES_WAIT = 60
    # No run of the chain begins later than this after the job took the
    # request: a request counts as broken off after ShopPushRequest::WAIT,
    # and a run takes its time.
    BUDGET = ShopPushRequest::WAIT - 3.minutes
    # What a blocked write says where the chain ended without a run.
    CODES = {
      "chain_outdated" => "what the click confirmed no longer holds",
      "chain_out_of_time" => "the chain took longer than it may"
    }.freeze

    NO_PUSH = "The shop has not been read for the product as it is now: read the shop first.".freeze
    NOT_LATEST = "The product was read or pushed again since the page was shown: look at it again.".freeze
    NOT_READY_PRODUCT = "The product is held, not ready or not eligible.".freeze
    BEING_PREPARED = "The product is being prepared: the shop is read again once that is done.".freeze
    NOT_OURS = "The shop had this product before the import met it: it is completed step by step, and its status is a person's.".freeze
    ACTIVE = "The shop's product was active when it was last read: there is nothing to activate.".freeze
    NOT_A_DRAFT = "The shop's product was not a draft when it was last read: a person made it so, and it stays.".freeze
    DECIDED = "A decision about the product was made after its latest push: read the shop again.".freeze
    CHANGED = "The product changed after its latest push: read the shop again.".freeze
    IN_THE_WAY = "The latest push found something in the way: settle it, and the shop is read again.".freeze
    OTHER_KIND = "The latest push is neither a push nor an activation: read the shop for a push.".freeze
    STOPPED = "The latest write ended before it sent anything: read the shop again.".freeze
    # The four steps, as the page names the one under way.
    STEPS = [ "reading the shop", "writing the product", "reading the draft", "activating the draft" ].freeze
    NOT_WRITTEN = "The latest push wrote nothing it could go on from: read the shop again.".freeze
    DOUBT = "A write failed, or its outcome is not known: look at the product in the shop, then read the shop yourself (a dry run). " \
            "\"Push & activate\" is offered again from that dry run.".freeze
    PLAN_CHANGED = "The product is no longer what the page showed: look at it again.".freeze

    class << self
      # Whether "Push & activate" is offered for the product now, on its
      # latest push, from the database alone: the page, the POST and the
      # job ask this, each anew.
      def offer(prepared, now: Time.current)
        basis = prepared.shop_pushes.order(:id).last
        plan = ProductPlan.call(prepared, now: now)
        kind = kind_of(basis, prepared) if basis
        Offer.new(basis: basis, digest: plan.digest, kind: kind, refusal: refusal(basis, prepared, plan: plan, now: now))
      end

      # Why the chain may not start from the push, as a sentence; nil when
      # it may.
      def refusal(basis, prepared, plan:, now: Time.current, request: nil)
        return NO_PUSH if basis.nil? || basis.prepared_product_id != prepared.id
        return NOT_LATEST if prepared.shop_pushes.where("id > ?", basis.id).exists?
        return NOT_READY_PRODUCT unless ProductPlan.plannable?(prepared)
        return BEING_PREPARED if prepared.run_pending?(now)

        link = prepared.shop_product
        return NOT_OURS if link && !link.created?
        status = ShopPush.latest_state(prepared)&.status_of(link.shopify_product_id) if link
        return ACTIVE if status == ProductState::ACTIVE
        return NOT_A_DRAFT if status && status != ProductState::DRAFT
        return DOUBT if doubt(prepared, except: request)
        return DECIDED if prepared.decisions.where("created_at >= ?", basis.created_at).exists?
        return Preview::DOMAIN_CHANGED if Preview.domain_changed_since?(basis)

        basis.dry_run? ? dry_run_refusal(basis, plan) : write_refusal(basis, link)
      end

      # When a write of the product last failed or was left without a known
      # outcome (a person's or the scheduled run's), unless a person asked
      # for a dry run since that finished; nil without such a write. The
      # chain's own dry runs are no request and lift nothing. except: the
      # request the job is working on, which is under way and no doubt yet.
      def doubt(prepared, except: nil)
        times = [
          prepared.shop_pushes.written.where(status: "failed").maximum(:created_at),
          prepared.shop_push_requests.where(dry_run: false).where.not(started_at: nil).where.not(id: except&.id).where("finished_at IS NULL OR shop_push_id IS NULL").maximum(:started_at),
          ScheduledDraft.where(prepared_product_id: prepared.id).merge(ScheduledDraft.open.or(ScheduledDraft.doubtful)).maximum(:started_at),
          ScheduledActivation.where(prepared_product_id: prepared.id).merge(ScheduledActivation.open.or(ScheduledActivation.doubtful)).maximum(:started_at)
        ].compact
        at = times.max or return nil

        at unless prepared.shop_push_requests.where(dry_run: true).where.not(shop_push_id: nil).where("created_at > ?", at).exists?
      end

      # What the button would do, by the push it rests on: create and
      # activate, complete and activate, or activate alone.
      def kind_of(basis, prepared)
        return :push if prepared.shop_product.nil?
        return :activate if basis.activation?
        return :complete if basis.dry_run? ? Preview.sends?(basis) : (codes(basis.notes) & LEFT_OPEN - [ PROCESSING ]).any?

        :activate
      end

      def codes(problems) = problems.map { |problem| problem["code"].to_s }.uniq

      # Which of the four steps a request under way is at, for the page: by
      # the last run it finished (made: the product's latest push after the
      # one it confirmed), else by what it confirmed. A run is recorded when
      # it ends, so the step under way is the one after it.
      def step(request, made)
        last = made || request.confirms
        # A dry run the next write may rest on: one of the chain, or the person's.
        rests = last.dry_run? && (made.present? || by_person?(last, request))
        return rests ? 4 : 3 if last.activation?
        return 3 if made && !made.dry_run?
        return 1 unless rests

        Preview.sends?(last) ? 2 : 3
      end

      # What a finished "Push & activate" came to, as a sentence for the
      # page: last is the last row of shop_pushes it made or recorded.
      def outcome(request, last)
        news = codes(last.notes) - codes(request.confirms.notes)
        if last.dry_run?
          dry_run_outcome(last, news)
        elsif last.action.nil?
          "\"Push & activate\" ended before its next step. #{last.blockers.first&.dig('detail')}"
        elsif last.failed?
          DOUBT
        elsif last.activation?
          last.done? ? "Active in the shop." : "The status was sent, and the shop's product did not read back as active: look at it in the shop."
        else
          "#{last.action == 'create' ? 'Created as a draft' : 'The draft was completed'}, not activated: something is still missing."
        end
      end

      private

      def by_person?(push, request) = push.started_by == request.requested_by

      def dry_run_outcome(last, news)
        noted = "noted something the page had not shown (#{news.join(', ')})" if news.any?
        if last.activation?
          return "Created as a draft. The shop is still processing its images: the draft is activated once they are done." if codes(last.blockers) == [ NOT_READY ]
          return "The draft was not activated: it is not what the plan says, and what differs is a person's to settle." if last.blocked?

          "The draft was not activated: reading it again #{noted || 'gave another plan than the page showed'}."
        elsif last.blocked?
          "Nothing was written: reading the shop again found something in the way."
        else
          "Nothing was written: reading the shop again #{noted || 'gave another plan than the page showed'}. The button now rests on this dry run."
        end
      end

      # A dry run of a push that found nothing in the way, a person's or the
      # scheduled run's; or of an activation that would activate, or that
      # only the shop's work on the images held back. (One that found the
      # product active recorded that status: ACTIVE, above.)
      def dry_run_refusal(basis, plan)
        return CHANGED if Preview.changed?(basis, plan)
        return OTHER_KIND if basis.maintenance?
        return nil if basis.planned?
        return nil if basis.activation? && codes(basis.blockers) == [ NOT_READY ]

        IN_THE_WAY
      end

      # A push that left a draft the import created: complete, or with
      # something missing. A write that was blocked sent nothing, and one
      # that failed is a doubt.
      def write_refusal(basis, link)
        return STOPPED if basis.action.nil?
        return OTHER_KIND unless PUSHES.include?(basis.action)
        return IN_THE_WAY if basis.blocked?

        link && (basis.done? || basis.incomplete?) ? nil : NOT_WRITTEN
      end
    end

    # request: the combined request the job claimed. client, seal: the
    # clients ShopPushJob built for it; write: whether they may write.
    # may_write: asked before each write; [code, detail] where it may not.
    # reader, seal_reader: the clients of the dry runs, built to read.
    def initialize(request, client:, seal:, write:, may_write:, reader: Client.new, seal_reader: Seal::Client.new,
                   now: -> { Time.current }, sleeper: Http::Client.default_sleeper)
      @request = request
      @prepared = request.prepared_product
      @basis = request.confirms
      @by = request.requested_by
      @digest = request.plan_digest
      @client = client
      @seal = seal
      @write = write
      @may_write = may_write
      @reader = reader
      @seal_reader = seal_reader
      @now = now
      @sleeper = sleeper
    end

    # Returns the last row of shop_pushes the chain made or recorded.
    def call
      late = @request.started_at && @request.created_at < @request.started_at - ShopPushRequest::WAIT
      return stop("chain_outdated", "The click was not taken up within #{ShopPushRequest::WAIT.in_minutes.to_i} minutes. Nothing was sent.") if late

      plan = ProductPlan.call(@prepared.reload, now: @now.call)
      refusal = self.class.refusal(@basis, @prepared, plan: plan, now: @now.call, request: @request) || (PLAN_CHANGED unless plan.digest == @digest)
      return stop("chain_outdated", "#{refusal} Nothing was sent.") if refusal

      @basis.activation? ? activate : push_then_activate
    end

    private

    def push_then_activate
      preview = (holds?(@basis) ? @basis : dry_run) or return @last
      if Preview.sends?(preview)
        pushed = write(preview) or return @last
        return pushed unless carries_activation?(pushed)
      end
      activate
    end

    # Runs 3 and 4. The activation's dry run is the basis itself where that
    # is a person's dry run of the activation that still holds.
    def activate
      preview = (@basis.activation? && holds?(@basis) ? @basis : dry_run(activate: true)) or return @last

      write(preview, activate: true) || @last
    end

    # A person's dry run a write may rest on as it is (Shopify::Preview):
    # the chain makes none of its own then.
    def holds?(push) = push.dry_run? && Preview.refusal_with_plan(push, @prepared.reload, now: @now.call).nil?

    # A dry run of the chain, for the person, with clients built to read.
    # Returns it where it carries the write that follows, else nil: it is
    # the product's latest push then, and the page shows it.
    def dry_run(activate: false)
      return nil if ended?

      made = @last = Push.new(by: @by, client: @reader, seal: @seal_reader, activate: activate, now: @now, sleeper: @sleeper).call(@prepared)
      made if carries?(made)
    end

    # Nothing in the way, the digest the person confirmed, and no note the
    # push shown did not note. (A dry run of an activation that has nothing
    # to send, since a person activated the product meanwhile, says so in a
    # note, already_active, and no write rests on a dry run that sends
    # nothing: Shopify::Preview.)
    def carries?(made)
      return false unless made.planned? && made.plan_digest == @digest

      (self.class.codes(made.notes) - self.class.codes(@basis.notes)).empty?
    end

    # A write of the chain, resting on its dry run: the push, or the
    # activation. nil where the job says it may not write (recorded).
    def write(preview, activate: false)
      return nil if ended?

      refusal = @may_write.call
      return stop(*refusal) && nil if refusal

      @last = Push.new(by: @by, client: @client, seal: @seal, write: @write, activate: activate, now: @now, sleeper: @sleeper).call(@prepared, confirms: preview)
    end

    # Whether the activation's dry run follows the push: read back done, or
    # incomplete for nothing but images the shop is still processing, which
    # are given IMAGES_WAIT once. A push that created the product leaves a
    # plan that names it: its digest is what the activation is planned by.
    def carries_activation?(pushed)
      left = self.class.codes(pushed.notes) & LEFT_OPEN
      return false unless pushed.done? || (pushed.incomplete? && left == [ PROCESSING ])

      @sleeper.call(IMAGES_WAIT) if pushed.incomplete?
      @digest = ProductPlan.call(@prepared.reload, now: @now.call).digest if pushed.action == "create"
      true
    end

    # What ends the chain before a run: its time, or a change since the
    # click. Recorded as a blocked write.
    def ended?
      now = @now.call
      if @request.started_at && now - @request.started_at > BUDGET
        stop("chain_out_of_time", "\"Push & activate\" took longer than #{BUDGET.in_minutes.to_i} minutes and ended before its next step, which sent nothing: the page offers what is left.")
      elsif (changed = changed_since_click(now))
        stop("chain_outdated", "#{changed} \"Push & activate\" ended before its next step, which sent nothing: look at the product again.")
      end
    end

    # A decision about the product, or a preparation of it, since the click.
    def changed_since_click(now)
      clicked = @request.created_at
      return "A decision about the product was made after the click." if @prepared.decisions.where("created_at >= ?", clicked).exists?
      return "The product is being prepared." if @prepared.reload.run_pending?(now)

      "The product was prepared again after the click." if @prepared.steps.where("finished_at >= ?", clicked).exists?
    end

    def stop(code, detail)
      @last = ShopPush.refused!(@prepared, by: @by, dry_run: false, code: code, detail: detail, now: @now.call)
    end
  end
end
