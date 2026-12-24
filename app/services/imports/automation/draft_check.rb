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
    class DraftCheck
      Refusal = Data.define(:code, :detail)

      # The refusals, in the order they are asked; the first that holds is
      # the reason.
      CODES = %w[
        not_ready old_at_first_sight in_shop attempted person_at person_write_failed successor_open variant_values_from_model
        no_dry_run dry_run_blocked not_a_creation step_not_planned draft_would_lack preparation_due
      ].freeze
      # What #candidates leaves out, never counted as waiting and no filter.
      # They are asked again under the lock: the run's own dry run may read
      # the listing again, which may date its first picture (#114).
      NO_CANDIDATE = %w[not_ready old_at_first_sight].freeze
      # What each reason says, in a few words, on the pages that count them.
      LABELS = {
        "would_create" => "would be created", "in_shop" => "the shop has it", "attempted" => "attempted before",
        "person_at" => "a person is at it", "person_write_failed" => "a person's write failed", "successor_open" => "a successor is proposed", "preparation_due" => "its preparation is due",
        "variant_values_from_model" => "a model named a variant's value", "no_dry_run" => "no dry run", "dry_run_blocked" => "its dry run is blocked",
        "not_a_creation" => "its dry run would not create", "step_not_planned" => "a step could not be planned", "draft_would_lack" => "the draft would lack something"
      }.freeze
      # Only for the writer: the dry run is not the run's own and fresh.
      NOT_OWN = "not_own_dry_run".freeze

      # The notes of a dry run that a draft may be created with (owner,
      # 2026-12-15, #28): an allow-list, so that a note added later waits
      # until somebody decided about it. Do not add a code without the
      # owner's word (AGENTS.md).
      NOTES_THAT_PASS = %w[selling_plan_through_seal other_statue_in_shop].freeze
      # Every other note Shopify::ProductPlan, Shopify::Completion and
      # Shopify::Push know of: the draft would lack something, it would not
      # get its instalment plan by itself, a write would be refused, an entry
      # of the shop would be created (decision E), a new listing is sold
      # out, the shop has another product beside the linked one that may be
      # this statue (similar_beside_link, #104), or a note only a write or a
      # run of another kind makes. Each holds the product back for a person.
      NOTES_THAT_WAIT = %w[
        translation_missing metafield_undefined metafield_type metafield_choice product_type_open warehouse_location_open
        selling_plan_group_missing selling_plan_by_hand scopes_missing studio_to_create starting_stock_zero
        variant_not_in_shop own_sku_replaced assumption_not_added image_failed images_processing
        still_missing differs_after_write stock_not_recorded already_active channels_pending similar_beside_link
      ].freeze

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

        ready = PreparedProduct.in_state("ready").where(hold: nil, eligibility: "eligible").where.not(id: ShopProduct.select(:prepared_product_id))
        Admin::ShopLinks.prepared(ready, "would_create")
                        .joins("JOIN prepared_product_sources primary_sources ON primary_sources.prepared_product_id = prepared_products.id " \
                               "AND primary_sources.role = 'primary'")
                        .joins("JOIN products primary_listings ON primary_listings.id = primary_sources.product_id")
                        .where("primary_listings.first_seen_at >= ?", @since.in_time_zone(FeedSettings.business_time_zone))
                        .where("primary_listings.id IN (?)", Product.new_at_first_sight.select(:id))
                        .order(Arel.sql("primary_listings.first_seen_at DESC"), "prepared_products.id")
      end

      # Why the scheduled run does not create the product now, or nil.
      # preview: the product's latest push, which the run's own dry run
      # replaces where it is not the run's and fresh (#write_refusal).
      def refusal(prepared, preview)
        return refuse("not_ready", "The product is not ready, is held, or is not eligible.") if !prepared.ready? || prepared.held? || prepared.eligibility != "eligible"
        return refuse("old_at_first_sight", "Its listing was old when the app first saw it: creating it is a person's push.") if prepared.supplier_product&.old_at_first_sight?
        return refuse("in_shop", "The shop has the product: completing it is a person's push.") if prepared.shop_product
        return refuse("attempted", "The scheduled run set out to create it before: a second attempt is a person's push.") if attempted?(prepared)
        return refuse("person_at", "A person is at the product.") if Automation.person_at?(prepared, now: now)
        return refuse("person_write_failed", "A person's write of it failed: it is theirs to settle.") if person_write_failed?(prepared)
        return refuse("successor_open", "A successor listing is proposed for it: a person decides first.") if successor_open?(prepared)
        return refuse("variant_values_from_model", "A model named an edition or a colour of a variant (IMPORT_AUTOMATION_MODEL_VARIANTS is off).") if model_values?(prepared)
        return refuse("no_dry_run", "It has no dry run.") unless preview&.dry_run?

        dry_run_refusal(preview) || preparation_refusal(prepared)
      end

      # The same, for the write itself: and its dry run is the run's own
      # and at most Drafts::FRESH old.
      def write_refusal(prepared, preview)
        refusal(prepared, preview) || (refuse(NOT_OWN, "The dry run is not the scheduled run's own, or is older than #{Drafts::FRESH.in_minutes.to_i} minutes.") unless own?(preview))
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

      # [[candidate ID, its refusal or nil]], in the order of the candidates.
      def verdicts
        ids = candidates.pluck(:id)
        loaded = PreparedProduct.where(id: ids).includes(:shop_product, :variants, :supplier_product).index_by(&:id)
        latest = ShopPush.latest_of(ShopPush.where(prepared_product_id: ids)).index_by(&:prepared_product_id)
        ids.filter_map { |id| [ id, refusal(loaded[id], latest[id]) ] if loaded[id] }
      end

      private

      def refuse(code, detail) = Refusal.new(code: code, detail: detail)

      def attempted?(prepared) = ScheduledDraft.exists?(prepared_product_id: prepared.id)

      # A write of a person that failed, and nothing links the product: what
      # it left in the shop is the person's to settle.
      def person_write_failed?(prepared)
        prepared.shop_pushes.written.where(status: "failed").where.not(started_by: BY).exists?
      end

      # A step whose result is sent with the creating write, where a run
      # would execute it now (Imports::Pipeline::CREATED_WITH: the lines of
      # the letters, #117): the run prepares the product first. Asked last,
      # of the products nothing else holds back: it reads the step's input.
      # A dry run made while the step is due is blocked for the same
      # (Shopify::Push); this holds where the step became due after it.
      # The content review is asked about in the same way (#120): a later
      # step of the same run may have found a picture that is not the
      # reviewed file, and the optional one leaves the product ready.
      def preparation_refusal(prepared)
        step = Imports::Pipeline.new(prepared, now: now).due_for_creation or return nil
        refuse("preparation_due", "The step \"#{step}\" of its preparation is due: the run prepares it first, and creates no product without what the step writes.")
      end

      def successor_open?(prepared)
        SuccessorCandidate.open.where(prepared_product_id: prepared.id).or(SuccessorCandidate.open.where(successor_id: prepared.id)).exists?
      end

      # A value a person set has the origin "manual" and passes; one code
      # read itself is "derived" or "supplier".
      def model_values?(prepared)
        return false if FeedSettings.import_automation_model_variants?

        prepared.active_variants.any? { |variant| variant.origin_of("edition") == "model" || variant.origin_of("color") == "model" }
      end

      def dry_run_refusal(preview)
        unless preview.planned?
          return refuse("dry_run_blocked", "Its dry run found something in the way: #{preview.blockers.map { |problem| problem['code'] }.uniq.join(', ').presence || 'unknown'}.")
        end
        creates = preview.steps.any? { |step| step["name"] == "create_product" && step["status"] == "planned" }
        return refuse("not_a_creation", "Its dry run would not create the product.") unless preview.action == "create" && creates

        open = preview.steps_after_readings.reject { |step| step["status"] == "planned" }
        return refuse("step_not_planned", "Its dry run could not plan #{open.map { |step| "#{step['name']} (#{step['status']})" }.join(', ')}.") if open.any?

        lacking = preview.notes.map { |problem| problem["code"] }.uniq - NOTES_THAT_PASS
        refuse("draft_would_lack", "Its dry run notes #{lacking.join(', ')}: a person looks first.") if lacking.any?
      end

      def own?(preview) = Automation.scheduled?(preview) && preview.created_at >= now - Drafts::FRESH
      def now = @now.respond_to?(:call) ? @now.call : @now
    end
  end
end
