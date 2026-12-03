# AGENTS.md

Rules for anyone, human or coding agent, who changes this repository. Read
`README.md` first for what the application is and `docs/ARCHITECTURE.md` for how
it works.

## Rules that are never broken

1. **No AI or LLM calls in the application.** Scraping, parsing, normalisation,
   change detection and storage are deterministic code. Do not add an LLM SDK,
   an embedding service or an "AI fallback" for hard pages.
2. **Never invent data.** When a value cannot be read reliably, store `null` and
   add an extraction warning (`ProductData#warnings`). A wrong value is worse
   than a missing one.
3. **Prices are decimals.** `BigDecimal` in Ruby, `decimal` columns in
   PostgreSQL, strings in JSON. No `Float`, no `to_f`, anywhere near money.
4. **The full price is not the listed price.** At FNC the price shown on catalog
   cards and product pages is the deposit. Keep full price, deposit, remaining
   balance and instalment plan apart, and never fall back from one to another.
5. **Never invent image URLs.** A derived URL (for example the `original`
   rendition) is stored only after a request confirmed it exists. Store URLs,
   not binaries. Do not add an image proxy.
6. **All outbound HTTP goes through `Http::Client.for_supplier`.** No
   `Net::HTTP`, `open-uri` or bare Faraday in adapters, jobs or controllers.
   The client is what provides the allow-list, SSRF protection, robots.txt
   policy, rate limit, retries and size limit.
7. **Access controls are respected.** 401/403/451, CAPTCHAs and bot challenges
   stop the run and are reported (`blocked`). Do not add retries, header
   spoofing, proxy rotation, headless browsers or anything else to get past a
   refusal. robots.txt is enforced unless the supplier row records an explicit
   permission (`robots_policy: permission_granted`); do not change a supplier's
   policy in code.
8. **No uncontrolled historical import.** The checkpoint moves only after a
   complete scan. Older catalog pages are read only through
   `suppliers:initial_sync` with `PAGES` or `UNTIL`.
9. **Nothing is deleted after one failure.** A product is flagged as delisted
   only after `NOT_FOUND_THRESHOLD` consecutive "not found" answers, and its row
   is kept.
10. **Secrets come from the environment.** No tokens or passwords in the
    repository, in URLs, in logs or in API responses. The API accepts its token
    only in the `Authorization` header.
11. **The admin interface and the feeds require authentication.** Do not add an
    unauthenticated admin route. `/up` is the only public data-free endpoint
    besides the OpenAPI document.
12. **Do not deploy or provision.** Nothing in this repository may create Heroku
    resources or push to a live app without the owner's explicit instruction.

## Layout

| Path | What lives there |
| --- | --- |
| `app/services/http/` | `Client`, `UrlGuard` (SSRF), `RobotsTxt`, `RobotsPolicy`, `Throttle`. The only code that opens connections. |
| `app/services/suppliers/` | `BaseAdapter`, `Registry` and one directory per supplier (`fnc/`: `Adapter`, `CatalogParser`, `ProductParser`, `VariantParser`, `ImageParser`, `PageDocument`). No database access here. |
| `app/services/normalization/` | Pure functions: `Dimensions`, `Scale`, `ReleaseDate`, `Availability`, `Currency`. |
| `app/services/synchronization/` | `Runner`, `CatalogSync`, `ProductSync`, `ProductPersister`, `ChangeDetector`, `ContentState`, `Checkpoint`, `ProductIdentity`, `Lock`, `ManualImport`. Supplier-independent. |
| `app/controllers/api/v1/`, `app/serializers/` | Read-only JSON API. |
| `app/controllers/admin/`, `app/views/admin/` | Admin interface (Turbo, Stimulus, Tailwind). |
| `app/controllers/feeds_controller.rb`, `app/services/feeds/` | RSS and JSON Feed. |
| `lib/tasks/suppliers.rake` | Entry points for Heroku Scheduler and the command line. |
| `docs/` | Architecture, FNC integration, API, OpenAPI, environment, Heroku guide. |
| `spec/fixtures/fnc/` | Recorded, sanitised supplier pages and their auxiliary responses. |

## Commands

```bash
bin/rails db:prepare && bin/rails db:seed    # databases and the FNC supplier row
bin/dev                                       # server + Tailwind watcher
bundle exec rspec                             # whole suite
bundle exec rspec spec/services/suppliers     # one area
bin/rubocop                                   # style (rubocop-rails-omakase)
bin/rails zeitwerk:check                      # autoloading
bin/ci                                        # everything CI runs
```

Run `bundle exec rspec` and `bin/rubocop` before you call a change finished.
Both must be clean.

## Tests

* **No network.** `WebMock.disable_net_connect!` is on; DNS resolution and
  sleeping are replaced in `spec/rails_helper.rb`. A test that needs the live
  supplier is wrong.
* **Fixtures are real pages.** Parser tests run against the recorded pages in
  `spec/fixtures/fnc`, not against hand-written HTML. Hand-written HTML is fine
  only for a narrow mutation of a real page (see `mutated_fnc_html` in
  `spec/support/fnc_helpers.rb`).
* **Sanitise before committing a fixture**:
  `ruby script/sanitize_fixture.rb saved_page.html > spec/fixtures/fnc/<name>.html`,
  then read the result. Storefront tokens, request tokens and personal e-mail
  addresses must be gone.
* **A parser change needs a regression test** that fails without it.
  `spec/services/suppliers/fnc/messmer_regression_spec.rb` is the acceptance
  test for price, specification and gallery extraction; it must keep passing.
* **A failing test that shows wrong application behaviour is a bug report.**
  Fix the application. Do not weaken the assertion to make it pass.
* Jobs use the `:test` queue adapter: specs assert that a job was enqueued and
  call `perform_now` when they need it to run.
* To run several suites side by side, give each its own database:
  `TEST_ENV_NUMBER=_a bundle exec rspec …` uses
  `handsomecake_supplier_feed_test_a` (create it once with
  `TEST_ENV_NUMBER=_a RAILS_ENV=test bin/rails db:prepare`).

## Adding or changing a supplier

1. Read the supplier's terms and robots.txt. If robots.txt disallows crawling,
   stop and ask the owner; only they can record a permission.
2. Create `app/services/suppliers/<slug>/adapter.rb` as a subclass of
   `Suppliers::BaseAdapter`, register it in `Suppliers::Registry`, and add a
   supplier row in `db/seeds.rb` (base URL, `allowed_hosts`, request interval).
3. Keep fetching and parsing apart: `fetch_product_source` returns the raw
   `ProductSource` (it is stored as a snapshot), `parse_product` turns it into
   `ProductData` without any request.
4. Follow the pagination links the catalog page itself contains. Do not build
   page URLs by counting.
5. Use `Normalization::*` for dimensions, scale, dates, availability and money.
   Extend those modules, with tests, instead of parsing such values inside an
   adapter.
6. Record real pages as fixtures, sanitise them and write the parser against
   them. Cover: catalog page with pagination, product identity, full price
   versus deposit, variants, gallery, incomplete data.
7. Nothing outside the adapter directory, the registry and the seed should need
   to change. If it does, the adapter interface is missing something: extend the
   interface rather than adding a supplier-specific branch to the
   synchronisation code.

## Changing the synchronisation

* `CatalogSync` must stay safe to interrupt at any point and must not move the
  checkpoint on an incomplete scan. `spec/services/synchronization/catalog_scan_spec.rb`
  describes the boundary rules; read it before touching them.
* Writes for one product happen in one transaction (`ProductPersister`). A
  failure of one product must not fail the run.
* Every run goes through `Synchronization::Lock` (PostgreSQL advisory lock per
  supplier).
* A change that is not a change must not be recorded: `ContentState` defines
  what counts. `content_changed_at` moves only for meaningful changes.

## Changing the API

* The API is read-only and versioned under `/api/v1`. Additive changes only;
  anything else needs a new version.
* Update `docs/openapi.yaml` and `docs/API.md` in the same change.
  `spec/requests/api/v1/openapi_spec.rb` compares the document with the routes
  and serializers.
* Errors are JSON: `{ "error": { "code", "message", "details" } }`.
* Lists use `Api::CursorPaginator` (keyset pagination). No OFFSET paging.

## Style

* RuboCop (rubocop-rails-omakase) decides formatting.
* Small plain Ruby objects in `app/services`; value objects with `Data.define`.
* Comments say why, not what. Log through `EventLog` (one JSON line per event,
  no secrets, no page bodies).
* New settings go into `FeedSettings` with a safe default and a row in
  `docs/ENVIRONMENT.md`.
* No new infrastructure (Redis, worker dynos, Node.js build) without the owner's
  decision.
