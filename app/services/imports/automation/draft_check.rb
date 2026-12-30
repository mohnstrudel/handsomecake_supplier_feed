module Imports
  module Automation
    # Why the scheduled run does not create a product by itself in the stage
    # drafts (docs/IMPORT.md, "The drafts"), and which it would create. It
    # reads the database and nothing else: no request, no write. The writer
    # (Drafts), the page of the scheduled runs, ops:check and the daily
    # report all ask it, so that none of them counts a second way.
    #
    #   check = Imports::Automation::DraftCheck.new(now: Time.current)
    #   check.candidates                  # the ready products without a product in the shop whose latest dry run would create
    #   check.refusal(prepared, preview)  # => Refusal or nil; preview: the product's latest push
    #   check.summary                     # => { "would_create" => n, "waiting" => { code => n }, "first" => [ids] }
    #   check.turn(prepared)              # => the Refusal of a side product that waits for its turn or waited out, for its page
    #   check.line_verdicts               # => [[ID, Refusal or nil]] of the ready products the lists speak of (Admin::ShopOutlook)
    #   check.going_on                    # => the IDs among them the run goes on with by itself, for the numbers of a list's tabs
    #   DraftCheck.resting                # => why the run creates no product at all now ("stopped"), or nil
    class DraftCheck
      # named: what stands in the way or is lacking, in the words the detail
      # has them in, where the code alone does not say it ("Maybe in the shop
      # already"); nil for every other reason.
      Refusal = Data.define(:code, :detail, :named) do
        def initialize(code:, detail:, named: nil) = super
      end

      # The refusals, in the order they are asked; the first that holds is
      # the reason.
      # Two are of the distance of side products (#121; Spacing). The
      # distance itself is asked last, so that every other reason is named
      # first and a product waits for its turn only where nothing else
      # holds it. That a product waited out is asked second, before
      # everything a dry run or a step could say: such a product stays a
      # person's, on its list, whatever else is open, and its sentence
      # names that too.
      CODES = %w[
        not_ready side_waited_out old_at_first_sight in_shop attempted person_at person_write_failed successor_open variant_values_from_model
        version_lines_from_model no_dry_run dry_run_blocked not_a_creation step_not_planned draft_would_lack studio_alike preparation_due side_distance
      ].freeze
      # A side product that waited out its 14 days: the run creates it no
      # more, and a person decides (owner, 2026-12-23: "Und aus der
      # Stau-Liste nichts veröffentlichen, das entscheide ich dann manuell").
      # It stays so until a person pushes it or marks the product itself as
      # main: a franchise sorted as main, a merge or another franchise does
      # not hand it back to the run.
      WAITED_OUT = "side_waited_out".freeze
      # A side product whose turn has not come: the run passes it over.
      DISTANCE = "side_distance".freeze
      # Its studio is new, and the shop has one with nearly the same name
      # (Shopify::StudioNames, #159): a refusal, and the note it rests on.
      STUDIO_ALIKE = "studio_alike".freeze
      # What #candidates leaves out, never counted as waiting and no filter.
      # They are asked again under the lock: the run's own dry run may read
      # the listing again, which may date its first picture (#114).
      NO_CANDIDATE = %w[not_ready old_at_first_sight].freeze
      # What each reason says, in a few words, on the pages that count them.
      LABELS = {
        "would_create" => "would be created", "in_shop" => "in the shop already", "attempted" => "tried once already",
        "person_at" => "somebody is working on it", "person_write_failed" => "your last push failed", "successor_open" => "maybe in the shop already", "preparation_due" => "has to be prepared again",
        "variant_values_from_model" => "the AI chose an edition or colour", "version_lines_from_model" => "the AI says what a letter stands for", "no_dry_run" => "no dry run yet", "dry_run_blocked" => "something is in the way",
        "not_a_creation" => "its dry run would not create it", "step_not_planned" => "its dry run is not complete", "draft_would_lack" => "the draft would lack something",
        STUDIO_ALIKE => "its studio may be in the shop under another spelling",
        WAITED_OUT => "side product that waited #{Spacing::WAIT_LIMIT.in_days.to_i} days, yours to decide", DISTANCE => "side product, its turn has not come"
      }.freeze
      # The refusals that end without a person (#158): the run makes the dry
      # run and the preparation itself, a side product's turn comes or it
      # becomes a person's (WAITED_OUT), and that somebody is at a product
      # lapses after minutes (Automation.person_at?). A list says "Planned"
      # for these and for no other, so it is an allow-list: a reason that is
      # added later waits for a person until somebody named it here.
      BY_ITSELF = %w[person_at no_dry_run preparation_due side_distance].freeze
      # Why the run never takes a ready product, whatever its dry run says
      # (#apart): it has no candidate of it, so these are no filter, never
      # counted and not among LABELS.
      APART = {
        "no_listing" => "no listing of the supplier", "old_at_first_sight" => "listing was old when the app first saw it",
        "before_first_day" => "listed before the scheduled run's first day"
      }.freeze
      # What a person's write was refused for without a word on the product
      # itself: the run's next dry run goes on from there (#behind).
      NOT_CARRIED_OUT = %w[preview_outdated product_busy push_not_confirmed push_not_released].freeze
      # Only for the writer: the dry run is not the run's own and fresh.
      NOT_OWN = "not_own_dry_run".freeze

      # The notes of a dry run that a draft may be created with (owner,
      # 2026-12-15, #28): an allow-list, so that a note added later waits
      # until somebody decided about it. Do not add a code without the
      # owner's word (AGENTS.md). studio_to_create: the run creates the
      # studio with the product (owner, 2026-12-27, #159).
      NOTES_THAT_PASS = %w[selling_plan_through_seal other_statue_in_shop studio_to_create].freeze
      # Every other note Shopify::ProductPlan, Shopify::Completion and
      # Shopify::Push know of: the draft would lack something, it would not
      # get its instalment plan by itself, a write would be refused, the
      # studio to be created may be in the shop under another spelling
      # (studio_alike, a reason of its own), a new listing is sold out, the
      # shop has another product beside the linked one that may be this
      # statue (similar_beside_link, #104), or a note only a write or a run
      # of another kind makes (stock_left: the scheduled run's run of the
      # prices). Each holds the product back for a person.
      NOTES_THAT_WAIT = %w[
        translation_missing metafield_undefined metafield_type metafield_choice product_type_open warehouse_location_open
        selling_plan_group_missing selling_plan_by_hand scopes_missing studio_alike starting_stock_zero
        variant_not_in_shop own_sku_replaced assumption_not_added image_failed images_processing stock_left
        still_missing differs_after_write stock_not_recorded already_active channels_pending similar_beside_link
        version_lines_in_shop version_lines_not_added version_lines_removed version_lines_release_outdated version_lines_not_confirmed description_rewritten
      ].freeze

      # Why the scheduled run creates no product by itself now, whatever the
      # product (.resting), as a page or the daily report says it.
      RESTING = {
        "stage" => "its stage creates none", "shop_not_named" => "no shop is named for its writes", "stopped" => "an administrator stopped its writes",
        "no_start_date" => "the first day of new listings is not set"
      }.freeze

      # What the walk over many products knows of all of them at once, so
      # that no question costs a query per product: the IDs with an attempt,
      # with a failed write of a person and with an open successor proposal,
      # and each product's open requests.
      Known = Data.define(:attempted, :write_failed, :successors, :requests)

      # The products that waited out their days and are a person's: not in
      # the shop, and the product itself not marked as main. now: a time.
      def self.waited_out(now)
        PreparedProduct.where(id: DraftWait.over(now).select(:prepared_product_id)).where("prepared_products.standing IS DISTINCT FROM ?", Imports::Standing::MAIN)
                       .where.not(id: ShopProduct.select(:prepared_product_id))
      end

      # The code of RESTING that holds now, or nil where the run creates
      # products: the stage, the shop and the stop as the writer asks them
      # (Drafts#gate_code), and the start date without which there is no
      # candidate (#candidates). For the page "Franchises", the daily report
      # and ops:check; the run itself does not ask it. Not part of it: what
      # ends the writes for a while (a limit, a write that failed today),
      # which the page of the runs and the report say by themselves.
      def self.resting
        if !FeedSettings.import_automation_creates_drafts? then "stage"
        elsif !FeedSettings.import_automation_shop_named? then "shop_not_named"
        elsif AutomationStop.active then "stopped"
        elsif FeedSettings.import_automation_since.nil? then "no_start_date"
        end
      end

      # Whether the run goes on with a product by itself: nothing holds it
      # (nil), or what holds it ends without a person.
      def self.by_itself?(found) = found.nil? || BY_ITSELF.include?(found.code)

      # now: a time, or what tells it (the run's clock: a run takes minutes).
      # since: IMPORT_AUTOMATION_SINCE, the start date in force.
      def initialize(now: Time.current, since: FeedSettings.import_automation_since)
        @now = now
        @since = since
      end

      # The ready products nobody holds, eligible, without a product in the
      # shop, whose latest dry run would create, and whose listing the feed
      # first saw on or after IMPORT_AUTOMATION_SINCE (in BUSINESS_TIME_ZONE,
      # as Selection takes new listings): a product a person prepared before
      # the start date, and may have left unpushed on purpose, is not the
      # schedule's; nor is one whose listing is old at first sight
      # (Product::OLD_AT_FIRST_SIGHT). Without a start date there are none. Newest listing
      # first, since a fresh pre-order matters most.
      def candidates
        return PreparedProduct.none unless @since

        newest_first(of_new_listings(Admin::ShopLinks.prepared(unlinked, "would_create")))
      end

      # The products that waited out their 14 days and are a person's to
      # decide now: ready, not held, eligible, not in the shop, and the
      # product itself not marked as main. Exactly the products #verdicts
      # gives WAITED_OUT, as one query: the dashboard and the daily report
      # count and name them through it, and Shop import's filter lists them.
      def waited = offered.merge(self.class.waited_out(now))

      # Why the scheduled run does not create the product now, or nil.
      # preview: the product's latest push, which the run's own dry run
      # replaces where it is not the run's and fresh (#write_refusal).
      # gate: the distance of side products as a walk over the candidates
      # has it by now (#verdicts); without one it is read from the database.
      # known: what such a walk read of all its products at once.
      # last: false leaves out the two that are asked last (#going_on).
      def refusal(prepared, preview, gate: nil, known: nil, last: true)
        return refuse("not_ready", PlainWords.not_ready(prepared).to_s) unless offered?(prepared)
        return refuse(WAITED_OUT, waited_out(prepared, preview, known, last: last)) if waited_out?(prepared)

        other_refusal(prepared, preview, known, last: last) || (distance_refusal(prepared, gate) if last)
      end

      # The same, for the write itself: and its dry run is the run's own
      # and at most Drafts::FRESH old. The distance stays the last reason.
      def write_refusal(prepared, preview)
        found = refusal(prepared, preview)
        return found if found && found.code != DISTANCE

        (refuse(NOT_OWN, "The dry run was made by a person, or is older than #{Drafts::FRESH.in_minutes.to_i} minutes. The scheduled run makes a new one.") unless own?(preview)) || found
      end

      # Why a product waits for its turn as a side product, or is a person's
      # because it waited out, for its page; nil where neither holds, or
      # where another reason holds it. Only a side product that waits for
      # its turn needs the walk over the candidates (the line before it
      # decides); a product that waited out is told by itself, and any
      # other product costs the lookup of its wait and nothing more.
      #
      # walk: false asks only whether the product waited out (the page in
      # a stage that creates no drafts, where no product waits for a turn).
      # The wait is looked up before the state is asked, so that a
      # product's page asks the same of a ready product and of any other.
      def turn(prepared, walk: true)
        return nil unless prepared.shop_product.nil?

        waited = waited_out?(prepared)
        return nil unless offered?(prepared)
        return refusal(prepared, prepared.shop_pushes.order(:id).last) if waited
        return nil unless walk && Imports::Standing.of(prepared).side? && Imports::Standing.any_main?

        verdicts.to_h[prepared.id]&.then { |found| found if found.code == DISTANCE }
      end

      # What the page of the scheduled runs, ops:check and the daily report
      # show: how many products the run would create now, how many wait for
      # which reason, and the first the next run would take.
      def summary
        verdicts = self.verdicts
        taken = verdicts.filter_map { |id, found| id if found.nil? }
        waiting = verdicts.filter_map { |_id, found| found.code if found && NO_CANDIDATE.exclude?(found.code) }.tally
        { "would_create" => taken.size, "waiting" => CODES.filter_map { |code| [ code, waiting[code] ] if waiting[code] }.to_h,
          "first" => taken.first(FeedSettings.import_automation_drafts_per_run) }
      end

      # The reasons a list of prepared products filters by: what the run
      # would create (CREATE), and each refusal of a candidate.
      CREATE = "would_create".freeze
      def self.filters = [ CREATE, *(CODES - NO_CANDIDATE) ]

      # The IDs of the candidates the run would create (CREATE), or that wait
      # for the refusal with the code.
      def ids_with(code) = verdicts.filter_map { |id, found| id if (found.nil? && code == CREATE) || found&.code == code }

      # The candidates nothing holds back now, in the order the run takes them.
      def qualifying = verdicts.filter_map { |id, found| id if found.nil? }

      # [[product ID, its refusal or nil]]: the candidates in their order,
      # which is the order the run takes them in, and after them the
      # products that waited out and are no candidates any more (a dry run
      # that is blocked meanwhile, a closed pre-order): they stay on their
      # list until a person decides. The walk lets each product through
      # that nothing holds (Spacing::Gate#pass): of several side products in
      # line one would be created and the others wait, and a side product
      # behind three main ones would follow them.
      def verdicts = walk(to_count)

      # The same walk for what the lists say of a product that is not in the
      # shop (Admin::ShopOutlook, #158): [[product ID, its refusal or nil]]
      # of the products of #verdicts and, after them, of every other ready
      # product of a listing the run takes: one without a dry run, or whose
      # latest would not create it. These come last and always have a
      # refusal, so the line is the one #verdicts walks. And a refusal that
      # ends by itself gives way to one behind it that does not (#behind). No
      # run reads this.
      def line_verdicts
        first = to_count
        walk(first + (newest_first(line).pluck(:id) - first)) do |prepared, preview, found, known|
          behind(prepared, preview, found, known) || found
        end
      end

      # The IDs of #line_verdicts whose refusal is none or ends without a
      # person (.by_itself?), for a page that counts them and shows no reason
      # (Admin::ShopOutlook#planned_ids, #171). The same refusals are asked in
      # the same order, but for the last two, "preparation_due" and
      # "side_distance": nothing is asked after them, and both end without a
      # person, so that a product they hold is among these either way. They
      # are what costs: the one reads the input of the preparation's steps,
      # the other needs the whole line in its order. draft_check_spec.rb
      # compares this with #line_verdicts over every refusal. A reason that
      # is asked behind these two, or one of them that waits for a person,
      # ends this shortcut. No run reads this.
      def going_on
        ids = line.pluck(:id) | waited.pluck(:id)
        known = known_of(ids)
        ids.each_slice(GOING_ON_SLICE).flat_map do |slice|
          latest = ShopPush.latest_outcomes(slice)
          PreparedProduct.where(id: slice).includes(*GOING_ON_PRELOAD).filter_map do |prepared|
            preview = latest[prepared.id]
            found = refusal(prepared, preview, known: known, last: false)
            prepared.id if self.class.by_itself?(behind(prepared, preview, found, known, last: false) || found)
          end
        end
      end
      # What the refusals before the last two read of a product, and how many are in memory at once.
      GOING_ON_PRELOAD = %i[supplier_product shop_product draft_wait variants version_lines].freeze
      GOING_ON_SLICE = 500

      # The IDs among them that #line_verdicts has. One query, no walk.
      def line_among(ids)
        return [] if ids.empty?

        some = PreparedProduct.where(id: ids)
        some.where(id: line.select(:id)).or(some.where(id: waited.select(:id))).pluck(:id)
      end

      # Of ready products that are not in that line, why the run never takes
      # each: { product ID => code of APART }, or nil where none holds any
      # more. The same number of queries for one and for many.
      def apart(ids)
        return {} if ids.empty?

        day = first_day if @since
        PreparedProduct.where(id: ids).includes(:supplier_product).to_h do |prepared|
          listing = prepared.supplier_product
          code = if listing.nil? then "no_listing"
          elsif listing.old_at_first_sight? then "old_at_first_sight"
          elsif day && listing.first_seen_at < day then "before_first_day"
          end
          [ prepared.id, code ]
        end
      end

      private

      def refuse(code, detail, named: nil) = Refusal.new(code: code, detail: detail, named: named)

      # The products #verdicts speaks of, in their order.
      def to_count
        ids = candidates.pluck(:id)
        ids + (waited.order(:id).pluck(:id) - ids)
      end

      # [[product ID, its refusal or nil]] of these products, as they stand
      # in the line. A block may answer another refusal than the walk found;
      # who passes the gate follows from what the walk found.
      def walk(ids)
        known = known_of(ids)
        # One gate for the whole line, whatever slice a product is loaded in.
        gate = Spacing.new(now: now).gate
        Selection.in_slices(ids, :draft_wait) do |products|
          latest = ShopPush.latest_of(ShopPush.where(prepared_product_id: products.map(&:id))).index_by(&:prepared_product_id)
          products.map do |prepared|
            found = refusal(prepared, latest[prepared.id], gate: gate, known: known)
            gate.pass(Imports::Standing.of(prepared)) if found.nil?
            [ prepared.id, block_given? ? yield(prepared, latest[prepared.id], found, known) : found ]
          end
        end
      end

      # The ready products nobody holds that are eligible: what the run may
      # offer at all.
      def offered = PreparedProduct.in_state("ready").where(hold: nil, eligibility: "eligible")
      # Those without a product in the shop.
      def unlinked = offered.where.not(id: ShopProduct.select(:prepared_product_id))
      # Those of a listing the run takes, whatever their latest push says:
      # the candidates and what may become one by itself.
      def line = @since ? of_new_listings(unlinked) : PreparedProduct.none

      # Of a scope, the products whose listing the feed first saw on or after
      # the first day and that was not old then.
      def of_new_listings(scope)
        scope.joins("JOIN prepared_product_sources primary_sources ON primary_sources.prepared_product_id = prepared_products.id " \
                    "AND primary_sources.role = 'primary'")
             .joins("JOIN products primary_listings ON primary_listings.id = primary_sources.product_id")
             .where("primary_listings.first_seen_at >= ?", first_day)
             .where("primary_listings.id IN (?)", Product.new_at_first_sight.select(:id))
      end

      def newest_first(scope) = scope.order(Arel.sql("primary_listings.first_seen_at DESC"), "prepared_products.id")
      def first_day = @since.in_time_zone(FeedSettings.business_time_zone)

      def offered?(prepared) = prepared.ready? && !prepared.held? && prepared.eligibility == "eligible"

      # Every reason but the two of the distance, in the order of CODES.
      def other_refusal(prepared, preview, known, last: true)
        return refuse("old_at_first_sight", "The supplier's listing was already old when the app first saw it. Push it yourself.") if prepared.supplier_product&.old_at_first_sight?
        return refuse("in_shop", "The shop has this product already. If something is missing there, push it yourself.") if prepared.shop_product
        return refuse("attempted", "The scheduled run already tried to create it, and it tries only once. Push it yourself.") if attempted?(prepared, known)
        return refuse("person_at", "Somebody is working on this product. The scheduled run waits until they are done.") if person_at?(prepared, preview, known)

        later_refusal(prepared, preview, known, last: last)
      end

      # What is asked after whether somebody is at the product.
      def later_refusal(prepared, preview, known, last: true)
        return refuse("person_write_failed", "The last push somebody made failed. Read the shop and push it yourself.") if person_write_failed?(prepared, known)
        return refuse("successor_open", "It may be a statue the shop has already. Decide that under \"A successor listing\".") if successor_open?(prepared, known)
        return refuse("variant_values_from_model", "The AI chose an edition or a colour, and the scheduled run does not create such a product (IMPORT_AUTOMATION_MODEL_VARIANTS is off). Check them and push it yourself.") if model_values?(prepared)
        return refuse("version_lines_from_model", "The AI read from the photos what #{model_lines(prepared).to_sentence} #{model_lines(prepared).one? ? 'stands' : 'stand'} for, and the scheduled run does not create such a product (IMPORT_AUTOMATION_MODEL_VARIANTS is off). Check it under \"What the letters stand for\" and push it yourself.") if model_lines(prepared).any?
        return refuse("no_dry_run", "The shop was not read for it yet. The scheduled run does that by itself.") unless preview&.dry_run?

        dry_run_refusal(preview) || (preparation_refusal(prepared) if last)
      end

      # What the database says already that a person has to settle, behind a
      # refusal that ends by itself, or nil: a product somebody has just read
      # the shop for is "person_at" for minutes, also where that very reading
      # found something in the way; and one whose last write was stopped by
      # something has "no dry run" until the run makes one. A list must not
      # call such a product planned (#158). A write that was not carried out
      # (NOT_CARRIED_OUT) says nothing about the product.
      def behind(prepared, preview, found, known, last: true)
        return nil unless found && %w[person_at no_dry_run].include?(found.code)

        later = later_refusal(prepared, preview, known, last: last)
        later = dry_run_refusal(preview) if later&.code == "no_dry_run" && preview&.blocked? && !preview.blockers.all? { |problem| NOT_CARRIED_OUT.include?(problem["code"]) }
        later unless self.class.by_itself?(later)
      end

      def known_of(ids)
        successors = SuccessorCandidate.open.where(prepared_product_id: ids).pluck(:prepared_product_id) + SuccessorCandidate.open.where(successor_id: ids).pluck(:successor_id)
        Known.new(
          attempted: ScheduledDraft.where(prepared_product_id: ids).pluck(:prepared_product_id).to_set,
          write_failed: ShopPush.written.where(prepared_product_id: ids, status: "failed").where.not(started_by: BY).pluck(:prepared_product_id).to_set,
          successors: successors.to_set,
          requests: ShopPushRequest.where(prepared_product_id: ids, finished_at: nil).group_by(&:prepared_product_id)
        )
      end

      def attempted?(prepared, known)
        known ? known.attempted.include?(prepared.id) : ScheduledDraft.exists?(prepared_product_id: prepared.id)
      end

      # As Automation.person_at? says; a walk hands it what it has read.
      def person_at?(prepared, preview, known)
        return Automation.person_at?(prepared, now: now) unless known

        Automation.person_at?(prepared, now: now, requests: known.requests.fetch(prepared.id, []), latest: preview)
      end

      # A write of a person that failed, and nothing links the product: what
      # it left in the shop is the person's to settle.
      def person_write_failed?(prepared, known)
        return known.write_failed.include?(prepared.id) if known

        prepared.shop_pushes.written.where(status: "failed").where.not(started_by: BY).exists?
      end

      # A step whose result is sent with the creating write, where a run
      # would execute it now (Imports::Pipeline::CREATED_WITH: the lines of
      # the letters, #117): the run prepares the product first. Asked last but for the turn,
      # of the products nothing else holds back: it reads the step's input.
      # A dry run made while the step is due is blocked for the same
      # (Shopify::Push); this holds where the step became due after it.
      # The content review is asked about in the same way (#120): a later
      # step of the same run may have found a picture that is not the
      # reviewed file, and the optional one leaves the product ready.
      def preparation_refusal(prepared)
        step = Imports::Pipeline.new(prepared, now: now).due_for_creation or return nil
        refuse("preparation_due", "It has to be prepared again first (#{PlainWords.step(step)}). The scheduled run does that by itself.")
      end

      def successor_open?(prepared, known)
        return known.successors.include?(prepared.id) if known

        SuccessorCandidate.open.of(prepared).exists?
      end

      # A value a person set has the origin "manual" and passes; one code
      # read itself is "derived" or "supplier".
      def model_values?(prepared)
        return false if FeedSettings.import_automation_model_variants?

        prepared.active_variants.any? { |variant| variant.origin_of("edition") == "model" || variant.origin_of("color") == "model" }
      end

      # The letters whose line in use is a model's words from the photos
      # (#117): with the switch off, a person looks at them first. A line a
      # person wrote passes.
      def model_lines(prepared)
        return [] if FeedSettings.import_automation_model_variants?

        used = prepared.version_lines_for.map(&:first)
        prepared.version_lines.select { |row| used.include?(row.label) && row.origin_of("text") == "model" }.map(&:label)
      end

      def dry_run_refusal(preview)
        unless preview.planned?
          named = Automation.in_words(preview.blockers)
          return refuse("dry_run_blocked", "Something is in the way: #{named}. Look under \"Shop\".", named: named)
        end
        creates = preview.steps.any? { |step| step["name"] == "create_product" && step["status"] == "planned" }
        return refuse("not_a_creation", "The last dry run would not create it. Read the shop again.") unless preview.action == "create" && creates

        open = preview.steps_after_readings.reject { |step| step["status"] == "planned" }
        return refuse("step_not_planned", "The last check of the shop was incomplete. Press \"Read the shop (dry run)\".") if open.any?

        alike, lacking = preview.notes.reject { |problem| NOTES_THAT_PASS.include?(problem["code"]) }.partition { |problem| problem["code"] == STUDIO_ALIKE }
        if lacking.any?
          named = Automation.in_words(lacking + alike)
          return refuse("draft_would_lack", "The draft would not be complete: #{named}. Look at it and push it yourself.", named: named)
        end

        refuse(STUDIO_ALIKE, PlainWords::Pushes.call(alike).sole.sentences.join(" ")) if alike.any?
      end

      # A product that waited out its days and is a person's since: it had a
      # wait for 14 days, is not in the shop, and no person marked the
      # product itself as main. Whether its franchise is main now plays no
      # part, nor whether the rule holds at the moment.
      def waited_out?(prepared)
        prepared.shop_product.nil? && prepared.standing != Imports::Standing::MAIN && prepared.draft_wait&.over?(now) == true
      end

      # The distance of side products (#121), after every other reason. A
      # main product is never held; a side product waits while the gate is
      # closed.
      def distance_refusal(prepared, gate)
        standing = Imports::Standing.of(prepared)
        return nil if standing.main?

        gate ||= Spacing.new(now: now).gate
        refuse(DISTANCE, distance(gate, prepared, standing)) unless gate.open?
      end

      # What is the matter, then what to do (#118), and what else is open:
      # the product stays on its list with that reason too.
      def waited_out(prepared, preview, known, last: true)
        since = prepared.draft_wait.waiting_since.in_time_zone(FeedSettings.business_time_zone).strftime("%-d %B")
        other = other_refusal(prepared, preview, known, last: last)
        "Waited #{Spacing::WAIT_LIMIT.in_days.to_i} days for its turn, since #{since}. The scheduled run no longer creates it, also if its franchise is sorted as main. " \
          "Push it yourself, exclude it, or mark this product itself as a main product.#{" Something else is open too: #{other.detail}" if other}"
      end

      # Only what is true (#121, review): what was created is said as
      # created, an attempt nobody knows the outcome of as that, and a
      # product in line as in line.
      def distance(gate, prepared, standing)
        rule = "after #{Spacing::MAINS_BETWEEN} main products, or a day after the last side one"
        matter = if gate.ahead?
          "It is a side product, and another side product is ahead of it in line: the scheduled run creates that one first, and this one #{rule}."
        else
          "It is a side product, and #{last_side(gate)}. Since then #{were_created(gate.mains_created)}#{in_line(gate.mains_ahead)}. The scheduled run creates it #{rule}."
        end
        "Waits its turn. #{matter} Push it yourself to send it now.#{unsaid(prepared, standing)}"
      end

      def last_side(gate)
        return "the last side product went out #{ago(gate.last_side_at)} ago" unless gate.attempt?

        "the scheduled run set out to create a side product #{ago(gate.last_side_at)} ago and nobody knows what came of it, so it counts as gone out"
      end

      def were_created(number)
        return "no main product was created" if number.zero?

        number == 1 ? "1 main product was created" : "#{number} main products were created"
      end

      def in_line(number)
        return "" if number.zero?

        number == 1 ? ", and 1 main product is ahead of it in line" : ", and #{number} main products are ahead of it in line"
      end

      # Where nobody said that the product is a side product, the sentence
      # says why it counts as one, and where that is settled.
      def unsaid(prepared, standing)
        case standing.basis
        when "not_sorted" then " It counts as a side product because nobody sorted its franchise \"#{prepared.franchise.name}\" yet: sort it on the page \"Franchises\"."
        when "no_franchise" then " It counts as a side product because it has no franchise: choose one on its page."
        else ""
        end
      end

      def ago(time)
        minutes = [ ((now - time) / 60).floor, 1 ].max
        minutes < 60 ? counted(minutes, "minute") : counted(minutes / 60, "hour")
      end

      def counted(number, word) = "#{number} #{number == 1 ? word : word.pluralize}"

      def own?(preview) = Automation.scheduled?(preview) && preview.created_at >= now - Drafts::FRESH
      def now = @now.respond_to?(:call) ? @now.call : @now
    end
  end
end
