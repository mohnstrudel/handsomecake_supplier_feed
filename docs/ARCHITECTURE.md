# Architecture

HandsomeCake Supplier Feed is a single Rails application (a "majestic monolith")
backed by PostgreSQL. It has no Redis and no JavaScript build step; background
jobs are stored in PostgreSQL. The supplier feed has **no AI/LLM dependency**:
every value it stores was produced by deterministic parsing code that can be
re-run and tested.

An import engine that prepares the products for a Shopify shop is being added
in phases. It is a layer of its own: it reads the supplier data described here
and never writes into it, so the feed, the API and the MCP endpoint stay
deterministic although that layer uses a model API (`AGENTS.md`, rule 1). Two
parts of it exist: the model work ([`AI.md`](AI.md)) and the preparation of
products, with prices, titles and SKUs ([`IMPORT.md`](IMPORT.md)). A
scheduled run prepares products and reads what a push would do, once the
owner set its stage (`IMPORT_AUTOMATION`); in the stages `drafts` and
`activate` it also creates new products as drafts, in the stage `activate`
it activates the drafts it created once they have waited (#29), and where
the owner switched the stock on (`IMPORT_AUTOMATION_STOCK`, in every stage
but `off`) it keeps
the stock of the variants the import keeps, and, where the owner switched
those on too (`IMPORT_AUTOMATION_PRICES`), writes their prices and the
discounts a person entered. Nothing else writes to the shop
by itself. What reaches the shop, and how its stock is kept, is under
[Shop connection](#shop-connection). This document describes
what exists. (The diagram leaves out the shop: its receiver of webhooks,
`POST /webhooks/shopify`, is described under
[Security of the delivery side](#security-of-the-delivery-side).)

```
                Heroku Scheduler (one-off dyno, hourly)        Admin / API and MCP clients
                         │  bin/rails suppliers:sync                    │
                         ▼                                              ▼
┌──────────────────────────────────────────────┐      ┌──────────────────────────────┐
│ Synchronization::Runner  (advisory lock,     │      │ Puma web dyno                │
│   SyncRun record, time budget)               │      │  /api/v1/*   Bearer token    │
│  ├─ CatalogSync   newest-first scan,         │      │  /feed.xml|json  /mcp OAuth  │
│  │                checkpoint                 │      │  /admin      session cookie  │
│  └─ ProductSync   one product, isolated      │      │  /up         health          │
│       ├─ adapter.fetch_product_source        │      └──────────────┬───────────────┘
│       ├─ adapter.parse_product               │                     │ reads
│       └─ ProductPersister + ChangeDetector   │                     ▼
└───────────────┬──────────────────────────────┘      ┌──────────────────────────────┐
                │ Suppliers::BaseAdapter               │ PostgreSQL                   │
                ▼                                      │ suppliers, products,         │
┌──────────────────────────────────────────────┐      │ product_variants,            │
│ Suppliers::Fnc::Adapter                      │─────▶│ product_images,              │
│  CatalogParser · ProductParser               │writes│ product_changes, sync_runs,  │
│  VariantParser · ImageParser · PageDocument  │      │ product_snapshots, oauth_*,  │
└───────────────┬──────────────────────────────┘      │ http_throttles, admin_*      │
                │ Http::Client (the only way out)      └──────────────────────────────┘
                ▼
   UrlGuard → RobotsPolicy → Throttle → request → classify/retry
```

## Layers

| Layer | Location | Responsibility |
| --- | --- | --- |
| HTTP | `app/services/http/` | The only code that opens network connections, to suppliers and to the APIs the application uses. SSRF guard, robots.txt policy, per-host rate limit, timeouts, retries, size limit. |
| Supplier adapters | `app/services/suppliers/` | Everything supplier-specific. Turn pages into plain value objects (`CatalogPage`, `ProductData`, …). No database access. |
| Normalisation | `app/services/normalization/` | Pure functions: dimensions, scale, release date, availability, currency, quantity. |
| Images | `app/services/images/` | Downloads a gallery image to a temporary file and records its SHA-256; scales images and builds numbered contact sheets for a model; makes the visual fingerprint of a photo (`Images::Fingerprint`). Nothing but the hashes is kept. |
| Model work | `app/services/ai/`, `config/ai_model_prices.yml` | The import layer's calls to a model API: prompts with strict answer schemas, result cache, cost record, budgets, content review of images, product analysis, descriptions, translations. Writes only its own tables (`ai_*`, `image_reviews`). See [`AI.md`](AI.md). |
| Preparation | `app/services/imports/`, `app/services/pricing/`, `app/services/franchises/` | The import layer's deterministic part: prepared products and variants, the steps of a preparation and their state, prices with the ECB rate, titles, SKUs, the franchise directory. Writes only its own tables (`prepared_*`, `import_steps`, `franchise*`, `exchange_rates`). See [`IMPORT.md`](IMPORT.md). |
| Shop | `app/services/shopify/`, `app/services/stock/`, `app/services/seal/` | The shop's GraphQL Admin API and Seal's Merchant API: client, access token, inspection of the shop's setup, the shop's references, what a prepared product would be in the shop (the plan), the push that writes it, and the stock of the shop's products. Reads only, unless who, which products and which shop were said for that run (`Shopify::WriteConfirmation`). Writes only its own tables (`shop_references`, `shop_products`, `other_statues`, `shop_pushes`, `shop_push_requests`, `shop_variants`, `stock_entries`, `purchases`, `discounts`, `stock_webhook_events`, `storemate_uploads`, `storemate_purchases`, `storemate_warehouses`, `storemate_counts`, `shop_quantities`, `shop_inventory_readings`, `shop_inventory_items`, `inventory_files`, `inventory_file_rows`, `inventory_headers`, `inventory_confirmations`). See [`SHOPIFY.md`](SHOPIFY.md). |
| Synchronisation | `app/services/synchronization/` | Supplier-independent orchestration: scanning, checkpoints, identity, persistence, change detection, locking. |
| Delivery | `app/controllers/api/v1`, `app/serializers`, `app/services/api`, `app/services/feeds`, `app/controllers/admin`, `app/services/admin` | Read-only JSON API, feeds and the admin interface. |
| MCP | `app/controllers/mcp_controller.rb`, `app/services/feed_mcp`, `app/controllers/oauth`, `app/services/oauth` | Read-only MCP endpoint for AI clients and the OAuth authorization server that protects it. |
| Jobs and mail | `app/jobs`, `config/queue.yml`, `app/mailers`, `config/initializers/mail.rb`, `app/services/reports/` | Background jobs (Solid Queue) and outgoing mail (SMTP), the daily report among it: built from the database, stored in `daily_reports`, sent at most once a day. Writes only its own table. |

Adding a supplier touches only the adapter layer (see `AGENTS.md`).

## The adapter interface

`Suppliers::BaseAdapter` (`app/services/suppliers/base_adapter.rb`):

| Method | Purpose |
| --- | --- |
| `self.canonical_product_url(supplier, url)` | Canonical product URL or `nil`. Used for identity and to validate manually entered URLs. |
| `catalog_start_url`, `discover_products(page_url)`, `parse_catalog_page(body, url:)` | Product discovery: one catalog page → `CatalogPage` with entries and the *page's own* next link. |
| `fetch_product_source(url, previous:)` | Fetch the page and any auxiliary responses → `ProductSource` (raw, storable). |
| `parse_product(source)` | Deterministic: `ProductSource` → `ProductData`. No network. |
| `self.picture_uploaded_at(url, external_id:)` | When the listing's own picture behind an address was uploaded, where the address says it; `nil` by default. No network. |
| `extract_external_id`, `extract_variants`, `extract_prices`, `extract_images`, `detect_availability`, `normalize` | Narrow accessors over the same parsing code. |

Fetching and parsing are deliberately separate. The fetched `ProductSource` is
stored (gzip) in `product_snapshots`, so the admin action **Re-run parser**
re-parses without contacting the supplier, and parser fixes can be verified
against exactly what the supplier served.

A re-parse is not a reading of the supplier: `ProductSync#reparse` saves
through `ProductPersister#reparse!`, a reading through `#save!`. A re-parse
writes what the parser makes of the stored page and records its changes as a
reading would: `content_changed_at` moves for a meaningful change, the
warnings, `extraction_status` and `needs_review` follow the parser, and a
change ends a review (`reviewed_at`). It leaves what only a reading can tell:
`last_scraped_at`, `refetch_requested_at`, `consecutive_failures`,
`consecutive_not_found`, `not_found_counted_at`, `last_error` and `delisted_at`, which the refresh
rotation, the retries, the stock rule and the API go by. The stored page is
as old as the reading that stored it, and parsing it again undoes nothing that
happened at the supplier since: a delisted product stays delisted, keeps the
availability its delisting left, and no `relisted` is recorded. A snapshot is
stored only with a reading that published its product, so a re-parse seldom
meets one without details: a snapshot stored by hand, or a row folded into a
pending one with the product's ID once a fixed parser reads that ID on the
stored page. The re-parse publishes it, and it still has no reading. A
re-parse that fails changes nothing on the product: a parser that cannot read
the stored page says nothing about the listing. The person who asked sees the
error, and the log has it (`product.reparse_failed`).

## Synchronisation

### Two phases

1. **Catalog scan** (`CatalogSync`) walks the newest-first catalog and creates a
   *pending stub* for every unknown product. It never fetches product pages.
2. **Detail phase** (`Runner#fetch_details` → `ProductSync`) fetches product
   pages for: requested refetches, pending stubs (newest first) and failed
   products whose back-off has elapsed (1 h, 2 h, 4 h, …), up to
   `SYNC_DETAIL_LIMIT` products and `SYNC_MAX_RUNTIME_SECONDS`.

Known products are **not** refetched by the incremental sync unless their
catalog card (title or listed price) changes. The refresh (mode `refresh`)
re-checks a rotating batch of existing products, read longest ago first: the
daily run every morning (see [Background work](#background-work)), or
`suppliers:refresh_existing` by hand.

### Incremental scan and checkpoint

`suppliers.last_sync_checkpoint` records the last **complete** scan. A product
is *confirmed* when `first_seen_at <= checkpoint.completed_at`.

1. Start at the newest catalog page.
2. Unknown products are registered as pending stubs.
3. The boundary is reached after `SYNC_BOUNDARY_RUN_LENGTH` (3) consecutive
   confirmed products.
4. Then `SYNC_EXTRA_PAGES` (1) further page(s) are scanned to catch reordered or
   delayed listings. Behind the boundary an unknown product is registered only
   once a confirmed product is seen *after* it (it lies inside the range already
   covered, so it is a real newcomer, and one more page is then required).
   Unknown products with nothing known behind them are older than anything ever
   scanned: they are neither registered nor followed.
5. Only now is the checkpoint advanced.

If anything goes wrong (HTTP failure, empty or malformed page, pagination loop,
no boundary within `SYNC_MAX_PAGES`, access refused) the run is recorded as
`failed`/`blocked` and **the checkpoint does not move**. Stubs created before
the failure are kept but are not "confirmed", so they can never be mistaken for
the boundary by the next run.

The historical catalog is imported only on explicit request:
`bin/rails "suppliers:initial_sync[fnc]" PAGES=5` or `UNTIL=<id or URL>`. The
very first sync of a supplier scans `SYNC_INITIAL_PAGES` (1) page. The
catalogue walk below reads every catalogue page, and makes no product of what
it reads.

### Product identity

Identity is `(supplier, external_id)` wherever the supplier exposes an ID, with
`(supplier, canonical URL)` as the fallback; both are unique indexes.
`ProductIdentity` handles the awkward cases without creating duplicates:

* a product first known only by URL (manual import) adopts its ID when it is seen;
* a product whose URL slug changes keeps its row (`source_url_change` is logged);
* a URL-only stub of a product already known by ID is merged into that row;
* a URL reassigned to a different product ID is flagged for review, not overwritten.

### Persistence and change detection

`ProductPersister` writes product, variants, images and variant-image links in
one transaction with the product row locked. `ContentState` reduces a product to
its *meaningful* content (attributes, variants with prices, image keys/URLs);
`ChangeDetector` compares the stored and the new state and emits
`ProductChange` rows (`price_change`, `release_date_change`,
`availability_change`, `variant_added`, `variant_removed`, `gallery_change`,
`attribute_change`, `source_url_change`, `delisted`, `relisted`, `created`).

Timestamps exposed by the API:

| Column | Meaning | Drives |
| --- | --- | --- |
| `first_seen_at` | first sighting in the catalog / manual import | ordering of pending products |
| `first_picture_at` | upload of the listing's first picture, from its address; `null` where none says it | the supplier catalog's order and periods, "new" on the dashboard and in the report, the rule "old at first sight" |
| `published_at` | details extracted for the first time; for a listing that is old at first sight, `first_picture_at` | `/products`, `/products/latest`, `since`, feeds |
| `content_changed_at` | last *meaningful* change | `/products/updated`, `updated_since` |
| `last_scraped_at` | last successful fetch (changed or not); a re-parse leaves it | refresh rotation, stock rule |

A re-scrape that finds nothing new changes only `last_scraped_at`.

### The date of the first picture

The supplier states no publication date. `products.first_picture_at` is the
earliest upload time in the addresses of the listing's own pictures the app
has stored or seen (`Synchronization::FirstPicture`, #114), read by the
adapter (`self.picture_uploaded_at`; how FNC's addresses say it:
[`FNC_INTEGRATION.md`](FNC_INTEGRATION.md), "When a picture was uploaded").
An address without a readable time gives no date.

It **moves earlier only**: a picture the supplier replaces has a later time
and changes nothing. It is written when a card creates a stub, when a known
card is seen again, when the product page is stored, when two rows of one
product are merged (the earlier date stays), and by
`bin/rails suppliers:picture_dates` for the listings stored before the column
existed: from the stored addresses, without a request, and without touching
`updated_at`, `published_at` or `content_changed_at`. It is not part of
`ContentState` and records no change, and no step of the preparation reads it.

A listing is **old at first sight** where its first picture is more than 7
days older than `first_seen_at` (`Product::OLD_AFTER`; one rule, in SQL as
`Product::OLD_AT_FIRST_SIGHT` and in Ruby as `#old_at_first_sight?`). It is
counted as new nowhere: at its first publication it gets `first_picture_at` as its
`published_at`, and the scheduled run leaves it to a person
([`IMPORT.md`](IMPORT.md), "What a run takes"). A listing without a date is
not old.

The supplier catalog sorts and filters by `Product::SUPPLIER_TIME`, the
earlier of `first_picture_at` and `first_seen_at` (without a date, the latter
alone), and the dashboard counts by the same scope. The first sight is the
bound because a listing cannot be newer than that: one whose pictures were all
replaced before its date was read has a date after its first sight.

Known limits: a listing whose pictures were all replaced before the app first
saw it has the date of the replacement; and after a synchronisation that stood
still for more than 7 days, what the supplier listed at its beginning counts
as old at first sight.

### The catalogue walk

The incremental scan stops at its boundary, so the app knows the supplier's
listings from the day it began. The catalogue walk (#114, part 2; owner,
2026-12-23) reads the supplier's **whole catalogue once, from its cards**:
every catalogue page from the first to the last, and no product page.

| | |
| --- | --- |
| `catalog_walks` | One reading from the first page to the last: `open`, `complete`, `blocked` or `stopped`; who started it, the catalogue's address it began at (`start_url`, the adapter's of that moment), its place (the page read last and the one before it, addresses the site gave), pages, cards, the cards it could not keep (`cards_not_kept`), the lowest ID, what the catalogue states as its size, the class of the last error. At most one per supplier is unfinished. |
| `catalog_cards` | What a card showed, one row per listing: ID, address (none where the card's link is not a listing's address: the card is kept by its ID), title, picture, the upload time of that picture (`first_picture_at`, earlier only), `kind`, `button`, the walk that saw it first, the one that saw it last, the latest complete one, and when. `created_at` is when a walk first kept it. No price (the card's price is the deposit), no summary, no number of units. Never deleted. |

**A card is no product.** There is no foreign key between the two tables and
`products`, and `Product` has no association. A card is in no feed, no API
answer, no MCP tool, no preparation, not in the daily report and in no count
of "new". A walk writes these two tables and nothing else: no `products` row,
no `sync_runs` row, no change, no checkpoint, no not-found count, no
`delisted_at`. A listing becomes a product as before: by the synchronisation,
or by `Synchronization::ManualImport` for one address.

**Who reads the cards.** The panel of the synchronisation page
(`Admin::CatalogueWalks`), and the comparison of the shop's older products
with the catalogue on the page "Stock sync" (`OlderProducts::Catalogue`,
#51; [`SHOPIFY.md`](SHOPIFY.md), "The older products and the supplier's
catalogue"): by their titles, on the two walks of
`CatalogWalk.absence_walks`, in the admin interface only. It reads the
listings of `products` beside the cards, and joins the two by the
supplier's ID of a listing, without writing to either. That comparison
keeps three tables of its own, none of them a supplier's:
`older_product_decisions` and `vendor_decisions` (a person's words, rows
only added) and `shop_product_sightings` (when a reading of the shop first
found a product). A row about a vendor that says the supplier lists nothing
of the studio keeps the products the page named with it. A decision names a card by the supplier and the card's
ID, without a foreign key to `catalog_cards`.

**A card becomes a listing** in one more way: where a person asked for its
page on "Take in for the stock" (`stock_take_ins`;
[`SHOPIFY.md`](SHOPIFY.md)). The same hourly entry then reads it after the
slice of the walk (`Synchronization::StockListings.after_sync`): the listing
is made from the card right before its page is read, only where its picture
shows that it is old, in a run of the synchronisation with its own
`sync_runs` row, for at most 10 minutes and never past minute 25. A listing
made so that was not read yet (or was given up) is in no queue of the
synchronisation's own runs (`StockTakeIn.reads_itself`): it waits for the next
portion.

**The cards' pictures** come last in that entry
(`Synchronization::CardPictures.after_sync`; #165): each address a card shows
is asked for once, for its visual fingerprint (`card_pictures`), for at most
five minutes, never past minute 25 and under the same lock. It writes no
`sync_runs` row, but for a refusal, which is recorded as a refused run so
that everything that waits for the supplier's word sees it; no picture is
asked for within a day of one.

**What a card says about its state** is read by code
(`Suppliers::Fnc::CatalogParser`): `kind` is the title's marker where the
card's category confirms it (`pre_order`, `in_stock`, else nothing), `button`
the word on its button. "Sold out" is `out_of_stock` and nothing else, "can be
bought" is `add_to_cart`, and `choose_options` does not say: it depends on the
option. Nothing writes stock from a card; where a number depends on the state,
the product page is read as before.

**Who starts it, who reads.** A person opens a walk
(`bin/rails "suppliers:catalogue[fnc]" START=yes BY=<who>`), which reads
nothing. The hourly `suppliers:sync` entry reads it on
(`Synchronization::CatalogueWalk.after_sync`), and nothing else does: after the
supplier's own run, where that run succeeded (or was partial without a
refusal), under the supplier's lock, for at most 10 minutes and never past
minute 25 of the hour. So the synchronisation always goes first and is never
delayed, the walk does not hold the lock when the entries of :30 or the next
hour start (a request under way at the last minute is finished, with the
client's retries), and no second process asks the supplier. The requests go
through `Http::Client.for_supplier` with the interval and the robots policy as
they are, along the page's own next link.

While a slice reads, for up to ten minutes after the hourly run, it holds the
supplier's lock, as planned. A synchronisation a person starts in that time
("Sync now" on the synchronisation page) is not run: it is recorded as
`skipped` with "Another synchronisation of this supplier is already running.",
as it is while the hourly run itself reads, and is started again once the
panel's "last read" stands still. A push that would read a listing again for
a starting stock finds the lock taken as well and says so.

**Finding its place.** A slice begins by reading the page it read last again
and goes on only where that page shows a card the walk has seen; otherwise it
reads the page before it, and where that shows none either (or lists nothing
any more), the walk begins at the first page again. Listings removed between
two slices move every later card towards the first page; without this, the
cards that moved across the walk's position would be missed. A card seen
twice is harmless.

**Listings removed while a slice reads.** The supplier's pages say how many
listings the catalogue has ("Showing 21 to 40 of 5767"). Where a page says
fewer than the page kept before it said, listings were removed between the
two requests, and as many cards may have moved up across the boundary into
pages the walk has read. That page is then not kept, and the walk finds its
place again, as at the start of a slice, before it reads on (or the next
slice does, where the time is up). So a page is kept only where it follows
on what was kept before, and what the walk has seen is always the catalogue
from its top down to one place; that is why a page that shows one card the
walk has seen leaves no gap.

A listing published meanwhile appears before the first page and moves cards
down, which shows a card twice and hides none. What the number cannot show is
a card that moved up while, in the same seconds, a listing was published
*below* the walk's place (one the supplier began long ago: it stands by its
ID); and a page that states no number shows nothing. The second walk stands
against both. `spec/services/synchronization/catalogue_walk_simulation_spec.rb`
lets a catalogue change between every two requests of two walks, and by more
than a page between two slices, and checks that a complete walk saw every
listing that was there all along, and that nothing the catalogue shows is
called absent.

| Situation | Behaviour |
| --- | --- |
| 401/403/451, a challenge, robots.txt without a permission | The walk is `blocked`, with one request and no retry. Nothing is read until a person resumes it (`RESUME=yes`), once the reason is known (rule 7). |
| The hour's synchronisation was refused | The same: the supplier refused the application, not one of its tasks. No slice, no request. |
| 429 (the walk's or the synchronisation's) | The slice ends and the walk waits until the next business day begins (`waits_until`). |
| The hour's synchronisation failed, was skipped or interrupted | No slice that hour. |
| Any other error (a timeout after the retries, a page that is no catalogue, a pagination that loops, the walk's own row that cannot be written) | The slice ends, the walk stays open; the third slice in a row that ends so blocks it. The hourly entry goes on with the next supplier, and its exit status is the synchronisations'. |
| More pages than the catalogue can have: three times the pages its stated number of listings makes and ten more, per time the walk began at the first page (5,000 where no page states a number) | The site's pages do not end. The slice ends in an error at its first page from then on, and the third blocks the walk. |
| Another run holds the supplier's lock, or the minute is past | No slice that hour. |
| A person stops it (`STOP=yes`) | It ends for good, also during a slice: the page under way is not kept. What it read stays. |
| A page without a next link | The walk is `complete`, unless that page itself says it does not show the catalogue's last listing ("Showing 21 to 40 of 5767"), or the walk saw fewer than 95 of 100 cards of what the catalogue said it has (`CatalogWalk::COMPLETE_FROM_PERCENT`; the cards it could not keep count as read). Then the page was not the end: the slice ends in an error, and the third blocks the walk. The room is for listings published while the walk read, which appear before its first page. A walk that stood for so long that more than that were published does not complete either: a person stops it and starts another. |

**What a walk could not keep.** A card with an ID is kept by it, whatever its
link. A card no ID could be read from is counted (`cards_not_kept`, each time
a page shows one) and kept nowhere.

**Listed, and "not on the catalogue".** A card is *listed* where a complete
walk of the last 30 days saw it (`CatalogCard.listed`). "Not on the
catalogue" (`CatalogCard.absent?(supplier, id, known_since:)`) may later move
stock to 0, so in doubt it answers `nil`. It answers `true` only where all of
this holds:

1. There is a basis (`CatalogWalk.absence_basis`): two complete walks of the
   last 30 days that began at the same address, were each told how many
   listings the catalogue has (so that neither could complete far short of
   them), and each kept every card they read. A card without an ID may be
   the very listing that is asked about, so one such card is enough for a
   walk to bear nothing; the cure is the parser, with a recorded page. The
   basis is the older of the two latest such walks. An open, blocked or
   stopped walk says nothing of what is missing.
2. Neither of the two walks, nor anything since the older one began, saw the
   listing's card (`false` where one did).
3. Something shows that the listing was published before the older walk
   began: a card of it that an earlier walk kept, or `known_since`, a moment
   the caller knows the listing was published at (`first_seen_at` of the
   app's own row, or the day a product of the shop was made from it).
   Without that, a listing no walk has seen may simply be new: published
   after the walks, or between them. The ID is no such evidence: the
   supplier gives a listing its ID when it creates it, which may be long
   before it publishes it.

Without an ID the answer is `nil` too. The answer is of the walks: a listing
published again after the latest one is called absent until a walk sees it.
Nothing here marks a product as gone: that stays `NOT_FOUND_THRESHOLD`
answers for its own page.

When a walk completes it counts two checks once
(`Synchronization::CatalogueWalk::Counts`), which the panel of the
synchronisation page shows beside its cards: the listings the app knew before
the walk, whose page it read and found in the 7 days before, that the walk did
not see (near 0 where the catalogue the walk reads holds every listing); and
the cards whose picture is later than that of a card with a higher ID (the
known limit of `first_picture_at`: their pictures were replaced).

A walk is repeated by the same command, never on a schedule of its own.

### Stock quantity

`products.stock_quantity` and `product_variants.stock_quantity` hold the
quantity the supplier states. `NULL` means the supplier states none, which is a
different fact from `0`; "sold out" without a number changes the availability
and leaves the quantity `NULL`.

The quantity is written on every fetch but is **not** part of `ContentState`: a
unit sold at the supplier is not a change of the product, so it creates no
`ProductChange`, does not move `content_changed_at` and does not deliver the
product to API and MCP consumers again. The API does not expose the quantity.

### Concurrency and interruption

* `Synchronization::Lock` takes a PostgreSQL **session advisory lock** per
  supplier. A second run started meanwhile is recorded as `skipped` and makes no
  request. The lock belongs to the database session, so it disappears if the
  dyno is killed.
* The next run closes any run left `running` as `interrupted`.
* Every write is transactional and every step idempotent, so a run can be killed
  at any point (Heroku Scheduler dynos are stopped at the end of their interval)
  and simply continues next time.

### Failure handling

| Situation | Behaviour |
| --- | --- |
| Timeout, connection error, 408/425/5xx | Retried up to `HTTP_MAX_RETRIES` with exponential backoff and jitter. |
| 429 / `Retry-After` | Honoured up to `HTTP_MAX_RETRY_AFTER`; beyond that the run stops contacting the supplier (`partial`). |
| 401/403/451, CAPTCHA or bot challenge | `Http::BlockedError`: **no retry, no workaround**, run ends `blocked` and exits non-zero. |
| robots.txt disallows and no permission is recorded | `Http::RobotsDisallowedError` before any request; run ends `blocked`. |
| One product fails (HTTP, parsing, identity conflict) | Recorded on the product (`failed`, `last_error`), counted, run continues (`partial`). Existing data is kept. |
| Product page 404/410 | Counted. Only after `NOT_FOUND_THRESHOLD` (3) consecutive answers on separate attempts is the product flagged `delisted_at` / `discontinued`. Nothing is ever deleted; it is relisted automatically if it returns. An answer counts only four hours after the one counted before it, whoever asked (`Synchronization::NotFoundCount`), so that one outage is one answer; a listing whose answer would not count yet is left out of every batch. A listing behind stock the import keeps is asked again as soon as an answer counts (`Stock::NotFoundCheck`, `docs/SHOPIFY.md`, "A listing that was not found"); every other once a day. |
| Empty or malformed catalog | Scan fails, checkpoint untouched, no product is delisted. |

## MCP endpoint

`POST /mcp` serves the Model Context Protocol to AI clients such as ChatGPT
(details, tools and setup: [`MCP.md`](MCP.md)).

* **Same data path as the REST API.** The tools (`list_product_changes`,
  `get_product`, `get_sync_status`) read through `Api::ProductQuery`,
  `Api::CursorPaginator` and the `Api::V1` serializers. `ProductQuery` holds the
  filter and lookup logic that `Api::V1::ProductsController` uses as well, so
  both interfaces answer from one implementation. The application never calls
  its own HTTP API.
* **Stateless.** The official `mcp` gem's Streamable HTTP transport is built
  per request in stateless mode with JSON responses: no session, no open
  stream, no memory between requests. One web dyno with a few threads serves
  it; nothing else is provisioned.
* **Read-only.** A tool call runs `SELECT`s. It cannot start a scrape, enqueue a
  job or touch products, runs or the checkpoint. The only writes of an MCP
  request are OAuth bookkeeping (`oauth_access_tokens.last_used_at`, refresh
  token rotation).
* **Delta by cursor.** `list_product_changes` pages by
  `(content_changed_at, id)` ascending and returns a resume cursor on every
  answer, also on an empty one, so the consumer keeps one opaque bookmark.
  Changes younger than `MCP_CHANGE_SETTLE_SECONDS` are held back: a transaction
  stamps `content_changed_at` before it commits, and a row that became visible
  behind a cursor already handed out would be lost.
* **OAuth 2.1.** The application is its own authorization server (Doorkeeper):
  authorization code flow with PKCE (S256), refresh tokens, scope `feed:read`.
  Clients are registered by an administrator (Admin → Connected apps), consent
  is given by a signed-in administrator on every request, and redirect URIs are
  limited to the hosts in `OAUTH_REDIRECT_HOSTS`. Issuer and resource URL are
  derived from the request; no hostname is hard-coded.

## Outbound request safety

`Http::Client.for_supplier` is the only constructor adapters use.
`Http::Client.for_service` builds the client for an API the application is a
customer of (see "API clients" below).

* **Allow-list**: only the supplier's host plus hosts listed in
  `configuration["allowed_hosts"]` (for FNC: the BigCommerce CDN).
* **SSRF**: https only, default port, no credentials, no IP literals; the host
  must resolve exclusively to public addresses, and the connection is pinned to
  the validated address (no DNS rebinding window).
* **Redirects** are followed manually (max `HTTP_MAX_REDIRECTS`), each hop
  validated again; POSTs are never redirected.
* **robots.txt** follows RFC 9309: the group that names our product token
  exactly, otherwise `*`; the longest matching rule wins. A missing robots.txt
  (404) means no restrictions. A refused one (401/403/451) or one that cannot
  be fetched means "disallow everything"; a failed fetch is repeated after 15
  minutes, a good copy is reused for `ROBOTS_CACHE_TTL_SECONDS`.
* **Size limit**: the body is streamed and aborted beyond `HTTP_MAX_RESPONSE_BYTES`.
* **Politeness**: a PostgreSQL-backed per-host throttle (`http_throttles`)
  enforces the larger of the supplier's configured interval and robots.txt
  `Crawl-delay` across all dynos; descriptive `User-Agent`.
* Manually entered URLs are never fetched as typed: they must canonicalise to a
  product URL of an active supplier first.
* Images are stored as URLs and hashes only. There is no image proxy.

### Image downloads

The synchronisation never downloads an image; it confirms the original with a
`HEAD` request. `Images::Download` fetches one image on demand, for code that
has to look at it:

* through the supplier's client (`Http::Client#get_binary`), so the allow-list,
  the SSRF guard and the CDN's rate-limit slot apply, and no cookie or token is
  sent;
* refused while still arriving when larger than `IMAGE_MAX_BYTES`, and refused
  when the answer is not an image;
* written to a temporary file that exists only inside the caller's block.

What stays is `product_images.sha256`, the SHA-256 of the bytes. It identifies
the content: the existing `content_hash` is the CDN's ETag from the `HEAD`
request, which identifies a file at the CDN but is not a hash of it. The hash
is discarded when the image gets another URL or the CDN reports a different
ETag for it.

Beside it, in the import layer, `prepared_images.visual_hash` keeps the
visual fingerprint of the same file (`Images::Fingerprint`: a dHash of 64
bits and 48 colour values, made by libvips from the pixels): what tells a
photo the supplier saved again, with another compression or at another
size, from another photo, where the SHA-256 no longer agrees. The content
review makes it from the file it fetched anyway, and
`bin/rails imports:fingerprints` for photos reviewed before; it is no
picture and is never written to a supplier table. It is how a pre-order
that returns in stock under a new URL, or a listing in stock the supplier
replaces with a new one, is recognised by its photos once the title leaves
the pair to them ([`IMPORT.md`](IMPORT.md), "A successor listing").

`Images::SmallFile` reads the same fingerprint from a small picture behind an
address that is in no gallery table: a card's picture, with the supplier's
client, and a small rendition of a picture of the shop, with a client for
Shopify's CDN alone (#165; [`SHOPIFY.md`](SHOPIFY.md), "The pictures of the
comparison"). Its limits are lower (4 MB, 6 million pixels), and it runs a
collection every 25 pictures: libvips' memory hangs on Ruby objects Ruby sees
no reason to collect. Measured on 2026-12-28 over 1,000 made-up pictures, the
process stayed within 35 MB of where it began; without the collection it grew
by 240 MB.

### API clients

`Http::Client.for_service(hosts: [...])` is for the APIs the application will
call itself (a model API, Shopify, an exchange-rate source). It differs from a
supplier client in what an API needs:

* the allow-list holds exactly the API's hosts; the SSRF guard and the pinned
  connection are the same;
* there is no robots.txt, because nothing is crawled;
* a redirect is refused, so a credential header can never follow one;
* the bot-challenge heuristics are off: an error body is JSON for the caller.
  The body of a failed request is available on the error (`Http::Error#body`)
  and is never logged.

`post_json` sends a JSON body. Request logs (`http.request`) carry method, host,
path and status: no headers, no bodies.

## Security of the delivery side

* **API and feeds**: Bearer token from `API_TOKEN` / `API_TOKENS`, compared in
  constant time, accepted only in the `Authorization` header (a token in the URL
  is rejected with `token_in_url`). Without a configured token the API answers
  503 instead of being open. `authorization` is filtered from logs.
* **Admin**: `has_secure_password` (bcrypt, min. 12 characters), database-backed
  sessions (`admin_sessions`) referenced by a signed, HttpOnly, SameSite=Lax,
  Secure cookie; login is rate-limited; CSRF protection; strict Content
  Security Policy; `Cache-Control: no-store`. The policy's nonce is the ID of
  the browser's session: on a Turbo visit the browser keeps the policy of the
  document it loaded first, so the nonce must not change from page to page.
  `ApplicationController` begins the session before a page is rendered, also
  for a browser that sent no cookie; the API, the feeds, the MCP endpoint and
  the public endpoints begin none.
* **MCP**: OAuth access tokens (opaque, one hour, stored as SHA-256 digests,
  looked up on every request, so revocation is immediate), accepted only in the
  `Authorization` header and only with the scope `feed:read`. Independent of the
  REST token in both directions. Authorization codes, refresh tokens and client
  secrets are stored as digests too. Access ends when an administrator revokes
  it, and automatically when the administrator who granted it changes their
  password or is deleted. Requests with a foreign `Origin` are refused. Rate
  limits on `/mcp` and every OAuth endpoint. Codes, tokens, PKCE values and
  client secrets are filtered from the logs, including logged redirect targets.
* **Public, data-free endpoints**: `/up`, the OpenAPI document and the two
  OAuth discovery documents under `/.well-known/`. They reveal endpoints and
  capabilities, nothing else.
* **Shopify's webhooks**: `POST /webhooks/shopify` needs no session or token.
  It verifies the HMAC-SHA256 of the raw body (`SHOPIFY_WEBHOOK_SECRET`, else
  the app's client secret; constant-time) before it looks at anything else,
  takes nothing without a secret or over 16 KB, takes one topic of the
  configured shop, answers without a body, and stores a delivery once.

## Model work

[`AI.md`](AI.md) is the full description. In short:

* `Ai::Client` is the one way a model is called: result cache, price lookup,
  budget reservation, request, cost record. `Ai::Providers::OpenAi` speaks the
  provider's HTTP API through `Http::Client.for_service`; there is no SDK.
* A model answers one question in a strict JSON schema
  (`app/services/ai/prompts/`). What follows from an answer is decided by code
  (`app/services/ai/tasks/`).
* Its tables (`ai_model_prices`, `ai_requests`, `ai_results`, `image_reviews`,
  and `description_instructions`, the wording of the description prompt an
  administrator saves and the model of the descriptions and their
  translations) are apart from the supplier data. An image review is
  keyed by the SHA-256 of the file, not by the supplier's image row.
* Images are prepared for a model by `Images::Processor` and
  `Images::ContactSheet` in a temporary directory (`Images::Workspace`) that is
  removed when the work on a product ends.

Why an image library: a gallery of twenty images is reviewed in three requests
on contact sheets instead of twenty, and a model needs a 768 px copy, not a
20 MB original. The library is libvips, used through the `ruby-vips` gem
(loaded only when an image is processed). It scales while it reads, and it is
part of the Heroku stack image, so no buildpack is needed. A baseline JPEG or
an ordinary PNG is read in strips and costs a few megabytes of memory; a
progressive JPEG, an interlaced PNG, a WebP, a GIF or an AVIF is held as a
whole while it is open. One original is open at a
time: `Images::Processor` closes it before it goes on ([`AI.md`](AI.md),
"Image processing"), which a 512 MB dyno depends on.
Images come from a supplier's server and are treated as untrusted: the format
is taken from the first bytes of the file (JPEG, PNG, GIF, WebP, AVIF; anything
else is refused), libvips is told to block its loaders for riskier formats,
and a file with more than 100 million pixels or a decoding error is refused
rather than repaired.

## Preparation of products

[`IMPORT.md`](IMPORT.md) is the full description. In short:

* A **prepared product** (`prepared_products`, `prepared_variants`,
  `prepared_images`) is what the shop will offer, made from one or more
  supplier listings. It is linked to supplier rows through tables of its own
  (`prepared_product_sources`, `prepared_variant_sources`). Their foreign keys
  cascade: the synchronisation replaces and removes supplier rows as before
  and needs no knowledge of this layer; the prepared rows stay.
* `Imports::Pipeline` runs ten **steps** per product and records each in
  `import_steps` with a fingerprint of its input. A step that succeeded for
  the same input is not run again, so a run over unchanged products does
  nothing, and an interrupted run is continued by the next one. A step that
  cannot run (no budget, model work switched off, no exchange rate) waits; a
  step that fails is retried a limited number of times.
* **Prices** are calculated by `Pricing::Calculator` in exact arithmetic from
  the supplier's full price and the ECB reference rate
  (`Pricing::ExchangeRates`, read through `Http::Client.for_service`). A rate
  is never estimated, and every stored price carries its whole calculation.
* **A person's correction locks the field** (`PreparedFields`): no later run,
  no new answer of a model, overwrites it.
* One process at a time works on a prepared product (`Imports::Lock`, an
  advisory lock in a namespace of its own, apart from the supplier lock).
* **A person's decisions** (corrections, holds, the end of a review, a
  decision about an image) go through `Imports::Decisions`: under the same
  lock, logged in `import_decisions`, followed by a new calculation of the
  state. The admin interface (`Admin::PreparationsController`,
  `ImportsController`, `FranchisesController`, `ShopController`) calls
  nothing else, and a run it asks for is a job (`ProductPreparationJob`),
  never part of the request. The same holds for the shop: a reading is a job
  (`ShopPreviewJob`), so is a confirmed write (`ShopPushJob`), and the page
  shows what they recorded. Both take their request once
  (`shop_push_requests`), because Solid Queue hands a claimed job back to the
  queue when a worker stops, and a write must not be repeated behind a
  person's back.
* **What the content review excluded cannot be approved by a person.** The
  rule is in `PreparedImage`, in `Imports::Decisions` and, as a check
  constraint, in the database.
* **A successor listing** (a pre-order that returns in stock under a new
  URL, or a listing that is gone or shown as discontinued and returns in
  stock under a new one) is found by a rule, weighed first by its title
  (compared by code, by its parts), then by the photos' fingerprints and,
  only where they do not carry, by a model's comparison
  (`app/services/imports/successors/`, the step `successor`). A pair is a
  row of `successor_candidates`; a join moves the new listing into the
  product of the shop (its sources and its variants' base sources, in the
  import tables only) and holds the new listing's prepared product
  `joined`. The import joins by itself only where everything agrees and the
  owner switched it on (`IMPORT_JOIN_SUCCESSORS`); otherwise, and for an
  undo, a person decides through `Imports::Decisions`. For a product taken in
  for its stock alone, which nobody prepared, the listing a person confirmed,
  the shop's title and the shop's own pictures stand in
  (`Imports::Successors::TakenIn`, #170). A proposal that no
  longer stands (a person paused or excluded either listing, the new
  listing is gone or excluded, …) lapses, written by
  `Imports::Successors::Lapse` alone and logged on both products; only the
  step opens it again (#71).
* **The scheduled run** (`bin/rails imports:automate`, Heroku Scheduler,
  hourly) does in the stage `dry_run` what a person could do by hand: it
  prepares what is new since a start date and what is due again
  (`Imports::Automation::Selection`, from the database; `Imports::Runner` as
  before), then makes the dry runs of the push that are due
  (`Imports::Automation::DryRuns`, `Shopify::Push` with clients that read).
  One run at a time (`Imports::Automation::Lock`, an advisory lock of its
  own), time-boxed below the hour, recorded in `import_runs`. A person comes
  first: a product a person is at is left alone, under the product's lock, and
  no person's write rests on a dry run of the schedule. In the stage `drafts`
  (#28) it then creates the new products nothing stands in the way of as
  drafts (`Imports::Automation::Drafts`, the third place that writes, on a
  dry run it made itself): one attempt per product, recorded before anything
  is sent (`scheduled_drafts`), within limits per run and per business day,
  stopped by a failure, by a doubt or by an administrator
  (`automation_stops`). In the stage `activate` (#29) it also, before its
  preparation, activates the drafts it created itself once they have waited
  and are what was planned (`Imports::Automation::Activations`, through the
  same writer, on an activation dry run it made itself; which drafts and
  why one waits: `Imports::Automation::ActivationCheck`, from the
  database): one attempt per product (`scheduled_activations`), within
  limits per run and per business day, stopped the same ways. It needs nothing beyond what the synchronisation
  uses: a rake task in a one-off dyno and PostgreSQL.

Why tables of its own instead of columns on `products`: rule 1 of `AGENTS.md`.
What the API, the feeds and the MCP endpoint deliver must stay what the
supplier stated; a model's reading of a character name or a calculated price
in the same row would end that guarantee the first time a serializer is
extended. The separation is also what lets one prepared product be made from
several listings (a pre-order that returns as goods in stock, or a listing
the supplier replaced with a new one).

## Shop connection

[`SHOPIFY.md`](SHOPIFY.md) is the full description. In short:

* `Shopify::Client` is the one way the shop is reached: GraphQL Admin API,
  version pinned in the URL, through `Http::Client.for_service` with the
  shop's domain as the only host. It waits out the API's cost-based throttle
  and treats an answer with errors as an error.
* **It reads only unless it was built to write.** `Shopify::Document` finds
  the operation types of a GraphQL document, and the client refuses anything
  but queries before a request is made. A writing client is built in two
  places, each for a write a person confirmed with their name, the products
  and the shop (`Shopify::WriteConfirmation`): the task `shopify:push`, and
  `ShopPushJob`, which a push confirmed in the admin interface queues (off
  until the owner switches it on, `SHOPIFY_ADMIN_PUSH_ENABLED`).
* `Shopify::AccessToken` obtains the token of a Dev Dashboard app with the
  client credentials grant and keeps it in the memory of the process; a
  permanent token of an older custom app is used as it is.
* `Shopify::Inspection` reads the shop's setup (`bin/rails shopify:inspect`).
  What the import has to fit into (metafield definitions, metaobjects,
  locations, sales channels, the selling plan group) is taken from the shop,
  not written into the code.
* `Shopify::References` stores what a product refers to in `shop_references`,
  one complete reading with its time (`bin/rails shopify:references`). It is
  a table and not a cache because the plan, the admin interface and the later
  write all have to see the same reading, and because 1,400 entries cost a
  dozen requests to read. `Shopify::References.latest` keeps the loaded rows
  per process and asks the table for its version at every use (#151;
  `docs/SHOPIFY.md`, "Rules of a reading"): no cache store, and nothing that
  could be older than the table. `Franchises::ShopSync` takes the shop's franchises
  into the directory. The other direction is one write a person asks for:
  `Franchises::ShopEntry`, in `FranchisePushJob`, creates the shop's entry
  of a franchise confirmed on the page "Franchises" (#115; table
  `franchise_pushes`), and adds it to the stored reading at once. Where no reading is stored, or one older than a plan
  accepts, a push makes one before its plan (`Shopify::ReferenceReading`).
* `Shopify::ProductPlan` builds from a prepared product and the references
  everything that would be written, and what stands in the way
  (`bin/rails shopify:plan`). `Shopify::ExistingProducts` asks the shop
  whether it has the product already. Both only read.
* `Shopify::ExistingProducts` searches for the SKUs, and for the title and a
  similar product it reads every product of the shop (`Shopify::Catalogue`)
  and compares in code (`Shopify::Likeness`). It is a reading per push and
  not a table, unlike the references: a write must see what the shop has now,
  and a reading is a dozen requests. That a product the run before it created
  is listed at once is assumed; one of the last hour that is missing makes the
  reading incomplete. One that is not complete is an error, because what it
  did not read would look like "the shop has none": it blocks the plan
  (`shop_not_read`), and a maintenance run still lowers the stock.
* A product the shop has is linked, not created: `shop_products` says which
  product of the shop a prepared product is (`Shopify::ProductLinks`, a
  person's decision). `Shopify::ProductState` reads that product and
  `Shopify::Completion` lists what it lacks; what it has is never replaced.
  The link is a table of its own, with a foreign key that restricts, because
  it is the one thing that keeps a product from being created twice.
* `Shopify::Push` writes: a new product is created once as a draft
  (`productSet`, with the starting stock) and linked at once; everything
  else, for new and existing products alike, is the completion of what the
  product lacks, so that a retry is the same code as a first run. It reads
  the product back before it calls anything done, and records every step in
  `shop_pushes`. A dry run is the default.

* **The stock** (`SHOPIFY.md`, "Stock") is kept by a run of the push of its
  own kind (`Shopify::Push` with `maintain`, `Shopify::Maintenance`), written
  in the task, in `ShopPushJob` and, where the owner switched it on
  (`IMPORT_AUTOMATION_STOCK`, in every stage but `off`), by the
  scheduled run (`Imports::Automation::Maintenances`, the stock and "Released in China";
  `Imports::Automation::Prices`, the prices and discounts alone under
  `IMPORT_AUTOMATION_PRICES`;
  through `Imports::Automation::Writer`, the third place that writes, which
  also creates its drafts and activates them). `Stock::Policy` is the owner's rule
  as a function of numbers; `shop_variants` says which variant of the shop a
  prepared variant is; `stock_entries` is the ledger of every number the shop
  accepted, and what was sold follows from it and the shop's number, so no
  order is read. A stock write is a compare-and-set (`changeFromQuantity`):
  the shop refuses it when a sale came in between. The supplier's word comes
  from the synchronisation (`Stock::Supply` reads the database;
  `Stock::SupplierCheck` and a refill read listings again through
  `Synchronization::Runner`). The shop's numbers come from readings
  (`Shopify::StockLevels`, `Stock::Reconciliation`) and from webhooks:
  `POST /webhooks/shopify` verifies the signature, stores the delivery once
  (`stock_webhook_events`) and leaves the rest to a job. A webhook is the one
  way the shop can say that something changed; the alternative, reading
  every variant often, costs more points and still lags. It needs no new
  infrastructure: a route, a table and a job. Purchases are a table a person
  keeps up until the stock rule counts what is read from StoreMate; a file of them is read with the `csv`
  gem, which is no longer a default gem since Ruby 3.4 and so is named in
  the `Gemfile`. StoreMate's own export is uploaded by a person and read in
  that request, without a job or a stored file: it holds customers' data, and
  a job's arguments are rows of the database (`SHOPIFY.md`, "StoreMate's
  export"). A discount (`SHOPIFY.md`, "Discounts") is a fixed amount a
  person enters per variant of the shop (table `discounts`, beside
  `shop_variants`); `Discounts::Policy` is the owner's rule for it as a
  function of numbers, and the same maintenance run writes the lower price
  with the regular one as the compare-at price, records on the row what the
  shop accepted, reads it back, and puts the regular price back when the
  discount is over. It is the one way a price is lowered, and uses the
  mutation the run sends for prices already: no discount of the shop's own
  (codes, automatic discounts), no new scope.

* `Seal::Client` reaches Seal Subscriptions' Merchant API, a second service
  behind `Http::Client.for_service`. The shop's instalment plan is a selling
  plan group that belongs to Seal's app, so Shopify's API refuses to add a
  product to it for anyone else; Seal's own API can. The client reads only
  (`bin/rails seal:rules`); its one change, appending products to a rule, is
  refused unless the client was built for writing, which only a confirmed
  write of the push does (`docs/SHOPIFY.md`, "Reading only").
* `Stock::Storemate::Client` reaches StoreMate, where the owner keeps the
  purchases, a third service behind `Http::Client.for_service`: one GET, one
  host, no redirect. `bin/rails storemate:read` (`Stock::Storemate::Reading`)
  asks it once an hour in a one-off dyno of the Scheduler, under a lock of its
  own; `Stock::Storemate::Answer` checks the whole answer and brings it into
  the attributes an uploaded export has, so that one class counts both
  (`Stock::Storemate::Holdings`). The reading stands beside the uploads in the
  same two tables, in states the uploads do not have, and a person chooses which
  of the two counts (`StoremateUpload.in_force`; `SHOPIFY.md`, "StoreMate over its
  API"). A person's button makes the same reading as a job. StoreMate gives the full list each
  time: there is no difference to add up, and an hour that failed is made good
  by the next. The task reads the shop's numbers before it and counts the own
  units of each variant after it (`Stock::Storemate::CountedReading`). What
  the shop sold and StoreMate may not know comes from a log of the shop's
  numbers (table `shop_quantities`), not from orders, so no further scope is
  needed. The counts (table `storemate_counts`) are shown and part of no rule.

Why no Shopify gem: `shopify_api` opens its own connections, which would be a
second path to the network beside `Http::Client` (rule 6), and what is needed
of it is one POST with a JSON body.

## Background work

Jobs are stored in PostgreSQL by Solid Queue (`config/queue.yml`): there is no
Redis, and a job that was enqueued survives a restart. The tables live in the
application database.

* **Who runs them.** By default Puma does, through Solid Queue's plugin
  (`config/puma.rb`): supervisor, dispatcher and worker run as threads of the
  web process, which fits a 512 MB dyno where three more Ruby processes would
  not. With `SOLID_QUEUE_IN_PUMA=false` the web process leaves the jobs to a
  separate job process: `worker` in the `Procfile` (`bin/jobs --mode async`).
  Both at once is harmless; a job is claimed by one worker only.
* **What runs as a job.** Admin actions: re-fetch, manual import, "Sync now".
  The intent of a re-fetch is stored on the product first
  (`products.refetch_requested_at`), so the next scheduled synchronisation
  completes it even if the job is lost with its dyno.
* **The shop's jobs**: the dry runs and confirmed writes of the section
  "Shop" (`ShopPreviewJob`, `ShopPushJob`), the webhook's `StockWebhookJob`
  and the reconciliation (`StockReconciliationJob`). None is recurring.
* **A long job works in slices.** `ShopPicturesJob` has an hour or two of work
  (#165). It takes three minutes at a time, with a priority behind every other
  job, one slice at a time under an advisory lock, and queues the next. Before
  it works it queues the slice that makes up for it if the process ends in the
  middle; a slice's number is taken once (`ShopPictureReading#claim!`), so the
  one that is not needed does nothing. It takes one of the `JOB_THREADS`
  (3 by default) while it works; with a single one, another job waits up to
  three minutes for it.
* **What does not.** The scheduled synchronisation is a rake task started by
  Heroku Scheduler in a one-off dyno. A job and the task share the per-supplier
  advisory lock. The scheduled run of the import is one too
  (`imports:automate`), with a lock of its own; it queues no job. So is the
  daily report (the daily run below, or `report:send` by hand): it sends the
  mail in the task's dyno, under a lock of its own, and queues no job.
* **The daily run** (`bin/rails daily:run`, `Daily::Run`) is such a task as
  well, started by Heroku Scheduler every hour at :30. It does each daily
  job once a business day, from a time of the shop's day
  (`Daily::Schedule`: `REPORT_TIME` in `BUSINESS_TIME_ZONE`, worked out per
  day, so that summer and winter come out the same): from three hours
  before the report it reads known listings again, those behind the stock
  first (`Stock::SupplierCheck`, then the refresh of
  `Synchronization::Runner`, through the per-supplier lock); an hour before,
  the shop's stock by queries (`Stock::Reconciliation`); at `REPORT_TIME`
  the daily report (`Reports::Daily::Delivery`, in the task's dyno). One row
  per day and job (`daily_job_runs`) says what was done. What an hour could
  not do (the supplier's lock was taken, the time box of the tick's supplier
  reads ran out, an attempt failed) the next hour takes up; a refusal by the
  supplier ends the day's reading; a job of an earlier day is never made up.
  The report does not wait for the listings: it names what was not
  finished. One tick at a time (`Daily::Lock`, an advisory lock of its own).
  It reads and reports: it writes nothing to a shop or to Seal, prepares
  nothing, asks no model and queues no job.
* **Recurring tasks** (`config/recurring.yml`): finished jobs are cleared
  hourly in production. Nothing of the daily run is one.

Why Solid Queue: the application needs jobs that outlive a dyno restart, and
PostgreSQL is already there. Redis would be one more service to run for a few
jobs an hour.

Why the daily run is an hourly Scheduler entry and not a recurring task of
Solid Queue, which knows time zones: the recurring tasks run in the web dyno,
and a tick that falls into a restart (about once a day, at every deploy and
at every `config:set`) is not made up; an Eco dyno that sleeps has no ticks at
all. So the run needs "once a day, made up later" anyway, and with it an
hourly entry is enough. The report is deliberately no job (a job can run
twice), and half an hour or more of supplier reads a day does not belong in
the web process. The price is 24 one-off dynos a day, most of which find
nothing due.

## Settings

Every setting the application reads is a row of the registry
`FeedSettings::Registry` (`app/lib/feed_settings/registry.rb`): its key,
group, type, default, what the settings page accepts, an English
description, whether it is an owner switch, whether it is read where it is
used or when a process starts, and, for a variable that stays in Heroku,
why. `docs/ENVIRONMENT.md` is written from it (`bin/rails settings:docs`).

* **One way to read.** `FeedSettings.raw(key)` gives the value saved on the
  settings page (table `settings`), else the environment's, else nothing,
  and each reader of `FeedSettings` keeps its own parsing, clamp and
  default on top of it. A saved value that a later release no longer
  accepts (`FeedSettings::Types`) reads as empty, so that the reader's
  default holds, not the environment's: the owner chose the page, and a
  config var left behind must not come back by itself. A secret is read
  from the environment alone; the registry, the model and a check
  constraint keep it out of the table. With an empty table the application
  reads exactly what it read before.
* **When.** A web request loads the saved settings once
  (`FeedSettings::Store`, `ActiveSupport::CurrentAttributes`); everything
  else reads at each read, one query by the unique index, so that a job or
  a run sees a change at its next read. The daily report takes one set for
  its whole content (`FeedSettings.with_snapshot`).
* **At the start.** Puma, `config/database.yml`, `config/queue.yml` and the
  log level need six settings before Rails exists. `lib/boot_settings.rb`
  reads them in production with one query through the pg gem (a timeout of
  three seconds for the connection and the statement), mirrors
  `ENV.fetch` so that the configuration files keep their parsing, and falls
  back to the environment, else the default, where the read fails, with a
  log line (`settings.boot_unreadable`). It is the one place besides Active
  Record that opens a database connection, because nothing else exists at
  that point; it is plain Ruby, defines nothing under `FeedSettings` and is
  not autoloaded. The SMTP settings are read when the mail initializer
  runs (`FeedSettings.at_start`, which reads the environment alone where
  the table cannot be read). `FeedSettings::Started` keeps what this
  process started with, so that the settings page and `ops:check` can say
  that a saved value waits for a restart.
* **The host check.** `config.hosts` holds a lambda
  (`FeedSettings::Hosts`) that reads `APP_HOST` at every request, returns
  its connection, and allows every host while the list is empty; `/up` is
  excluded and costs at most one small read.

* **One writer.** `FeedSettings::Save` is the only code that writes
  `settings` and `setting_changes` (the two models refuse a write outside
  it): in one transaction, under an advisory lock, the row and an
  append-only change, then one `settings.changed` event. It validates
  strictly and never clamps, and refuses what would lock the page out or
  point the app at another shop: an `APP_HOST` without every host the
  request came in under (the `Host` header and a forwarded host), a list
  with an empty entry or with none, a `SHOPIFY_SHOP_DOMAIN` other than the
  one the app wrote to once it holds or wrote a product of the shop (none
  included, so that a clearing does not open a move in two steps), an
  `IMPORT_AUTOMATION_SHOP` that is not the configured domain, a user agent
  with another product token, a range of the four settings that protect FNC
  past today's defaults or of the volume settings past the clamps Heroku's
  values had, pairs that contradict each other. A save starts nothing: no job, no request, no run.
* **Owner switches.** The 21 settings that release writes, model work or
  joins, or that name the app's host, shop, mail server, OAuth hosts and
  crawler identity, are changed only by an administrator marked as owner
  (`admin_users.owner`, set by `bin/rails admin:owner` alone): the form is
  a POST to a confirmation page that names the change and what it does (a
  personal value as "not shown"; it never travels in an address), and
  that page's POST carries the password, the value, a digest of the row
  the page was shown with and, for a switch of the shop, the domain it
  named; `Save` checks all of them again, the password first
  (`FeedSettings::Reauth`: `AdminUser#authenticate`, and wrong passwords
  counted in the table `reauth_failures` per administrator, five in
  fifteen minutes; the count lives in the database so that every dyno and
  process sees it and a restart does not reset it). Switches marked
  "production only" are refused in a development environment.
* **The takeover and the way back.** "Take over from Heroku" copies each
  config var the page has no value for, as the value in effect today, and
  checks inside the transaction that nothing in effect changed.
  `bin/rails settings:clear KEY=… BY=…` removes a page's value, so that the
  config var or the default holds again; for an owner switch only with
  `CONFIRM=yes`, after a first step that says what would hold.
* **Who reads a change when.** A web request sees a saved value at its next
  request; a job, a task and the scheduled run at their next read (the run
  reads its stage and the model switch before each product and each dry
  run); the settings read when a process starts at its next start. The
  daily report lists the changes of owner switches of its day
  (`FeedSettings::History`), never who made them.

## Mail

Action Mailer sends through the SMTP server the settings name
(`SMTP_ADDRESS`, an owner switch of the settings page or a config var,
`docs/ENVIRONMENT.md`), with STARTTLS or TLS and timeouts; the user name
and the password come from the environment.
They are read when the process starts. Links in mails use the first host
of `APP_HOST`, read at each mail.
Without `SMTP_ADDRESS` nothing leaves the application: development writes
messages to `tmp/mails`, production skips the delivery. `bin/rails mail:test
TO=<address>` sends a test message. Action Mailer's own log lines are off in
production: they print the server's reply, which often quotes an address,
and at debug level the whole mail.

**The daily report** ([`IMPORT.md`](IMPORT.md), "The daily report") is the
one mail the application sends by itself. `Reports::Daily::Content` builds
it from the database alone, through the readers the admin interface uses;
it asks no model, the shop, Seal or the supplier. Each business day has one
row of `daily_reports`, with the content as it was built and the outcome of
its delivery; the mail is rendered from that content. It is sent at most
once a day (`Reports::Daily::Delivery`): the mark `sending` and the attempt
are committed before the mail leaves, and a delivery whose outcome is not
known is never repeated by itself, because the mail may have arrived.
Without `REPORT_TO` or SMTP settings the report is stored and not sent. The
row keeps no address, only how many recipients there were.

## The look of the admin interface

[`design/README.md`](design/README.md) describes it; this is how it is built.

**Tokens, then components, then pages.** The colours, radii, the shadow and
the font are variables of Tailwind's `@theme` in
`app/assets/tailwind/tokens.css`, each a utility as well (`text-ink`,
`rounded-card`). What every page shares is a class of
`app/assets/tailwind/components/base.css` (`btn`, `badge`, `card`, `field`,
`nav-item`, `flash`), written with those variables and with no colour of its
own, or a partial under `app/views/admin/shared/` where it has structure.
`app/assets/tailwind/application.css` imports the tokens, the base and one
file of components per area, and the
Tailwind CLI of `tailwindcss-rails` bundles them: there is still no Node.js
build. Views name a component class and lay it out with utilities beside it.

**The frame.** `layouts/admin.html.erb` puts every page of the admin
interface beside one rail, whose entries are a frozen list
(`Admin::NavigationHelper::ENTRIES`) that also says which page marks which
entry. On a screen narrower than 1024 px a bar at its foot leads to four
pages, and the rail is a drawer: an attribute of `<html>` that
`sidebar_controller.js` sets and a Tailwind variant reads (`drawer:`). Without
JavaScript the rail and the bar are there, and only the drawer cannot be
opened. The ground a person chose (`admin_users.ground`) is an attribute of
`<body>`, from which the stylesheet takes six colours: Turbo replaces `<body>`
and keeps `<html>`, so the choice shows without a reload. `spec/requests/admin/frame_spec.rb`
opens every GET route under `/admin` and fails for one it does not know.

**The bridge.** The pages are rebuilt one pull request after the other
(#77, #111). Until its turn a page keeps its `zinc` utilities, and `tokens.css`
re-points that scale at the neutrals of the tokens so that it fits the frame. The
block goes with the last of those pull requests;
`spec/assets/design_tokens_spec.rb` counts the files that still name `zinc`.

**Two additions, and why.** Five font files (`app/assets/fonts/`, Barlow
and Barlow Condensed, SIL Open Font License) and the path data of the icons
(`Admin::IconHelper::ICONS`, Lucide, ISC) are in the repository, with their
licences in [`design/LICENSES.md`](design/LICENSES.md). Both are what the
owner's design asks for, and both come without what the application avoids:
the fonts are static files that Propshaft serves with a digest
(`font-src 'self'` covers them), the icons are inline SVG drawn by a helper
from a constant of the code. Neither needs a build step, a package, a
request to another host or a change of the content security policy. The logo
(`app/assets/images/logo.svg`) is the application's own drawing.

**No browser tests** (owner, 2026-12-18). Specs read the markup, the sources
of the controllers and the compiled stylesheet; the look is checked on
screenshots made outside the repository, once per pull request.

## Logging

Production logs are one JSON object per line on STDOUT (`JsonLogFormatter`,
Lograge for requests). Domain events use `EventLog` with an `event` key, e.g.
`sync.started`, `catalog.page`, `catalog.scanned`, `catalog.incomplete`,
`catalog.beyond_coverage`, `product.synced`, `product.failed`,
`product.not_found`, `product.reparsed`, `product.reparse_failed`,
`sync.refused`, `sync.skipped`, `sync.interrupted`,
`sync.finished`, `http.request`, `http.retry`, `robots.refreshed`,
`image.downloaded`, `ai.request`, `ai.retry`,
`mcp.tool_call`, `mcp.error`, `oauth.client_created`, `oauth.client_updated`,
`oauth.access_revoked`, `oauth.client_deleted`, `report.built`,
`report.sent`, `report.not_sent`, `report.failed`, `report.unknown`,
`report.skipped`, `daily.tick`, `daily.job`, `daily.crashed`,
`daily.not_found`,
`settings.changed` (the key, the action, the administrator's ID, and the old
and new value of a setting that is not personal), `settings.reauth_failed`
(the administrator's ID alone), `admin.owner` (the administrator's ID).
Before Rails
is loaded, `lib/boot_settings.rb` writes `settings.boot_unreadable` (with the
error's class) and `settings.invalid` (with the keys) to standard error in
the same shape. Once Rails runs, the resolver writes `settings.invalid` once a
process for each key whose saved value is no longer accepted, with the key
alone. The log level is a process setting (`RAILS_LOG_LEVEL`:
`info`, `warn` or `error`).
