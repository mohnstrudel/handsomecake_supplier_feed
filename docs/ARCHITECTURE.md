# Architecture

HandsomeCake Supplier Feed is a single Rails application (a "majestic monolith")
backed by PostgreSQL. It has no Redis, no separate worker dynos, no JavaScript
build step and **no AI/LLM dependency**: every value it stores was produced by
deterministic parsing code that can be re-run and tested.

```
                Heroku Scheduler (one-off dyno, hourly)        Admin / API consumers
                         │  bin/rails suppliers:sync                    │
                         ▼                                              ▼
┌──────────────────────────────────────────────┐      ┌──────────────────────────────┐
│ Synchronization::Runner  (advisory lock,     │      │ Puma web dyno                │
│   SyncRun record, time budget)               │      │  /api/v1/*   Bearer token    │
│  ├─ CatalogSync   newest-first scan,         │      │  /feed.xml|json              │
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
│  VariantParser · ImageParser · PageDocument  │      │ product_snapshots,           │
└───────────────┬──────────────────────────────┘      │ http_throttles, admin_*      │
                │ Http::Client (the only way out)      └──────────────────────────────┘
                ▼
   UrlGuard → RobotsPolicy → Throttle → request → classify/retry
```

## Layers

| Layer | Location | Responsibility |
| --- | --- | --- |
| HTTP | `app/services/http/` | The only code that opens network connections. SSRF guard, robots.txt policy, per-host rate limit, timeouts, retries, size limit. |
| Supplier adapters | `app/services/suppliers/` | Everything supplier-specific. Turn pages into plain value objects (`CatalogPage`, `ProductData`, …). No database access. |
| Normalisation | `app/services/normalization/` | Pure functions: dimensions, scale, release date, availability, currency. |
| Synchronisation | `app/services/synchronization/` | Supplier-independent orchestration: scanning, checkpoints, identity, persistence, change detection, locking. |
| Delivery | `app/controllers/api/v1`, `app/serializers`, `app/services/feeds`, `app/controllers/admin` | Read-only JSON API, feeds and the admin interface. |

Adding a supplier touches only the adapter layer (see `AGENTS.md`).

## The adapter interface

`Suppliers::BaseAdapter` (`app/services/suppliers/base_adapter.rb`):

| Method | Purpose |
| --- | --- |
| `self.canonical_product_url(supplier, url)` | Canonical product URL or `nil`. Used for identity and to validate manually entered URLs. |
| `catalog_start_url`, `discover_products(page_url)`, `parse_catalog_page(body, url:)` | Product discovery: one catalog page → `CatalogPage` with entries and the *page's own* next link. |
| `fetch_product_source(url, previous:)` | Fetch the page and any auxiliary responses → `ProductSource` (raw, storable). |
| `parse_product(source)` | Deterministic: `ProductSource` → `ProductData`. No network. |
| `extract_external_id`, `extract_variants`, `extract_prices`, `extract_images`, `detect_availability`, `normalize` | Narrow accessors over the same parsing code. |

Fetching and parsing are deliberately separate. The fetched `ProductSource` is
stored (gzip) in `product_snapshots`, so the admin action **Re-run parser**
re-parses without contacting the supplier, and parser fixes can be verified
against exactly what the supplier served.

## Synchronisation

### Two phases

1. **Catalog scan** (`CatalogSync`) walks the newest-first catalog and creates a
   *pending stub* for every unknown product. It never fetches product pages.
2. **Detail phase** (`Runner#fetch_details` → `ProductSync`) fetches product
   pages for: requested refetches, pending stubs (newest first) and failed
   products whose back-off has elapsed (1 h, 2 h, 4 h, …), up to
   `SYNC_DETAIL_LIMIT` products and `SYNC_MAX_RUNTIME_SECONDS`.

Known products are **not** refetched by the incremental sync unless their
catalog card (title or listed price) changes. `suppliers:refresh_existing`
re-checks a rotating batch of existing products.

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
very first sync of a supplier scans `SYNC_INITIAL_PAGES` (1) page.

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
| `published_at` | details extracted for the first time | `/products`, `/products/latest`, `since`, feeds |
| `content_changed_at` | last *meaningful* change | `/products/updated`, `updated_since` |
| `last_scraped_at` | last successful fetch (changed or not) | refresh rotation |

A re-scrape that finds nothing new changes only `last_scraped_at`.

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
| Product page 404/410 | Counted. Only after `NOT_FOUND_THRESHOLD` (3) consecutive answers on separate attempts is the product flagged `delisted_at` / `discontinued`. Nothing is ever deleted; it is relisted automatically if it returns. |
| Empty or malformed catalog | Scan fails, checkpoint untouched, no product is delisted. |

## Outbound request safety

`Http::Client.for_supplier` is the only constructor adapters use.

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
* Images are stored as URLs only. There is no image proxy.

## Security of the delivery side

* **API and feeds**: Bearer token from `API_TOKEN` / `API_TOKENS`, compared in
  constant time, accepted only in the `Authorization` header (a token in the URL
  is rejected with `token_in_url`). Without a configured token the API answers
  503 instead of being open. `authorization` is filtered from logs.
* **Admin**: `has_secure_password` (bcrypt, min. 12 characters), database-backed
  sessions (`admin_sessions`) referenced by a signed, HttpOnly, SameSite=Lax,
  Secure cookie; login is rate-limited; CSRF protection; strict Content
  Security Policy; `Cache-Control: no-store`.
* `/up` is public and reveals nothing.

## Background work without a worker

Admin actions (re-fetch, manual import, "sync now") use Active Job's in-process
`:async` adapter. The intent is persisted first (`products.refetch_requested_at`),
so if the web dyno restarts before the job runs, the next scheduled sync picks
the product up.

## Logging

Production logs are one JSON object per line on STDOUT (`JsonLogFormatter`,
Lograge for requests). Domain events use `EventLog` with an `event` key, e.g.
`sync.started`, `catalog.page`, `catalog.scanned`, `catalog.incomplete`,
`catalog.beyond_coverage`, `product.synced`, `product.failed`,
`product.not_found`, `sync.refused`, `sync.skipped`, `sync.interrupted`,
`sync.finished`, `http.request`, `http.retry`, `robots.refreshed`.
