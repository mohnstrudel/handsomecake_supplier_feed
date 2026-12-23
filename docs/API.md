# REST API

Base path: `/api/v1` · machine-readable description: `docs/openapi.yaml`,
served at `GET /api/v1/openapi.json` and `/api/v1/openapi.yaml` (public, no data).

AI clients such as ChatGPT do not use this API and do not need its token: they
read the same data through the MCP endpoint with OAuth, see [`MCP.md`](MCP.md).

```bash
export FEED_URL=https://your-app.herokuapp.com
export API_TOKEN=...        # the value of the API_TOKEN config var
```

## Authentication

Send the token in the `Authorization` header. Tokens in the URL are rejected.

```bash
curl -sS -H "Authorization: Bearer $API_TOKEN" "$FEED_URL/api/v1/suppliers"
```

## Endpoints

| Method and path | Purpose |
| --- | --- |
| `GET /api/v1/suppliers` | Suppliers and their checkpoint |
| `GET /api/v1/products` | Products, newest first (`published_at`) |
| `GET /api/v1/products/latest` | Same, default limit 20; use with `since` |
| `GET /api/v1/products/updated` | Products ordered by last meaningful change |
| `GET /api/v1/products/:id` | One product (`:id` numeric or `fnc:21577`) |
| `GET /api/v1/products/:id/changes` | Change history |
| `GET /api/v1/sync_runs` | Synchronisation runs |
| `GET /api/v1/sync_runs/latest` | Most recent run |
| `GET /feed.json`, `GET /feed.xml` | JSON Feed 1.1 / RSS 2.0 of new products |
| `GET /up` | Health check (public) |

## Parameters

| Parameter | Applies to | Meaning |
| --- | --- | --- |
| `supplier` | lists, feeds | Supplier slug, e.g. `fnc` |
| `since` | products, latest, changes | Published (`published_at`), or detected, at or after this UTC ISO 8601 time |
| `updated_since` | products, updated | Content changed at or after this time |
| `availability` | product lists | `preorder`, `in_stock`, `out_of_stock`, `discontinued`, `unknown` (comma-separated) |
| `studio`, `franchise` | product lists | Exact match, case-insensitive |
| `extraction_status` | products | `pending`, `complete`, `partial`, `failed` (comma-separated) |
| `q` | products | Search in title, studio, character, franchise |
| `view` | products | `compact`, `standard` (default), `full`; `compact=true` also works |
| `limit` | lists | Page size, default 25 (latest: 20), maximum 100 |
| `cursor` | lists | `meta.next_cursor` of the previous page |

Only products whose details have been extracted are listed, unless
`extraction_status` asks for `pending` or `failed`. A listing that includes
those (alone or together with `complete`/`partial`) is ordered by
`first_seen_at`, because such products have no `published_at`; `meta.order`
always states the ordering in use, and `since` filters on that same column.

`first_picture_at` is when the listing's first picture was uploaded, read
from the picture's address; `null` where no address says it. It is not a
publication date: the supplier states none. `published_at` is when the feed
first published the product. The one exception is a listing that was already
old when the feed first saw it, its first picture uploaded more than 7 days
earlier: it gets `first_picture_at` as its `published_at`. It stands at its
place in time in the lists and the feeds, and neither `latest` nor `since`
delivers it as new. `/products/updated` delivers it once, with
`content_changed_at` at the time it was read. A `published_at` that is set
never changes.

A timestamp without a zone (`2026-12-01T00:00:00`) or a bare date
(`2026-12-01`) is read as UTC.

## Examples

New products since the last check, in the compact form intended for AI
automations:

```bash
curl -sS -H "Authorization: Bearer $API_TOKEN" \
  "$FEED_URL/api/v1/products/latest?supplier=fnc&since=2026-12-01T00:00:00Z&view=compact"
```

```json
{
  "data": [
    {
      "id": 1,
      "supplier": "fnc",
      "external_id": "21577",
      "title": "【PRE-ORDER】Singularity Studio Messmer with LED",
      "studio": "Singularity Studio",
      "character": "Messmer",
      "franchise": "Elden Ring",
      "scale": "1:6",
      "availability": "preorder",
      "release_date_raw": "Q3 2027",
      "release_date": "2027-09-30",
      "edition_size": 30,
      "dimensions_cm": { "height": 68, "width": 59, "depth": 42 },
      "variants": [
        { "name": "Default", "full_price": "609.00", "deposit_price": "209.00", "currency": "USD" }
      ],
      "features": ["LED"],
      "images": [
        "https://cdn11.bigcommerce.com/s-5s1ah0hhi7/images/stencil/original/products/21577/455643/_2026-11-30_215318_647__64857.1796046991.jpg?c=2"
      ],
      "source_url": "https://www.fanaticanimestore.com/pre-order-singularity-studio-messmer-with-led/",
      "extraction_warnings": [],
      "first_picture_at": "2026-11-30T13:56:14Z",
      "published_at": "2026-12-03T17:55:28Z",
      "content_changed_at": "2026-12-03T17:55:28Z"
    }
  ],
  "meta": { "next_cursor": null, "has_more": false, "limit": 20, "count": 1, "order": "published_at desc, id desc" }
}
```

(The example shows one of five images.)

Walk through all pages:

```bash
curl -sS -H "Authorization: Bearer $API_TOKEN" "$FEED_URL/api/v1/products?limit=50"
# take meta.next_cursor from the response, then:
curl -sS -H "Authorization: Bearer $API_TOKEN" "$FEED_URL/api/v1/products?limit=50&cursor=<next_cursor>"
```

Filters:

```bash
curl -sS -H "Authorization: Bearer $API_TOKEN" "$FEED_URL/api/v1/products?availability=preorder&studio=Singularity%20Studio"
curl -sS -H "Authorization: Bearer $API_TOKEN" "$FEED_URL/api/v1/products?franchise=Elden%20Ring&view=compact"
curl -sS -H "Authorization: Bearer $API_TOKEN" "$FEED_URL/api/v1/products?extraction_status=partial,failed"
```

One product with everything, including original source values and price provenance:

```bash
curl -sS -H "Authorization: Bearer $API_TOKEN" "$FEED_URL/api/v1/products/fnc:21577?view=full"
```

What changed since yesterday (each product carries `changes_since`):

```bash
curl -sS -H "Authorization: Bearer $API_TOKEN" \
  "$FEED_URL/api/v1/products/updated?updated_since=2026-12-02T00:00:00Z&view=compact"
curl -sS -H "Authorization: Bearer $API_TOKEN" "$FEED_URL/api/v1/products/1/changes?change_type=price_change"
```

Is the feed healthy?

```bash
curl -sS -H "Authorization: Bearer $API_TOKEN" "$FEED_URL/api/v1/sync_runs/latest?supplier=fnc"
curl -sS -H "Authorization: Bearer $API_TOKEN" "$FEED_URL/api/v1/sync_runs?status=failed,blocked,partial"
curl -sS "$FEED_URL/up"
```

Feeds:

```bash
curl -sS -H "Authorization: Bearer $API_TOKEN" "$FEED_URL/feed.json?supplier=fnc"
curl -sS -H "Authorization: Bearer $API_TOKEN" "$FEED_URL/feed.xml?supplier=fnc"
```

## Conventions

* **Money** is a decimal string (`"609.00"`) or `null`. `full_price` is the
  complete purchase price; `deposit_price` is only the pre-order deposit.
* **Missing data is `null`**, never guessed. `extraction_warnings` says why
  (`full_price_unknown`, `original_image_unverified`, `price_list_mapping_ambiguous`, …).
  `extraction_status` is `partial` when critical data is missing.
* **Timestamps** are UTC ISO 8601. `release_date` is the last day of the stated
  period; `release_date_raw` and `release_date_precision` tell the full story.
* **`images`** are in gallery order; the first is the primary image.
* **Pagination** is keyset-based and stable: new products appearing while you
  page do not shift or duplicate results.

## Errors

```json
{ "error": { "code": "invalid_parameter", "message": "availability must be one of: preorder, in_stock, out_of_stock, discontinued, unknown", "details": { "parameter": "availability" } } }
```

| HTTP | `code` | Meaning |
| --- | --- | --- |
| 400 | `invalid_parameter`, `invalid_cursor` | Bad parameter value |
| 400 | `token_in_url` | A token was passed in the query string |
| 401 | `unauthorized` | Missing or wrong Bearer token |
| 404 | `not_found` | Unknown resource or endpoint |
| 429 | `rate_limited` | More than 600 requests per minute from one address (feeds and the OpenAPI document: 120) |
| 503 | `api_not_configured` | No `API_TOKEN` set on the server |

## Using it from ChatGPT

Create a custom GPT action (or any OpenAPI client) from
`$FEED_URL/api/v1/openapi.json`, authentication type **API key → Bearer**, and
paste the token. The `view=compact` responses are designed for this use.
