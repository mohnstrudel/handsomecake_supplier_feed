# MCP endpoint

AI clients such as ChatGPT read the feed through a
[Model Context Protocol](https://modelcontextprotocol.io) server that is part of
this application: `https://<app-host>/mcp`. The endpoint is **read-only** and
protected by OAuth 2.1. The client never sees the REST token (`API_TOKEN`), and
no token appears in a chat, a task prompt, a URL or a tool argument.

The application still calls no AI or LLM API. The MCP endpoint is another way
to *read* the deterministic data; the model runs at the client.

Every secret in this document is a placeholder (`<…>`).

## At a glance

| | |
| --- | --- |
| MCP server URL | `https://<app-host>/mcp` |
| Transport | Streamable HTTP, stateless: one JSON-RPC request per `POST`, one JSON answer. No session, no open stream. |
| Authentication | OAuth 2.1 authorization code flow with PKCE (S256), refresh tokens. Scope `feed:read`. |
| Who may authorise | A signed-in administrator, on a consent page of this application. |
| Client registration | By an administrator under **Admin → Connected apps**. No public or dynamic registration. |
| Tools | `list_product_changes`, `get_product`, `get_sync_status`. All read-only. |
| Infrastructure | The existing web dyno and PostgreSQL. No Redis, no worker, no Node.js. |

## Tools

All three tools are annotated `readOnlyHint: true`, `destructiveHint: false`,
`idempotentHint: true`, `openWorldHint: false`, declare an input and an output
schema, and return their data twice: as `structuredContent` and as the same
JSON in a text block (for clients that read only text). Money is a decimal
string (`"609.00"`), never a float. A `null` means the supplier did not state
the value; nothing is filled in.

### `list_product_changes`

The delta feed: products that were published for the first time or whose
content changed, oldest change first.

| Argument | Type | Meaning |
| --- | --- | --- |
| `cursor` | string | The `next_cursor` of the previous call, unchanged. |
| `since` | ISO 8601 timestamp | Only for a first call without a cursor: products published or changed at or after that time. |
| `supplier` | string | Supplier slug, e.g. `fnc`. Omit for all suppliers. |
| `limit` | integer 1–100 | Products per call. Default 25. |

Without `cursor` and `since` the listing starts with the oldest product.
`cursor` and `since` together are refused.

```json
{
  "products": [
    {
      "id": 1,
      "supplier": "fnc",
      "external_id": "21577",
      "title": "【PRE-ORDER】Singularity Studio Messmer with LED",
      "source_url": "https://www.fanaticanimestore.com/pre-order-singularity-studio-messmer-with-led/",
      "availability": "preorder",
      "extraction_status": "complete",
      "needs_review": false,
      "delisted_at": null,
      "first_picture_at": "2026-11-30T13:56:14Z",
      "published_at": "2026-12-03T17:55:28Z",
      "content_changed_at": "2026-12-03T17:55:28Z",
      "variant_count": 1,
      "image_count": 5,
      "min_full_price": "609.00",
      "max_full_price": "609.00",
      "currency": "USD",
      "change_types": ["created"]
    }
  ],
  "count": 1,
  "has_more": false,
  "next_cursor": "<opaque cursor>",
  "limit": 25,
  "order": "content_changed_at asc, id asc",
  "changes_until": "2026-12-03T20:57:32Z"
}
```

How the delta works:

* **The cursor is the bookmark.** `next_cursor` is returned on *every* call,
  also on the last page and when nothing changed. A consumer stores it and
  passes it back; it never has to compute a timestamp of its own. While
  `has_more` is `true`, call again right away with the cursor.
* **Order** is `products.content_changed_at` ascending, then `id`. That column
  is set when a product is first published and moves only for a *meaningful*
  change (price, availability, release date, variants, gallery, attributes,
  delisting or relisting). A re-scrape that finds nothing new does not move it.
  Products that share a timestamp are neither skipped nor repeated across
  pages (keyset pagination on timestamp and id).
* **A product that changes again appears again**, behind the cursor.
  `change_types` lists what was recorded for it after the cursor's position
  (`created`, `price_change`, `availability_change`, `release_date_change`,
  `variant_added`, `variant_removed`, `gallery_change`, `attribute_change`,
  `source_url_change`, `delisted`, `relisted`).
* **Only published products are listed.** A product that was discovered but
  whose details are not extracted yet (`pending`) or whose extraction failed is
  not in the listing; it appears, as `created`, once it is extracted.
  `partial` products (extracted with warnings) are listed with
  `needs_review: true`. Delisted products stay listed with `delisted_at` set.
* **An older listing is delivered once, too.** A listing whose first picture
  was uploaded more than 7 days before the feed first saw it is not new at the
  supplier, but a consumer that mirrors the catalogue must learn that it
  exists. It appears as `created`, and its `published_at` is then the same as
  its `first_picture_at`, days or years before its `content_changed_at`. A
  prompt that announces new products can leave out an entry whose
  `published_at` lies that far back. `first_picture_at` is when the first
  picture was uploaded, read from its address, and `null` where no address
  says it; it is no publication date, the supplier states none. The date alone
  never makes a product appear.
* **Settle time.** Changes younger than `MCP_CHANGE_SETTLE_SECONDS` (default 5)
  are held back until the next call. A transaction stamps the change time a
  moment before it commits; without the delay a row could become visible
  *behind* a cursor that was already handed out and would never be delivered.
  `changes_until` tells the consumer up to which moment the answer is complete.

### `get_product`

| Argument | Type | Meaning |
| --- | --- | --- |
| `id` | integer | The feed's product id, as returned by `list_product_changes`. Required. |

Returns `{ "product": …, "recent_changes": […] }`. `product` is exactly the
`full` view of the REST API (`Api::V1::ProductSerializer`, see
[`API.md`](API.md)): title, studio, character, franchise, scale, material,
availability, release date (raw and normalised), edition size, dimensions,
description, `variants` (with `full_price`, `deposit_price`,
`remaining_balance`, `installment_plan`, `currency`), `images`, extraction
status and warnings, the timestamps and the supplier's raw `source_values`.
`recent_changes` are the ten newest entries of the product's change history.

Images are the supplier's own CDN URLs in gallery order (`position`, `primary`)
with `verification_status`. The application stores no image binaries and has no
image proxy, and a URL is never invented. Width and height are `null` (images
are verified with a `HEAD` request and never downloaded).

An unknown id is answered with a tool error (`isError: true`) whose text tells
the model to use an id from `list_product_changes`.

### `get_sync_status`

| Argument | Type | Meaning |
| --- | --- | --- |
| `supplier` | string | Supplier slug. Omit for all suppliers. |

Per supplier: `last_successful_sync_at`, `last_content_change_at`, the latest
run that was not skipped (mode, trigger, status, start and end, counters) and
product counts (`published`, `pending`, `failed`, `needs_review`, `delisted`).
It lets a consumer judge whether the feed is fresh before relying on the delta.
It reports only: no tool can start a synchronisation.

## What a read can and cannot do

A tool call runs `SELECT` statements. It does not start a scrape, does not
enqueue a job, does not contact a supplier and does not touch products,
synchronisation runs, the checkpoint or the import status
(`spec/requests/mcp/read_only_spec.rb` asserts this table by table).

The only rows an MCP request writes are OAuth bookkeeping:
`oauth_access_tokens.last_used_at` (at most once a minute, shown under
"Connected apps") and the retirement of a replaced refresh token.

The consumer's own bookkeeping, i.e. which products it has already turned into
drafts, lives with the consumer (its cursor), not in this application. The
application needs no Shopify or Gmail credentials for this.

## How a request is served

```
ChatGPT ──POST /mcp, Authorization: Bearer <access token>──▶ McpController
            │  MCP::Server::Transports::StreamableHTTPTransport (official `mcp` gem)
            │    ├─ Origin check, protocol version, JSON-RPC
            │    ├─ FeedMcp::TokenVerifier ──▶ oauth_access_tokens (digest lookup)
            │    └─ FeedMcp::Server ──▶ FeedMcp::Tools::*
            │                              ├─ Api::ProductQuery, Api::CursorPaginator
            │                              └─ Api::V1::ProductSerializer, SyncRunSerializer
            ▼
        PostgreSQL (read)
```

* The tools call the same query object, paginator and serializers as the REST
  API. There is no HTTP call from the application to its own API and the REST
  token is not involved.
* The transport runs in stateless mode with JSON responses
  (`stateless: true`, `enable_json_response: true`): nothing is kept in memory
  between requests, so one web dyno with three Puma threads is enough and a
  dyno restart loses nothing. `GET /mcp` (the optional event stream) is
  answered with 405.
* Protocol revisions: the handshake revisions 2025-03-26, 2025-06-18 and
  2025-11-25 (`initialize` → `tools/list` → `tools/call`) and the stateless
  2026-07-28 revision (`server/discover`, per-request `_meta`) are covered by
  specs. The SDK negotiates the version.
* The server advertises tools only: no prompts, no resources, no sampling.
* Issuer and resource URL are derived from the request
  (`request.base_url`); no hostname is hard-coded. Production restricts the
  accepted hostnames with `APP_HOST`.
* Requests with an `Origin` header are accepted only from the application's
  own origin and the origins in `MCP_ALLOWED_ORIGINS` (default
  `https://chatgpt.com`). Server-to-server requests carry no `Origin` and are
  not affected.

## Authorization

The application is its own small OAuth 2.1 authorization server
([Doorkeeper](https://github.com/doorkeeper-gem/doorkeeper)). It is separate
from the REST token: an OAuth access token is refused by `/api/v1`, and
`API_TOKEN` is refused by `/mcp`.

| Endpoint | Purpose | Public? |
| --- | --- | --- |
| `GET /.well-known/oauth-protected-resource/mcp` | Protected resource metadata (RFC 9728): names the authorization server and the scope. | yes, no feed data |
| `GET /.well-known/oauth-authorization-server` | Authorization server metadata (RFC 8414). | yes, no feed data |
| `GET /oauth/authorize` | Consent page. | signed-in administrator only |
| `POST /oauth/authorize`, `DELETE /oauth/authorize` | Allow / deny. | signed-in administrator, CSRF-protected |
| `POST /oauth/token` | Code exchange and refresh. | client credentials + code or refresh token |
| `POST /oauth/revoke` | Token revocation (RFC 7009). | client credentials |
| `POST /mcp` | The MCP endpoint. | access token with `feed:read` |

The flow:

1. The client calls `/mcp` without a token and receives `401` with
   `WWW-Authenticate: Bearer … resource_metadata="https://<app-host>/.well-known/oauth-protected-resource/mcp"`.
2. It reads the two metadata documents and sends the browser to
   `/oauth/authorize` with its client ID, redirect URI, a PKCE challenge
   (S256), the scope and `resource=https://<app-host>/mcp`.
3. The administrator signs in to the admin interface (if not already) and sees
   the consent page: which app, what it can and cannot do, where the browser
   returns to. **Consent is asked every time**; a link alone never yields a code.
4. "Allow access" redirects to the client with a single-use code (valid 5
   minutes). The client exchanges it at `/oauth/token` together with its PKCE
   verifier (and its client secret) for an access token and a refresh token.
5. The client calls `/mcp` with `Authorization: Bearer <access token>` and
   refreshes the token when it expires.

What is enforced:

* **Only registered clients.** A client exists only after an administrator
  registered it under "Connected apps". There is no dynamic client
  registration, no client ID metadata document support and no
  `/oauth/applications` interface. Registering a client grants nothing by
  itself, and **public registration cannot grant feed access**: a token only
  ever comes out of a consent an administrator gave.
* **Redirect allow-list.** A redirect URI must be an `https` URL without
  credentials or fragment on a host listed in `OAUTH_REDIRECT_HOSTS` (default
  `chatgpt.com`) *and* must equal a URI registered for the client. Both are
  checked when the client is saved and again on every authorization request, so
  removing a host from the setting takes effect at once. A request that fails
  these checks is answered with an error page; the browser is not redirected.
* **PKCE S256 for every client**, confidential ones included; `plain` is refused.
* **One grant type**: authorization code (plus refresh). No implicit flow, no
  client credentials, no password grant, no token introspection.
* **Scopes**: `feed:read` grants access. `offline_access` may be requested
  (clients use it to ask for a refresh token) and grants nothing by itself.
  Unknown scopes are refused. `/mcp` answers a token without `feed:read` with
  `403 insufficient_scope`.
* **Resource indicator (RFC 8707)**: a `resource` parameter that names anything
  but this MCP endpoint is refused (`invalid_target`).
* **Rate limits** per client address and web process: `/mcp` 300/min,
  `/oauth/authorize` 30/min, `/oauth/token` and `/oauth/revoke` 60/min,
  discovery documents 120/min.

Not implemented, deliberately: the `iss` authorization response parameter
(RFC 9207; it is therefore not advertised), dynamic client registration, client
ID metadata documents, OpenID Connect.

### Tokens

| | Lifetime | Storage |
| --- | --- | --- |
| Authorization code | 5 minutes, single use, bound to the PKCE challenge and the redirect URI | SHA-256 digest |
| Access token | 1 hour | SHA-256 digest |
| Refresh token | no expiry by age; replaced on every use | SHA-256 digest |
| Client secret | until the app is removed | SHA-256 digest; shown once at registration |

Tokens are opaque random strings; every MCP request looks its token up in the
database, so a revoked token stops working with the next request.

Refresh tokens do not expire by age so that an unattended daily task keeps
working. Each refresh returns a new access token *and* a new refresh token. The
replaced refresh token stays usable until the client has used the new access
token once (or refreshed again); this covers a response that got lost on the
way. After that the old one is dead.

### When access ends

| Event | Effect |
| --- | --- |
| **Connected apps → Revoke access** | All codes and tokens of the app are revoked at once. The app stays registered and can ask for access again. |
| **Connected apps → Remove** | The client and all its codes and tokens are deleted. |
| The authorising administrator **changes their password** | All access that administrator granted is revoked. This includes `bin/rails admin:create` for an existing user, also with an unchanged password. |
| The authorising administrator **is deleted** | Their grants and tokens are deleted with them. |
| A host is removed from `OAUTH_REDIRECT_HOSTS` | New authorizations for redirect URIs on that host are refused. Existing tokens keep working until revoked. |
| Deployments, dyno restarts | No effect. (`db:seed` in the release phase does not reset an existing administrator's password.) |
| Rotating `API_TOKEN` or `SECRET_KEY_BASE` | No effect on OAuth tokens. (A new `SECRET_KEY_BASE` signs administrators out of the admin interface.) |

Signing out of the admin interface does not end an app's access; use "Revoke
access".

### Logs

Tokens, authorization codes, PKCE values, client secrets and the
`Authorization` header never reach the logs: the parameters `code`, `state`,
`code_verifier`, `code_challenge`, `client_secret`, `token`, `refresh_token`
are filtered, also inside the "redirected to" location of the consent step.
Tool results and error messages contain no credentials. Events:
`mcp.tool_call` (tool, outcome, duration, client ID), `mcp.error`,
`oauth.client_created`, `oauth.client_updated`, `oauth.access_revoked`,
`oauth.client_deleted`.

## Settings

| Variable | Default | Purpose |
| --- | --- | --- |
| `OAUTH_REDIRECT_HOSTS` | `chatgpt.com` | Comma-separated hosts an OAuth redirect URI may point to. An owner switch: on the settings page only an administrator marked as owner changes it, on a confirmation page with the password that names each host added and the connected apps that lose theirs. |
| `MCP_ALLOWED_ORIGINS` | `https://chatgpt.com` | Comma-separated browser origins that may call `/mcp` besides the application's own. An owner switch, like `OAUTH_REDIRECT_HOSTS`. |
| `MCP_CHANGE_SETTLE_SECONDS` | `5` | Age a change must have before `list_product_changes` delivers it. |

The defaults suit ChatGPT; nothing has to be set. `APP_HOST` should be set in
production (see [`HEROKU_DEPLOYMENT.md`](HEROKU_DEPLOYMENT.md)): it limits the
hostnames from which issuer and resource URL can be derived. There is no new
secret to configure: client secrets are created in the admin interface.

## Setting it up

### 1. Heroku

1. Merge and deploy as usual. The release phase runs the migration that
   creates `oauth_applications`, `oauth_access_grants` and
   `oauth_access_tokens`. No add-on and no config var is required.
2. Check that the endpoint is there and closed (no credentials involved):

   ```bash
   curl -sS https://<app-host>/.well-known/oauth-protected-resource/mcp
   curl -sS https://<app-host>/.well-known/oauth-authorization-server
   curl -sS -i -X POST https://<app-host>/mcp -H 'Content-Type: application/json' \
     -H 'Accept: application/json, text/event-stream' \
     -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'      # → 401 with WWW-Authenticate
   ```

   Both documents must show `https://<app-host>` as issuer and
   `https://<app-host>/mcp` as resource, with the hostname you will enter in
   ChatGPT.

### 2. Register ChatGPT as a connected app

1. In ChatGPT, start adding a custom MCP server (connector) with the URL
   `https://<app-host>/mcp` and authentication **OAuth**. If the dialog shows a
   callback / redirect URL, copy it.
2. In the admin interface open **Connected apps → Register an app**. Name:
   `ChatGPT`. Redirect URI: the callback URL from ChatGPT, copied exactly.
   Client type: "With client secret" if ChatGPT's dialog has a field for a
   client secret, otherwise "Public client".
3. The next page shows the **client ID** and, once, the **client secret**.
   Enter them in ChatGPT's dialog (its fields for a user-provided OAuth client).
   Do not paste them anywhere else.

If ChatGPT does not show its callback URL beforehand: register the app with
`https://chatgpt.com/connector/oauth/pending` as a provisional redirect URI,
continue, and when the consent step answers "The app could not be connected",
the page shows the callback URL ChatGPT actually used. Enter it under
**Connected apps → Edit** and start the connection again in ChatGPT. At the
time of writing OpenAI documents the form
`https://chatgpt.com/connector/oauth/<callback id>`.

### 3. Connect

1. Start the connection in ChatGPT. The browser opens this application: sign in
   as administrator if asked, check the app name and the return address on the
   consent page, and choose **Allow access**.
2. ChatGPT now lists the three tools. Under **Connected apps** the app shows
   "connected", who authorised it and when it was last used.

### 4. Smoke test

In a ChatGPT conversation with the connector enabled:

1. "Call `get_sync_status`." Expect the supplier `fnc` with a recent
   `last_successful_sync_at`.
2. "Call `get_product` with id 3." Expect one product with title, variants with
   `full_price` / `deposit_price` as decimal strings and images in gallery
   order. Compare with **Admin → Products → #3** or
   `GET /api/v1/products/3?view=full`: the values must be identical.
3. "Call `list_product_changes` with limit 3." Expect three entries,
   `has_more: true` and a `next_cursor`. "Call it again with that cursor":
   expect the next three, none repeated.
4. Under **Admin → Synchronisation** nothing new may have started, and
   **Connected apps** shows a fresh "last used".

### 5. Using it in a scheduled task

The complete working rules for an AI client are in the
[README](../README.md#working-rules-for-chatgpt-and-other-ai-clients). The text
below is their short form for a task prompt (it contains no secret; the
connector carries the authorization):

> Lies neue und geänderte Produkte ausschließlich über den Connector
> „HandsomeCake Supplier Feed“.
> 1. Rufe `get_sync_status` auf. Liegt `last_successful_sync_at` mehr als
>    24 Stunden zurück, erwähne das im Bericht und fahre trotzdem fort.
> 2. Rufe `list_product_changes` auf: beim allerersten Lauf mit
>    `since` = <Startzeitpunkt, z. B. 2026-12-01T00:00:00Z>, bei jedem weiteren
>    Lauf mit `cursor` = dem zuletzt gespeicherten `next_cursor`. Solange
>    `has_more` true ist, rufe sofort erneut mit dem neuen `next_cursor` auf.
> 3. Rufe für jedes gelistete Produkt `get_product` mit dessen `id` auf und
>    verwende ausschließlich die gelieferten Werte. `null` bedeutet „vom
>    Lieferanten nicht angegeben“: nichts schätzen, nichts ergänzen. Preise sind
>    Dezimal-Strings in der angegebenen Währung; `full_price` ist der
>    Gesamtpreis, `deposit_price` nur die Anzahlung.
> 4. Verwende Bilder in der gelieferten Reihenfolge (`position`) und nur die
>    gelieferten URLs.
> 5. Merke dir am Ende den letzten `next_cursor` für den nächsten Lauf und nenne
>    ihn im Bericht. Wurde nichts geliefert, bleibt der Cursor gültig.
> 6. Diese Tools lesen nur. Starte keinen Scrape und rufe keine andere
>    Feed-Schnittstelle auf.

Where the task keeps the cursor between runs (its memory, a note, the previous
report) is the task's concern. A lost cursor is harmless: start again with
`since`; products are then delivered again and the consumer has to recognise
those it already processed, by `id` or by `supplier` + `external_id`.

## Troubleshooting

| Symptom | Cause and remedy |
| --- | --- |
| Consent page: "The app could not be connected … redirect URI …" | The callback URL the app uses is not the one registered. The page shows the URL that was requested; if it is the one the app displays, enter it under Connected apps → Edit. |
| "The redirect URI is not on a host this server allows." | The host is not in `OAUTH_REDIRECT_HOSTS`. |
| "A code_challenge is required" | The client did not send PKCE. This server accepts no flow without it. |
| "The requested resource is not served by this authorization server." | The client asked for a token for another URL. Use exactly `https://<app-host>/mcp`, the hostname the metadata documents show. |
| Token endpoint answers `invalid_client` | Wrong client ID or secret, or a secret entered for an app registered as public client (or the reverse). Remove the app, register it again and enter the new values. |
| `/mcp` answers 401 after it worked | Access was revoked, the authorising administrator changed their password, or the client lost its refresh token. Reconnect in the app. |
| `/mcp` answers 403 `insufficient_scope` | The token lacks `feed:read`. Reconnect. |
| `/mcp` answers 403 to a browser-based client | Its `Origin` is not in `MCP_ALLOWED_ORIGINS`. |
| `list_product_changes` is empty although products exist | They are still `pending` (see `get_sync_status`), younger than the settle time, or the cursor is already behind them. |
| 429 | A rate limit. Wait a minute. |
| 422 "The change you wanted was rejected" when registering or editing an app | The browser sent the form without a usable `Origin` header, so request forgery protection refused it. The admin layout's referrer policy must be `same-origin` (under `no-referrer` browsers send `Origin: null` with a form they post themselves). A privacy extension that strips the header has the same effect. |

## What was tested, and what was not

Tested locally by the RSpec suite, without network access:

* the complete OAuth flow through the real endpoints: discovery documents,
  consent as a signed-in administrator, code exchange with PKCE, refresh with
  rotation, revocation;
* refusals: no session, missing or forged CSRF token, unknown client,
  unregistered or disallowed redirect URI, missing or `plain` PKCE, unknown
  scope, wrong resource, implicit flow, replayed code, wrong verifier, wrong or
  missing client secret, expired or revoked token, token without the feed scope;
* the MCP protocol through `POST /mcp`: handshake revisions and the stateless
  revision, `tools/list` with schemas and annotations, `tools/call`, tool
  errors, malformed JSON, foreign `Origin`;
* the delta: identical timestamps, cursor on the last and on an empty page,
  resume after a new change, changes inside the settle time, partial and
  delisted products, supplier filter, `since`;
* read-only behaviour: no job enqueued, no outbound request, feed tables
  unchanged;
* separation of REST token and OAuth token; no credentials in the logs;
* access ending on revoke, removal, password change and deletion of the
  administrator.

Also run once by hand, on a developer machine, against the application in
production mode (release command on an empty database, Puma, real HTTP
requests, CSRF protection on): registering the app in the admin interface,
sign-in → consent → code → tokens → `initialize`, `tools/list` and all three
tools → refresh → "Revoke access", followed by a search of the server log for
every credential that had been in play (none was found). That run used a
script, not a browser, and sent no `Origin` header.

Not tested, because it needs the real client:

* how ChatGPT's dialog accepts a pre-registered client ID and secret, and
  which callback URL it uses;
* which protocol revision ChatGPT speaks to this server;
* whether a scheduled ChatGPT task may call the connector's tools unattended
  (the tools are annotated read-only, which is what clients use to skip
  confirmation prompts);
* whether the model opens the image URLs it receives;
* the complete sequence sign-in → consent → redirect in a real browser with
  the real client. The two browser behaviours it relies on were checked in
  isolation with headless Chrome: a form the browser posts itself carries its
  real `Origin` under the referrer policies these pages use (and `null` under
  `no-referrer`, which is why the admin layout uses `same-origin`), and the
  redirect that answers a form post is followed when the target origin is
  listed in the `form-action` directive.

## Why these libraries

* **`mcp`** is the official Ruby SDK of the Model Context Protocol. It
  implements the transport, the protocol revisions, schema handling and the
  bearer challenge. Writing JSON-RPC and version negotiation by hand would be
  more code and would age with every protocol revision.
* **Doorkeeper** is the established OAuth provider for Rails. It supplies the
  parts where a mistake is a vulnerability: code and token issuance, PKCE
  verification, digest storage, refresh rotation, revocation. An external
  identity provider would be the usual choice for many users and clients; for
  one administrator group and one client it would add an account, secrets and
  a dependency on a third party for no gain. What Doorkeeper does not provide
  is small and lives in this repository: the two discovery documents, the
  resource indicator check, PKCE for confidential clients, the redirect host
  allow-list, consent on every request and the "Connected apps" pages.
