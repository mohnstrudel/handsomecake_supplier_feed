# Shopify

The shop the import layer prepares products for is reached through Shopify's
GraphQL Admin API. This document describes what exists of that connection,
how the access is set up and what has to be found out before products are
written.

**What exists**: the client (`Shopify::Client`), the access token
(`Shopify::AccessToken`) and a read-only inspection of the shop
(`bin/rails shopify:inspect`).

**What does not exist yet**: anything that changes the shop. No product is
created, no stock is set, nothing is published. The client refuses a mutation
(see [Reading only](#reading-only)).

Statements about Shopify's API in this document were read in Shopify's
documentation on 2026-12-07. Nothing here has been run against a shop yet: the
code is tested against stand-ins (`spec/support/shopify_helpers.rb`), and the
first inspection of the real shop is the first real request.

## Setting up the access

The application needs the shop's domain and the credentials of an app that is
installed in the shop. There are two kinds of app.

### An app from the Dev Dashboard

This is the way for a new app. Shopify no longer lets a custom app be created
in the shop's admin.

1. Open the [Dev Dashboard](https://dev.shopify.com/dashboard) **in the
   organization the shop belongs to** and create an app.
2. Create a version of the app and enter the access scopes
   (see [Access scopes](#access-scopes)). Release the version.
3. Install the app in the shop.
4. Copy the **client ID** and the **client secret** from the app's settings.

With these two values the application requests an access token itself (client
credentials grant, `POST https://<shop>.myshopify.com/admin/oauth/access_token`).
The token is valid for 24 hours; the application asks for a new one shortly
before that. It keeps the token in the memory of the process and nowhere else.

The grant works only when app and shop belong to the same organization.
Otherwise Shopify answers `shop_not_permitted`, and the inspection ends with
that message. A change of the scopes needs a new released version of the app
and the approval in the shop.

### An older custom app from the shop's admin

A custom app that was created in the shop's admin before Shopify ended that
kind keeps working and has one permanent token (it starts with `shpat_`). If
such an app exists and has the scopes, its token can be used instead:
`SHOPIFY_ADMIN_TOKEN`. When it is set, it is used and the client credentials
are ignored.

### Access scopes

| For | Scopes |
| --- | --- |
| The inspection | `read_products`, `read_inventory`, `read_locations`, `read_publications`, `read_translations`, `read_locales`, `read_metaobjects`, `read_metaobject_definitions`, `read_purchase_options` |
| Creating and maintaining products | `write_products`, `write_inventory`, `write_publications`, `write_translations`, `write_purchase_options` |
| Optional: creating a franchise or studio entry the shop does not have | `write_metaobjects` |
| Later: following sales for the stock | `read_orders` |

A write scope includes reading the same resource. The lists are
`Shopify::Scopes`; the inspection compares them with what the shop granted and
names what is missing.

The inspection needs the first row only. An app that has only read scopes
cannot change the shop whatever is sent to it, which makes it the safest start
in the live shop. The write scopes are needed from the step that creates
drafts; granting them later is a new version of the app.

### Configuration

| Variable | Value |
| --- | --- |
| `SHOPIFY_SHOP_DOMAIN` | `<name>.myshopify.com`, not the shop's public domain |
| `SHOPIFY_CLIENT_ID`, `SHOPIFY_CLIENT_SECRET` | from the Dev Dashboard app |
| `SHOPIFY_ADMIN_TOKEN` | instead of the two above, for an older custom app |
| `SHOPIFY_API_VERSION` | optional, see [API version](#api-version) |

Locally the values belong in a file that git ignores (`.env.local`; every
`.env*` file is ignored) and are loaded into the shell that runs the command.
The application does not read the file by itself:

```bash
# .env.local
SHOPIFY_SHOP_DOMAIN=<name>.myshopify.com
SHOPIFY_CLIENT_ID=<client id>
SHOPIFY_CLIENT_SECRET=<client secret>
```

```bash
set -a; . ./.env.local; set +a
bin/rails shopify:inspect
```

On Heroku they are config vars (`heroku config:set …`). Never put them into
the repository, a URL or a chat.

## The inspection

```bash
bin/rails shopify:inspect \
  SELLING_PLAN_GROUP=gid://shopify/SellingPlanGroup/<id> \
  FIND=<id>,<id>
```

It sends queries only, prints a summary and writes everything it read to
`tmp/shopify/inspection-<time>.json`. Without configuration it sends nothing
and says what is missing.

| Option | Default | Meaning |
| --- | --- | --- |
| `PRODUCTS` | `5` | How many comparable products are read in full (0 to 10). |
| `SAMPLE_QUERY` | `tag:SMM` | Which products are comparable, in Shopify's search syntax. If none matches, the newest products are taken. |
| `SCAN` | `2000` | How many products are counted for the overview of types, templates, vendors and tags (0 switches it off, at most 20000). |
| `SELLING_PLAN_GROUP` | – | The ID of a selling plan group to ask for directly. |
| `FIND` | – | IDs the owner knows from elsewhere, as numbers or whole `gid://` IDs. The summary says what each is in this shop. |

What is read:

| Part | Content | What it decides |
| --- | --- | --- |
| `shop` | Name, currency, time zone, plan, whether prices include tax | Currency of the prices; the plan sets the rate limit |
| `access_scopes` | Granted scopes and what is missing for each purpose | Whether the app is ready for the next step |
| `locations` | Every location, active or not | Where the starting stock goes, and which locations the import must never touch |
| `publications` | Sales channels | Where a product is published |
| `locales` | Languages and whether they are published | Which translations are written |
| `product_metafields`, `variant_metafields` | Every definition: namespace, key, type, validations, how often used | Which fields the import fills, and in which form |
| `metaobject_definitions`, `metaobjects` | Every type with its fields, and up to 500 entries per type | The shop's franchises, studios and other reference entries the import has to match instead of creating |
| `selling_plan_groups` | The groups this app created, the groups of all apps, the group asked for by ID: each asked by itself | Whether the app can see the existing group at all |
| `products_overview` | Counts of status, product type, template, vendor and tags over the scanned products | The conventions a new product has to follow |
| `product_sample` | A few comparable products in full: variants, SKUs, prices, cost, metafields, category, selling plans, sales channels, stock per location, translations | How a finished product of the shop looks |

A part that cannot be read (a missing scope, a field the API version does not
have) is reported with its error, and the rest is read all the same. Rejected
credentials end the inspection.

The report contains shop configuration and product data. It contains no
credential, no customer and no order. `tmp/` is not part of the repository.

A full run is about twenty requests plus one per hundred scanned products and
a few per sample product. It stays far below Shopify's limits.

### Known references

The requirements name references from the shop's earlier setup: a selling plan
group ID and a number for the warehouse location "In Production". They are not
constants of this application. Pass them to the inspection
(`SELLING_PLAN_GROUP`, `FIND`): the summary says whether they exist and what
kind of object each one is. The warehouse location is a value of a metafield
and not necessarily a stock location of the shop; the two are separate
concepts, and the inspection shows both.

## Reading only

* `Shopify::Client#query` looks at the document before it sends anything
  (`Shopify::Document`). A document with a mutation or a subscription raises
  `Shopify::ReadOnlyError`; no request is made.
* A client that may write has to be built with `allow_mutations: true`.
  Nothing in the application does that.
* `spec/services/shopify/document_spec.rb` checks that every document of the
  inspection is a query, and `spec/tasks/shopify_rake_spec.rb` checks what
  the task sent.
* An app with read scopes only is the second lock, on Shopify's side.

Writing to the shop is released by the owner, not by a code change alone
(`AGENTS.md`).

## The client

`Shopify::Client.new.query(document, variables)` returns the data and
Shopify's cost report, or raises:

| Error | When |
| --- | --- |
| `NotConfiguredError` | Domain or credentials are missing. Nothing was sent. |
| `ReadOnlyError` | The document is not a query. Nothing was sent. |
| `AuthenticationError` | No token could be obtained, or Shopify rejected it (after one attempt with a new token, where the token can be renewed). |
| `AccessDeniedError` | The app lacks a scope for a field. |
| `ThrottledError` | Shopify still throttled after six waits, or answered HTTP 429 after the HTTP client's own retries. |
| `GraphqlError` | Any other error in the answer, also when part of the data came with it: a caller never works with half an answer unknowingly. |
| `RequestError` | Network failure, an unexpected HTTP status, a body that is not JSON. |

All requests go through `Http::Client.for_service` with the shop's domain as
the only allowed host: SSRF guard, no redirects, size limit, no SDK
(`AGENTS.md`, rule 6).

**Rate limit.** The API charges points per query and refills them per second
(100 on the standard plans). A throttled query is repeated after the time the
API's own cost report implies, at least one second and at most thirty.

**Logs.** `shopify.request` carries the operation name, the cost and the
points left; `shopify.token` the shop and the lifetime. Never a token, a
secret, the variables or the answer. A message from Shopify that quotes the
client secret is cleaned before it is raised.

### API version

The version is part of the URL and pinned in the code (`2026-10`, the latest
stable version when this was written). `SHOPIFY_API_VERSION` overrides it and
takes only the form `YYYY-MM` of a quarterly version. Shopify releases a
version every quarter and retires old ones; moving to a newer version is a
deliberate change: read the release notes, run the inspection, then change the
default.

## The selling plan group

The shop sells pre-orders with a deposit through the selling plan group
"Partial Payments" of the Seal Subscriptions app. The import is supposed to
add each new product to that group.

What Shopify's documentation says:

* `sellingPlanGroupAddProducts` needs `write_products` and
  `write_purchase_options`, and: "The app must own the selling plan group,
  unless the request comes from the Shopify admin."
* `sellingPlanGroups` returns the groups "that belong to the app making the
  API call".

So an app other than Seal will probably not be allowed to add products to
Seal's group, and may not even see it. This fits what the earlier integration
ran into. The inspection settles the visible part without changing anything:
it asks for the app's own groups, for the groups of all apps and for the one
group by its ID. Whether the mutation is refused can only be seen by trying
it; that belongs to the step that writes, on a draft.

What follows for the import, whatever the result:

* the attempt is made once per product, its answer is stored and shown; it is
  not repeated without a reason;
* no second selling plan group is created as a workaround;
* a product that is otherwise complete may still be published, as the
  business rule says.

If the app cannot do it, the assignment has to come from Seal's side. Whether
Seal can apply a plan automatically (for example to a collection or by a tag
the import sets) is a question for Seal's settings and has not been checked.

## Not built yet

Matching the shop's existing products, creating drafts, media, metafields,
translations, the starting stock, the selling plan attempt, sales channels,
reading back and comparing, publishing, and the dry run that shows all of it
without writing. Each needs the inspection's result first.
