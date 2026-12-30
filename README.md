# HandsomeCake Supplier Feed

A supplier data aggregation service: it discovers products at external
suppliers, extracts and normalises their data, stores it in PostgreSQL and
exposes it through an authenticated JSON API, RSS/JSON feeds, a read-only MCP
endpoint for AI clients and an admin interface. It is the foundation of a small
PIM whose main consumers are automations (for example a scheduled ChatGPT task).

The feed is **deterministic**. Every value the API, the feeds and the MCP
endpoint deliver comes from parsing code that can be re-run and is covered by
tests. (An AI client may *read* the data through the MCP endpoint; the model
runs at the client, not here.) Data that cannot be read reliably is stored as
`null` together with an extraction warning; nothing is guessed.

The application is being extended, in phases, by an **import engine** that
prepares these products for the HandsomeCake Shopify shop. That engine will use
a model API for visual and linguistic work only, in a layer of its own that
never writes into the supplier data (the rules are in [`AGENTS.md`](AGENTS.md)).
So far these parts exist. The foundation: background jobs stored in PostgreSQL,
outgoing mail, an HTTP client for the APIs the application uses, the supplier's
stock quantity and image hashing. The model work ([`docs/AI.md`](docs/AI.md)):
content review of gallery images, product analysis, descriptions and
translations, each with a cost record, budgets and a result cache. An
operator can run a cost benchmark (`bin/rails ai:benchmark`). The preparation of products
([`docs/IMPORT.md`](docs/IMPORT.md)) and the connection to the shop
([`docs/SHOPIFY.md`](docs/SHOPIFY.md)): a prepared product reaches the shop
through a push a person confirmed, a draft becomes visible through an
activation a person confirmed (or, in the scheduled run's stage `activate`,
the run's own once it has waited), and the stock of the shop's products is kept by
the owner's rule in a maintenance run a person confirmed, with the purchases a
person records, the units StoreMate (its uploaded export, or its API) proposes when a person
takes a product's stock over, and the numbers the shop reports through its
webhooks (once the owner has entered the subscription); the same run writes the discounts a person
enters. A scheduled run (`bin/rails
imports:automate`, hourly) prepares new listings and what is due again, asking
a model only where model work is switched on and within the budgets, and reads
in dry runs what a push would do; it does nothing until the owner sets its
stage (`IMPORT_AUTOMATION`, on the settings page or on the app). In the
stages `drafts` and `activate` it also creates new products as drafts, in
the stage `activate` it activates the drafts it created once they have
waited (#29), and where the owner switched the stock on
(`IMPORT_AUTOMATION_STOCK`, in every stage but `off`) it keeps their stock
by the same rule and, with `IMPORT_AUTOMATION_PRICES`, writes their prices
and the discounts a person entered; it writes nothing else to the shop. A daily
run (`bin/rails daily:run`, hourly) does each daily job once a business day
at a time of the shop's day, summer and winter: it reads the known listings
and the shop's stock again, and at 06:30 it sends the daily report, which
mails what the import did and what waits for a person, built from the
database and sent at most once a day
([`docs/IMPORT.md`](docs/IMPORT.md), "The daily report"). It writes to no
shop either.

First supplier: **Fanatic Anime Store (FNC)**,
`https://www.fanaticanimestore.com/shop-all/?sort=newest`.

## What it does

* **Catalog discovery** by following the supplier's real pagination links, with
  stable supplier product IDs.
* **Incremental synchronisation**: scans newest-first until it reaches products
  it already confirmed, reads one page further, then saves a checkpoint. The
  checkpoint only moves after a complete scan. A full historical import never
  starts by itself.
* **Product extraction**: title, studio, character, franchise, scale,
  dimensions, release estimate, availability, variants, prices and the gallery.
  The stock quantity is stored where the supplier states one (it is not part of
  the API yet).
* **Prices** as exact decimals, with the full purchase price kept apart from
  the deposit, the remaining balance and instalment plans.
* **Images** as URLs of the original resolution, in gallery order, deduplicated,
  each one verified to exist. No binaries are stored and there is no image proxy.
* **Change history**: price, availability, release date, gallery, variant and
  attribute changes are recorded per product.
* **REST API** under `/api/v1` with Bearer-token authentication, filters and
  cursor pagination; `/feed.xml` and `/feed.json`; OpenAPI 3.1 document.
* **MCP endpoint** at `/mcp` for AI clients such as ChatGPT: three read-only
  tools (`list_product_changes`, `get_product`, `get_sync_status`), protected by
  OAuth 2.1 with consent by an administrator. A read never starts a scrape and
  never changes feed data.
* **Admin interface** (Hotwire + Tailwind): dashboard, product list and detail,
  manual import of one product by URL, re-fetch / re-parse / review actions,
  synchronisation overview, connected apps (register, see last use, revoke).
* **Preparation for the shop** (import engine, in progress): per listing a
  prepared product with variants, retail prices calculated from the full price
  and the ECB reference rate, title, SKUs, release date, reviewed images,
  description and translations, and a list of what a person has to decide.
  Corrections by a person are locked against later runs. It writes to no
  shop; it runs when an operator starts it, or every hour once the owner set
  the stage of the scheduled run, which also reads in dry runs what a push
  would do; a model is asked only when that is switched on
  (`docs/IMPORT.md`, "The scheduled run").
* **Working on prepared products** in the admin interface: every product has
  the tabs "Prepared data", "Supplier data" and "History". A person
  corrects fields, sets a price, decides about an image the content review
  left open, finishes a review, pauses or excludes a product, confirms a
  franchise, has the shop read for a product in a dry run (a job) and says
  which product of the shop it is or that one is another statue; every
  decision is logged. An overview shows the states, what the model work
  cost against its budgets, and the scheduled run with what its dry runs
  say. The instructions the model gets for the English
  description, its rules and the model that writes it and its translations
  are chosen by an administrator on a page of their own, with the history of
  every text; saving one asks no model and writes no description again
  (`docs/AI.md`, "The description prompt").
* **Shop connection** (import engine, in progress): a client for Shopify's
  GraphQL Admin API that only reads. `bin/rails shopify:inspect` reports how
  the shop is set up, `bin/rails shopify:references` reads what a product
  refers to (location, sales channels, languages, the entries of the shop's
  metafields) and takes the shop's franchises into the directory, and
  `bin/rails shopify:plan` shows what a prepared product would be in the shop.
  A product the shop already has is linked (`bin/rails shopify:link`) and
  then completed instead of created: the plan lists what it lacks and leaves
  what it has. `bin/rails shopify:push` shows, as a dry run, every request
  that would create the draft or complete the product; it writes only when
  the operator names themselves, the products and the shop. The admin
  interface pushes one product as well, resting on a dry run a person
  confirmed on a page that names the product and the shop, once the owner
  switched that on
  (`SHOPIFY_ADMIN_PUSH_ENABLED`; `docs/SHOPIFY.md`).
* **Operations**: per-supplier PostgreSQL advisory lock, time-boxed resumable
  runs, retries with backoff, `Retry-After`, per-host rate limit, SSRF
  protection, robots.txt policy, JSON logs, background jobs that survive a
  restart.

## Stack

Ruby 4.0.10 · Rails 8.1 · PostgreSQL (development, test, production) · Puma ·
Faraday · Nokogiri · Turbo/Stimulus · Tailwind CSS · Solid Queue · Action Mailer ·
`mcp` (official MCP SDK) · Doorkeeper (OAuth) · libvips (`ruby-vips`) ·
RSpec + WebMock · RuboCop.
One web dyno plus Heroku Scheduler. Background jobs are stored in PostgreSQL
and run inside the web process, or in a worker dyno when one is started: no
Redis, no Node.js.

## Run it locally

Requirements: Ruby 4.0.10, a local PostgreSQL server (14 or newer) and libvips
8.13 or newer (`brew install vips` on macOS, the libvips package of a Linux
distribution). libvips is
needed only where images are prepared for a model, and by the tests of that
code; the feed, the API and the admin interface run without it.

```bash
bundle install
bin/rails db:prepare          # creates the databases, loads the schema
bin/rails db:seed             # creates the FNC supplier row (safe to repeat)
bin/rails tailwindcss:build   # admin stylesheet (bin/dev keeps it up to date afterwards)
bin/rails admin:create EMAIL=you@example.com PASSWORD='a-long-passphrase'   # 12+ characters

export API_TOKEN="$(openssl rand -hex 32)"
bin/dev                       # web server (runs background jobs too) and Tailwind watcher on http://localhost:3000
```

* Admin interface: <http://localhost:3000/admin>
* API: `curl -H "Authorization: Bearer $API_TOKEN" http://localhost:3000/api/v1/products/latest`

All settings are environment variables with safe defaults: see
[`docs/ENVIRONMENT.md`](docs/ENVIRONMENT.md).

## Synchronise

```bash
bin/rails "suppliers:sync[fnc]"                    # incremental sync of one supplier
bin/rails suppliers:sync                           # all active suppliers
bin/rails "suppliers:initial_sync[fnc]" PAGES=3    # explicit initial import: 3 newest catalog pages
bin/rails "suppliers:initial_sync[fnc]" UNTIL=21500  # ... or back to a product ID / URL
bin/rails suppliers:refresh_existing               # re-check a batch of known products
bin/rails suppliers:retry_failed                   # retry failed extractions
bin/rails daily:run                                # the daily jobs that are due: listings, the shop's stock, the daily report
bin/rails "suppliers:import[https://www.fanaticanimestore.com/pre-order-singularity-studio-messmer-with-led/]"
bin/rails suppliers:picture_dates                  # date the stored listings by their first picture, from the stored addresses: no request
bin/rails "suppliers:catalogue[fnc]"               # where the walk of the whole catalogue stands (START=yes, STOP=yes, RESUME=yes with BY=<who>; on Heroku in one -e: 'START=yes;BY=<who>')
bin/rails suppliers:status
```

The first sync of a supplier reads one catalog page (the 20 newest products).
With FNC's 10-second request spacing a product takes 30–60 seconds; a run
extracts up to `SYNC_DETAIL_LIMIT` products and leaves the rest for the next
run. To try it quickly: `DETAIL_LIMIT=3 bin/rails "suppliers:sync[fnc]"`.

**robots.txt.** FNC's robots.txt disallows generic crawlers. The application
enforces robots.txt by default; for FNC the seed records the operator's
confirmation that FNC permits automated catalog access
(`robots_policy: permission_granted`). See
[`docs/FNC_INTEGRATION.md`](docs/FNC_INTEGRATION.md) for what that means and
how to withdraw it. Access refusals (401/403, CAPTCHA, bot challenges) always
stop a run; they are never worked around.

## API

```bash
export FEED_URL=http://localhost:3000

# Newest products, compact form for automations
curl -sS -H "Authorization: Bearer $API_TOKEN" \
  "$FEED_URL/api/v1/products/latest?supplier=fnc&view=compact"

# New since a point in time
curl -sS -H "Authorization: Bearer $API_TOKEN" \
  "$FEED_URL/api/v1/products?supplier=fnc&since=2026-12-01T00:00:00Z&limit=50"

# Changed since, with the changes
curl -sS -H "Authorization: Bearer $API_TOKEN" \
  "$FEED_URL/api/v1/products/updated?updated_since=2026-12-01T00:00:00Z"

# One product (numeric id or supplier:external_id) and its history
curl -sS -H "Authorization: Bearer $API_TOKEN" "$FEED_URL/api/v1/products/fnc:21577?view=full"
curl -sS -H "Authorization: Bearer $API_TOKEN" "$FEED_URL/api/v1/products/fnc:21577/changes"

# Filters
curl -sS -H "Authorization: Bearer $API_TOKEN" \
  "$FEED_URL/api/v1/products?availability=preorder&studio=Singularity%20Studio"

# Next page
curl -sS -H "Authorization: Bearer $API_TOKEN" "$FEED_URL/api/v1/products?cursor=<meta.next_cursor>"

# Synchronisation status, suppliers, feeds
curl -sS -H "Authorization: Bearer $API_TOKEN" "$FEED_URL/api/v1/sync_runs/latest"
curl -sS -H "Authorization: Bearer $API_TOKEN" "$FEED_URL/api/v1/suppliers"
curl -sS -H "Authorization: Bearer $API_TOKEN" "$FEED_URL/feed.json?supplier=fnc"

# Public: health check and the OpenAPI document
curl -sS "$FEED_URL/up"
curl -sS "$FEED_URL/api/v1/openapi.json"
```

The token is accepted only in the `Authorization` header; a token in the URL is
rejected. Full reference: [`docs/API.md`](docs/API.md) and
[`docs/openapi.yaml`](docs/openapi.yaml).

## MCP endpoint (ChatGPT and other AI clients)

`https://<app-host>/mcp` speaks the Model Context Protocol (Streamable HTTP).
It offers three read-only tools and is independent of the REST token: clients
sign in with OAuth 2.1, and an administrator confirms the access once on a
consent page of this application.

| Tool | Purpose |
| --- | --- |
| `list_product_changes` | New and changed products since a cursor, oldest first. Always returns the cursor for the next run. |
| `get_product` | One product in full: attributes, variants with prices, gallery, recent changes. |
| `get_sync_status` | How fresh the feed is, per supplier. |

Setting it up, in short (the full guide with smoke test and troubleshooting is
[`docs/MCP.md`](docs/MCP.md)):

1. **Heroku**: deploy. The release phase creates the OAuth tables; no add-on
   and no new config var is needed (`APP_HOST` should already be set).
2. **Admin → Connected apps → Register an app**: name `ChatGPT`, the callback
   URL ChatGPT shows as redirect URI. The page then shows a client ID and, once,
   a client secret.
3. **ChatGPT**: add a custom MCP server with the URL `https://<app-host>/mcp`,
   authentication OAuth, and the client ID and secret from step 2.
4. **Connect**: ChatGPT opens the consent page; sign in as administrator and
   choose "Allow access".
5. **Check**: ask ChatGPT to call `get_product` with id 3 and compare the
   answer with the product in the admin interface.

Access is ended under **Connected apps → Revoke access**, and automatically
when the administrator who granted it changes their password or is deleted.

### Working rules for ChatGPT and other AI clients

This part is addressed to the AI client itself. If you are an assistant that
reads this feed through the connector "HandsomeCake Supplier Feed", work as
follows.

**One run**

1. Call `get_sync_status`. If `last_successful_sync_at` of a supplier is older
   than 24 hours, or `latest_run.status` is `failed` or `blocked`, say so in
   your report and continue: what you receive is still correct, it may only be
   out of date. `products.pending` counts products that were discovered but
   are not extracted yet; they appear in a later run.
2. Call `list_product_changes`.
   * Very first run: pass `since` (an ISO 8601 timestamp such as
     `2026-12-01T00:00:00Z`), or nothing to start with the oldest product.
   * Every later run: pass `cursor` with the `next_cursor` you stored last
     time, unchanged. Never pass `cursor` and `since` together.
   * While `has_more` is `true`, call again at once with the new `next_cursor`.
3. For each listed product call `get_product` with its `id`, and work only with
   what it returns. The listing is a compact overview; description, variants
   and gallery come from `get_product`.
4. Keep the last `next_cursor` for the next run and state it in your report. It
   is returned on every call, also when `products` is empty. An empty answer
   means "nothing new", not an error.

**The cursor**

* It is an opaque bookmark. Do not shorten, decode, edit or build one.
* If it is lost or refused as invalid, start again with `since`. Products are
  then delivered a second time: recognise the ones you already handled by `id`
  (or `supplier` + `external_id`) instead of processing them twice.

**New or changed?**

* `id` is the feed's permanent number of a product; `supplier` + `external_id`
  is the supplier's own identity. Both stay the same when a product changes.
* A product is listed again whenever it changes. `change_types` says what
  happened since your cursor. `created` is a product you have not seen before.
  Everything else (`price_change`, `availability_change`,
  `release_date_change`, `variant_added`, `variant_removed`, `gallery_change`,
  `attribute_change`, `source_url_change`, `delisted`, `relisted`) concerns a
  product you already know: update what you made for it earlier, do not create
  a second copy.
* `delisted_at` set (change type `delisted`) means the supplier no longer lists
  the product. The feed keeps it; `relisted` means it is back.
* `recent_changes` of `get_product` shows the previous and the new value of
  each change, newest first.

**Reading the data**

* **`null` means the supplier did not state it.** Never guess or estimate a
  value, never derive it from another field or from general knowledge, and do
  not look it up on the supplier's website. Leave it empty and report the gap.
* **Prices** are decimal strings such as `"609.00"`, in the `currency` of the
  same variant. Use them as they are: no rounding, and no currency conversion
  unless your task asks for one. `full_price` is the complete purchase price.
  `deposit_price` is only the down payment of a pre-order, `remaining_balance`
  is what is due later, `installment_plan` is the supplier's payment schedule.
  If `full_price` is `null`, the full price is unknown: never put the deposit
  in its place. `min_full_price` and `max_full_price` in the listing span the
  variants of a product.
* **Variants**: each entry of `variants` is a version that can be bought, with
  its own prices. A single variant with `key: "default"` means the product has
  no options. Deposits and instalments are payment options, not variants.
* **Images**: use the `url` values of `images` in the order of `position`;
  `primary: true` marks the main picture. They are the supplier's original
  files. Do not change the URLs and do not invent further ones. Fetch them
  without any token or credential. `width` and `height` are `null`.
* **Release date**: `release_date_raw` is the supplier's wording, for example
  "Q3 2027". `release_date` is the *last day* of that period, and
  `release_date_precision` says how exact it is (`day`, `month`, `quarter`,
  `half`, `year`, `range`). Do not present a quarter as an exact day.
* **Availability** is one of `preorder`, `in_stock`, `out_of_stock`,
  `discontinued`, `unknown`.
* **Incomplete products**: `extraction_status: "partial"` or
  `needs_review: true` means some values could not be read reliably, and
  `extraction_warnings` names them. Use what is there, leave the rest empty,
  and list these products in your report.
* `title` is the supplier's title, unchanged, including tags such as
  `【PRE-ORDER】`. `source_values` holds the supplier's raw texts for reference;
  prefer the normalised fields.
* `source_url` is the product page at the supplier, for reference and links.

**Limits**

* The three tools only read. Nothing you call can change the feed or start a
  synchronisation, so do not try to trigger one.
* The connector is the only interface for you. Do not call the REST API or the
  RSS/JSON feeds, and do not crawl the supplier's shop yourself: the feed
  already reads it, with the supplier's permission and at the agreed pace.
* A tool error comes with a sentence that says what to do, for example for an
  unknown `id` or an invalid cursor. Follow it; do not repeat the same call
  unchanged.
* If the connector reports that the authorization is missing or has expired,
  stop and tell the user that "HandsomeCake Supplier Feed" has to be
  reconnected. Never ask for, enter or output a token, client secret or
  password.
* On "Too many requests", wait a minute and continue from the same cursor.

**Report at the end of a run**: how many products were new and how many
changed, which ones need review and why, whether the feed was out of date, and
the `next_cursor` for the next run.

The MCP server hands a short form of these rules to the client when it
connects, and every tool and field carries its own description. A task prompt
that should follow the rules above has to contain them or their short form:
[`docs/MCP.md`](docs/MCP.md) has a text block for that.

## Tests

```bash
bundle exec rspec        # the whole suite; needs PostgreSQL, never the network
bin/rubocop
bin/ci                   # setup, RuboCop, bundler-audit, importmap audit, Brakeman, RSpec
```

The suite runs against recorded, sanitised pages of the real supplier
(`spec/fixtures/fnc`). Network access is disabled in tests.

## Deploy

[`docs/HEROKU_DEPLOYMENT.md`](docs/HEROKU_DEPLOYMENT.md) is the complete guide:
create the app, PostgreSQL, config vars, deploy with release-phase migrations,
Heroku Scheduler jobs, logs, backups, and the checklist for switching on stage 1
of the scheduled run (`bin/rails ops:check`, `bin/rails images:check`). The
repository deploys nothing by itself.

## Documentation

| Document | Content |
| --- | --- |
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | Layers, data model, synchronisation algorithm, failure handling, security |
| [`docs/FNC_INTEGRATION.md`](docs/FNC_INTEGRATION.md) | How FNC pages are read, price and image rules, permission, limitations |
| [`docs/API.md`](docs/API.md) | Endpoints, parameters, examples, errors |
| [`docs/openapi.yaml`](docs/openapi.yaml) | OpenAPI 3.1 (also served at `/api/v1/openapi.json`) |
| [`docs/MCP.md`](docs/MCP.md) | MCP endpoint: tools, delta cursor, OAuth, setup for Heroku and ChatGPT, smoke test |
| [`docs/AI.md`](docs/AI.md) | Model work of the import layer: what a model is asked, prompts, cost estimate, budgets, cache, benchmark |
| [`docs/IMPORT.md`](docs/IMPORT.md) | Preparation of products for the shop: data model, steps and states, price calculation, titles, SKUs, franchises, open decisions |
| [`docs/SHOPIFY.md`](docs/SHOPIFY.md) | Shop connection: app and access scopes, the inspection, the plan, the push and the activation of a draft, the stock (the owner's rule, purchases, the maintenance run, webhooks), the client, the selling plan group |
| [`docs/ENVIRONMENT.md`](docs/ENVIRONMENT.md) | Every environment variable |
| [`docs/HEROKU_DEPLOYMENT.md`](docs/HEROKU_DEPLOYMENT.md) | Deployment and operations on Heroku |
| [`docs/design/README.md`](docs/design/README.md) | The look of the admin interface: the preview, the tokens, the grounds, the components, the frame, and how it is looked at |
| [`AGENTS.md`](AGENTS.md) | Rules for people and coding agents changing this code |

## Not built yet

The rest of the import engine: availability beyond the stock, StoreMate's units as what the stock rule counts (#21; purchases are a person's entries until
then; StoreMate's units, uploaded or read over its API, are proposed at a take-over), and every other write to the shop by itself: the completion of a
product. The preparation of products exists with its admin
views (`docs/IMPORT.md`) and uses the model work (`docs/AI.md`); the
scheduled run prepares and makes dry runs once the owner set its stage. In
the stages `drafts` and `activate` it also creates new products as drafts,
in the stage `activate` it activates the drafts it created itself once
they have waited (#29), and where the owner switched the stock on
(`IMPORT_AUTOMATION_STOCK`, in every stage but `off`) it keeps their
stock and sets goods in stock at the supplier from "In Production" to
"Released in China" (#168), and with `IMPORT_AUTOMATION_PRICES` on it writes
their prices and the discounts a person entered (#30); it writes nothing else. A product is completed only through a push
a person confirmed, becomes visible in the shop only through an activation
a person confirmed or the scheduled run's own in the stage `activate`, and its
price, cost, any other warehouse location and discounts change only through a
maintenance run a person confirmed or the scheduled run's own under
`IMPORT_AUTOMATION_PRICES` (`docs/SHOPIFY.md`). Until the engine is
complete, the MCP endpoint lets an AI client read the feed, and what that
client does with the data (drafts in a shop, e-mails) happens outside this
application.

## Out of scope

Payments, customers and orders, write access over MCP, an image proxy, public
or dynamic OAuth client registration, OpenID Connect.

## Known limitations

* Products older than the first synchronised catalog pages are imported only
  when asked for (`suppliers:initial_sync` with `PAGES` or `UNTIL`, or a manual
  import). The catalogue walk (`suppliers:catalogue`) reads the cards of every
  catalogue page and keeps them apart: a card is no product and is in no feed.
* Image width and height are unknown (`null`): the synchronisation verifies
  images with a `HEAD` request and does not download them.
* Admin-triggered work (re-fetch, "Sync now") runs as a background job, by
  default inside the web process. A dyno restart interrupts a job that is
  running; a job still waiting is kept, and an interrupted re-fetch is
  completed by the next scheduled run.
* The request rate limits of the API, the MCP endpoint and the OAuth endpoints
  use an in-process counter, so they apply per web process.
* The MCP endpoint was tested against the protocol with the official SDK, not
  against ChatGPT itself: `docs/MCP.md` lists what only a real connection can
  confirm.
* On macOS, leave `WEB_CONCURRENCY` unset when running the app in production
  mode locally: forked Puma workers crash there in the PostgreSQL driver because
  of a macOS fork-safety restriction. Linux (Heroku) is not affected.
* Supplier-specific limitations are listed in `docs/FNC_INTEGRATION.md`.
