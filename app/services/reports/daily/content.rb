module Reports
  module Daily
    # What the daily report shows (docs/IMPORT.md, "The daily report"):
    # what happened in its period, [period_start, period_end), and how things
    # stand when it is built. One Hash that survives JSON: string keys, money
    # as decimal strings, times as ISO 8601 in UTC, "version" => VERSION. It
    # is stored with the report, and the mail is rendered from it alone.
    #
    #   Reports::Daily::Content.new(period_start: 1.day.ago, period_end: Time.current).call
    #
    # It reads the database and nothing else: it asks no model, the shop,
    # Seal or the supplier, builds no client and writes no row. The numbers
    # come from the readers the admin interface uses (Admin::ShopLinks,
    # Admin::ShopNumbers, Stock::Status, Ai::Budget,
    # Imports::Automation::Selection, Imports::Automation::DraftCheck,
    # Imports::Automation::MaintenanceCheck, Imports::Automation::ActivationCheck),
    # counted no second way. Nothing is
    # filled in: a value that is not known is nil, and a list holds the
    # first rows and how many there are.
    #
    # It holds codes, counts, titles and the sentences the application
    # stored, never an address, a credential, the variables of a push or a
    # supplier's description. A product's image is its first approved one,
    # at the supplier's https URL, and an excluded product has none.
    class Content
      # 2: problems.daily_jobs, the daily run's unfinished jobs (#31).
      # 3: "joined_listings", and "successors" under "waiting" (#20).
      # 4: "titles" on each item of "successors" (#68).
      # 5: "scheduled_drafts", the drafts of the scheduled run's stage 2 (#28).
      # 6: "settings", the changes of owner switches (#76).
      # 7: "scheduled_stock", the stock the scheduled run keeps by itself (#30).
      # 8: "scheduled_activations", the activations of the stage activate (#29).
      # 9: "listings_old_at_first_sight", how many of "listings_first_seen" were older at the supplier (#114).
      # 10: problems.not_found_held, the suppliers of which many listings behind the stock answered "not found" at once (#110).
      # 11: "side_products", the distance of side products: how many wait their turn, which waited out, the franchises not sorted (#121).
      # 12: missing_metadata.option_words, the option words the shop has no entry for that came up in a fifth listing (#99).
      # 13: stock.counts.raised_elsewhere, the variants with more in the shop than the import last wrote; dropped, those not paired with their open listing any more; unanswered, those whose last write got no answer yet (#51).
      # 14: scheduled_stock.places, the products the scheduled run set to "Released in China" because their goods arrived (#168).
      # 15: "missing" on a new product's "shop", whose product the shop no longer had when it was last read (#171).
      # 16: goods in stock are no longer listed under "instalment_plan" (#22).
      # 17: "scheduled_prices", the prices and discounts the scheduled run writes by itself (#30, part 2).
      VERSION = 17
      # From how many listings on the report names an option word.
      OPTION_WORD_LISTINGS = 5
      # A draft that becomes due within this time after the report is named
      # with its hour, so that a person can pause it: the next report.
      NEXT_REPORT = 1.day
      # The most rows a list holds: the new products, and every other list.
      NEW_PRODUCTS = 50
      LIST = 30
      # A stored sentence or a title is cut to this length.
      TEXT = 200
      # The problems of a push that say what the shop's product lacks, or
      # would lack (Shopify::ProductPlan).
      METADATA = %w[
        franchise_not_in_shop scale_not_in_shop edition_not_in_shop color_not_in_shop warehouse_location_not_in_shop
        studio_missing product_category_missing metafield_undefined metafield_type metafield_choice translation_missing
        warehouse_location_open product_type_open
      ].freeze
      # Scheduled runs and writes that ended with a problem.
      RUN_PROBLEMS = %w[failed blocked interrupted].freeze
      WRITE_PROBLEMS = %w[failed incomplete].freeze
      # The step of a push that puts the product into the instalment plan,
      # the outcomes that leave it open, and the notes of a plan that say so.
      SELLING_PLAN_OPEN = %w[planned skipped failed].freeze
      SELLING_PLAN_NOTES = %w[selling_plan_by_hand selling_plan_group_missing].freeze

      # Steps that wait for another step say nothing a person can act on
      # (bin/rails imports:status leaves them out too).
      WAITING_FOR_A_STEP = "blocked_reason LIKE 'waiting_for_%'".freeze
      METADATA_SQL = METADATA.map { |code| %(shop_pushes.problems @> '[{"code": "#{code}"}]') }.join(" OR ").freeze
      SELLING_PLAN_SQL = (
        SELLING_PLAN_OPEN.map { |status| %(shop_pushes.steps @> '[{"name": "selling_plan", "status": "#{status}"}]') } +
        SELLING_PLAN_NOTES.map { |code| %(shop_pushes.problems @> '[{"code": "#{code}"}]') }
      ).join(" OR ").freeze
      # Only the codes of a push's problems are read, or of those that block.
      PROBLEM_CODES = Arel.sql("jsonb_path_query_array(shop_pushes.problems, '$[*].code')")
      BLOCKER_CODES = Arel.sql("jsonb_path_query_array(shop_pushes.problems, '$[*] ? (@.blocks == true).code')")
      # Of the instalment plan's step, only its outcome and its sentence: the
      # message of a step that was skipped or failed, else its result.
      SELLING_PLAN_STATUS = Arel.sql(<<~SQL.squish)
        jsonb_path_query_first(shop_pushes.steps, '$[*] ? (@.name == "selling_plan").status') #>> '{}'
      SQL
      SELLING_PLAN_SENTENCE = Arel.sql(<<~SQL.squish)
        COALESCE(
          jsonb_path_query_first(shop_pushes.steps, '$[*] ? (@.name == "selling_plan").errors[0].message'),
          jsonb_path_query_first(shop_pushes.steps, '$[*] ? (@.name == "selling_plan").result')
        ) #>> '{}'
      SQL
      SELLING_PLAN_NOTES_FOUND = Arel.sql(<<~SQL.squish)
        jsonb_path_query_array(shop_pushes.problems, '$[*] ? (@.code == "selling_plan_by_hand" || @.code == "selling_plan_group_missing")')
      SQL

      def initialize(period_start:, period_end:)
        raise ArgumentError, "the period must end after it starts" unless period_start < period_end

        @start = period_start
        @end = period_end
        @period = period_start...period_end
        @zone = FeedSettings.business_time_zone
        @day = FeedSettings.business_day(period_end)
        @named = {}
      end

      # One set of settings for the whole report (FeedSettings.with_snapshot):
      # a value saved while it is built does not split it.
      def call = FeedSettings.with_snapshot { content }

      private

      def content
        {
          "version" => VERSION,
          "day" => @day.iso8601,
          "period" => { "start" => time(@start), "end" => time(@end) },
          "time_zone" => @zone.tzinfo.name,
          "header" => header,
          "new_products" => new_products,
          "joined_listings" => joined_listings,
          "numbers" => numbers,
          "problems" => problems,
          "review" => review,
          "missing_metadata" => missing_metadata,
          "waiting" => waiting,
          "instalment_plan" => instalment_plan,
          "stock" => stock,
          "model_work" => model_work,
          "scheduled_drafts" => scheduled_drafts,
          "side_products" => side_products,
          "scheduled_stock" => scheduled_stock,
          "scheduled_prices" => scheduled_prices,
          "scheduled_activations" => scheduled_activations,
          "settings" => settings
        }
      end

      # --- the sections -------------------------------------------------------------

      def header
        suppliers = Supplier.where(active: true).order(:name).map do |supplier|
          { "name" => supplier.name, "last_successful_sync_at" => time(supplier.last_successful_sync_at) }
        end
        { "stage" => FeedSettings.import_automation_stage, "suppliers" => suppliers }
      end

      # The listings the import took in during the period, newest first (owner's
      # open decision, #23: what the import took in, not only what the shop got).
      # A product the shop had, taken in for its stock alone, is none (#51).
      def new_products
        scope = PreparedProduct.prepared_for_shop.where(created_at: @period)
        products = scope.order(created_at: :desc, id: :desc).limit(NEW_PRODUCTS)
                        .select(:id, :state, :hold, :review_reasons, :exclusion_reasons, :created_at).includes(:shop_product, :variants).to_a
        ids = products.map(&:id)
        listings = listings(ids)
        load_names(ids, listings)
        images = PreparedImage.first_approved_urls(ids)
        verdicts = Admin::ShopLinks.dry_run_verdicts(ids)
        latest = ShopPush.latest_of(ShopPush.where(prepared_product_id: ids)).pluck(:prepared_product_id, BLOCKER_CODES).to_h
        states = ShopPush.latest_states(products.select(&:shop_product).map(&:id))
        blocked = blocked_reasons(ids)

        items = products.map do |prepared|
          verdict = verdicts[prepared.id]
          named(prepared.id).merge(
            "codes" => codes(prepared, blocked[prepared.id]),
            "image_url" => (https(images[prepared.id]) unless prepared.excluded?),
            "supplier_url" => https(listings.dig(prepared.id, 2)),
            "shop" => shop_entry(prepared.shop_product, states[prepared.id]),
            "dry_run" => { "verdict" => verdict, "blockers" => verdict == "dry_run_blocked" ? latest[prepared.id].to_a.uniq : [], "pushed" => latest.key?(prepared.id) },
            "variants" => prepared.active_variants.map { |variant| variant_entry(variant) }
          )
        end

        new_listings = Imports::Automation::Selection.new.new_listings
        {
          "items" => items, "total" => scope.count,
          "not_taken_in" => new_listings&.count, "since" => FeedSettings.import_automation_since&.iso8601
        }
      end

      # The joins of a successor listing in the period, and their undos, from
      # the log of the product of the shop (Imports::Decisions), which never
      # changes: a join that was undone later is still told. Who joined is
      # "itself" or "a person", never an address.
      def joined_listings
        rows = ImportDecision.where(action: %w[join_successor undo_join], created_at: @period).where("import_decisions.details ? 'successor'")
                             .order(:created_at, :id).pluck(:prepared_product_id, :action, :details, :created_at)
        capped(rows) do |id, action, details, at|
          evidence = details["evidence"].to_h
          named(id).merge(
            "action" => action, "at" => time(at), "listing_id_joined" => details["listing"], "former_listing_id" => details["former_listing"],
            "automatic" => details["automatic"] == true, "carried_by" => details["carried_by"],
            "identical" => (Array(evidence["identical"]).size if action == "join_successor"),
            "similar" => (Array(evidence["similar"]).size if action == "join_successor"),
            "likelihood" => details.dig("answer", "likelihood")
          ).compact
        end
      end

      def numbers
        changes = ProductChange.where(detected_at: @period).where.not(change_type: "created")
        runs = ImportRun.where(started_at: @period).pluck(:status, :counts)
        writes = ShopPush.written.where(created_at: @period).group(:action, :status).count
        {
          "listings_first_seen" => Product.where(first_seen_at: @period).count,
          # Of these.
          "listings_old_at_first_sight" => Product.old_at_first_sight.where(first_seen_at: @period).count,
          "listings_changed" => changes.distinct.count(:product_id),
          "changes_by_kind" => changes.group(:change_type).distinct.count(:product_id).sort.to_h,
          "prepared_taken_in" => PreparedProduct.prepared_for_shop.where(created_at: @period).count,
          # Taken in before the period, and a step of it finished in the period.
          "prepared_again" => PreparedProduct.where(created_at: ...@start).where(id: ImportStep.where(finished_at: @period).select(:prepared_product_id)).count,
          "scheduled_runs" => runs.map(&:first).tally.sort.to_h,
          "scheduled_run_counts" => summed(runs.map(&:last)),
          "shop_writes" => writes.sort_by { |(action, status), _| [ action.to_s, status ] }
                                 .each_with_object({}) { |((action, status), count), by| (by[action || "none"] ||= {})[status] = count },
          "stock_entries" => StockEntry.where(created_at: @period).group(:reason).count.sort.to_h
        }
      end

      # What went wrong in the period. A run, a synchronisation or a write is
      # reported in the period in which it ended: a finished row is not
      # changed afterwards, so each is reported once, also a run the next one
      # found broken off.
      def problems
        {
          "runs" => list(ImportRun.where(status: RUN_PROBLEMS, updated_at: @period).order(:started_at, :id)) { |run| run_entry(run) },
          "stops" => stops,
          "syncs" => list(SyncRun.unsuccessful.where(updated_at: @period).includes(:supplier).order(:started_at, :id)) { |run| sync_entry(run) },
          "feeds_out_of_date" => feeds_out_of_date,
          "writes" => failed_writes,
          "requests" => interrupted_requests,
          "failed_jobs" => SolidQueue::FailedExecution.where(created_at: @period).joins(:job).group("solid_queue_jobs.class_name").count.sort.to_h,
          "previous_report" => previous_report,
          "daily_jobs" => daily_jobs,
          "not_found_held" => not_found_held
        }
      end

      def review
        products = PreparedProduct.on_tab("review").order(:id).select(:id, :review_reasons).to_a
        codes = products.to_h { |prepared| [ prepared.id, prepared.open_review_reasons.map { |reason| reason["code"] }.uniq ] }
        failed = ImportStep.where(status: "failed", prepared_product_id: PreparedProduct.in_state("failed").select(:id)).order(:prepared_product_id, :id)
                           .pluck(:prepared_product_id, :name, Arel.sql("import_steps.error ->> 'class'")).group_by(&:first)
        {
          "count" => products.size,
          "by_reason" => codes.values.flatten.tally.sort_by { |code, count| [ -count, code ] }.to_h,
          "products" => capped(codes.keys) { |id| named(id).merge("codes" => codes[id]) },
          "failed" => capped(failed.keys) do |id|
            named(id).merge("steps" => failed[id].map { |_, step, error| { "step" => step, "error_class" => error } })
          end
        }
      end

      # From each product's latest push that creates or completes it, a dry
      # run or a write: the problems that name something the shop's product
      # lacks. An excluded product is pushed no more and is left out.
      def missing_metadata
        rows = ShopPush.latest_of(ShopPush.where(action: Admin::ShopLinks::PUSHES)).where(METADATA_SQL)
                       .where(prepared_product_id: PreparedProduct.prepared_for_shop.where.not(state: "excluded").select(:id))
                       .order("shop_pushes.prepared_product_id").pluck(:prepared_product_id, PROBLEM_CODES)
        codes = METADATA.filter_map do |code|
          ids = rows.filter_map { |id, found| id if found.include?(code) }
          { "code" => code, "products" => capped(ids) { |id| named(id) } } if ids.any?
        end
        assumed = PreparedProduct.where.not(state: "excluded").where("prepared_products.notes @> ?", [ { code: "release_date_assumed" } ].to_json)
        { "products" => rows.size, "codes" => codes, "release_date_assumed" => assumed.count, "option_words" => option_words }
      end

      # The option words without an entry of the shop whose fifth listing the
      # import took in during the period, by the listings that count now: a
      # word is named again only where listings left the count (excluded,
      # joined, changed) and a new one makes it five again. nil: the shop's entries were never read, nothing is known.
      def option_words
        reader = Admin::OptionWords.new
        return unless reader.read?

        words = reader.reached(OPTION_WORD_LISTINGS, @period)
        { "listings" => OPTION_WORD_LISTINGS, "total" => words.size, "items" => words.first(LIST).map { |word| word.name.truncate(TEXT) } }
      end

      def waiting
        steps = ImportStep.where(status: "blocked", prepared_product_id: PreparedProduct.in_state("waiting").select(:id)).where.not(WAITING_FOR_A_STEP)
        reasons = steps.order(:prepared_product_id, :id).pluck(:prepared_product_id, :blocked_reason).group_by(&:first)
        waiting_ids = PreparedProduct.in_state("waiting").order(:id).pluck(:id)
        ready = Admin::ShopLinks.prepared(PreparedProduct.in_state("ready"), "no")
        {
          "waiting" => {
            "total" => waiting_ids.size,
            "by_reason" => steps.group(:name, :blocked_reason).count.sort.map { |(step, reason), count| { "step" => step, "reason" => reason, "count" => count } },
            "products" => capped(waiting_ids) { |id| named(id).merge("codes" => reasons.fetch(id, []).map(&:last).uniq) }
          },
          "new" => PreparedProduct.prepared_for_shop.in_state("new").count,
          "ready_not_in_shop" => {
            "total" => Admin::ShopNumbers.new.ready_not_in_shop,
            "dry_runs" => Admin::ShopLinks.dry_run_counts(ready),
            "would_create" => capped(Admin::ShopLinks.prepared(ready, "would_create").order(:id).pluck(:id)) { |id| named(id) },
            "blocked" => blocked_dry_runs(Admin::ShopLinks.prepared(ready, "dry_run_blocked").order(:id).pluck(:id))
          },
          "drafts" => drafts,
          "paused" => PreparedProduct.where(hold: "paused").count,
          "successors" => successors
        }
      end

      # The open proposals of a successor listing, both products and what the
      # evidence says so far (docs/IMPORT.md, "A successor listing"): the
      # titles ("same", "differs", "unnamed"; Successors.title_state, absent
      # where the row has none yet; "title" is the product's), the photos,
      # the model.
      def successors
        rows = SuccessorCandidate.open.order(:id).pluck(:prepared_product_id, :successor_id, :evidence, :answer, :reasons)
        ids = rows.first(LIST).flat_map { |row| row.first(2) }.uniq - @named.keys
        load_names(ids) if ids.any?
        capped(rows) do |id, successor_id, evidence, answer, reasons|
          title = Imports::Successors.title_state(evidence)
          named(id).merge(
            "successor" => named(successor_id), **({ "titles" => title } if title),
            "identical" => Array(evidence.to_h["identical"]).size, "similar" => Array(evidence.to_h["similar"]).size,
            "answer" => (answer.to_h.slice("result", "same_statue", "likelihood") if answer), "reasons" => Array(reasons)
          )
        end
      end

      # Filtered in SQL, as Admin::ShopLinks::SENDS is: of the latest pushes
      # only the outcome and the sentence of one step, and two notes, are read. What was in stock and still in the
      # plan was listed up to version 15: it stays there now (owner, 2026-12-30, #22).
      def instalment_plan
        linked = ShopProduct.select(:prepared_product_id)
        open = ShopPush.latest_of(ShopPush.where(action: Admin::ShopLinks::PUSHES, prepared_product_id: linked)).where(SELLING_PLAN_SQL)
                       .order("shop_pushes.prepared_product_id").pluck(:prepared_product_id, SELLING_PLAN_STATUS, SELLING_PLAN_SENTENCE, SELLING_PLAN_NOTES_FOUND)
        {
          "open" => capped(open) do |id, status, sentence, notes|
            named(id).merge("step" => status, "sentence" => text(sentence), "notes" => notes.map { |note| { "code" => note["code"], "detail" => text(note["detail"]) } })
          end
        }
      end

      # As the shop last stated it: Stock::Status, which the admin interface shows.
      def stock
        rows = Stock::Status.rows(now: @end)
        due = rows.select(&:due?)
        closed = rows.select(&:listing_closed?).map { |row| row.variant.prepared_variant.prepared_product_id }.uniq
        {
          "counts" => Stock::Status.counts(rows),
          "read_at" => time(ShopVariant.maximum(:shop_read_at)),
          "due" => capped(due) do |row|
            named(row.variant.prepared_variant.prepared_product_id).merge(
              "sku" => row.sku, "available" => row.available, "target" => row.decision.target, "reason" => row.decision.reason
            )
          end,
          "closed" => capped(closed) { |id| named(id) }
        }
      end

      def model_work
        requests = AiRequest.where(started_at: @period)
        reviews = ImageReview.where(created_at: @period)
        budget = Ai::Budget.new
        summary = budget.summary(@end)
        blocker = Imports::Pipeline.ai_blocker
        {
          "images_analysed" => reviews.count,
          "images_by_status" => reviews.group(:status).count.sort.to_h,
          "requests" => requests.paid.count,
          "requests_by_purpose" => requests.paid.group(:purpose).count.sort.to_h,
          "cache_hits" => requests.where(status: "cached").count,
          "cost_usd" => money(requests.committed_cost),
          "day_before" => { "day" => (@day - 1).iso8601, "spent_usd" => money(budget.spent_on(@day - 1)), "limit_usd" => money(summary[:day][:limit]) },
          "month" => { "spent_usd" => money(summary[:month][:spent]), "limit_usd" => money(summary[:month][:limit]) },
          "blocker" => blocker,
          "blocker_text" => (Imports::Automation::MODEL_STOPS[blocker] if blocker)
        }
      end

      # --- parts of sections ---------------------------------------------------------

      def stops
        finished = ImportRun.where(updated_at: @period).where.not(status: "running")
        {
          "model" => finished.where.not(ai_stop: nil).group(:ai_stop).count.sort.map do |code, runs|
            { "code" => code, "text" => Imports::Automation::MODEL_STOPS[code], "runs" => runs }
          end,
          "shop" => finished.where.not(shop_stop: nil).group(:shop_stop).count.sort.map do |code, runs|
            { "code" => code, "text" => Imports::Automation::SHOP_STOPS[code], "runs" => runs }
          end
        }
      end

      def run_entry(run)
        {
          "id" => run.id, "status" => run.status, "trigger" => run.trigger, "started_at" => time(run.started_at),
          "notes" => run.notes.first(5).map { |note| { "code" => note["code"], "detail" => text(note["detail"]) } },
          "ai_stop" => run.ai_stop, "shop_stop" => run.shop_stop
        }
      end

      def sync_entry(run)
        {
          "supplier" => run.supplier.name, "mode" => run.mode, "status" => run.status, "started_at" => time(run.started_at),
          "errors" => run.errors_count, "error" => text(run.error_summary.first&.dig("message"))
        }
      end

      # The suppliers the dashboard's status line calls out of date
      # (Admin::StatusLine: older than Ops::Check.too_old_after of the
      # hourly synchronisation), so that the two cannot disagree.
      def feeds_out_of_date
        Admin::StatusLine.stale_suppliers(@end).map do |supplier|
          { "name" => supplier.name, "last_successful_sync_at" => time(supplier.last_successful_sync_at) }
        end
      end

      def failed_writes
        rows = ShopPush.written.where(created_at: @period, status: WRITE_PROBLEMS).order(:id).pluck(:prepared_product_id, :action, :status, PROBLEM_CODES)
        capped(rows) { |id, action, status, codes| named(id).merge("action" => action, "status" => status, "codes" => codes.uniq) }
      end

      # Requests of the admin interface that started and never finished
      # (ShopPushRequest#interrupted?), each in the period in which it became
      # one. Who asked is not part of it.
      def interrupted_requests
        wait = ShopPushRequest::WAIT
        requests = ShopPushRequest.where(finished_at: nil, started_at: (@start - wait)...(@end - wait)).order(:started_at, :id).to_a
        capped(requests.select { |request| request.interrupted?(@end) }) do |request|
          named(request.prepared_product_id).merge("write" => !request.dry_run?, "started_at" => time(request.started_at))
        end
      end

      # The report of an earlier day whose delivery did not end well.
      def previous_report
        previous = DailyReport.before(@day)
        return nil unless previous && %w[failed unknown sending].include?(previous.status)

        { "day" => previous.day.iso8601, "status" => previous.status, "attempts" => previous.attempts, "error_class" => previous.error&.dig("class") }
      end

      # The jobs of the daily run of the report's day, other than the report,
      # that are not finished when it is built (Daily::Status): the report
      # goes at its time and says what it does not rest on. None without the
      # daily run's rows, as for a report sent by hand without it.
      def daily_jobs
        ::Daily::Status.new(@day).unfinished.map { |row| { "job" => row.job, "status" => row.status, "error_class" => row.error&.dig("class") } }
      end

      # The suppliers of which more listings behind the kept stock answered
      # "not found" at once than the daily run reads again
      # (Stock::NotFoundCheck.held_in): found in the period, and none of
      # them was read again that day.
      def not_found_held
        Stock::NotFoundCheck.held_in(@period).map { |held| { "supplier" => held.supplier.name, "at" => time(held.at), "open" => held.open } }
      end

      def blocked_dry_runs(ids)
        shown = ids.first(LIST)
        blockers = ShopPush.latest_of(ShopPush.where(prepared_product_id: shown)).pluck(:prepared_product_id, BLOCKER_CODES).to_h
        { "items" => shown.map { |id| named(id).merge("blockers" => blockers[id].to_a.uniq) }, "total" => ids.size }
      end

      # Drafts the import created that a push last read as DRAFT, with what
      # their latest dry run of an activation found in the way.
      def drafts
        links = ShopProduct.where(origin: "created").order(:prepared_product_id).pluck(:prepared_product_id, :shopify_product_id)
        states = ShopPush.latest_states(links.map(&:first))
        drafts = links.select { |id, shop_id| states[id]&.status_of(shop_id) == "DRAFT" }
        shown = drafts.first(LIST)
        activations = ShopPush.latest_of(ShopPush.where(prepared_product_id: shown.map(&:first), action: "activate", dry_run: true))
                              .pluck(:prepared_product_id, :status, BLOCKER_CODES).to_h { |id, status, codes| [ id, { "status" => status, "blockers" => codes.uniq } ] }
        items = shown.map do |id, shop_id|
          named(id).merge("url" => Shopify::Overview.admin_url(shop_id), "read_at" => time(states[id].read_at), "activation" => activations[id])
        end
        { "items" => items, "total" => drafts.size }
      end

      # The scheduled run's drafts (stage drafts): what it created in the
      # period, what did not end done (a draft that exists lacks something,
      # or the outcome is not known), what waits for which reason, the
      # limits, and an administrator's stop. Read from scheduled_drafts and
      # DraftCheck; nothing about the shop is asked.
      def scheduled_drafts
        attempts = ScheduledDraft.where(finished_at: @period).includes(:shop_push).order(:finished_at, :id).to_a
        done, unfinished = attempts.partition { |attempt| attempt.status == "done" }
        links = ShopProduct.where(prepared_product_id: attempts.map(&:prepared_product_id)).pluck(:prepared_product_id, :shopify_product_id).to_h
        url = ->(attempt) { links[attempt.prepared_product_id]&.then { |shop_id| Shopify::Overview.admin_url(shop_id) } }
        summary = draft_summary
        stop = AutomationStop.active
        {
          "stage" => FeedSettings.import_automation_stage,
          "created" => capped(done.map(&:prepared_product_id)) { |id| draft_entry(id, attempts, url) },
          "unfinished" => capped(unfinished.map(&:prepared_product_id)) { |id| draft_entry(id, attempts, url) },
          "waiting" => {
            "would_create" => summary["would_create"], "by_reason" => summary["waiting"],
            "next" => capped(summary["first"]) { |id| named(id) }
          },
          "limits" => { "per_run" => FeedSettings.import_automation_drafts_per_run, "per_day" => FeedSettings.import_automation_drafts_per_day },
          "today" => ScheduledDraft.today(@end).count,
          "stop" => (stop && { "since" => time(stop.created_at) }),
          "write_stops" => ImportRun.where(updated_at: @period).where.not(write_stop: nil).group(:write_stop).count.sort.to_h
        }
      end

      # The distance of side products (#121; docs/IMPORT.md, "The distance
      # of side products"): whether the rule holds (a person sorted a
      # franchise as main), with its numbers as they are today; how many
      # side products wait for their turn (DraftCheck#summary, the walk the
      # section above counts by); how many waited out their days and are a
      # person's (DraftCheck#waited), and of those the ones whose days ended
      # in the period, named; and how many franchises nobody sorted
      # (Admin::ShopNumbers), which says something only while the rule
      # holds: without a main franchise it is not read. "resting" is why the
      # run creates no product by itself now, as the page "Franchises" says
      # it (DraftCheck.resting), or nil: no side product goes out then,
      # whatever the distance says. A product is named at most once: one
      # that was no person's to decide at the end of its days (paused, in
      # review) is in the total once it is back, and is not named.
      def side_products
        spacing = Imports::Automation::Spacing
        numbers = Admin::ShopNumbers.new
        in_force = numbers.main_franchise?
        waited = draft_check.waited
        ended = waited.joins(:draft_wait).merge(DraftWait.over_within(@period)).order("draft_waits.waiting_since", :id).pluck(:id, "draft_waits.waiting_since")
        {
          "in_force" => in_force,
          "resting" => Imports::Automation::DraftCheck.resting,
          "rule" => { "mains_between" => spacing::MAINS_BETWEEN, "side_every_hours" => spacing::SIDE_EVERY.in_hours.to_i, "wait_days" => spacing::WAIT_LIMIT.in_days.to_i },
          "waiting" => draft_summary["waiting"].fetch(Imports::Automation::DraftCheck::DISTANCE, 0),
          "waited_out" => {
            "total" => waited.count,
            "since_last_report" => capped(ended) { |id, since| named(id).merge("waiting_since" => time(since)) }
          },
          "franchises_not_sorted" => (numbers.franchises_not_sorted if in_force)
        }
      end

      # One reading of the line of candidates for the report: its two
      # sections count by the same walk.
      def draft_check = @draft_check ||= Imports::Automation::DraftCheck.new
      def draft_summary = @draft_summary ||= draft_check.summary

      # The stock the scheduled run keeps by itself (IMPORT_AUTOMATION_STOCK,
      # #30): what it wrote in the period, what did not end done, the
      # products whose stock is in doubt, what it would write now and what
      # waits, the limits, an administrator's stop and why its stock writes
      # ended. places: the warehouse locations it set to "Released in China"
      # (#168), those that did not get there, what it would set now, and what
      # it gave up; they count for nothing of the stock. Read from
      # scheduled_maintenances, MaintenanceCheck and PlaceCheck; nothing
      # about the shop is asked.
      def scheduled_stock
        all = ScheduledMaintenance.where(finished_at: @period).includes(:shop_push, :preview).order(:finished_at, :id).to_a
        attempts = all.reject { |attempt| attempt.place_only? || attempt.prices_only? }
        done, unfinished = attempts.partition { |attempt| attempt.stock_status == "done" }
        check = Imports::Automation::MaintenanceCheck.new(now: @end)
        summary = check.summary
        stop = AutomationStop.active
        latest = unfinished.reverse.uniq(&:prepared_product_id)
        {
          "on" => FeedSettings.import_automation_keeps_stock?,
          "written" => { "lowered" => done.count(&:lowers), "raised" => done.count { |attempt| !attempt.lowers } },
          "unfinished" => capped(latest.map(&:prepared_product_id)) { |id| stock_entry(latest.detect { |attempt| attempt.prepared_product_id == id }) },
          "in_doubt" => capped(check.in_doubt) { |id| named(id) },
          "now" => { "lowers" => summary[Imports::Automation::MaintenanceCheck::LOWERS], "raises" => summary[Imports::Automation::MaintenanceCheck::RAISES],
                     "by_reason" => summary["waiting"] },
          "limits" => { "per_run" => FeedSettings.import_automation_stock_per_run, "per_day" => FeedSettings.import_automation_stock_per_day },
          "today" => ScheduledMaintenance.today(@end).counted.count,
          "places" => scheduled_places(all.reject(&:prices_only?), check),
          "stop" => (stop && { "since" => time(stop.created_at) }),
          "stock_stops" => ImportRun.where(updated_at: @period).where.not(stock_stop: nil).group(:stock_stop).count.sort.to_h
        }
      end

      # The prices the scheduled run writes by itself (IMPORT_AUTOMATION_PRICES,
      # #30, part 2): what it wrote in the period and how many discounts
      # ended with it, what did not end done, whose prices wait for a person,
      # what it would write now and what waits, the limits (the stock's
      # numbers, counted apart), a stop and why its price writes ended.
      # places: the warehouse locations a person set that it wrote, and those
      # that did not get there. Read
      # from scheduled_maintenances and PriceCheck; nothing about the shop is asked.
      def scheduled_prices
        attempts = ScheduledMaintenance.of_prices.where(finished_at: @period).includes(:shop_push, :preview).order(:finished_at, :id).to_a
        done, unfinished = attempts.partition { |attempt| attempt.status == "done" }
        latest = unfinished.reverse.uniq(&:prepared_product_id)
        summary = Imports::Automation::PriceCheck.new(now: @end).summary
        stop = AutomationStop.active
        {
          "on" => FeedSettings.import_automation_keeps_prices?,
          "written" => done.size, "discounts_ended" => done.count(&:ends_discount),
          "unfinished" => capped(latest.map(&:prepared_product_id)) { |id| price_entry(latest.detect { |attempt| attempt.prepared_product_id == id }) },
          "in_doubt" => capped(summary["in_doubt"]) { |id| named(id) },
          "places" => written_places(attempts),
          "now" => summary.slice(*Imports::Automation::PriceCheck::KINDS).merge("by_reason" => summary["waiting"]),
          "limits" => { "per_run" => FeedSettings.import_automation_stock_per_run, "per_day" => FeedSettings.import_automation_stock_per_day },
          "today" => ScheduledMaintenance.today(@end).prices_counted.count,
          "stop" => (stop && { "since" => time(stop.created_at) }),
          "price_stops" => ImportRun.where(updated_at: @period).where.not(price_stop: nil).group(:price_stop).count.sort.to_h
        }
      end

      # Every run of the prices notes that it left the stock: that is no reason for what became of it.
      def price_entry(attempt)
        entry = stock_entry(attempt)
        entry.merge("status" => attempt.status, "codes" => entry["codes"] - [ Shopify::Maintenance::STOCK_LEFT ])
      end

      def scheduled_places(attempts, check)
        summary = Imports::Automation::PlaceCheck.new(now: @end, stock: check).summary
        written_places(attempts).merge(
          "given_up" => capped(summary["given_up"]) { |id| named(id) }, "now" => summary.slice("due", "unread").merge("by_reason" => summary["waiting"])
        )
      end

      def written_places(attempts)
        written, failed = [ :place_written?, :place_failed? ].map { |what| attempts.select(&what).reverse.map(&:prepared_product_id).uniq }
        { "written" => capped(written) { |id| named(id) }, "failed" => capped(failed - written) { |id| named(id) } }
      end

      # The scheduled run's activations (stage activate, #29): what it
      # activated in the period, with the shop's link and a channel that
      # did not show the product yet; what did not end done; the drafts that
      # become due before the next report, with their hour; what it would
      # activate now and what waits for which reason; the waiting time, the
      # limits, today's attempts, an administrator's stop and why the
      # activations ended. Read from scheduled_activations and
      # ActivationCheck; nothing about the shop is asked.
      def scheduled_activations
        attempts = ScheduledActivation.where(finished_at: @period).includes(:shop_push).order(:finished_at, :id).to_a
        done, unfinished = attempts.partition { |attempt| attempt.status == "done" }
        links = ShopProduct.where(prepared_product_id: attempts.map(&:prepared_product_id)).pluck(:prepared_product_id, :shopify_product_id).to_h
        url = ->(id) { links[id]&.then { |shop_id| Shopify::Overview.admin_url(shop_id) } }
        summary = Imports::Automation::ActivationCheck.new(now: @end).summary
        due = summary["due"].select { |_id, at| at < @end + NEXT_REPORT }
        stop = AutomationStop.active
        {
          "stage" => FeedSettings.import_automation_stage,
          "on" => FeedSettings.import_automation_activates?,
          "after_hours" => FeedSettings.import_automation_activate_after_hours,
          "activated" => capped(done.map(&:prepared_product_id)) { |id| activation_entry(id, attempts, url) },
          "unfinished" => capped(unfinished.map(&:prepared_product_id)) { |id| activation_entry(id, attempts, url) },
          "due" => capped(due) { |(id, at)| named(id).merge("due_at" => time(at)) },
          "waiting" => {
            "would_activate" => summary[Imports::Automation::ActivationCheck::ACTIVATE], "by_reason" => summary["waiting"],
            "next" => capped(summary["first"]) { |id| named(id) }
          },
          "limits" => { "per_run" => FeedSettings.import_automation_activations_per_run, "per_day" => FeedSettings.import_automation_activations_per_day },
          "today" => ScheduledActivation.today(@end).count,
          "stop" => (stop && { "since" => time(stop.created_at) }),
          "activate_stops" => ImportRun.where(updated_at: @period).where.not(activate_stop: nil).group(:activate_stop).count.sort.to_h
        }
      end

      def activation_entry(id, attempts, url)
        attempt = attempts.detect { |row| row.prepared_product_id == id }
        named(id).merge(
          "status" => attempt.status, "at" => time(attempt.finished_at), "url" => url.call(id),
          "codes" => Array(attempt.shop_push&.problems).map { |problem| problem["code"] }.uniq
        )
      end

      def stock_entry(attempt)
        named(attempt.prepared_product_id).merge(
          "status" => attempt.stock_status, "at" => time(attempt.finished_at),
          "codes" => Array(attempt.shop_push&.problems).map { |problem| problem["code"] }.uniq
        )
      end

      # The changes of owner switches in the period, newest first, from the
      # reader the settings page uses (FeedSettings::History), and the keys
      # whose saved value is no longer accepted (their default holds). Who
      # changed a switch is not part of it, and a personal value is not
      # kept: a change of SCRAPER_CONTACT is "changed", without values.
      def settings
        {
          "owner_switches" => FeedSettings::History.owner_switches(@period, limit: LIST),
          "count" => FeedSettings::History.owner_switch_count(@period),
          "invalid" => FeedSettings::History.invalid_keys
        }
      end

      def draft_entry(id, attempts, url)
        attempt = attempts.detect { |row| row.prepared_product_id == id }
        push = attempt.shop_push
        named(id).merge(
          "status" => attempt.status, "at" => time(attempt.finished_at), "url" => url.call(attempt),
          "codes" => Array(push&.problems).map { |problem| problem["code"] }.uniq,
          "steps" => Array(push&.steps).reject { |step| %w[ok planned].include?(step["status"]) }.map { |step| { "step" => step["name"], "status" => step["status"] } }
        )
      end

      def shop_entry(link, state)
        return nil unless link

        status = state&.status_of(link.shopify_product_id)
        missing = state&.missing?(link.shopify_product_id) == true
        { "origin" => link.origin, "url" => Shopify::Overview.admin_url(link.shopify_product_id), "status" => status, "missing" => missing, "read_at" => (time(state.read_at) if status || missing) }
      end

      # The supplier's full price the preparation priced from, never a
      # deposit, and the retail price only where the variant is priced.
      def variant_entry(variant)
        {
          "name" => text(variant.name), "sku" => variant.sku, "supplier_price_usd" => money(variant.supplier_price_usd),
          "price_eur" => (money(variant.price_eur) if variant.priced?), "price_status" => variant.price_status
        }
      end

      # As the list of prepared products names a product's reasons: an
      # excluded one by why it is excluded, any other by its open review
      # reasons and the reasons its steps wait.
      def codes(prepared, blocked)
        reasons = prepared.excluded? ? prepared.exclusion_reasons : prepared.open_review_reasons
        (reasons.map { |reason| reason["code"] } + blocked.to_a).uniq
      end

      def blocked_reasons(ids)
        ImportStep.where(prepared_product_id: ids, status: "blocked").where.not(WAITING_FOR_A_STEP).order(:id)
                  .pluck(:prepared_product_id, :blocked_reason).group_by(&:first).transform_values { |rows| rows.map(&:last) }
      end

      # --- naming and values ----------------------------------------------------------

      # What a row needs to name a prepared product and link it: its title
      # (prepared, else the supplier's), state, hold, and the listing whose
      # page in the admin interface is its page, nil when no listing is left.
      def named(id)
        load_names([ id ]) unless @named.key?(id)
        (@named[id] || { "id" => id, "title" => nil, "state" => nil, "hold" => nil, "listing_id" => nil }).dup
      end

      def load_names(ids, listings = listings(ids))
        PreparedProduct.where(id: ids).pluck(:id, :title, :import_key, :state, :hold).each do |id, title, key, state, hold|
          listing_id, supplier_title, = listings[id]
          @named[id] = { "id" => id, "title" => text(title.presence || supplier_title.presence || key), "state" => state, "hold" => hold, "listing_id" => listing_id }
        end
      end

      # { prepared product ID => [listing ID, its title, its URL] }: the
      # primary source, else the first, as the admin interface links it.
      def listings(ids)
        return {} if ids.empty?

        PreparedProductSource.where(prepared_product_id: ids).joins(:product)
                             .order(:prepared_product_id, Arel.sql("CASE WHEN prepared_product_sources.role = 'primary' THEN 0 ELSE 1 END"), :id)
                             .pluck(:prepared_product_id, :product_id, "products.original_title", "products.source_url")
                             .each_with_object({}) { |(id, *listing), found| found[id] ||= listing }
      end

      # The first rows of a list and how many it has. The names of the rows
      # shown are loaded at once.
      def capped(rows, cap = LIST, &entry)
        shown = rows.first(cap)
        ids = shown.map { |row| id_of(row) }.compact.uniq - @named.keys
        load_names(ids) if ids.any?
        { "items" => shown.map(&entry), "total" => rows.size }
      end

      def list(scope, cap = LIST, &entry) = { "items" => scope.limit(cap).map(&entry), "total" => scope.count }

      def id_of(row)
        case row
        when Integer then row
        when Array then row.first
        when ShopPushRequest then row.prepared_product_id
        when Stock::Status::Row then row.variant.prepared_variant.prepared_product_id
        end
      end

      # Each count of the scheduled runs, summed, in the order ImportRun names them.
      def summed(counts)
        sums = counts.each_with_object(Hash.new(0)) do |entry, total|
          entry.each { |name, value| total[name] += value if ImportRun::COUNTS.include?(name) && value.is_a?(Integer) }
        end
        ImportRun::COUNTS.filter_map { |name| [ name, sums[name] ] if sums.key?(name) }.to_h
      end

      def time(value) = value&.utc&.iso8601

      def money(amount)
        return nil if amount.nil?
        raise ArgumentError, "money is never a Float" if amount.is_a?(Float)

        BigDecimal(amount.to_s).to_s("F")
      end

      def text(value) = value.nil? ? nil : value.to_s.squish.truncate(TEXT)

      def https(url) = (url if ProductImage.https_url?(url))
    end
  end
end
