# Deploying to Heroku

The application is ready for Heroku: `Procfile`, Puma configuration,
release-phase migrations, `DATABASE_URL`, JSON logs on STDOUT, a `/up` health
check, scheduled work through Heroku Scheduler and background jobs stored in
PostgreSQL (no Redis; a worker dyno is optional, see section 14).

> Nothing in this repository deploys by itself. The steps below create **paid
> resources** (a dyno plan and Heroku Postgres). Run them yourself when you are ready.

Facts in this guide were checked against the Heroku Dev Center and the Heroku
CLI reference (v11) on 2026-12-03. The CLI commands were not run against a live
Heroku account when this guide was written.

## What is in the repository

| File | Purpose |
| --- | --- |
| `Procfile` | `web: bundle exec puma -C config/puma.rb`, `release: bundle exec rails db:migrate db:seed` and the optional `worker: bundle exec bin/jobs --mode async` (not started unless you scale it, section 14) |
| `.ruby-version` / `Gemfile.lock` | Ruby 4.0.10 (Heroku installs the version recorded in `Gemfile.lock`) |
| `config/puma.rb` | `PORT`, `WEB_CONCURRENCY`, `RAILS_MAX_THREADS` |
| `config/database.yml` | `DATABASE_URL` in production, pool sized from the thread count |
| `config/environments/production.rb` | SSL enforced, JSON logging to STDOUT, optional host authorization |
| `Gemfile.lock` platforms | includes `x86_64-linux` and `aarch64-linux` |

Assets: the Ruby buildpack runs `rake assets:precompile` during the build, which
also compiles Tailwind CSS (`tailwindcss-rails` ships its own binary; no Node.js
buildpack is needed).

Image processing: the import layer scales gallery images with libvips
(`ruby-vips` gem). The library is part of the Heroku stack image (heroku-24
lists `libvips42t64`, libvips 8.15; the application needs 8.13 or newer), so
no buildpack and no `Aptfile` are needed. This was read from Heroku's package
list for the stack on 2026-12-07; the image code has run on macOS with libvips
8.19 only. `heroku run bin/rails ai:benchmark` (without `CONFIRM`) sends
nothing and says below its plan when images cannot be processed on the dyno.

**Ruby version note.** The application is locked to Ruby 4.0.10, the 4.0 patch
Heroku's supported-runtime table listed on the day this was checked. To move to
a newer patch later: change `.ruby-version`, run `bundle update --ruby`, run the
tests, commit and push.

**Verified locally in production mode** (not on Heroku): with `RAILS_ENV=production`
and an empty PostgreSQL database, `rails assets:precompile`, the release
command (`rails db:migrate db:seed`, twice, to confirm it is repeatable) and the
web command (`puma -C config/puma.rb`, single and clustered) were run, followed
by requests against `/up`, the API, the feeds and the admin login.

## 1. Prerequisites

* A Heroku account with billing enabled and the Heroku CLI (`heroku login`).
* This repository committed to git (`git add -A && git commit -m "Initial import"`).

## 2. Create the app

```bash
heroku create your-app-name --region eu      # or --region us
```

The default stack (heroku-24) is fine.

Heroku gives the app a hostname with a random suffix, for example
`your-app-name-1a2b3c4d5e6f.herokuapp.com`. `heroku domains` prints it. This
guide writes `<app-host>` for that exact name.

## 3. Provision PostgreSQL

```bash
heroku addons:create heroku-postgresql:essential-0
heroku pg:wait
```

`essential-0` (1 GB, 20 connections) is ample: the application stores text and
image URLs, plus one compressed page snapshot per product (roughly 35 KB each).
`DATABASE_URL` is set automatically.

## 4. Configuration

```bash
heroku config:set \
  RAILS_ENV=production \
  RACK_ENV=production \
  SECRET_KEY_BASE="$(openssl rand -hex 64)" \
  API_TOKEN="$(openssl rand -hex 32)" \
  ADMIN_EMAIL="you@example.com" \
  ADMIN_PASSWORD="choose-a-long-passphrase" \
  APP_HOST="<app-host>" \
  SCRAPER_CONTACT="https://your-company.example/contact" \
  WEB_CONCURRENCY=1 \
  RAILS_MAX_THREADS=3
```

`RAILS_ENV`, `RACK_ENV` and `SECRET_KEY_BASE` are set explicitly here so that the
deployment does not depend on what the buildpack may or may not set by default.
`heroku config` lists what is set (it prints the secrets, so mind your screen).

`APP_HOST` must list every host name the app is reached under, exactly as
`heroku domains` prints it (add your custom domain, comma-separated). A name
that does not match, such as `your-app-name.herokuapp.com` without the suffix,
makes the app answer every request with "Blocked hosts". All variables are described in `docs/ENVIRONMENT.md`.

The FNC supplier row is created by the seed with the robots policy
`permission_granted`, because the operator confirmed FNC's permission (see
`docs/FNC_INTEGRATION.md`). To deploy in the strict mode instead, set
`FNC_ROBOTS_POLICY=enforce` **before the first deploy**.

## 5. Deploy

```bash
git push heroku main
```

The **release phase** runs `rails db:migrate db:seed` before the new version
receives traffic. A failing migration fails the release and the previous
version keeps running. The seed is idempotent: it creates the FNC supplier and
the first admin user only if they do not exist, and never overwrites changes.

Check:

```bash
heroku ps
curl -sS https://<app-host>/up            # 200
heroku run bin/rails suppliers:status
```

To run migrations by hand: `heroku run bin/rails db:migrate`.

## 6. First synchronisation

The first sync is deliberately small: one catalog page (the 20 newest products).

```bash
heroku run bin/rails "suppliers:sync[fnc]"
```

To start with more history, say how much:

```bash
heroku run -e PAGES=3 -- bin/rails "suppliers:initial_sync[fnc]"       # the 3 newest catalog pages
heroku run -e UNTIL=21500 -- bin/rails "suppliers:initial_sync[fnc]"   # back to a product ID or URL
```

`-e` (`--env`) sets environment variables for that one-off dyno only.

At 10 seconds between requests a product takes roughly 30–60 seconds, so a run
extracts at most `SYNC_DETAIL_LIMIT` (60) products within its time budget and
defers the rest to the next run. Nothing is lost when a run stops early.

One product by URL:

```bash
heroku run bin/rails "suppliers:import[https://www.fanaticanimestore.com/pre-order-singularity-studio-messmer-with-led/]"
```

## 7. Scheduled synchronisation (Heroku Scheduler)

```bash
heroku addons:create scheduler:standard
heroku addons:open scheduler
```

Jobs are configured in the Scheduler dashboard (there is no CLI for it). Add:

| Job command | Frequency | Purpose |
| --- | --- | --- |
| `bin/rails suppliers:sync` | Every hour | Incremental sync of all active suppliers (the default) |
| `bin/rails suppliers:refresh_existing` | Every day | Re-check 15 existing products for price/availability/gallery changes |
| `bin/rails suppliers:retry_failed` | Every day (optional) | Retry failed extractions (they are also retried automatically with back-off) |

Scheduler runs each job in a one-off dyno, which is billed like any dyno for the
time it runs. The scheduled run of the import (`bin/rails imports:automate`)
has a line of its own, added when its stage is to be switched on (section 17,
"The scheduled run").

### Changing the frequency

Scheduler offers "every 10 minutes", "every hour" and "every day". Edit the job
in the dashboard. Two rules:

* A scheduler dyno is stopped when its interval ends. Keep
  `SYNC_MAX_RUNTIME_SECONDS` below the interval: the default `2400` (40 min)
  suits hourly runs; for 10-minute runs use
  `heroku config:set SYNC_MAX_RUNTIME_SECONDS=420 SYNC_DETAIL_LIMIT=8`.
* Overlapping runs are harmless: a PostgreSQL advisory lock lets only one run
  per supplier proceed; the other is recorded as `skipped`. Scheduler may also
  occasionally skip or repeat a job; the sync is idempotent and catches up.

To check the whole catalog for changes faster, raise `REFRESH_BATCH_SIZE` or run
`suppliers:refresh_existing` hourly. Mind the supplier: every refreshed product
is at least one page request.

Heroku recommends a worker dyno for jobs longer than a few minutes. This
application stays on Scheduler on purpose (no extra dynos): runs are time-boxed
and resumable, so being stopped at the interval boundary is safe.

### Running a sync manually

```bash
heroku run bin/rails suppliers:sync                       # all suppliers
heroku run bin/rails "suppliers:sync[fnc]"                # one supplier
heroku run bin/rails suppliers:refresh_existing
heroku run -e FORCE=1 -- bin/rails suppliers:retry_failed # also products that exceeded the failure limit
heroku run bin/rails suppliers:status
```

Or use **Synchronisation → Sync now** in the admin interface (runs inside the
web dyno; prefer the commands above for long runs).

## 8. API authentication

The token is the `API_TOKEN` config var.

```bash
heroku config:get API_TOKEN
curl -sS -H "Authorization: Bearer <token>" https://<app-host>/api/v1/products/latest?view=compact
```

Rotate without downtime:

```bash
heroku config:set API_TOKENS="<new-token>"      # both tokens are valid now
# update the consumers, then:
heroku config:set API_TOKEN="<new-token>" && heroku config:unset API_TOKENS
```

Never put the token in a URL; the API rejects that.

## 9. Admin interface

`https://<app-host>/admin` – sign in with `ADMIN_EMAIL` /
`ADMIN_PASSWORD`. To add a user or change a password:

```bash
heroku run -e 'EMAIL=you@example.com;PASSWORD=new-long-passphrase' -- bin/rails admin:create
```

Several variables are separated with `;`, so the passphrase itself must not
contain one. This also signs that user out everywhere and revokes the access of
every app that user connected to the MCP endpoint (section 10); reconnect the
app afterwards.

## 10. MCP endpoint for ChatGPT

The MCP endpoint (`https://<app-host>/mcp`) needs no add-on and no new config
var: the release phase creates its three OAuth tables, and the defaults of
`OAUTH_REDIRECT_HOSTS` and `MCP_ALLOWED_ORIGINS` are ChatGPT's. `APP_HOST` must
be set (section 4), because the OAuth issuer and the MCP server URL are derived
from the hostname of the request.

After the deploy:

```bash
curl -sS https://<app-host>/.well-known/oauth-authorization-server     # "issuer": "https://<app-host>"
curl -sS -o /dev/null -w '%{http_code}\n' -X POST https://<app-host>/mcp   # 401: closed without a token
```

Then register ChatGPT under **Admin → Connected apps**, enter the client ID and
secret in ChatGPT and confirm the consent page. [`MCP.md`](MCP.md) has the
steps, the smoke test and the troubleshooting table.

Client secrets are created in the admin interface and stored as digests; do not
put them into config vars. To cut an app off immediately: **Connected apps →
Revoke access**. Changing an administrator's password (section 9) also revokes
everything that administrator authorised.

## 11. Logs and monitoring

```bash
heroku logs --tail                              # everything
heroku logs --tail --process-type scheduler     # scheduled runs
heroku logs --num 500 --process-type release    # release phase
```

Logs are JSON lines. Useful `event` values: `sync.finished` (one summary per
run), `sync.refused` (blocked / rate limited), `catalog.incomplete`,
`product.failed`, `sync.skipped`, `sync.interrupted`. A run that ends `failed`
or `blocked` exits with status 1. The scheduled run of the import logs
`import.automation_started` and `import.automation_finished` (section 17), and
exits with status 1 in the same cases.

Also available: `GET /api/v1/sync_runs/latest` (for external monitoring), the
admin dashboard and `GET /up` for uptime checks. Heroku keeps only recent log
lines; add a logging add-on if you need history.

If a run ends **`blocked`**, the supplier refused automated access (HTTP
401/403/451, a CAPTCHA/bot challenge, or robots.txt without recorded
permission). The application does not try to get around that. Contact the
supplier; the next scheduled run tries again normally.

## 12. Backups

```bash
heroku pg:backups:schedule DATABASE_URL --at '02:00 Europe/Berlin'   # daily automatic backup
heroku pg:backups:capture                                           # manual backup now
heroku pg:backups                                                   # list
heroku pg:backups:download                                          # latest.dump
heroku pg:backups:restore b101 DATABASE_URL                         # restore (overwrites the database!)
```

Capture a manual backup before risky operations. All product data can be
re-fetched from the supplier, but change history and first-seen timestamps
exist only in the database.

## 13. Updating

```bash
git push heroku main        # migrations and seed run in the release phase
```

## 14. Background jobs

Admin actions (re-fetch, manual import, "Sync now") run as background jobs.
The jobs are stored in PostgreSQL; the release phase creates their tables
(`solid_queue_*`). Nothing has to be provisioned.

**Default: inside the web dyno.** Puma runs the jobs as threads of the web
process. This needs no configuration and no further dyno.

**Optional: a worker dyno.** When jobs should not share the web dyno:

```bash
heroku ps:scale worker=1                      # starts a second, paid dyno
heroku config:set SOLID_QUEUE_IN_PUMA=false   # the web dyno stops running jobs
```

To go back: `heroku ps:scale worker=0` and
`heroku config:unset SOLID_QUEUE_IN_PUMA`. Running both for a moment is
harmless.

Each process may open up to `RAILS_MAX_THREADS` + `JOB_THREADS` + 5 database
connections (11 with the defaults), on demand. Essential-0 allows 20 in total
for web, worker and scheduler dynos together; lower `JOB_THREADS` if you run
several processes.

```bash
heroku logs --tail --process-type worker      # when a worker dyno runs
heroku run bin/jobs check                     # validates config/queue.yml
```

## 15. Mail

The application sends mail through an SMTP server of your choice. Without
`SMTP_ADDRESS` it sends nothing.

```bash
heroku config:set \
  SMTP_ADDRESS="smtp.your-provider.example" \
  SMTP_PORT=587 \
  SMTP_USERNAME="<user>" \
  SMTP_PASSWORD="<password>" \
  MAIL_FROM="HandsomeCake Supplier Feed <feed@your-domain.example>"

heroku run -e TO=you@example.com -- bin/rails mail:test
```

The connection is encrypted (STARTTLS, or TLS on port 465). `MAIL_FROM` must be
an address your provider lets you send from, otherwise it rejects the message.
A mail add-on from the Heroku marketplace works as well: copy the SMTP values
it sets into the variables above.

## 16. Model API (optional)

The import layer can ask a model of the OpenAI API to review images and write
texts (`docs/AI.md`). The callers are the benchmark and the preparation of
products (section 17), started by an operator by hand, and the scheduled run
of section 17, which asks a model only where both its stage and
`IMPORT_AI_ENABLED=true` are set on the app. Without `OPENAI_API_KEY` no call
is possible at all. Leave the variable unset until you want that.

```bash
heroku config:set OPENAI_API_KEY="<your-openai-api-key>"
heroku run bin/rails ai:benchmark                 # prints the plan and its cost ceiling; sends nothing
heroku run bin/rails ai:benchmark CONFIRM=yes     # paid: sends the requests
heroku run bin/rails ai:costs                     # spent today and this month, by task and model
```

The budgets (`AI_DAILY_BUDGET_USD`, `AI_MONTHLY_BUDGET_USD`,
`AI_MAX_COST_PER_PRODUCT_USD`) have conservative defaults and are described in
`docs/ENVIRONMENT.md`. They limit what this application sends; set a spending
limit for the key in the provider's console as well.

## 17. Preparing products for the shop (optional)

The import layer can prepare the synchronised listings for the shop: variants,
retail prices from the ECB reference rate, titles, SKUs and what a person has
to decide (`docs/IMPORT.md`). It writes to no shop, and nothing schedules it
until the owner switches the scheduled run on (below). The tables come with
the release-phase migration; no add-on is needed.

```bash
heroku run bin/rails pricing:rates                # read and store today's ECB rate
heroku run bin/rails pricing:quote USD=609        # show a price calculation
heroku run bin/rails imports:prepare LIMIT=20     # prepare the 20 newest listings; asks no model
heroku run bin/rails imports:status               # where the prepared products stand
```

Without further configuration this calculates prices and reads variants; the
steps that need a model wait. To let the preparation ask a model (content
review of the images, analysis, description, translations), set the key of
section 16 and switch it on:

```bash
heroku config:set IMPORT_AI_ENABLED=true
```

Every such call is paid and counts against the budgets of section 16. Run a
small `LIMIT` first and read `heroku run bin/rails ai:costs` afterwards.

The same work is available in the admin interface: every product has a
"Prepared data" tab, and `/admin/imports` shows where the prepared products
stand and what the model work cost (`docs/IMPORT.md`, "The admin interface").
A run started there is a background job (section 14).

### The scheduled run

`bin/rails imports:automate` prepares, every hour, the listings the feed first
saw since a start date and the prepared products whose steps are due again,
and then reads in dry runs what a push would do for the ready products
(`docs/IMPORT.md`, "The scheduled run"). It writes nothing to the shop or to
Seal. What it does is the stage set on the app; the default, `off`, does
nothing. Only the owner sets it.

**The Scheduler entry.** Nothing in the repository creates it. In the
Scheduler dashboard (section 7), add:

| Job command | Frequency |
| --- | --- |
| `bin/rails imports:automate` | Every hour |

**What the one-off dyno needs** is what the app has: its config vars and one
database connection. The run takes a PostgreSQL advisory lock, so two runs
never work side by side (a second one is recorded as `skipped`); it scales the
gallery images for the content review in a temporary directory with libvips,
part of the stack, and keeps nothing of them. It is time-boxed below the hour
(`IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS`, 40 minutes) and safe to stop at any
point: the next run takes up what was left. Its memory on a dyno has not been
measured: watch the first runs for `R14` (memory quota exceeded) and give the
job a larger dyno size in the dashboard if it appears. Where the dashboard
lets you choose the minute, start it some time after `suppliers:sync` (for
example the sync at :00, the import at :30), so that it finds what the sync
has just read. What it uses, by config var:

| Config var | For |
| --- | --- |
| `IMPORT_AUTOMATION`, `IMPORT_AUTOMATION_SINCE` | The stage and the start date (below). |
| `IMPORT_AI_ENABLED`, `OPENAI_API_KEY` | Model work (section 16); without them the steps that need a model wait. |
| `SHOPIFY_SHOP_DOMAIN` and the shop's credentials (section 18) | The dry runs; without them the run makes none and says so. |
| `SEAL_API_TOKEN` | The dry run of a pre-order, whose instalment plan belongs to Seal; without it such a product gets none. |

**Switching it on**, in this order:

1. Add the Scheduler entry. While the stage is off, each run logs
   `import.automation_off` and does nothing else, and
   `heroku run bin/rails imports:automate` prints
   "IMPORT_AUTOMATION is off: nothing was done."
2. Set the start date: a listing the feed first saw on or after this day
   (in `BUSINESS_TIME_ZONE`, Europe/Berlin by default) is new to the run.
   Without it, no new listing is taken in.
   ```bash
   heroku config:set IMPORT_AUTOMATION_SINCE=2026-12-11
   ```
3. Optionally, switch model work on (section 16; every call counts against
   its budgets, the run has none of its own):
   ```bash
   heroku config:set IMPORT_AI_ENABLED=true
   ```
4. Set the stage:
   ```bash
   heroku config:set IMPORT_AUTOMATION=dry_run
   ```
5. Run it once by hand and read what it prints; the Scheduler runs the next:
   ```bash
   heroku run bin/rails imports:automate
   ```

After a `suppliers:initial_sync`, move the start date past it: the older
listings it found count as first seen on the day of that sync.

**Switching it off**: `heroku config:set IMPORT_AUTOMATION=off` (or
`heroku config:unset IMPORT_AUTOMATION`). A run reads the stage once, when it
starts: one under way finishes as it started, or is stopped and records
itself as `interrupted`; the next run does nothing. Removing the Scheduler
entry stops the runs altogether. Any other value, `drafts` and `activate`
included, counts as `off` in this version.

**Watching it**: `heroku logs --tail --process-type scheduler`. Each run logs
`import.automation_started` and `import.automation_finished` (its status,
counts, model calls and cost, and `ai_stop` or `shop_stop` when model work or
the dry runs stopped); also `import.automation_off`, `…_skipped`,
`…_interrupted`, `…_refused` (the supplier refused access),
`…_dry_runs_stopped` (the shop or Seal refused, throttled or answered
something unusable) and `…_failed`. A run that ends `failed` or `blocked`
exits with status 1. In the admin interface, `/admin/imports` shows the stage,
the start date, the last run and what the latest dry runs say, and
`/admin/import_runs` every run with its numbers. `heroku run bin/rails
ai:costs` shows what the model work cost.

## 18. Shop connection (optional)

The application can read how the Shopify shop is set up, and bring prepared
products into it. `docs/SHOPIFY.md` describes the app, its access scopes and
every step. Nothing here writes by itself: a write is a run of the task that
names who, which products and which shop, or a push a person confirmed in
the admin interface once the last variable below is set.

```bash
heroku config:set SHOPIFY_SHOP_DOMAIN=<name>.myshopify.com
heroku config:set SHOPIFY_CLIENT_ID=<client id> SHOPIFY_CLIENT_SECRET=<client secret>
heroku run bin/rails shopify:inspect              # how the shop is set up; queries only
heroku run bin/rails shopify:references           # what a product refers to; a push reads it again when older than a day
heroku run bin/rails shopify:link                 # which products the shop already has; links nothing unasked
heroku run bin/rails shopify:push                 # DRY RUN of the push for every product that is ready
```

The summary of the inspection is printed; the full report is written to the
dyno's temporary file system and is gone when the one-off dyno ends. Run the
inspection locally when the file is needed.

A pre-order joins the shop's instalment plan through Seal Subscriptions
(`docs/SHOPIFY.md`, "The selling plan group"). Without the token a push
leaves that step to a person and the product stays incomplete:

```bash
heroku config:set SEAL_API_TOKEN="<the token of Seal's Merchant API>"
```

The section "Shop" of a prepared product in the admin interface reads the
shop in a dry run with these settings alone. It writes only when the owner
has released that:

```bash
heroku config:set SHOPIFY_ADMIN_PUSH_ENABLED=true   # a person may then confirm a push, the activation of a draft, or keeping the stock, of one product
heroku config:unset SHOPIFY_ADMIN_PUSH_ENABLED      # back to dry runs
```

The dry runs and the writes of that section are background jobs (section
14): they need the jobs to be running.

### The stock

The import keeps the stock of its products by the owner's rule
(`docs/SHOPIFY.md`, "Stock"). What the owner sets up:

* **The webhook subscription**, entered by the owner, never by the app: the
  topic `inventory_levels/update`, the URL `https://<the app's host>/webhooks/shopify`,
  format JSON, API version `2026-10`. In the app's configuration it is signed
  with the client secret and needs nothing more. Entered in the shop's admin
  (Settings → Notifications → Webhooks) it is signed with the key that page
  shows:

  ```bash
  heroku config:set SHOPIFY_WEBHOOK_SECRET="<the key the shop's webhook page shows>"
  ```

  Without a subscription the shop's numbers come in only when they are read
  (`stock:reconcile`, or a dry run of keeping the stock).
* **Optional settings**: `STOCK_REFILL_READING_MINUTES`,
  `STOCK_SUPPLIER_MAX_AGE_HOURS`, `STOCK_CHECK_BATCH_SIZE`,
  `STOCK_CHECK_AFTER_HOURS` (`docs/ENVIRONMENT.md`, "Stock").

A scheduler may call these, once the owner set one up: none of them writes
to the shop.

| Job command | Frequency | Purpose |
| --- | --- | --- |
| `bin/rails stock:check_suppliers` | Every hour or every day | Reads the supplier listings behind the stock again, a batch at a time, through the synchronisation (supplier requests, like `suppliers:refresh_existing`) |
| `bin/rails stock:reconcile` | Every day | Reads the shop's stock of every variant the import knows (queries only) and records it |
| `bin/rails stock:status` | Every day (optional) | Prints, from the database, which variants a maintenance run would write |

**No scheduler runs `shopify:push`**, with `MAINTAIN=yes` or without:
writing the stock is a maintenance run that a person starts with the task,
with the owner's word for that run, or confirms in the admin interface.

```bash
heroku run bin/rails shopify:push MAINTAIN=yes      # DRY RUN of keeping the stock of every product the shop has
heroku run bin/rails stock:purchases FILE=<a file the dyno can read>   # purchases are usually entered in the admin interface
```

## Costs to expect

A web dyno plan, Heroku Postgres Essential-0 and the one-off dyno time of the
scheduled jobs (an hourly run with nothing new takes well under a minute; the
scheduled run of the import, once switched on, is a second hourly job and
runs up to its time box when there is much to prepare). A worker dyno
(section 14), an SMTP provider and the model API (sections 16 and 17, billed
by the provider per request) cost extra if you use them.
Check current prices at heroku.com/pricing before provisioning.
