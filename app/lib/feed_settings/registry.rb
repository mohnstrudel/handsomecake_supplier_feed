module FeedSettings
  # Every variable the code reads as a setting (#76; docs/ENVIRONMENT.md):
  # key, group, type, default, what the settings page accepts, description,
  # and its marks. The settings page, ops:check and docs/ENVIRONMENT.md read
  # it (bin/rails settings:docs writes the document's tables from it).
  #
  # A new setting is a row here and a reader in FeedSettings (AGENTS.md,
  # "Style"). The descriptions are in English, like the admin interface.
  module Registry
    GROUPS = {
      releases: "Owner switches: what the app is allowed to do",
      connections: "Connections",
      access: "Access boundaries",
      supplier: "Requests to suppliers",
      synchronisation: "Synchronisation",
      import: "Scheduled run, preparation, stock",
      ai: "Model work",
      daily: "Daily run and report, images, API, MCP",
      processes: "Processes",
      heroku: "Stays in Heroku"
    }.freeze

    # Why a variable stays in Heroku.
    STAYS = {
      secret: "A secret: \"set\" or \"not set\", never its value.",
      platform: "Set by the platform, needed before the database can be read.",
      seeding: "Read by db/seeds.rb when the FNC row is first created. The page does not change a supplier's robots policy.",
      development: "Development and test only."
    }.freeze

    # What a value of an owner switch does, for its confirmation page: a
    # sentence of the value that would be in effect (its text, or nil for
    # none). A personal value is never part of the sentence.
    EFFECTS = {
      "IMPORT_AUTOMATION" => lambda { |value|
        case value
        when "activate"
          "The scheduled run prepares, makes dry runs, creates the new products nothing stands in the way of as drafts, and activates the drafts it " \
            "created itself once they have waited IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS and are what was planned, in the shop IMPORT_AUTOMATION_SHOP " \
            "names, within its limits: customers see them. A run that is working keeps its stage. A release before #29 reads this value as off: set " \
            "the stage back to drafts before rolling back."
        when "drafts" then "The scheduled run prepares, makes dry runs and creates the new products nothing stands in the way of as drafts in the shop " \
                           "IMPORT_AUTOMATION_SHOP names, within its limits; it activates nothing. A run that is working keeps its stage; the next run " \
                           "starts with this one."
        when "dry_run" then "The scheduled run prepares what is new or due again and makes dry runs of the push: it creates, completes and activates nothing; " \
                            "the stock has a switch of its own (IMPORT_AUTOMATION_STOCK). A run that is working creates no further draft."
        else "The scheduled run does nothing. A run that is working ends before its next product."
        end
      },
      "IMPORT_AUTOMATION_SHOP" => lambda { |value|
        if value
          "The scheduled run may write to #{value}: the drafts of the stages drafts and activate, the activations of the stage activate, and the stock " \
            "under IMPORT_AUTOMATION_STOCK in every stage but off."
        else
          "The scheduled run writes nothing: no shop is released."
        end
      },
      "IMPORT_AUTOMATION_DRAFTS_PER_RUN" => ->(value) { "The stages that create drafts create at most #{value || 3} drafts a scheduled run, counted by attempts." },
      "IMPORT_AUTOMATION_DRAFTS_PER_DAY" => ->(value) { "The stages that create drafts create at most #{value || 10} drafts a business day, counted by attempts." },
      "IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS" => lambda { |value|
        "The stage activate activates a draft the scheduled run created no earlier than #{value || 48} hours after its creation."
      },
      "IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN" => ->(value) { "The stage activate sets out to activate at most #{value || 3} drafts a scheduled run, counted by attempts." },
      "IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY" => ->(value) { "The stage activate sets out to activate at most #{value || 10} drafts a business day, counted by attempts." },
      "IMPORT_AUTOMATION_STOCK" => lambda { |value|
        if value == "true"
          "The scheduled run writes the stock the stock rule wants for the variants the import keeps, in the shop IMPORT_AUTOMATION_SHOP names, " \
            "within its limits, and sets \"In Production\" to \"Released in China\" for goods in stock at the supplier: no price (that is IMPORT_AUTOMATION_PRICES)."
        else
          "The scheduled run writes no stock: every stock write is a person's maintenance run."
        end
      },
      "IMPORT_AUTOMATION_STOCK_PER_RUN" => ->(value) { "The scheduled run writes the stock of at most #{value || 10} products a run, counted by attempts; a cut to 0 comes first, then what else lowers." },
      "IMPORT_AUTOMATION_STOCK_PER_DAY" => lambda { |value|
        "The scheduled run writes the stock of at most #{value || 40} products a business day, counted by attempts; a product the rule only cuts to 0 is taken beyond it."
      },
      "IMPORT_AUTOMATION_PRICES" => lambda { |value|
        if value == "true"
          "The scheduled run also writes, in the shop IMPORT_AUTOMATION_SHOP names and while IMPORT_AUTOMATION_STOCK is on: the discounts you entered, which start, change and end by " \
            "themselves; and for products the import created and whose stock it keeps, a price that rose, the cost and a warehouse location you set. A price you lowered by hand in " \
            "Shopify is raised back when it next writes that product's prices."
        else
          "The scheduled run writes no price, cost or discount: they are a person's maintenance run."
        end
      },
      "IMPORT_AUTOMATION_MODEL_VARIANTS" => lambda { |value|
        value == "true" ? "The stages that create drafts also create a product whose edition or colour a model named, or whose letters it explained from the photos." :
          "A product whose edition or colour a model named, or whose letters it explained from the photos, waits for a person's push."
      },
      "IMPORT_AUTOMATION_SINCE" => lambda { |value|
        value ? "Listings the feed first saw on or after #{value} are new to the scheduled run: it prepares them, spends model money on them and, " \
                "in the stages drafts and activate, may create them in the shop." : "No new listing is taken in by the scheduled run, and no draft is created."
      },
      "SHOPIFY_ADMIN_PUSH_ENABLED" => lambda { |value|
        value == "true" ? "An administrator may push, activate and keep the stock of one product at a time, each on a dry run confirmed on its own page, and create the shop's entry of a franchise they confirm." : "The admin interface writes nothing to the shop."
      },
      "IMPORT_AI_ENABLED" => ->(value) { value == "true" ? "The preparation may ask a model, within the budgets: this costs money." : "No model is asked; the steps that need one wait." },
      "IMPORT_JOIN_SUCCESSORS" => lambda { |value|
        value == "true" ? "A preparation joins a successor listing into its product of the shop by itself where everything agrees." : "A person joins every successor listing."
      },
      "FEEDS_PUBLIC" => ->(value) { value == "true" ? "/feed.xml and /feed.json are served to anyone, without a token." : "The feeds need a token." },
      "APP_HOST" => lambda { |value|
        value ? "The app answers to #{value} only: a request to another host is refused. Links in mails use the first name." : "The app answers to every host."
      },
      "SHOPIFY_SHOP_DOMAIN" => ->(value) { value ? "Every request to Shopify, with the shop's credentials, goes to #{value}." : "Nothing is sent to Shopify." },
      "SHOPIFY_API_VERSION" => lambda { |value|
        "Every request to Shopify uses the Admin API version #{value || FeedSettings::SHOPIFY_API_VERSION}; every document was checked against " \
          "#{FeedSettings::SHOPIFY_API_VERSION}."
      },
      "STOREMATE_API_HOST" => lambda { |value|
        value ? "StoreMate is asked at #{value}, and STOREMATE_API_TOKEN is sent there, while STOREMATE_READING is on." : "StoreMate is not asked."
      },
      "SMTP_ADDRESS" => lambda { |value|
        value ? "Mail, with SMTP_USERNAME and SMTP_PASSWORD, goes to #{value}, from the next start of a process." : "No mail is sent, from the next start of a process."
      },
      "SMTP_PORT" => ->(value) { "Mail goes to port #{value || 587} of the SMTP server, from the next start of a process." },
      "SMTP_AUTHENTICATION" => ->(value) { "The SMTP login is sent with #{value || 'plain'}, from the next start of a process." },
      "SMTP_ENCRYPTION" => lambda { |value|
        value == "none" ? "Mail and the SMTP credentials cross the network in clear text, from the next start of a process." : "Mail is encrypted (#{value || 'starttls'}), from the next start of a process."
      },
      "OAUTH_REDIRECT_HOSTS" => ->(value) { "An app an administrator registers may send authorization codes to https:// URLs of #{value || 'chatgpt.com'} only." },
      "MCP_ALLOWED_ORIGINS" => ->(value) { "Browser pages of #{value || 'https://chatgpt.com'} may call /mcp, besides the app's own origin." },
      "SCRAPER_USER_AGENT" => ->(value) { "Every request to a supplier says it comes from #{value || FeedSettings::DEFAULT_USER_AGENT}." },
      "SCRAPER_CONTACT" => ->(value) { value ? "Every request to a supplier carries the contact saved here." : "Requests to a supplier carry no contact." }
    }.freeze

    # A text for a cell of a Markdown table: one line, no pipe.
    def self.text(string) = string.squish.tap { |line| raise ArgumentError, "a description holds a pipe: #{line}" if line.include?("|") }

    def self.define(key, group:, label:, type:, description:, default: nil, accepts: nil, unit: nil, reader: nil, owner: false,
                    shop: false, production_only: false, read: :call, personal: false, stays: nil)
      Definition.new(key: key, group: group, label: label, type: type, default: default, accepts: accepts, unit: unit,
                     description: text(description), reader: reader, effect: EFFECTS[key], owner: owner, shop: shop,
                     production_only: production_only, read: read, personal: personal, stays: stays)
    end

    # The six settings read before Rails exists take type, default and range
    # from BootSettings::DEFINITIONS: one source.
    def self.boot(key, label:, description:, default: nil)
      boot = BootSettings::DEFINITIONS.fetch(key)
      define(key, group: :processes, label: label, type: boot.type, default: default || boot.default, accepts: boot.range || boot.choices,
                  reader: -> { BootSettings.value(key) }, read: :start, description: description)
    end

    def self.secret(key, label:, description:, personal: false)
      define(key, group: :heroku, label: label, type: :text, stays: :secret, personal: personal, description: description)
    end

    ALL = [
      # --- Owner switches: releases ----------------------------------------------
      define("IMPORT_AUTOMATION", group: :releases, label: "Stage of the scheduled run", type: :choice, default: "off",
             accepts: FeedSettings::IMPORT_AUTOMATION_STAGES, reader: :import_automation_stage, owner: true, shop: true, production_only: true,
             description: <<~TEXT),
               The stage of the scheduled run (`bin/rails imports:automate`): `off` does nothing; `dry_run` prepares what is new or
               due again and makes dry runs of the push, and creates, completes and activates nothing; `drafts` does the same and
               then creates the new products nothing stands in the way of as drafts in the shop `IMPORT_AUTOMATION_SHOP` names
               (`IMPORT.md`, "The drafts"); `activate` does what `drafts` does and then activates the drafts the scheduled run
               created itself, once they have waited and are what was planned (`IMPORT.md`, "The activations"). `drafts` and
               `activate` create drafts, and only `activate` activates; there is no "or higher". The stock has a switch of its own
               (`IMPORT_AUTOMATION_STOCK`), which writes in every stage but `off`. Any other value, the stages of later versions
               included, counts as `off`. An owner switch, never set in code, a seed, a migration, CI or a development environment.
             TEXT
      define("IMPORT_AUTOMATION_SHOP", group: :releases, label: "Shop the scheduled run writes to", type: :shop_domain,
             reader: :import_automation_shop, owner: true, shop: true, production_only: true, description: <<~TEXT),
               The shop the scheduled run writes to: the drafts of the stages `drafts` and `activate`, the activations of the stage
               `activate`, and the stock under `IMPORT_AUTOMATION_STOCK` and the prices under `IMPORT_AUTOMATION_PRICES` (in every stage but `off`).
               The `<name>.myshopify.com` domain (in the environment a scheme, a slash and capitals are ignored), which must be
               `SHOPIFY_SHOP_DOMAIN`. Not set, or another shop: no draft is created or activated and no stock or price is written, and the
               run says so. The
               schedule's `CONFIRM`. An owner switch, set with the stage.
             TEXT
      define("IMPORT_AUTOMATION_DRAFTS_PER_RUN", group: :releases, label: "Drafts a run", type: :integer, default: "3", accepts: 1..20,
             reader: :import_automation_drafts_per_run, owner: true, shop: true, description: <<~TEXT),
               Drafts one scheduled run creates at most in the stages that create drafts (`drafts`, `activate`), counted by
               attempts, not by successes. The first live run uses 1. There is no value for "no limit". An owner switch.
             TEXT
      define("IMPORT_AUTOMATION_DRAFTS_PER_DAY", group: :releases, label: "Drafts a day", type: :integer, default: "10", accepts: 1..100,
             reader: :import_automation_drafts_per_day, owner: true, shop: true, description: <<~TEXT),
               Drafts a business day (`BUSINESS_TIME_ZONE`), counted by attempts. The first live day uses 1. An owner switch.
             TEXT
      define("IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS", group: :releases, label: "Activate a draft after", type: :integer, default: "48",
             accepts: 1..336, unit: "h", reader: :import_automation_activate_after_hours, owner: true, shop: true, description: <<~TEXT),
               Hours between the creation of a draft by the scheduled run and its earliest activation in the stage `activate`
               (#29), so that the daily report names it before it goes live. There is no 0. An owner switch.
             TEXT
      define("IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN", group: :releases, label: "Activations a run", type: :integer, default: "3", accepts: 1..20,
             reader: :import_automation_activations_per_run, owner: true, shop: true, description: <<~TEXT),
               Drafts one scheduled run sets out to activate at most in the stage `activate`, counted by attempts, not by
               successes. The first live run uses 1. There is no value for "no limit". An owner switch.
             TEXT
      define("IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY", group: :releases, label: "Activations a day", type: :integer, default: "10", accepts: 1..100,
             reader: :import_automation_activations_per_day, owner: true, shop: true, description: <<~TEXT),
               Drafts a business day (`BUSINESS_TIME_ZONE`) the stage `activate` sets out to activate, counted by attempts. The
               first live day uses 1. An owner switch.
             TEXT
      define("IMPORT_AUTOMATION_STOCK", group: :releases, label: "Stock by the scheduled run", type: :boolean, default: "false",
             reader: :import_automation_stock?, owner: true, shop: true, production_only: true, description: <<~TEXT),
               Whether the scheduled run keeps the stock by itself (#30): maintenance runs of the stock, each on a dry run of
               the same run, for the products the database says the stock rule wants another number for than the shop last stated
               (`IMPORT.md`, "The stock, by itself"). With them it sets the warehouse location of goods that are in stock at the
               supplier from "In Production" to "Released in China" (#168). It writes no price, cost or discount (`IMPORT_AUTOMATION_PRICES`). It needs a stage
               that runs (`dry_run`, `drafts` or `activate`) and `IMPORT_AUTOMATION_SHOP` naming the configured shop; it is no stage. Only
               `true` switches it on. An owner switch, never set in code, a seed, a migration, CI or a development environment.
             TEXT
      define("IMPORT_AUTOMATION_STOCK_PER_RUN", group: :releases, label: "Stock writes a run", type: :integer, default: "10", accepts: 1..50,
             reader: :import_automation_stock_per_run, owner: true, shop: true, description: <<~TEXT),
               Products whose stock one scheduled run writes at most, counted by attempts, not by successes; a cut to 0 comes
               first, then what else lowers. Products of which only the warehouse location is due come after them and are not
               counted here: 10 a run at most, while its time allows. The writes of the prices (`IMPORT_AUTOMATION_PRICES`)
               have the same limit, counted apart. The first live run uses 1. There is no value for "no limit". An owner switch.
             TEXT
      define("IMPORT_AUTOMATION_STOCK_PER_DAY", group: :releases, label: "Stock writes a day", type: :integer, default: "40", accepts: 1..500,
             reader: :import_automation_stock_per_day, owner: true, shop: true, description: <<~TEXT),
               Products a business day (`BUSINESS_TIME_ZONE`) whose stock the scheduled run writes, counted by attempts. A
               product the rule only cuts to 0 (every variant due goes to 0, none is raised) is not counted and is taken beyond
               it, within the run's limit; a cut to a number above 0 counts. Products of which only the warehouse
               location is written are not counted. The writes of the prices (`IMPORT_AUTOMATION_PRICES`) have the same limit,
               counted apart; one that ends a discount is not counted. The first live day uses 1. An owner switch.
             TEXT
      define("IMPORT_AUTOMATION_PRICES", group: :releases, label: "Prices by the scheduled run", type: :boolean, default: "false",
             reader: :import_automation_prices?, owner: true, shop: true, production_only: true, description: <<~TEXT),
               Whether the scheduled run writes the prices by itself (#30, part 2), after the stock and in runs of their own
               (`IMPORT.md`, "The prices, by themselves"): the discounts a person entered, which start, change and end by
               themselves; and for the products the import created and whose stock it keeps, a price that rose, the cost and a
               warehouse location a person set. A price a person lowered in Shopify is raised back to the plan's when the run
               next writes that product's prices. It needs `IMPORT_AUTOMATION_STOCK` and what that needs; alone it does
               nothing. Its limits are `IMPORT_AUTOMATION_STOCK_PER_RUN` and `_PER_DAY`, counted apart from the stock. Only
               `true` switches it on. An owner switch, never set in code, a seed, a migration, CI or a development environment.
             TEXT
      define("IMPORT_AUTOMATION_MODEL_VARIANTS", group: :releases, label: "Drafts with a model's variants", type: :boolean, default: "false",
             reader: :import_automation_model_variants?, owner: true, shop: true, production_only: true, description: <<~TEXT),
               Whether the stages that create drafts (`drafts`, `activate`) create a product whose edition or colour a model named
               (`IMPORT.md`, "Variants"), or for which it read from the photos what a letter stands for ("What the letters stand for"). Off:
               such a product waits for a person's push; a value a person set passes. An owner switch.
             TEXT
      define("IMPORT_AUTOMATION_SINCE", group: :releases, label: "First day of new listings", type: :day,
             reader: :import_automation_since, owner: true, shop: true, description: <<~TEXT),
               A day, `YYYY-MM-DD` in `BUSINESS_TIME_ZONE`: a listing the feed first saw on or after it is new to the scheduled run.
               Without it, or with anything that is not such a day, no new listing is taken in (what is due again still is). It
               bounds the drafts of the stages `drafts` and `activate` the same way: only a product whose listing was first seen on or after it is
               created, and without it none is. A listing whose first picture was uploaded more than 7 days before the feed first saw
               it is left to a person, whatever this day is. An owner switch: it decides which listings the run spends model money on and
               creates in the shop.
             TEXT
      define("SHOPIFY_ADMIN_PUSH_ENABLED", group: :releases, label: "Pushes from the admin interface", type: :boolean, default: "false",
             reader: :shopify_admin_push_enabled?, owner: true, shop: true, production_only: true, description: <<~TEXT),
               Whether the admin interface may push a product into the shop, activate a draft the import created, and keep a
               product's stock (a maintenance run). While it is off, the interface reads the shop in a dry run and takes the
               decisions about what it found, says that pushes are not released, and `ShopPushJob` builds no client that may
               write. With it on, each push is still one product, resting on a dry run and confirmed on a page of its own that
               names the product and the shop, and the job checks this setting again when it runs (`SHOPIFY.md`, "Pushing from
               the admin interface"). The same switch lets "Confirm" of the page "Franchises" create the shop's entry of one
               franchise (`SHOPIFY.md`, "A franchise's entry"); while it is off, that page confirms in the app alone and says
               that the entry is created in Shopify. An owner switch.
             TEXT
      define("IMPORT_AI_ENABLED", group: :releases, label: "Model work in the preparation", type: :boolean, default: "false",
             reader: :import_ai_enabled?, owner: true, description: <<~TEXT),
               Whether the preparation may ask a model (content review, analysis, description, translation). Needs
               `OPENAI_API_KEY` as well. While it is off, the model steps wait and everything else is prepared. An owner switch.
             TEXT
      define("IMPORT_JOIN_SUCCESSORS", group: :releases, label: "Joining successor listings", type: :boolean, default: "false",
             reader: :import_join_successors?, owner: true, production_only: true, description: <<~TEXT),
               Whether a preparation joins a successor listing (a pre-order that returns in stock under a new URL, or a listing
               that is gone or shown as discontinued and returns in stock under a new one) into its product of the shop by itself,
               where the rule, the variants and the title, the photos' evidence or the model's comparison agree (a listing that was
               no pre-order: the title and an agreeing photo; never where a title leaves a word the other lacks) (`IMPORT.md`, "A
               successor listing"). Off, every such pair is proposed and a person joins it. Only `true` switches it on. An owner
               switch, never set in code, a seed, a migration, CI or a development environment.
             TEXT
      define("FEEDS_PUBLIC", group: :releases, label: "Feeds without a token", type: :boolean, default: "false",
             reader: :feeds_public?, owner: true, description: <<~TEXT),
               `true` serves `/feed.xml` and `/feed.json` without a token. An owner switch.
             TEXT

      # --- Connections --------------------------------------------------------------
      define("APP_HOST", group: :connections, label: "Host names of the app", type: :hosts, reader: :app_hosts, owner: true,
             description: <<~TEXT),
               Comma-separated host names the app answers to: the exact name `heroku domains` shows (it carries a random suffix,
               e.g. `your-app-name-1a2b3c4d5e6f.herokuapp.com`) plus any custom domain. Read at every request, so a change holds
               without a restart. With a name it enables Rails host authorization, and thereby fixes the hostnames the OAuth issuer
               and the MCP resource URL can take; without one every host is allowed. Links in mails use its first name; without one
               they point to localhost. An owner switch.
             TEXT
      define("SHOPIFY_SHOP_DOMAIN", group: :connections, label: "The shop's domain", type: :shop_domain, reader: :shopify_shop_domain,
             owner: true, shop: true, description: <<~TEXT),
               The shop's `<name>.myshopify.com` domain. Any other host is not accepted. Without it and the credentials nothing is
               sent to Shopify (`SHOPIFY.md`). An owner switch.
             TEXT
      define("SHOPIFY_API_VERSION", group: :connections, label: "Shopify API version", type: :api_version,
             default: FeedSettings::SHOPIFY_API_VERSION, reader: :shopify_api_version, owner: true, shop: true, description: <<~TEXT),
               Admin API version in the form `YYYY-MM` (a quarterly version). Anything else falls back to the default. The version
               is pinned: every document was checked against the default, and raising it is a change of its own (`SHOPIFY.md`).
               An owner switch.
             TEXT
      define("STOREMATE_API_HOST", group: :connections, label: "StoreMate's host", type: :public_host, reader: :storemate_api_host, owner: true,
             description: <<~TEXT),
               Host name of StoreMate, whose units the app reads over its API (`SHOPIFY.md`, "StoreMate over its API"): a name alone,
               https on the usual port. Without it, or with anything that is not a public host name, StoreMate is not asked. An owner
               switch: it decides which host receives `STOREMATE_API_TOKEN`.
             TEXT
      define("SMTP_ADDRESS", group: :connections, label: "SMTP server", type: :text, reader: :smtp_address, owner: true, read: :start,
             description: <<~TEXT),
               Host name of the SMTP server. Without it no mail is sent. `bin/rails mail:test TO=<address>` checks the settings.
               An owner switch: it decides which host receives `SMTP_USERNAME` and `SMTP_PASSWORD`.
             TEXT
      define("SMTP_PORT", group: :connections, label: "SMTP port", type: :integer, default: "587", accepts: 1..65_535,
             reader: :smtp_port, owner: true, read: :start, description: <<~TEXT),
               Port of the SMTP server. An owner switch.
             TEXT
      define("SMTP_AUTHENTICATION", group: :connections, label: "SMTP authentication", type: :choice, default: "plain",
             accepts: %w[plain login cram_md5].freeze, reader: :smtp_authentication, owner: true, read: :start, description: <<~TEXT),
               Authentication method (`plain`, `login`, `cram_md5`), used together with a user name only. An owner switch.
             TEXT
      define("SMTP_ENCRYPTION", group: :connections, label: "SMTP encryption", type: :choice, default: "starttls (tls on port 465)",
             accepts: -> { Rails.env.production? ? %w[starttls tls] : %w[starttls tls none] }, owner: true, read: :start,
             reader: -> { FeedSettings.smtp_encryption(FeedSettings.smtp_port) }, description: <<~TEXT),
               `starttls`, `tls` (implicit TLS) or `none`. `none` is for a local mail catcher only, and the page does not take it
               in production. An unknown value counts as the default, so mail stays encrypted. An owner switch: it decides whether
               the credentials cross the network in clear text.
             TEXT
      define("SMTP_DOMAIN", group: :connections, label: "SMTP HELO domain", type: :text, reader: :smtp_domain, read: :start,
             description: <<~TEXT),
               HELO domain, if the provider asks for one.
             TEXT

      # --- Access boundaries ----------------------------------------------------------
      define("OAUTH_REDIRECT_HOSTS", group: :access, label: "OAuth redirect hosts", type: :redirect_hosts, default: "chatgpt.com",
             reader: :oauth_redirect_hosts, owner: true, description: <<~TEXT),
               Comma-separated hosts an OAuth redirect URI may point to (https only). Checked when an app is registered and on
               every authorization request (`MCP.md`). An owner switch: it decides who may receive an authorization code.
             TEXT
      define("MCP_ALLOWED_ORIGINS", group: :access, label: "MCP browser origins", type: :origins, default: "https://chatgpt.com",
             reader: :mcp_allowed_origins, owner: true, description: <<~TEXT),
               Comma-separated browser origins that may call `/mcp` besides the application's own origin. Requests without an
               `Origin` header are not affected. An owner switch.
             TEXT
      define("ADMIN_SESSION_TTL_DAYS", group: :access, label: "Admin session lifetime", type: :integer, default: "14", accepts: 1..90,
             unit: "days", reader: :admin_session_ttl_days, description: <<~TEXT),
               Admin session lifetime: a session idle for longer ends.
             TEXT

      # --- Requests to suppliers (AGENTS.md, rule 7) -------------------------------------
      define("SCRAPER_USER_AGENT", group: :supplier, label: "User-Agent", type: :user_agent, default: FeedSettings::DEFAULT_USER_AGENT,
             reader: :scraper_user_agent, owner: true, description: <<~TEXT),
               Outbound `User-Agent`. The text before the first `/` is the robots.txt product token; the page keeps it, so it can
               change the version and the comment, never who the app says it is. An owner switch.
             TEXT
      define("SCRAPER_CONTACT", group: :supplier, label: "Contact in the User-Agent", type: :contact, reader: :scraper_contact,
             owner: true, personal: true, description: <<~TEXT),
               Contact URL or address appended to the outbound `User-Agent`, e.g. `https://handsomecake.example/bot`. Recommended
               in production. A personal value. An owner switch.
             TEXT
      define("HTTP_MAX_RETRIES", group: :supplier, label: "Retries", type: :integer, default: "3", accepts: 0..3,
             reader: :http_max_retries, description: <<~TEXT),
               Retries for transient failures. A refusal (401, 403, 451, a challenge) is never retried. The page takes no more
               than today's default.
             TEXT
      define("HTTP_RETRY_BASE_DELAY", group: :supplier, label: "First pause before a new try", type: :seconds, default: "2", accepts: 2..60, unit: "s",
             reader: :http_retry_base_delay, description: <<~TEXT),
               Exponential backoff: its base. The page takes no shorter pause than today's default.
             TEXT
      define("SYNC_MIN_REQUEST_INTERVAL", group: :supplier, label: "Request interval fallback", type: :seconds, default: "5",
             accepts: 5..600, unit: "s", reader: :default_request_interval, description: <<~TEXT),
               Fallback spacing between requests to a supplier host when the supplier row sets none (FNC is seeded with 10 s).
               The row's value always wins, and robots.txt's Crawl-delay where it is longer.
             TEXT
      define("ROBOTS_CACHE_TTL_SECONDS", group: :supplier, label: "robots.txt reuse", type: :integer, default: "86400",
             accepts: 300..86_400, unit: "s", reader: :robots_cache_ttl_seconds, description: <<~TEXT),
               How long a fetched robots.txt is reused. The page takes no more than a day.
             TEXT
      define("HTTP_MAX_BACKOFF", group: :supplier, label: "Longest pause the app picks itself", type: :seconds, default: "60", accepts: 10..600, unit: "s",
             reader: :http_max_backoff, description: <<~TEXT),
               Exponential backoff: its cap. Not below the base.
             TEXT
      define("HTTP_MAX_RETRY_AFTER", group: :supplier, label: "Longest Retry-After", type: :seconds, default: "120", accepts: 0..3600,
             unit: "s", reader: :http_max_retry_after, description: <<~TEXT),
               Longest `Retry-After` the app waits for; longer ones end the run.
             TEXT
      define("HTTP_OPEN_TIMEOUT", group: :supplier, label: "Connection timeout", type: :seconds, default: "10", accepts: 1..60, unit: "s",
             reader: :http_open_timeout, description: <<~TEXT),
               Connection timeout.
             TEXT
      define("HTTP_READ_TIMEOUT", group: :supplier, label: "Read timeout", type: :seconds, default: "30", accepts: 5..120, unit: "s",
             reader: :http_read_timeout, description: <<~TEXT),
               Read timeout.
             TEXT
      define("HTTP_MAX_RESPONSE_BYTES", group: :supplier, label: "Largest response", type: :integer, default: "5000000",
             accepts: 100_000..20_000_000, unit: "bytes", reader: :http_max_response_bytes, description: <<~TEXT),
               Responses larger than this are aborted.
             TEXT
      define("HTTP_MAX_REDIRECTS", group: :supplier, label: "Redirects followed", type: :integer, default: "3", accepts: 0..5,
             reader: :http_max_redirects, description: <<~TEXT),
               Redirect hops followed (each re-validated).
             TEXT

      # --- Synchronisation ----------------------------------------------------------------
      define("SYNC_INITIAL_PAGES", group: :synchronisation, label: "Pages of a first sync", type: :integer, default: "1", accepts: 1..5,
             reader: :sync_initial_pages, description: <<~TEXT),
               Catalog pages scanned by the very first sync of a supplier. Older pages are read only through
               `suppliers:initial_sync` with `PAGES` or `UNTIL` (rule 8).
             TEXT
      define("SYNC_MAX_PAGES", group: :synchronisation, label: "Pages a scan", type: :integer, default: "10", accepts: 1..30,
             reader: :sync_max_pages, description: <<~TEXT),
               Upper bound of catalog pages per incremental scan.
             TEXT
      define("SYNC_EXTRA_PAGES", group: :synchronisation, label: "Pages behind the boundary", type: :integer, default: "1", accepts: 0..5,
             reader: :sync_extra_pages, description: <<~TEXT),
               Pages scanned behind the boundary.
             TEXT
      define("SYNC_BOUNDARY_RUN_LENGTH", group: :synchronisation, label: "Boundary", type: :integer, default: "3", accepts: 1..20,
             reader: :sync_boundary_run_length, description: <<~TEXT),
               Consecutive known products that make a boundary.
             TEXT
      define("SYNC_DETAIL_LIMIT", group: :synchronisation, label: "Product pages a run", type: :integer, default: "60", accepts: 1..200,
             reader: :sync_detail_limit, description: <<~TEXT),
               Product pages fetched per run.
             TEXT
      define("SYNC_MAX_RUNTIME_SECONDS", group: :synchronisation, label: "Time budget of a run", type: :integer, default: "2400",
             accepts: 60..3300, unit: "s", reader: :sync_max_runtime_seconds, description: <<~TEXT),
               Time budget per run. Keep it below the scheduler interval.
             TEXT
      define("REFRESH_BATCH_SIZE", group: :synchronisation, label: "Products re-checked", type: :integer, default: "15", accepts: 1..100,
             reader: :refresh_batch_size, description: <<~TEXT),
               Products re-checked per `suppliers:refresh_existing` run, and per supplier and day by the daily run's job
               `listings`.
             TEXT
      define("RETRY_BATCH_SIZE", group: :synchronisation, label: "Products retried", type: :integer, default: "20", accepts: 1..100,
             reader: :retry_batch_size, description: <<~TEXT),
               Products retried per `suppliers:retry_failed` run.
             TEXT
      define("PRODUCT_MAX_FAILURES", group: :synchronisation, label: "Failures before giving up", type: :integer, default: "5",
             accepts: 1..50, reader: :product_max_failures, description: <<~TEXT),
               Consecutive failures after which a product is no longer retried automatically.
             TEXT
      define("NOT_FOUND_THRESHOLD", group: :synchronisation, label: "Not found before delisted", type: :integer, default: "3",
             accepts: 2..20, reader: :not_found_threshold, description: <<~TEXT),
               Consecutive "not found" answers before a product is flagged as delisted; the page takes no fewer than two (rule 9:
               nothing is deleted after one failure).
             TEXT
      define("SNAPSHOT_RETENTION_DAYS", group: :synchronisation, label: "Snapshots kept", type: :integer, default: "180",
             accepts: 30..3650, unit: "days", reader: :snapshot_retention_days, description: <<~TEXT),
               Raw page snapshots older than this are pruned.
             TEXT

      # --- Scheduled run, preparation, stock ----------------------------------------------
      define("IMPORT_AUTOMATION_LIMIT", group: :import, label: "Products a scheduled run", type: :integer, default: "10", accepts: 1..100,
             reader: :import_automation_limit, description: <<~TEXT),
               Products one scheduled run prepares, dry runs it makes, and supplier listings its dry runs read again for a
               starting stock, at most. The rest waits for the next run.
             TEXT
      define("IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS", group: :import, label: "Time box of a scheduled run", type: :integer,
             default: "2400", accepts: 60..3300, unit: "s", reader: :import_automation_max_runtime_seconds, description: <<~TEXT),
               Time box of a scheduled run. Keep it below the scheduler's interval.
             TEXT
      define("IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS", group: :import, label: "Dry run again after", type: :integer, default: "24",
             accepts: 1..336, unit: "h", reader: :import_automation_dry_run_after_hours, description: <<~TEXT),
               A ready product's dry run is made again when it is older than this, or older than the product's last preparation
               or decision.
             TEXT
      define("IMPORT_STEP_MAX_ATTEMPTS", group: :import, label: "Attempts of a step", type: :integer, default: "3", accepts: 1..10,
             reader: :import_step_max_attempts, description: <<~TEXT),
               How often a failed step is tried for the same input. After that it waits for a person or for changed data.
             TEXT
      define("EXCHANGE_RATE_MAX_AGE_DAYS", group: :import, label: "Age of the ECB rate", type: :integer, default: "7", accepts: 1..31,
             unit: "days", reader: :exchange_rate_max_age_days, description: <<~TEXT),
               How old the stored ECB reference rate may be for a price calculation. Without a rate that recent, prices wait.
             TEXT
      define("STOCK_REFILL_READING_MINUTES", group: :import, label: "Reading behind a refill", type: :integer, default: "30",
             accepts: 5..1440, unit: "min", reader: :stock_refill_reading_minutes, description: <<~TEXT),
               A refill rests on a reading of the supplier's listing at most this old; a maintenance run reads an older one again
               first, through the synchronisation.
             TEXT
      define("STOCK_SUPPLIER_MAX_AGE_HOURS", group: :import, label: "Age of a supplier reading", type: :integer, default: "72",
             accepts: 1..336, unit: "h", reader: :stock_supplier_max_age_hours, description: <<~TEXT),
               A listing not read within this time counts as unknown: no refill and no lowering rests on it, and a new product
               gets no starting stock from it; a push that would create the product reads an older one again first, through the
               synchronisation.
             TEXT
      define("STOCK_CHECK_BATCH_SIZE", group: :import, label: "Listings a stock check", type: :integer, default: "40", accepts: 1..500,
             reader: :stock_check_batch_size, description: <<~TEXT),
               How many listings `bin/rails stock:check_suppliers` reads in one run, and the daily run's job `stock_listings` in
               a day.
             TEXT
      define("STOCK_CHECK_AFTER_HOURS", group: :import, label: "Stock check again after", type: :integer, default: "24", accepts: 1..336,
             unit: "h", reader: :stock_check_after_hours, description: <<~TEXT),
               `stock:check_suppliers` reads a listing again once its last reading is older than this. The daily run takes 20
               hours where this is more, so that a listing read yesterday morning is read again this morning.
             TEXT
      define("STOREMATE_READING", group: :import, label: "Reading of StoreMate", type: :boolean, default: "false",
             reader: :storemate_reading?, description: <<~TEXT),
               Whether `bin/rails storemate:read` and the button "Read StoreMate again" ask StoreMate for its units (#21;
               `SHOPIFY.md`, "StoreMate over its API"). The last good answer is kept beside the uploaded exports;
               `STOREMATE_SOURCE` says which of the two is used. Each reading also reads the shop's numbers, by queries, and counts
               the own units of each variant, which are only shown. Needs `STOREMATE_API_HOST` and `STOREMATE_API_TOKEN`. Only `true`
               switches it on; off, no request is sent.
             TEXT
      define("STOREMATE_SOURCE", group: :import, label: "Source of StoreMate's units", type: :choice, default: "upload",
             accepts: FeedSettings::STOREMATE_SOURCES, reader: :storemate_source, description: <<~TEXT),
               What the proposals at "Take the stock over" and the stock files take StoreMate's units from: `upload`, the export a
               person uploaded and confirmed, or `api`, the last good reading (`SHOPIFY.md`, "StoreMate over its API"). The page
               "Purchases" changes it too. It moves no stock.
             TEXT

      # --- Model work ---------------------------------------------------------------------
      define("AI_VISION_MODEL", group: :ai, label: "Vision model", type: :model, default: "gpt-6-luna", reader: :ai_vision_model,
             description: <<~TEXT),
               Model for the content review of images, the product analysis and the image framing.
             TEXT
      define("AI_CONTENT_MODEL", group: :ai, label: "Content model", type: :model, default: "gpt-6-luna", reader: :ai_content_model,
             description: <<~TEXT),
               Model for descriptions and translations. A model an administrator chooses on the page of the description prompt
               takes its place for both, until someone chooses "As configured" or goes back to the built-in text (`AI.md`, "The
               description prompt").
             TEXT
      define("AI_CLASSIFICATION_MODEL", group: :ai, label: "Classification model", type: :model, default: "gpt-6-luna",
             reader: :ai_classification_model, description: <<~TEXT),
               Model for small text decisions (franchise names).
             TEXT
      define("AI_VARIANT_MODEL", group: :ai, label: "Variant model", type: :model, default: "gpt-6.1-terra", reader: :ai_variant_model,
             description: <<~TEXT),
               Model that reads a listing's option values where code does not (`AI.md`, "The variant options"). The stronger
               model by default, because a sure answer that passes code's checks holds without a person (owner, 2026-12-14);
               about 0.3 to 0.6 cent a listing, text only. It also says from the photos what a letter of a new product stands for,
               where the supplier's words do not ("What the photos say of a letter").
             TEXT
      define("AI_FALLBACK_MODEL", group: :ai, label: "Fallback model", type: :fallback_model, default: "gpt-6.1-terra",
             reader: :ai_fallback_model, description: <<~TEXT),
               Stronger model, asked only about an image the vision model stayed unsure about. `none` switches it off: such
               images then go to a person.
             TEXT
      define("AI_REASONING_EFFORT", group: :ai, label: "Reasoning effort", type: :choice, default: "low",
             accepts: FeedSettings::AI_REASONING_EFFORTS, reader: :ai_reasoning_effort, description: <<~TEXT),
               How much a model reasons. Not every model accepts every value.
             TEXT
      define("AI_REQUEST_TIMEOUT", group: :ai, label: "Model timeout", type: :seconds, default: "120", accepts: 1..600, unit: "s",
             reader: :ai_request_timeout, description: <<~TEXT),
               Longest wait for one answer.
             TEXT
      define("AI_MAX_RETRIES", group: :ai, label: "Model retries", type: :integer, default: "2", accepts: 0..5,
             reader: :ai_max_retries, description: <<~TEXT),
               Retries when the provider delivered nothing.
             TEXT
      define("AI_DAILY_BUDGET_USD", group: :ai, label: "Daily budget", type: :amount, default: "3", accepts: 0..100, unit: "USD",
             reader: :ai_daily_budget_usd, description: <<~TEXT),
               Estimated cost allowed per calendar day. `0` allows no paid call.
             TEXT
      define("AI_MONTHLY_BUDGET_USD", group: :ai, label: "Monthly budget", type: :amount, default: "30", accepts: 0..1000, unit: "USD",
             reader: :ai_monthly_budget_usd, description: <<~TEXT),
               Estimated cost allowed per calendar month.
             TEXT
      define("AI_MAX_COST_PER_PRODUCT_USD", group: :ai, label: "Cost a product", type: :amount, default: "0.5", accepts: 0..10,
             unit: "USD", reader: :ai_max_cost_per_product_usd, description: <<~TEXT),
               Estimated cost allowed per product within 30 days.
             TEXT
      define("AI_BENCHMARK_MAX_COST_USD", group: :ai, label: "Cost of a benchmark", type: :amount, default: "5", accepts: 0..100,
             unit: "USD", reader: :ai_benchmark_max_cost_usd, description: <<~TEXT),
               Cost cap of one `ai:benchmark` invocation (`MAX_COST` overrides it per invocation).
             TEXT

      # --- Daily run and report, images, API, MCP --------------------------------------------
      define("BUSINESS_TIME_ZONE", group: :daily, label: "Business time zone", type: :time_zone, default: "Europe/Berlin",
             reader: :business_time_zone, description: <<~TEXT),
               Where a day of the business begins: "today" for a purchase's date and the day after a take-over of the stock, the
               day of the import an assumed release date counts from, the day a model price is valid on, and the budget day and
               month, and the daily run's day and times (`REPORT_TIME`). Times stay UTC.
             TEXT
      define("REPORT_TIME", group: :daily, label: "Time of the daily report", type: :time, default: FeedSettings::REPORT_TIME_DEFAULT,
             reader: :report_time, description: <<~TEXT),
               The local time (`BUSINESS_TIME_ZONE`) from which the daily run sends the daily report; the listings are due three
               hours before it and the shop's stock one hour before. Anything else counts as `06:30`, and `ops:check` says so. The
               report goes at the first tick at or after it: with the entry at :30, a time at another minute is up to 59 minutes
               late. A later time than `23:30` would have no tick left on its day, so it is not accepted.
             TEXT
      define("DAILY_MAX_RUNTIME_SECONDS", group: :daily, label: "Time of a daily tick", type: :integer, default: "1500", accepts: 60..3000,
             unit: "s", reader: :daily_max_runtime_seconds, description: <<~TEXT),
               How long the supplier reads of one tick may take, both jobs together. With less than a minute left no job is
               begun; what is left is read at the next tick. Keep it below the minutes between the entry and the next hourly sync
               (:30 to :00).
             TEXT
      define("REPORT_TO", group: :daily, label: "Recipients of the daily report", type: :addresses, reader: :report_recipients,
             personal: true, description: <<~TEXT),
               The recipients of the daily report, comma separated. Without a valid address the report is built and stored and
               not sent. In the environment, entries that are not addresses are dropped, and so are duplicates; there is no
               fallback to `ADMIN_EMAIL` or any other address. A personal value: `ops:check` says only whether it is set, and how
               many valid addresses it holds.
             TEXT
      define("MAIL_FROM", group: :daily, label: "Sender of mail", type: :sender, default: "HandsomeCake Supplier Feed <no-reply@localhost>",
             reader: :mail_from, personal: true, description: <<~TEXT),
               Sender. Use an address the SMTP provider lets you send from. A personal value.
             TEXT
      define("IMAGE_MAX_BYTES", group: :daily, label: "Largest image", type: :integer, default: "25000000", accepts: 1_000_000..50_000_000,
             unit: "bytes", reader: :image_max_bytes, description: <<~TEXT),
               Largest gallery image that is downloaded for hashing and analysis. Larger files are refused.
             TEXT
      define("API_PAGE_SIZE_MAX", group: :daily, label: "Largest API page", type: :integer, default: "100", accepts: 1..100,
             reader: :api_page_size_max, description: <<~TEXT),
               The largest page of the REST API and the MCP tools (`openapi.yaml` names 100).
             TEXT
      define("API_PAGE_SIZE_DEFAULT", group: :daily, label: "API page", type: :integer, default: "25", accepts: 1..100,
             reader: :api_page_size_default, description: <<~TEXT),
               The page size of the REST API and the MCP tools when a request names none. Not above the largest page.
             TEXT
      define("MCP_CHANGE_SETTLE_SECONDS", group: :daily, label: "Delay before connected apps see a change", type: :integer, default: "5", accepts: 0..300,
             unit: "s", reader: :mcp_change_settle_seconds, description: <<~TEXT),
               Age a change must have before the MCP tool `list_product_changes` delivers it (protects the delta cursor against
               writes that commit late). `0` switches the delay off.
             TEXT

      # --- Processes: read when a process starts (lib/boot_settings.rb) ------------------------
      boot("WEB_CONCURRENCY", label: "Puma workers", description: <<~TEXT),
        Puma workers. `1` to `2` on Basic/Standard-1X dynos. Leave unset on macOS (forked workers crash in the PostgreSQL
        driver there; Linux is unaffected).
      TEXT
      boot("RAILS_MAX_THREADS", label: "Puma threads", description: <<~TEXT),
        Puma threads per process.
      TEXT
      boot("JOB_THREADS", label: "Job threads", description: <<~TEXT),
        Jobs a process works on at the same time.
      TEXT
      boot("DB_POOL", label: "Database connections", default: "RAILS_MAX_THREADS + JOB_THREADS + 5", description: <<~TEXT),
        Database connections per process. Set it only to override the calculation; not below the two threads + 2.
      TEXT
      boot("SOLID_QUEUE_IN_PUMA", label: "Jobs in the web process", description: <<~TEXT),
        Run the background jobs inside the web process. `false` when a separate job process runs them
        (`heroku ps:scale worker=1`).
      TEXT
      boot("RAILS_LOG_LEVEL", label: "Log level", description: <<~TEXT),
        Log level. `debug` is not offered on the page: at that level Active Record logs what it writes, supplier text
        included.
      TEXT

      # --- Stays in Heroku --------------------------------------------------------------------
      secret("DATABASE_URL", label: "Database URL", description: <<~TEXT),
        Set automatically by the Heroku Postgres add-on. It carries the database's password, and is needed before the
        settings can be read.
      TEXT
      secret("SECRET_KEY_BASE", label: "Secret key base", description: <<~TEXT),
        Signs the admin session cookie. Set it yourself: `heroku config:set SECRET_KEY_BASE="$(openssl rand -hex 64)"`.
        Changing it signs every admin out.
      TEXT
      secret("API_TOKEN", label: "API token", description: <<~TEXT),
        Bearer token for the REST API and feeds. Generate with `openssl rand -hex 32`. Without it the API answers `503
        api_not_configured`.
      TEXT
      secret("API_TOKENS", label: "Further API tokens", description: <<~TEXT),
        Additional comma-separated tokens, for rotation without downtime.
      TEXT
      secret("ADMIN_EMAIL", label: "First administrator's address", personal: true, description: <<~TEXT),
        Used by `db:seed` (run in the release phase) to create the first admin user if it does not exist. A personal value.
      TEXT
      secret("ADMIN_PASSWORD", label: "First administrator's password", description: <<~TEXT),
        Used by `db:seed` with `ADMIN_EMAIL`. At least 12 characters. Remove it from the config afterwards if you prefer
        (`heroku config:unset ADMIN_PASSWORD`).
      TEXT
      secret("OPENAI_API_KEY", label: "Model API key", description: <<~TEXT),
        API key for `api.openai.com`. Sent in the `Authorization` header only. Without it no model is called.
      TEXT
      secret("SHOPIFY_CLIENT_ID", label: "Shopify client ID", description: <<~TEXT),
        Client ID of the app from the Dev Dashboard.
      TEXT
      secret("SHOPIFY_CLIENT_SECRET", label: "Shopify client secret", description: <<~TEXT),
        Its client secret. With the two, an access token is requested and renewed (valid 24 hours, kept in memory only).
      TEXT
      secret("SHOPIFY_ADMIN_TOKEN", label: "Shopify admin token", description: <<~TEXT),
        Permanent Admin API token of an older custom app. Used instead of the client credentials when set. Sent in the
        `X-Shopify-Access-Token` header only.
      TEXT
      secret("SHOPIFY_WEBHOOK_SECRET", label: "Shopify webhook secret", description: <<~TEXT),
        The secret the shop signs its webhooks with; `SHOPIFY_CLIENT_SECRET` when not set. Needed only when the owner entered
        the webhook subscription in the shop's admin (Settings, Notifications, Webhooks), which signs with the key shown
        there; a subscription in the app's configuration is signed with the client secret. Without either, `POST
        /webhooks/shopify` takes nothing (`SHOPIFY.md`, "What the shop has").
      TEXT
      secret("SEAL_API_TOKEN", label: "Seal token", description: <<~TEXT),
        Token of Seal Subscriptions' Merchant API, the app that owns the shop's instalment plan. Without it nothing is sent to
        Seal. Sent in the `X-Seal-Token` header only.
      TEXT
      secret("STOREMATE_API_TOKEN", label: "StoreMate token", description: <<~TEXT),
        Token of StoreMate's API, the same as the one set on StoreMate's app. Sent in the `Authorization` header to
        `STOREMATE_API_HOST` only. Without it StoreMate is not asked.
      TEXT
      secret("SMTP_USERNAME", label: "SMTP user name", description: <<~TEXT),
        The SMTP login; at some providers an API token.
      TEXT
      secret("SMTP_PASSWORD", label: "SMTP password", description: <<~TEXT),
        The SMTP password. Used only together with a user name.
      TEXT
      define("RAILS_ENV", group: :heroku, label: "Rails environment", type: :text, stays: :platform, description: <<~TEXT),
        `production`. Set explicitly in the deployment guide so the deployment does not rely on buildpack defaults.
      TEXT
      define("RACK_ENV", group: :heroku, label: "Rack environment", type: :text, stays: :platform, description: <<~TEXT),
        `production`, like `RAILS_ENV`.
      TEXT
      define("FNC_ROBOTS_POLICY", group: :heroku, label: "FNC robots policy at seeding", type: :text, default: "permission_granted",
             stays: :seeding, description: <<~TEXT),
        Robots policy written when the FNC supplier row is first created: `permission_granted` or `enforce`. See
        `FNC_INTEGRATION.md`. The settings page does not change a supplier's robots policy (rule 7).
      TEXT
      define("FNC_ROBOTS_PERMISSION_NOTE", group: :heroku, label: "FNC permission note at seeding", type: :text, stays: :seeding,
             description: <<~TEXT),
        Free-text note stored with the supplier describing the permission.
      TEXT
      define("DATABASE_NAME", group: :heroku, label: "Development database", type: :text, stays: :development, description: <<~TEXT),
        Development database name.
      TEXT
      define("TEST_ENV_NUMBER", group: :heroku, label: "Test database suffix", type: :text, stays: :development, description: <<~TEXT)
        Suffix for the test database (parallel test runs).
      TEXT
    ].freeze

    BY_KEY = ALL.index_by(&:key).freeze

    # Names that are read from the environment and are not settings: the
    # options of one task call, and what the platform sets.
    NOT_SETTINGS = %w[
      PAGES UNTIL MAX_PAGES DETAIL_LIMIT MAX_RUNTIME FORCE LIMIT PRODUCTS PRODUCT BY CONFIRM WRITE AGAIN DAY HOURS FORMAT FILE TO
      EMAIL PASSWORD MAX_COST MODELS USD RATE SAMPLE_QUERY SELLING_PLAN_GROUP FIND CHECK SCAN SHOP_PRODUCT UNLINK ANOTHER_STATUE
      MAINTAIN REPLACE_OWN_SKUS ACTIVATE AFTER LIST KEY REVOKE PORT DYNO PIDFILE CI TZ TMPDIR BUNDLE_GEMFILE VIPS_WARNING
      START STOP RESUME
    ].freeze

    module_function

    def [](key) = BY_KEY[key.to_s]
    def all = ALL
    def movable = ALL.select(&:movable?)
    def stays = ALL.reject(&:movable?)
    def secrets = ALL.select(&:secret?)
    def personal = ALL.select(&:personal?)
    def owner_switches = ALL.select(&:owner?)
    def at_start = ALL.select(&:start?)

    # The groups in their order, each with its settings; owner switches first.
    def grouped(definitions = ALL)
      GROUPS.filter_map do |group, title|
        members = definitions.select { |definition| definition.group == group }
        [ group, title, members ] if members.any?
      end
    end
  end
end
