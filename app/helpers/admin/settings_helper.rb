module Admin
  # The words of the settings page beside the registry's own
  # (FeedSettings::Registry, whose descriptions docs/ENVIRONMENT.md is
  # written from and the page shows folded).
  module SettingsHelper
    # What a setting means for the owner, in a sentence or two. The exact
    # description, with every condition, is folded under it.
    IN_SHORT = {
      "IMPORT_AUTOMATION" => "How much the hourly run does by itself: nothing; prepare products and try out what a push would do; also create drafts in the shop; or also activate its own drafts. Preparing uses AI where that is switched on, which costs money. The stock and the prices have switches of their own, which work in every stage but off.",
      "IMPORT_AUTOMATION_SHOP" => "The shop the hourly run may write to. Without it the run writes nothing to a shop.",
      "IMPORT_AUTOMATION_DRAFTS_PER_RUN" => "How many drafts one run may create at most. Set it to 1 for the first live run.",
      "IMPORT_AUTOMATION_DRAFTS_PER_DAY" => "How many drafts the runs of one day may create at most. Set it to 1 for the first live day.",
      "IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS" => "How long a draft the run created waits before the run activates it, so that you can look at it first. A draft you pushed yourself is never activated by the run.",
      "IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN" => "How many of its own drafts one run may activate at most. Set it to 1 for the first live run.",
      "IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY" => "How many of their own drafts the runs of one day may activate at most. Set it to 1 for the first live day.",
      "IMPORT_AUTOMATION_STOCK" => "Whether the hourly run keeps the stock in the shop right by itself, for the products whose stock the import keeps. It changes no price and no discount.",
      "IMPORT_AUTOMATION_PRICES" => "Whether the hourly run also starts and ends your discounts by itself, and, for products the import created and whose stock it keeps, writes prices that rose, costs and a warehouse location you set. It works only while the stock is switched on. A price you lowered by hand in Shopify is raised back when the run next writes that product's prices. Set the two limits of the stock writes to 1 for the first live run: they hold for the prices too, counted apart.",
      "IMPORT_AUTOMATION_STOCK_PER_RUN" => "For how many products one run may change the stock at most, those that go to 0 included. Set it to 1 for the first live run.",
      "IMPORT_AUTOMATION_STOCK_PER_DAY" => "For how many products the runs of one day may change the stock at most. A product that only goes to 0 does not count here, but the limit per run holds for it too. Set it to 1 for the first live day.",
      "IMPORT_AUTOMATION_MODEL_VARIANTS" => "Whether the run may create a product whose edition, colour or explanation of a letter came from AI. Off: you push such a product yourself.",
      "IMPORT_AUTOMATION_SINCE" => "The first day on which a listing counts as new. Older listings are not taken in as new, and neither is one whose first picture was over a week old when the app found it: that one waits for you. Products already in the import are still prepared, whatever their date. Without a day, nothing new is taken in and the run creates no draft.",
      "SHOPIFY_ADMIN_PUSH_ENABLED" => "Whether you can write to the shop from these pages: push a product, activate a draft, keep a product's stock, prices and discounts right, create a franchise.",
      "IMPORT_AI_ENABLED" => "Whether the preparation may use AI. This costs money, within the budgets. Off: everything that needs AI waits.",
      "IMPORT_JOIN_SUCCESSORS" => "Whether the app itself joins a listing that comes back under a new address with its product in the shop, where everything agrees. Off: it asks you.",
      "FEEDS_PUBLIC" => "Whether anyone may read the two feeds without a key.",
      "APP_HOST" => "The addresses under which this app can be opened. Without one it opens under every address.",
      "SHOPIFY_SHOP_DOMAIN" => "Your shop at Shopify. Without it the app sends nothing to Shopify.",
      "SHOPIFY_API_VERSION" => "Which version of Shopify's interface the app uses. It was tested with the default.",
      "STOREMATE_API_HOST" => "The address of StoreMate. The key for StoreMate is sent there and nowhere else.",
      "SMTP_ADDRESS" => "The server the app's mail goes through. Without it no mail is sent.",
      "SMTP_PORT" => "The port of the mail server.",
      "SMTP_AUTHENTICATION" => "How the app signs in at the mail server, where it has a user name for it.",
      "SMTP_ENCRYPTION" => "How mail and the sign-in to the mail server are encrypted on the way.",
      "SMTP_DOMAIN" => "The name the app gives to the mail server, if your provider asks for one.",
      "OAUTH_REDIRECT_HOSTS" => "Which services an app you connect here may belong to, such as ChatGPT.",
      "MCP_ALLOWED_ORIGINS" => "Which websites may read the supplier's listings from the browser. They still need a token.",
      "ADMIN_SESSION_TTL_DAYS" => "After how many days at the latest you have to sign in again.",
      "SCRAPER_USER_AGENT" => "The name the app gives when it reads the supplier's site.",
      "SCRAPER_CONTACT" => "How the supplier can reach you: it is sent with every request to their site.",
      "HTTP_MAX_RETRIES" => "How often the app tries again when the supplier's site does not answer or is too busy. After a refusal it does not try again.",
      "HTTP_RETRY_BASE_DELAY" => "How long the app waits before its first new try. After that the pause grows each time, up to the longest pause.",
      "SYNC_MIN_REQUEST_INTERVAL" => "The shortest pause between two requests to a supplier that has no pause of its own.",
      "ROBOTS_CACHE_TTL_SECONDS" => "How long the app relies on the supplier's rules for robots, at most, before it reads them again.",
      "HTTP_MAX_BACKOFF" => "The longest pause the app picks itself before it tries again; by chance it can be up to a quarter longer. Where the supplier asks for a longer pause, the app waits that long.",
      "HTTP_MAX_RETRY_AFTER" => "The longest pause the supplier may ask for. If it asks for more, the app gives that page up for now, and after too many requests the whole run ends.",
      "HTTP_OPEN_TIMEOUT" => "How long the app waits for a connection.",
      "HTTP_READ_TIMEOUT" => "How long the app waits for an answer.",
      "HTTP_MAX_RESPONSE_BYTES" => "The largest page the app reads. It stops reading a larger one.",
      "HTTP_MAX_REDIRECTS" => "How often the app follows a page that has moved.",
      "SYNC_INITIAL_PAGES" => "How many catalogue pages the very first reading of a supplier covers.",
      "SYNC_MAX_PAGES" => "How many catalogue pages one reading covers at most. If it is not done by then, it counts as incomplete.",
      "SYNC_EXTRA_PAGES" => "How many more pages the app reads after it reached the listings it knows.",
      "SYNC_BOUNDARY_RUN_LENGTH" => "How many known listings in a row tell the app that it has reached the listings it knows.",
      "SYNC_DETAIL_LIMIT" => "How many product pages the app opens at most after one reading of the catalogue. The rest waits for the next run.",
      "SYNC_MAX_RUNTIME_SECONDS" => "After how long one run opens no further product page. The rest waits. Keep it shorter than the time between two runs.",
      "REFRESH_BATCH_SIZE" => "How many known listings of a supplier the app reads again in a day at most, to notice changes.",
      "RETRY_BATCH_SIZE" => "How many listings that failed are tried again in one go at most.",
      "PRODUCT_MAX_FAILURES" => "After how many failures in a row the app makes no extra tries of a listing. One it could read before still takes its turn in the daily reading.",
      "NOT_FOUND_THRESHOLD" => "How often in a row, hours apart, a listing must be missing before it counts as gone.",
      "SNAPSHOT_RETENTION_DAYS" => "How long the app keeps copies of the supplier's pages.",
      "IMPORT_AUTOMATION_LIMIT" => "How many products one hourly run prepares at most. The same number limits what it tries out and which listings it reads again for that. The rest waits for the next run.",
      "IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS" => "After how long one hourly run begins nothing new. The rest waits for the next run. Keep it shorter than the time between two runs.",
      "IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS" => "After how many hours a product that is ready is tried out again. After a change it is tried out sooner.",
      "IMPORT_STEP_MAX_ATTEMPTS" => "How often a step of the preparation is tried when it fails. After that it waits for you, or for new data.",
      "EXCHANGE_RATE_MAX_AGE_DAYS" => "How old the exchange rate may be. With an older one no price is calculated.",
      "STOCK_REFILL_READING_MINUTES" => "How fresh the supplier's numbers must be before sold-out stock is filled up again. Older ones are read again first.",
      "STOCK_SUPPLIER_MAX_AGE_HOURS" => "After how many hours the supplier's numbers no longer count. Older ones fill no stock up and lower none. Your own units and closed listings still count.",
      "STOCK_CHECK_BATCH_SIZE" => "How many listings the daily check of the supplier's stock reads at most.",
      "STOCK_CHECK_AFTER_HOURS" => "After how many hours a listing is due for the next check of its stock. The daily check waits 20 hours at most.",
      "STOREMATE_READING" => "Whether the app reads your goods from StoreMate by itself. Whether they are used, you choose with “Source of StoreMate's units”.",
      "STOREMATE_SOURCE" => "Where the app takes your own units from when it proposes a number or makes a stock file: “upload” is the export you upload, “api” is what the app reads from StoreMate itself.",
      "AI_VISION_MODEL" => "The AI model that checks the pictures and works out what the product is.",
      "AI_CONTENT_MODEL" => "The AI model that writes and translates the descriptions. One chosen on the page of the instructions comes first.",
      "AI_CLASSIFICATION_MODEL" => "The AI model that recognises the names of franchises.",
      "AI_VARIANT_MODEL" => "The AI model that reads the variants of a listing, and what their letters stand for, where the app cannot tell by itself.",
      "AI_FALLBACK_MODEL" => "A stronger AI model for pictures the first one was not sure about. Without one, you decide.",
      "AI_REASONING_EFFORT" => "How much the AI thinks before it answers. Not every AI model accepts every value.",
      "AI_REQUEST_TIMEOUT" => "How long the app waits for an answer of the AI.",
      "AI_MAX_RETRIES" => "How often the app asks again when no answer came.",
      "AI_DAILY_BUDGET_USD" => "What the AI may cost in a day. At 0 nothing that costs money is asked.",
      "AI_MONTHLY_BUDGET_USD" => "What the AI may cost in a month.",
      "AI_MAX_COST_PER_PRODUCT_USD" => "What the AI may cost for one product within 30 days.",
      "AI_BENCHMARK_MAX_COST_USD" => "What one comparison of AI models may cost, unless the command names another limit.",
      "BUSINESS_TIME_ZONE" => "Where your day begins. Budgets, daily limits and the report go by it.",
      "REPORT_TIME" => "From when on the daily report is sent; it goes out within the hour after. The supplier's listings are read from three hours before, the shop's stock from one hour before.",
      "DAILY_MAX_RUNTIME_SECONDS" => "How long the daily run may read the supplier's site in one go. It goes on an hour later. Keep it short enough to end before the next hourly reading.",
      "REPORT_TO" => "Who gets the daily report. Without an address it is written but not sent.",
      "MAIL_FROM" => "The address the app's mail comes from. Use one your mail provider lets you send from.",
      "IMAGE_MAX_BYTES" => "The largest picture the app loads to look at it.",
      "API_PAGE_SIZE_MAX" => "How many entries another program may ask for at once.",
      "API_PAGE_SIZE_DEFAULT" => "How many entries another program gets when it names no number.",
      "MCP_CHANGE_SETTLE_SECONDS" => "How long a change rests before connected apps see it in the list of changes, so that none is missed.",
      "WEB_CONCURRENCY" => "How many copies of the app answer requests side by side. At 0 it is one.",
      "RAILS_MAX_THREADS" => "How many requests one copy of the app answers at the same time.",
      "JOB_THREADS" => "How many tasks the app works on in the background at the same time.",
      "DB_POOL" => "How many connections to the database one copy of the app may hold.",
      "SOLID_QUEUE_IN_PUMA" => "Whether the background tasks run inside the web app itself. Switch it off only where a process of its own does them.",
      "RAILS_LOG_LEVEL" => "How much the app writes into its log.",
      "DATABASE_URL" => "Where the database is. Heroku sets it.",
      "SECRET_KEY_BASE" => "Protects the sign-in. When it changes, everybody has to sign in again.",
      "API_TOKEN" => "The key other programs read the data and the feeds with.",
      "API_TOKENS" => "Further keys, so that one can be replaced without a gap.",
      "ADMIN_EMAIL" => "The address of the first administrator. The app uses it only to create them, if there is nobody with it yet.",
      "ADMIN_PASSWORD" => "The first administrator's password, at least 12 characters. The app uses it only to create them: a change here later changes no password.",
      "OPENAI_API_KEY" => "The key for the AI. Without it no AI is asked.",
      "SHOPIFY_CLIENT_ID" => "The name of the app's access to Shopify.",
      "SHOPIFY_CLIENT_SECRET" => "The password of the app's access to Shopify.",
      "SHOPIFY_ADMIN_TOKEN" => "An older kind of access to Shopify. Where it is set, it is used instead of the name and the password above.",
      "SHOPIFY_WEBHOOK_SECRET" => "Proves that a message about the stock really comes from your shop. Without it the app uses the password of its access to Shopify for that.",
      "SEAL_API_TOKEN" => "The key for Seal, the app behind the instalment plan. Without it nothing is sent there.",
      "STOREMATE_API_TOKEN" => "The key for StoreMate. Without it nothing is read there.",
      "SMTP_USERNAME" => "The user name at the mail server.",
      "SMTP_PASSWORD" => "The password at the mail server.",
      "RAILS_ENV" => "Set at installation; leave it at production.",
      "RACK_ENV" => "Set at installation; leave it at production.",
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
