# Central settings. Every value has a safe default so the application boots
# without configuration; see docs/ENVIRONMENT.md.
#
# Each reader parses the text raw(key) gives (#76): the value saved on the
# settings page, else the environment's (Heroku's config var), else nothing,
# so that the reader's default holds. With no row in `settings` every reader
# reads the environment, as it always did. The registry
# (FeedSettings::Registry) describes every setting; the secrets are read from
# the environment only (AGENTS.md, rule 10).
module FeedSettings
  module_function

  DEFAULT_USER_AGENT = "HandsomeCakeSupplierFeed/1.0 (supplier catalog synchronisation)".freeze

  # The text a reader parses: the page's value where the page would still
  # accept it; the empty string where it would not any more, so that the
  # reader's default holds and never the environment's value (a release that
  # narrows a range must not switch something on); else the environment's.
  # A key the registry does not know reads the environment alone.
  def raw(key)
    return ENV[key] if environment_only? || !Registry[key]&.movable?

    stored = Store.value(key)
    return ENV[key] if stored.nil?

    result = Types.cast(Registry[key], stored)
    return result.value if result.ok?

    Invalid.note(key)
    ""
  end

  # Where the value in effect comes from: :page, :page_invalid (saved, no
  # longer accepted: the default holds), :heroku or :default.
  def source(key)
    if !environment_only? && Registry[key]&.movable? && !(stored = Store.value(key)).nil?
      Types.valid?(Registry[key], stored) ? :page : :page_invalid
    elsif ENV[key].to_s.strip.present? then :heroku
    else :default
    end
  end

  # The environment's value of a setting, as Heroku holds it: for the page
  # and ops:check, which say where it differs from what is in effect.
  def heroku(key) = ENV[key]

  # Reads the environment alone within the block: for what reads a setting
  # while the process starts, when the table may not exist yet.
  def environment_only
    previous = ActiveSupport::IsolatedExecutionState[:feed_settings_environment_only]
    ActiveSupport::IsolatedExecutionState[:feed_settings_environment_only] = true
    yield
  ensure
    ActiveSupport::IsolatedExecutionState[:feed_settings_environment_only] = previous
  end

  def environment_only? = ActiveSupport::IsolatedExecutionState[:feed_settings_environment_only] == true

  # What a process reads while it starts (config/initializers/mail.rb): the
  # settings, or the environment alone where the database or the table
  # cannot be read (db:create, assets:precompile, the first db:migrate).
  def at_start
    yield
  rescue ActiveRecord::ActiveRecordError
    environment_only { yield }
  end

  # One set of saved values for a bounded piece of work that reads many
  # settings and must be consistent (Reports::Daily::Content). It never
  # outlives its block.
  def with_snapshot(&) = Store.with_snapshot(&)

  def scraper_user_agent = raw("SCRAPER_USER_AGENT").presence || DEFAULT_USER_AGENT
  def scraper_contact = raw("SCRAPER_CONTACT").presence

  def user_agent
    base = scraper_user_agent
    contact = scraper_contact
    contact && !base.include?(contact) ? "#{base} (+#{contact})" : base
  end

  # The product token used for robots.txt group matching (text before the first "/").
  def user_agent_token
    user_agent[/\A[^\/\s(]+/] || "HandsomeCakeSupplierFeed"
  end

  def http_open_timeout = float("HTTP_OPEN_TIMEOUT", 10)
  def http_read_timeout = float("HTTP_READ_TIMEOUT", 30)
  def http_max_retries = integer("HTTP_MAX_RETRIES", 3)
  def http_retry_base_delay = float("HTTP_RETRY_BASE_DELAY", 2)
  def http_max_backoff = float("HTTP_MAX_BACKOFF", 60)
  def http_max_retry_after = float("HTTP_MAX_RETRY_AFTER", 120)
  def http_max_response_bytes = integer("HTTP_MAX_RESPONSE_BYTES", 5_000_000)
  def http_max_redirects = integer("HTTP_MAX_REDIRECTS", 3)

  # Fallback delay between requests to one host when a supplier does not configure its own.
  def default_request_interval = float("SYNC_MIN_REQUEST_INTERVAL", 5)

  def sync_initial_pages = integer("SYNC_INITIAL_PAGES", 1)
  def sync_max_pages = integer("SYNC_MAX_PAGES", 10)
  def sync_extra_pages = integer("SYNC_EXTRA_PAGES", 1)
  def sync_boundary_run_length = integer("SYNC_BOUNDARY_RUN_LENGTH", 3)
  def sync_max_runtime_seconds = integer("SYNC_MAX_RUNTIME_SECONDS", 2400)
  def sync_detail_limit = integer("SYNC_DETAIL_LIMIT", 60)
  def refresh_batch_size = integer("REFRESH_BATCH_SIZE", 15)
  def retry_batch_size = integer("RETRY_BATCH_SIZE", 20)
  def product_max_failures = integer("PRODUCT_MAX_FAILURES", 5)
  def not_found_threshold = integer("NOT_FOUND_THRESHOLD", 3)
  def snapshot_retention_days = integer("SNAPSHOT_RETENTION_DAYS", 180)
  def robots_cache_ttl_seconds = integer("ROBOTS_CACHE_TTL_SECONDS", 86_400)

  def feeds_public? = boolean("FEEDS_PUBLIC", false)
  def admin_session_ttl_days = integer("ADMIN_SESSION_TTL_DAYS", 14)

  def api_page_size_default = integer("API_PAGE_SIZE_DEFAULT", 25)
  def api_page_size_max = integer("API_PAGE_SIZE_MAX", 100)

  # API tokens come from the environment only. API_TOKENS allows rotation
  # (comma separated); API_TOKEN is the single initial token.
  def api_tokens
    [ ENV["API_TOKEN"], *ENV["API_TOKENS"].to_s.split(",") ].filter_map { |t| t.to_s.strip.presence }.uniq
  end

  # MCP endpoint. Changes younger than the settle time are held back, so that a
  # write that commits a moment late cannot slip behind a consumer's cursor.
  def mcp_change_settle_seconds = [ integer("MCP_CHANGE_SETTLE_SECONDS", 5), 0 ].max

  # Browser origins that may call the MCP endpoint besides the application's own.
  # Requests without an Origin header (server-to-server clients) are not affected.
  def mcp_allowed_origins = list("MCP_ALLOWED_ORIGINS", %w[https://chatgpt.com])

  # Hosts an OAuth client's redirect URI may point to. Nothing else can be
  # registered or used, whoever asks.
  def oauth_redirect_hosts = list("OAUTH_REDIRECT_HOSTS", %w[chatgpt.com]).map(&:downcase)

  # A gallery image is downloaded to a temporary file to hash and analyse it
  # (Images::Download). Larger files are refused.
  def image_max_bytes = integer("IMAGE_MAX_BYTES", 25_000_000)

  # Outgoing mail. Without SMTP_ADDRESS nothing is sent (config/initializers/mail.rb).
  SMTP_ENCRYPTIONS = %w[starttls tls none].freeze

  def mail_from = raw("MAIL_FROM").presence || "HandsomeCake Supplier Feed <no-reply@localhost>"

  # The addresses the mailer reads from the sender: what the mail gem makes
  # of it, as for every mail (ApplicationMailer). One it cannot read
  # completely gives none; the mailer would send the whole text as the
  # sender, and the provider refuses it.
  def mail_from_entries
    # Rails loads the gem with Action Mailer, so not in every process (a task).
    require "mail"
    entries = Mail.new(from: mail_from).from
    entries.is_a?(Array) ? entries : []
  end

  # Whether a mail can be sent from MAIL_FROM: exactly one address is read
  # from it. The value is only read, never repaired (#62). For some names
  # with a dot and a comma the gem gives nil beside what it reads.
  def mail_from_usable?
    entries = mail_from_entries
    entries.size == 1 && entries.first.to_s.match?(URI::MailTo::EMAIL_REGEXP)
  end

  def mail_configured? = smtp_settings.present?

  def smtp_address = raw("SMTP_ADDRESS").presence
  def smtp_port = integer("SMTP_PORT", 587)
  def smtp_domain = raw("SMTP_DOMAIN").presence
  def smtp_authentication = raw("SMTP_AUTHENTICATION").presence || "plain"

  # The server's settings come from FeedSettings; the user name and the
  # password from the environment only (AGENTS.md, rule 10).
  def smtp_settings
    address = smtp_address or return nil
    port = smtp_port
    user = ENV["SMTP_USERNAME"].presence
    settings = {
      address: address, port: port, domain: smtp_domain,
      user_name: user, password: (ENV["SMTP_PASSWORD"].presence if user),
      authentication: (smtp_authentication if user),
      open_timeout: 10, read_timeout: 30
    }.compact

    # Encrypted by default, so credentials never cross the network in clear text.
    case smtp_encryption(port)
    when "tls" then settings.merge(tls: true)
    when "none" then settings.merge(enable_starttls: false, enable_starttls_auto: false)
    else settings.merge(enable_starttls: true)
    end
  end

  def smtp_encryption(port)
    value = raw("SMTP_ENCRYPTION").to_s.strip.downcase
    return value if SMTP_ENCRYPTIONS.include?(value)

    port == 465 ? "tls" : "starttls"
  end

  # The host names the app answers to (APP_HOST), read at every request by
  # the host check of production (FeedSettings::Hosts). None: every host.
  def app_hosts = host_names(raw("APP_HOST"))

  # The host names of an APP_HOST value: its entries that are not blank.
  def host_names(value) = value.to_s.split(",").filter_map { |host| host.strip.presence }

  # Host for links in mails: the first exact name in APP_HOST. An entry with
  # a leading dot stands for its subdomains, not for a host a link can name.
  def app_host = app_hosts.find { |host| !host.start_with?(".") }

  # The links in mails, read at every mail (ApplicationMailer): nil without
  # APP_HOST, so that the mailer's configured default holds.
  def mail_url_options
    host = app_host
    { host: host, protocol: "https", port: nil } if host
  end

  # The recipients of the daily report (REPORT_TO, comma separated): the
  # entries that are addresses, each once. Anything else is dropped; with
  # none left nothing is sent. There is no fallback to another address. A
  # personal value: it appears in no log, no report and no output; its one
  # row is `settings`.
  def report_recipients
    raw("REPORT_TO").to_s.split(",").filter_map { |entry| entry.strip.presence }
                    .select { |entry| entry.match?(URI::MailTo::EMAIL_REGEXP) }.uniq(&:downcase)
  end

  # The import layer's model API (docs/AI.md). Without OPENAI_API_KEY no model
  # is called. The cheapest model is the default for every kind of work; the
  # fallback model is asked only where the first answer stays uncertain.
  AI_REASONING_EFFORTS = %w[none minimal low medium high xhigh max].freeze
  AI_NO_MODEL = %w[none off false -].freeze

  def openai_api_key = ENV["OPENAI_API_KEY"].to_s.strip.presence
  def ai_configured? = openai_api_key.present?
  def ai_vision_model = text("AI_VISION_MODEL", "gpt-6-luna")
  def ai_content_model = text("AI_CONTENT_MODEL", "gpt-6-luna")
  def ai_classification_model = text("AI_CLASSIFICATION_MODEL", "gpt-6-luna")
  # The variant options (docs/AI.md, "The variant options"): not the
  # cheapest model, because its answer holds without a person where it was
  # sure and every check of code passed, and a call is small (owner,
  # 2026-12-14).
  def ai_variant_model = text("AI_VARIANT_MODEL", "gpt-6.1-terra")

  # nil when AI_FALLBACK_MODEL is "none": uncertain cases then go to a person.
  def ai_fallback_model
    model = text("AI_FALLBACK_MODEL", "gpt-6.1-terra")
    AI_NO_MODEL.include?(model.downcase) ? nil : model
  end

  def ai_reasoning_effort
    value = raw("AI_REASONING_EFFORT").to_s.strip.downcase
    AI_REASONING_EFFORTS.include?(value) ? value : "low"
  end

  def ai_request_timeout = [ float("AI_REQUEST_TIMEOUT", 120), 1.0 ].max
  def ai_max_retries = integer("AI_MAX_RETRIES", 2).clamp(0, 5)

  # Spending limits in USD. A limit of 0 allows no paid call at all.
  def ai_daily_budget_usd = decimal("AI_DAILY_BUDGET_USD", "3")
  def ai_monthly_budget_usd = decimal("AI_MONTHLY_BUDGET_USD", "30")
  def ai_max_cost_per_product_usd = decimal("AI_MAX_COST_PER_PRODUCT_USD", "0.50")
  def ai_benchmark_max_cost_usd = decimal("AI_BENCHMARK_MAX_COST_USD", "5")

  # The shop's time zone: where a day of the business, a budget day and a
  # budget month begin.
  def business_time_zone
    ActiveSupport::TimeZone[raw("BUSINESS_TIME_ZONE").to_s.strip] || ActiveSupport::TimeZone["Europe/Berlin"]
  end

  # "Today" for a day the owner counts (a purchase's date, the day of the
  # import), at a moment, now unless given. Times are UTC
  # (config.time_zone): from midnight in the shop's time zone until midnight
  # UTC, the UTC day is still the one before.
  def business_day(at = Time.current) = at.in_time_zone(business_time_zone).to_date

  # The daily run (bin/rails daily:run, Daily::Run). REPORT_TIME is the
  # local time (BUSINESS_TIME_ZONE, HH:MM) from which it sends the daily
  # report; the jobs before the report are due up to three hours earlier
  # (Daily::Schedule) and stay on the report's day only from
  # REPORT_TIME_EARLIEST on. The Scheduler entry runs at :30, so a time
  # after REPORT_TIME_LATEST would have no tick left on its day and the
  # report would never go (a day is never made up). A time outside the two,
  # or anything that is not a time, counts as REPORT_TIME_DEFAULT (owner's
  # open decision 2 of #31).
  REPORT_TIME_DEFAULT = "06:30".freeze
  REPORT_TIME_EARLIEST = "03:00".freeze
  REPORT_TIME_LATEST = "23:30".freeze

  def report_time = report_time_value || REPORT_TIME_DEFAULT

  # A REPORT_TIME that is set and counts as the default, to say so
  # (ops:check); nil otherwise.
  def report_time_invalid
    value = raw("REPORT_TIME").to_s.strip
    value.present? && report_time_value.nil? ? value.truncate(20) : nil
  end

  def report_time_value
    match = raw("REPORT_TIME").to_s.strip.match(/\A(\d{1,2}):(\d{2})\z/)
    return nil unless match && match[1].to_i <= 23 && match[2].to_i <= 59

    value = format("%02d:%02d", match[1].to_i, match[2].to_i)
    value.between?(REPORT_TIME_EARLIEST, REPORT_TIME_LATEST) ? value : nil
  end

  # How long the supplier reads of one tick of the daily run may take, in
  # seconds: below the minutes between its entry (:30) and the next hourly
  # synchronisation (:00).
  def daily_max_runtime_seconds = integer("DAILY_MAX_RUNTIME_SECONDS", 1500).clamp(60, 3000)

  # The import layer's preparation of products (docs/IMPORT.md). The
  # deterministic steps need no setting. A model is asked during the
  # preparation only when this switch is on, and a key is set.
  def import_ai_enabled? = boolean("IMPORT_AI_ENABLED", false)
  def import_step_max_attempts = integer("IMPORT_STEP_MAX_ATTEMPTS", 3).clamp(1, 10)

  # Whether a preparation joins a successor listing into its product of the
  # shop by itself where the rule and the evidence agree (owner, 2026-12-13;
  # docs/IMPORT.md, "A successor listing"). Off: everything is found, compared
  # and shown, and a person joins. Only an owner sets it: on the settings page
  # (an administrator marked as owner, with the password) or on the app.
  def import_join_successors? = boolean("IMPORT_JOIN_SUCCESSORS", false)

  # How old the latest ECB reference rate may be for a price calculation.
  # Rates appear on working days only, so a few days are normal.
  def exchange_rate_max_age_days = integer("EXCHANGE_RATE_MAX_AGE_DAYS", 7).clamp(1, 31)

  # The scheduled run of the import (bin/rails imports:automate; docs/IMPORT.md,
  # "The scheduled run"). The stage is the owner's release: set by him on the
  # app, never in code, a seed, CI or a development environment. Off unless
  # it names a stage this version has. dry_run: prepare what is new or due
  # again and read what a push would do; nothing is written to the shop.
  # drafts: the same, and then create new products as drafts
  # (Imports::Automation::Drafts, #28), where IMPORT_AUTOMATION_SHOP names
  # the configured shop. activate: what drafts does, and activate the
  # drafts the scheduled run created itself once they have waited and are
  # what was planned (Imports::Automation::Activations; owner, 2026-12-17,
  # #29: a fourth stage). The stock is no stage: IMPORT_AUTOMATION_STOCK
  # releases it in every stage but off (#30).
  IMPORT_AUTOMATION_STAGES = %w[off dry_run drafts activate].freeze
  # What a stage includes is named, stage by stage: there is no "or higher".
  # These two lists are the only place a stage is told from another by its
  # value (spec/services/imports/automation/stages_spec.rb).
  IMPORT_AUTOMATION_DRAFT_STAGES = %w[drafts activate].freeze
  IMPORT_AUTOMATION_ACTIVATE_STAGES = %w[activate].freeze

  def import_automation_stage = IMPORT_AUTOMATION_STAGES.include?(import_automation_value) ? import_automation_value : "off"

  # Whether the stage creates drafts: drafts and activate.
  def import_automation_creates_drafts? = IMPORT_AUTOMATION_DRAFT_STAGES.include?(import_automation_stage)

  # Whether the stage activates the scheduled run's own drafts: activate alone.
  def import_automation_activates? = IMPORT_AUTOMATION_ACTIVATE_STAGES.include?(import_automation_stage)

  # The value of IMPORT_AUTOMATION when it is not a stage of this version,
  # so that the run can say why it counts as off; nil otherwise.
  def import_automation_unknown
    value = import_automation_value
    value.truncate(40) unless value.nil? || IMPORT_AUTOMATION_STAGES.include?(value)
  end

  def import_automation_value = raw("IMPORT_AUTOMATION").to_s.strip.downcase.presence

  # The first day (YYYY-MM-DD, in BUSINESS_TIME_ZONE) on which a listing the
  # feed saw for the first time is new to the scheduled run. Without it no
  # new listing is taken in: the historical catalog is never prepared by
  # accident.
  def import_automation_since
    value = raw("IMPORT_AUTOMATION_SINCE").to_s.strip
    Date.iso8601(value) if value.match?(/\A\d{4}-\d{2}-\d{2}\z/)
  rescue Date::Error
    nil
  end

  # How many products one scheduled run prepares at most; the rest waits for the next.
  def import_automation_limit = integer("IMPORT_AUTOMATION_LIMIT", 10).clamp(1, 100)

  # The time box of a scheduled run. Heroku Scheduler stops a dyno when its
  # interval ends; one product or dry run may still finish after the box.
  def import_automation_max_runtime_seconds = integer("IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS", 2400).clamp(60, 3300)

  # After how many hours the scheduled run reads the shop again for a ready
  # product nothing happened to since its latest dry run.
  def import_automation_dry_run_after_hours = integer("IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS", 24).clamp(1, 24 * 14)

  # The shop the owner released the scheduled run's writes for (the drafts
  # of the stages drafts and activate, the activations of the stage
  # activate, and the stock under IMPORT_AUTOMATION_STOCK),
  # normalised as SHOPIFY_SHOP_DOMAIN is: the schedule's CONFIRM=<the shop's
  # domain>. Not set, or not the configured domain: the scheduled run writes
  # nothing and says so. Set by an owner only: on the
  # settings page (with the password) or on the app.
  def import_automation_shop = shop_domain(raw("IMPORT_AUTOMATION_SHOP"))

  # Whether IMPORT_AUTOMATION_SHOP names the shop the application is configured for.
  def import_automation_shop_named?
    shop = import_automation_shop
    shop.present? && shop == shopify_shop_domain
  end

  # How many drafts the scheduled run creates at most, a run and a business
  # day (BUSINESS_TIME_ZONE), counted by attempts, not by successes (owner,
  # 2026-12-15, #28, decision A): 3 and 10 unless set; the first live run
  # uses 1 and 1 (docs/HEROKU_DEPLOYMENT.md). There is no "no limit".
  def import_automation_drafts_per_run = integer("IMPORT_AUTOMATION_DRAFTS_PER_RUN", 3).clamp(1, 20)
  def import_automation_drafts_per_day = integer("IMPORT_AUTOMATION_DRAFTS_PER_DAY", 10).clamp(1, 100)

  # How long a draft the scheduled run created waits before the stage
  # activate activates it, counted from its creation (owner, 2026-12-17,
  # #29, decision B): 48 hours unless set, so that the daily report names
  # it for a full day first. There is no 0.
  def import_automation_activate_after_hours = integer("IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS", 48).clamp(1, 336)

  # How many drafts the stage activate sets out to activate at most, a run
  # and a business day (BUSINESS_TIME_ZONE), counted by attempts (owner,
  # 2026-12-17, #29, decision D): 3 and 10 unless set; the first live run
  # uses 1 and 1 (docs/HEROKU_DEPLOYMENT.md). There is no "no limit".
  def import_automation_activations_per_run = integer("IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN", 3).clamp(1, 20)
  def import_automation_activations_per_day = integer("IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY", 10).clamp(1, 100)

  # Whether the owner released the stock to the scheduled run (#30): it
  # keeps the stock of the variants the import keeps by itself, in every
  # stage that runs (Imports::Automation::Maintenances). Only the exact
  # value true: a switch that writes to the shop is not read loosely. Set by
  # an owner only: on the settings page (with the password) or on the app.
  def import_automation_stock? = raw("IMPORT_AUTOMATION_STOCK").to_s.strip.downcase == "true"

  # Whether the scheduled run keeps the stock now: the switch is on and the
  # stage runs. Off stays the one stage that does nothing (decision C of #30).
  def import_automation_keeps_stock? = import_automation_stock? && import_automation_stage != "off"

  # Whether the owner released the prices to the scheduled run (#30, part 2,
  # decisions B and E): a price that rose, the cost, a warehouse location a
  # person set and the discounts a person entered (Imports::Automation::Prices).
  # Only the exact value true, and an owner only, as for the stock.
  def import_automation_prices? = raw("IMPORT_AUTOMATION_PRICES").to_s.strip.downcase == "true"

  # Whether it writes them now: the switch is on, and it keeps the stock.
  def import_automation_keeps_prices? = import_automation_prices? && import_automation_keeps_stock?

  # How many products the scheduled run writes the stock of at most, a run
  # and a business day (BUSINESS_TIME_ZONE), counted by attempts (owner,
  # 2026-12-16, #30, decision A): 10 and 40 unless set; the day's limit
  # counts no product the rule only cuts to 0. The writes of the prices have
  # the same two limits, counted apart (#30, part 2). The first live run uses 1 and 1
  # (docs/HEROKU_DEPLOYMENT.md). There is no "no limit".
  def import_automation_stock_per_run = integer("IMPORT_AUTOMATION_STOCK_PER_RUN", 10).clamp(1, 50)
  def import_automation_stock_per_day = integer("IMPORT_AUTOMATION_STOCK_PER_DAY", 40).clamp(1, 500)

  # Whether the scheduled run creates a product whose edition or colour a
  # model named (#73). Off: such a product waits for a person's push (owner,
  # 2026-12-15, #28, decision B). Set by an owner only: on the settings page
  # (with the password) or on the app.
  def import_automation_model_variants? = boolean("IMPORT_AUTOMATION_MODEL_VARIANTS", false)

  # The shop (docs/SHOPIFY.md). The domain is the permanent one,
  # "<name>.myshopify.com"; anything else is taken as not set, so that a
  # credential is never sent to another host. The credentials are secrets:
  # either the client ID and secret of an app from the Dev Dashboard, or the
  # permanent token of an older custom app.
  SHOPIFY_DOMAIN = /\A[a-z0-9][a-z0-9-]*\.myshopify\.com\z/
  SHOPIFY_API_VERSION = "2026-10".freeze

  def shopify_shop_domain = shop_domain(raw("SHOPIFY_SHOP_DOMAIN"))

  def shopify_api_version
    version = raw("SHOPIFY_API_VERSION").to_s.strip
    version.match?(/\A20\d\d-(01|04|07|10)\z/) ? version : SHOPIFY_API_VERSION
  end

  def shopify_admin_token = ENV["SHOPIFY_ADMIN_TOKEN"].to_s.strip.presence
  def shopify_client_id = ENV["SHOPIFY_CLIENT_ID"].to_s.strip.presence
  def shopify_client_secret = ENV["SHOPIFY_CLIENT_SECRET"].to_s.strip.presence

  # The secret the shop signs its webhooks with (Stock::Webhook): the app's
  # client secret for a subscription of the app, or the key the shop's
  # notification settings show for one entered there. Without it no webhook
  # is taken.
  def shopify_webhook_secret = ENV["SHOPIFY_WEBHOOK_SECRET"].to_s.strip.presence || shopify_client_secret

  # Whether the admin interface may push a product into the shop, after a
  # person confirmed it (docs/SHOPIFY.md, "Pushing from the admin interface").
  # Off by default: then the interface previews and decides, and ShopPushJob
  # builds no client that may write. Set by an owner on the settings page
  # (with the password) or on the app, never in code, a seed or a migration.
  def shopify_admin_push_enabled? = boolean("SHOPIFY_ADMIN_PUSH_ENABLED", false)

  # Seal Subscriptions owns the shop's instalment plan ("Partial Payments").
  # Its Merchant API is the only way to add a product to it (docs/SHOPIFY.md).
  # The token is sent in the X-Seal-Token header only.
  def seal_api_token = ENV["SEAL_API_TOKEN"].to_s.strip.presence

  # StoreMate, where the owner keeps their goods (#21; docs/SHOPIFY.md,
  # "StoreMate over its API"). The token is a secret and is sent to the one
  # host in the Authorization header only; anything that is not a public host
  # name is taken as not set. The reading is off until somebody switches it
  # on: only the exact value true.
  def storemate_api_token = ENV["STOREMATE_API_TOKEN"].to_s.strip.presence

  def storemate_api_host
    host = raw("STOREMATE_API_HOST").to_s.strip.downcase.delete_prefix("https://").delete_suffix("/")
    host if Types.public_host?(host)
  end

  def storemate_reading? = raw("STOREMATE_READING").to_s.strip.downcase == "true"

  # Which of the two says what the owner has: the export a person uploaded, or
  # the last good reading of the API (StoremateUpload.in_force).
  STOREMATE_SOURCES = %w[upload api].freeze
  def storemate_source = raw("STOREMATE_SOURCE").to_s.strip.downcase.then { |value| STOREMATE_SOURCES.include?(value) ? value : "upload" }
  def storemate_api_counts? = storemate_source == "api"

  # The stock of the shop's products (docs/SHOPIFY.md, "Stock").
  #
  # A reading of a supplier's listing older than this says nothing about
  # what the supplier has: the stock is left as it is, and a new product
  # gets no starting stock.
  def stock_supplier_max_age_hours = integer("STOCK_SUPPLIER_MAX_AGE_HOURS", 72).clamp(1, 24 * 14)

  # A refill rests on a reading of the listing at most this old; an older
  # one is read again first.
  def stock_refill_reading_minutes = integer("STOCK_REFILL_READING_MINUTES", 30).clamp(5, 24 * 60)

  # The check of known listings (bin/rails stock:check_suppliers): how many
  # listings one run reads, and how old a reading must be to be read again.
  def stock_check_batch_size = integer("STOCK_CHECK_BATCH_SIZE", 40).clamp(1, 500)
  def stock_check_after_hours = integer("STOCK_CHECK_AFTER_HOURS", 24).clamp(1, 24 * 14)

  def shopify_configured?
    shopify_shop_domain.present? && (shopify_admin_token.present? || (shopify_client_id.present? && shopify_client_secret.present?))
  end

  def list(key, default)
    values = raw(key).to_s.split(",").filter_map { |value| value.strip.presence }
    values.empty? ? default : values.uniq
  end

  def text(key, default) = raw(key).to_s.strip.presence || default

  def integer(key, default)
    value = raw(key).to_s.strip
    value.match?(/\A-?\d+\z/) ? value.to_i : default
  end

  def float(key, default)
    value = raw(key).to_s.strip
    value.match?(/\A-?\d+(\.\d+)?\z/) ? value.to_f : default.to_f
  end

  # Money: never a Float. Anything that is not a plain non-negative number
  # falls back to the default.
  def decimal(key, default)
    value = raw(key).to_s.strip
    BigDecimal(value.match?(/\A\d+(\.\d+)?\z/) ? value : default.to_s)
  end

  # The domain of a shop as Shopify gives it, or nil: what a person copied
  # from the browser's address counts.
  def shop_domain(text)
    domain = text.to_s.strip.downcase.delete_prefix("https://").delete_suffix("/")
    domain if domain.match?(SHOPIFY_DOMAIN)
  end

  def boolean(key, default)
    value = raw(key).to_s.strip.downcase
    return default if value.empty?

    %w[1 true yes on].include?(value)
  end
end
