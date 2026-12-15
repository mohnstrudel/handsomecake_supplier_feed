# Environment variables

Every variable has a safe default except the secrets. Set them with
`heroku config:set NAME=value` (production) or in your shell (development).
Secrets must never be committed.

## Required in production

| Variable | Purpose |
| --- | --- |
| `DATABASE_URL` | Set automatically by the Heroku Postgres add-on. |
| `SECRET_KEY_BASE` | Signs the admin session cookie. Set it yourself: `heroku config:set SECRET_KEY_BASE="$(openssl rand -hex 64)"`. Changing it signs every admin out. |
| `RAILS_ENV`, `RACK_ENV` | `production`. Set explicitly in the deployment guide so the deployment does not rely on buildpack defaults. |
| `API_TOKEN` | Bearer token for the REST API and feeds. Generate with `openssl rand -hex 32`. Without it the API answers `503 api_not_configured`. |
| `ADMIN_EMAIL`, `ADMIN_PASSWORD` | Used by `db:seed` (run in the release phase) to create the first admin user if it does not exist. Password: at least 12 characters. Remove `ADMIN_PASSWORD` from the config afterwards if you prefer (`heroku config:unset ADMIN_PASSWORD`). |

## Recommended in production

| Variable | Default | Purpose |
| --- | --- | --- |
| `APP_HOST` | – | Comma-separated host names the app answers to: the exact name `heroku domains` shows (it carries a random suffix, e.g. `your-app-name-1a2b3c4d5e6f.herokuapp.com`) plus any custom domain. Enables Rails host authorization, and thereby fixes the hostnames the OAuth issuer and the MCP resource URL can take. |
| `SCRAPER_CONTACT` | – | Contact URL or address appended to the outbound `User-Agent`, e.g. `https://handsomecake.example/bot`. |
| `WEB_CONCURRENCY` | `0` (single process) | Puma workers. `1`–`2` on Basic/Standard-1X dynos. Leave unset on macOS (forked workers crash in the PostgreSQL driver there; Linux is unaffected). |
| `RAILS_MAX_THREADS` | `3` | Puma threads per process. |
| `API_TOKENS` | – | Additional comma-separated tokens, for rotation without downtime. |

## Optional

### Outbound HTTP

| Variable | Default | Purpose |
| --- | --- | --- |
| `SCRAPER_USER_AGENT` | `HandsomeCakeSupplierFeed/1.0 (supplier catalog synchronisation)` | Outbound `User-Agent`. The text before the first `/` is the robots.txt product token. |
| `HTTP_OPEN_TIMEOUT` / `HTTP_READ_TIMEOUT` | `10` / `30` s | Connection and read timeouts. |
| `HTTP_MAX_RETRIES` | `3` | Retries for transient failures. |
| `HTTP_RETRY_BASE_DELAY` / `HTTP_MAX_BACKOFF` | `2` / `60` s | Exponential backoff: base and cap. |
| `HTTP_MAX_RETRY_AFTER` | `120` s | Longest `Retry-After` the app waits for; longer ones end the run. |
| `HTTP_MAX_RESPONSE_BYTES` | `5000000` | Responses larger than this are aborted. |
| `HTTP_MAX_REDIRECTS` | `3` | Redirect hops followed (each re-validated). |
| `SYNC_MIN_REQUEST_INTERVAL` | `5` s | Fallback spacing between requests to a supplier host when the supplier row sets none (FNC is seeded with 10 s). |
| `ROBOTS_CACHE_TTL_SECONDS` | `86400` | How long a fetched robots.txt is reused. |

### Synchronisation

| Variable | Default | Purpose |
| --- | --- | --- |
| `SYNC_INITIAL_PAGES` | `1` | Catalog pages scanned by the very first sync of a supplier. |
| `SYNC_MAX_PAGES` | `10` | Upper bound of catalog pages per incremental scan. |
| `SYNC_EXTRA_PAGES` | `1` | Pages scanned behind the boundary. |
| `SYNC_BOUNDARY_RUN_LENGTH` | `3` | Consecutive known products that make a boundary. |
| `SYNC_DETAIL_LIMIT` | `60` | Product pages fetched per run. |
| `SYNC_MAX_RUNTIME_SECONDS` | `2400` | Time budget per run. Keep it below the scheduler interval. |
| `REFRESH_BATCH_SIZE` | `15` | Products re-checked per `suppliers:refresh_existing` run, and per supplier and day by the daily run's job `listings`. |
| `RETRY_BATCH_SIZE` | `20` | Products retried per `suppliers:retry_failed` run. |
| `PRODUCT_MAX_FAILURES` | `5` | Consecutive failures after which a product is no longer retried automatically. |
| `NOT_FOUND_THRESHOLD` | `3` | Consecutive "not found" answers before a product is flagged as delisted. |
| `SNAPSHOT_RETENTION_DAYS` | `180` | Raw page snapshots older than this are pruned. |

Per-invocation overrides for the rake tasks: `PAGES`, `UNTIL`, `MAX_PAGES`,
`DETAIL_LIMIT`, `MAX_RUNTIME`, `FORCE`.

### Background jobs

| Variable | Default | Purpose |
| --- | --- | --- |
| `SOLID_QUEUE_IN_PUMA` | `true` | Run the background jobs inside the web process. Set `false` when a separate job process runs them (`heroku ps:scale worker=1`). |
| `JOB_THREADS` | `3` | Jobs a process works on at the same time. |
| `DB_POOL` | `RAILS_MAX_THREADS` + `JOB_THREADS` + 5 | Database connections per process. Set it only to override the calculation. |

### The daily run

The hourly entry `bin/rails daily:run` (Heroku Scheduler) does each daily
job once a business day, from a time of the shop's day: see
[`HEROKU_DEPLOYMENT.md`](HEROKU_DEPLOYMENT.md), step 5. Neither value is a
secret; the Scheduler entry is the switch.

| Variable | Default | Purpose |
| --- | --- | --- |
| `REPORT_TIME` | `06:30` | The local time (`BUSINESS_TIME_ZONE`) from which the daily run sends the daily report; the listings are due three hours before it and the shop's stock one hour before. `HH:MM` from `03:00` to `23:30`; anything else counts as `06:30`, and `ops:check` says so. The report goes at the first tick at or after it: with the entry at :30, a time at another minute is up to 59 minutes late. A later time than `23:30` would have no tick left on its day, so it is not accepted. |
| `DAILY_MAX_RUNTIME_SECONDS` | `1500` | How long the supplier reads of one tick may take, both jobs together (60 to 3000). With less than a minute left no job is begun; what is left is read at the next tick. Keep it below the minutes between the entry and the next hourly sync (:30 to :00). |

### Mail

Without `SMTP_ADDRESS` no mail is sent. `SMTP_PASSWORD` is a secret.
`bin/rails mail:test TO=<address>` checks the settings.

| Variable | Default | Purpose |
| --- | --- | --- |
| `SMTP_ADDRESS` | – | Host name of the SMTP server. |
| `SMTP_PORT` | `587` | Port. |
| `SMTP_USERNAME` / `SMTP_PASSWORD` | – | Credentials. The password is used only together with a user name. |
| `SMTP_AUTHENTICATION` | `plain` | Authentication method (`plain`, `login`, `cram_md5`). |
| `SMTP_ENCRYPTION` | `starttls` (`tls` on port 465) | `starttls`, `tls` (implicit TLS) or `none`. `none` is for a local mail catcher only. |
| `SMTP_DOMAIN` | – | HELO domain, if the provider asks for one. |
| `MAIL_FROM` | `HandsomeCake Supplier Feed <no-reply@localhost>` | Sender. Use an address the SMTP provider lets you send from. |
| `REPORT_TO` | – | The recipients of the daily report, comma separated. Without a valid address the report is built and stored and not sent. Entries that are not addresses are dropped, and so are duplicates; there is no fallback to `ADMIN_EMAIL` or any other address. A personal value: `ops:check` says only whether it is set, and how many valid addresses it holds. |

Links in mails use the first host name in `APP_HOST`; without it they point
to localhost.

Per-invocation options of the daily report's tasks
([`IMPORT.md`](IMPORT.md), "The daily report"): `report:show` takes `DAY`
(`YYYY-MM-DD`, a stored report), `HOURS` (1 to 168, a preview of the last
hours; not with `DAY`) and `FORMAT=html` (the HTML part, not the text part);
`report:send` takes `AGAIN=yes` (sends a report again whose delivery has an
unknown outcome, and nothing else).

### Images

| Variable | Default | Purpose |
| --- | --- | --- |
| `IMAGE_MAX_BYTES` | `25000000` | Largest gallery image that is downloaded for hashing and analysis. Larger files are refused. |

Per-invocation options of `images:check`: `PRODUCT` (a supplier product ID),
`LIMIT` (6, at most 9).

### Model API

Used by the import layer only; see [`AI.md`](AI.md). `OPENAI_API_KEY` is a
secret. Without it no model is called. A model is called when an operator
starts the benchmark (`bin/rails ai:benchmark`, with a confirmation) or the
preparation of products (`bin/rails imports:prepare`, only with
`IMPORT_AI_ENABLED=true`, see below), and by the scheduled run only where the
owner set both a stage (`IMPORT_AUTOMATION=dry_run` or `drafts`) and
`IMPORT_AI_ENABLED=true` on the app, within the budgets below.

| Variable | Default | Purpose |
| --- | --- | --- |
| `OPENAI_API_KEY` | – | API key for `api.openai.com`. Sent in the `Authorization` header only. |
| `AI_VISION_MODEL` | `gpt-6-luna` | Model for the content review of images and the product analysis. |
| `AI_CONTENT_MODEL` | `gpt-6-luna` | Model for descriptions and translations. A model an administrator chooses on the page of the description prompt takes its place for both, until someone chooses "As configured" or goes back to the built-in text (`AI.md`, "The description prompt"). |
| `AI_CLASSIFICATION_MODEL` | `gpt-6-luna` | Model for small text decisions (franchise names). |
| `AI_VARIANT_MODEL` | `gpt-6.1-terra` | Model that reads a listing's option values where code does not (`AI.md`, "The variant options"). The stronger model by default, because a sure answer that passes code's checks holds without a person (owner, 2026-12-14); about 0.3 to 0.5 cent a listing. |
| `AI_FALLBACK_MODEL` | `gpt-6.1-terra` | Stronger model, asked only about an image the vision model stayed unsure about. `none` switches it off: such images then go to a person. |
| `AI_REASONING_EFFORT` | `low` | `none`, `minimal`, `low`, `medium`, `high`, `xhigh` or `max`. Not every model accepts every value. |
| `AI_REQUEST_TIMEOUT` | `120` s | Longest wait for one answer. |
| `AI_MAX_RETRIES` | `2` | Retries when the provider delivered nothing (at most 5). |
| `AI_DAILY_BUDGET_USD` | `3` | Estimated cost allowed per calendar day. `0` allows no paid call. |
| `AI_MONTHLY_BUDGET_USD` | `30` | Estimated cost allowed per calendar month. |
| `AI_MAX_COST_PER_PRODUCT_USD` | `0.50` | Estimated cost allowed per product within 30 days. |
| `AI_BENCHMARK_MAX_COST_USD` | `5` | Cost cap of one `ai:benchmark` invocation (`MAX_COST` overrides it per invocation). |
| `BUSINESS_TIME_ZONE` | `Europe/Berlin` | Where a day of the business begins: "today" for a purchase's date and the day after a take-over of the stock, the day of the import an assumed release date counts from, the day a model price is valid on, and the budget day and month, and the daily run's day and times (`REPORT_TIME`). Times stay UTC. |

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

| Variable | Default | Purpose |
| --- | --- | --- |
| `IMPORT_AI_ENABLED` | `false` | Whether the preparation may ask a model (content review, analysis, description, translation). Needs `OPENAI_API_KEY` as well. While it is off, the model steps wait and everything else is prepared. |
| `IMPORT_STEP_MAX_ATTEMPTS` | `3` | How often a failed step is tried for the same input (1 to 10). After that it waits for a person or for changed data. |
| `EXCHANGE_RATE_MAX_AGE_DAYS` | `7` | How old the stored ECB reference rate may be for a price calculation (1 to 31). Without a rate that recent, prices wait. |
| `IMPORT_AUTOMATION` | `off` | The stage of the scheduled run (`bin/rails imports:automate`): `off` does nothing; `dry_run` prepares what is new or due again and makes dry runs of the push, queries only; `drafts` does the same and then creates the new products nothing stands in the way of as drafts in the shop `IMPORT_AUTOMATION_SHOP` names (`IMPORT.md`, "The drafts"). Only the exact value `drafts` writes. Any other value, the stages of later versions included, counts as `off`. **Set by the owner on the app only**, never in code, a seed, CI or a development environment. |
| `IMPORT_AUTOMATION_SHOP` | – | The shop the stage `drafts` writes to: the `<name>.myshopify.com` domain (a scheme, a slash and capitals are ignored), which must be `SHOPIFY_SHOP_DOMAIN`. Not set, or another shop: no draft is created, and the run says so. The schedule's `CONFIRM`. **Set by the owner on the app only**, with the stage. |
| `IMPORT_AUTOMATION_DRAFTS_PER_RUN` | `3` | Drafts one scheduled run creates at most, counted by attempts, not by successes (1 to 20). The first live run uses 1. There is no value for "no limit". |
| `IMPORT_AUTOMATION_DRAFTS_PER_DAY` | `10` | Drafts a business day (`BUSINESS_TIME_ZONE`), counted by attempts (1 to 100). The first live day uses 1. |
| `IMPORT_AUTOMATION_MODEL_VARIANTS` | `false` | Whether the stage `drafts` creates a product whose edition or colour a model named (`IMPORT.md`, "Variants"). Off: such a product waits for a person's push; a value a person set passes. **Set by the owner on the app only.** |
| `IMPORT_AUTOMATION_SINCE` | – | A day, `YYYY-MM-DD` in `BUSINESS_TIME_ZONE`: a listing the feed first saw on or after it is new to the scheduled run. Without it, or with anything that is not such a day, no new listing is taken in (what is due again still is). It bounds the drafts of the stage `drafts` the same way: only a product whose listing was first seen on or after it is created, and without it none is. |
| `IMPORT_AUTOMATION_LIMIT` | `10` | Products one scheduled run prepares, dry runs it makes, and supplier listings its dry runs read again for a starting stock, at most (1 to 100). The rest waits for the next run. |
| `IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS` | `2400` | Time box of a scheduled run (60 to 3300). Keep it below the scheduler's interval. |
| `IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS` | `24` | A ready product's dry run is made again when it is older than this (1 to 336), or older than the product's last preparation or decision. |
| `IMPORT_JOIN_SUCCESSORS` | `false` | Whether a preparation joins a successor listing (a pre-order that returns in stock under a new URL, or a listing that is gone or shown as discontinued and returns in stock under a new one) into its product of the shop by itself, where the rule, the variants and the title, the photos' evidence or the model's comparison agree (a listing that was no pre-order: the title and an agreeing photo; never where a title leaves a word the other lacks) ([`IMPORT.md`](IMPORT.md), "A successor listing"). Off, every such pair is proposed and a person joins it. Only `true` switches it on. **Set by the owner on the app only**, never in code, a seed, CI or a development environment. No secret. |

Per-invocation options of `imports:prepare`: `LIMIT`, `PRODUCTS`; of
`imports:fingerprints`: `LIMIT` (100, at most 500), `AFTER` (a prepared
image ID); of `pricing:quote`: `USD`, `RATE`. `imports:automate` takes none.

The application requests `www.ecb.europa.eu` for the reference rate. No key is
needed.

### Shopify

Without the shop's domain and credentials nothing is sent to Shopify. Most
of what exists reads only (`bin/rails shopify:inspect`); see
[`SHOPIFY.md`](SHOPIFY.md) for the app, its access scopes and the two ways a
write is made.

| Variable | Default | Purpose |
| --- | --- | --- |
| `SHOPIFY_SHOP_DOMAIN` | – | The shop's `<name>.myshopify.com` domain. Any other host is not accepted. |
| `SHOPIFY_CLIENT_ID` | – | Client ID of the app from the Dev Dashboard. |
| `SHOPIFY_CLIENT_SECRET` | – | Its client secret. With the two, an access token is requested and renewed (valid 24 hours, kept in memory only). |
| `SHOPIFY_ADMIN_TOKEN` | – | Permanent Admin API token of an older custom app. Used instead of the client credentials when set. Sent in the `X-Shopify-Access-Token` header only. |
| `SHOPIFY_API_VERSION` | `2026-10` | Admin API version in the form `YYYY-MM` (a quarterly version). Anything else falls back to the default. |
| `SHOPIFY_WEBHOOK_SECRET` | `SHOPIFY_CLIENT_SECRET` | The secret the shop signs its webhooks with. Needed only when the owner entered the webhook subscription in the shop's admin (Settings → Notifications → Webhooks), which signs with the key shown there; a subscription in the app's configuration is signed with the client secret. Without either, `POST /webhooks/shopify` takes nothing (see [`SHOPIFY.md`](SHOPIFY.md), "What the shop has"). |
| `SHOPIFY_ADMIN_PUSH_ENABLED` | `false` | Whether the admin interface may push a product into the shop, activate a draft the import created, and keep a product's stock (a maintenance run). Set by the owner only. While it is off, the interface reads the shop in a dry run and takes the decisions about what it found, says that pushes are not released, and `ShopPushJob` builds no client that may write. With it on, each push is still one product, resting on a dry run and confirmed on a page of its own that names the product and the shop, and the job checks this setting again when it runs (see [`SHOPIFY.md`](SHOPIFY.md), "Pushing from the admin interface"). |

Per-invocation options of `shopify:inspect`: `PRODUCTS`, `SAMPLE_QUERY`,
`SCAN`, `SELLING_PLAN_GROUP`, `FIND`; of `shopify:plan`: `PRODUCTS`, `LIMIT`,
`CHECK`; of `shopify:link`: `PRODUCT`, `SHOP_PRODUCT`, `CONFIRM`, `UNLINK`,
`BY`; of `shopify:push`: `PRODUCTS`, `LIMIT`, `BY`, `REPLACE_OWN_SKUS`,
`ACTIVATE`, `MAINTAIN`, and for a write `WRITE=yes` with
`CONFIRM=<the shop's domain>` (see [`SHOPIFY.md`](SHOPIFY.md), "The push"
and "Stock"); of `stock:purchases`: `FILE`, `WRITE`, `BY`. None of these is a
setting: the task writes only for a run whose options say so, whatever the
environment holds. The one setting about writes is
`SHOPIFY_ADMIN_PUSH_ENABLED`, and it releases nothing by itself: it lets a
person confirm a push of one product, the activation of one draft, or a
maintenance run of one product, in the admin interface.

| Variable | Default | Purpose |
| --- | --- | --- |
| `SEAL_API_TOKEN` | – | Token of Seal Subscriptions' Merchant API, the app that owns the shop's instalment plan. Without it nothing is sent to Seal. Sent in the `X-Seal-Token` header only. What exists reads only (`bin/rails seal:rules`). |

### Stock

The stock of the shop's products (see [`SHOPIFY.md`](SHOPIFY.md), "Stock").
None of these releases a write: they say how fresh the supplier's word has
to be, and how much a check reads at a time.

| Variable | Default | Purpose |
| --- | --- | --- |
| `STOCK_REFILL_READING_MINUTES` | `30` | A refill rests on a reading of the supplier's listing at most this old; a maintenance run reads an older one again first, through the synchronisation. 5 to 1440. |
| `STOCK_SUPPLIER_MAX_AGE_HOURS` | `72` | A listing not read within this time counts as unknown: no refill and no lowering rests on it, and a new product gets no starting stock from it; a push that would create the product reads an older one again first, through the synchronisation. 1 to 336. |
| `STOCK_CHECK_BATCH_SIZE` | `40` | How many listings `bin/rails stock:check_suppliers` reads in one run, and the daily run's job `stock_listings` in a day. 1 to 500. |
| `STOCK_CHECK_AFTER_HOURS` | `24` | `stock:check_suppliers` reads a listing again once its last reading is older than this. 1 to 336. The daily run takes 20 hours where this is more, so that a listing read yesterday morning is read again this morning. |

### API, feeds, admin

| Variable | Default | Purpose |
| --- | --- | --- |
| `API_PAGE_SIZE_DEFAULT` / `API_PAGE_SIZE_MAX` | `25` / `100` | Page sizes. |
| `FEEDS_PUBLIC` | `false` | `true` serves `/feed.xml` and `/feed.json` without a token. |
| `ADMIN_SESSION_TTL_DAYS` | `14` | Admin session lifetime. |
| `RAILS_LOG_LEVEL` | `info` | Log level. |

### MCP endpoint and OAuth

See [`MCP.md`](MCP.md). The defaults suit ChatGPT; none of these has to be set.
There is no secret among them: OAuth client secrets are created under
**Admin → Connected apps** and stored as digests.

| Variable | Default | Purpose |
| --- | --- | --- |
| `OAUTH_REDIRECT_HOSTS` | `chatgpt.com` | Comma-separated hosts an OAuth redirect URI may point to (https only). Checked when an app is registered and on every authorization request. |
| `MCP_ALLOWED_ORIGINS` | `https://chatgpt.com` | Comma-separated browser origins that may call `/mcp` besides the application's own origin. Requests without an `Origin` header are not affected. |
| `MCP_CHANGE_SETTLE_SECONDS` | `5` | Age a change must have before the MCP tool `list_product_changes` delivers it (protects the delta cursor against writes that commit late). `0` switches the delay off. |

### Seeding

| Variable | Default | Purpose |
| --- | --- | --- |
| `FNC_ROBOTS_POLICY` | `permission_granted` | Robots policy written when the FNC supplier row is first created: `permission_granted` or `enforce`. See `docs/FNC_INTEGRATION.md`. |
| `FNC_ROBOTS_PERMISSION_NOTE` | – | Free-text note stored with the supplier describing the permission. |

### Development only

| Variable | Purpose |
| --- | --- |
| `DATABASE_NAME` | Development database name. |
| `TEST_ENV_NUMBER` | Suffix for the test database (parallel test runs). |
