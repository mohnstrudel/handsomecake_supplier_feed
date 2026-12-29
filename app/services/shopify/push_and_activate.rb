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
  #   note, names nothing no push adds, and plans no step the push shown
  #   did not show as planned (.unseen). Only a dry run of a push shows
  #   steps: resting on a write, or on the dry run of an activation, the
  #   chain's dry run of the push must plan nothing ("Activate" adds
  #   nothing to a draft). The dry run of an activation plans the status
  #   and nothing else. Otherwise the chain ends there: that dry run is
  #   the product's latest push, the page shows it, and the next click
  #   confirms it. The dry run of the push is not made where the push
  #   shown is itself a person's dry run that still holds; nor is that of
  #   the activation.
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
  # The button is offered only where the chain, asked now with what is
  # stored, would not refuse (.offer): not where the push shown names
  # something no push adds (.by_hand: the instalment plan where Seal cannot
  # be asked), nor where the draft was last found to differ from its plan
  # (.differs), since its activation would be refused whatever is clicked.
  # Two things the chain does not activate although Shopify::Push would: a
  # new product whose starting stock the creating push did not read back,
  # until the shop states of every variant a number the stock rule is
  # content with (.stock_refusal); and a draft with an image the shop gave
  # up on. A refusal names the one thing to do next, in the words of a
  # button the page has.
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
  # finished and a request that never finished: a doubt (.doubt), as a
  # write is one of whose requests went out and has no known answer
  # (.unknown), lifted only by a dry run a person asked for with the
  # button that read the shop to the end (.lifted?). A write that failed
  # before it sent anything, or whose request the shop refused, is no
  # doubt: its steps say that nothing came of it.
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

    # What a person does next, in the words of the page's buttons: every
    # sentence ends in one. BUTTON: the dry run of a push, as the page names
    # it wherever a sentence does; STOCK_BUTTON: that of the stock;
    # CHECK_BUTTON: that of the activation.
    BUTTON = "the button \"Read the shop (dry run)\"".freeze
    STOCK_BUTTON = "the button \"Check stock and prices (dry run)\"".freeze
    CHECK_BUTTON = "the button \"Check the draft for activation (dry run)\"".freeze
    READ = "Read the shop (#{BUTTON}): where that dry run finds nothing in the way, \"Push & activate\" is offered again from it.".freeze
    RELEASE = "Once pushes from the admin interface are released again, read the shop (#{BUTTON}).".freeze
    LOOK = "Look at the product in the shop, then read the shop yourself with #{BUTTON}: " \
           "once that dry run read the shop to the end and found nothing in the way, \"Push & activate\" is offered again.".freeze
    IMAGE_NEXT = "Remove or replace the image in the shop, then read the shop (#{BUTTON}).".freeze
    CHECK = "check the draft again (#{CHECK_BUTTON}): where that dry run finds nothing in the way, \"Activate\" is offered from it.".freeze
    STOCK_READ = "Read the shop's stock (#{STOCK_BUTTON}): it reads each variant's number at the shop's location and says what the app would write.".freeze
    STOCK_WRITE = "The stock dry run below would write it: confirm it with \"Write the stock and prices…\" under \"Step by step\".".freeze
    ENTRY_NEXT = "Once the entry is in the shop, read the shop's entries (the button \"Read the shop's entries again\" above the variants), " \
                 "then read the shop (#{BUTTON}).".freeze

    # Why the button is not offered: each says what is, and what to do.
    NO_PUSH = "The shop has not been read for this product yet. Read the shop (#{BUTTON}).".freeze
    NOT_LATEST = "The product was read or pushed again since the page was shown. Load the page again: the button rests on the latest push.".freeze
    NOT_READY_PRODUCT = "The product is held, not ready or not eligible. Settle its open points, or release it, and then read the shop.".freeze
    BEING_PREPARED = "The product is being prepared. Load the page again once that is done.".freeze
    GONE = "The shop no longer had this product when it was last read, and the app does not create it a second time. " \
           "If it is in the shop again, read the shop (#{BUTTON}).".freeze
    NOT_OURS = "The shop had this product before the import met it. Complete it under \"Step by step\"; its status is set in the shop, by a person.".freeze
    ACTIVE = "The shop's product was active when it was last read: there is nothing to activate.".freeze
    NOT_A_DRAFT = "The shop's product was not a draft when it was last read: a person archived or unlisted it. " \
                  "To activate it from here, set it back to a draft in the shop, then read the shop (#{BUTTON}).".freeze
    DECIDED = "A decision about the product was made after its latest push. #{READ}".freeze
    CHANGED = "The product changed after its latest push. #{READ}".freeze
    IN_THE_WAY = "The latest push found something in the way, named in the push below. Settle it, then read the shop (#{BUTTON}).".freeze
    UNREADABLE = "The shop could not be read by the latest dry run (a request failed, named in the push below). #{READ}".freeze
    LINES_MISSING = "The shop's description lacks the lines of the letters you released, and a push cannot add them now: the push below says why. " \
                    "Do that, or take the release back under \"What the letters stand for\", then read the shop (#{BUTTON}).".freeze
    INCOMPLETE = "The draft lacks something the plan names, and the push below names it. " \
                 "Read the shop (#{BUTTON}): that dry run says whether a push adds it, or what is done by hand.".freeze
    OTHER_KIND = "The latest push is a maintenance run, or an activation that did not end with an active product: the button does not start from those. #{READ}".freeze
    STOPPED = "The latest run ended before it sent anything. #{READ}".freeze
    NOT_WRITTEN = "The latest push left no draft the button could go on from. #{READ}".freeze
    CONFIRMED = "This push was confirmed with a click before, and that click was not carried out. One click is one run. #{READ}".freeze
    IMAGE = "The shop could not process an image of the draft. #{IMAGE_NEXT}".freeze
    DOUBT = "A write failed, or its outcome is not known. #{LOOK}".freeze
    PLAN_CHANGED = "The product is no longer what the page showed. Load the page again.".freeze
    UNVERIFIED = "The new product could not be read back after it was created, so its starting stock is not known to be in the shop".freeze

    # The notes of a push that name what no push adds (Shopify::Completion):
    # an activation is refused for them (draft_incomplete).
    BY_HAND = %w[variant_not_in_shop assumption_not_added].freeze
    # What an activation's blockers say once it compared the draft with the plan.
    COMPARED = %w[draft_incomplete draft_differs images_not_ready].freeze
    # The steps of a run that are no request of their own: what broke it.
    BROKE = %w[shop push].freeze
    ENTRY = "create_entry".freeze
    # Where a person does by hand what a step of the push said it left out
    # (Shopify::Push#assign_selling_plan): by the step's own words.
    HOW = {
      /\ASeal is not configured/ => "That is done in the shop's Seal Subscriptions app: add the product to the subscription rule of that name.",
      /\ASeal has no rule, or more than one/ => "That is done in the shop's Seal Subscriptions app: see that exactly one subscription rule has that name, and add the product to it."
    }.freeze
    # Seal's rule lists the product, and the shop does not show its plan:
    # the push has nothing to send for it (Shopify::Push#assign_selling_plan).
    NOTHING_TO_SEND = "seal: nothing to do".freeze
    LISTED = "Seal's rule lists the product already, and the shop does not show the instalment plan on it: the app does not add it a second time. " \
             "Where the shop still lacks it in a few minutes, that is done in the shop's Seal Subscriptions app: take the product out of the rule and add it again.".freeze
    # Which step of a completing push sends what its read-back names as
    # missing, by the first part of the field (Shopify::Push#apply).
    SENT_BY = {
      "product" => %w[product_fields images], "media" => %w[images], "variant" => %w[variants], "metafield" => %w[metafields],
      "translation" => %w[translations], "publication" => %w[sales_channels], "selling_plan" => %w[selling_plan],
      ReleasedLines::FIELD => [ ReleasedLines::STEP, ReleasedLines::TRANSLATIONS_STEP ]
    }.freeze

    class << self
      # Whether "Push & activate" is offered for the product now, on its
      # latest push, from the database alone: the page, the POST and the
      # job ask this, each anew. It is offered only where the chain, asked
      # now with what is stored, would not refuse; and a refusal names the
      # one thing to do next.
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
        state = ShopPush.latest_state(prepared) if link
        return GONE if state&.missing?(link.shopify_product_id)
        return NOT_OURS if link && !link.created?
        status = state&.status_of(link.shopify_product_id)
        return ACTIVE if status == ProductState::ACTIVE
        return NOT_A_DRAFT if status && status != ProductState::DRAFT
        return DOUBT if doubt(prepared, except: request)
        return CONFIRMED if prepared.shop_push_requests.where(confirms_id: basis.id).where.not(id: request&.id).exists?

        of_the_draft(basis, prepared, plan, now) || since(basis, prepared) || (basis.dry_run? ? dry_run_refusal(basis, plan, prepared) : write_refusal(basis, link))
      end

      # When a write of the product was last left without a known outcome (a
      # person's or the scheduled run's); nil without such a write, and nil
      # once it is lifted (.lifted?). except: the request the job is working
      # on, which is under way and no doubt yet.
      def doubt(prepared, except: nil)
        times = [
          prepared.shop_pushes.written.where(status: "failed").select { |push| unknown(push).any? }.map(&:created_at).max,
          prepared.shop_push_requests.where(dry_run: false).where.not(started_at: nil).where.not(id: except&.id).where("finished_at IS NULL OR shop_push_id IS NULL").maximum(:started_at),
          ScheduledDraft.where(prepared_product_id: prepared.id).merge(ScheduledDraft.open.or(ScheduledDraft.doubtful)).maximum(:started_at),
          ScheduledActivation.where(prepared_product_id: prepared.id).merge(ScheduledActivation.open.or(ScheduledActivation.doubtful)).maximum(:started_at)
        ].compact
        at = times.max or return nil

        at unless lifted?(prepared, at)
      end

      # The steps of a write whose request went out and has no known answer:
      # a request that changes the shop, or Seal, and failed
      # (Shopify::Push#mutate records it with its operation), and whatever
      # was under way when the run broke (the step "push"). A request the
      # shop refused has its answer, and nothing came of it; a step that
      # failed before anything was sent (a request that only reads: the step
      # "shop"; an entry that needs more than a name; a text without a
      # digest) sent nothing.
      def unknown(push) = push.steps.select { |step| step["status"] == "failed" && (step["name"] == "push" || step["operation"].present?) }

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

      # --- the starting stock -------------------------------------------------

      # Why a draft the import created is not activated for its stock: the
      # creating push did not read its starting stock back as it sent it
      # (the note of Shopify::Push#stock_differences), or did not get to
      # read the product back at all, and the shop has not stated since, of
      # every variant, a number the stock rule is content with
      # (.in_place?). What lifts it is what the shop states, whoever read
      # it: a stock dry run, a maintenance run, the daily reading, a
      # webhook. (Shopify::Push activates such a draft; the chain does not.)
      # The sentence ends in the one thing to do now, by the push shown.
      def stock_refusal(basis, prepared, plan, now)
        link = prepared.shop_product
        return nil unless link&.created?

        # The push that created it. A process that was killed right after
        # the creating call left the link and no row: nothing read that
        # product back either.
        created = prepared.shop_pushes.written.where(action: "create", shopify_product_id: link.shopify_product_id).order(:id).last
        lost = created ? stock_notes(created) : []
        found = created && read_back?(created) && codes(created.notes).exclude?("variant_not_in_shop")
        return nil if found && lost.empty?

        rows = Stock::Status.rows(link.shop_variants, now: now)
        open = rows.reject { |row| in_place?(row, created&.read_at || link.created_at) }
        # A planned variant the import has not paired has no number at all.
        paired = rows.map { |row| row.variant.prepared_variant.variant_key }
        unpaired = plan.variants.reject { |row| paired.include?(row["key"]) }.map { |row| row["sku"] }
        return nil if open.empty? && unpaired.empty?

        what = lost.any? ? "The starting stock of #{lost.to_sentence} was not in the shop when the new product was read back" : UNVERIFIED
        "#{what}: activated now, it could be visible without that stock. #{stock_next(basis, prepared, open, unpaired, now)}"
      end

      def stock_notes(push) = push.notes.filter_map { |note| note["detail"].to_s[STOCK, 1] if note["code"] == DIFFERS }

      # Whether a write got to read the product back (Shopify::Push#verified):
      # not where the run broke on a request (BROKE), nor where it was
      # stopped right after the creating call (the shop does not show the
      # product it just created yet: shop_product_missing).
      def read_back?(push) = !push.dry_run? && !push.blocked? && push.steps.none? { |step| BROKE.include?(step["name"]) && step["status"] == "failed" }

      # Whether the shop stated the variant's number at its location after
      # the product was created, and the stock rule would write no other
      # (Stock::Status). Where the rule leaves the number alone (the
      # supplier's state is not known, a successor is proposed), the number
      # is in place once it is what the import last put there: nothing was
      # sold of a draft, and a starting stock that was lost and written again
      # counts once (not ShopVariant#offered, the sum of both). For a variant
      # whose starting stock the import does not know (it is not managed, and
      # the rule says nothing), any unit is.
      def in_place?(row, since)
        stated = row.variant.shop_read_at
        return false if row.available.nil? || stated.nil? || stated < since || row.due?

        return row.available.positive? if row.decision.nil?

        !row.decision.leaves? || row.available >= put_there(row.variant)
      end

      # The number the import last put on the variant, by the ledger.
      def put_there(variant) = variant.stock_entries.max_by(&:id)&.quantity_after.to_i

      # What to do about the stock now. Only a stock dry run tells whether
      # the app would write it: without one as the push shown, that dry run
      # comes first. Where it plans the stock, its write is next, while a
      # write may rest on it (Shopify::Preview); where it plans none, the
      # app does not write it, and a person sets the number in Shopify.
      def stock_next(basis, prepared, open, unpaired, now)
        return STOCK_READ unless basis.maintenance? && basis.dry_run? && !basis.blocked?
        return stock_by_hand(open, unpaired) if basis.steps.none? { |step| step["name"] == "stock" && step["status"] == "planned" }

        Preview.refusal_with_plan(basis, prepared, now: now).nil? ? STOCK_WRITE : STOCK_READ
      end

      def stock_by_hand(open, unpaired)
        if unpaired.any?
          return "The app cannot tell which variant of the shop's product is #{unpaired.to_sentence}, so it does not know its stock. " \
                 "See that the shop's product has that variant, with that SKU, then read the stock again (#{STOCK_BUTTON})."
        end

        what = open.map do |row|
          "#{row.sku} (the shop states #{row.available.nil? ? 'no number' : row.available} at its location#{", the import put #{put_there(row.variant)} there" if row.managed?})"
        end
        "The app writes no stock for #{what.to_sentence} now, and the stock dry run below notes why. " \
          "Set the number in Shopify, in the variant's inventory at the shop's location, then read the stock again (#{STOCK_BUTTON})."
      end

      # --- what the draft is, by what is stored ---------------------------------

      # What the stored rows say keeps the draft from being activated,
      # whatever the push shown is: its stock, an image the shop gave up
      # on, a value that differs from the plan.
      def of_the_draft(basis, prepared, plan, now)
        stock_refusal(basis, prepared, plan, now) || (IMAGE if codes(basis.notes).include?(IMAGE_FAILED)) || differs(prepared)
      end

      def since(basis, prepared)
        return DECIDED if prepared.decisions.where("created_at >= ?", basis.created_at).exists?

        Preview::DOMAIN_CHANGED if Preview.domain_changed_since?(basis)
      end

      # What the draft was last found to differ from the plan in, as a
      # sentence; nil where the last comparison found nothing. Two runs
      # compare a draft with its plan: the write that created it, when it
      # reads it back, and an activation. A push completes and compares
      # nothing, so only a later check of the draft for its activation
      # says that the difference is gone.
      def differs(prepared)
        link = prepared.shop_product or return nil
        rows = prepared.shop_pushes.where(shopify_product_id: link.shopify_product_id, action: [ "create", Push::ACTIVATE ]).order(id: :desc)
        last = rows.detect { |row| compared?(row) } or return nil
        if last.activation?
          detail = last.blockers.detect { |problem| problem["code"] == "draft_differs" }&.dig("detail")
          return detail && "#{detail} Once that is settled, #{CHECK}"
        end

        details = last.notes.select { |note| note["code"] == DIFFERS && !note["detail"].to_s.match?(STOCK) }.map { |note| note["detail"] }
        "The draft is not what the plan says: #{details.join(' ')} Settle that in the shop or in the prepared product, then #{CHECK}" if details.any?
      end

      def compared?(row)
        # (The creating write: one that did not read the product back noted nothing.)
        return true unless row.activation?

        row.blocked? ? (codes(row.blockers) & COMPARED).any? : !row.failed?
      end

      # What a push says no push adds, as its own sentences: a step it left
      # out with the reason (the instalment plan where Seal cannot be asked
      # or has no rule), a plan Seal was told already and the shop does not
      # show (LISTED), and the notes of BY_HAND.
      def by_hand(push)
        skipped = push.steps_after_readings.select { |step| step["status"] == "skipped" }
        listed = push.steps.any? { |step| step["operation"] == NOTHING_TO_SEND } && (push.dry_run? || still_missing(push).include?("selling_plan"))
        (messages(skipped) + push.notes.select { |note| BY_HAND.include?(note["code"]) }.map { |note| note["detail"].to_s } + (listed ? [ LISTED ] : [])).uniq
      end

      # The fields a write sent and did not read back (Shopify::Push#verified).
      def still_missing(push) = push.notes.select { |note| note["code"] == "still_missing" }.map { |note| note["detail"].to_s[/\A[^:]+/].to_s }.uniq

      def messages(steps) = steps.flat_map { |step| Array(step["errors"]).map { |error| error["message"].to_s } }.uniq

      # The lines of the letters a person released, where the shop lacks them
      # and this push has nothing to add: an activation would be refused.
      def lines_missing(push, prepared)
        release = Imports::VersionLineRelease.new(prepared)
        LINES_MISSING if release.released? && release.found["lacking"] && ReleasedLines.texts_of(push).empty?
      end

      # Why a push that found nothing in the way, or left a draft, does not
      # carry the button: the draft lacks something no push adds, so that
      # its activation would be refused whatever is clicked; or the shop
      # did not show what the push sent. nil where it lacks nothing.
      def lacks(push, link)
        hand = by_hand(push)
        return by_hand_sentence(hand, link) if hand.any?

        missing = still_missing(push).map { |field| field.tr("_", " ") }
        return nil if missing.empty?

        "The shop did not show #{missing.to_sentence} when the draft was read back, although the push sent it. Read the shop (#{BUTTON}): that dry run says whether " \
          "the shop shows it by now, what a push would still send, or what is added in the shop by hand."
      end

      def by_hand_sentence(hand, link)
        what = (hand + HOW.filter_map { |said, how| how if hand.any? { |sentence| sentence.match?(said) } }).join(" ")
        if link
          "The draft lacks something the app does not add: #{what} Settle that by hand, then read the shop (#{BUTTON}): " \
            "once that dry run no longer names it, the button is offered again."
        else
          "The app cannot add everything the plan names, so the button would leave a draft it could not activate: #{what} " \
            "Create the draft under \"Step by step\", settle that by hand, then read the shop (#{BUTTON})."
        end
      end

      # Which of the page's dry runs a sentence sends a person to: :stock
      # ("Check stock and prices (dry run)"), :check ("Check the draft for
      # activation (dry run)"), :read ("Read the shop (dry run)"), or nil
      # where it names none of them.
      def next_step(sentence)
        return nil if sentence.nil?
        return :stock if sentence.include?(STOCK_BUTTON)
        return :check if sentence.include?(CHECK_BUTTON)

        :read if sentence.include?(BUTTON)
      end

      # What the button would do, by the push it rests on: create and
      # activate; complete and activate, from a dry run of a push that
      # shows what it would send; or activate alone.
      def kind_of(basis, prepared)
        return :push if prepared.shop_product.nil?

        shows?(basis) && Preview.sends?(basis) ? :complete : :activate
      end

      # Only a dry run of a push shows a person what a push would send.
      def shows?(push) = push.dry_run? && PUSHES.include?(push.action)

      def codes(problems) = problems.map { |problem| problem["code"].to_s }.uniq

      # What a push's steps say the shop accepted of the product, as the
      # beginning of a sentence; nil where it accepted nothing of it.
      def wrote(push)
        names = push ? sent(push) - [ ENTRY ] : []
        return nil if names.empty?
        return "The product was created as a draft" if names.include?("create_product")

        "The draft was completed (#{said(names)})"
      end

      def said(names) = names.uniq.map { |name| name.tr("_", " ") }.join(", ")

      # The steps a row says the shop accepted, by their names. (A dry
      # run's steps are planned or skipped, never ok.)
      def sent(push) = push.steps_after_readings.select { |step| step["status"] == "ok" }.map { |step| step["name"] }

      # Whether a request of the run failed, or was refused by the shop.
      def broke?(push) = push.steps.any? { |step| Push::FAILED.include?(step["status"]) }

      def planned(push) = push.steps_after_readings.select { |step| step["status"] == "planned" }.map { |step| step["name"] }.uniq

      # The steps a dry run plans that the push shown did not show as
      # planned. A write plans none (its steps were sent), and the dry run
      # of an activation plans the status alone: resting on those, the dry
      # run of the push must plan nothing, or the chain ends there and the
      # button rests on that dry run, which shows its steps. The dry run of
      # an activation plans the status and nothing else, whatever was shown.
      # A description with the lines of the letters (#117) counts by its
      # whole text: one the page did not show is a step it did not show.
      def unseen(made, shown)
        return planned(made) - [ Push::ACTIVATE ] if made.activation?

        steps = planned(made) - planned(shown)
        ReleasedLines.texts_of(made) == ReleasedLines.texts_of(shown) ? steps : (steps + (planned(made) & [ ReleasedLines::STEP, ReleasedLines::TRANSLATIONS_STEP ])).uniq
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
      # refusal: why the button is not offered on that row now (.refusal),
      # nil where it is; a sentence that would end in a click on the button
      # ends in it then.
      def outcome(request, last, refusal: nil)
        pushed = pushed_before(request, last)
        return stopped(last, pushed) if last.action.nil? && !last.dry_run?

        before = pushed ? "#{wrote(pushed)}. " : ""
        if last.dry_run?
          # A dry run that broke before it had a plan names no kind: after
          # the chain's push it was the activation's.
          last.activation? || (last.action.nil? && pushed) ? "#{before}#{activation_unread(request, last, refusal)}" : push_unread(request, last, refusal)
        elsif last.activation?
          "#{before}#{activation_written(last)}"
        else
          push_written(last, request.prepared_product.shop_product)
        end
      end

      private

      def by_person?(push, request) = push.started_by == request.requested_by

      # The push of this request that sent something before its last row.
      def pushed_before(request, last)
        request.prepared_product.shop_pushes.written.where(action: PUSHES, started_by: request.requested_by)
               .where("id > ? AND id < ?", request.confirms_id, last.id).order(:id).detect { |row| wrote(row) }
      end

      # A write that ended before it had a plan. What the chain recorded
      # itself (a row of no run) is a whole sentence; a run of
      # Shopify::Push that was stopped before its plan says only why.
      def stopped(last, pushed)
        detail = last.blockers.first&.dig("detail").to_s
        return detail if last.run_id.nil?

        done = wrote(pushed)
        "#{done ? "#{done}, not activated: its activation" : 'Nothing was sent: the write'} was stopped before it sent anything. #{detail} #{READ}"
      end

      # Why a dry run that found nothing in the way did not carry its write.
      def why(request, last)
        news = codes(last.notes) - codes(request.confirms.notes)
        steps = unseen(last, request.confirms)
        return "noted something the page had not shown (#{PlainWords::Pushes.labels(news).join(', ')})" if news.any?
        return "planned a step the page had not shown (#{said(steps)})" if steps.any?

        "gave another plan than the page showed"
      end

      # The chain's dry run of the push was its last row: nothing was written.
      def push_unread(request, last, refusal)
        entries = last.steps.select { |step| step["name"] == ENTRY && step["status"] == "failed" }
        return "Nothing was written: #{messages(entries).join(' ')} #{ENTRY_NEXT}" if entries.any?
        return "Nothing was written. #{unread(last)}" if last.planned? && broke?(last)
        return "Nothing was written: the shop could not be read (a request failed). #{READ}" if broke?(last)
        if last.blocked?
          return "Nothing was written: reading the shop again found something in the way (#{PlainWords::Pushes.labels(codes(last.blockers)).join(', ')}), named in the push below. " \
                 "Settle it, then read the shop (#{BUTTON})."
        end
        hand = by_hand(last)
        return "Nothing was written. #{by_hand_sentence(hand, request.prepared_product.shop_product)}" if hand.any?

        "Nothing was written: reading the shop again #{why(request, last)}. " \
          "#{refusal || 'The button now rests on this dry run, which shows what it would send: click it if that is right.'}"
      end

      # The chain's dry run of the activation was its last row: no status was sent.
      def activation_unread(request, last, refusal)
        blockers = codes(last.blockers)
        if broke?(last)
          "The draft was not activated: the shop could not be read for it (a request failed). #{READ}"
        elsif blockers == [ NOT_READY ] && codes(last.notes).include?(IMAGE_FAILED)
          "The draft was not activated: the shop could not process one of its images. #{IMAGE_NEXT}"
        elsif blockers == [ NOT_READY ]
          "The draft was not activated: the shop is still processing its images. #{refusal || 'Click "Activate" in a minute.'}"
        elsif blockers.include?("draft_differs")
          "The draft was not activated: it is not what the plan says, and the push below names what differs. " \
            "Settle that in the shop or in the prepared product, then #{CHECK}"
        elsif blockers.include?("draft_incomplete")
          "The draft was not activated: it still lacks something the plan names, and the push below names it. " \
            "Read the shop (#{BUTTON}): that dry run says whether a push adds it, or what is done by hand."
        elsif last.blocked?
          "The draft was not activated: reading it again found something in the way (#{PlainWords::Pushes.labels(blockers).join(', ')}), named in the push below. " \
            "Settle it, then read the shop (#{BUTTON})."
        elsif codes(last.notes).include?("already_active")
          "The shop's product is active already: nothing was sent, and there is nothing to do."
        else
          "The draft was not activated: reading it again #{why(request, last)}. #{refusal || '"Activate" now rests on this dry run: click it if that is right.'}"
        end
      end

      # The activation was the chain's last row.
      def activation_written(last)
        status = sent(last).include?(Push::ACTIVATE)
        if last.blocked?
          "The draft was not activated: the run was stopped before it sent the status. #{last.blockers.first&.dig('detail')} #{activation_next(last)}"
        elsif last.failed?
          failed_activation(last, status)
        elsif last.done?
          status ? "Active in the shop." : "The shop's product was active already: nothing was sent, and there is nothing to do."
        elsif status
          "The status was sent, and the shop's product did not read back as active. #{LOOK}"
        else
          "The draft was not activated: its status was not sent. #{READ}"
        end
      end

      # What brings the button back after an activation that read the draft
      # once more and stopped: for a draft that differs its own check alone
      # (.differs), for a product that is no draft the status first
      # (NOT_A_DRAFT), else a dry run of the push.
      def activation_next(last)
        blockers = codes(last.blockers)
        return "Once that is settled, #{CHECK}" if blockers.include?("draft_differs")
        return "To activate it from here, set it back to a draft in the shop, then read the shop (#{BUTTON})." if blockers.include?("not_a_draft")
        return RELEASE if blockers.include?("push_not_released")

        READ
      end

      # An activation that failed, by what its steps say was sent.
      def failed_activation(last, status)
        refused = last.steps.select { |step| step["status"] == "refused" }
        if unknown(last).any?
          "The request that activates the draft failed, or its outcome is not known. #{LOOK}"
        elsif status
          "The status was sent and the shop accepted it, and reading the product back failed. Read the shop (#{BUTTON}): it says whether the product is active."
        elsif refused.any?
          "The draft was not activated: the shop refused the status (#{messages(refused).join(' ')}). #{READ}"
        else
          "The draft was not activated: the shop could not be read before the status was sent (a request that only reads failed), so nothing was sent. #{READ}"
        end
      end

      # The push was the chain's last row: nothing was activated.
      def push_written(last, link)
        done = wrote(last)
        if last.blocked?
          return not_read_back(done, "the push was stopped: #{last.blockers.first&.dig('detail')}") if created_unread?(last)

          return "#{done ? "#{done}, not activated" : 'Nothing was written'}: the push was stopped#{' before it sent anything' unless done}. #{last.blockers.first&.dig('detail')} #{READ}"
        end
        return failed_push(last, done) if last.failed?

        notes = codes(last.notes)
        stock = stock_notes(last)
        done = done ? "#{done}, not activated" : "Nothing was written, and the draft is not activated"
        if stock.any?
          "#{done}: the starting stock of #{stock.to_sentence} was not in the shop when the product was read back. #{STOCK_READ}"
        elsif notes.include?(IMAGE_FAILED)
          "#{done}: the shop could not process one of its images. #{IMAGE_NEXT}"
        elsif notes.include?(DIFFERS)
          "#{done}: the shop has other values than the plan, and the push below names them. Settle that in the shop or in the prepared product, then #{CHECK}"
        else
          "#{done}. #{lacks(last, link) || READ}"
        end
      end

      # Whether the push created the product and did not read it back.
      def created_unread?(push) = push.action == "create" && sent(push).include?("create_product") && !read_back?(push)

      def not_read_back(done, why) = "#{done}, not activated: it could not be read back (#{why}), so its starting stock is not known to be in the shop. #{STOCK_READ}"

      # A push that failed, by what its steps say was sent: a request
      # without a known answer is a doubt, and the product is looked at in
      # the shop; a request the shop refused, or a step that sent nothing,
      # is said as that.
      def failed_push(last, done)
        doubtful = unknown(last)
        if doubtful.any?
          return "#{done}, and a later request of the push (#{said(doubtful.map { |step| step['name'] })}) failed or has no known outcome. #{LOOK}" if done
          if doubtful.any? { |step| step["name"] == "create_product" }
            return "The request that creates the product failed, or its outcome is not known: the product may be in the shop or not. #{LOOK}"
          end

          return "A request of the push (#{said(doubtful.map { |step| step['name'] })}) failed, or its outcome is not known. #{LOOK}"
        end

        start = done ? "#{done}, not activated" : "Nothing was written"
        # A new product that was not read back: whether its starting stock is in the shop comes first.
        return not_read_back(done, "a request that only reads failed") if created_unread?(last)

        failed = last.steps.select { |step| Push::FAILED.include?(step["status"]) && !BROKE.include?(step["name"]) }
        entry = failed.detect { |step| step["name"] == ENTRY }
        if entry && entry["status"] == "refused"
          "#{start}: the shop refused to create the studio's entry \"#{entry.dig('variables', 'metaobject', 'fields', 0, 'value')}\" (#{messages([ entry ]).join(' ')}). " \
            "Create it in the shop by hand. #{ENTRY_NEXT}"
        elsif entry
          "#{start}: #{messages([ entry ]).join(' ')} #{ENTRY_NEXT}"
        elsif failed.any?
          "#{start}: #{said(failed.map { |step| step['name'] })} did not go through (#{messages(failed).join(' ')}). Settle what it names, then read the shop (#{BUTTON})."
        else
          "#{start}: the shop could not be read (a request that only reads failed)#{', and nothing was sent' unless done}. #{READ}"
        end
      end

      # A dry run of a push that found nothing in the way, names nothing no
      # push adds and notes nothing that stops its write, a person's or
      # the scheduled run's; or such a dry run of an activation that would
      # activate, or that only the shop's work on the images held back.
      # (One that found the product active recorded that status: ACTIVE,
      # above. One with an image the shop gave up on: IMAGE, above. One
      # that found the draft to differ: .differs.)
      def dry_run_refusal(basis, plan, prepared)
        entries = basis.steps.select { |step| step["name"] == ENTRY && step["status"] == "failed" }
        # A dry run that broke, or never began (the product's lock was held),
        # may have no plan: that says nothing of a change of the product.
        return UNREADABLE if basis.blocked? && broke?(basis) && entries.empty?
        return "The latest dry run read nothing: #{basis.blockers.first&.dig('detail')} #{READ}" if basis.action.nil?
        return CHANGED if Preview.changed?(basis, plan)
        return OTHER_KIND if basis.maintenance?

        # A scope the shop has not granted is a note of a dry run and stops its write.
        scopes = basis.notes.detect { |note| note["code"] == "scopes_missing" }
        return "#{scopes['detail']} Once the shop granted them, read the shop (#{BUTTON})." if scopes
        return nil if basis.activation? && (basis.planned? || codes(basis.blockers) == [ NOT_READY ])
        return INCOMPLETE if basis.activation? && codes(basis.blockers).include?("draft_incomplete")

        return "#{messages(entries).join(' ')} #{ENTRY_NEXT}" if entries.any?
        return IN_THE_WAY unless basis.planned?
        return unread(basis) if broke?(basis)

        lines_missing(basis, prepared) || lacks(basis, prepared.shop_product) || sent_before(basis, prepared)
      end

      # A dry run that found nothing in the way and could not ask Seal for
      # its rule (Shopify::Push#assign_selling_plan): what a push would do
      # about the instalment plan is not known, and a draft without it is
      # not activated.
      def unread(push)
        failed = push.steps.select { |step| Push::FAILED.include?(step["status"]) }
        "The dry run could not find out everything a push would send (#{said(failed.map { |step| step['name'] })}: #{messages(failed).join(' ')}). " \
          "Read the shop again (#{BUTTON}): once that dry run reads it all, the button is offered from it."
      end

      # The dry run would send again, unchanged, what the product's last
      # write sent and the shop did not show when the draft was read back:
      # the button would send it a second time for nothing. A step the shop
      # showed then and lost since is sent again like any other.
      def sent_before(basis, prepared)
        last = prepared.shop_pushes.written.where(action: PUSHES).order(:id).last or return nil
        missed = still_missing(last).flat_map { |field| SENT_BY.fetch(field[/\A\w+/].to_s, []) }
        accepted = last.steps.select { |step| step["status"] == "ok" && missed.include?(step["name"]) }
        again = basis.steps.select { |step| step["status"] == "planned" && accepted.any? { |was| request_of(was) == request_of(step) } }
        return nil if again.empty?

        "The last write sent #{said(again.map { |step| step['name'] })}, and the shop did not show it when the draft was read back; this dry run would send the same " \
          "again. Add it in the shop by hand, then read the shop (#{BUTTON}): once that dry run no longer plans it, the button is offered again."
      end

      # What a step sends, for comparing two of them. The digest of the text
      # a translation belongs to is read before a write and not by a dry
      # run (Shopify::Push#register_translations): it is left out.
      def request_of(step)
        variables = step["variables"].to_h
        texts = variables["translations"]
        [ step["name"], texts ? variables.merge("translations" => texts.map { |text| text.except("translatableContentDigest") }) : variables ]
      end

      # A push that left a draft the import created, which lacks nothing
      # but, at most, images the shop is still processing. A write that was
      # blocked sent nothing; one that failed left no draft to go on from,
      # and is a doubt where a request of it has no known answer.
      def write_refusal(basis, link)
        return STOPPED if basis.action.nil?
        return OTHER_KIND unless PUSHES.include?(basis.action)
        return IN_THE_WAY if basis.blocked?
        return NOT_WRITTEN unless link && (basis.done? || basis.incomplete?)

        lacks(basis, link)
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

    # Nothing in the way, no request that failed (Seal could not be asked),
    # the digest the person confirmed, no note the push shown did not note,
    # nothing no push adds, and no planned step the push shown did not show
    # (.unseen). (A dry run of an activation that
    # has nothing to send, since a person activated the product meanwhile,
    # says so in a note, already_active, and no write rests on a dry run
    # that sends nothing: Shopify::Preview.)
    def carries?(made)
      return false unless made.planned? && !self.class.broke?(made) && made.plan_digest == @digest
      return false if (self.class.codes(made.notes) - self.class.codes(@basis.notes)).any?
      return false if self.class.by_hand(made).any?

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
      record(code, "#{reason} #{done ? "#{done} and is not activated" : 'Nothing was sent'}. #{code == 'push_not_released' ? RELEASE : READ}")
    end

    def record(code, detail)
      @last = ShopPush.refused!(@prepared, by: @by, dry_run: false, code: code, detail: detail, now: @now.call)
    end
  end
end
