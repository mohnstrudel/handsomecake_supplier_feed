# Settings and environment variables

Every setting has a safe default except the secrets. Secrets must never be
committed.

## Where a value comes from

The registry `FeedSettings::Registry` (`app/lib/feed_settings/registry.rb`)
lists every setting the application reads: its group, type, default, what
the settings page accepts, a description, whether it is an owner switch,
and whether it is read where it is used or when a process starts. The
tables below are written from it (`bin/rails settings:docs`); a spec fails
when they disagree with it.

A setting's value comes from, in this order:

1. **the settings page** (**Admin → Settings**, table `settings`): a value
   saved there. A saved value that a later release no longer accepts gives
   the **default**, never Heroku's value, and the page and `ops:check` say
   so;
2. **Heroku**: the config var of the same name (`heroku config:set
   NAME=value` in production, your shell in development);
3. **the default** of the registry.

With nothing saved the application reads exactly what it read before the
settings page existed. The page and `bin/rails ops:check` name the source
of every value, and mark a Heroku value the page would not accept: such a
value is read as before (clamped or defaulted as each setting says).

The variables of the last table stay in Heroku: a secret, or what is
needed before the database can be read. The page shows them as "set" or
"not set", never their value.

## Saving a value

* **A setting that is not an owner switch** is saved or cleared on its
  page by any signed-in administrator. The page refuses a value outside
  what it accepts, with the reason, and never clamps.
* **An owner switch** (marked in the tables) is changed only by an
  administrator marked as owner: its form leads to a confirmation page
  that names the change, what it does and, for a switch of the shop, the
  shop's domain, and changes nothing; that page's button saves, with the
  owner's password. A wrong password saves nothing and is counted in the
  database (table `reauth_failures`), per administrator: after five in
  fifteen minutes the next attempt, the right password included, is
  refused until fifteen minutes have passed since them. The confirmation
  page shows the value as it will be saved (`yes` as `true`). An
  administrator who is not an owner sees the switches read-only. Switches
  marked "production only" are never saved in a development environment
  (the specs save them against the stand-ins).
* **Who is an owner**: `bin/rails admin:owner EMAIL=<address>` marks an
  administrator that exists, `REVOKE=yes` takes the mark away, on the app.
  No page, seed or migration marks one. Without an owner the owner
  switches are changed in Heroku only.
* **Guards**: `APP_HOST` keeps the host the page is open on, both the
  `Host` header and a host a proxy forwarded; `SHOPIFY_SHOP_DOMAIN` stays
  the domain the app wrote to once it holds or wrote a product of the shop,
  through a clearing too (and a dry run read before a change of it is no
  basis for a write); a list with an empty entry, or with none, is
  refused; `IMPORT_AUTOMATION_SHOP` is the configured domain or nothing; the
  user agent keeps its product token; the four settings that protect FNC
  (retries, base delay, request interval, robots.txt cache) go no further
  than today's defaults, and the volume settings keep the clamps Heroku's
  values had; `HTTP_MAX_BACKOFF` is not below
  `HTTP_RETRY_BASE_DELAY`, `API_PAGE_SIZE_DEFAULT` not above
  `API_PAGE_SIZE_MAX`, and `DB_POOL` covers `RAILS_MAX_THREADS` and
  `JOB_THREADS`.
* **A personal value** (`REPORT_TO`, `MAIL_FROM`, `SCRAPER_CONTACT`) is
  kept in `settings` alone: the page asks for it anew and never shows it,
  not on the confirmation page of `SCRAPER_CONTACT` either ("a new value
  (not shown)"), where it travels in a POST and a hidden field, never in
  an address; the history, the logs, the daily report and `ops:check` say
  only that it changed or is set.
* **The history**: every save, clearing and takeover is a row of
  `setting_changes`, which is only added to. The daily report lists the
  changes of owner switches of its day, without who.
* **The takeover** ("Take over from Heroku") copies each config var the
  page has no value for, as the value in effect, once; afterwards the page
  lists the config vars a saved value overrides, as a `heroku config:unset`
  line to copy ([`HEROKU_DEPLOYMENT.md`](HEROKU_DEPLOYMENT.md), "Taking the
  settings over").
* **The way back**: `heroku run bin/rails settings:clear KEY=<KEY>
  BY=<who>` removes the page's value of one setting, so that the config
  var or the default holds again. It only clears, records who, and prints
  the value now in effect (a personal one as "set"). For an owner switch it
  first prints what would be in effect afterwards and from where (Heroku or
  the default) and changes nothing; `CONFIRM=yes` clears.

## When a value is read

A setting is read where it is used: a web request reads the saved settings
once, a job or a task at each read, so that a run sees a change at its next
read. Two kinds are read when a process starts, marked "read at the start"
below, and take effect after the next restart (`heroku restart`, a deploy,
or Heroku's daily restart; a Scheduler run at its next start):

* the six **process settings** (`WEB_CONCURRENCY`, `RAILS_MAX_THREADS`,
  `JOB_THREADS`, `DB_POOL`, `SOLID_QUEUE_IN_PUMA`, `RAILS_LOG_LEVEL`). Puma,
  the database configuration and the log level need them before Rails is
  loaded, so `lib/boot_settings.rb` reads them in production with one
  query through the pg gem (three seconds at most). When that read fails
  (no database, no table) the process starts with Heroku's value, else
  the default, and logs `settings.boot_unreadable`; the settings page says
  so as well. Outside production they come from the environment alone;
* the **SMTP settings** (`SMTP_ADDRESS`, `SMTP_PORT`, `SMTP_DOMAIN`,
  `SMTP_AUTHENTICATION`, `SMTP_ENCRYPTION`), read when the mail
  configuration is set up. Where the table cannot be read then, they come
  from the environment.

`APP_HOST` is read at every request (the host check of production), so a
saved value holds without a restart; the health check `/up` answers
whatever it holds.

## The settings

<!-- settings:begin: written by bin/rails settings:docs from FeedSettings::Registry; edit the registry, not this part -->

### Owner switches: what the app is allowed to do

| Setting | Default | Accepted | What it does |
| --- | --- | --- | --- |
| `IMPORT_AUTOMATION`<br>(owner switch) | `off` | `off`, `dry_run`, `drafts`, `activate` | The stage of the scheduled run (`bin/rails imports:automate`): `off` does nothing; `dry_run` prepares what is new or due again and makes dry runs of the push, and creates, completes and activates nothing; `drafts` does the same and then creates the new products nothing stands in the way of as drafts in the shop `IMPORT_AUTOMATION_SHOP` names (`IMPORT.md`, "The drafts"); `activate` does what `drafts` does and then activates the drafts the scheduled run created itself, once they have waited and are what was planned (`IMPORT.md`, "The activations"). `drafts` and `activate` create drafts, and only `activate` activates; there is no "or higher". The stock has a switch of its own (`IMPORT_AUTOMATION_STOCK`), which writes in every stage but `off`. Any other value, the stages of later versions included, counts as `off`. An owner switch, never set in code, a seed, a migration, CI or a development environment. |
| `IMPORT_AUTOMATION_SHOP`<br>(owner switch) | – | `<name>.myshopify.com` | The shop the scheduled run writes to: the drafts of the stages `drafts` and `activate`, the activations of the stage `activate`, and the stock under `IMPORT_AUTOMATION_STOCK` and the prices under `IMPORT_AUTOMATION_PRICES` (in every stage but `off`). The `<name>.myshopify.com` domain (in the environment a scheme, a slash and capitals are ignored), which must be `SHOPIFY_SHOP_DOMAIN`. Not set, or another shop: no draft is created or activated and no stock or price is written, and the run says so. The schedule's `CONFIRM`. An owner switch, set with the stage. |
| `IMPORT_AUTOMATION_DRAFTS_PER_RUN`<br>(owner switch) | `3` | 1 to 20 | Drafts one scheduled run creates at most in the stages that create drafts (`drafts`, `activate`), counted by attempts, not by successes. The first live run uses 1. There is no value for "no limit". An owner switch. |
| `IMPORT_AUTOMATION_DRAFTS_PER_DAY`<br>(owner switch) | `10` | 1 to 100 | Drafts a business day (`BUSINESS_TIME_ZONE`), counted by attempts. The first live day uses 1. An owner switch. |
| `IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS`<br>(owner switch) | `48` | 1 to 336 h | Hours between the creation of a draft by the scheduled run and its earliest activation in the stage `activate` (#29), so that the daily report names it before it goes live. There is no 0. An owner switch. |
| `IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN`<br>(owner switch) | `3` | 1 to 20 | Drafts one scheduled run sets out to activate at most in the stage `activate`, counted by attempts, not by successes. The first live run uses 1. There is no value for "no limit". An owner switch. |
| `IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY`<br>(owner switch) | `10` | 1 to 100 | Drafts a business day (`BUSINESS_TIME_ZONE`) the stage `activate` sets out to activate, counted by attempts. The first live day uses 1. An owner switch. |
| `IMPORT_AUTOMATION_STOCK`<br>(owner switch) | `false` | `true` or `false` | Whether the scheduled run keeps the stock by itself (#30): maintenance runs of the stock, each on a dry run of the same run, for the products the database says the stock rule wants another number for than the shop last stated (`IMPORT.md`, "The stock, by itself"). With them it sets the warehouse location of goods that are in stock at the supplier from "In Production" to "Released in China" (#168). It writes no price, cost or discount (`IMPORT_AUTOMATION_PRICES`). It needs a stage that runs (`dry_run`, `drafts` or `activate`) and `IMPORT_AUTOMATION_SHOP` naming the configured shop; it is no stage. Only `true` switches it on. An owner switch, never set in code, a seed, a migration, CI or a development environment. |
| `IMPORT_AUTOMATION_STOCK_PER_RUN`<br>(owner switch) | `10` | 1 to 50 | Products whose stock one scheduled run writes at most, counted by attempts, not by successes; a cut to 0 comes first, then what else lowers. Products of which only the warehouse location is due come after them and are not counted here: 10 a run at most, while its time allows. The writes of the prices (`IMPORT_AUTOMATION_PRICES`) have the same limit, counted apart. The first live run uses 1. There is no value for "no limit". An owner switch. |
| `IMPORT_AUTOMATION_STOCK_PER_DAY`<br>(owner switch) | `40` | 1 to 500 | Products a business day (`BUSINESS_TIME_ZONE`) whose stock the scheduled run writes, counted by attempts. A product the rule only cuts to 0 (every variant due goes to 0, none is raised) is not counted and is taken beyond it, within the run's limit; a cut to a number above 0 counts. Products of which only the warehouse location is written are not counted. The writes of the prices (`IMPORT_AUTOMATION_PRICES`) have the same limit, counted apart; one that ends a discount is not counted. The first live day uses 1. An owner switch. |
| `IMPORT_AUTOMATION_PRICES`<br>(owner switch) | `false` | `true` or `false` | Whether the scheduled run writes the prices by itself (#30, part 2), after the stock and in runs of their own (`IMPORT.md`, "The prices, by themselves"): the discounts a person entered, which start, change and end by themselves; and for the products the import created and whose stock it keeps, a price that rose, the cost and a warehouse location a person set. A price a person lowered in Shopify is raised back to the plan's when the run next writes that product's prices. It needs `IMPORT_AUTOMATION_STOCK` and what that needs; alone it does nothing. Its limits are `IMPORT_AUTOMATION_STOCK_PER_RUN` and `_PER_DAY`, counted apart from the stock. Only `true` switches it on. An owner switch, never set in code, a seed, a migration, CI or a development environment. |
| `IMPORT_AUTOMATION_MODEL_VARIANTS`<br>(owner switch) | `false` | `true` or `false` | Whether the stages that create drafts (`drafts`, `activate`) create a product whose edition or colour a model named (`IMPORT.md`, "Variants"), or for which it read from the photos what a letter stands for ("What the letters stand for"). Off: such a product waits for a person's push; a value a person set passes. An owner switch. |
| `IMPORT_AUTOMATION_SINCE`<br>(owner switch) | – | `YYYY-MM-DD`, a real day | A day, `YYYY-MM-DD` in `BUSINESS_TIME_ZONE`: a listing the feed first saw on or after it is new to the scheduled run. Without it, or with anything that is not such a day, no new listing is taken in (what is due again still is). It bounds the drafts of the stages `drafts` and `activate` the same way: only a product whose listing was first seen on or after it is created, and without it none is. A listing whose first picture was uploaded more than 7 days before the feed first saw it is left to a person, whatever this day is. An owner switch: it decides which listings the run spends model money on and creates in the shop. |
| `SHOPIFY_ADMIN_PUSH_ENABLED`<br>(owner switch) | `false` | `true` or `false` | Whether the admin interface may push a product into the shop, activate a draft the import created, and keep a product's stock (a maintenance run). While it is off, the interface reads the shop in a dry run and takes the decisions about what it found, says that pushes are not released, and `ShopPushJob` builds no client that may write. With it on, each push is still one product, resting on a dry run and confirmed on a page of its own that names the product and the shop, and the job checks this setting again when it runs (`SHOPIFY.md`, "Pushing from the admin interface"). The same switch lets "Confirm" of the page "Franchises" create the shop's entry of one franchise (`SHOPIFY.md`, "A franchise's entry"); while it is off, that page confirms in the app alone and says that the entry is created in Shopify. An owner switch. |
| `IMPORT_AI_ENABLED`<br>(owner switch) | `false` | `true` or `false` | Whether the preparation may ask a model (content review, analysis, description, translation). Needs `OPENAI_API_KEY` as well. While it is off, the model steps wait and everything else is prepared. An owner switch. |
| `IMPORT_JOIN_SUCCESSORS`<br>(owner switch) | `false` | `true` or `false` | Whether a preparation joins a successor listing (a pre-order that returns in stock under a new URL, or a listing that is gone or shown as discontinued and returns in stock under a new one) into its product of the shop by itself, where the rule, the variants and the title, the photos' evidence or the model's comparison agree (a listing that was no pre-order: the title and an agreeing photo; never where a title leaves a word the other lacks) (`IMPORT.md`, "A successor listing"). Off, every such pair is proposed and a person joins it. Only `true` switches it on. An owner switch, never set in code, a seed, a migration, CI or a development environment. |
| `FEEDS_PUBLIC`<br>(owner switch) | `false` | `true` or `false` | `true` serves `/feed.xml` and `/feed.json` without a token. An owner switch. |

### Connections

| Setting | Default | Accepted | What it does |
| --- | --- | --- | --- |
| `APP_HOST`<br>(owner switch) | – | 1 to 10 host names, comma separated | Comma-separated host names the app answers to: the exact name `heroku domains` shows (it carries a random suffix, e.g. `your-app-name-1a2b3c4d5e6f.herokuapp.com`) plus any custom domain. Read at every request, so a change holds without a restart. With a name it enables Rails host authorization, and thereby fixes the hostnames the OAuth issuer and the MCP resource URL can take; without one every host is allowed. Links in mails use its first name; without one they point to localhost. An owner switch. |
| `SHOPIFY_SHOP_DOMAIN`<br>(owner switch) | – | `<name>.myshopify.com` | The shop's `<name>.myshopify.com` domain. Any other host is not accepted. Without it and the credentials nothing is sent to Shopify (`SHOPIFY.md`). An owner switch. |
| `SHOPIFY_API_VERSION`<br>(owner switch) | `2026-10` | `YYYY-MM`, a quarterly version (`-01`, `-04`, `-07`, `-10`) | Admin API version in the form `YYYY-MM` (a quarterly version). Anything else falls back to the default. The version is pinned: every document was checked against the default, and raising it is a change of its own (`SHOPIFY.md`). An owner switch. |
| `STOREMATE_API_HOST`<br>(owner switch) | – | one host name with a dot; no scheme, path, port, IP address or `localhost` | Host name of StoreMate, whose units the app reads over its API (`SHOPIFY.md`, "StoreMate over its API"): a name alone, https on the usual port. Without it, or with anything that is not a public host name, StoreMate is not asked. An owner switch: it decides which host receives `STOREMATE_API_TOKEN`. |
| `SMTP_ADDRESS`<br>(owner switch, read at the start) | – | a host name | Host name of the SMTP server. Without it no mail is sent. `bin/rails mail:test TO=<address>` checks the settings. An owner switch: it decides which host receives `SMTP_USERNAME` and `SMTP_PASSWORD`. |
| `SMTP_PORT`<br>(owner switch, read at the start) | `587` | 1 to 65535 | Port of the SMTP server. An owner switch. |
| `SMTP_AUTHENTICATION`<br>(owner switch, read at the start) | `plain` | `plain`, `login`, `cram_md5` | Authentication method (`plain`, `login`, `cram_md5`), used together with a user name only. An owner switch. |
| `SMTP_ENCRYPTION`<br>(owner switch, read at the start) | `starttls (tls on port 465)` | `starttls`, `tls`; `none` outside production | `starttls`, `tls` (implicit TLS) or `none`. `none` is for a local mail catcher only, and the page does not take it in production. An unknown value counts as the default, so mail stays encrypted. An owner switch: it decides whether the credentials cross the network in clear text. |
| `SMTP_DOMAIN`<br>(read at the start) | – | a host name | HELO domain, if the provider asks for one. |

### Access boundaries

| Setting | Default | Accepted | What it does |
| --- | --- | --- | --- |
| `OAUTH_REDIRECT_HOSTS`<br>(owner switch) | `chatgpt.com` | 1 to 10 host names with a dot, comma separated; no scheme, path, wildcard, IP address or `localhost` | Comma-separated hosts an OAuth redirect URI may point to (https only). Checked when an app is registered and on every authorization request (`MCP.md`). An owner switch: it decides who may receive an authorization code. |
| `MCP_ALLOWED_ORIGINS`<br>(owner switch) | `https://chatgpt.com` | 1 to 10 of `https://host` or `https://host:port`, comma separated | Comma-separated browser origins that may call `/mcp` besides the application's own origin. Requests without an `Origin` header are not affected. An owner switch. |
| `ADMIN_SESSION_TTL_DAYS` | `14` | 1 to 90 days | Admin session lifetime: a session idle for longer ends. |

### Requests to suppliers

| Setting | Default | Accepted | What it does |
| --- | --- | --- | --- |
| `SCRAPER_USER_AGENT`<br>(owner switch) | `HandsomeCakeSupplierFeed/1.0 (supplier catalog synchronisation)` | `HandsomeCakeSupplierFeed/<version>`, then at most one comment in parentheses; printable ASCII, 200 characters | Outbound `User-Agent`. The text before the first `/` is the robots.txt product token; the page keeps it, so it can change the version and the comment, never who the app says it is. An owner switch. |
| `SCRAPER_CONTACT`<br>(owner switch) | – | an `https://` URL or an e-mail address, 120 characters, no parentheses | Contact URL or address appended to the outbound `User-Agent`, e.g. `https://handsomecake.example/bot`. Recommended in production. A personal value. An owner switch. |
| `HTTP_MAX_RETRIES` | `3` | 0 to 3 | Retries for transient failures. A refusal (401, 403, 451, a challenge) is never retried. The page takes no more than today's default. |
| `HTTP_RETRY_BASE_DELAY` | `2` | 2 to 60 s | Exponential backoff: its base. The page takes no shorter pause than today's default. |
| `SYNC_MIN_REQUEST_INTERVAL` | `5` | 5 to 600 s | Fallback spacing between requests to a supplier host when the supplier row sets none (FNC is seeded with 10 s). The row's value always wins, and robots.txt's Crawl-delay where it is longer. |
| `ROBOTS_CACHE_TTL_SECONDS` | `86400` | 300 to 86400 s | How long a fetched robots.txt is reused. The page takes no more than a day. |
| `HTTP_MAX_BACKOFF` | `60` | 10 to 600 s | Exponential backoff: its cap. Not below the base. |
| `HTTP_MAX_RETRY_AFTER` | `120` | 0 to 3600 s | Longest `Retry-After` the app waits for; longer ones end the run. |
| `HTTP_OPEN_TIMEOUT` | `10` | 1 to 60 s | Connection timeout. |
| `HTTP_READ_TIMEOUT` | `30` | 5 to 120 s | Read timeout. |
| `HTTP_MAX_RESPONSE_BYTES` | `5000000` | 100000 to 20000000 bytes | Responses larger than this are aborted. |
| `HTTP_MAX_REDIRECTS` | `3` | 0 to 5 | Redirect hops followed (each re-validated). |

### Synchronisation

| Setting | Default | Accepted | What it does |
| --- | --- | --- | --- |
| `SYNC_INITIAL_PAGES` | `1` | 1 to 5 | Catalog pages scanned by the very first sync of a supplier. Older pages are read only through `suppliers:initial_sync` with `PAGES` or `UNTIL` (rule 8). |
| `SYNC_MAX_PAGES` | `10` | 1 to 30 | Upper bound of catalog pages per incremental scan. |
| `SYNC_EXTRA_PAGES` | `1` | 0 to 5 | Pages scanned behind the boundary. |
| `SYNC_BOUNDARY_RUN_LENGTH` | `3` | 1 to 20 | Consecutive known products that make a boundary. |
| `SYNC_DETAIL_LIMIT` | `60` | 1 to 200 | Product pages fetched per run. |
| `SYNC_MAX_RUNTIME_SECONDS` | `2400` | 60 to 3300 s | Time budget per run. Keep it below the scheduler interval. |
| `REFRESH_BATCH_SIZE` | `15` | 1 to 100 | Products re-checked per `suppliers:refresh_existing` run, and per supplier and day by the daily run's job `listings`. |
| `RETRY_BATCH_SIZE` | `20` | 1 to 100 | Products retried per `suppliers:retry_failed` run. |
| `PRODUCT_MAX_FAILURES` | `5` | 1 to 50 | Consecutive failures after which a product is no longer retried automatically. |
| `NOT_FOUND_THRESHOLD` | `3` | 2 to 20 | Consecutive "not found" answers before a product is flagged as delisted; the page takes no fewer than two (rule 9: nothing is deleted after one failure). |
| `SNAPSHOT_RETENTION_DAYS` | `180` | 30 to 3650 days | Raw page snapshots older than this are pruned. |

### Scheduled run, preparation, stock

| Setting | Default | Accepted | What it does |
| --- | --- | --- | --- |
| `IMPORT_AUTOMATION_LIMIT` | `10` | 1 to 100 | Products one scheduled run prepares, dry runs it makes, and supplier listings its dry runs read again for a starting stock, at most. The rest waits for the next run. |
| `IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS` | `2400` | 60 to 3300 s | Time box of a scheduled run. Keep it below the scheduler's interval. |
| `IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS` | `24` | 1 to 336 h | A ready product's dry run is made again when it is older than this, or older than the product's last preparation or decision. |
| `IMPORT_STEP_MAX_ATTEMPTS` | `3` | 1 to 10 | How often a failed step is tried for the same input. After that it waits for a person or for changed data. |
| `EXCHANGE_RATE_MAX_AGE_DAYS` | `7` | 1 to 31 days | How old the stored ECB reference rate may be for a price calculation. Without a rate that recent, prices wait. |
| `STOCK_REFILL_READING_MINUTES` | `30` | 5 to 1440 min | A refill rests on a reading of the supplier's listing at most this old; a maintenance run reads an older one again first, through the synchronisation. |
| `STOCK_SUPPLIER_MAX_AGE_HOURS` | `72` | 1 to 336 h | A listing not read within this time counts as unknown: no refill and no lowering rests on it, and a new product gets no starting stock from it; a push that would create the product reads an older one again first, through the synchronisation. |
| `STOCK_CHECK_BATCH_SIZE` | `40` | 1 to 500 | How many listings `bin/rails stock:check_suppliers` reads in one run, and the daily run's job `stock_listings` in a day. |
| `STOCK_CHECK_AFTER_HOURS` | `24` | 1 to 336 h | `stock:check_suppliers` reads a listing again once its last reading is older than this. The daily run takes 20 hours where this is more, so that a listing read yesterday morning is read again this morning. |
| `STOREMATE_READING` | `false` | `true` or `false` | Whether `bin/rails storemate:read` and the button "Read StoreMate again" ask StoreMate for its units (#21; `SHOPIFY.md`, "StoreMate over its API"). The last good answer is kept beside the uploaded exports; `STOREMATE_SOURCE` says which of the two is used. Each reading also reads the shop's numbers, by queries, and counts the own units of each variant, which are only shown. Needs `STOREMATE_API_HOST` and `STOREMATE_API_TOKEN`. Only `true` switches it on; off, no request is sent. |
| `STOREMATE_SOURCE` | `upload` | `upload`, `api` | What the proposals at "Take the stock over" and the stock files take StoreMate's units from: `upload`, the export a person uploaded and confirmed, or `api`, the last good reading (`SHOPIFY.md`, "StoreMate over its API"). The page "Purchases" changes it too. It moves no stock. |

### Model work

| Setting | Default | Accepted | What it does |
| --- | --- | --- | --- |
| `AI_VISION_MODEL` | `gpt-6-luna` | a model with a price for today (`config/ai_model_prices.yml`), checked when it is saved | Model for the content review of images, the product analysis and the image framing. |
| `AI_CONTENT_MODEL` | `gpt-6-luna` | a model with a price for today (`config/ai_model_prices.yml`), checked when it is saved | Model for descriptions and translations. A model an administrator chooses on the page of the description prompt takes its place for both, until someone chooses "As configured" or goes back to the built-in text (`AI.md`, "The description prompt"). |
| `AI_CLASSIFICATION_MODEL` | `gpt-6-luna` | a model with a price for today (`config/ai_model_prices.yml`), checked when it is saved | Model for small text decisions (franchise names). |
| `AI_VARIANT_MODEL` | `gpt-6.1-terra` | a model with a price for today (`config/ai_model_prices.yml`), checked when it is saved | Model that reads a listing's option values where code does not (`AI.md`, "The variant options"). The stronger model by default, because a sure answer that passes code's checks holds without a person (owner, 2026-12-14); about 0.3 to 0.6 cent a listing, text only. It also says from the photos what a letter of a new product stands for, where the supplier's words do not ("What the photos say of a letter"). |
| `AI_FALLBACK_MODEL` | `gpt-6.1-terra` | a model with a price for today, checked when it is saved, or `none` | Stronger model, asked only about an image the vision model stayed unsure about. `none` switches it off: such images then go to a person. |
| `AI_REASONING_EFFORT` | `low` | `none`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max` | How much a model reasons. Not every model accepts every value. |
| `AI_REQUEST_TIMEOUT` | `120` | 1 to 600 s | Longest wait for one answer. |
| `AI_MAX_RETRIES` | `2` | 0 to 5 | Retries when the provider delivered nothing. |
| `AI_DAILY_BUDGET_USD` | `3` | 0 to 100 USD | Estimated cost allowed per calendar day. `0` allows no paid call. |
| `AI_MONTHLY_BUDGET_USD` | `30` | 0 to 1000 USD | Estimated cost allowed per calendar month. |
| `AI_MAX_COST_PER_PRODUCT_USD` | `0.5` | 0 to 10 USD | Estimated cost allowed per product within 30 days. |
| `AI_BENCHMARK_MAX_COST_USD` | `5` | 0 to 100 USD | Cost cap of one `ai:benchmark` invocation (`MAX_COST` overrides it per invocation). |

### Daily run and report, images, API, MCP

| Setting | Default | Accepted | What it does |
| --- | --- | --- | --- |
| `BUSINESS_TIME_ZONE` | `Europe/Berlin` | a time zone name Rails knows, e.g. `Europe/Berlin` | Where a day of the business begins: "today" for a purchase's date and the day after a take-over of the stock, the day of the import an assumed release date counts from, the day a model price is valid on, and the budget day and month, and the daily run's day and times (`REPORT_TIME`). Times stay UTC. |
| `REPORT_TIME` | `06:30` | `HH:MM` from `03:00` to `23:30` | The local time (`BUSINESS_TIME_ZONE`) from which the daily run sends the daily report; the listings are due three hours before it and the shop's stock one hour before. Anything else counts as `06:30`, and `ops:check` says so. The report goes at the first tick at or after it: with the entry at :30, a time at another minute is up to 59 minutes late. A later time than `23:30` would have no tick left on its day, so it is not accepted. |
| `DAILY_MAX_RUNTIME_SECONDS` | `1500` | 60 to 3000 s | How long the supplier reads of one tick may take, both jobs together. With less than a minute left no job is begun; what is left is read at the next tick. Keep it below the minutes between the entry and the next hourly sync (:30 to :00). |
| `REPORT_TO` | – | 1 to 10 e-mail addresses, comma separated; an entry that is not one is refused, not dropped | The recipients of the daily report, comma separated. Without a valid address the report is built and stored and not sent. In the environment, entries that are not addresses are dropped, and so are duplicates; there is no fallback to `ADMIN_EMAIL` or any other address. A personal value: `ops:check` says only whether it is set, and how many valid addresses it holds. |
| `MAIL_FROM` | `HandsomeCake Supplier Feed <no-reply@localhost>` | an address, or a name and an address in angle brackets; one line | Sender. Use an address the SMTP provider lets you send from. A personal value. |
| `IMAGE_MAX_BYTES` | `25000000` | 1000000 to 50000000 bytes | Largest gallery image that is downloaded for hashing and analysis. Larger files are refused. |
| `API_PAGE_SIZE_MAX` | `100` | 1 to 100 | The largest page of the REST API and the MCP tools (`openapi.yaml` names 100). |
| `API_PAGE_SIZE_DEFAULT` | `25` | 1 to 100 | The page size of the REST API and the MCP tools when a request names none. Not above the largest page. |
| `MCP_CHANGE_SETTLE_SECONDS` | `5` | 0 to 300 s | Age a change must have before the MCP tool `list_product_changes` delivers it (protects the delta cursor against writes that commit late). `0` switches the delay off. |

### Processes

| Setting | Default | Accepted | What it does |
| --- | --- | --- | --- |
| `WEB_CONCURRENCY`<br>(read at the start) | `0` | 0 to 4 | Puma workers. `1` to `2` on Basic/Standard-1X dynos. Leave unset on macOS (forked workers crash in the PostgreSQL driver there; Linux is unaffected). |
| `RAILS_MAX_THREADS`<br>(read at the start) | `3` | 1 to 16 | Puma threads per process. |
| `JOB_THREADS`<br>(read at the start) | `3` | 1 to 10 | Jobs a process works on at the same time. |
| `DB_POOL`<br>(read at the start) | `RAILS_MAX_THREADS + JOB_THREADS + 5` | 5 to 60 | Database connections per process. Set it only to override the calculation; not below the two threads + 2. |
| `SOLID_QUEUE_IN_PUMA`<br>(read at the start) | `true` | `true` or `false` | Run the background jobs inside the web process. `false` when a separate job process runs them (`heroku ps:scale worker=1`). |
| `RAILS_LOG_LEVEL`<br>(read at the start) | `info` | `info`, `warn`, `error` | Log level. `debug` is not offered on the page: at that level Active Record logs what it writes, supplier text included. |

### Stays in Heroku

| Variable | Why it stays | What it does |
| --- | --- | --- |
| `DATABASE_URL` | A secret: "set" or "not set", never its value. | Set automatically by the Heroku Postgres add-on. It carries the database's password, and is needed before the settings can be read. |
| `SECRET_KEY_BASE` | A secret: "set" or "not set", never its value. | Signs the admin session cookie. Set it yourself: `heroku config:set SECRET_KEY_BASE="$(openssl rand -hex 64)"`. Changing it signs every admin out. |
| `API_TOKEN` | A secret: "set" or "not set", never its value. | Bearer token for the REST API and feeds. Generate with `openssl rand -hex 32`. Without it the API answers `503 api_not_configured`. |
| `API_TOKENS` | A secret: "set" or "not set", never its value. | Additional comma-separated tokens, for rotation without downtime. |
| `ADMIN_EMAIL` | A secret: "set" or "not set", never its value. | Used by `db:seed` (run in the release phase) to create the first admin user if it does not exist. A personal value. |
| `ADMIN_PASSWORD` | A secret: "set" or "not set", never its value. | Used by `db:seed` with `ADMIN_EMAIL`. At least 12 characters. Remove it from the config afterwards if you prefer (`heroku config:unset ADMIN_PASSWORD`). |
| `OPENAI_API_KEY` | A secret: "set" or "not set", never its value. | API key for `api.openai.com`. Sent in the `Authorization` header only. Without it no model is called. |
| `SHOPIFY_CLIENT_ID` | A secret: "set" or "not set", never its value. | Client ID of the app from the Dev Dashboard. |
| `SHOPIFY_CLIENT_SECRET` | A secret: "set" or "not set", never its value. | Its client secret. With the two, an access token is requested and renewed (valid 24 hours, kept in memory only). |
| `SHOPIFY_ADMIN_TOKEN` | A secret: "set" or "not set", never its value. | Permanent Admin API token of an older custom app. Used instead of the client credentials when set. Sent in the `X-Shopify-Access-Token` header only. |
| `SHOPIFY_WEBHOOK_SECRET` | A secret: "set" or "not set", never its value. | The secret the shop signs its webhooks with; `SHOPIFY_CLIENT_SECRET` when not set. Needed only when the owner entered the webhook subscription in the shop's admin (Settings, Notifications, Webhooks), which signs with the key shown there; a subscription in the app's configuration is signed with the client secret. Without either, `POST /webhooks/shopify` takes nothing (`SHOPIFY.md`, "What the shop has"). |
| `SEAL_API_TOKEN` | A secret: "set" or "not set", never its value. | Token of Seal Subscriptions' Merchant API, the app that owns the shop's instalment plan. Without it nothing is sent to Seal. Sent in the `X-Seal-Token` header only. |
| `STOREMATE_API_TOKEN` | A secret: "set" or "not set", never its value. | Token of StoreMate's API, the same as the one set on StoreMate's app. Sent in the `Authorization` header to `STOREMATE_API_HOST` only. Without it StoreMate is not asked. |
| `SMTP_USERNAME` | A secret: "set" or "not set", never its value. | The SMTP login; at some providers an API token. |
| `SMTP_PASSWORD` | A secret: "set" or "not set", never its value. | The SMTP password. Used only together with a user name. |
| `RAILS_ENV` | Set by the platform, needed before the database can be read. | `production`. Set explicitly in the deployment guide so the deployment does not rely on buildpack defaults. |
| `RACK_ENV` | Set by the platform, needed before the database can be read. | `production`, like `RAILS_ENV`. |
| `FNC_ROBOTS_POLICY` | Read by db/seeds.rb when the FNC row is first created. The page does not change a supplier's robots policy. | Robots policy written when the FNC supplier row is first created: `permission_granted` or `enforce`. See `FNC_INTEGRATION.md`. The settings page does not change a supplier's robots policy (rule 7). |
| `FNC_ROBOTS_PERMISSION_NOTE` | Read by db/seeds.rb when the FNC row is first created. The page does not change a supplier's robots policy. | Free-text note stored with the supplier describing the permission. |
| `DATABASE_NAME` | Development and test only. | Development database name. |
| `TEST_ENV_NUMBER` | Development and test only. | Suffix for the test database (parallel test runs). |

<!-- settings:end -->

## Notes per area

### Requests to suppliers and synchronisation

Per-invocation overrides for the rake tasks: `PAGES`, `UNTIL`, `MAX_PAGES`,
`DETAIL_LIMIT`, `MAX_RUNTIME`, `FORCE`.

### The daily run

The hourly entry `bin/rails daily:run` (Heroku Scheduler) does each daily
job once a business day, from a time of the shop's day: see
[`HEROKU_DEPLOYMENT.md`](HEROKU_DEPLOYMENT.md), step 5. Neither `REPORT_TIME`
nor `DAILY_MAX_RUNTIME_SECONDS` is a secret; the Scheduler entry is the
switch. A `REPORT_TIME` or `BUSINESS_TIME_ZONE` saved on the settings page
holds from the next tick.

### Mail

Without `SMTP_ADDRESS` no mail is sent. `SMTP_PASSWORD` is a secret.
`bin/rails mail:test TO=<address>` checks the settings.

Links in mails use the first host name in `APP_HOST`; without it they point
to localhost.

Per-invocation options of the daily report's tasks
([`IMPORT.md`](IMPORT.md), "The daily report"): `report:show` takes `DAY`
(`YYYY-MM-DD`, a stored report), `HOURS` (1 to 168, a preview of the last
hours; not with `DAY`) and `FORMAT=html` (the HTML part, not the text part);
`report:send` takes `AGAIN=yes` (sends a report again whose delivery has an
unknown outcome, and nothing else).

### Images

Per-invocation options of `images:check`: `PRODUCT` (a supplier product ID),
`LIMIT` (6, at most 9).

### Model API

Used by the import layer only; see [`AI.md`](AI.md). `OPENAI_API_KEY` is a
secret. Without it no model is called. A model is called when an operator
starts the benchmark (`bin/rails ai:benchmark`, with a confirmation) or the
preparation of products (`bin/rails imports:prepare`, only with
`IMPORT_AI_ENABLED=true`), and by the scheduled run only where the owner set
both a stage (`IMPORT_AUTOMATION=dry_run` or `drafts`) and
`IMPORT_AI_ENABLED=true`, on the settings page or on the app, within the
budgets.

A model can be configured only if `config/ai_model_prices.yml` has a price for
it. Per-invocation options of `ai:benchmark`: `LIMIT`, `PRODUCTS`, `MODELS`,
`MAX_COST`, `CONFIRM`.

### Preparation of products

Used by the import layer only; see [`IMPORT.md`](IMPORT.md). Prices, titles
and SKUs need no setting. An operator runs `bin/rails imports:prepare`; the
scheduled run (`bin/rails imports:automate`, Heroku Scheduler, hourly)
prepares by itself only in the stage the owner set (`IMPORT_AUTOMATION`).
The editions, colours and scales a variant takes are the shop's entries, as
last read (`IMPORT.md`, "Variants"): there is no setting for them.
`IMPORT_EDITIONS` is gone since #73; a value still set on the app is ignored
and can be removed (`heroku config:unset IMPORT_EDITIONS`).

Per-invocation options of `imports:prepare`: `LIMIT`, `PRODUCTS`; of
`imports:fingerprints`: `LIMIT` (100, at most 500), `AFTER` (a prepared
image ID); of `imports:concerns`: `LIST=yes`; of `pricing:quote`: `USD`,
`RATE`. `imports:automate` takes none.

The application requests `www.ecb.europa.eu` for the reference rate. No key is
needed.

### Shopify

Without the shop's domain and credentials nothing is sent to Shopify. Most
of what exists reads only (`bin/rails shopify:inspect`); see
[`SHOPIFY.md`](SHOPIFY.md) for the app, its access scopes and the ways a
write is made.

Per-invocation options of `shopify:inspect`: `PRODUCTS`, `SAMPLE_QUERY`,
`SCAN`, `SELLING_PLAN_GROUP`, `FIND`; of `shopify:plan`: `PRODUCTS`, `LIMIT`,
`CHECK`; of `shopify:link`: `PRODUCT`, `SHOP_PRODUCT`, `CONFIRM`, `UNLINK`,
`BY`; of `shopify:duplicates`: `PRODUCTS`; of `shopify:push`: `PRODUCTS`, `LIMIT`, `BY`, `REPLACE_OWN_SKUS`,
`ACTIVATE`, `MAINTAIN`, and for a write `WRITE=yes` with
`CONFIRM=<the shop's domain>` (see [`SHOPIFY.md`](SHOPIFY.md), "The push"
and "Stock"); of `stock:purchases`: `FILE`, `WRITE`, `BY`. None of these is a
setting: the task writes only for a run whose options say so, whatever the
environment holds. The one setting about writes from the admin interface is
`SHOPIFY_ADMIN_PUSH_ENABLED`, and it releases nothing by itself: it lets a
person confirm a push of one product, the activation of one draft, or a
maintenance run of one product, in the admin interface.

### Stock

The stock of the shop's products (see [`SHOPIFY.md`](SHOPIFY.md), "Stock").
None of the settings below releases a write; the one that does is the
owner switch `IMPORT_AUTOMATION_STOCK` (the scheduled run keeps the stock by
itself, #30; [`IMPORT.md`](IMPORT.md), "The stock, by itself"). They say how
fresh the supplier's word has to be, and how much a check reads at a time.

### MCP endpoint and OAuth

See [`MCP.md`](MCP.md). The defaults suit ChatGPT; none of these has to be set.
There is no secret among them: OAuth client secrets are created under
**Admin → Connected apps** and stored as digests.
