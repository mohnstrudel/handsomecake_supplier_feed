module Shopify
  # "Push & activate" (#97; owner, 2026-12-21: "Finish review und Push to
  # shop - das soll alles machen, anlegen, aktivieren"; built as #97 asks;
  # docs/SHOPIFY.md, "Push & activate"): one confirmation of a person, and
  # then up to four runs of Shopify::Push in one job, each a row of
  # shop_pushes as ever:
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
  #   digest the person confirmed, notes no code the push shown did not
  #   note, and plans no step the push shown did not name (the dry run of
  #   an activation: the status and nothing else). Otherwise the chain ends
  #   there: that dry run is the product's latest push, the page shows it,
  #   and the next click confirms it. The dry run of the push is not made
  #   where the push shown is itself a person's dry run that still holds;
  #   nor is that of the activation.
  # * A push carries the activation's dry run where it read back done, or
  #   incomplete for nothing but images the shop is still processing. The
  #   chain waits for nothing itself: the push gave the images its time,
  #   the activation's dry run reads them once more, and where they are not
  #   ready the chain ends and "Activate" is offered from that dry run. A
  #   push that created the product changes the plan in one thing, the
  #   product it now names: the digest the activation's dry run must have
  #   is the plan's right after that push.
  # * Nothing was sent where the dry run of the push found nothing to send
  #   (a draft that lacks nothing): the chain goes on to the activation.
  #
  # Two things the chain does not activate although Shopify::Push would: a
  # new product whose starting stock the creating push did not read back
  # (.stock_lost), until a maintenance run wrote the stock; and a draft
  # with an image the shop gave up on.
  #
  # Before each run the chain looks again: the request is not older than
  # BUDGET allows, no decision was made, no preparation ran or waits since
  # the click; and before each write the job says again whether it may
  # write (the switch, the administrator, the product, the domain). What
  # ends the chain without a run of Shopify::Push is recorded as a blocked
  # write (CODES) whose sentence says what the chain's runs sent before it
  # and what to do, so that the page says so.
  #
  # It never sends a request twice, queues nothing and schedules nothing.
  # A process that dies between two runs leaves the rows of the runs that
  # finished and a request that never finished: a doubt (.doubt), lifted
  # only by a dry run a person asked for with the button that read the
  # shop to the end (.lifted?).
  #
  # What the page says of a chain that ended (.outcome) is read from the
  # steps of its rows: what a row says was sent, never what was meant.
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
    IMAGE_FAILED = "image_failed".freeze
    NOT_READY = "images_not_ready".freeze
    DIFFERS = "differs_after_write".freeze
    # The note of a creating push whose starting stock did not read back
    # as it was sent, with the variant's SKU (Shopify::Push#stock_differences).
    STOCK = /\Avariant\.stock \((.*?)\): /
    # No run of the chain begins later than this after the job took the
    # request: a request counts as broken off after ShopPushRequest::WAIT,
    # and a run takes its time.
    BUDGET = ShopPushRequest::WAIT - 3.minutes
    # What a blocked write says where the chain ended without a run.
    CODES = {
      "chain_outdated" => "what the click confirmed no longer holds",
      "chain_out_of_time" => "the chain took longer than it may",
      "product_busy" => "the product was being worked on when a run of the chain began"
    }.freeze
    # The four steps, as the page names the one under way.
    STEPS = [ "reading the shop", "writing the product", "reading the draft", "activating the draft" ].freeze

    # What a person does next, in the words of the page's buttons. BUTTON:
    # the dry run of a push, as the page names it wherever a sentence does.
    BUTTON = "the button \"Read the shop (dry run)\"".freeze
    READ = "Read the shop (#{BUTTON}): where that dry run finds nothing in the way, \"Push & activate\" is offered again from it.".freeze
    LOOK = "Look at the product in the shop, then read the shop yourself with #{BUTTON}: " \
           "once that dry run read the shop to the end and found nothing in the way, \"Push & activate\" is offered again.".freeze
    IMAGE_NEXT = "Remove or replace the image in the shop, then read the shop (#{BUTTON}).".freeze
    STOCK_NEXT = "Write the stock first (\"Check stock and prices (dry run)\", then \"Write the stock and prices…\"), " \
                 "then read the shop (#{BUTTON}).".freeze

    # Why the button is not offered: each says what is, and what to do.
    NO_PUSH = "The shop has not been read for this product yet. Read the shop (#{BUTTON}).".freeze
    NOT_LATEST = "The product was read or pushed again since the page was shown. Load the page again: the button rests on the latest push.".freeze
    NOT_READY_PRODUCT = "The product is held, not ready or not eligible. Settle its open points, or release it, and then read the shop.".freeze
    BEING_PREPARED = "The product is being prepared. Load the page again once that is done.".freeze
    NOT_OURS = "The shop had this product before the import met it. Complete it under \"Step by step\"; its status is set in the shop, by a person.".freeze
    ACTIVE = "The shop's product was active when it was last read: there is nothing to activate.".freeze
    NOT_A_DRAFT = "The shop's product was not a draft when it was last read: a person archived or unlisted it. " \
                  "To activate it from here, set it back to a draft in the shop, then read the shop (#{BUTTON}).".freeze
    DECIDED = "A decision about the product was made after its latest push. #{READ}".freeze
    CHANGED = "The product changed after its latest push. #{READ}".freeze
    IN_THE_WAY = "The latest push found something in the way, named in the push below. Settle it, then read the shop (#{BUTTON}).".freeze
    OTHER_KIND = "The latest push is a maintenance run, or an activation that did not end with an active product: the button does not start from those. #{READ}".freeze
    STOPPED = "The latest run ended before it sent anything. #{READ}".freeze
    NOT_WRITTEN = "The latest push left no draft the button could go on from. #{READ}".freeze
    CONFIRMED = "This push was confirmed with a click before, and that click was not carried out. One click is one run. #{READ}".freeze
    IMAGE = "The shop could not process an image of the draft. #{IMAGE_NEXT}".freeze
    DOUBT = "A write failed, or its outcome is not known. #{LOOK}".freeze
    PLAN_CHANGED = "The product is no longer what the page showed. Load the page again.".freeze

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
      # it may. request: the request the job is working on.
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
        return CONFIRMED if prepared.shop_push_requests.where(confirms_id: basis.id).where.not(id: request&.id).exists?

        without_stock = stock_lost(prepared)
        return stock_sentence(without_stock) if without_stock.any?
        return IMAGE if codes(basis.notes).include?(IMAGE_FAILED)
        return DECIDED if prepared.decisions.where("created_at >= ?", basis.created_at).exists?
        return Preview::DOMAIN_CHANGED if Preview.domain_changed_since?(basis)

        basis.dry_run? ? dry_run_refusal(basis, plan) : write_refusal(basis, link)
      end

      # When a write of the product last failed or was left without a known
      # outcome (a person's or the scheduled run's); nil without such a
      # write, and nil once it is lifted (.lifted?). except: the request the
      # job is working on, which is under way and no doubt yet.
      def doubt(prepared, except: nil)
        times = [
          prepared.shop_pushes.written.where(status: "failed").maximum(:created_at),
          prepared.shop_push_requests.where(dry_run: false).where.not(started_at: nil).where.not(id: except&.id).where("finished_at IS NULL OR shop_push_id IS NULL").maximum(:started_at),
          ScheduledDraft.where(prepared_product_id: prepared.id).merge(ScheduledDraft.open.or(ScheduledDraft.doubtful)).maximum(:started_at),
          ScheduledActivation.where(prepared_product_id: prepared.id).merge(ScheduledActivation.open.or(ScheduledActivation.doubtful)).maximum(:started_at)
        ].compact
        at = times.max or return nil

        at unless lifted?(prepared, at)
      end

      # A doubt is lifted by one thing: a dry run a person asked for with
      # the button "Read the shop (dry run)" or "Check the draft for
      # activation (dry run)" after it, that read the shop to the end. Not
      # by a dry run nobody clicked for (Shopify::AutoPreview), one of the
      # stock, one of the chain or of the scheduled run, nor by one that
      # read nothing.
      def lifted?(prepared, at)
        asked = prepared.shop_push_requests.where(dry_run: true, automatic: false, maintain: false).where.not(shop_push_id: nil).where("created_at > ?", at)
        asked.includes(:shop_push).any? { |request| read_through?(request.shop_push, prepared) }
      end

      # Whether a dry run read the shop to the end: it built its plan on a
      # complete reading of the shop's products, no request of it failed,
      # and for a product the shop has it read that product.
      def read_through?(push, prepared)
        return false unless push&.dry_run? && push.action.present? && !push.matches.nil? && !push.shop_not_read?
        return false if broke?(push)

        link = prepared.shop_product
        link.nil? || push.status_of(link.shopify_product_id).present?
      end

      # The SKUs of a product the import created whose starting stock the
      # creating push did not read back as it sent it, so that the product
      # would be visible without it. Until a maintenance run of the product
      # read back done: that is the run that writes the stock where the
      # rule wants it. (Shopify::Push activates such a draft; the chain does
      # not.)
      def stock_lost(prepared)
        link = prepared.shop_product or return []
        # (Only a product the import created has a creating push.)
        created = prepared.shop_pushes.written.where(action: "create", shopify_product_id: link.shopify_product_id).order(:id).last or return []
        skus = stock_notes(created)
        # (A maintenance run needs the link, which the creating push wrote: it came after it.)
        return [] if skus.empty? || prepared.shop_pushes.written.where(action: Maintenance::MAINTAIN, status: "done").exists?

        skus
      end

      def stock_notes(push) = push.notes.filter_map { |note| note["detail"].to_s[STOCK, 1] if note["code"] == DIFFERS }

      def stock_sentence(skus)
        "The starting stock of #{skus.to_sentence} was not in the shop when the new product was read back: activated now, it would be visible without that stock. #{STOCK_NEXT}"
      end

      # Which of the page's dry runs a refusal sends a person to: :stock
      # ("Check stock and prices (dry run)") where the stock comes first,
      # :read where it names the button "Read the shop (dry run)", or nil
      # where it names neither.
      def next_step(refusal)
        return nil if refusal.nil?
        return :stock if refusal.end_with?(STOCK_NEXT)

        :read if refusal.include?(BUTTON)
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

      # What a push's steps say the shop accepted of the product, as the
      # beginning of a sentence; nil where it accepted nothing of it.
      def wrote(push)
        names = push ? sent(push) - [ "create_entry" ] : []
        return nil if names.empty?
        return "The product was created as a draft" if names.include?("create_product")

        "The draft was completed (#{names.map { |name| name.tr('_', ' ') }.join(', ')})"
      end

      # The steps a row says the shop accepted, by their names. (A dry
      # run's steps are planned or skipped, never ok.)
      def sent(push) = push.steps_after_readings.select { |step| step["status"] == "ok" }.map { |step| step["name"] }

      # Whether a request of the run failed, or was refused by the shop.
      def broke?(push) = push.steps.any? { |step| Push::FAILED.include?(step["status"]) }

      # The steps a dry run plans that the push shown did not name. The dry
      # run of an activation plans the status and nothing else, whatever
      # was shown.
      def unseen(made, shown)
        planned = made.steps_after_readings.select { |step| step["status"] == "planned" }.map { |step| step["name"] }.uniq
        made.activation? ? planned - [ Push::ACTIVATE ] : planned - shown.steps_after_readings.map { |step| step["name"] }
      end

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
      # page: last is the last row of shop_pushes it made or recorded. Every
      # sentence says what the rows' steps say was sent, and what to do.
      def outcome(request, last)
        return last.blockers.first&.dig("detail").to_s if last.action.nil? && !last.dry_run?

        pushed = pushed_before(request, last)
        before = pushed ? "#{wrote(pushed)}. " : ""
        if last.dry_run?
          # A dry run that broke before it had a plan names no kind: after
          # the chain's push it was the activation's.
          last.activation? || (last.action.nil? && pushed) ? "#{before}#{activation_unread(request, last)}" : push_unread(request, last)
        elsif last.activation?
          "#{before}#{activation_written(last)}"
        else
          push_written(last)
        end
      end

      private

      def by_person?(push, request) = push.started_by == request.requested_by

      # The push of this request that sent something before its last row.
      def pushed_before(request, last)
        request.prepared_product.shop_pushes.written.where(action: PUSHES, started_by: request.requested_by)
               .where("id > ? AND id < ?", request.confirms_id, last.id).order(:id).detect { |row| wrote(row) }
      end

      # Why a dry run that found nothing in the way did not carry its write.
      def why(request, last)
        news = codes(last.notes) - codes(request.confirms.notes)
        steps = unseen(last, request.confirms)
        return "noted something the page had not shown (#{news.join(', ')})" if news.any?
        return "planned a step the page had not shown (#{steps.map { |name| name.tr('_', ' ') }.join(', ')})" if steps.any?

        "gave another plan than the page showed"
      end

      # The chain's dry run of the push was its last row: nothing was written.
      def push_unread(request, last)
        return "Nothing was written: the shop could not be read (a request failed). #{READ}" if broke?(last)
        if last.blocked?
          return "Nothing was written: reading the shop again found something in the way (#{codes(last.blockers).join(', ')}), named in the push below. " \
                 "Settle it, then read the shop (#{BUTTON})."
        end

        "Nothing was written: reading the shop again #{why(request, last)}. The button now rests on this dry run: click it if that is right."
      end

      # The chain's dry run of the activation was its last row: no status was sent.
      def activation_unread(request, last)
        blockers = codes(last.blockers)
        if broke?(last)
          "The draft was not activated: the shop could not be read for it (a request failed). #{READ}"
        elsif blockers == [ NOT_READY ] && codes(last.notes).include?(IMAGE_FAILED)
          "The draft was not activated: the shop could not process one of its images. #{IMAGE_NEXT}"
        elsif blockers == [ NOT_READY ]
          "The draft was not activated: the shop is still processing its images. Click \"Activate\" in a minute."
        elsif blockers.include?("draft_differs")
          "The draft was not activated: it is not what the plan says, and the push below names what differs. " \
            "Settle that in the shop or in the prepared product, then read the shop (#{BUTTON})."
        elsif blockers.include?("draft_incomplete")
          "The draft was not activated: it still lacks something the plan names, see the push below. #{READ}"
        elsif last.blocked?
          "The draft was not activated: reading it again found something in the way (#{blockers.join(', ')}), named in the push below. " \
            "Settle it, then read the shop (#{BUTTON})."
        elsif codes(last.notes).include?("already_active")
          "The shop's product is active already: nothing was sent, and there is nothing to do."
        else
          "The draft was not activated: reading it again #{why(request, last)}. \"Activate\" now rests on this dry run: click it if that is right."
        end
      end

      # The activation was the chain's last row.
      def activation_written(last)
        status = sent(last).include?(Push::ACTIVATE)
        if last.blocked?
          "The draft was not activated: the run was stopped before it sent the status. #{last.blockers.first&.dig('detail')} #{READ}"
        elsif last.failed?
          "The request that activates the draft failed, or its outcome is not known. #{LOOK}"
        elsif last.done?
          status ? "Active in the shop." : "The shop's product was active already: nothing was sent, and there is nothing to do."
        elsif status
          "The status was sent, and the shop's product did not read back as active. #{LOOK}"
        else
          "The draft was not activated: its status was not sent. #{READ}"
        end
      end

      # The push was the chain's last row: nothing was activated.
      def push_written(last)
        done = wrote(last)
        if last.blocked?
          return "#{done ? "#{done}, not activated" : 'Nothing was written'}: the push was stopped#{' before it sent anything' unless done}. #{last.blockers.first&.dig('detail')} #{READ}"
        end
        return failed_push(last, done) if last.failed?

        notes = codes(last.notes)
        stock = stock_notes(last)
        done = done ? "#{done}, not activated" : "Nothing was written, and the draft is not activated"
        if stock.any?
          "#{done}: the starting stock of #{stock.to_sentence} was not in the shop when the product was read back. #{STOCK_NEXT}"
        elsif notes.include?(IMAGE_FAILED)
          "#{done}: the shop could not process one of its images. #{IMAGE_NEXT}"
        elsif notes.include?(DIFFERS)
          "#{done}: the shop has other values than the plan, and the push below names them. " \
            "Settle that in the shop or in the prepared product, then read the shop (#{BUTTON})."
        elsif notes.include?("still_missing")
          "#{done}: something the plan names is still missing, and the push below names it. " \
            "Where the push says a thing has to be done by hand, do that; then click \"Complete & activate\"."
        else
          "#{done}. #{READ}"
        end
      end

      def failed_push(last, done)
        return "#{done}, and a later step of the push failed or has no known outcome. #{LOOK}" if done
        return "The request that creates the product failed, or its outcome is not known: the product may be in the shop or not. #{LOOK}" if last.action == "create"

        "A step that completes the draft failed, or its outcome is not known. #{LOOK}"
      end

      # A dry run of a push that found nothing in the way, a person's or the
      # scheduled run's; or of an activation that would activate, or that
      # only the shop's work on the images held back. (One that found the
      # product active recorded that status: ACTIVE, above. One with an
      # image the shop gave up on: IMAGE, above.)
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
    # may_write: asked before each write; [code, reason] where it may not.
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
      # The push of this chain that sent something, once there is one.
      @pushed = nil
    end

    # Returns the last row of shop_pushes the chain made or recorded.
    def call
      late = @request.started_at && @request.created_at < @request.started_at - ShopPushRequest::WAIT
      return stop("chain_outdated", "The click was not taken up within #{ShopPushRequest::WAIT.in_minutes.to_i} minutes, and it is not carried out later.") if late

      plan = ProductPlan.call(@prepared.reload, now: @now.call)
      refusal = self.class.refusal(@basis, @prepared, plan: plan, now: @now.call, request: @request) || (PLAN_CHANGED unless plan.digest == @digest)
      # The refusal says itself what to do next.
      return record("chain_outdated", "Nothing was sent. #{refusal}") if refusal

      @basis.activation? ? activate : push_then_activate
    rescue Imports::Busy => e
      # A run of the chain did not get the product's lock: that run sent
      # nothing, whatever the runs before it did.
      EventLog.info("shopify.chain_busy", prepared_product: @prepared.id, error: e.class.name)
      stop("product_busy", "Another run was working on the product when the next step of \"Push & activate\" began, so that step was not made.")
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

    # Nothing in the way, the digest the person confirmed, no note the push
    # shown did not note, and no planned step it did not name. (A dry run
    # of an activation that has nothing to send, since a person activated
    # the product meanwhile, says so in a note, already_active, and no
    # write rests on a dry run that sends nothing: Shopify::Preview.)
    def carries?(made)
      return false unless made.planned? && made.plan_digest == @digest
      return false if (self.class.codes(made.notes) - self.class.codes(@basis.notes)).any?

      self.class.unseen(made, @basis).empty?
    end

    # A write of the chain, resting on its dry run: the push, or the
    # activation. nil where the chain ended before it, or the job says it
    # may not write (recorded).
    def write(preview, activate: false)
      return nil if ended?

      refusal = @may_write.call
      return stop(*refusal) && nil if refusal

      row = @last = Push.new(by: @by, client: @client, seal: @seal, write: @write, activate: activate, now: @now, sleeper: @sleeper).call(@prepared, confirms: preview)
      @pushed = row if !activate && self.class.wrote(row)
      row
    end

    # Whether the activation's dry run follows the push: read back done, or
    # incomplete for nothing but images the shop is still processing. The
    # push has given them its time (Shopify::Push::IMAGE_WAITS) and the
    # chain adds none: the activation's dry run reads them once more, and
    # where they are not ready, "Activate" is offered from it. A push that
    # created the product leaves a plan that names it: its digest is what
    # the activation is planned by.
    def carries_activation?(pushed)
      left = self.class.codes(pushed.notes) & LEFT_OPEN
      return false unless pushed.done? || (pushed.incomplete? && left == [ PROCESSING ])

      @digest = ProductPlan.call(@prepared.reload, now: @now.call).digest if pushed.action == "create"
      true
    end

    # What ends the chain before a run: its time, or a change since the
    # click. Recorded as a blocked write.
    def ended?
      now = @now.call
      if @request.started_at && now - @request.started_at > BUDGET
        stop("chain_out_of_time", "\"Push & activate\" took longer than #{BUDGET.in_minutes.to_i} minutes and ended before its next step.")
      elsif (changed = changed_since_click(now))
        stop("chain_outdated", "#{changed} \"Push & activate\" ended before its next step.")
      end
    end

    # A decision about the product, or a preparation of it, since the click.
    def changed_since_click(now)
      clicked = @request.created_at
      return "A decision about the product was made after the click." if @prepared.decisions.where("created_at >= ?", clicked).exists?
      return "The product is being prepared." if @prepared.reload.run_pending?(now)

      "The product was prepared again after the click." if @prepared.steps.where("finished_at >= ?", clicked).exists?
    end

    # The chain ends without its next run: why, what its runs sent so far
    # (from the row of its push), and what to do.
    def stop(code, reason)
      done = self.class.wrote(@pushed)
      record(code, "#{reason} #{done ? "#{done} and is not activated" : 'Nothing was sent'}. #{READ}")
    end

    def record(code, detail)
      @last = ShopPush.refused!(@prepared, by: @by, dry_run: false, code: code, detail: detail, now: @now.call)
    end
  end
end
