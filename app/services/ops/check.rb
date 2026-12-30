module Ops
  # Where the app stands for the stages of the scheduled run: stage 1
  # (IMPORT_AUTOMATION=dry_run), stage 2 (drafts) and stage 3 (activate,
  # #29), and for the stock it keeps by itself (IMPORT_AUTOMATION_STOCK,
  # #30), from the settings, the environment and the database alone:
  # bin/rails ops:check (docs/HEROKU_DEPLOYMENT.md, "Switching on stage 1",
  # "Switching on stage 2" and "Switching on stage 3"). A setting is read as the app reads it (FeedSettings.raw), and
  # its line ends in its source: (page), (Heroku) or (default).
  #
  # It sends no request: it builds no Shopify::Client, Seal::Client,
  # Ai::Client or Http::Client, and asks libvips on this machine only. It
  # changes nothing. It prints no secret: a credential is "set" or "not set",
  # never its value, a part of it or its length (SECRETS, PERSONAL). It
  # decides nothing either: the task ends with status 0 whatever it found.
  #
  # Every line starts with a mark: ok (in place), !! (missing, too old or
  # failing) or -- (not needed for stage 1, or optional and not set). A !!
  # line says whether stage 1 or stage 2 needs it; only those make a stage's
  # verdict "not ready" (stage 2 needs what stage 1 needs, and stage 3 what
  # stage 2 needs), the others are listed as needing a look.
  class Check
    Line = Data.define(:mark, :label, :text, :need)

    MARKS = { ok: "ok", missing: "!!", optional: "--" }.freeze

    # The settings whose values are credentials, from the registry. Their
    # values are never read for anything but whether they are set.
    SECRETS = FeedSettings::Registry.secrets.reject(&:personal?).to_h { |definition| [ definition.key, definition.description ] }.freeze

    # Values about a person or an address: said to be set, never shown.
    PERSONAL = FeedSettings::Registry.personal.to_h { |definition| [ definition.key, definition.description ] }.freeze

    SOURCES = { page: "page", heroku: "Heroku", default: "default" }.freeze

    # A Scheduler entry is too old when its last run started longer ago than
    # twice its interval and a quarter of an hour: Heroku runs a scheduled
    # job "expected but not guaranteed" and may skip one on rare occasions,
    # so one missed run is tolerated and the dyno's start is given time.
    SLACK = 15.minutes

    def self.too_old_after(interval) = (2 * interval) + SLACK

    # A delivery a job should have recorded by now, a job that should have
    # been taken by now.
    UNRECORDED = 5.minutes
    WAITING = 15.minutes
    # How far back ops:check looks for an attempt of the scheduled run whose
    # outcome is not known, and for a dry run that noted a missing scope.
    UNKNOWN_DRAFTS = 7.days
    SCOPES_NOTED = 1.day

    # A daily report still being sent after this long: its process died.
    SENDING = 10.minutes
    # The daily run's report begun later than this after its time: the
    # Scheduler entry runs at another minute than REPORT_TIME's.
    LATE_REPORT = 5.minutes

    # An open walk of the catalogue that has not moved for this long: nothing
    # reads it on (its slices find the minute past, the supplier limits the
    # rate every day, or its own row cannot be written).
    WALK_STANDS = 1.day

    def initialize(now: Time.current)
      @now = now
      @sections = []
    end

    # The report, as text.
    def call
      section("The app") { app }
      section("The shop") { shop }
      section("Seal") { seal }
      section("The model") { model }
      section("Images") { images }
      section("The scheduled run of the import") { scheduled_run }
      section("Heroku Scheduler: the last run of each entry") { scheduler }
      section("Daily run (not needed for stage 1)") { daily_run }
      section("Stock") { stock }
      section("StoreMate (not needed for stage 1)") { storemate }
      section("The webhook (not needed for stage 1)") { webhook }
      section("Jobs (not needed for stage 1)") { jobs }
      section("Mail (not needed for stage 1)") { mail }
      section("Settings") { settings }
      render
    end

    private

    # --- the sections ------------------------------------------------------------

    def app
      ok("RAILS_ENV", Rails.env)
      presence("DATABASE_URL", absent: "not set: config/database.yml names the database", need: (:health if production?))
      presence("SECRET_KEY_BASE", absent: production? ? "not set: the admin sign-in cannot work" : "not set: not needed outside production",
               need: (:health if production?))
      presence("API_TOKEN", absent: "not set: the REST API and the feeds answer 503 (not needed for stage 1)")
      presence("API_TOKENS", absent: "not set: optional, for changing the token without downtime")
      presence("ADMIN_EMAIL", absent: "not set: db:seed uses it only to create the first administrator")
      presence("ADMIN_PASSWORD", absent: "not set: db:seed uses it only to create the first administrator")
      admins = AdminUser.count
      if admins.positive? then ok("Administrators", admins.to_s)
      else missing("Administrators", "none: nobody can sign in to the admin interface (bin/rails admin:create)", need: :health)
      end
      hosts = FeedSettings.app_hosts
      if hosts.any? then ok("APP_HOST", "#{hosts.join(', ')}#{origin('APP_HOST')}")
      elsif set?("APP_HOST") then missing("APP_HOST", "set, but names no host: every request is refused but /up", need: :health)
      else optional("APP_HOST", "not set: host authorization is off (recommended in production), and links in mails point to localhost")
      end
      presence("SCRAPER_CONTACT", absent: "not set: recommended, a contact in the User-Agent the supplier sees")
      suppliers = Supplier.active.order(:id).pluck(:slug)
      if suppliers.any? then ok("Active suppliers", suppliers.join(", "))
      else missing("Active suppliers", "none: bin/rails db:seed creates the FNC row", need: :stage_one)
      end
    end

    def shop
      domain = FeedSettings.shopify_shop_domain
      if domain then ok("SHOPIFY_SHOP_DOMAIN", "#{domain}#{origin('SHOPIFY_SHOP_DOMAIN')}")
      elsif set?("SHOPIFY_SHOP_DOMAIN") then missing("SHOPIFY_SHOP_DOMAIN", "set, but not a <name>.myshopify.com domain: taken as not set", need: :stage_one)
      else missing("SHOPIFY_SHOP_DOMAIN", "not set: the scheduled run makes no dry run", need: :stage_one)
      end
      shop_credentials
      api_version
      if FeedSettings.shopify_admin_push_enabled?
        optional("SHOPIFY_ADMIN_PUSH_ENABLED", "on: a person may confirm a push of one product in the admin interface, and create a franchise's entry by confirming it (not needed for stage 1)")
      else
        optional("SHOPIFY_ADMIN_PUSH_ENABLED", "off: the admin interface makes dry runs only (not needed for stage 1)")
      end
      references
    end

    def shop_credentials
      clients = %w[SHOPIFY_CLIENT_ID SHOPIFY_CLIENT_SECRET]
      if FeedSettings.shopify_admin_token
        ok("SHOPIFY_ADMIN_TOKEN", "set: used instead of the client credentials")
        clients.each { |name| optional(name, set?(name) ? "set, not used" : "not set: not needed") }
      else
        clients.each { |name| presence(name, absent: "not set: the dry runs need the client ID and secret of the shop's app", need: :stage_one) }
        optional("SHOPIFY_ADMIN_TOKEN", "not set: only for an older custom app")
      end
    end

    def api_version
      pinned = FeedSettings::SHOPIFY_API_VERSION
      effective = FeedSettings.shopify_api_version
      if !set?("SHOPIFY_API_VERSION") then ok("SHOPIFY_API_VERSION", "#{pinned} (default: the pinned version)")
      elsif effective != pinned
        missing("SHOPIFY_API_VERSION", "#{effective}#{origin('SHOPIFY_API_VERSION')}: every document was checked against #{pinned}; raising it is a change of its own (docs/SHOPIFY.md)",
                need: :health)
      elsif FeedSettings.raw("SHOPIFY_API_VERSION").strip == pinned then ok("SHOPIFY_API_VERSION", "#{pinned}#{origin('SHOPIFY_API_VERSION')}: the pinned version")
      else missing("SHOPIFY_API_VERSION", "set, but not a version (YYYY-MM): #{pinned} is used", need: :health)
      end
    end

    def references
      label = "The shop's references"
      count = ShopReference.count
      return optional(label, "never read: the first dry run reads them (or bin/rails shopify:references)") if count.zero?

      read_at = ShopReference.minimum(:read_at)
      text = "#{count} entries, read #{at(read_at)}"
      max_age = Shopify::ProductPlan::MAX_AGE
      if @now - read_at <= max_age then ok(label, text)
      else optional(label, "#{text}: older than a plan takes (#{duration(max_age)}), so the next dry run reads them again first")
      end
    end

    def seal
      presence("SEAL_API_TOKEN", absent: "not set: a pre-order, whose instalment plan belongs to Seal, gets no dry run", need: :stage_one)
    end

    def model
      presence("OPENAI_API_KEY", absent: "not set: no model can be asked", need: :stage_one)
      if FeedSettings.import_ai_enabled? then ok("IMPORT_AI_ENABLED", "on")
      else
        missing("IMPORT_AI_ENABLED", "off#{origin('IMPORT_AI_ENABLED')}: the content review waits, so no product becomes ready for a dry run",
                need: :stage_one)
      end
      priced("AI_VISION_MODEL", FeedSettings.ai_vision_model, "the content review, the analysis and the image framing")
      priced("AI_CONTENT_MODEL", FeedSettings.ai_content_model, "descriptions and translations")
      chosen = DescriptionInstruction.latest&.model
      priced("Description model", chosen, "descriptions and translations, chosen on the page of the description prompt") if chosen
      priced("AI_CLASSIFICATION_MODEL", FeedSettings.ai_classification_model, "franchise names")
      priced("AI_VARIANT_MODEL", FeedSettings.ai_variant_model, "the variant options code does not read, and what letters stand for in the photos")
      if (fallback = FeedSettings.ai_fallback_model)
        priced("AI_FALLBACK_MODEL", fallback, "a second opinion on an image")
      else
        ok("AI_FALLBACK_MODEL", "none#{origin('AI_FALLBACK_MODEL')}: an image the vision model stays unsure about goes to a person")
      end
      ok("AI_REASONING_EFFORT", "#{FeedSettings.ai_reasoning_effort}#{origin('AI_REASONING_EFFORT')}")
      budgets
      spent
    end

    def priced(label, model, purpose)
      origin = label.start_with?("AI_") ? origin(label) : ""
      if Ai::PriceList.price_for(Ai::PROVIDER, model, on: FeedSettings.business_day(@now))
        ok(label, "#{model.truncate(60)}#{origin}, for #{purpose}; it has a price for today")
      else
        missing(label, "#{model.truncate(60)}#{origin} has no price for today, so it is not called (config/ai_model_prices.yml, then bin/rails db:seed)",
                need: :stage_one)
      end
    end

    def budgets
      {
        "AI_DAILY_BUDGET_USD" => FeedSettings.ai_daily_budget_usd,
        "AI_MONTHLY_BUDGET_USD" => FeedSettings.ai_monthly_budget_usd,
        "AI_MAX_COST_PER_PRODUCT_USD" => FeedSettings.ai_max_cost_per_product_usd
      }.each do |name, amount|
        text = "#{Ai::Cost.format(amount, 2)} USD"
        if set?(name) && !FeedSettings.raw(name).strip.match?(/\A\d+(\.\d+)?\z/)
          missing(name, "set, but not an amount: #{text} (the default) is used", need: :health)
        elsif amount.zero?
          missing(name, "#{text}#{origin(name)}: no paid call is allowed", need: :stage_one)
        else
          ok(name, "#{text}#{origin(name)}")
        end
      end
    end

    def spent
      summary = Ai::Budget.new.summary(@now)
      zone = FeedSettings.business_time_zone.tzinfo.name
      { "Spent today" => [ :day, "tomorrow" ], "Spent this month" => [ :month, "next month" ] }.each do |label, (period, until_then)|
        spent, limit = summary.fetch(period).values_at(:spent, :limit)
        text = "#{Ai::Cost.format(spent)} of #{Ai::Cost.format(limit, 2)} USD (#{zone})"
        if limit.positive? && spent >= limit then missing(label, "#{text}: used up, model work waits until #{until_then}", need: :health)
        else ok(label, text)
        end
      end
    end

    def images
      problem = Images::Processor.problem
      if problem then missing("libvips", problem, need: :stage_one)
      else ok("libvips", "#{Images::Processor.vips.version_string}: loads and reads an image here; images:check tries the review's image work")
      end
      fingerprints
    end

    # The visual fingerprints of the approved photos of products in the shop,
    # which the photos of a successor listing are compared with
    # (docs/IMPORT.md, "A successor listing"). Not needed for stage 1.
    def fingerprints
      total = Imports::Fingerprints.photos.count
      @fingerprints_left = Imports::Fingerprints.scope.count
      label = "Visual fingerprints"
      if total.zero? then optional(label, "no approved photo of a product in the shop yet")
      elsif @fingerprints_left.zero? then ok(label, "all #{total} approved photos of products in the shop have one")
      else
        optional(label, "#{total - @fingerprints_left} of #{total} approved photos of products in the shop have one: " \
                        "bin/rails imports:fingerprints makes the rest; identical files are found without them")
      end
    end

    def scheduled_run
      stage
      since
      zone = FeedSettings.business_time_zone.tzinfo.name
      if set?("BUSINESS_TIME_ZONE") && ActiveSupport::TimeZone[FeedSettings.raw("BUSINESS_TIME_ZONE").strip].nil?
        missing("BUSINESS_TIME_ZONE", "set, but not a time zone: #{zone} is used", need: :health)
      else
        ok("BUSINESS_TIME_ZONE", "#{zone}#{origin('BUSINESS_TIME_ZONE')}")
      end
      whole("IMPORT_AUTOMATION_LIMIT", FeedSettings.import_automation_limit, "1 to 100")
      whole("IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS", FeedSettings.import_automation_max_runtime_seconds, "60 to 3300", "s")
      whole("IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS", FeedSettings.import_automation_dry_run_after_hours, "1 to 336", "h")
      join_successors
      drafts
      side_products
      activations
      exchange_rate
      last_import_run
    end

    # Stage 2 (docs/IMPORT.md, "The drafts"): the shop the writes are
    # released for, the limits, the owner's switch, the stop, and what the
    # attempts and the dry runs recorded. The shop's domain is never shown:
    # it "names the configured shop" or does not.
    def drafts
      if FeedSettings.import_automation_shop_named? then ok("IMPORT_AUTOMATION_SHOP", "names the configured shop")
      elsif set?("IMPORT_AUTOMATION_SHOP") then for_stage_two("IMPORT_AUTOMATION_SHOP", "names another shop: stage 2 creates no draft")
      else for_stage_two("IMPORT_AUTOMATION_SHOP", "not set: stage 2 creates no draft")
      end
      whole("IMPORT_AUTOMATION_DRAFTS_PER_RUN", FeedSettings.import_automation_drafts_per_run, "1 to 20")
      whole("IMPORT_AUTOMATION_DRAFTS_PER_DAY", FeedSettings.import_automation_drafts_per_day, "1 to 100")
      if FeedSettings.import_automation_model_variants?
        ok("IMPORT_AUTOMATION_MODEL_VARIANTS", "on: a product whose edition or colour a model named, or whose letters it explained from the photos, is created too")
      else
        optional("IMPORT_AUTOMATION_MODEL_VARIANTS", "off#{origin('IMPORT_AUTOMATION_MODEL_VARIANTS')}: a product whose edition or colour a model named, or whose letters it explained from the photos, waits for a person")
      end
      stop = AutomationStop.active
      if stop then for_stage_two("Drafts stop", "in force since #{at(stop.created_at)}: no draft is created until an administrator releases it")
      else ok("Drafts stop", "none")
      end
      drafts_recorded
      scopes_noted
    end

    # The distance of side products (#121; docs/IMPORT.md, "The distance of
    # side products"): whether the rule holds, and its numbers as the
    # dashboard and the daily report read them (Admin::ShopNumbers,
    # DraftCheck). While no franchise is sorted as main the run keeps no
    # distance, and the line says that: a number of it would mean nothing.
    # Nor does anything wait for a turn where the run creates no products
    # (DraftCheck.resting, as the page "Franchises" says it): the line says
    # why. What waited out is a person's either way; its list has no filter
    # to choose on Products and is opened from the dashboard.
    def side_products
      spacing = Imports::Automation::Spacing
      numbers = Admin::ShopNumbers.new
      waited = numbers.side_waited_out
      days = spacing::WAIT_LIMIT.in_days.to_i
      decide = if waited.zero? then "none waited #{days} days"
      else "#{waited} waited #{days} days and #{waited == 1 ? 'is' : 'are'} a person's to decide (open the list from the dashboard, \"Side products that waited #{days} days\")"
      end
      unless numbers.main_franchise?
        return optional("Side products", "no distance is kept: no franchise is sorted as main (page \"Franchises\")#{"; #{decide}" if waited.positive?}")
      end

      check = Imports::Automation::DraftCheck
      if (resting = check.resting) then turn = "the scheduled run creates no products by itself now: #{check::RESTING.fetch(resting)}"
      else
        waiting = check.new(now: @now).summary["waiting"].fetch(check::DISTANCE, 0)
        turn = "#{waiting} waiting for #{waiting == 1 ? 'its' : 'their'} turn"
      end
      open = numbers.franchises_not_sorted
      ok("Side products", "one after #{spacing::MAINS_BETWEEN} main products, or a day after the last side one; #{turn}; " \
                          "#{decide}; #{open} #{open == 1 ? 'franchise' : 'franchises'} not sorted (page \"Franchises\")")
    end

    def drafts_recorded
      ok("Drafts today", "#{ScheduledDraft.today(@now).count} of #{FeedSettings.import_automation_drafts_per_day} attempted")
      last = ScheduledDraft.order(:started_at, :id).last
      if last
        outcome = last.open? ? "under way" : last.status
        text = "prepared product #{last.prepared_product_id}, #{outcome}, begun #{at(last.started_at)}"
        last.doubtful? ? missing("Last draft", text, need: :health) : ok("Last draft", text)
      else
        optional("Last draft", "none attempted yet")
      end
      unknown = ScheduledDraft.where(status: "unknown", finished_at: (@now - UNKNOWN_DRAFTS)..).pluck(:prepared_product_id)
      return if unknown.empty?

      missing("Drafts not known", "prepared #{unknown.size == 1 ? 'product' : 'products'} #{unknown.join(', ')}: the process stopped during the write; " \
                                  "look in the shop before anything is pushed", need: :health)
    end

    # Stage 3 (docs/IMPORT.md, "The activations"): the waiting time, the
    # limits, and what the attempts recorded. It needs what stage 2 needs:
    # the shop named, no stop, no missing scope (#drafts says so).
    def activations
      whole("IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS", FeedSettings.import_automation_activate_after_hours, "1 to 336", "h")
      whole("IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN", FeedSettings.import_automation_activations_per_run, "1 to 20")
      whole("IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY", FeedSettings.import_automation_activations_per_day, "1 to 100")
      ok("Activations today", "#{ScheduledActivation.today(@now).count} of #{FeedSettings.import_automation_activations_per_day} attempted")
      last = ScheduledActivation.order(:started_at, :id).last
      if last
        text = "prepared product #{last.prepared_product_id}, #{last.open? ? 'under way' : last.status}, begun #{at(last.started_at)}"
        last.doubtful? ? missing("Last activation", text, need: :health) : ok("Last activation", text)
      else
        optional("Last activation", "none attempted yet")
      end
      unknown = ScheduledActivation.where(status: "unknown", finished_at: (@now - UNKNOWN_DRAFTS)..).pluck(:prepared_product_id)
      if unknown.any?
        missing("Activations not known", "prepared #{unknown.size == 1 ? 'product' : 'products'} #{unknown.join(', ')}: the process stopped during the write; " \
                                         "look in the shop whether it is active", need: :health)
      end
      return unless activations_on?

      optional("Rollback", "a release before #29 reads the stage activate as off; set it to drafts first")
    end

    # A write needs scopes a dry run only notes as missing: read from the
    # dry runs of the last day, never from the shop.
    def scopes_noted
      recent = ShopPush.where(dry_run: true, created_at: (@now - SCOPES_NOTED)..)
      if !recent.exists? then optional("Scopes for a write", "no dry run in the last day: not known")
      elsif recent.where(%(problems @> '[{"code": "scopes_missing"}]')).exists?
        for_stage_two("Scopes for a write", "a dry run of the last day noted scopes_missing: the shop's app lacks a scope a write needs")
      else ok("Scopes for a write", "no dry run of the last day noted a missing one")
      end
    end

    # The owner's switch (docs/IMPORT.md, "A successor listing"): no secret.
    def join_successors
      if FeedSettings.import_join_successors?
        ok("IMPORT_JOIN_SUCCESSORS", "on: a preparation joins a successor listing by itself where the rule and the evidence agree")
      else
        optional("IMPORT_JOIN_SUCCESSORS", "off#{origin('IMPORT_JOIN_SUCCESSORS')}: successor listings are proposed, and a person joins them")
      end
    end

    def stage
      unknown = FeedSettings.import_automation_unknown
      if activations_on? then ok("IMPORT_AUTOMATION", "activate: stage 3 is on (and stage 2 with it)")
      elsif drafts_on? then ok("IMPORT_AUTOMATION", "drafts: stage 2 is on")
      elsif stage_on? then ok("IMPORT_AUTOMATION", "dry_run: stage 1 is on")
      elsif unknown
        missing("IMPORT_AUTOMATION", "#{unknown}: not a stage of this version (#{FeedSettings::IMPORT_AUTOMATION_STAGES.join(', ')}), so it counts as off",
                need: :health)
      else optional("IMPORT_AUTOMATION", "off#{origin('IMPORT_AUTOMATION')}: the stage is set last, once the rest is in place (step 6)")
      end
    end

    def since
      date = FeedSettings.import_automation_since
      if date
        later = date > FeedSettings.business_day(@now) ? ": a day to come, nothing is new before it" : ""
        ok("IMPORT_AUTOMATION_SINCE", "#{date.iso8601}#{origin('IMPORT_AUTOMATION_SINCE')}#{later}")
      elsif set?("IMPORT_AUTOMATION_SINCE")
        missing("IMPORT_AUTOMATION_SINCE", "set, but not a day (YYYY-MM-DD): no new listing is taken in", need: :stage_one)
      else
        missing("IMPORT_AUTOMATION_SINCE", "not set: no new listing is taken in", need: :stage_one)
      end
    end

    def exchange_rate
      rate = Pricing::ExchangeRates.current(today: FeedSettings.business_day(@now))
      if rate then ok("ECB rate", "1 #{rate.base_currency} = #{rate.rate.to_s('F')} #{rate.quote_currency}, of #{rate.rate_date.iso8601}")
      else optional("ECB rate", "none of the last #{FeedSettings.exchange_rate_max_age_days} days stored: the next preparation reads it from the ECB")
      end
    end

    def last_import_run
      run = ImportRun.recent.first
      return optional("Last run", "none recorded: a run records itself only while the stage is on") unless run

      counts = {
        "new" => run.number(:listings_new), "again" => run.number(:products_again),
        "dry runs" => ImportRun::DRY_RUNS.sum { |name| run.number(name) }, "model calls" => run.number(:ai_requests)
      }.map { |name, value| "#{name} #{value}" }.join(", ")
      stops = { "model work stopped" => run.ai_stop, "dry runs stopped" => run.shop_stop }.filter_map { |what, code| "#{what}: #{code}" if code }
      text = [ "#{run.trigger}, #{described(run)}: #{counts}, #{Ai::Cost.format(run.ai_cost_usd)} USD", *stops ].join("; ")
      %w[failed blocked interrupted].include?(run.status) ? missing("Last run", text, need: :health) : ok("Last run", text)
    end

    # One line per entry the guide lists (docs/HEROKU_DEPLOYMENT.md, step 5).
    # The tasks record trigger "scheduler" when Heroku Scheduler started them;
    # the daily run is seen by the rows of its jobs.
    def scheduler
      syncs = SyncRun.where(trigger: "scheduler")
      entry("suppliers:sync", "every hour", 1.hour, syncs.where(mode: %w[incremental initial]), need: :stage_one)
      if stage_on?
        entry("imports:automate", "every hour", 1.hour, ImportRun.where(trigger: "scheduler"), need: :stage_one)
      else
        optional("imports:automate (every hour)", "cannot be seen from here while the stage is off: a run records nothing then. Add it before the stage (step 5)")
      end
      catalogue_walks
      daily_entry
      old_daily_entries(syncs)
    end

    # The unfinished walks of a supplier's catalogue (#114, part 2;
    # docs/ARCHITECTURE.md, "The catalogue walk"), which the hourly
    # suppliers:sync reads on after its own run: one that is blocked, or is
    # open and has not moved for a day, needs a look. Without one, no line.
    def catalogue_walks
      CatalogWalk.unfinished.includes(:supplier).order(:id).each do |walk|
        label = "Catalogue walk (#{walk.supplier.slug})"
        stands = "#{walk.pages_read} #{walk.pages_read == 1 ? 'page' : 'pages'} read, last moved #{at(walk.moved_at)}"
        error = walk.last_error ? "; last error #{walk.last_error}" : ""
        if walk.blocked?
          missing(label, "blocked since #{at(walk.blocked_at)}#{error}: nothing is read until a person resumes it (suppliers:catalogue, RESUME=yes)", need: :health)
        elsif @now - walk.moved_at > WALK_STANDS
          missing(label, "open, #{stands}: longer ago than #{duration(WALK_STANDS)}, so nothing reads it on#{error} (suppliers:catalogue says where it stands)", need: :health)
        else ok(label, "open, #{stands}")
        end
      end
    end

    # The daily run's entry starts every hour and begins the day's jobs once
    # a day, so it is too old by a day's interval. A call by hand records its
    # rows as well.
    def daily_entry
      label = "daily:run (every hour)"
      last = DailyJobRun.maximum(:started_at)
      too_old = self.class.too_old_after(1.day)
      if last.nil? then missing(label, "no job begun yet: the entry is missing, or the app is new", need: :health)
      elsif @now - last > too_old then missing(label, "last job begun #{at(last)}: longer ago than #{duration(too_old)}, so the entry is missing or failing", need: :health)
      else ok(label, "last job begun #{at(last)}; the day's jobs are under Daily run")
      end
    end

    # The entries the daily run replaced (step 5, "Moving from the daily
    # entries"), by the runs they still record: one left in place reads the
    # listings a second time. stock:reconcile, stock:status and report:send
    # record nothing that tells their entry from a call by hand.
    def old_daily_entries(syncs)
      runs = syncs.where(mode: %w[refresh retry], started_at: (@now - 2.days)..).order(started_at: :desc).to_a
      return if runs.empty?

      found = runs.group_by { |run| old_entry(run) }.map { |command, of_entry| "#{command} (last #{at(of_entry.first.started_at)})" }
      missing("Old daily entries", "#{found.join(', ')}: started by the Scheduler, although the daily run does this now; remove it (step 5)", need: :health)
    end

    def old_entry(run)
      return "suppliers:retry_failed" if run.mode == "retry"

      run.options.to_h.key?("product_ids") ? "stock:check_suppliers" : "suppliers:refresh_existing"
    end

    # The jobs of today's business day (Daily::Status): the report's time,
    # and each job's due time, state and counts.
    def daily_run
      zone = FeedSettings.business_time_zone
      status = ::Daily::Status.new(FeedSettings.business_day(@now))
      entries = status.entries
      report_at = entries.find { |entry| entry.job == "report" }.due_at
      time = "#{FeedSettings.report_time} #{zone.tzinfo.name}, #{report_at.utc.strftime('%H:%M')} UTC today"
      if (invalid = FeedSettings.report_time_invalid)
        missing("REPORT_TIME", "set to #{invalid}: not a time from #{FeedSettings::REPORT_TIME_EARLIEST} to #{FeedSettings::REPORT_TIME_LATEST}, so #{time} is used", need: :health)
      else
        ok("REPORT_TIME", "#{time}#{origin('REPORT_TIME')}")
      end
      whole("DAILY_MAX_RUNTIME_SECONDS", FeedSettings.daily_max_runtime_seconds, "60 to 3000", "s")
      ran_before = DailyJobRun.exists?
      entries.each { |entry| daily_job(entry, zone, ran_before) }
      status.not_found(@now).each { |standing| not_found(standing) }
    end

    # The listings behind the kept stock that answered "not found" and do
    # not count as gone yet (Stock::NotFoundCheck): a line only where there
    # is one, and a problem where so many were open at once today that
    # none is read again, whatever else holds the reading.
    def not_found(standing)
      text = "#{standing.supplier.slug}: #{standing.detail}"
      standing.many? ? missing("not_found", text, need: :health) : ok("not_found", text)
    end

    def daily_job(entry, zone, ran_before)
      due = "due #{entry.due_at.in_time_zone(zone).strftime('%H:%M')} (#{entry.due_at.utc.strftime('%H:%M')} UTC)"
      row = entry.row
      return daily_job_not_begun(entry, due, ran_before) if row.nil?

      detail = entry.detail(zone).presence unless row.running?
      text = [ "#{due}: #{row.status.tr('_', ' ')}", ("began #{at(row.started_at)}" if row.started_at), detail ].compact.join(", ")
      late = row.started_at && row.started_at - row.due_at if entry.job == "report"
      if late && late > LATE_REPORT
        minute = FeedSettings.report_time.split(":").last
        missing(entry.job, "#{text}; it began #{duration(late)} after its time: the Scheduler entry runs at another minute than :#{minute}, or a tick was skipped",
                need: :health)
      elsif row.failed? || row.blocked? then missing(entry.job, text, need: :health)
      elsif row.not_configured? then optional(entry.job, text)
      else ok(entry.job, text)
      end
    end

    # A job without a row: not due yet, or no tick has begun it since.
    def daily_job_not_begun(entry, due, ran_before)
      if entry.due_at > @now then ok(entry.job, "#{due}: not yet")
      elsif !ran_before then optional(entry.job, "#{due}: not begun, and the daily run has begun no job on this app before")
      elsif @now - entry.due_at > self.class.too_old_after(1.hour)
        missing(entry.job, "#{due}: no tick has begun it since: is the Scheduler entry bin/rails daily:run there?", need: :health)
      else ok(entry.job, "#{due}: the next tick begins it")
      end
    end

    # need: nil for an optional entry, which is never missing.
    def entry(command, every, interval, runs, need: nil, note: "")
      label = "#{command} (#{every})"
      last = runs.order(started_at: :desc, id: :desc).first
      limit = self.class.too_old_after(interval)
      if last.nil? && need then missing(label, "never run by the Scheduler: the entry is missing, or the app is new", need: need)
      elsif last.nil? then optional(label, "never run by the Scheduler: not set up, or the app is new#{note}")
      elsif @now - last.started_at > limit && need
        missing(label, "last #{described(last)}: longer ago than #{duration(limit)}, so the entry is missing or failing", need: need)
      elsif @now - last.started_at > limit then optional(label, "last #{described(last)}: not set up any more, it seems#{note}")
      elsif %w[failed blocked].include?(last.status) then missing(label, "last #{described(last)}", need: :health)
      else ok(label, "last #{described(last)}")
      end
    end

    def stock
      whole("STOCK_SUPPLIER_MAX_AGE_HOURS", FeedSettings.stock_supplier_max_age_hours, "1 to 336", "h")
      whole("STOCK_REFILL_READING_MINUTES", FeedSettings.stock_refill_reading_minutes, "5 to 1440", "min")
      whole("STOCK_CHECK_BATCH_SIZE", FeedSettings.stock_check_batch_size, "1 to 500")
      whole("STOCK_CHECK_AFTER_HOURS", FeedSettings.stock_check_after_hours, "1 to 336", "h")
      scheduled_stock
      scheduled_prices
    end

    # The stock, by itself (docs/IMPORT.md, "The stock, by itself", #30):
    # the owner's switch, the shop it writes to, the limits, the stop, and
    # what its attempts recorded. Like the drafts, a missing part is a !!
    # only while the switch is on.
    def scheduled_stock
      if FeedSettings.import_automation_keeps_stock? then ok("IMPORT_AUTOMATION_STOCK", "on: the scheduled run keeps the stock by itself, and sets goods that arrived to \"Released in China\"")
      elsif FeedSettings.import_automation_stock? then for_stock("IMPORT_AUTOMATION_STOCK", "on, but the stage is off: no stock is written")
      else optional("IMPORT_AUTOMATION_STOCK", "off#{origin('IMPORT_AUTOMATION_STOCK')}: the scheduled run writes no stock")
      end
      whole("IMPORT_AUTOMATION_STOCK_PER_RUN", FeedSettings.import_automation_stock_per_run, "1 to 50")
      whole("IMPORT_AUTOMATION_STOCK_PER_DAY", FeedSettings.import_automation_stock_per_day, "1 to 500")
      for_stock("Shop for the stock", "IMPORT_AUTOMATION_SHOP does not name the configured shop: no stock is written") unless FeedSettings.import_automation_shop_named?
      if (stop = AutomationStop.active)
        for_stock("Writes stop (stock)", "in force since #{at(stop.created_at)}: no stock is written until an administrator releases it")
      end
      today = ScheduledMaintenance.today(@now).of_stock
      ok("Stock writes today", "#{today.counted.count} of #{FeedSettings.import_automation_stock_per_day} counted (#{today.count} attempted, cuts to 0 included)")
      places
      doubts = ScheduledMaintenance.doubts_on(FeedSettings.business_day(@now))
      if doubts >= Imports::Automation::Maintenances::DOUBTS_A_DAY
        missing("Stock doubts today", "#{doubts} failed, not known or not shown as written: no further stock is written today", need: :health)
      end
      doubts = Imports::Automation::MaintenanceCheck.new(now: @now).in_doubt
      return if doubts.empty?

      missing("Stock in doubt", "prepared #{doubts.size == 1 ? 'product' : 'products'} #{doubts.join(', ')}: a stock write of the scheduled run failed, did not read back " \
                                "or has no outcome; a person runs \"Check stock and prices\" for each", need: :health)
    end

    # The prices, by themselves (docs/IMPORT.md, #30, part 2): the owner's
    # switch, which needs the stock's, and what its attempts recorded. The
    # shop, the stop and the limits are the stock's, said there.
    def scheduled_prices
      if FeedSettings.import_automation_keeps_prices?
        ok("IMPORT_AUTOMATION_PRICES", "on: the scheduled run writes prices that rose, costs, a warehouse location a person set, and the discounts a person entered")
      elsif FeedSettings.import_automation_prices?
        missing("IMPORT_AUTOMATION_PRICES", "on, but #{FeedSettings.import_automation_stock? ? 'the stage is off' : 'IMPORT_AUTOMATION_STOCK is off'}: no price is written", need: :prices)
      else optional("IMPORT_AUTOMATION_PRICES", "off#{origin('IMPORT_AUTOMATION_PRICES')}: the scheduled run writes no price and no discount")
      end
      today = ScheduledMaintenance.today(@now).of_prices
      ok("Price writes today", "#{today.prices_counted.count} of #{FeedSettings.import_automation_stock_per_day} counted (#{today.count} attempted, ends of discounts included)")
      check = Imports::Automation::PriceCheck
      found = check.new(now: @now).summary
      told = (check::KINDS.map { |kind| "#{found[kind]} #{check::LABELS.fetch(kind)}" } + found["waiting"].map { |code, count| "#{count} waiting: #{check::LABELS.fetch(code)}" }).join(", ")
      ok("Prices due now", told)
      doubts = ScheduledMaintenance.price_doubts_on(FeedSettings.business_day(@now))
      if doubts >= Imports::Automation::Prices::DOUBTS_A_DAY
        missing("Price doubts today", "#{doubts} failed, not known or not shown as written: no further price is written today", need: :health)
      end
      return if found["in_doubt"].empty?

      missing("Prices in doubt", "prepared #{found['in_doubt'].size == 1 ? 'product' : 'products'} #{found['in_doubt'].join(', ')}: a price write of the scheduled run did not read back, " \
                                 "or failed #{check::TRIES} times; a person runs \"Check stock and prices\" for each", need: :health)
    end

    # StoreMate over its API (#21; docs/SHOPIFY.md, "StoreMate over its
    # API"): whether it is read, when it was last asked and what came of it.
    # The host is said to be set, never shown. And which source counts, the
    # readings or the uploads a person confirms, and whether a reading waits.
    def storemate
      on = FeedSettings.storemate_reading?
      if on then ok("STOREMATE_READING", "on#{origin('STOREMATE_READING')}: StoreMate's units are read and kept")
      else optional("STOREMATE_READING", "off#{origin('STOREMATE_READING')}: StoreMate is not asked")
      end
      need = (:health if on)
      presence("STOREMATE_API_TOKEN", absent: "not set: StoreMate is not asked", need: need)
      if FeedSettings.storemate_api_host then ok("STOREMATE_API_HOST", "set#{origin('STOREMATE_API_HOST')}")
      elsif set?("STOREMATE_API_HOST") then missing("STOREMATE_API_HOST", "set, but not a public host name: StoreMate is not asked", need: :health)
      elsif on then missing("STOREMATE_API_HOST", "not set: StoreMate is not asked", need: :health)
      else optional("STOREMATE_API_HOST", "not set: StoreMate is not asked")
      end
      storemate_reading(on)
      storemate_source(on)
      storemate_counts(on)
    end

    # The own units by the app and by StoreMate, compared: shown and used for
    # nothing yet, so a difference is no fault. One that stands still is.
    def storemate_counts(on)
      label = "Own units by StoreMate"
      found = Stock::Storemate::Comparison.new.numbers
      return optional(label, "the import keeps the stock of no variant") if found["all"].zero?

      last = found["counted_at"]
      text = last ? "counted last #{at(last)}: of #{found['all']} variants the import keeps, #{found['different']} differ from what it counts itself, #{found['doubt']} are in doubt, #{found['not_counted']} have no count; only shown" : "none of the #{found['all']} variants the import keeps is counted yet"
      return optional(label, text) unless on

      late = last.nil? || @now - last > StoremateUpload::READING_OLD_AFTER
      late ? missing(label, "#{text}; no reading of StoreMate counted them in the last #{duration(StoremateUpload::READING_OLD_AFTER)}", need: :health) : ok(label, text)
    end

    def storemate_source(on)
      waiting = StoremateUpload.waiting
      missing("Waiting reading of StoreMate", "read #{at(waiting.created_at)}, far from the one before it: a person answers on the page \"Purchases\"", need: :health) if waiting
      used = "#{FeedSettings.storemate_source}#{origin('STOREMATE_SOURCE')}"
      return ok("STOREMATE_SOURCE", "#{used}: proposals and stock files rest on the export a person uploaded") unless FeedSettings.storemate_api_counts?

      kept = StoremateUpload.reading
      wrong = if kept.nil? then "there is no good reading"
      elsif kept.old?(@now) then kept.known_until ? "StoreMate knew the sales until #{at(kept.known_until)}, longer than a day ago" : "StoreMate does not say until when it knows the sales"
      elsif !on then "STOREMATE_READING is off, so nothing is proposed once the last reading is a day old"
      end
      return ok("STOREMATE_SOURCE", "#{used}: proposals and stock files rest on the last good reading") unless wrong

      missing("STOREMATE_SOURCE", "#{used}: proposals and stock files rest on the readings, and #{wrong}", need: :health)
    end

    def storemate_reading(on)
      label = "Last reading of StoreMate"
      last = StoremateUpload.last_reading
      kept = StoremateUpload.reading
      good = kept ? "the last good one #{at(kept.last_read_at)}, #{storemate_answer(kept)}" : "there is no good one yet"
      if last.nil? then text = "none yet: bin/rails storemate:read makes one (the Scheduler entry, every hour at :20)"
      elsif last.state == "refused" then text = "#{at(last.last_read_at)}, refused: #{last.refusal} #{good.upcase_first}"
      else text = "#{at(last.last_read_at)}, #{storemate_answer(last)}"
      end
      return optional(label, text) unless on

      good_at = StoremateUpload.last_good_at
      old = good_at && @now - good_at > StoremateUpload::READING_OLD_AFTER
      if last.nil? || last.state == "refused" then missing(label, text, need: :health)
      elsif old then missing(label, "#{text}: longer ago than #{duration(StoremateUpload::READING_OLD_AFTER)}, so the Scheduler entry is missing or failing", need: :health)
      else ok(label, text)
      end
    end

    def storemate_answer(reading)
      sales = reading.sales_known_until ? "sales known until #{reading.sales_known_until.utc.strftime('%Y-%m-%d %H:%M UTC')}" : "not stated until when sales are known"
      "#{reading.summary['units']} units of #{reading.purchases_count} purchases, #{sales}, orders it could not load: #{reading.failed_sales_count}"
    end

    # "Released in China" (#168): it runs under the stock's switch and holds back nothing of the stock.
    def places
      found = Imports::Automation::PlaceCheck.new(now: @now).summary
      return optional("Released in China", "the shop's warehouse locations \"In Production\" and \"Released in China\" are not among the entries read last: none is set") unless found["entries"]

      waiting = found["waiting"].map { |code, count| "#{count} #{Imports::Automation::PlaceCheck::LABELS.fetch(code)}" }.join(", ")
      told = "#{found['due']} would be set now, #{"waiting: #{waiting}; " if waiting.present?}#{found['unread']} to be read first, #{ScheduledMaintenance.today(@now).of_place.count} written alone today"
      return ok("Released in China", told) if found["given_up"].empty?

      optional("Released in China", "#{told}; given up after #{ShopProduct::PLACE_TRIES} tries: prepared #{found['given_up'].join(', ')}, a person sets it")
    end

    def webhook
      if set?("SHOPIFY_WEBHOOK_SECRET") then ok("SHOPIFY_WEBHOOK_SECRET", "set")
      elsif FeedSettings.shopify_client_secret
        optional("SHOPIFY_WEBHOOK_SECRET", "not set: the client secret checks the deliveries, as a subscription in the app's configuration needs; " \
                                           "one entered in the shop's admin needs the key its page shows")
      else
        optional("SHOPIFY_WEBHOOK_SECRET", "not set, and no client secret: no delivery is taken")
      end
      last = StockWebhookEvent.maximum(:received_at)
      return optional("Last delivery", "none yet: no subscription, or nothing changed since it was entered (#30 needs one, stage 1 does not)") unless last

      ok("Last delivery", at(last))
      ok("Deliveries in 24 hours", StockWebhookEvent.where(received_at: (@now - 24.hours)..).count.to_s)
      unrecorded = StockWebhookEvent.where(applied_at: nil, received_at: ...(@now - UNRECORDED)).count
      if unrecorded.zero? then ok("Recorded by a job", "every delivery older than #{duration(UNRECORDED)}")
      else missing("Recorded by a job", "#{unrecorded} taken more than #{duration(UNRECORDED)} ago are not recorded: are the jobs running?", need: :health)
      end
    end

    def jobs
      raw = BootSettings.raw("SOLID_QUEUE_IN_PUMA").to_s.strip
      in_puma = BootSettings.solid_queue_in_puma?
      started = started_source("SOLID_QUEUE_IN_PUMA")
      if in_puma then ok("SOLID_QUEUE_IN_PUMA", "#{raw.presence || 'not set'}#{started}: the web dyno runs the jobs, in Puma (the default)")
      else ok("SOLID_QUEUE_IN_PUMA", "#{raw}#{started}: the web dyno does not run them; a worker dyno does (bin/jobs)")
      end
      plain("JOB_THREADS")
      plain("WEB_CONCURRENCY")
      plain("RAILS_MAX_THREADS")
      pool = BootSettings.source("DB_POOL") == :default ? ": RAILS_MAX_THREADS + JOB_THREADS + 5" : started_source("DB_POOL")
      ok("DB_POOL", "#{ActiveRecord::Base.connection_pool.size} connections a process#{pool}")
      processes(in_puma)
      failed_jobs
      waiting_jobs
    end

    def processes(in_puma)
      threshold = SolidQueue.process_alive_threshold
      alive = SolidQueue::Process.where(last_heartbeat_at: (@now - threshold)..)
      count = alive.count
      if count.zero?
        where = in_puma ? "" : "; is the worker dyno running (heroku ps:scale worker=1)?"
        return missing("Job processes", "none sent a heartbeat in the last #{duration(threshold)}: what the admin interface queues waits#{where}", need: :health)
      end

      kinds = alive.group(:kind).count.sort.map { |kind, number| "#{kind} #{number}" }.join(", ")
      hosts = alive.distinct.count(:hostname)
      ok("Job processes", "#{count} with a heartbeat in the last #{duration(threshold)} (#{kinds}) on #{hosts} #{hosts == 1 ? 'host' : 'hosts'}; " \
                          "which dyno is not recorded, SOLID_QUEUE_IN_PUMA says where they should run")
    end

    def failed_jobs
      recent = SolidQueue::FailedExecution.where(created_at: (@now - 24.hours)..)
      count = recent.count
      older = SolidQueue::FailedExecution.count - count
      if count.zero?
        ok("Failed jobs", "none in the last 24 hours#{" (#{older} older are kept)" if older.positive?}")
      else
        classes = recent.joins(:job).group("solid_queue_jobs.class_name").count.sort.map { |name, number| "#{name} #{number}" }.join(", ")
        missing("Failed jobs", "#{count} in the last 24 hours: #{classes}", need: :health)
      end
    end

    def waiting_jobs
      oldest = SolidQueue::ReadyExecution.minimum(:created_at)
      return ok("Jobs waiting", "none") unless oldest

      count = SolidQueue::ReadyExecution.count
      if @now - oldest > WAITING then missing("Jobs waiting", "#{count}, the oldest since #{at(oldest)}: no process takes them", need: :health)
      else ok("Jobs waiting", "#{count}, the oldest for #{duration(@now - oldest)}")
      end
    end

    def mail
      address = FeedSettings.smtp_address.to_s.strip
      if address.empty?
        optional("SMTP_ADDRESS", "not set: no mail is sent (not needed for stage 1; the daily report is stored, not sent)")
      else
        ok("SMTP_ADDRESS", "#{address.truncate(80)}#{origin('SMTP_ADDRESS')}")
        port = FeedSettings.smtp_port
        ok("SMTP_PORT", "#{port}, #{FeedSettings.smtp_encryption(port)}#{origin('SMTP_PORT')}")
      end
      presence("SMTP_USERNAME")
      presence("SMTP_PASSWORD")
      presence("MAIL_FROM", absent: "not set: the default sender is used")
      sender_address
      presence("REPORT_TO")
      report_recipients
      last_report
    end

    # Whether the mailer can use the address in MAIL_FROM, and what is likely
    # wrong with it where it cannot (#62): in words, never a part of the
    # value. No line where the default sender is used because nothing is set.
    def sender_address
      if FeedSettings.source("MAIL_FROM") == :page_invalid
        missing("Sender address", "the saved value is no longer accepted: the default sender is used", need: :health)
      elsif !set?("MAIL_FROM") then nil
      elsif FeedSettings.mail_from_usable? then ok("Sender address", "one valid address")
      else missing("Sender address", "MAIL_FROM holds no address the mailer can use: #{sender_fault}", need: :health)
      end
    end

    QUOTES = %w[" ' “ ” „ ‘ ’ ‚ « »].freeze

    def sender_fault
      value = FeedSettings.mail_from.strip
      if value.length > 1 && value.start_with?(*QUOTES) && value.end_with?(*QUOTES)
        "there are quotes around the whole value, take them out (Heroku's dashboard keeps them)"
      elsif value.exclude?("@") then "it has no @"
      elsif FeedSettings.mail_from_entries.many?
        "more than one is read from it, enter one (a name with a comma needs quotes around the name)"
      else "enter an address, or a name and an address in angle brackets; a name with a comma or a colon needs quotes around it"
      end
    end

    # How many of REPORT_TO's entries are addresses: a count, never a part of one.
    def report_recipients
      count = FeedSettings.report_recipients.size
      if count.positive? then ok("Report recipients", "#{count} valid #{count == 1 ? 'address' : 'addresses'}")
      elsif set?("REPORT_TO") then missing("Report recipients", "none of its entries is an address: the daily report is stored, not sent", need: :health)
      else optional("Report recipients", "none: the daily report is stored, not sent")
      end
    end

    def last_report
      report = DailyReport.order(:day).last
      return optional("Last daily report", "none stored yet: bin/rails report:send builds and stores one, also without mail") if report.nil?

      text = "#{report.day.iso8601}: #{report_status(report)}"
      if report.failed? || report.unknown? || (report.sending? && @now - report.updated_at > SENDING)
        missing("Last daily report", text, need: :health)
      elsif FeedSettings.mail_configured? && FeedSettings.report_recipients.any? && report.day < FeedSettings.business_day(@now) - 1
        missing("Last daily report", "#{text}; none since, although mail and its recipients are set: is the Scheduler entry there?", need: :health)
      else ok("Last daily report", text)
      end
    end

    def report_status(report)
      case report.status
      when "sent" then "sent at #{at(report.sent_at)} to #{report.recipients} #{report.recipients == 1 ? 'recipient' : 'recipients'}"
      when "built"
        reason = { "no_recipient" => "no recipient", "mail_not_configured" => "mail is not configured" }[report.not_sent_reason]
        "stored, not sent#{": #{reason}" if reason}"
      when "sending" then "a delivery began #{at(report.updated_at)} and has not ended"
      when "failed" then "refused after #{report.attempts} #{report.attempts == 1 ? 'attempt' : 'attempts'} (#{report.error&.dig('class')})"
      when "unknown" then "the outcome of its delivery is unknown: it may have arrived (bin/rails report:send AGAIN=yes sends it again)"
      end
    end

    # Where the settings come from (FeedSettings::Registry): how many from
    # the settings page and from Heroku, the Heroku variables a saved value
    # overrides, a saved value that is no longer accepted (its default
    # holds), a Heroku value the page would not accept (read as before), and
    # what this process started with. A secret is never among them, and a
    # personal value is named, never shown.
    def settings
      movable = FeedSettings::Registry.movable
      sources = movable.to_h { |definition| [ definition.key, FeedSettings.source(definition.key) ] }
      counts = sources.values.tally
      ok("Sources", "#{counts.fetch(:page, 0) + counts.fetch(:page_invalid, 0)} saved on the settings page, #{counts.fetch(:heroku, 0)} from Heroku, " \
                    "#{counts.fetch(:default, 0)} at their default (of #{movable.size})")
      overridden = movable.select { |definition| %i[page page_invalid].include?(sources[definition.key]) && FeedSettings.heroku(definition.key).to_s.strip.present? }
      if overridden.any?
        optional("Overridden in Heroku", "#{overridden.map(&:key).join(', ')}: a value saved on the page holds; the config vars can be removed")
      else
        ok("Overridden in Heroku", "none")
      end
      invalid = movable.select { |definition| sources[definition.key] == :page_invalid }
      if invalid.any?
        missing("Saved values", "#{invalid.map(&:key).join(', ')}: no longer accepted, so each one's default holds, not Heroku's value; save a valid one",
                need: :health)
      end
      not_accepted(movable.select { |definition| sources[definition.key] == :heroku })
      owners
      boot_reading
    end

    # How many administrators are marked as owner: a count, never who.
    def owners
      count = AdminUser.where(owner: true).count
      if count.zero?
        optional("Owners", "none: owner switches can be changed in Heroku only (bin/rails admin:owner)")
      else
        ok("Owners", count.to_s)
      end
    end

    def not_accepted(from_heroku)
      refused = from_heroku.reject { |definition| FeedSettings::Types.valid?(definition, FeedSettings.heroku(definition.key)) }
      return ok("Heroku values", "the settings page would accept each") if refused.empty?

      optional("Heroku values", "the settings page would not accept #{refused.map(&:key).join(', ')}: each is read as before; save a valid value on the page")
    end

    # The settings read when a process starts: whether this one read them
    # from the table, and where a saved value waits for the next start.
    def boot_reading
      label = "Read at the start"
      case BootSettings.state
      when :read then ok(label, "this process read the six process settings from the settings table")
      when :environment then ok(label, "outside production the process settings come from the environment")
      else missing(label, "the settings table could not be read (#{BootSettings.reason}): the process settings come from Heroku, else their default", need: :health)
      end
      waiting = FeedSettings::Registry.at_start.select do |definition|
        FeedSettings::Started.recorded?(definition.key) && FeedSettings.source(definition.key) == :page &&
          FeedSettings::Started.value(definition.key).to_s != FeedSettings.raw(definition.key).to_s
      end
      optional("After a restart", "#{waiting.map(&:key).join(', ')}: saved on the page, in effect from the next start of the process") if waiting.any?
    end

    # --- the verdict ----------------------------------------------------------------

    # [the verdict's lines, [the next steps, what comes later]]
    def conclusion(lines)
      blocking = lines.select { |line| line.mark == :missing && line.need == :stage_one }
      for_drafts = lines.select { |line| line.mark != :ok && line.need == :stage_two }
      for_stock = lines.select { |line| line.mark != :ok && line.need == :stock }
      others = lines.select { |line| line.mark == :missing && %i[stage_one stage_two stock prices].exclude?(line.need) }
      stage = "Stage 1 (dry_run)"
      verdict = [
        if blocking.any? then Line.new(:missing, stage, "not ready. Missing: #{blocking.map(&:label).uniq.join(', ')}", :stage_one)
        elsif stage_on? then Line.new(:ok, stage, "ready: it is on, and the Scheduler runs it", nil)
        else Line.new(:ok, stage, "ready to be switched on: IMPORT_AUTOMATION is off", nil)
        end,
        stage_two_verdict(blocking + for_drafts),
        stock_verdict(blocking + for_stock),
        prices_verdict(blocking + for_stock),
        stage_three_verdict(blocking + for_drafts)
      ]
      verdict << Line.new(:missing, "Needs a look", "#{others.map(&:label).uniq.join(', ')} (not needed for stage 1)", :health) if others.any?
      [ verdict, next_steps(blocking.map(&:label).uniq) ]
    end

    # Stage 2 needs what stage 1 needs, and its own: the shop named, no stop,
    # no missing scope. Not ready is a !! only where the stage is drafts.
    def stage_two_verdict(open)
      label = "Stage 2 (drafts)"
      missing_text = "not ready. Missing: #{open.map(&:label).uniq.join(', ')}"
      if open.any? && drafts_on? then Line.new(:missing, label, "#{missing_text}: it creates no draft", :stage_two)
      elsif open.any? then Line.new(:optional, label, missing_text, nil)
      elsif drafts_on? then Line.new(:ok, label, "on: it creates drafts, at most #{FeedSettings.import_automation_drafts_per_run} a run and " \
                                                 "#{FeedSettings.import_automation_drafts_per_day} a business day", nil)
      else Line.new(:ok, label, "ready to be switched on: the owner's word, then IMPORT_AUTOMATION=drafts (docs/HEROKU_DEPLOYMENT.md, \"Switching on stage 2\")", nil)
      end
    end

    # Stage 3 needs what stage 2 needs, and nothing of its own (#29). Not
    # ready is a !! only where the stage is activate.
    def stage_three_verdict(open)
      label = "Stage 3 (activate)"
      missing_text = "not ready. Missing: #{open.map(&:label).uniq.join(', ')}"
      switch = "the owner's word, then IMPORT_AUTOMATION=activate (docs/HEROKU_DEPLOYMENT.md, \"Switching on stage 3\")"
      if open.any? && activations_on? then Line.new(:missing, label, "#{missing_text}: it activates no draft", :stage_two)
      elsif open.any? then Line.new(:optional, label, missing_text, nil)
      elsif activations_on?
        Line.new(:ok, label, "on: it activates the drafts it created itself once they are #{FeedSettings.import_automation_activate_after_hours} hours old, " \
                             "at most #{FeedSettings.import_automation_activations_per_run} a run and #{FeedSettings.import_automation_activations_per_day} a business day", nil)
      elsif drafts_on? then Line.new(:ok, label, "ready to be switched on: #{switch}", nil)
      else Line.new(:optional, label, "ready to be switched on once stage 2 runs: #{switch}", nil)
      end
    end

    # The stock by itself needs what stage 1 needs, and its own: the shop
    # named and no stop (docs/HEROKU_DEPLOYMENT.md, "Letting the scheduled
    # run keep the stock"). Not ready is a !! only where the switch is on.
    def stock_verdict(open)
      label = "Stock by itself"
      on = FeedSettings.import_automation_keeps_stock?
      if open.any? && on then Line.new(:missing, label, "not ready. Missing: #{open.map(&:label).uniq.join(', ')}: it writes no stock", :stock)
      elsif open.any? && FeedSettings.import_automation_stock? then Line.new(:missing, label, "not ready. Missing: #{open.map(&:label).uniq.join(', ')}", :stock)
      elsif open.any? then Line.new(:optional, label, "off; not ready. Missing: #{open.map(&:label).uniq.join(', ')}", nil)
      elsif on then Line.new(:ok, label, "on: it keeps the stock, at most #{FeedSettings.import_automation_stock_per_run} products a run and " \
                                         "#{FeedSettings.import_automation_stock_per_day} a business day, a cut to 0 not counted", nil)
      else Line.new(:ok, label, "off; ready to be switched on: the owner's word, then IMPORT_AUTOMATION_STOCK=true " \
                                "(docs/HEROKU_DEPLOYMENT.md, \"Letting the scheduled run keep the stock\")", nil)
      end
    end

    # The prices need what the stock by itself needs, and its switch. Not
    # ready is a !! only where the switch is on.
    def prices_verdict(open)
      label = "Prices by themselves"
      lacking = open.map(&:label).uniq
      lacking << "IMPORT_AUTOMATION_STOCK=true" unless FeedSettings.import_automation_stock?
      if lacking.any?
        text = "not ready. Missing: #{lacking.join(', ')}"
        return FeedSettings.import_automation_prices? ? Line.new(:missing, label, "#{text}: it writes no price", :prices) : Line.new(:optional, label, "off; #{text}", nil)
      end
      if FeedSettings.import_automation_keeps_prices?
        Line.new(:ok, label, "on: it writes the prices, at most #{FeedSettings.import_automation_stock_per_run} products a run and #{FeedSettings.import_automation_stock_per_day} a business day, " \
                             "counted apart from the stock, the end of a discount not counted", nil)
      else
        Line.new(:ok, label, "off; ready to be switched on: the owner's word, then IMPORT_AUTOMATION_PRICES=true (docs/HEROKU_DEPLOYMENT.md, \"Letting the scheduled run write the prices\")", nil)
      end
    end

    # The checklist's steps (docs/HEROKU_DEPLOYMENT.md, "Switching on stage 1")
    # that are still open, in its order.
    def next_steps(open)
      credentials = open & %w[SHOPIFY_SHOP_DOMAIN SHOPIFY_CLIENT_ID SHOPIFY_CLIENT_SECRET SEAL_API_TOKEN OPENAI_API_KEY]
      entries = open.grep(/\A\w+:\w+ \(/)
      models = open.grep(/MODEL\z|\ADescription model\z/)
      settings = open - credentials - entries - models - [ "Active suppliers", "libvips" ]
      steps = []
      if credentials.any?
        steps << "Set #{credentials.join(', ')}, each from where it is issued: heroku config:set #{credentials.map { |name| "#{name}=<value>" }.join(' ')} (step 1)."
      end
      if open.include?("Active suppliers") || models.any?
        steps << "Run heroku run bin/rails db:seed: it creates the FNC supplier row and copies the model prices of config/ai_model_prices.yml " \
                 "(the release phase runs it on every deploy).#{" A model that has no price there cannot be used: choose one that has (#{models.join(', ')})." if models.any?}"
      end
      steps << "Make libvips work on the dyno: the content review needs it (step 4)." if open.include?("libvips")
      unless stage_on?
        steps << "Run heroku run bin/rails images:check PRODUCT=<supplier product ID> once, on a dyno of the size the Scheduler uses, and record what it says (step 4)."
      end
      steps << "Add or repair the Scheduler entries #{entries.join(', ')} (step 5)." if entries.any?
      if settings.any?
        values = { "IMPORT_AUTOMATION_SINCE" => "<YYYY-MM-DD>", "IMPORT_AI_ENABLED" => "true" }
        steps << "Save the settings of stage 1 on the settings page (/admin/settings), or set them on the app: " \
                 "heroku config:set #{settings.map { |name| "#{name}=#{values.fetch(name, '<amount>')}" }.join(' ')} (step 6)."
      end
      if open.empty? && !stage_on?
        steps << "Add the Scheduler entry bin/rails imports:automate (every hour at :30) if it is not there, then set the stage " \
                 "on the settings page (/admin/settings), or on the app: heroku config:set IMPORT_AUTOMATION=dry_run (steps 5 and 6)."
        steps << "Run it once by hand and read what it prints: heroku run bin/rails imports:automate (step 7)."
      end
      steps << "Watch it: heroku logs --tail --process-type scheduler, and /admin/import_runs (step 8)." if open.empty? && stage_on?
      later = []
      later << "For #30, not for stage 1: the webhook subscription (step 9); no delivery has come in yet." unless StockWebhookEvent.exists?
      if @fingerprints_left.to_i.positive?
        later << "For successor listings (#20), not for stage 1: bin/rails imports:fingerprints, again with AFTER until nothing is left " \
                 "(#{@fingerprints_left} #{@fingerprints_left == 1 ? 'photo lacks' : 'photos lack'} a visual fingerprint)."
      end
      report = report_needs
      later << "For the daily report (#23), not for stage 1: #{report.to_sentence} (section 15)." if report.any?
      [ steps, later ]
    end

    # What the daily report still needs to be sent: the SMTP settings, a
    # sender, recipients, and the Scheduler entry of the daily run, which
    # sends it and has stored no report of today or yesterday.
    def report_needs
      needs = []
      needs << "the SMTP settings (SMTP_ADDRESS, SMTP_USERNAME, SMTP_PASSWORD)" unless FeedSettings.mail_configured?
      needs << "MAIL_FROM" unless set?("MAIL_FROM") && FeedSettings.mail_from_usable?
      needs << "REPORT_TO" if FeedSettings.report_recipients.empty?
      today = FeedSettings.business_day(@now)
      needs << "the Scheduler entry bin/rails daily:run (every hour at :30)" unless DailyReport.where(day: (today - 1)..today).exists?
      needs
    end

    # --- the text -------------------------------------------------------------------

    def render
      lines = @sections.flat_map(&:last)
      verdict, (steps, later) = conclusion(lines)
      width = (lines + verdict).map { |line| line.label.length }.max
      text = [
        "ops:check, #{@now.utc.strftime('%Y-%m-%d %H:%M UTC')}, #{Rails.env}",
        "It reads the environment and the database only: it sends no request, changes nothing and prints no secret (a credential is \"set\" or \"not set\").",
        "Marks: ok in place; !! missing, too old or failing; -- not needed for stage 1, or optional and not set."
      ]
      @sections.each do |title, section|
        text << "" << "== #{title}"
        text.concat(section.map { |line| row(line, width) })
      end
      text << "" << "== Verdict"
      text.concat(verdict.map { |line| row(line, width) })
      text << "" << "== Next steps"
      text << "Nothing is open for stage 1." if steps.empty?
      text.concat(steps.each_with_index.map { |step, index| "#{index + 1}. #{step}" })
      text.concat(later.map { |step| "#{MARKS[:optional]}  #{step}" })
      text.join("\n")
    end

    def row(line, width) = "#{MARKS.fetch(line.mark)}  #{line.label.ljust(width)}  #{line.text}"

    # A part that could not be read is said, and the rest is still checked.
    # Only the error's class: its message could carry a part of a setting.
    def section(title)
      @lines = []
      yield
    rescue StandardError => e
      missing("(this part)", "could not be read (#{e.class.name}); the rest was checked", need: :health)
    ensure
      @sections << [ title, @lines ]
    end

    def ok(label, text) = @lines << Line.new(:ok, label, text, nil)
    # What stage 2 needs: a !! while it is on, otherwise a -- that still
    # makes its verdict "not ready".
    def for_stage_two(label, text) = drafts_on? ? missing(label, text, need: :stage_two) : @lines << Line.new(:optional, label, text, :stage_two)
    def optional(label, text) = @lines << Line.new(:optional, label, text, nil)
    # What the stock by itself needs: a !! while its switch is on, otherwise
    # a -- that still makes its verdict "not ready".
    def for_stock(label, text) = FeedSettings.import_automation_stock? ? missing(label, text, need: :stock) : @lines << Line.new(:optional, label, text, :stock)
    def missing(label, text, need:) = @lines << Line.new(:missing, label, text, need)

    # A secret or a personal value: whether it is set, nothing else.
    def presence(name, absent: "not set", need: nil)
      if set?(name) then ok(name, "set")
      elsif need then missing(name, absent, need: need)
      else optional(name, absent)
      end
    end

    # A whole number with a default and a range.
    def whole(name, effective, range, unit = nil)
      shown = [ effective, unit ].compact.join(" ")
      raw = FeedSettings.raw(name).to_s.strip
      case FeedSettings.source(name)
      when :default then ok(name, "#{shown} (default)")
      when :page_invalid then missing(name, "the saved value is no longer accepted: in effect #{shown} (default, #{range})", need: :health)
      else
        if raw.match?(/\A-?\d+\z/) && raw.to_i == effective then ok(name, "#{shown}#{origin(name)}")
        # Only Heroku holds a value outside the range: the page refuses one,
        # and a saved value it no longer accepts is the branch above.
        else missing(name, "set to #{raw.truncate(24)}: in effect #{shown} (#{range})", need: :health)
        end
      end
    end

    # A setting read when the process starts (BootSettings): what this
    # process started with, and from where.
    def plain(name) = ok(name, "#{BootSettings.value(name).truncate(24)}#{started_source(name)}")

    def started_source(name)
      source = BootSettings.source(name)
      source == :page_invalid ? " (default: the saved value is no longer accepted)" : " (#{SOURCES.fetch(source)})"
    end

    # Whether a setting has a value in effect other than its default: the
    # environment's for a secret, as the app reads it for any other.
    def set?(name)
      definition = FeedSettings::Registry[name]
      value = definition&.movable? ? FeedSettings.raw(name) : ENV[name]
      value.to_s.strip.present?
    end

    def origin(name)
      source = FeedSettings.source(name)
      source == :page_invalid ? " (default: the saved value is no longer accepted)" : " (#{SOURCES.fetch(source)})"
    end
    def production? = Rails.env.production?
    # Stage 2 includes what stage 1 does, and stage 3 what stage 2 does.
    def stage_on? = FeedSettings.import_automation_stage != "off"
    def drafts_on? = FeedSettings.import_automation_creates_drafts?
    def activations_on? = FeedSettings.import_automation_activates?

    def described(run)
      took = run.finished_at && " in #{duration(run.finished_at - run.started_at)}"
      "#{run.status}#{took}, started #{at(run.started_at)}"
    end

    def at(time) = "#{time.utc.strftime('%Y-%m-%d %H:%M UTC')} (#{ago(@now - time)})"

    def ago(seconds)
      seconds < 60 ? "less than a minute ago" : "#{duration(seconds)} ago"
    end

    def duration(seconds)
      seconds = seconds.to_i
      minutes, hours = seconds % 3600 / 60, seconds / 3600
      return "#{seconds} s" if seconds < 60
      return "#{seconds / 60} min#{" #{seconds % 60} s" if seconds < 600 && (seconds % 60).positive?}" if seconds < 3600
      return "#{hours} h#{" #{minutes} min" if minutes.positive?}" if seconds < 3 * 86_400

      "#{seconds / 86_400} days"
    end
  end
end
