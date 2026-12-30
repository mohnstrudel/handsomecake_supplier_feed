module Imports
  module Automation
    # The dry runs of a scheduled run (docs/IMPORT.md, "The scheduled run"):
    # what a push would do now, for the ready products whose latest dry run
    # is missing or out of date. The same path as a person's preview:
    # Shopify::Push without a write, recorded in shop_pushes, with the
    # schedule as who (BY). The clients it builds read only; nothing here
    # writes to the shop or to Seal. In the stage drafts, Drafts creates the
    # products whose dry run would create, each on a dry run of this run
    # (make_for); where the owner released the stock, Maintenances writes it,
    # each on a maintenance dry run of this run (maintenance_for). Both write
    # through Writer, which builds its own clients.
    #
    # A dry run is due for a ready product nobody holds when the product's
    # latest push is not a dry run, is a maintenance run or an activation
    # (neither says what a push would do), is older than
    # IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS, is older than the product's last
    # preparation, change or decision, or did not get to read the product
    # (NOT_READ). Products without a dry run first, then the oldest; at most
    # the run's limit.
    #
    # A person comes first. Under the product's lock, so that neither can
    # come between the check and the dry run, a product is left alone when a
    # person asked for a dry run or a write that is waiting, a person's push
    # is younger than Shopify::Preview::MAX_AGE (a preview that may be being
    # confirmed: a later push would make it unconfirmable), or a person
    # queued a preparation. A person's write never rests on a dry run of the
    # schedule, and the schedule's write rests on nothing else
    # (Shopify::Preview).
    #
    # The run makes no dry run without the shop's credentials, nor one that
    # needs Seal without Seal's. The first request is one query that says
    # whether the shop answers at all; the references are read before they
    # could become too old for a plan during the run, once
    # (Shopify::ReferenceReading), and the dry runs do not read them again
    # (NO_REFERENCE_READING). A refusal, a throttle the client could not
    # wait out, or an answer it could not use ends the dry runs of the run
    # (shop_stop); the preparation is done by then.
    #
    # A dry run of a product it would create reads the supplier's listing
    # again where its reading is too old for the starting stock, as a
    # person's does (Shopify::ListingReading), within the run's limit
    # (listings_read: at most IMPORT_AUTOMATION_LIMIT). Once the supplier
    # refused such a reading, or another synchronisation of it held its
    # lock, the run reads no further listing; the dry runs go on, and say
    # why the stock of the rest is undecided. A refill of the scheduled
    # stock run reads its listing within the same limit (read_for_refill).
    #
    # The shop's products are read by every dry run anew. Once such a reading
    # was not complete (ShopPush#shop_not_read?), the run notes it and reads
    # them no further (NOT_READ_AGAIN): it makes no further dry run of a
    # creation, a completion or an activation, which would all be blocked,
    # and they are due at the next run. The stock goes on: a maintenance run
    # lowers without that reading (#104).
    class DryRuns
      # refused: the supplier refused a reading of a listing.
      Result = Data.define(:stop, :out_of_time, :refused) do
        # A stop that means a host refused or failed, not a setting that is missing.
        def blocked? = STOPS_THAT_BLOCK.include?(stop) || refused
      end
      STOPS_THAT_BLOCK = %w[shop_refused shop_throttled shop_unreadable seal_failed].freeze
      # A dry run blocked for one of these did not read the shop's product.
      NOT_READ = %w[product_busy references_missing references_outdated shop_not_read].freeze
      # What a dry run says of the shop's products after a reading of the
      # run that was not complete.
      NOT_READ_AGAIN = "The shop's products were not read completely earlier in this run, and a run reads them no further after that: the next run does.".freeze
      # What a dry run says where the run read no further listing for it.
      NO_FURTHER_READING = {
        "reading_refused" => "The scheduled run reads no further listing in this run: the supplier refused a reading.",
        "reading_busy" => "The scheduled run reads no further listing in this run: another synchronisation of the supplier was running. " \
                          "The next run reads it, or a dry run a person asks for.",
        "reading_limit" => "The scheduled run read as many listings as it may in one run (IMPORT_AUTOMATION_LIMIT): the next run reads it, " \
                           "or a dry run a person asks for."
      }.freeze
      # What a dry run says where the shop's references became too old
      # during the run: it reads them once, before its dry runs.
      NO_REFERENCE_READING = "The scheduled run reads them once, before its dry runs, and not again in the same run: the next run reads them, " \
                             "or a dry run a person asks for.".freeze

      # The client that is handed to the push: it notes the first error a
      # request of the run's ended in, which is how a refusal of the shop is
      # told from a problem of one product. An error of the list of the shop's
      # products alone (Shopify::Catalogue::FAILURES) is kept apart: the
      # stock goes on without that list. One of the list of warehouse locations
      # alone (Shopify::WarehousePlace) is told by its caller and ends nothing. unread: the run knows already that
      # it is not read completely, and it is not asked for again.
      class Watch < SimpleDelegator
        attr_reader :error, :products_error
        attr_accessor :unread

        def initialize(client, unread: false)
          super(client)
          @unread = unread
        end

        def query(document, *rest)
          products = document == Shopify::Catalogue::QUERY
          raise Shopify::NotReadError, NOT_READ_AGAIN if products && unread

          __getobj__.query(document, *rest)
        rescue Shopify::NotReadError
          raise
        rescue Shopify::Error => e
          apart = Shopify::Catalogue::FAILURES.any? { |failure| e.is_a?(failure) }
          if products && apart
            @products_error ||= e
          elsif !(apart && document == Shopify::WarehousePlace::QUERY)
            @error ||= e
          end
          raise
        end
      end

      # reader: what reads a listing again (Shopify::Push's supplier_reader, the synchronisation).
      # stage_off: whether the stage was switched off since the run started, asked before each dry run.
      def initialize(run:, now:, over_time:, stage_off: -> { false }, client: Shopify::Client.new, seal: Seal::Client.new, reader: Shopify::Maintenance.method(:read_listings),
                     after: FeedSettings.import_automation_dry_run_after_hours.hours,
                     margin: FeedSettings.import_automation_max_runtime_seconds.seconds)
        @run = run
        @now = now
        @over_time = over_time
        @stage_off = stage_off
        @client = client
        @seal = seal
        @reader = reader
        @after = after
        @margin = margin
        @handled = 0
      end

      def call
        due = due_ids
        return Result.new(stop: nil, out_of_time: false, refused: false) if due.empty?

        # A refusal the stock run met already (shop_failed) ends them before the first.
        work(due.first(@run.batch_limit)) if ready? && !@stop && !products_unread?
        @run.bump(:dry_runs_waiting, due.size - @handled)
        Result.new(stop: @stop, out_of_time: @out_of_time == true, refused: @reading_stop == "reading_refused")
      end

      # Why the dry runs stopped (SHOP_STOPS), or nil.
      def stop = @stop

      # Whether the supplier refused a listing's reading in this run: nothing
      # further is written in it either (AGENTS.md, rule 7).
      def reading_refused? = @reading_stop == "reading_refused"

      # Whether a host refused or failed, so far: what makes the run blocked.
      def blocked? = STOPS_THAT_BLOCK.include?(@stop) || @reading_stop == "reading_refused"

      # Whether dry runs can be made: the shop's credentials are there, it
      # answers, and its references are fresh enough. Asked once a run.
      def ready?
        return @ready unless @ready.nil?

        @ready = if @client.configured?
          @watch = Watch.new(@client)
          shop_answers? && references_read?
        else
          stop_dry_runs("shop_not_configured", "No dry run was made: #{SHOP_STOPS['shop_not_configured']}. The ready products wait for one.")
          false
        end
      end

      # One dry run of a product, now, with the checks of the run's own (a
      # person first, still ready and not held, Seal where it is needed),
      # under the product's lock: the dry run a draft of this run rests on
      # (Drafts). It counts as the run's dry runs do and reads a listing
      # within the run's limit; it is no part of the due list. Returns the
      # ShopPush, or nil where none was made.
      def make_for(prepared)
        return nil if @stop || products_unread? || !ready?

        made = dry_run(prepared)
        made if made.is_a?(ShopPush)
      end

      # The client the run reads the shop with, once it is ready?: the
      # scheduled stock run reads the levels with it (Stock::Reconciliation).
      def reading_client = (@watch if ready?)

      # A refusal, a throttle or an unusable answer the run met reading the
      # shop outside a dry run (the stock levels, Maintenances): the run
      # sends the shop nothing further, as after one in a dry run. No dry
      # run follows, and so no draft.
      def shop_failed(error)
        code = code_of(error)
        stop_dry_runs(code, "No further request was sent to the shop: #{SHOP_STOPS[code]} (#{error.class.name}). The dry runs wait for the next run.", error)
      end

      # A maintenance dry run of the stock and "Released in China" (values: false), the dry
      # run a stock write of this run rests on (Maintenances). reading: may
      # it read the supplier's listing behind a refill again (read_for_refill);
      # false for a product the rule lowers, which asks the supplier nothing.
      # The caller holds the product's lock and has checked that nobody is at
      # it. Returns the ShopPush, or nil where none was made.
      def maintenance_for(prepared, reading:)
        maintenance(prepared, values: false, reader: reading ? method(:read_for_refill) : Writer::NO_LISTING)
      end

      # A dry run of the prices, the cost, the discounts and a warehouse
      # location a person set, which leaves the stock and asks the supplier
      # nothing: what a write of the prices of this run rests on (Prices).
      # ends_alone: it ends discounts and does nothing else. The
      # caller holds the product's lock and has checked that nobody is at it.
      # Returns the ShopPush, or nil where none was made.
      def prices_for(prepared, ends_alone: false)
        maintenance(prepared, values: ends_alone ? Shopify::Maintenance::ENDS_ALONE : Shopify::Maintenance::BY_ITSELF, reader: Writer::NO_LISTING)
      end

      # Whether a dry run of this run did not read the shop's products
      # completely: what needs a plan waits for the next run.
      def shop_unread? = products_unread?

      # An activation dry run (Shopify::Push with activate), the dry run an
      # activation of this run rests on (Activations): it reads the shop's
      # product and asks the supplier and Seal nothing. The caller holds the
      # product's lock and has checked that it waits for nothing
      # (ActivationCheck). Returns the ShopPush, or nil where none was made.
      def activation_for(prepared)
        return nil if @stop || products_unread? || !ready?

        push = Shopify::Push.new(by: BY, client: @watch, seal: @seal, now: @now, activate: true, supplier_reader: Writer::NO_LISTING,
                                 may_read: ->(_ids) { Writer::NO_READING }, may_read_references: -> { NO_REFERENCE_READING }).call(prepared)
        error = @watch.error || @watch.products_error
        stop_at(error) if error
        products_read(push)
        push
      rescue Imports::Busy
        nil
      end

      # Reads the listings behind refills again, through the run's reader
      # (the synchronisation), as a dry run of a creation reads them for a
      # starting stock: within the run's limit of listings (listings_read),
      # none of a supplier that is switched off or refused its latest
      # synchronisation, and none further after a reading was refused or
      # found another synchronisation's lock held. A listing it does not
      # read leaves the refill waiting (refill_waits). Returns the SyncRuns.
      def read_for_refill(ids)
        ids = Array(ids)
        held = Product.where(id: ids).includes(:supplier).group_by(&:supplier).select { |supplier, _| Shopify::ListingReading.held_back(supplier) }.values.flatten
        if held.any? && !@run.noted?("reading_held_back")
          @run.note("reading_held_back", "No listing was read again: the supplier refused its last synchronisation, and no push asks it again until a synchronisation goes through.")
        end
        ids -= held.map(&:id)
        return [] if ids.empty? || may_read(ids)

        @run.bump(:listings_read, ids.size)
        runs = Array(@reader.call(ids)).grep(SyncRun)
        if (refusal = runs.filter_map(&:refusal).first)
          stop_reading("reading_refused", "The supplier refused the reading of a listing for a refill (#{refusal['status'] ? "HTTP #{refusal['status']}" : refusal['type'] || 'blocked'}): " \
                                          "the run reads no further listing, and no push asks the supplier again until a synchronisation goes through.")
        elsif runs.any? { |run| run.status == "skipped" }
          stop_reading("reading_busy", "Another synchronisation of the supplier was running: the run reads no further listing for a refill. The next run reads them.")
        end
        runs
      end

      # The IDs of the ready products whose dry run is due, in the order to
      # make them. Two kinds of side products do not stand in the way of
      # the others (#121): one that waited out its days gets no dry run from
      # the run any more (it is a person's, and their button makes one), and
      # one the run passed over for the distance comes after every other
      # product, so that its daily dry run never costs a changed product its
      # place within the run's limit.
      def due_ids
        changed = PreparedProduct.where(state: "ready", hold: nil).where.not(id: DraftCheck.waited_out(@now.call).select(:id)).pluck(:id, :updated_at).to_h
        return [] if changed.empty?

        ids = changed.keys
        passed_over = passed_over_among(ids)
        latest = ShopPush.latest_of(ShopPush.where(prepared_product_id: ids)).select(:id, :prepared_product_id, :dry_run, :action, :created_at, :problems).index_by(&:prepared_product_id)
        prepared = ImportStep.where(prepared_product_id: ids).group(:prepared_product_id).maximum(:finished_at)
        decided = ImportDecision.where(prepared_product_id: ids).group(:prepared_product_id).maximum(:created_at)
        ids.select { |id| due?(latest[id], [ changed[id], prepared[id], decided[id] ].compact.max) }
           .sort_by { |id| [ passed_over.include?(id) ? 1 : 0, latest[id] ? 1 : 0, latest[id]&.created_at || Time.at(0), id ] }
      end

      private

      # A maintenance dry run, with what it is told of the values.
      def maintenance(prepared, values:, reader:)
        return nil if @stop || !ready?

        push = Shopify::Push.new(by: BY, client: @watch, seal: @seal, now: @now, maintain: true, values: values, supplier_reader: reader,
                                 may_read_references: -> { NO_REFERENCE_READING }).call(prepared)
        # What failed of the list of the shop's products alone does not end the stock, nor the end of a discount.
        stop_at(@watch.error) if @watch.error
        products_read(push)
        push
      rescue Imports::Busy
        nil
      end

      # The side products among them that the run passed over for the
      # distance and that are not in the shop: they have a wait, and count
      # as side now (Imports::Standing).
      def passed_over_among(ids)
        PreparedProduct.where(id: ids).where(id: DraftWait.select(:prepared_product_id)).where.not(id: ShopProduct.select(:prepared_product_id))
                       .includes(:franchise).select { |prepared| Imports::Standing.of(prepared).side? }.to_set(&:id)
      end

      def due?(latest, changed_at)
        return true if latest.nil? || !latest.dry_run? || latest.maintenance? || latest.activation?
        return true if latest.blockers.any? { |problem| NOT_READ.include?(problem["code"]) }

        latest.created_at < @now.call - @after || latest.created_at < changed_at
      end

      def work(ids)
        loaded = PreparedProduct.where(id: ids).index_by(&:id)
        ids.filter_map { |id| loaded[id] }.each do |prepared|
          break if @stage_off.call
          if @over_time.call
            @out_of_time = true
            @run.note("time_box", TIME_BOX) unless @run.noted?("time_box")
            break
          end
          make(prepared)
          @run.save!
          break if @stop || products_unread?
        end
      end

      def make(prepared)
        case dry_run(prepared)
        when :left then left
        # Without Seal the product waits for a dry run.
        when :seal then nil
        # A dry run, or it changed since it was selected: nothing is due for it.
        else @handled += 1
        end
      end

      # The push takes the product's lock again, which the same session may:
      # the checks and the dry run are one piece. Returns the ShopPush, or
      # why none was made: :left, :changed, :seal.
      def dry_run(prepared)
        Imports::Lock.with_prepared_product(prepared) do |acquired|
          next :left if !acquired || person_first?(prepared.reload)
          next :changed if !prepared.ready? || prepared.held?
          next :seal if needs_seal?(prepared)

          push = Shopify::Push.new(by: BY, client: @watch, seal: @seal, now: @now, supplier_reader: @reader, may_read: method(:may_read),
                                   may_read_references: -> { NO_REFERENCE_READING }).call(prepared)
          count(push)
          push
        end
      rescue Imports::Busy
        :left
      end

      def left
        @handled += 1
        @run.bump(:dry_runs_left)
      end

      # A person's dry run or write that is waiting, a person's push that may
      # be about to be confirmed, a preparation a person queued.
      def person_first?(prepared) = Automation.person_at?(prepared, now: @now.call)

      # The instalment plan of a pre-order belongs to Seal: without Seal's
      # credentials such a dry run would say less than a write needs.
      # The plan is built from the database here, without a request.
      def needs_seal?(prepared)
        return false if @seal.configured?
        return false unless Shopify::ProductPlan.call(prepared, now: @now.call).selling_plan&.dig("via") == "seal"

        unless @run.noted?("seal_not_configured")
          @run.note("seal_not_configured", "Products whose instalment plan belongs to Seal got no dry run: Seal is not configured (SEAL_API_TOKEN). They wait for one.")
        end
        true
      end

      def count(push)
        @run.bump(outcome(push))
        listings_read(push)
        if (error = @watch.error || @watch.products_error)
          stop_at(error)
        elsif push.steps.any? { |step| step["name"] == "selling_plan" && step["status"] == "failed" }
          stop_dry_runs("seal_failed", "The dry runs stopped: #{SHOP_STOPS['seal_failed']}. The rest wait for the next run.")
        end
        products_read(push)
      end

      # --- the shop's products ------------------------------------------------------

      # Whether a dry run of this run did not read the shop's products completely.
      def products_unread? = @watch&.unread == true

      # Notes, once, that a dry run did not read them completely, and keeps
      # the run from reading them again.
      def products_read(push)
        return if products_unread? || !push.shop_not_read?

        @watch.unread = true
        why = push.steps.detect { |step| step["name"] == Shopify::Catalogue::STEP }.dig("errors", 0, "message")
        @run.note("shop_not_read", "#{why} The run read them no further: what that keeps from being created, completed or activated waits for the " \
                                   "next run, and of the stock only the refills do.")
        EventLog.warn("import.automation_shop_not_read", run: @run.id, prepared_product: push.prepared_product_id)
      end

      # --- the supplier's listings --------------------------------------------------

      # Whether the dry run of a product may read these listings again: a
      # sentence why not, or nil. None after the supplier refused a reading
      # or another synchronisation held its lock, and no more than the
      # run's limit (Shopify::ListingReading, may_read).
      def may_read(ids)
        return NO_FURTHER_READING.fetch(@reading_stop) if @reading_stop
        return nil if @run.number(:listings_read) + ids.size <= @run.batch_limit

        unless @run.noted?("reading_limit")
          @run.note("reading_limit", "The dry runs read as many listings again as a run may (IMPORT_AUTOMATION_LIMIT, #{@run.batch_limit}): the rest wait for the next run.")
        end
        NO_FURTHER_READING.fetch("reading_limit")
      end

      # What the dry run's reading of listings came to (the step
      # Shopify::ListingReading::STEP): counted, and the end of the
      # readings where the supplier refused or was busy.
      def listings_read(push)
        step = push.steps.detect { |entry| entry["name"] == Shopify::ListingReading::STEP } or return
        listings = Array(step.dig("about", "listings"))
        @run.bump(:listings_read, listings.count { |listing| listing["asked"] })
        return if @reading_stop

        outcomes = listings.map { |listing| listing["outcome"] }
        if outcomes.include?("refused")
          refusal = SyncRun.where(id: step.dig("about", "sync_runs")).filter_map(&:refusal).first.to_h
          stop_reading("reading_refused", "The supplier refused the reading of a listing (#{refusal['status'] ? "HTTP #{refusal['status']}" : refusal['type'] || 'blocked'}): " \
                                          "the dry runs read no further listing in this run, and no push asks the supplier again until a synchronisation goes through.")
        elsif outcomes.include?("lock_held")
          stop_reading("reading_busy", "Another synchronisation of the supplier was running: the dry runs read no further listing in this run. The next run reads them.")
        elsif outcomes.include?("supplier_refused") && !@run.noted?("reading_held_back")
          @run.note("reading_held_back", "No listing was read again: the supplier refused its last synchronisation, and no push asks it again until a synchronisation goes through.")
        end
      end

      def stop_reading(code, detail)
        @reading_stop ||= code
        @run.note(code, detail)
        EventLog.public_send(code == "reading_refused" ? :warn : :info, "import.automation_reading_stopped", run: @run.id, code: code)
      end

      # What a push would do, as the admin interface counts it (Admin::ShopLinks).
      def outcome(push)
        return :dry_runs_blocked unless push.planned?
        return :dry_runs_nothing unless Shopify::Preview.sends?(push)

        push.action == "create" ? :dry_runs_create : :dry_runs_complete
      end

      # One query, before anything is recorded for a product: whether the shop answers.
      def shop_answers?
        @watch.query(Shopify::Mutations::GRANTED_SCOPES)
        true
      rescue Shopify::Error => e
        stop_dry_runs(code_of(e), "No dry run was made: #{SHOP_STOPS[code_of(e)]} (#{e.class.name}). They wait for the next run.", e)
        false
      end

      # A plan refuses references older than Shopify::ProductPlan::MAX_AGE;
      # they are read again before they could become that during the run,
      # the way a push reads them. What is not the shop's answer (the
      # database) fails the run, as before.
      def references_read?
        now = @now.call
        return true unless Shopify::ReferenceReading.due?(now: now, margin: @margin)

        reading = Shopify::ReferenceReading.new(client: @watch, now: now).call
        raise reading.error if reading.code == "broke"

        if reading.read?
          @run.note("references_read", "The shop's references were read: a plan needs them younger than #{Shopify::ProductPlan::MAX_AGE.in_hours.to_i} hours.")
          return true
        end

        code = code_of(reading.error)
        stop_dry_runs(code, "No dry run was made: the shop's references could not be read, #{SHOP_STOPS[code]} (#{reading.error.class.name}). What was stored is unchanged.", reading.error)
        false
      end

      def stop_at(error)
        stop_dry_runs(code_of(error), "The dry runs stopped: #{SHOP_STOPS[code_of(error)]} (#{error.class.name}). The rest wait for the next run.", error)
      end

      def stop_dry_runs(code, detail, error = nil)
        @stop = code
        @run.shop_stop = code
        @run.note(code, detail)
        EventLog.public_send(STOPS_THAT_BLOCK.include?(code) ? :warn : :info, "import.automation_dry_runs_stopped", run: @run.id, code: code, error: error&.class&.name)
      end

      def code_of(error)
        case error
        when Shopify::NotConfiguredError then "shop_not_configured"
        when Shopify::AuthenticationError, Shopify::AccessDeniedError then "shop_refused"
        when Shopify::ThrottledError then "shop_throttled"
        else "shop_unreadable"
        end
      end
    end
  end
end
