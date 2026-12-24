module Admin
  # The words of the settings page beside the registry's own
  # (FeedSettings::Registry, whose descriptions docs/ENVIRONMENT.md is
  # written from and the page shows folded).
  module SettingsHelper
    # What a setting means for the owner, in a sentence or two. The exact
    # description, with every condition, is folded under it.
    IN_SHORT = {
      "IMPORT_AUTOMATION" => "How much the hourly run does by itself: nothing, only try things out, create drafts in the shop, or also activate its own drafts.",
      "IMPORT_AUTOMATION_SHOP" => "The shop the hourly run may write to. Without it the run writes nothing.",
      "IMPORT_AUTOMATION_DRAFTS_PER_RUN" => "How many drafts one run may create at most.",
      "IMPORT_AUTOMATION_DRAFTS_PER_DAY" => "How many drafts the runs of one day may create at most.",
      "IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS" => "How long a draft waits before the run activates it, so that you can look at it first.",
      "IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN" => "How many drafts one run may activate at most.",
      "IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY" => "How many drafts the runs of one day may activate at most.",
      "IMPORT_AUTOMATION_STOCK" => "Whether the hourly run keeps the stock in the shop right by itself. It changes no price and no discount.",
      "IMPORT_AUTOMATION_STOCK_PER_RUN" => "For how many products one run may change the stock at most.",
      "IMPORT_AUTOMATION_STOCK_PER_DAY" => "For how many products the runs of one day may change the stock at most. Setting a stock to 0 is always allowed on top.",
      "IMPORT_AUTOMATION_MODEL_VARIANTS" => "Whether the run may create a product whose edition or colour came from AI. Off: you push such a product yourself.",
      "IMPORT_AUTOMATION_SINCE" => "From which day on a listing counts as new. The run prepares only listings the app first saw on that day or later.",
      "SHOPIFY_ADMIN_PUSH_ENABLED" => "Whether you can write to the shop from these pages: push a product, activate a draft, set its stock, create a franchise.",
      "IMPORT_AI_ENABLED" => "Whether the preparation may use AI. This costs money, within the budgets. Off: everything that needs AI waits.",
      "IMPORT_JOIN_SUCCESSORS" => "Whether the app itself joins a listing that comes back under a new address with its product in the shop, where everything agrees. Off: it asks you.",
      "FEEDS_PUBLIC" => "Whether anyone may read the two feeds without a key.",
      "APP_HOST" => "The addresses under which this app can be opened.",
      "SHOPIFY_SHOP_DOMAIN" => "Your shop at Shopify. Without it the app sends nothing to Shopify.",
      "SHOPIFY_API_VERSION" => "Which version of Shopify's interface the app uses. It was tested with the default.",
      "SMTP_ADDRESS" => "The server the app's mail goes through. Without it no mail is sent.",
      "SMTP_PORT" => "The port of the mail server.",
      "SMTP_AUTHENTICATION" => "How the app signs in at the mail server.",
      "SMTP_ENCRYPTION" => "How mail and the sign-in to the mail server are encrypted on the way.",
      "SMTP_DOMAIN" => "The name the app gives to the mail server, if your provider asks for one.",
      "OAUTH_REDIRECT_HOSTS" => "Which services may connect to this app, such as ChatGPT.",
      "MCP_ALLOWED_ORIGINS" => "Which websites may read the data from the browser.",
      "ADMIN_SESSION_TTL_DAYS" => "How long you stay signed in without using the app.",
      "SCRAPER_USER_AGENT" => "The name the app gives when it reads the supplier's site.",
      "SCRAPER_CONTACT" => "How the supplier can reach you: it is sent with every request to their site.",
      "HTTP_MAX_RETRIES" => "How often the app tries again when the supplier's site does not answer. It never tries again after a refusal.",
      "HTTP_RETRY_BASE_DELAY" => "How long the app waits before it tries again. The pause grows each time.",
      "SYNC_MIN_REQUEST_INTERVAL" => "The pause between two requests to a supplier that has no pause of its own.",
      "ROBOTS_CACHE_TTL_SECONDS" => "How long the app relies on the supplier's rules for robots before it reads them again.",
      "HTTP_MAX_BACKOFF" => "The longest pause before the app tries again.",
      "HTTP_MAX_RETRY_AFTER" => "The longest pause the supplier may ask for. If it asks for more, the run ends.",
      "HTTP_OPEN_TIMEOUT" => "How long the app waits for a connection.",
      "HTTP_READ_TIMEOUT" => "How long the app waits for an answer.",
      "HTTP_MAX_RESPONSE_BYTES" => "The largest page the app reads. It stops reading a larger one.",
      "HTTP_MAX_REDIRECTS" => "How often the app follows a page that has moved.",
      "SYNC_INITIAL_PAGES" => "How many catalogue pages the very first reading of a supplier covers.",
      "SYNC_MAX_PAGES" => "How many catalogue pages one reading covers at most.",
      "SYNC_EXTRA_PAGES" => "How many more pages the app reads after it reached the listings it knows.",
      "SYNC_BOUNDARY_RUN_LENGTH" => "How many known listings in a row tell the app that it has seen everything new.",
      "SYNC_DETAIL_LIMIT" => "How many product pages one run opens.",
      "SYNC_MAX_RUNTIME_SECONDS" => "How long one run may take.",
      "REFRESH_BATCH_SIZE" => "How many known listings the app reads again in one go, to notice changes.",
      "RETRY_BATCH_SIZE" => "How many listings that failed are tried again in one go.",
      "PRODUCT_MAX_FAILURES" => "After how many failures in a row the app no longer tries a listing by itself.",
      "NOT_FOUND_THRESHOLD" => "How often a listing must be missing in a row before it counts as gone.",
      "SNAPSHOT_RETENTION_DAYS" => "How long the app keeps copies of the supplier's pages.",
      "IMPORT_AUTOMATION_LIMIT" => "How many products one hourly run takes on at most. The rest waits for the next run.",
      "IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS" => "How long one hourly run may take.",
      "IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS" => "After how many hours a product that is ready is tried out again.",
      "IMPORT_STEP_MAX_ATTEMPTS" => "How often a failed step of the preparation is tried before it waits for you.",
      "EXCHANGE_RATE_MAX_AGE_DAYS" => "How old the exchange rate may be. With an older one no price is calculated.",
      "STOCK_REFILL_READING_MINUTES" => "How fresh the supplier's numbers must be before the stock goes up. Older ones are read again first.",
      "STOCK_SUPPLIER_MAX_AGE_HOURS" => "After how many hours the supplier's numbers no longer count. No stock is changed on older ones.",
      "STOCK_CHECK_BATCH_SIZE" => "How many listings one check of the supplier's stock reads.",
      "STOCK_CHECK_AFTER_HOURS" => "After how many hours a listing is due for the next check of its stock.",
      "AI_VISION_MODEL" => "The AI model that looks at the pictures.",
      "AI_CONTENT_MODEL" => "The AI model that writes and translates the descriptions. One chosen on the page of the instructions comes first.",
      "AI_CLASSIFICATION_MODEL" => "The AI model that recognises the names of franchises.",
      "AI_VARIANT_MODEL" => "The AI model that reads the variants of a listing where the app cannot tell them by itself.",
      "AI_FALLBACK_MODEL" => "A stronger AI model for pictures the first one was not sure about. Without one, you decide.",
      "AI_REASONING_EFFORT" => "How long the AI thinks before it answers.",
      "AI_REQUEST_TIMEOUT" => "How long the app waits for an answer of the AI.",
      "AI_MAX_RETRIES" => "How often the app asks again when no answer came.",
      "AI_DAILY_BUDGET_USD" => "What the AI may cost in a day. At 0 nothing that costs money is asked.",
      "AI_MONTHLY_BUDGET_USD" => "What the AI may cost in a month.",
      "AI_MAX_COST_PER_PRODUCT_USD" => "What the AI may cost for one product within 30 days.",
      "AI_BENCHMARK_MAX_COST_USD" => "What one comparison of AI models may cost.",
      "BUSINESS_TIME_ZONE" => "Where your day begins. Budgets, daily limits and the report go by it.",
      "REPORT_TIME" => "When the daily report is sent. The supplier's listings are read three hours before, the shop's stock one hour before.",
      "DAILY_MAX_RUNTIME_SECONDS" => "How long the daily run may read the supplier's site in one go. It goes on an hour later.",
      "REPORT_TO" => "Who gets the daily report. Without an address it is written but not sent.",
      "MAIL_FROM" => "The address the app's mail comes from.",
      "IMAGE_MAX_BYTES" => "The largest picture the app loads to look at it.",
      "API_PAGE_SIZE_MAX" => "How many entries another program may ask for at once.",
      "API_PAGE_SIZE_DEFAULT" => "How many entries another program gets when it names no number.",
      "MCP_CHANGE_SETTLE_SECONDS" => "How long a change rests before connected apps see it, so that none is missed.",
      "WEB_CONCURRENCY" => "How many copies of the app answer requests side by side.",
      "RAILS_MAX_THREADS" => "How many requests one copy of the app answers at the same time.",
      "JOB_THREADS" => "How many tasks the app works on in the background at the same time.",
      "DB_POOL" => "How many connections to the database the app may hold.",
      "SOLID_QUEUE_IN_PUMA" => "Whether the background tasks run inside the web app itself.",
      "RAILS_LOG_LEVEL" => "How much the app writes into its log.",
      "DATABASE_URL" => "Where the database is. Heroku sets it.",
      "SECRET_KEY_BASE" => "Protects the sign-in. When it changes, everybody has to sign in again.",
      "API_TOKEN" => "The key other programs read the data and the feeds with.",
      "API_TOKENS" => "Further keys, so that one can be replaced without a gap.",
      "ADMIN_EMAIL" => "The address of the first administrator. It is used once, to create them.",
      "ADMIN_PASSWORD" => "The first administrator's password. It is used once, to create them.",
      "OPENAI_API_KEY" => "The key for the AI. Without it no AI is asked.",
      "SHOPIFY_CLIENT_ID" => "The name of the app's access to Shopify.",
      "SHOPIFY_CLIENT_SECRET" => "The password of the app's access to Shopify.",
      "SHOPIFY_ADMIN_TOKEN" => "An older kind of access to Shopify. Where it is set, it is used instead of the two above.",
      "SHOPIFY_WEBHOOK_SECRET" => "Proves that a message about the stock really comes from your shop.",
      "SEAL_API_TOKEN" => "The key for Seal, the app behind the instalment plan. Without it nothing is sent there.",
      "SMTP_USERNAME" => "The user name at the mail server.",
      "SMTP_PASSWORD" => "The password at the mail server.",
      "RAILS_ENV" => "Tells the app that this is the live app.",
      "RACK_ENV" => "The same for a part underneath it.",
      "FNC_ROBOTS_POLICY" => "Whether FNC allowed the app to read their site. It is used once, when the supplier is created.",
      "FNC_ROBOTS_PERMISSION_NOTE" => "A note about that permission. It is used once, when the supplier is created."
    }.freeze

    def setting_in_short(key) = IN_SHORT[key]

    # A setting's key in the type of code. It breaks after an underscore
    # where there is no room for it.
    def setting_key(key, css = nil) = tag.span(safe_join(key.split(/(?<=_)/), tag.wbr), class: [ "break-words font-mono", css ])

    # A text of the registry with its `names` set as code.
    def with_code(text)
      safe_join(text.to_s.split(/`([^`]*)`/).map.with_index { |part, index| index.odd? ? tag.code(part, class: "break-words font-mono text-[0.92em]") : part })
    end

    # One change of a setting as it was recorded: what was done, and both
    # values with their sources where they are kept.
    def setting_change(action:, values_kept:, before: nil, after: nil, by: nil)
      parts = [ tag.span(action.tr("_", " "), class: "font-medium") ]
      if values_kept
        parts << change_side(before) << icon("arrow-right", class: "size-4 flex-none text-muted") << tag.span("then", class: "sr-only") << change_side(after)
      else
        parts << tag.span("a personal value: not kept", class: "text-muted") if by
      end
      parts << tag.span(by, class: "text-muted") if by
      tag.span(safe_join(parts, " "), class: "inline-flex min-w-0 flex-wrap items-center gap-x-2")
    end

    private

    def change_side((value, source))
      tag.span(safe_join([ tag.span(value || "none", class: "break-all font-mono"), " ", tag.span("(#{source})", class: "text-xs text-muted") ]))
    end
  end
end
