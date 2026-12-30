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

## Switching on stage 1 of the scheduled run

Stage 1 (`IMPORT_AUTOMATION=dry_run`) prepares, every hour, the listings the
feed first saw since a start date and the prepared products whose steps are
due again. Then it reads in dry runs what a push would do. It writes nothing
to Seal, and nothing to the shop unless the owner also switched the stock on
(`IMPORT_AUTOMATION_STOCK`, "Letting the scheduled run keep the stock"):
then it keeps the stock, and with `IMPORT_AUTOMATION_PRICES` the prices, and
nothing else (section 17, "The scheduled run";
`docs/IMPORT.md`, "The scheduled run").

This is the checklist for switching it on, for an app that is deployed and
synchronises (sections 1 to 7; a first deploy starts at section 1). Follow
it in order. Every step is yours: nothing in the repository sets a config
var, adds a Scheduler entry or deploys (`AGENTS.md`, rule 12). The Heroku
facts in this section were read on 2026-12-11 from the Dev Center pages it
links. Neither command below has run on a dyno yet.

Two commands say where the app stands. Neither changes anything:

| Command | What it does |
| --- | --- |
| `heroku run bin/rails ops:check` | Reads the config vars and the database, and sends no request. One line per check, marked `ok` (in place), `!!` (missing, too old or failing) or `--` (not needed for stage 1, or optional). A credential is "set" or "not set", never its value. Ends with a verdict per stage and the open steps of this checklist. Exit status 0, whatever it finds. |
| `heroku run bin/rails images:check PRODUCT=<supplier product ID>` | Does the image work of the content review on the dyno, without a model: fetches up to 6 approved images of one listing from the image host, scales them and builds the contact sheet in a temporary directory. Prints sizes, times, the libvips version and the memory. Keeps no file; in the database it touches only the image host's rate limit (`http_throttles`). Exit status 1 only when libvips failed. |

### Step 1. New credentials

Issue the three credentials new for the app, each where it is issued, and
set them with the shop's domain. A value goes into `heroku config:set` only,
never into the repository, a ticket or a chat (`AGENTS.md`, rule 10).

| Config var | Where it is issued |
| --- | --- |
| `SHOPIFY_CLIENT_ID`, `SHOPIFY_CLIENT_SECRET` | The settings of the shop's app in Shopify's Dev Dashboard, where the client ID and the client secret are shown (`docs/SHOPIFY.md`, "An app from the Dev Dashboard"). This repository does not describe how the Dev Dashboard issues a new secret. |
| `SEAL_API_TOKEN` | The Seal Subscriptions app: Settings, General Settings, API (`docs/SHOPIFY.md`, "The selling plan group"). |
| `OPENAI_API_KEY` | The model provider's console, where the key gets a spending limit as well (section 16). |

```bash
heroku config:set SHOPIFY_SHOP_DOMAIN=<name>.myshopify.com
heroku config:set SHOPIFY_CLIENT_ID=<client id> SHOPIFY_CLIENT_SECRET=<client secret>
heroku config:set SEAL_API_TOKEN=<the token of Seal's Merchant API>
heroku config:set OPENAI_API_KEY=<the model API key>
```

`heroku config` prints the values; `ops:check` says only "set".

### Step 2. Deploy main

```bash
git push heroku main
```

The release phase migrates and runs the seed (section 5). The seed also adds
the model prices of `config/ai_model_prices.yml` to the database: a model
without a price for today is never called.

### Step 3. ops:check

```bash
heroku run bin/rails ops:check
```

It ends with a verdict and the next steps, for example:

```
== Verdict
!!  Stage 1 (dry_run)                       not ready. Missing: SEAL_API_TOKEN, IMPORT_AUTOMATION_SINCE
--  Stage 2 (drafts)                        not ready. Missing: SEAL_API_TOKEN, IMPORT_AUTOMATION_SINCE, IMPORT_AUTOMATION_SHOP
--  Stage 3 (activate)                      not ready. Missing: SEAL_API_TOKEN, IMPORT_AUTOMATION_SINCE, IMPORT_AUTOMATION_SHOP
```

Only what stage 1 needs makes it "not ready": the supplier row, the shop's
domain and the app's credentials, Seal's token, the model key, model work, a
price for each configured model, budgets above zero, libvips, the start
date, the hourly sync and, once the stage is on, the hourly import. Every
other `!!` (an old daily entry, failed jobs, no administrator) is listed
under "Needs a look". The webhook, the jobs and mail are reported but never
hold stage 1 back. Stage 2 needs what stage 1 needs, and `IMPORT_AUTOMATION_SHOP`
naming the configured shop, no administrator's stop in force and no dry run
of the last day that noted a missing scope; its lines are `--` until the
stage is `drafts`, `!!` afterwards. Stage 3 needs what stage 2 needs; its
line is `!!` only where the stage is `activate`. "Next steps" names the open steps of
this checklist in order. Run it again after each step.

**Too old.** A Scheduler entry counts as too old when its last run started
more than twice its interval and a quarter of an hour ago: 2 h 15 min for an
hourly entry. Heroku runs a scheduled job
"expected but not guaranteed" and may skip one on rare occasions
([Scheduler](https://devcenter.heroku.com/articles/scheduler)), so one missed
run is not reported. `ops:check` counts the runs the Scheduler started (its
dynos are named `scheduler.<n>`), not runs by hand. `imports:automate`
records nothing while the stage is off. `daily:run` starts every hour but
begins the day's jobs once a day, so it is seen by the last job it began
and counts as too old after 48 h 15 min; a call by hand begins jobs as
well. Its section "Daily run" shows today's jobs. A refresh or a retry of
listings that the Scheduler started in the last two days is named under
"Old daily entries": an entry the daily run replaced is still there (step 5).

### Step 4. images:check

The image work of the content review has run on macOS only. This runs it on
a dyno, without a model, and measures it:

```bash
heroku run bin/rails images:check PRODUCT=<supplier product ID>
heroku run --size=<size> bin/rails images:check PRODUCT=<supplier product ID>   # Standard or Performance dynos: the size of the imports:automate entry
```

* `PRODUCT` is the supplier product ID: the number in the address of the
  listing's page in the admin interface, `/admin/products/<id>`. `LIMIT`
  (6, at most 9) is how many of its approved images it takes.
* Run it on the size the `imports:automate` entry is to have (step 5). On an
  app with Eco or Basic dynos that is the app's own type, the only one a
  one-off dyno can have
  ([One-off dynos](https://devcenter.heroku.com/articles/one-off-dynos)).
* It needs a listing whose images the content review approved: one whose
  "Prepared data" tab counts approved images under "Images". Otherwise it
  says so and fetches nothing. Where the content review has not run yet, prepare one listing
  with model work first, on that one-off dyno only. This is paid and counts
  against the budgets (section 16):

  ```bash
  heroku run -e IMPORT_AI_ENABLED=true -- bin/rails imports:prepare PRODUCTS=<supplier product ID>
  ```

It prints, per image, the size and the time to fetch it and to read and
scale it. Then come the contact sheet, the total time, the libvips version
and the process's peak memory (`VmHWM`). The app's JSON log lines
(`image.downloaded`) appear between its lines. Exit status 1 means libvips
could not process an image: the content review cannot work on that dyno.

Record the result here:

| Date | Dyno size | libvips | Images | Total | Peak memory |
| --- | --- | --- | --- | --- | --- |
| – | – | – | – | – | not run on a dyno yet |

Eco, Basic and Standard-1X dynos have 512 MB of memory, Standard-2X 1 GB
([Dyno types](https://devcenter.heroku.com/articles/dyno-types)). The
scheduled run does this work and more in one process. If the peak comes near
the dyno's memory, give `imports:automate` a larger size (step 5). A
progressive JPEG, a WebP and above all an AVIF cost the most: they are held
in memory as a whole while they are read, one at a time ([`AI.md`](AI.md), "Image processing").

### Step 5. The Scheduler entries

In the Scheduler dashboard (section 7; there is no CLI for it):

| Job command | Frequency | When | Dyno size | Why |
| --- | --- | --- | --- | --- |
| `bin/rails suppliers:sync` | Every hour | :00 | The smallest | Reads what is new at the supplier; stage 1 takes it in. Needed. |
| `bin/rails imports:automate` | Every hour | :30 | What step 4 showed | Stage 1 itself, and, where the owner released it, keeps the stock. Half an hour after the sync, so that it finds what the sync has just read. It scales images (step 4). Needed. |
| `bin/rails daily:run` | Every hour | :30 | The smallest | The daily jobs, each once a business day from a time of the shop's day, summer and winter: from 03:30 it reads known listings again, those behind the stock first (sections 7 and 18); at 05:30 the shop's stock, by queries; at 06:30 it sends the daily report (section 15). The times follow `REPORT_TIME` in `BUSINESS_TIME_ZONE`. What an hour could not do, the next hour does. Beside these, at any hour: a listing behind the kept stock that answered "not found" is read again four hours later, at most ten such readings a day, so that a listing that is gone counts as gone eight to ten hours after its first answer and not on the third morning (`docs/SHOPIFY.md`, "A listing that was not found"). It writes nothing to the shop. Not needed for stage 1. |
| `bin/rails storemate:read` | Every hour | :20 | The smallest | Reads StoreMate's units and keeps them, for the proposals at a take-over and the stock files once `STOREMATE_SOURCE` is `api`; reads the shop's numbers before, by queries, and counts the own units of each variant, which are only shown; it moves no stock. After StoreMate's own load of the shop's sales and before the entries of :30. Only with the settings of "Reading StoreMate over its API" below. Not needed for stage 1. |

**Moving from the daily entries.** An app set up before the daily run has up
to six daily entries: `suppliers:refresh_existing`, `suppliers:retry_failed`,
`stock:check_suppliers`, `stock:reconcile`, `stock:status` and
`report:send`. Add `daily:run` first, then remove the six. One left in place
breaks nothing: an entry that reads listings reads some a second time,
`stock:reconcile` reads the shop's stock a second time, `stock:status`
prints, and `report:send` finds the report sent ("already sent"), or sends
it first, and then the daily run says "already sent". `ops:check` names the
three that read listings under "Old daily entries"; `stock:reconcile`,
`stock:status` and `report:send` record nothing that tells their entry from
a call by hand, so look for them in the dashboard. The tasks stay for a call
by hand. `suppliers:retry_failed` and `stock:status` have no place in the
daily run: the hourly sync retries a failed listing with back-off, and the
report's section "Stock" says what `stock:status` prints.

* **The minute.** The dashboard's next run time sets the minute of an hourly
  job, in UTC ([Scheduler](https://devcenter.heroku.com/articles/scheduler)).
  `suppliers:sync` and `imports:automate` are time-boxed to 40 minutes
  (`SYNC_MAX_RUNTIME_SECONDS`, `IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS`),
  within the hour after which the Scheduler stops its dyno. `daily:run`
  sends the report at its first tick at or after `REPORT_TIME`, so :30 gives
  06:30 sharp; `ops:check` says when a report began more than five minutes
  after its time. Its reads of the supplier end about 25 minutes after the tick
  began (`DAILY_MAX_RUNTIME_SECONDS`), at :55, before the next sync at :00.
  When runs overlap, nothing breaks: a run that finds the supplier's lock
  taken reads nothing (the sync catches up the next hour, the daily run's
  job goes on at its next tick); the dry runs of `imports:automate` read no
  listing again while the sync or the daily run holds that lock, which the
  daily run does on up to three early hours a day, and at another hour for
  the one request of a listing that was not found; and the requests to the
  supplier keep their spacing across dynos.
* **The catalogue walk** has no entry: while a person's walk of the
  supplier's whole catalogue is open ("After the deploy of #114, part 2"
  below), `suppliers:sync` reads it on after its own run, under the
  supplier's lock, for at most 10 minutes and never past :25, so that the
  entries of :30 find the lock free. A synchronisation a person starts
  while a slice reads ("Sync now") is recorded as `skipped`, "Another
  synchronisation of this supplier is already running.", as during the
  hourly run itself; start it again a few minutes later. `ops:check` shows
  an unfinished walk under the Scheduler's entries: `!!` where it is
  blocked, or open and has not moved for a day.
* **The dyno size.** On an app with Eco or Basic dynos, every one-off dyno,
  the Scheduler's included, is of that type: "Other dyno types are not
  available." On an app with Standard or Performance dynos, a one-off dyno
  is Standard-1X unless the job says otherwise, and the dashboard sets the
  size per job
  ([One-off dynos](https://devcenter.heroku.com/articles/one-off-dynos)).
  Only `imports:automate` works on images; the smallest size is meant for
  the others.

### Step 6. The settings, then the stage

On the settings page (`/admin/settings`; an owner switch on its confirmation
page, with your password, see "Taking the settings over" below), or as
config vars:

```bash
heroku config:set IMPORT_AUTOMATION_SINCE=<YYYY-MM-DD>
heroku config:set IMPORT_AI_ENABLED=true
heroku config:set AI_DAILY_BUDGET_USD=<amount> AI_MONTHLY_BUDGET_USD=<amount>   # only to change the defaults, 3 and 30
```

* **The start date.** A listing the feed first saw on or after this day (in
  `BUSINESS_TIME_ZONE`, Europe/Berlin by default) is new to the run. Without
  it, no new listing is taken in; what is due again still is. After a
  `suppliers:initial_sync`, move it past that sync: the older listings it
  found count as first seen on the day of that sync. Those whose first
  picture is more than 7 days older than that are left to a person anyway
  (`docs/IMPORT.md`, "What a run takes").
* **Model work.** Without it the content review waits, so no product
  becomes ready and the run makes no dry run.
* **The budgets.** 3 USD a day, 30 USD a month and 0.50 USD a product
  within 30 days by default (`docs/ENVIRONMENT.md`, "Model API"). The run
  has no budget of its own: these hold for it too. When one is used up, the
  run goes on with what needs no model and says so (step 8). `0` allows no
  paid call.

Then the stage, last: `IMPORT_AUTOMATION` on the settings page, set to
`dry_run`, or

```bash
heroku config:set IMPORT_AUTOMATION=dry_run
```

Until the Scheduler has started the first run, `ops:check` names the
`imports:automate` entry as never run. To switch it off: section 17,
"Switching it off".

### Step 7. Run it once by hand

```bash
heroku run bin/rails imports:automate
```

It prints what it did, then its notes, one per line:

```
Run <id> (dry_run, cli): done after <seconds> s.
Prepared: new listings <n> (<n> wait), taken up again <n> (<n> wait), left to a person <n>, failed <n>; steps run <n>.
Model: <n> calls, <amount> USD.
Dry runs: would create <n>, would complete <n>, blocked <n>, nothing to send <n>; left to a person <n>, waiting <n>.
```

It ends with status 1 when the run failed or was blocked. While it works, a
scheduled run that starts is recorded as `skipped`. `ops:check` shows it as
the last run, not as a run of the Scheduler entry.

### Step 8. Watching it

```bash
heroku logs --tail --process-type scheduler
```

The log is JSON lines (section 11). What to look for:

| Log event | What it means | Where the admin interface shows it |
| --- | --- | --- |
| `import.automation_finished` | A run ended. `status` is `done`, `time_box` (the time box ended it; the next run goes on) or `blocked` (below), with the counts, the model calls and their cost. `ai_stop` or `shop_stop` says why model work or the dry runs stopped. | `/admin/import_runs`: every run with its numbers and notes. `/admin/imports`: the panel of the scheduled run, with the last run. |
| `import.automation_failed` | An error broke the run off; the line names its class. The run is `failed`, the task exits with status 1, and the next run takes up what was left. | `/admin/import_runs`: `failed`, with the note "The run broke off". |
| `import.automation_refused` | The supplier's host refused access while the run prepared a listing. The run ends there, `blocked`, with exit status 1 (`AGENTS.md`, rule 7); the next run asks again. | `/admin/import_runs`: `blocked`, with the refusal as a note. |
| `import.automation_dry_runs_stopped` | The dry runs stopped. `code` is `shop_not_configured`, `shop_refused`, `shop_throttled`, `shop_unreadable` or `seal_failed`; all but the first make the run `blocked`. | `/admin/import_runs` and the panel on `/admin/imports`: "dry runs stopped: …". |
| `import.automation_reading_stopped` | The dry runs read no further listing for a starting stock in this run: `reading_refused` (the supplier refused) or `reading_busy` (a synchronisation held its lock). | `/admin/import_runs`: the run's notes. The product's section "Shop": its dry run says why it waits. |
| `import.automation_shop_not_read` | A dry run did not read the shop's products completely, so whether the shop has a product already was not known. The run read them no further; the stock was lowered all the same. The next run reads them again: act only if it repeats. | `/admin/import_runs`: the run's note names what was missing. |
| `import.automation_skipped` | Another run was working, one started by hand for example; this one did nothing. | `/admin/import_runs`: `skipped`. |
| `import.automation_interrupted` | A run was stopped by a signal (the Scheduler stops its dyno at the end of the interval; a restart), or its process died and the next run closed it. The next run takes up what was left. | `/admin/import_runs`: `interrupted`. |
| `import.automation_off` | The stage is off, or set to a value that is not a stage (then a warning that names it). Nothing was done or recorded. | `/admin/imports`: the panel says "Off" and names a value that is not a stage. |
| `import.automation_finished` with `"ai_stop":"ai_budget"` | A budget, the day's or the month's, is used up: no model was asked, or model work stopped during the run. The steps that need a model wait; the run goes on with the rest and is not `blocked`. Other codes: `ai_disabled`, `ai_not_configured`, `ai_account` (the provider rejected the key, or no credit), `ai_price_unknown`. | `/admin/imports`: the model cost of today and of this month with what is left, and the tile "Model work" with the reason. `/admin/import_runs`: "model work stopped". |
| `shopify.push` with `"dry_run":true` | One dry run, the scheduled run's or one a person asked for: `status` `planned` (what a push would send) or `blocked` (what stands in its way). | The product's "Prepared data" tab, section "Shop". The panel on `/admin/imports`: what the latest dry runs say. |
| `shopify.push` with `"dry_run":false` | A write: `done`, `incomplete` or `failed`. Stage 1 makes none. A push a person confirmed and the task `shopify:push` write (section 18), and in stage 2 the scheduled run's drafts (`started_by` "scheduled run"). | The product's section "Shop". |
| `import.automation_draft` | Stage 2: the scheduled run set out to create a product as a draft. `status` is the write's (`done`, `incomplete`, `failed`, `blocked`) or `error`, with the steps; nothing of what was sent. | `/admin/import_runs`: the column "Drafts". The product's section "Shop": "Scheduled run set out to create it as a draft". |
| `import.automation_drafts_stopped` | Stage 2: the drafts of this run ended before every product was reached. `code`: `stage_changed`, `shop_not_named`, `stopped_by_person`, `doubt_today`, `shop_stopped`, `supplier_refused` (the run is `blocked`), `write_incomplete`, `write_blocked` or `write_failed` (the run is `blocked`, and no draft is created that business day). | `/admin/import_runs`: the run's badge and notes. |
| `import.automation_draft_unknown` | Stage 2: an attempt that a process left without an outcome (it was stopped during the write) is closed as `unknown`. The run is `blocked`, and no draft is created that business day. Look in the shop for the product before anything is pushed. | The product's section "Shop", the daily report, and `ops:check` ("Drafts not known"). |
| `import.automation_activation` | Stage 3: the scheduled run set out to activate a draft it created itself. `status` is the write's (`done`, `incomplete`, `failed`, `blocked`), with the steps; nothing of what was sent. | `/admin/import_runs`: the column "Activations". The product's section "Shop": "Scheduled run set out to activate it". |
| `import.automation_activations_stopped` | Stage 3: the activations of this run ended before every draft was reached. `code`: `stage_changed`, `shop_not_named`, `stopped_by_person`, `doubt_today`, `shop_stopped`, `supplier_refused`, `write_incomplete`, `write_blocked`, `write_failed` (the run is `blocked`, and no draft is activated that business day) or `activation_error` (the activations as a whole broke off with an error; the rest of the run goes on). | `/admin/import_runs`: the run's column "Activations" and notes. |
| `import.automation_activation_unknown` | Stage 3: an activation a process left without an outcome is closed as `unknown`. The run is `blocked`, and no draft is activated that business day. Look in the shop whether the product is active. | The product's section "Shop", the daily report. |
| `import.automation_activation_error` | Stage 3: the run's work on one draft broke off with an error (its class); that draft waits until the next business day, and the run goes on with the next draft. | `/admin/import_runs`: the run's notes. |
| `import.automation_stop`, `import.automation_stop_released` | An administrator stopped the drafts, or released the stop; the line names the row, not the person. | `/admin/import_runs` and the panel on `/admin/imports`. |
| No event | A dry run or a write the admin interface asked for, refused by its job before it began: a `blocked` push with its reason. A dry run is refused while another run works on the product; a write also when `SHOPIFY_ADMIN_PUSH_ENABLED` is off, the person is no longer an administrator, or the confirmed product or shop is not the one the job finds. | The product's section "Shop": the blocked push and why. |
| `sync.finished` | A synchronisation ended: `status` (`succeeded`, `partial`, `failed`, `blocked`, …) and its counts. `failed` and `blocked` exit with status 1. | `/admin`: the last successful synchronisation and the failures of 7 days. `/admin/sync_runs`. |
| `sync.refused` | The supplier refused access (HTTP 401, 403 or 451, a CAPTCHA or bot challenge, robots.txt): the run is `blocked` (section 11). | `/admin/sync_runs`: `blocked`. `/admin`: the last failure. |
| `sync.skipped` | Another synchronisation of the supplier was running. | `/admin/sync_runs`: `skipped`. |
| `daily.tick` | A tick of the daily run began: the business day, the jobs due and those open. With `"skipped":"locked"` another tick was running, and this one did nothing. | Nowhere. `ops:check`: the section "Daily run". |
| `daily.job` | A job of the daily run ended its part of a tick: `status` `done`, `waiting` (the supplier's lock was taken, or the tick's time ran out: the next tick goes on), `failed` (tried again at the next tick, three attempts a day), `blocked` (the supplier refused: nothing is read from it again that day) or `not_configured` (the shop's settings are missing), with the attempt, the counts and an error's class. The task exits with status 1 when a job ended `failed` or `blocked`. | Nowhere. `ops:check`: the section "Daily run", one line per job. The daily report lists the jobs not finished when it was built. |
| `daily.crashed` | A job of the daily run broke off with an error; the line names its class, and the job is `failed`. With the job `not_found` it was the reading of the listings not found: it has no row, the task prints the line and exits with status 1, and the next tick begins it anew. | As `daily.job`. |
| `daily.not_found` | A tick looked at the listings behind the kept stock that answered "not found" (`docs/SHOPIFY.md`, "A listing that was not found"): how many are open, how many it asked again, how many are back or gone, and why it asked none (`holds`: `many`, `refused`, `scan_failed`, `limit`). Only while one is open. The task exits with status 1 when the supplier refused such a reading, or when it broke off with an error (`daily.crashed` with the job `not_found`). | "Supplier syncs": the runs with the trigger `daily_not_found`. `ops:check`: the line `not_found` under "Daily run", `!!` on a business day on which more than five were open at once; the daily report names that day under "Problems". |
| `report.built` | The daily run, or `report:send` by hand, built and stored the day's report: the day, and how many new products, review cases, waiting products, products lacking metadata and stock writes due it lists. | `bin/rails report:show` prints it (section 15). `ops:check`: the last daily report. |
| `report.sent` | The SMTP server accepted the report: the day, the attempt and the number of recipients. | `ops:check`: the last daily report, "sent". |
| `report.not_sent` | Stored, not sent: `reason` is `no_recipient` (no valid address in `REPORT_TO`) or `mail_not_configured`. | `ops:check`: the last daily report and the line for #23 under "Next steps". |
| `report.failed` | The server refused the report or was not reached; the line names the error's class and the attempt. A later call of the same day tries again, three attempts at most; the task exits with status 1. | `ops:check`: the last daily report, `!!`. |
| `report.unknown` | A delivery broke off after it began (the line names the error's class), or a process died during one (`reason` `left_sending`): the report may have arrived. Nothing sends it again by itself; the task exits with status 1. | `ops:check`: the last daily report, `!!`. `heroku run -e AGAIN=yes -- bin/rails report:send` sends it again. |
| `report.skipped` | Nothing was sent: `reason` is `already_sent`, `unknown` (only `AGAIN=yes` sends it), `gave_up` (refused three times today) or `locked` (another call was sending). | `ops:check`: the last daily report. |
| `stock.webhook_received` | A delivery from the shop was taken (`outcome` `stored`), or one Shopify sent again (`repeated`). | Not shown by itself. `ops:check`: the last delivery and the number in 24 hours. |
| `stock.webhook_applied` | Its job recorded the number (`recorded`), or did not: `older` (a newer one is known), `unknown_item` (a variant the import does not know), `other_location`. | The product's section "Shop": what the shop has, and since when. |
| `stock.webhook_ignored` | A signed delivery that is not taken: another shop, another topic, no webhook ID or no inventory level (`reason`). | Nowhere: nothing of it is kept. |
| The router's line for `path="/webhooks/shopify"` with `status=401` | A delivery whose signature did not verify: the secret does not match the subscription (step 9). | Nowhere. |
| Heroku's `Error R14 (Memory quota exceeded)` | The dyno uses more memory than it has and swaps; `R15` stops it ([Error codes](https://devcenter.heroku.com/articles/error-codes)). | Nowhere. A run that `R15` stopped is closed as `interrupted` by the next run. |

`heroku run bin/rails ai:costs` shows what the model work cost, by task and
model.

### Step 9. The webhook subscription

#30 (keeping the stock and the prices) needs it; stage 1 does not. Enter it
as section 18, "The stock", describes: in the app's configuration, signed
with the client secret and nothing more to set, or in the shop's admin, then
with `SHOPIFY_WEBHOOK_SECRET`. The first delivery shows in the log as
`stock.webhook_received`, and as `stock.webhook_applied` once its job
recorded it; `ops:check` shows the last delivery and the number in the last
24 hours. That job runs with the other jobs (section 14): `ops:check` says
when a delivery waits for it.

### Every variable the import needs

| Config var | Default | Who sets it |
| --- | --- | --- |
| `SHOPIFY_SHOP_DOMAIN` | – | You: `<name>.myshopify.com` (step 1). |
| `SHOPIFY_CLIENT_ID`, `SHOPIFY_CLIENT_SECRET` | – | You: credentials from the Dev Dashboard (step 1). |
| `SEAL_API_TOKEN` | – | You: a credential from Seal (step 1). Without it a pre-order gets no dry run. |
| `OPENAI_API_KEY` | – | You: a credential from the model provider (step 1). |
| `IMPORT_AI_ENABLED` | `false` | You: `true` (step 6). |
| `IMPORT_AUTOMATION_SINCE` | – | You: the start date (step 6). |
| `IMPORT_AUTOMATION` | `off` | You, last: `dry_run` (step 6). |
| `AI_DAILY_BUDGET_USD`, `AI_MONTHLY_BUDGET_USD`, `AI_MAX_COST_PER_PRODUCT_USD` | `3`, `30`, `0.50` | The defaults are fine; set your own numbers where they differ (step 6). |
| `SHOPIFY_WEBHOOK_SECRET` | the client secret | You, only for a subscription entered in the shop's admin (step 9). A credential. |
| `AI_VISION_MODEL`, `AI_CONTENT_MODEL`, `AI_CLASSIFICATION_MODEL`, `AI_VARIANT_MODEL`, `AI_FALLBACK_MODEL`, `AI_REASONING_EFFORT` | `gpt-6-luna` (the first three), `gpt-6.1-terra` (the next two), `low` | The defaults are fine. A model needs a price in `config/ai_model_prices.yml`. |
| `IMPORT_AUTOMATION_LIMIT`, `IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS`, `IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS` | `10`, `2400`, `24` | The defaults are fine. Keep the time box below the hour. |
| `BUSINESS_TIME_ZONE` | `Europe/Berlin` | The default is fine: the start date and the budgets' day and month count there. |
| `STOCK_SUPPLIER_MAX_AGE_HOURS` | `72` | The default is fine: a dry run that would create a product reads an older listing again for the starting stock. |
| `IMPORT_STEP_MAX_ATTEMPTS`, `EXCHANGE_RATE_MAX_AGE_DAYS`, `IMAGE_MAX_BYTES`, `AI_REQUEST_TIMEOUT`, `AI_MAX_RETRIES` | `docs/ENVIRONMENT.md` | The defaults are fine. |
| `SHOPIFY_API_VERSION` | `2026-10` | Nobody: raising it is a change of its own (`docs/SHOPIFY.md`, "API version"). |
| `SHOPIFY_ADMIN_PUSH_ENABLED` | off | Not for stage 1: with it on, a person may confirm a write of one product in the admin interface (section 18). |
| `IMPORT_JOIN_SUCCESSORS` | off | Not for stage 1: with it on, a preparation joins a successor listing into its product of the shop by itself where everything agrees (section 17, "Successor listings"). Switch it on after reading the first proposals. |
| `SHOPIFY_ADMIN_TOKEN` | – | Not needed: only for an older custom app. |

### What it costs in dyno time

Heroku bills a Scheduler job like any one-off dyno: at the dyno's hourly
price, prorated to the second
([Usage and billing](https://devcenter.heroku.com/articles/usage-and-billing),
last updated September 09, 2026;
[Scheduler](https://devcenter.heroku.com/articles/scheduler), July 24, 2026;
both read on 2026-12-11). The prices there: Eco about $0.005 an hour, Basic
about $0.01, Standard-1X about $0.03, Standard-2X about $0.06,
Performance-M about $0.34.

Stage 1 adds one hourly job, `imports:automate`. How long a run takes on a
dyno has not been measured: `/admin/import_runs` shows it once runs are
recorded. The time box, 40 minutes, is the upper bound.

| A run takes, on average | Dyno hours a month (30 days) | Basic | Standard-1X | Standard-2X |
| --- | --- | --- | --- | --- |
| 1 minute | 12 | about $0.12 | about $0.36 | about $0.72 |
| 10 minutes | 120 | about $1.20 | about $3.60 | about $7.20 |
| 40 minutes, the time box | 480 | about $4.80 | about $14.40 | about $28.80 |

The daily run adds a third hourly job, `daily:run`: 24 starts a day, most
of which boot the app, find nothing due and end, and on the early ticks the
reading time. Neither has been measured. If a start that finds nothing due
takes half a minute, the 24 starts make 12 minutes a day, 6 dyno hours a
month: about $0.06 on Basic, $0.18 on Standard-1X. The reading takes what
it takes by hand: the day's 55 listings (`STOCK_CHECK_BATCH_SIZE` 40,
`REFRESH_BATCH_SIZE` 15) at 30 to 60 seconds each, 30 to 55 minutes a day,
15 to 28 dyno hours a month: about $0.15 to $0.28 on Basic, $0.45 to $0.83
on Standard-1X.

On Eco, one-off dynos draw on the shared pool of 1,000 dyno hours a month
($5); when it is used up, the app's Eco dynos sleep
([Eco dyno hours](https://devcenter.heroku.com/articles/eco-dyno-hours)).
The model work is billed by its provider, not by Heroku, and is held within
the budgets (step 6); the provider's invoice is what counts (`docs/AI.md`,
"Cost estimate").

### When a worker dyno is worth it

It stays optional. The scheduled run does not need one: it runs on the
Scheduler's dyno. A worker runs the jobs the admin interface queues: a
preparation, a dry run or a push of the section "Shop", reading the shop's
stock, recording a webhook delivery. By default they run inside the web
dyno's Puma process (section 14) and share its memory and its database
connections with the requests. A worker dyno is worth it when:

* the admin interface answers slowly while jobs run;
* the web dyno logs `R14` while a preparation with images runs in it: libvips
  and the image files then share the web dyno's 512 MB (Eco, Basic and
  Standard-1X);
* `ops:check` reports jobs waiting longer than 15 minutes.

It is a second dyno of the app's type, all month: at most $7 a month on
Basic, $25 on Standard-1X
([Usage and billing](https://devcenter.heroku.com/articles/usage-and-billing)).
It also takes database connections: up to 11 a process with the defaults, of
the 20 that Essential-0 allows (section 14). Basic allows one dyno per
process type, which is one web and one worker dyno
([Dyno tiers](https://devcenter.heroku.com/articles/dyno-tiers)). Section 14
says how to start it and how to go back.

## Switching on stage 2 of the scheduled run

Stage 2 (`IMPORT_AUTOMATION=drafts`, #28) does what stage 1 does and then
creates the new products nothing stands in the way of as drafts, each on a
dry run it made itself minutes before, in the shop `IMPORT_AUTOMATION_SHOP`
names ([`IMPORT.md`](IMPORT.md), "The drafts"). It creates and does nothing
else: no completion, no activation, no stock or price of a product the shop
has. It is the first time the app writes to the live shop by itself: every
step is the owner's.

1. **Deploy**, then `heroku run bin/rails ops:check`. Stage 1 is on and
   ready, and the verdict says "Stage 2 (drafts): not ready. Missing:
   IMPORT_AUTOMATION_SHOP" and nothing else. Anything more in that line
   (a stop in force, a dry run of the last day that noted `scopes_missing`)
   is settled first.
2. **Read `/admin/import_runs`**: "What stage 2 would create now", and what
   waits for which reason, each count a link to the products. One reason
   is the owner's decision of #28: a product whose edition or colour a
   model named waits until `IMPORT_AUTOMATION_MODEL_VARIANTS=true`. A
   studio the shop lacks is created with its product (owner, 2026-12-27,
   #159; it needs the scope `write_metaobjects`), except where the shop has
   one of nearly the same name: that product waits for a person. The switch
   holds back a product whose letters a model explained from the photos too
   (as built, #117). Read the first of them before you switch the setting on.
3. **Both limits at 1, and the shop named**: on the settings page (each an
   owner switch; `IMPORT_AUTOMATION_SHOP` is chosen there, the configured
   domain or nothing), or
   `heroku config:set IMPORT_AUTOMATION_DRAFTS_PER_RUN=1 IMPORT_AUTOMATION_DRAFTS_PER_DAY=1 IMPORT_AUTOMATION_SHOP=<the shop's domain>`.
   `ops:check` now says "Stage 2 (drafts): ready to be switched on".
4. **With the owner's word for that run**: `IMPORT_AUTOMATION` set to
   `drafts` on the settings page, or `heroku config:set
   IMPORT_AUTOMATION=drafts`, then, while no scheduled run is going,
   `heroku run bin/rails imports:automate`. It prints the line
   "Drafts: created 1, …".
5. **Look at the draft in Shopify** against the push's row (the product's
   section "Shop"): status draft, the title with "Resin Statue", the SKU,
   price and cost, a stock of 2, the metafields, every image processed,
   German and French, six channels, and Partial Payments in Seal for a
   pre-order.
6. **Leave it at 1 and 1 for a day** and read the daily report's section
   "Scheduled drafts". Then unset the two limits (3 a run and 10 a day) or
   set the owner's numbers.

**What to watch first**: `import.automation_draft` and
`import.automation_drafts_stopped` in `heroku logs --process-type
scheduler`; `shopify.push` with `"dry_run":false`; `/admin/import_runs`; the
report's section; Seal's rule "Partial Payments". Step 8 of the first
checklist lists the events.

**Switching it off**: `IMPORT_AUTOMATION` set to `dry_run` (or `off`) on
the settings page, or `heroku config:set IMPORT_AUTOMATION=dry_run`: no run
that starts afterwards writes. Saved on the page, it holds from the next
product of a run that is going too (`off` ends the run there). At once, also for a run that
is going: the button "Stop the scheduled run's writes" on `/admin/import_runs` or the
panel on `/admin/imports`, read before every product; a write that has
begun is finished (seconds to about a minute). It stays in force until an
administrator releases it, and releasing it gives back what the stage
allows, never more. `heroku ps:stop` on the Scheduler's dyno stops the
process itself: a run between two products records itself as
`interrupted`; one in a write records the push as `failed`, leaves the
attempt without an outcome, and the next run closes it as `unknown` and
creates no draft that business day. Nothing is created twice.

## Letting the scheduled run keep the stock

Where the owner switches `IMPORT_AUTOMATION_STOCK` on (owner, 2026-12-16,
#30), a scheduled run in every stage but `off` first keeps the
stock of the variants the import keeps, by the stock rule, each product on a
maintenance dry run it made minutes before
([`IMPORT.md`](IMPORT.md), "The stock, by itself"). With it, and after it
where no stock is due, it sets goods that are in stock at the supplier from
"In Production" to "Released in China" (#168; "Released in China, by
itself"). It writes no price, cost or discount and no other warehouse
location (the next section), and sends Seal nothing. The switch is
off after the merge. Every step is the owner's.

1. **Deploy**, then `heroku run bin/rails ops:check`. The verdict says
   "Stock by itself: off; ready to be switched on" once stage 1 is ready and
   `IMPORT_AUTOMATION_SHOP` names the shop, or what is missing.
2. **Enter the purchases** in the admin interface (or `bin/rails
   stock:purchases`), and take over the stock of the products the shop had
   that the import is to keep. Upload StoreMate's export before the
   take-overs (the page "Purchases"; `docs/SHOPIFY.md`, "StoreMate's
   export"): each then proposes the free units. It records no purchase for
   the variants the import keeps already. Own units are what was bought less what was
   sold: with the switch on, a closed or gone listing goes to 0 within the
   hour unless its own units are recorded.
3. **Read "What the scheduled run would write of the stock now"** on
   `/admin/import_runs`, and `heroku run bin/rails stock:status`: every
   line is a number the first runs write.
4. **Both stock limits at 1, and the shop named**: on the settings page, or
   `heroku config:set IMPORT_AUTOMATION_STOCK_PER_RUN=1 IMPORT_AUTOMATION_STOCK_PER_DAY=1 IMPORT_AUTOMATION_SHOP=<the shop's domain>`.
5. **With the owner's word for that run**: `IMPORT_AUTOMATION_STOCK` set to
   `true` on the settings page (with the password), or `heroku config:set
   IMPORT_AUTOMATION_STOCK=true`, then, while no scheduled run is going,
   `heroku run bin/rails imports:automate`. It prints the line "Stock:
   written 1, …".
6. **Compare the product in Shopify** with the push's row (the product's
   section "Shop") and the ledger (`bin/rails stock:status`).
7. **Leave it at 1 and 1 for a day** and read the daily report's section
   "Stock by the scheduled run". Then unset the two limits (10 a run and 40
   a business day) or set the owner's numbers.

The webhook subscription stays optional: without it the run reads the
levels itself at its start, every hour.

**What to watch first**: `import.automation_stock`,
`import.automation_stock_stopped`, `import.automation_stock_unknown` and
`import.automation_place_failed` in
`heroku logs --process-type scheduler`; `shopify.push` with
`"dry_run":false`; `/admin/import_runs`; the report's section.

**Switching it off**: `IMPORT_AUTOMATION_STOCK` off on the settings page
(it holds from the next product of a run that is going), or `heroku
config:set IMPORT_AUTOMATION_STOCK=false`. At once, also for a run that is
going: the button "Stop the scheduled run's writes", which stops the drafts,
the activations, the stock and the prices alike. `heroku ps:stop` on the Scheduler's dyno stops the
process itself: the push records what it sent, and the next run closes the
attempt as `unknown`; the product waits for a person.

## Letting the scheduled run write the prices

Where the owner switches `IMPORT_AUTOMATION_PRICES` on (owner, 2026-12-16,
#30, decisions B and E), a scheduled run that keeps the stock writes after
it the discounts a person entered, which start, change and end by
themselves, and, for the products the import created and whose stock it
keeps, a price that rose, the cost and a warehouse location a person set
([`IMPORT.md`](IMPORT.md), "The prices, by themselves"). The switch is off
after the merge, and nothing about what is sent changes until it is on.
Every step is the owner's.

1. **Deploy.** The release phase runs the migration (new columns on three
   tables, no value of a row changes). `heroku run bin/rails ops:check` says "Prices
   by themselves: off; ready to be switched on" once the stock by itself is
   on and ready, or what is missing.
2. **Read "What the scheduled run would write of the prices now"** on
   `/admin/import_runs`. The discounts named there go live, or end, in the
   first runs. A price a person lowered by hand in Shopify is raised back
   to the plan's: enter a discount instead where the price is to stay low.
3. **Both stock limits at 1**: they hold for the prices too, counted apart.
   On the settings page, or `heroku config:set
   IMPORT_AUTOMATION_STOCK_PER_RUN=1 IMPORT_AUTOMATION_STOCK_PER_DAY=1`.
4. **With the owner's word for that run**: `IMPORT_AUTOMATION_PRICES` set
   to `true` on the settings page (with the password), or `heroku
   config:set IMPORT_AUTOMATION_PRICES=true`, then, while no scheduled run
   is going, `heroku run bin/rails imports:automate`. It prints the line
   "Prices: written …".
5. **Compare the product in Shopify** with the push's row (the product's
   section "Shop").
6. **Leave it at 1 and 1 for a day** and read the daily report's section
   "Prices by the scheduled run". Then unset the two limits.

The first runs look at every created product once, 10 a run, and mostly
find nothing to write: that is no fault.

**What to watch first**: `import.automation_prices`,
`import.automation_prices_stopped`, `import.automation_prices_unknown` and
`import.automation_price_error` in `heroku logs --process-type scheduler`.

**Switching it off**: `IMPORT_AUTOMATION_PRICES` off on the settings page, or
`heroku config:set IMPORT_AUTOMATION_PRICES=false`. It holds from the next
product. A discount that is in the shop then stays there until a person's
maintenance run ends it. At once: the button "Stop the scheduled run's
writes".

## Reading StoreMate over its API

The app reads StoreMate's units every hour and keeps them (#21;
`docs/SHOPIFY.md`, "StoreMate over its API"). Once a person chose them, the
proposals at a take-over and the stock files rest on them instead of the
uploaded export. The app also counts by them how many own units each variant
has, and shows the number beside its own. They move no stock. After the merge the reading is off, no
request is sent, and the export counts as before. Every step is the owner's.

1. **Deploy.** The release phase runs the migration: new columns on
   `storemate_uploads` and `storemate_purchases`; every upload there is gets
   the source "upload", and no other value of a row changes. A second one
   gives `storemate_warehouses` and `inventory_files` new columns; every
   decision about a warehouse stays. A third one makes two new, empty tables,
   `shop_quantities` and `storemate_counts`, and touches no other.
   `heroku run bin/rails ops:check` has the section "StoreMate": "off".
2. **Wait for StoreMate's side.** Its API has to be deployed first. Until
   then there is nothing to switch on.
3. **One token on both apps.** Make it once and set it on each, under the name
   that app knows. A value goes into `heroku config:set` only, never into the
   repository, a ticket or a chat.

   ```bash
   openssl rand -hex 32
   heroku config:set STOREMATE_API_TOKEN=<the token> --app <this app>
   ```

   On StoreMate's app, its own documentation names the config var.
4. **The host**: `STOREMATE_API_HOST` on the settings page (an owner switch,
   with the password), or `heroku config:set STOREMATE_API_HOST=<host name>`.
   The name alone, without `https://`.
5. **Switch it on**: `STOREMATE_READING` on the settings page, or `heroku
   config:set STOREMATE_READING=true`.
6. **Once by hand**: `heroku run bin/rails storemate:read`. It prints how many
   units of how many purchases were read, or why the answer was refused, and
   how many variants were counted. A variant whose number in the shop
   changed within about the last hour is counted by the next one.
   Compare the numbers with StoreMate.
7. **The Scheduler entry**: `bin/rails storemate:read`, every hour at :20, the
   smallest dyno (step 5 above). The next day `ops:check` shows the last
   reading and marks one older than 3 hours.
8. **The warehouses**: on the page "Purchases", "Show the units". Decisions
   made for the uploads are taken over by the exact name; look at them, and
   decide about the others.
9. **Use it**: on the page "Purchases", "Use this" beside "The app reads
   StoreMate itself". Compare the free units with the export's first. The same
   place leads back to the export.
10. **Look at the comparison** for some days: the page "Purchases", "Show the
   comparison". Every variant that differs is either something to correct in
   StoreMate or a purchase nobody recorded in the app. Nothing follows from it.

**What to watch first**: `stock.storemate_reading` in `heroku logs
--process-type scheduler`, and there `R14` (memory quota exceeded) at the
first reading. On a Mac an answer of 20,000 units took the process to about
260 to 320 MB of the 512 MB a small dyno has. The button "Read StoreMate
again" does the same work in the web dyno, where the jobs run: watch for `R14`
there after its first use.

The task now asks the shop too, with the same queries as "Read the shop's
stock", and `stock.storemate_counts` says what was counted. With
`status: "shop_not_read"` the reading is kept and no count changed; the next
hour makes it good. Two hours in a row are a reason to look at the shop's
settings (`ops:check`).

**A reading that waits**: one more than 20 % away from the one before it
changes nothing until a person answers on the page "Purchases"; `ops:check`
names it. Unanswered, the one in force is a day old at some point, and nothing
is proposed any more.

**A new token**: set it on StoreMate's app and on this one within the same
hour. A reading in between is refused with "StoreMate refused the token", and
the next one makes it good.

**Switching it off**: `STOREMATE_READING` off on the settings page, or
`heroku config:set STOREMATE_READING=false`. What was read stays; where it is
in use, it is too old after a day. Choose the export on the page "Purchases"
before. The Scheduler entry may stay: the task then says that it is off.

**The way back to the version before**: that version uses no reading, since
it asks for the states of an upload alone. But it takes the decisions made by
StoreMate's number for decisions by the name, and may then count a warehouse
that was left out. So **before** the code goes back, in this order:

1. Choose the export on the page "Purchases".
2. Switch `STOREMATE_READING` off: a reading would make the decisions again.
3. `heroku run bin/rails runner
   'StoremateWarehouse.where.not(warehouse_id: nil).delete_all'`. The decisions
   by the name stay. The command works in both versions: where the code went
   back first, run it at once.
4. Then `heroku rollback`.

The migrations may stay. The one of the two new tables can be rolled back only
after the code went back, because every number of the shop is written there;
what was counted is gone then and is counted anew. The first cannot be rolled back while there is a row of a
reading; the second while a reading waits, was left alone or was taken by a
person, or while a warehouse has a decision by the name and one by the number.
The database refuses it and changes nothing.

## Switching on stage 3 of the scheduled run

Stage 3 (`IMPORT_AUTOMATION=activate`, owner, 2026-12-17, #29) does what
stage 2 does and, before its preparation, activates the drafts the
scheduled run created itself, once they have waited
`IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS` (48) and are what was planned
([`IMPORT.md`](IMPORT.md), "The activations"). Customers see them. Every
step is the owner's.

1. **Deploy first**, then `heroku run bin/rails ops:check`. It says "Stage 3
   (activate): ready to be switched on" once stage 2 is on and ready, or
   what is missing. The release before reads `activate` as off: never set
   the stage before the release is deployed.
2. **Read "What the scheduled run would activate now"** on
   `/admin/import_runs`: every draft named there goes live in the first
   days, oldest first, the drafts the run created before this release
   included. Pause the product of each draft that is to stay one.
3. **The waiting time, and both limits at 1**: on the settings page, or
   `heroku config:set IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS=48 IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN=1 IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY=1`.
4. **With the owner's word for that run**: `IMPORT_AUTOMATION` set to
   `activate` on the settings page (with the password), or `heroku
   config:set IMPORT_AUTOMATION=activate`; then, while no scheduled run is
   going, `heroku run bin/rails imports:automate`. It prints "Activations:
   done 1, …".
5. **Look at the product in the shop** against the push's row (the
   product's section "Shop"): active, the six channels, price, stock,
   Partial Payments.
6. **Leave it at 1 and 1 for a day** and read the daily report's section
   "Scheduled activations"; then unset the two limits (3 and 10) or set the
   owner's numbers.

A draft waits while the shop has not stated its stock levels (the daily
run reads them) and while the supplier's listing is not known (never read,
older than `STOCK_SUPPLIER_MAX_AGE_HOURS` or its last reading failed: the
synchronisation reads it). Right after its creation the step
`variant_values` is due once; it runs again within an hour or two, long
before the waiting time ends, so in practice it delays nothing.

**What to watch first**: `import.automation_activation`,
`import.automation_activations_stopped`,
`import.automation_activation_unknown` and
`import.automation_activation_error` in `heroku logs --process-type
scheduler`; `shopify.push` with `"dry_run":false` and the action
`activate`; `/admin/import_runs`; the report's section.

**Switching it off**: the stage back to `drafts` (the activations stop,
from the next product of a run that is going; the drafts go on), to
`dry_run` or `off`; at once: the button "Stop the scheduled run's writes".
What was activated stays active. `heroku ps:stop` in a write leaves the
attempt without an outcome; the next run closes it as `unknown` and
activates nothing that business day. **Before a rollback below this
release: the stage to `drafts` first** (section 13).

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
8.19 only. `heroku run bin/rails images:check PRODUCT=<supplier product ID>`
does the content review's image work on the dyno, without a model, and
measures it ("Switching on stage 1 of the scheduled run", step 4).
`heroku run bin/rails ai:benchmark` (without `CONFIRM`) sends nothing and
says below its plan when images cannot be processed on the dyno.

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

**Admin → Settings** lists every setting with its description, the value in
effect and where it comes from: a value saved on the page, else the config
var, else the default (`docs/ENVIRONMENT.md`, "Where a value comes from").
A value saved there wins over the config var; an owner switch is changed only
by an administrator marked as owner, on its confirmation page with the
password (see "Taking the settings over" below). The page marks a config
var it would not accept, and `bin/rails ops:check` names the source of each
value in its section "Settings". The secrets of the command above stay in
Heroku in any case.

### Taking the settings over

The settings page can hold every setting that is not a secret. Moving them
there is done once, by the owner:

1. **Mark the first owner**, on the app, for an administrator that exists:

   ```bash
   heroku run bin/rails admin:owner EMAIL=<address>
   ```

   No page, seed, migration or deploy marks an owner; `REVOKE=yes` takes the
   mark away. Without an owner the owner switches are read-only on the page
   and are changed in Heroku only (`ops:check` says "Owners").
2. **Press "Take over from Heroku"** on `/admin/settings`, signed in as that
   owner. The page lists each config var it would copy and the value it
   would save: the value in effect today, as the page writes it (`" 7 "` as
   `7`, `yes` as `true`, a domain without `https://`). A value the page would
   not accept stays in Heroku, with the reason; save a value for it yourself.
   Owner switches need your password. No value in effect changes, and
   pressing it again copies only what is new.
3. **Remove the config vars a saved value overrides.** The settings page
   lists them as one line to copy:

   ```bash
   heroku config:unset <KEY> <KEY> …
   ```

   The app never runs it. Removing config vars restarts the dynos, which also
   applies the settings read when a process starts. A restored database
   backup brings back the settings of its day.
4. **The way back**, if a saved value locks you out (an `APP_HOST` without
   your domain, say): remove the page's value, so that the config var or the
   default holds again. It only clears, and records who:

   ```bash
   heroku run bin/rails settings:clear KEY=<KEY> BY=<your name>
   ```

   For an owner switch (`APP_HOST` is one) this first prints what would be
   in effect afterwards and where it comes from (the config var or the
   default; a personal value as "set") and changes nothing: Heroku may still
   hold a value the page held back, such as a stage `drafts` behind a saved
   `off`. If that is what you want, run it again with `CONFIRM=yes`:

   ```bash
   heroku run bin/rails settings:clear KEY=<KEY> BY=<your name> CONFIRM=yes
   ```

The process settings (`WEB_CONCURRENCY`, `RAILS_MAX_THREADS`, `JOB_THREADS`,
`DB_POOL`, `SOLID_QUEUE_IN_PUMA`, `RAILS_LOG_LEVEL`) and the SMTP settings are
read when a process starts. In production a process reads the six with one
short query of its own before Rails is loaded (`lib/boot_settings.rb`); when
that fails, as on the very first deploy before the release phase migrated,
it starts with the config vars, else the defaults, and logs
`settings.boot_unreadable`.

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
| `bin/rails daily:run` | Every hour, at :30 | The daily jobs: every morning it re-checks 15 existing products for price/availability/gallery changes and the listings behind the stock, then reads the shop's stock and sends the daily report |

Scheduler runs each job in a one-off dyno, which is billed like any dyno for the
time it runs. The scheduled run of the import (`bin/rails imports:automate`)
has a line of its own, added when its stage is to be switched on. Every
entry, with its minute and its dyno size, is in step 5 of
[Switching on stage 1 of the scheduled run](#switching-on-stage-1-of-the-scheduled-run).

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

To check the whole catalog for changes faster, raise `REFRESH_BATCH_SIZE`: the
daily run reads that many existing products a day, per supplier, over as many
of its ticks as it takes. Mind the supplier: every refreshed product is at least
one page request.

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
heroku run bin/rails suppliers:picture_dates              # the date of the first picture, from the stored addresses: no request
heroku run bin/rails "suppliers:catalogue[fnc]"           # where the walk of the whole catalogue stands: no request
heroku run bin/rails daily:run                            # the daily jobs that are due and open, as the Scheduler's call does
```

Or use **Supplier syncs → Sync now** in the admin interface (runs inside the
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
exits with status 1 in the same cases. The daily run logs `daily.tick`,
`daily.job` and `daily.not_found`, and exits with status 1 when a job failed, the supplier
refused or the reading of the listings not found broke off. The events of the scheduled run, the
dry runs and the webhook, with where the admin interface shows each, are in
step 8 of
[Switching on stage 1 of the scheduled run](#switching-on-stage-1-of-the-scheduled-run).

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

**Rolling back below the release of #29** (the stage `activate`): set the
stage to `drafts` first, on the settings page, or `heroku config:set
IMPORT_AUTOMATION=drafts` where Heroku holds it. A release before #29 knows
three stages: a saved `activate` gives it the default `off`, a config var
`activate` is unknown to it, and either way its scheduled run does nothing,
the stock under `IMPORT_AUTOMATION_STOCK` included. After a rollback that
forgot it: save `drafts` on the older release's settings page; it holds
from the next run. The code rolls back without `db:rollback`; the migration
of `scheduled_activations` refuses to roll back once a run of the stage
`activate` is recorded. The other direction: deploy first, then set the
stage.

**Rolling back below the release of #117** (the step `version_lines`):
delete the step's records first. The code before it does not know the
step, and `Imports::State` counts a record of a step it does not know as a
required one: a record of `version_lines` that waits or failed would keep
its product from `ready`. While the release of #117 still runs, `heroku run
bin/rails db:migrate:down VERSION=20261223170100 -a <app>` deletes every
record of the step (the marker's and a run's), then roll the code back.
After a rollback that forgot it, the same in SQL, through `heroku
pg:psql`: `DELETE FROM import_steps WHERE name = 'version_lines';`. The
table `prepared_version_lines` may stay: the older code does not read it,
and a person's lines in it are kept for the next deploy. A product whose
lines were translated asks for its description's translation once more
under the older code, from the cache where it was asked before. After that
deploy, `bin/rails db:migrate` writes the marker again for the products
without a lettered variant, and the others get their lines on their next
run.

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
heroku run bin/rails ops:check                # among the rest: job processes with a heartbeat, failed jobs, the oldest job waiting
```

Whether one is worth it:
[When a worker dyno is worth it](#when-a-worker-dyno-is-worth-it), in the
checklist of stage 1.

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
Quotes belong to the command above only: `heroku config:set` takes them off,
Heroku's dashboard keeps them, and the provider then refuses every mail
(`555 5.5.2 Syntax error`). `bin/rails ops:check` says so in the line "Sender
address", without showing the value.
A mail add-on from the Heroku marketplace works as well: copy the SMTP values
it sets into the variables above.

Action Mailer's own log lines are off in production: they print the server's
reply, which often quotes an address, and at debug level the whole mail.

### The daily report

Once a day a mail says what the import did since the previous report and
what waits for a person (`docs/IMPORT.md`, "The daily report"). It is built
from the database, stored, and sent at most once a day.

**The recipients.** One address or several, comma separated:

```bash
heroku config:set REPORT_TO="owner@your-domain.example"
```

Entries that are not addresses are dropped. Without a valid address the
report is built and stored, and not sent; nothing falls back to
`ADMIN_EMAIL`. `APP_HOST` (section 4) gives the links in the mail their
host; without it they point to localhost.

**Reading it before mail is set up.** Neither command sends anything:

```bash
heroku run bin/rails report:show                        # today's stored report, or a preview of what it would cover
heroku run -e HOURS=24 -- bin/rails report:show         # a preview of the last 24 hours
heroku run -e DAY=2026-12-13 -- bin/rails report:show   # the report stored for that day
```

`report:show` writes nothing; `FORMAT=html` prints the HTML part.

**Who sends it.** The daily run (`bin/rails daily:run`, the hourly entry of
step 5) sends it at `REPORT_TIME`, 06:30 in `BUSINESS_TIME_ZONE` by default,
summer and winter: at its first tick at or after that time, which the
entry's minute, :30, makes 06:30 sharp. It does not wait for the listings:
the jobs not finished by then are named under "Problems". Before mail and
`REPORT_TO` are set, it builds and stores the report and sends nothing, so
the entry can be added first. A refused report is sent again by the next
tick, three attempts a day at most; after that, the next day's report covers
its period. One whose delivery broke off may have arrived and is sent again
only when you say so:

```bash
heroku run -e AGAIN=yes -- bin/rails report:send
```

`report:send` stays for a call by hand. It builds, stores and sends the
day's report at once, at most once a day like the daily run (called before
`REPORT_TIME`, it sends the day's report then, and the daily run finds it
sent), prints one line, for example
`Daily report of 13.12.2026 (12.12.2026 06:30 to 13.12.2026 06:30 Europe/Berlin): sent to 2 recipients.`,
and exits with status 1 when the report was refused or the outcome of its
delivery is unknown.

**What `ops:check` shows.** Under "Mail": whether the mailer can use the
address in `MAIL_FROM`, marked `!!` with the likely cause when it cannot
(quotes around the whole value, no `@`, more than one address); `REPORT_TO`
as set or not set, how many valid addresses it holds, and the last daily
report with its day and status, marked `!!` when it was refused or its delivery is unknown, or
when mail and recipients are set and no report has been stored since the
day before yesterday. Under "Daily run": the report's time, in the shop's
zone and in UTC today, and the report's job of the day, marked `!!` when it
began more than five minutes after its time. Under "Next steps", the line
for #23 names what the report still needs: the SMTP settings, `MAIL_FROM`,
`REPORT_TO` and the Scheduler entry of the daily run. None of it holds
stage 1 back.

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

### Successor listings

A pre-order that returns in stock under a new URL, and a listing in stock
that is gone or shown as discontinued and returns in stock under a new one
(#68), joins the product of the shop it was (`docs/IMPORT.md`, "A successor
listing"). The evidence is first our own: the title, compared by code by
its parts; then identical files by their SHA-256, then photos the supplier
saved again by their visual fingerprint; a model compares the two listings
only where those do not carry. A word left on one title only makes the pair
a person's case, and a listing that was no pre-order joins by itself only
on the title and an agreeing photo. Nothing to provide: no scope, no credential,
no Scheduler entry. The release phase runs the migration. After the deploy
the scheduled run takes every prepared product up once for the new step,
up to `IMPORT_AUTOMATION_LIMIT` an hour, and makes a new dry run of each
ready one (queries only).

**After the deploy of #68.** The release phase runs one migration (the
check of what a join rests on learns `same_title`). Nothing to set. The
first scheduled runs take up each new in-stock listing whose studio and
character agree with a product of the shop whose listing is gone or shown
as discontinued, within `IMPORT_AUTOMATION_LIMIT`; each gets a proposal, or
is joined where `IMPORT_JOIN_SUCCESSORS` is on and the title (with a photo,
for a listing that was no pre-order) or the photos carry. With the switch
on, joins on the title start with those runs: keep it off until the first
lines "The title" in the panels were read. Setting the switch weighs every
open proposal again, with the title. A product whose listing was replaced
and whose proposal has no agreeing photo is due for the own units,
otherwise 0, at the next maintenance run, also while the proposal is
open.

**After the deploy of #170.** A product taken in for its stock alone is an
old side too (`docs/IMPORT.md`, "A product taken in for its stock"). No
migration of its own, nothing to set, no Scheduler entry. The first scheduled runs take
up each new in-stock listing that fits such a product whose listing closed;
each gets a proposal, or is joined where `IMPORT_JOIN_SUCCESSORS` is on and
the title carries (with a picture, for a listing that was no pre-order) or
three pictures do. To see proposals first, have the switch off at the deploy
and read the first ones on the products' pages. Press "Read the shop's
pictures" on "Stock sync" once: from then on it also reads the pictures of
the products whose stock was taken over, and without them only the title can
carry. Deployed together with #165 (the class by the picture, below), press it
once after the deploy for both. The pictures of these products then count on
"Stock sync" as well: another product with the same picture can move from
"Still listed" to "Needs clarification".

**After the deploy of #71.** A pause or an exclusion of either listing now
ends a successor proposal, and so does a new listing that is gone, excluded
or linked to a product of the shop (`docs/IMPORT.md`, "When a proposal
lapses"). The release phase runs one migration (why and when a proposal
lapsed). Nothing to set, no Scheduler entry. Proposals whose cause came
before the deploy (a new listing paused or gone last week) are lapsed by a
task, once, after the release phase:

```bash
heroku run bin/rails imports:lapse_proposals
```

It prints each proposal it lapsed with both prepared products and the
reason, how many stay open, and how many it left because a product was
being worked on at that moment (run it again later for those). Run again,
it changes nothing. It reads and writes import tables only: no model, no
shop, no supplier, no job. A product of the shop whose proposal lapsed is
due for the own units, otherwise 0, at its next maintenance run, which a
person confirms; after a release the next scheduled run proposes the pair
again where the rule still names it. Do not put the task on a schedule.

**After the deploy of #73.** No migration, nothing to set. Edition and
colour of a variant are now the shop's entries (`docs/IMPORT.md`,
"Variants"), read in a step of their own, `variant_values`, and the SKU rule
changed (`Imports::Sku::VERSION`). So every prepared product that is not
held becomes due once; the scheduled run takes them up within
`IMPORT_AUTOMATION_LIMIT` an hour. A listing without option values to read
gets the same values and SKUs as before, by code. A model is asked
(`AI_VARIANT_MODEL`, about 0.3 to 0.5 cent a listing, within the budgets of
section 16) only for a listing whose option values code cannot read, and
only with `IMPORT_AI_ENABLED=true`. A variant the shop has is left as it is.
Without a reading of the shop's references a listing with option values
waits for one (`variant_values_missing`); the next push or dry run reads
them, and the button "Read the shop's entries again" on a product's page
does so in a job, by queries. `IMPORT_EDITIONS` is ignored from now on and
can be unset:

```bash
heroku config:unset IMPORT_EDITIONS
```

**Read the first proposals before stage 2 (#28).** A proposal that every
check of code passes and the model was sure of holds without a person
(note `variant_values_proposed`, which names each value and what it
became). Before a push may rest on them by itself, read those notes and
the products with `variant_values_missing` or `variant_values_unconfirmed`
in `/admin/imports`: the reading has met no real listing beyond the owner's
three examples.

**After the deploy of #114, part 1.** The release phase runs one migration (a
column and an index on `products`). Then, once, the date of the first picture
for the listings the app has:

```bash
heroku run bin/rails suppliers:picture_dates
```

It reads the addresses the app stored and asks the supplier nothing. It prints
how many listings have a date, how many have none, and how many were old when
the app first saw them. It changes nothing but that date: no change is
recorded, no feed delivers anything again, and no prepared product becomes
due. Run again, it changes nothing. Until it ran, a listing without a date
stands where it stood, by its first discovery, and the synchronisation dates
the listings it meets. Nothing to set, no Scheduler entry. From the
deploy on, a listing whose first picture is more than 7 days older than its
first discovery counts as new nowhere, and the scheduled run leaves it to a
person; that holds for the listings the app has once they are dated.

**After the deploy of #114, part 2: the supplier's whole catalogue, from its
cards.** The release phase runs one migration (two tables, `catalog_walks`
and `catalog_cards`). Nothing happens until a walk is started; nothing is to
be set, and there is no Scheduler entry of its own: the hourly
`bin/rails suppliers:sync` reads an open walk on after its own run, for at
most 10 minutes and never past minute 25.

```bash
heroku run -e 'START=yes;BY=<your name>' -- bin/rails "suppliers:catalogue[fnc]"    # opens a walk; it reads nothing itself
heroku run bin/rails "suppliers:catalogue[fnc]"                                      # where it stands: no request
heroku run -e 'STOP=yes;BY=<your name>' -- bin/rails "suppliers:catalogue[fnc]"     # ends it for good; what it read stays
heroku run -e 'RESUME=yes;BY=<your name>' -- bin/rails "suppliers:catalogue[fnc]"   # lets a blocked walk go on where it stood
```

Both words go into one `-e`, separated by a semicolon and quoted: `heroku
run` takes the flag once ("Flag --env can only be specified once").

* **Watching.** The command without a word prints the walk's status, the
  address it began at, pages, cards ("of" what the catalogue states), the
  lowest ID and the last error; the panel "Catalogue walk" on the
  synchronisation page (`/admin/sync_runs`) shows the same and has no
  control. Each hourly run prints a line `fnc catalogue …` after its own, and
  logs `walk.page` and `walk.slice` (`walk.stepped_back` where listings were
  removed between two pages and it found its place again, `walk.restarted`
  where it began at the first page again). `ops:check` names
  a walk that is blocked, or open and has not moved for a day.
* **How long.** One catalogue page is one request, 10 seconds apart, so a
  slice reads at most about 60 pages (one of them the page read last, again).
  The recorded pages of December 2026 state 5,767 listings, 289 pages: about
  six hourly slices, **within a working day**. The first slice comes with the
  next hourly run after the start. While a slice reads, a "Sync now" of that
  supplier is recorded as `skipped`.
* **A refusal.** A 401, 403 or 451, a challenge page or robots.txt without a
  recorded permission, met by the walk or by the hour's synchronisation, sets
  the walk to `blocked`: one request, no retry, and nothing more is read. The
  hourly run exits 1 that hour, and the panel and the command name the error's
  class. Find the reason first (the supplier's word, the logs: `walk.blocked`,
  `sync.refused`); then `RESUME=yes` lets it go on, or `STOP=yes` ends it. A
  429 is no such refusal: the walk waits until the next business day begins,
  by itself. Three slices in a row that end in another error (a timeout, a
  page that is no catalogue, more pages than the catalogue can have) block it
  too.
* **The end.** A walk is complete at a page without a next link, where it
  saw at least 95 of 100 cards of what the catalogue said it has; far short
  of that, the page was not the end, the slice ends in an error
  (`Synchronization::IncompleteScanError`) and the third blocks the walk:
  look at the site, stop the walk and start another. The panel then shows
  the walk's cards, the known listings it did not see (near 0 where "Shop
  All" holds every listing), the cards dated later than a card with a higher
  ID, and the cards it could not keep, where there are any.
* **Two walks.** "Not on the catalogue" is said of a listing only after two
  complete walks of the last 30 days, neither of which saw it, and only of a
  listing known before the older of them began: start the second once the
  first is complete, by the same command. A walk that read a card it could
  not keep (no ID could be read from it), or that no page told how many
  listings there are, is complete and bears no "not on the catalogue"; the
  panel and the command say so. A card is no product: nothing appears in the
  feeds, the API, the MCP endpoint, the preparation or as "new", and no
  product page is read for it.

**After the deploy of #51, the classes: the shop's older products against
the catalogue.** The release phase runs one migration: three tables
(`older_product_decisions`, `vendor_decisions`, `shop_product_sightings`),
and one row in the last for every product of the shop's inventory as it was
last read completely, with that reading's time. Nothing is to be set, there
is no Scheduler entry, and nothing is written to the shop. The page "Stock
sync" then shows a panel "Older products and the supplier's catalogue"
and five further tabs ([`SHOPIFY.md`](SHOPIFY.md), "The older products and
the supplier's catalogue").

* **The order matters once.** The code says "no longer listed" only of a
  product that a reading of the shop found *before* the older of the two
  walks began. So press "Read the shop's inventory" before the first walk
  is started, or deploy this while a reading made before it exists (the
  migration takes its time over). A product first read later stands under
  "Needs clarification" ("Newer than the catalogue's readings") until two further
  complete walks, or a person's decision.
* **Until two walks are complete** every older product is "Needs clarification" and
  the panel says what is missing. Vendors can be marked as not this supplier's and products left
  out already.
* **The basis lasts 30 days** from the older walk's end; the panel names
  the day. After it the code says nothing until the catalogue was read
  again; decisions are kept and count again then.

**After the deploy of #162, the words about a vendor.** The release phase
runs one migration: three columns of `vendor_decisions` (`word`, `known_as`,
`products`). Rows that exist keep their meaning, and the version before goes
on reading and writing the table while the release runs. Do not roll the code
back past it once one of the two further words was said: the version before
takes such a vendor for one nothing was said of. Nothing is to be set. The
page "Stock sync" gets the button "Vendors: say it once for all their
products". After saving, look through "No longer listed" again before a stock
file is made ([`SHOPIFY.md`](SHOPIFY.md), "One word per vendor").

**After the deploy of #165, the pictures.** The release phase runs one
migration: three empty tables (`shop_pictures`, `shop_picture_readings`,
`card_pictures`). Nothing is to be set, there is no Scheduler entry, no access
scope and no cost, and nothing is written to the shop. The page "Stock
sync" gets a panel "Pictures" ([`SHOPIFY.md`](SHOPIFY.md), "The pictures
of the comparison").

* The supplier's side fills by itself: the hourly `suppliers:sync` entry reads
  up to 600 pictures an hour, ten to twelve hours in all. Its log line is
  `fnc  pictures  read  read=598 failed=2 left=…`.
* The shop's side needs a person once: press "Read the shop's pictures", best
  after "Read the shop's inventory". It runs for one to two hours in the web
  dyno, in slices. Watch the dyno's memory during the first of them; a restart
  or a deploy in the middle does no harm.
* The tab "Not clear" is in a new order: units on offer first, then the
  products a listing beside them shows a picture of.
* A roll-back of the deploy leaves the tables; nothing else reads them.

**After the deploy of #165, the class by the picture.** The release phase runs
one migration (a column of `shop_pictures`: how often a picture was asked for),
and nothing is to be set. The tab "Not clear" is called "Needs clarification". With
the pictures that were read until then, products move from it to "Still listed",
and a few move from "Still listed" and "No longer listed" to it. What was read
later changes further ones.

* Best deployed once both sides were read (the panel "Pictures"). A product
  whose pictures are not read yet stays as its title says.
* Look through "Still listed" with the filter "Listing found: by its picture"
  before those products are taken in for the stock.
* A stock file that was made before and not imported is made anew: a download
  is refused where a row would be another by now.
* Pictures of the shop that were not answered in an earlier reading count as
  not read now. Press "Read the shop's pictures" once more if the panel names
  some.
* What a person decided stays as it is.

**After the deploy of #165, the hint at another product's listings.** No
migration, nothing to set. Under "Needs clarification" the filter "Listings
beside it" lists the products all of whose listings fit another product
([`SHOPIFY.md`](SHOPIFY.md), "Every listing is another product's"). It needs the
pictures of both sides. A person compares and presses 0, or not.

**After the deploy of #165, the model.** The release phase runs one migration:
three empty tables (`model_comparison_runs`, `model_comparisons`, `held_back_pictures`). Nothing is to be
set, and nothing asks a model until a person starts it.

* It needs model work on (`IMPORT_AI_ENABLED`), the API key, and the pictures of
  both sides (the panel "Pictures"). Read them first: a pair without pictures is
  not asked about.
* On "Stock sync", panel "Ask a model", press "See what a run would cost". The
  page names the questions, the estimate, what is left of the USD 3 for all runs
  together, and what today's budget has left. The button there starts the one run.
* It counts against the budgets of the day and the month. With a budget of USD 3 a
  day, start it on a day on which the scheduled run needs no model, or raise the
  day's budget for that day. Otherwise it ends at the budget; start it again the
  next day, and it goes on.
* It works in the web dyno, in slices. Watch the dyno's memory during the first
  minutes.
* When it is done, the panel says how many products have questions without an answer, and why. A second
  run asks about these again.
* Look at the products under the filter "Content review: Held back a picture" in the
  shop: the review did not approve a picture customers see there. It can be wrong.
* Afterwards look through "Still listed" with "Listing found: by the model", and
  confirm or decide what is left under "Needs clarification" with the filter "Each
  is another statue to the model".
* The page "Stock file": a file that was made before is made anew, where a row
  would be another by now.

**After the deploy of #51, the stock file.** The release phase runs one
migration: four empty tables (`inventory_files`, `inventory_file_rows`,
`inventory_headers`, `inventory_confirmations`). Nothing is to be set, there is no Scheduler
entry, no access scope, and the application writes nothing to the shop. The
page "Stock sync" gets a button "Stock file for “No longer listed”".

The order of steps, all in the admin interface and in Shopify
([`SHOPIFY.md`](SHOPIFY.md), "The stock file"):

1. The classes first: two complete walks, the vendors that are not this
   supplier's, and a look through "No longer listed".
2. An export of the shop's own inventory (Products > Inventory > Export, all
   variants, all states), kept as it is; its first line is pasted on the page
   "Stock file".
3. "Read the shop's inventory", then StoreMate's two files, exported anew,
   on the page "Purchases", in this order and on the same day. Then the units
   without a product, page by page. Where the app reads StoreMate itself,
   "Read StoreMate again" takes the place of the two files, here and below.
4. The file with one product, its import in Shopify, "Read the shop's
   inventory", and the file's page.
5. A look through "No longer listed", StoreMate's two files exported anew
   once more, the whole file, its import, and "Read the
   shop's inventory" once more.

Start step 4 when no stock run of the import is due and few orders are
being shipped: both change numbers the check then names. A roll-back of the
deploy leaves the four tables; a file that was imported stays imported, and
its undo needs this version, or the export of step 2.

**After the deploy of #51, taken in for the stock.** The release phase runs
one migration: an empty table (`stock_take_ins`) and a fourth hold of a
prepared product (`stock_only`). Nothing is to be set, there is no Scheduler
entry, no access scope and no cost, and the application writes nothing to the
shop. The page "Stock sync" gets a button "Take in for the stock"
([`SHOPIFY.md`](SHOPIFY.md), "Taken in for the stock"). It needs the classes
(two complete walks) and a reading of the shop's inventory of that day.

* The listings asked for are read by the hourly `suppliers:sync` entry, 10 to
  15 an hour. Its log line is `fnc  for the stock  read  read=12 …`. Start with
  one page of them.
* Nothing changes in the shop until each one's stock is taken over. Until
  then these products stay in the comparison and, once the supplier no longer
  lists them, in the stock file.
* A roll-back of the migration makes the products on the new hold paused ones:
  they stay linked, and nothing is prepared for them.

**After the deploy of #51, the take-over for many.** The release phase runs
one migration: two empty columns of `shop_variants` and a further reason of
`stock_entries`. No setting, Scheduler entry, access scope or cost. The
deploy itself writes nothing to the shop, but **one thing changes for
products already taken over**: one taken in for its stock is refilled from
now on, where the scheduled run keeps the stock (`IMPORT_AUTOMATION_STOCK`).

* Export StoreMate's file the same day and take it into use, so that the page
  proposes the own units.
* "Stock sync", "Take in for the stock", "Take the stock over": "Read the
  shop's numbers", then a few products first, and look at their pages after
  the next scheduled run.
* The shop's numbers must have one writer: no other program may write the
  stock of a product that is taken over.
* Above about 120 listings, raise `STOCK_CHECK_BATCH_SIZE` first; the page
  says when.
* A roll-back of the migration takes a stock that is being given back for one
  the import keeps again. Let the open ones be written first.

**The fingerprints of photos reviewed before the deploy.** The content
review makes the visual fingerprint of every file it fetches from now on.
For the photos it reviewed before, run once after the deploy, and soon,
because a visual fingerprint can only be made while the photo is online:

```bash
heroku run bin/rails imports:fingerprints                  # 100 photos
heroku run bin/rails imports:fingerprints LIMIT=500 AFTER=<the last ID it printed>
```

Again with `AFTER` until it prints that no photo is left without one. It
takes the approved photos of products in the shop, by ID: a photo whose file
another row has takes that row's fingerprint without a request; any other
is downloaded from the supplier's image host into a temporary file, at the
host's rate (two requests a second at most, plus the download), and nothing
of it is kept. It prints what it made, what it took from another row, and
what it could not do: gone at the supplier (the listing's photos were taken
down), changed since the review (not the reviewed file by its bytes or by
the origin's hash, `Images::ReviewedFile`; nothing is stored; the next
review makes it), unreadable, or the download failed. A refusal by the image host ends
it with status 1; do not run it again until you know why. It asks no model
and changes nothing but the fingerprints. Identical files are found without
them. `heroku run bin/rails ops:check` says how many photos have one.

**The switch.** `IMPORT_JOIN_SUCCESSORS` is off by default: every pair is a
proposal on both listings' pages ("A successor listing", with what the
titles say and the pairs of photos that agreed) and in the daily report, and a person joins it. Switch
it on once the first proposals were read and are right:

```bash
heroku config:set IMPORT_JOIN_SUCCESSORS=true
```

A comparison by the model needs `IMPORT_AI_ENABLED=true` and counts against
the budgets of section 16; one costs about what a product analysis costs.
After a join, confirm the product's maintenance run in its section "Shop":
nothing is sent to the shop before.

### The scheduled run

`bin/rails imports:automate` prepares, every hour, the listings the feed first
saw since a start date and the prepared products whose steps are due again,
and then reads in dry runs what a push would do for the ready products
(`docs/IMPORT.md`, "The scheduled run"). In the stage `dry_run` it writes
nothing to the shop or to Seal; in the stages `drafts` and `activate` it then
creates the new products nothing stands in the way of as drafts
(`docs/IMPORT.md`, "The drafts"), and in the stage `activate` it first
activates the drafts it created itself once they have waited
(`docs/IMPORT.md`, "The activations"). What it does is the stage an owner set, on the settings page or on
the app; the default, `off`, does
nothing. Only the owner sets it.

**Switching it on** has a checklist of its own at the top of this guide:
[Switching on stage 1 of the scheduled run](#switching-on-stage-1-of-the-scheduled-run),
stage 2 one of its own:
[Switching on stage 2 of the scheduled run](#switching-on-stage-2-of-the-scheduled-run),
and stage 3 too:
[Switching on stage 3 of the scheduled run](#switching-on-stage-3-of-the-scheduled-run).
`heroku run bin/rails ops:check` says which of its steps are still open.

**The Scheduler entry.** Nothing in the repository creates it. In the
Scheduler dashboard (section 7), add (step 5 of the checklist):

| Job command | Frequency |
| --- | --- |
| `bin/rails imports:automate` | Every hour, at :30 |

**What the one-off dyno needs** is what the app has: its config vars and one
database connection. The run takes a PostgreSQL advisory lock, so two runs
never work side by side (a second one is recorded as `skipped`); it scales the
gallery images for the content review in a temporary directory with libvips,
part of the stack, and keeps nothing of them. It is time-boxed below the hour
(`IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS`, 40 minutes) and safe to stop at any
point: the next run takes up what was left. Its memory on a dyno has not been
measured: `images:check` measures the image work there (step 4 of the
checklist), and the first runs log `R14` (memory quota exceeded) if it needs
more. A larger dyno size can be given to the job only on an app with Standard
or Performance dynos: on Eco and Basic, every one-off dyno is of the app's
type (step 5). Start it at :30, half an hour after `suppliers:sync` at :00,
so that it finds what the sync has just read. What it uses, by config var
(every variable: "Every variable the import needs", in the checklist):

| Config var | For |
| --- | --- |
| `IMPORT_AUTOMATION`, `IMPORT_AUTOMATION_SINCE` | The stage and the start date (step 6 of the checklist). |
| `IMPORT_AI_ENABLED`, `OPENAI_API_KEY` | Model work (section 16); without them the steps that need a model wait. |
| `SHOPIFY_SHOP_DOMAIN` and the shop's credentials (section 18) | The dry runs; without them the run makes none and says so. |
| `SEAL_API_TOKEN` | The dry run of a pre-order, whose instalment plan belongs to Seal; without it such a product gets none. |
| `IMPORT_AUTOMATION_SHOP`, `IMPORT_AUTOMATION_DRAFTS_PER_RUN`, `IMPORT_AUTOMATION_DRAFTS_PER_DAY`, `IMPORT_AUTOMATION_MODEL_VARIANTS` | Stage 2: the shop the drafts are created in, the limits, and whether a value a model named, or a letter it explained from the photos, may go in a draft ([`ENVIRONMENT.md`](ENVIRONMENT.md)). |
| `IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS`, `IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN`, `IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY` | Stage 3: the waiting time of a draft and the limits of its activations ([`ENVIRONMENT.md`](ENVIRONMENT.md)). |

**While the stage is off**, each run logs `import.automation_off` and does
nothing else, and `heroku run bin/rails imports:automate` prints
"IMPORT_AUTOMATION is off: nothing was done." The start date, model work, the
budgets and then the stage are step 6 of the checklist; after a
`suppliers:initial_sync`, move the start date past it.

**Switching it off**: `IMPORT_AUTOMATION` set to `off` on the settings page,
or `heroku config:set IMPORT_AUTOMATION=off` (or `heroku config:unset
IMPORT_AUTOMATION`, where no value is saved on the page). A run reads the
stage when it starts and again before every product and every dry run (and
in the stages `drafts` and `activate` before every product it would create
or activate): a value saved
on the page ends a run that is going before its next product (the note
`stage_off`). A config var changed with `heroku config:set` restarts the
dynos, so a run under way is stopped and records itself as `interrupted`;
the next run does nothing. Removing the Scheduler
entry stops the runs altogether. Any other value counts as `off` in this
version. The drafts and activations of a run that is going stop at once with the button "Stop the scheduled run's writes" (see "Switching on stage 2 of
the scheduled run").

**Watching it**: `heroku logs --tail --process-type scheduler`. Each run logs
`import.automation_started` and `import.automation_finished` (its status,
counts, model calls and cost, and `ai_stop` or `shop_stop` when model work or
the dry runs stopped). Step 8 of the checklist lists every event, what it
means and where the admin interface shows the same. A run that ends `failed`
or `blocked` exits with status 1. In the admin interface, `/admin/imports`
shows the stage, the start date, the last run and what the latest dry runs
say, and `/admin/import_runs` every run with its numbers. `heroku run
bin/rails ai:costs` shows what the model work cost.

## 18. Shop connection (optional)

The application can read how the Shopify shop is set up, and bring prepared
products into it. `docs/SHOPIFY.md` describes the app, its access scopes and
every step. Nothing here writes by itself: a write is a run of the task that
names who, which products and which shop, a push a person confirmed in
the admin interface once the last variable below is set, or the scheduled
run, which creates new products as drafts in the stage `drafts` and keeps
the stock where the owner switched that on (`IMPORT_AUTOMATION_STOCK`, in
the stages `dry_run` and `drafts`), each with `IMPORT_AUTOMATION_SHOP`
naming the shop.

```bash
heroku config:set SHOPIFY_SHOP_DOMAIN=<name>.myshopify.com
heroku config:set SHOPIFY_CLIENT_ID=<client id> SHOPIFY_CLIENT_SECRET=<client secret>
heroku run bin/rails shopify:inspect              # how the shop is set up; queries only
heroku run bin/rails shopify:references           # what a product refers to; a push reads it again when older than a day
heroku run bin/rails shopify:link                 # which products the shop already has; links nothing unasked
heroku run bin/rails shopify:duplicates           # which of the import's products the shop may have twice; writes nothing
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
  (by the daily run every morning, `stock:reconcile`, or a dry run of keeping
  the stock).
* **Optional settings**: `STOCK_REFILL_READING_MINUTES`,
  `STOCK_SUPPLIER_MAX_AGE_HOURS`, `STOCK_CHECK_BATCH_SIZE`,
  `STOCK_CHECK_AFTER_HOURS` (`docs/ENVIRONMENT.md`, "Stock").

The daily run (`bin/rails daily:run`, the hourly entry of step 5) reads the
listings behind the stock from 03:30 and the shop's stock at 05:30, every
morning before the daily report, and at any hour again a listing behind
the kept stock that was not found four hours before; none of it writes to
the shop. The tasks
stay for a call by hand, and none of them writes to the shop either:

| Command | What it does |
| --- | --- |
| `bin/rails stock:check_suppliers` | Reads the supplier listings behind the stock again, a batch at a time, through the synchronisation (supplier requests, like `suppliers:refresh_existing`) |
| `bin/rails stock:reconcile` | Reads the shop's stock of every variant the import knows (queries only) and records it |
| `bin/rails stock:status` | Prints, from the database, which variants a maintenance run would write |

**No scheduler runs `shopify:push`**, with `MAINTAIN=yes` or without:
writing the stock is a maintenance run that a person starts with the task,
with the owner's word for that run, or confirms in the admin interface, or
that the scheduled run makes where the owner released the stock (see
"Letting the scheduled run keep the stock"). A
discount needs no setting: a person enters it in the section "Shop", and it
reaches the shop, and leaves it after its last day, with a person's run, or
with the scheduled run's where the owner released the prices (see "Letting
the scheduled run write the prices") (`docs/SHOPIFY.md`, "Discounts").

```bash
heroku run bin/rails shopify:push MAINTAIN=yes      # DRY RUN of keeping the stock of every product the shop has
heroku run bin/rails stock:purchases FILE=<a file the dyno can read>   # purchases are usually entered in the admin interface
```

**A closed or gone listing** (owner, 2026-12-11, confirmed 2026-12-13;
issue #51) gives the owner's own units, otherwise 0, like one that sold
out. Nothing to provide: the release phase runs the migration (one more
reason in the ledger's check). After the deploy every variant the import
keeps whose listing is closed or gone and that still has units on offer is
due for the own units, otherwise 0: `bin/rails stock:status`, the page "Products" and the next daily report list them. **Enter the purchases first.**
Own units are what was bought (entered in the admin interface or read from
the file) less what was sold; units in the warehouse that were never entered
count as 0, and the shop would stop offering them. Without the switch
(`IMPORT_AUTOMATION_STOCK`) nothing is written by itself: per product a dry
run of keeping the stock, then the confirmation, as before. With it, the
scheduled run writes these within the hour: enter the purchases before it
is switched on. A deleted listing counts as gone on about the third morning;
until then its stock stays.

## Costs to expect

A web dyno plan, Heroku Postgres Essential-0 and the one-off dyno time of the
scheduled jobs (an hourly run with nothing new takes well under a minute; the
scheduled run of the import, once switched on, is a second hourly job and
runs up to its time box when there is much to prepare; the daily run is a
third, which reads the supplier's listings for half an hour to an hour each
morning). A worker dyno
(section 14), an SMTP provider and the model API (sections 16 and 17, billed
by the provider per request) cost extra if you use them.
What the scheduled run costs in dyno time, at Heroku's prices as read on
2026-12-11: [What it costs in dyno time](#what-it-costs-in-dyno-time). Check
current prices at https://www.heroku.com/pricing before provisioning.
