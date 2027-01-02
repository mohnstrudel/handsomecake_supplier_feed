# Shopify

The shop the import layer prepares products for is reached through Shopify's
GraphQL Admin API. This document describes what exists of that connection,
how the access is set up and what has to be found out before products are
written.

**What exists**: the client (`Shopify::Client`), the access token
(`Shopify::AccessToken`), a read-only inspection of the shop
(`bin/rails shopify:inspect`), the shop's references read into the database
(`bin/rails shopify:references`), the plan of what a prepared product
would be in the shop (`bin/rails shopify:plan`), the link to a product the
shop already has (`bin/rails shopify:link`), the push that creates a draft or
completes a product and the run that activates a draft
(`bin/rails shopify:push`), the maintenance run that keeps the stock by the
owner's rule, for a product the import created raises its price and sets
its cost and warehouse location, sets goods that arrived to
["Released in China"](#released-in-china), and writes the discounts a person
entered (`MAINTAIN=yes`, see [Stock](#stock)),
the receiver of the shop's stock webhooks and the reading of its stock
levels, and the section "Shop" of a prepared product in the admin interface,
which reads the shop in a dry run, takes the decisions about what it found
and, once the owner switched it on, pushes, activates or keeps the stock of
one product a person confirmed.

**What runs by itself** is the scheduled run of the import, once the owner
set its stage ([`IMPORT.md`](IMPORT.md), "The scheduled run"). In the stage
`dry_run` it makes dry runs of the push, queries only, and writes nothing to
the shop; like every push that would create a product, a dry run of it may
read the supplier's listing again for the starting stock (see
[The starting stock](#the-starting-stock)). In the stage `drafts` (#28) it
also creates the new products nothing stands in the way of as drafts, each
on a dry run it made itself, within its limits, in the shop
`IMPORT_AUTOMATION_SHOP` names ([`IMPORT.md`](IMPORT.md), "The drafts").
In the stage `activate` (owner, 2026-12-17, #29) it does the same and also
activates the drafts it created itself, once they have waited and are what
was planned, each on an activation dry run it made itself
([`IMPORT.md`](IMPORT.md), "The activations"). Where the owner switched
`IMPORT_AUTOMATION_STOCK` on, it keeps the stock in every stage but `off`
(#30), and sets goods that arrived to "Released in China" (#168); where the owner
switched `IMPORT_AUTOMATION_PRICES` on as well, it writes the prices, the
costs, a warehouse location a person set and the discounts a person entered
([`IMPORT.md`](IMPORT.md), "The prices, by themselves").
**What does not exist yet**: anything else that writes by itself (a
completion), and the rest listed under
[Not built yet](#not-built-yet). The client refuses a mutation unless it
was built to write, which four places do (see [Reading only](#reading-only)):
the fourth creates the entry of a franchise a person confirmed
([A franchise's entry](#a-franchises-entry), #115).

Statements about Shopify's API in this document were read in Shopify's
documentation on 2026-12-07. The inspection, the references and the plan ran
against the live shop on 2026-12-08 with an app that has read scopes only;
[What the shop showed](#what-the-shop-showed) records the result. Specs run
against stand-ins (`spec/support/shopify_helpers.rb`).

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
| Optional: creating a studio entry the shop does not have (with a product), or the entry of a franchise a person confirmed ([A franchise's entry](#a-franchises-entry)) | `write_metaobjects` |
| Keeping the stock: reading the levels and the webhook `inventory_levels/update`, writing stock, price, compare-at price and cost | `read_inventory`, `write_inventory`, `write_products` (all in the rows above) |
| The page "Stock sync": every variant with its product and its numbers at the stock location; the addresses of the older products' pictures | `read_products`, `read_inventory`, `read_locations` (all in the first row) |

A write scope includes reading the same resource. The lists are
`Shopify::Scopes`; the inspection compares them with what the shop granted and
names what is missing. No `read_orders`: sales are followed through the stock
levels, not through orders, and no customer data is read (owner,
2026-12-10).

The inspection needs the first row only. An app that has only read scopes
cannot change the shop whatever is sent to it, which makes it the safest start
in the live shop. The write scopes are needed from the step that creates
drafts; granting them later is a new version of the app.

Releasing a version does not grant its scopes: the shop has to approve them,
and until then a new token carries the old ones (seen on 2026-12-08). What
counts is `currentAppInstallation.accessScopes`; the push reads it before
every run and names what is missing (`scopes_missing`).

### Configuration

| Variable | Value |
| --- | --- |
| `SHOPIFY_SHOP_DOMAIN` | `<name>.myshopify.com`, not the shop's public domain |
| `SHOPIFY_CLIENT_ID`, `SHOPIFY_CLIENT_SECRET` | from the Dev Dashboard app |
| `SHOPIFY_ADMIN_TOKEN` | instead of the two above, for an older custom app |
| `SHOPIFY_API_VERSION` | optional, see [API version](#api-version) |
| `SHOPIFY_WEBHOOK_SECRET` | optional: the key the shop signs webhooks with when the subscription was entered in the shop's admin (see [What the shop has](#what-the-shop-has)); otherwise the client secret is taken |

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

On Heroku the credentials are config vars (`heroku config:set …`); the shop's
domain and the API version are owner switches of the settings page, or config
vars. Never put a credential into the repository, a URL, the settings page or
a chat.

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

## The shop's references

A product in the shop refers to things the shop already has: the location
its stock lies in, the sales channels, the languages, and the entries of its
own metafields (franchise, manufacturer, scale, edition, colour, warehouse
location). None of their IDs is written into the code. The same reading
looks for one thing that is Shopify's and not the shop's: the standard
product category every new product gets (owner, 2026-12-11).

```bash
bin/rails shopify:references
```

reads them with queries and stores them in `shop_references`, each row with
the time of the reading (`Shopify::References.refresh!`):

| Kind | What is read |
| --- | --- |
| `location` | Every location, with whether it is active and whether it belongs to a fulfilment service |
| `publication` | Every sales channel |
| `locale` | The shop's languages, which is the primary one, which are published |
| `metafield_definition` | The product metafields of the shop's own namespace (`hsmc_meta`): type, choices, and the kind of entry a reference takes |
| `entry` | Every entry of every kind a metafield of that namespace points to, all pages. A franchise entry also carries the category the shop's own products of that franchise have (`hsmc_meta.category`), when more than half of them agree |
| `selling_plan_group` | The groups of all apps, and which of them this app created |
| `taxonomy_category` | Shopify's standard category of a new product (`Shopify::ProductPlan::STANDARD_CATEGORY`): Shopify's taxonomy searched for the last part of its full name, all pages, and one row that records the search, with the category's ID where exactly one category has the full name, and with how many were found where none or several were |

Rules of a reading:

* **Which entries are read follows from the definitions.** `hsmc_meta.color`
  points to the shop's colour entries because its definition says so, not
  because the code names them.
* **A reading is complete or it replaces nothing.** A failure in any part, or
  a list that does not end, leaves the stored rows as they were. Half a list
  of studios would make the import propose duplicates.
* **A reading has an age.** A plan refuses references older than 24 hours
  (`Shopify::ProductPlan::MAX_AGE`), or none. A push that finds either reads
  them first (see [Read again by a push](#read-again-by-a-push)): the task is
  for a reading by hand.
* **The rows are loaded once per process, and never later than they
  changed** (#151). `Shopify::References.latest` keeps the reading it loaded
  with a version of the table (how many rows there are, and PostgreSQL's
  `ctid` and `xmin` of each: every write changes them, `updated_at` it would
  not always), asks for that version at every use and loads the rows again
  where it differs. A new reading, an entry added between two readings and a
  write of another process are there at the next use; what a transaction has
  not committed is seen by that transaction alone. What is kept is frozen,
  since all threads of the process share it. No code calls
  `References.new` without rows of its own.
* **Names are found however they are written** (`Imports::Names.title_key`),
  and by handle where the name is not what the import calls the thing: goods
  in stock at the supplier are "Warehouse China" in the import layer and the
  entry with the handle `warehouse-china` in the shop, which the shop shows as
  "Released in China" (`Shopify::ProductPlan::WAREHOUSE_HANDLES`).
* **The standard category is found by its whole full name, and by nothing
  else.** The owner chose it by its name in Shopify's taxonomy,
  `Arts & Entertainment > Hobbies & Creative Arts > Collectibles`; the code
  names that and no ID. The reading asks the taxonomy
  (`taxonomy { categories(search: "Collectibles") }`, API version 2026-10,
  which needs no access scope) and takes only the category whose `fullName`
  is exactly that text: not one below it
  (`… > Collectibles > Scale Models`), not another with the word, not the
  same words written otherwise, and none where several have it. How Shopify
  matches a search is not documented, so nothing rests on it but the
  answer's full names. Version 2026-10 of the taxonomy has the category once,
  as `gid://shopify/TaxonomyCategory/ae-2-2` (`Shopify/product-taxonomy`,
  `dist/en/categories.txt`, read 2026-12-11). The row is Shopify's: it gives
  the references no age, and alone it is no reading of the shop.
  `bin/rails shopify:references` says which category it found, or why none.

**Edition, colour and scale of a variant are these entries** (owner,
2026-12-14; [`IMPORT.md`](IMPORT.md), "Variants"): the import proposes only
names of the latest reading (`Imports::ShopValues`), the admin interface
offers them in lists and refuses another value, and the shop's edition `Ex`
is never proposed nor offered. The preparation never reads the shop: it uses
the reading there is, whatever its age. A third reader, besides the task and
a push, is the button **"Read the shop's entries again"** on a product's
page: it queues `ShopReferencesJob`, which reads them by queries with a
client built to read (`Shopify::ReferenceReading`, as a push does) and then
prepares that product. Nothing reads them on a schedule from there, and no
form creates an entry, other than "Confirm" of the page "Franchises"
([A franchise's entry](#a-franchises-entry)): any other value that is needed
is created in Shopify and read again.

The same task takes the shop's franchises into the directory
(`Franchises::ShopSync`): a franchise of the shop is confirmed by being
there, a model's proposal that names it becomes that entry
(`franchises.shopify_metaobject_id`), and prepared products that waited for a
franchise to be confirmed are looked at again. The directory keeps its own
spelling of a name; the shop's spelling is added as another one.

### A franchise's entry

A franchise the shop has no entry for blocks every plan of its products
(`franchise_not_in_shop`). Until #115 a person created the entry in Shopify
and read the entries again. Now "Confirm" of the page "Franchises"
(`/admin/franchises`) asks for it (owner, 2026-12-23: "nach dem Confirm
soll ein Push an Shopify erfolgen"). It is the second kind of entry the app
creates, beside the studio a push creates with its product, and it is
created with its name and nothing else.

**What a person does.** A proposed franchise without an entry has one
button, "Confirm and create "‹its name›" in ‹the shop's domain›"; a
franchise confirmed earlier has "Create "‹its name›" in ‹the shop's
domain›". The button is the one `btn-danger` button of its row. It names
what is created (the name the franchise has, not one typed into the field
beside it and not saved) and the domain, and carries both in its POST, with
a digest of the similar entries the row named; there is no dialog and
nothing is typed. The request confirms the franchise in the app at once, as
before, files it under the category the form carried, writes a row of
`franchise_pushes` (who, which franchise, by ID and by name, which shop,
which similar entries the row named, as the server knows them) and queues
`FranchisePushJob`. It asks for nothing where the shop, the name or the
similar entries are not the ones the row has now, and says which. The
request contacts no shop. The row then shows the attempt: "creating…", and
the page reloads until it ended.

**While an attempt is under way** the franchise stays what the button
named: a rename and a merge (of it, or into it) are refused with a sentence
that says to wait for the row, and so are "It is …" and "Forget the link".
The request for an entry and these changes take the franchise's row lock,
so that none of them falls between the click and the job.

**What the job checks again**, before it builds a client: the switch
`SHOPIFY_ADMIN_PUSH_ENABLED`; that the person is still an administrator;
that the franchise is still there, confirmed, without an entry and under the
name the button named; that the domain the POST carried is the configured
one. It asks `Shopify::WriteConfirmation` (who, which franchise, which
shop) and builds one client that may write, and no Seal client. A request
is taken up once (`FranchisePush#claim!`), and only within ten minutes of
the click: one the page has shown as "never taken up" creates nothing when
a job finds it later, and ends with that sentence. The job has no retry:
run a second time, it does nothing.

**What `Franchises::ShopEntry` does**, under an advisory lock that lets one
such creation run at a time (`Franchises::Lock`; a second one waits up to
45 seconds for the first, so that two franchises confirmed one after the
other are both created):

1. The kind of entry comes from the stored references (the type the
   metafield `hsmc_meta.franchise` takes): none stored, nothing is sent.
2. The scopes the shop granted (`write_metaobjects`), and the type's
   definition. **A type that requires another field than the name, or names
   no field for it, gets nothing sent**: the row says which fields, and the
   entry is created in Shopify.
3. Every entry of the type, read anew to the last page
   (`Mutations::ENTRIES`). The stored references do not stand in for this
   reading: a person may have created the entry a minute ago. A reading
   that fails, comes without its end or does not end creates nothing.
4. An entry of the franchise's name, its official name or a known spelling
   (compared as the directory compares, `Imports::Names.title_key`) **is
   linked and nothing is created**. Two such entries stop: which one is
   meant is not guessed. An entry that is another franchise's in the
   directory stops too, and the sentence says to merge.
5. A **similar** entry (`Franchises::Similarity`: every word of one name in
   the other, or both names of at least 8 letters with at most 2 letters
   different) stops the creation where the row had not named it. The row
   then names it, and the button reads "Not the same: …": a similar name
   never stops a person for good, however many there are, it costs one
   more look. The page names the similar entries of the stored reading
   before the first click, so that this second click is the exception. As
   built, not the owner's words: the rule and its two numbers are the
   plan's proposal.
6. The franchise is read from the database once more, right before the
   request and before a link: reading the shop took time, and a franchise
   that was renamed, merged, given an entry or is no longer confirmed by
   then gets nothing sent.
   Then `metaobjectCreate`, **once**: the name in the type's name field,
   published where the type can be published (`Mutations.entry_input`, as
   for a studio). No other mutation is in the class.
7. At once the link (`franchises.shopify_metaobject_id`), the shop's
   spelling, and a row of the stored references
   (`Shopify::References.add_entry`), so that the next plan of a product
   finds the entry without another reading
   (`Franchises::Directory#link_entry`). A reading of the references that
   began before the row was added keeps it (`References.refresh!`); the
   reading after it brings the entry or removes the row.
8. The entry read back by its ID (`Mutations::ENTRY`): "created" only where
   the shop shows an entry of that type with that name.

**What comes of it** (`franchise_pushes.status`; a finished row is never
changed, and a row is never deleted):

| Status | What happened | What the row offers |
| --- | --- | --- |
| `created` | The entry was created and read back. | Nothing: the franchise is the shop's. The row reminds that the entry has its name alone, and that its collection is added in Shopify. |
| `linked` | The shop had the entry; it was linked, nothing was sent. | Nothing. |
| `similar` | A similar entry the row had not named. Nothing was sent. | The entry named, "It is …", and "Not the same: create … in …". |
| `blocked` | A check before the write did not pass (the switch, the person, the domain, the franchise, the scope, the type, two entries of the name, another creation still under way after 45 seconds). Nothing was sent. | The reason, and "Try again: create … in …". |
| `refused` | The shop answered the creation with user errors. Nothing was created. | The shop's words, and "Try again: …". |
| `failed` | A reading failed, or the shop said it did not run the creation (a rejected token, a missing permission). Nothing was created. | The reason, and "Try again: …". |
| `unknown` | The creation was sent and what the shop did is not known (a timeout, a 5xx, an answer without an ID, a read-back that failed or shows another name), or the attempt never finished. **Nothing is sent again by itself.** | "Look in Shopify", and "Try again: …": that attempt reads first and links the entry where the shop has it. |

A request that was never taken up for 10 minutes (the queue was down), or
taken up and not finished for 10 minutes, is ended by the next click on the
row, as `failed` or `unknown`, and can never be taken up afterwards
(`FranchisePush.close_stale!`); a job that finds one never taken up ends it
the same way (`FranchisePush#expire!`).

**A sentence says what happened; the row says what to do.** The sentence
of an attempt is stored and never changed, so it names no button that may
be gone when it is read, the red one least of all: what a person can do
next is said by the row, from what holds when the page is read. With the switch off by then, a row offers no creation and names
none. Once the franchise has its entry another way (made by hand and read,
or by a person's "It is …"), the attempt is no longer shown; where the
read-back had failed and a later reading of the shop shows the entry, the
row says so.

**"It is …" and "Forget the link" write the app's directory only.** Where
the row names entries of the shop (similar ones, or one the reading has
under the official name or a spelling of the franchise, which is shown as
"Not linked yet" and gets no creation), a person can say which one the
franchise is. The entry is one the row names, by its ID; where it belongs
to another franchise of the list, this one becomes a spelling of that one,
as "is the same as …" does; otherwise the franchise is confirmed and linked
to it (`Franchises::Directory#link_entry`), as a reading of the references
links an entry of the franchise's name. A franchise linked to an entry the
latest reading does not have (deleted in Shopify) says so and offers
"Forget the link" (`#unlink_entry`): the row then offers the entry again,
and a creation reads the shop first as ever. Such a franchise is listed
with those without an entry, before the franchises of the shop. Neither
sends a request.

**The shop's domain** cannot be changed once an entry was created there, or
may have been (`created`, `unknown`): such an attempt counts for the guard
of `SHOPIFY_SHOP_DOMAIN` as a pushed product does (`FeedSettings::Save`).

**What it does not do.** It creates no collection, sets no other field,
renames no entry (a rename on the page changes the directory; the row says
where the shop's entry is called otherwise) and removes none (a merge
leaves the entry in the shop, and says so before). It is not called by a
push, a plan, a reading of the references, a task or the scheduled run, and
it creates nothing for a proposal nobody confirmed. It starts no dry run
and no preparation: the next dry run of a product, a person's or the
scheduled run's, finds the entry.

**With the switch off**, or without Shopify's credentials, the page has no
such button: "Confirm" confirms in the app alone, as before, and the
message says that the shop has no entry yet, that the app creates none and
why, and that the entry is created in Shopify and read again. No product
becomes blocked in a new way: `franchise_not_in_shop` is the one blocker it
was.

**Not checked against the live shop**: no entry was created by this code
there. Whether the type requires more than a name is read from the shop
before every creation, and can be read beforehand:

```graphql
query FranchiseType {
  metaobjectDefinitionByType(type: "<the franchise type>") {
    type
    displayNameKey
    capabilities { publishable { enabled } }
    fieldDefinitions { key required }
  }
}
```

It is the query the creation sends itself (`Mutations::ENTRY_TYPE`). The
type is the kind of entry the metafield `hsmc_meta.franchise` points to
(`Shopify::References#franchise_type`, from the stored reading). As built, not Shopify's
documented promise: the reading of step 3 is assumed to list an entry as
soon as it was created; where it does not, an attempt after an `unknown`
one could create a second entry, which the next reading of the references
reports as two entries of one name.

### Read again by a push

**A push reads the shop's references again where they are missing or older
than 24 hours** (owner, 2026-12-11), or were read before the standard
category was looked for (below), before it reads anything else or builds
its plan (`Shopify::ReferenceReading`, the step `references`). Every kind of
run does: a push that creates or completes, an activation, a maintenance run
(the location its stock is kept at is one of the references), as a dry run
or a write, from the admin interface (`ShopPreviewJob`, `ShopPushJob`) or the
task. A dry run of the last 30 minutes may have found them fresh and the
write that confirms it too old: the write reads them too.

* **The task's reading** (`Shopify::ReferenceSync`): queries only, with the
  client the run has. A write's client sends queries for it; no other client
  is built. The rows are replaced in one transaction or not at all, and what
  a reading sets off follows as from the task: the shop's franchises enter
  the directory, and the prepared products that waited for one are looked at
  again.
* **Once, outside a transaction, and with no lock of its own.** The push
  holds the advisory lock of its prepared product (`Imports::Lock`, which
  never waits); the reading takes no other. Where another run stores a
  reading at that moment, its rows wait for that one transaction, which
  writes rows and sends nothing. The products it looks at again
  (`Imports::State.refresh!`, which recomputes a product's state from its
  steps and writes its row, without a lock) may include the one being
  pushed, when the reading confirms its franchise: the push holds that lock
  itself and loads the product again after the reading, so that the
  listings it reads and the plan it builds start from what the reading left.
  The plan still reads the database alone.
* **The same shop gives the same plan.** The time of a reading is no part of
  the plan's digest (`Plan#digest`), so a write whose dry run found the
  references fresh goes on after reading them again. Where the reading
  changed what would be written (another location, an entry or the
  standard category with another ID), the write is refused
  (`preview_outdated`) and nothing is sent.
* **Nothing is retried.** A refusal (HTTP 401 or 403, a scope the app lacks),
  a throttle the client could not wait out, an answer it could not use or a
  list that does not end leaves the stored rows as they were. The run then
  ends `blocked`, before anything else is read or sent, a maintenance run
  too, and the next push reads them again.
* **Two runs at once** that find them too old both read them. The second
  reading is needless and rare (the references turn too old once a day),
  and nothing is added to prevent it; neither leaves half a reading. Where
  both replace the same rows, the second transaction waits for the first
  and writes them once more; where both insert a row (an entry the shop
  added since the last reading), the second meets the unique index on
  `shop_id` and is rolled back whole, as is a transaction PostgreSQL ends
  for a deadlock. A push whose reading broke off so goes on with the
  reading the other stored, which is fresh, and says so; otherwise it ends
  `blocked` as after a failed reading. Where the shop changed in the
  seconds between the two readings, what is stored is the reading stored
  last, which may be the older one, or rows of both: as if the shop had
  been read a few seconds earlier.
* **A second push right after reads nothing:** they are fresh.
* **A reading stored before the standard category was looked for** (before
  #58) has no `taxonomy_category` row, and counts as too old however young
  it is (`ReferenceReading.due?`): the next push of any kind reads the
  references again, once. A plan built on it says `references_outdated`. A
  reading that looked and found no such category, or several, is not read
  again by every push: it would find the same, and the plan says
  `product_category_missing`. Where the owner names another full name, the
  stored row no longer names it, and the references are read again once.

The push records the reading as its step `references` (`ok` when it went
through, `skipped` otherwise, never `failed`): the outcome, the time of the
reading and of the one it replaced, the rows by kind (an entry by its type),
the franchises linked or created and the products looked at again, and no
name of the shop's. It logs `shopify.references_read` with the same counts,
and the report of the task gives it a line. The step changes nothing in the
shop: a run whose only step it is had nothing to send.

Where they are still missing or too old after it, `references_missing` and
`references_outdated` say so, and what became of the reading:

| Outcome | What follows the age of the references |
| --- | --- |
| `failed` | "Reading them just now failed:" the client's message (a message of Shopify is cleaned of the client secret before it is raised) and the error's class. "Nothing stored was changed, and nothing is retried: the next push reads them, or `bin/rails shopify:references`." |
| `broke` | The same for an error that is not the shop's answer (the database), with the class only. |
| `not_configured` | "They cannot be read: Shopify is not configured (SHOPIFY_SHOP_DOMAIN and the app's credentials)." Nothing is sent. Where the references are fresh, a push without credentials says, as before, that the shop could not be asked (the step `shop`). |
| `not_permitted` | The scheduled run's sentence: it reads them once, before its dry runs, and not again in the same run. |
| `read` | Only where the shop's answer named nothing at all: "Reading them just now found none: …". |

Where a reading did not go through and the references are fresh all the
same (another run stored its reading meanwhile), the push goes on, and its
step says that the plan rests on the reading stored now.

Only `failed` and `broke` name the task. A plan built without a push
(`bin/rails shopify:plan`, the check before the admin interface offers a
write) says that a push reads them before it builds its plan.

**The scheduled run** reads them once, before its dry runs, where they would
become too old during the run (older than 24 hours less
`IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS`), through the same
`Shopify::ReferenceReading`. Where that reading does not go through, its dry
runs end (`shop_stop`), and an error that is not the shop's answer fails the
run, as before. Its dry runs do not read them again: one that finds them too
old after all (a run that overran its time box) is `blocked` and made again
by the next run ([`IMPORT.md`](IMPORT.md), "The dry runs").

## The plan

```bash
bin/rails shopify:plan                  # every prepared product that is ready
bin/rails shopify:plan PRODUCTS=12,15   # by supplier product ID, whatever the state
bin/rails shopify:plan CHECK=no         # without asking the shop for existing products
```

`Shopify::ProductPlan` turns a prepared product into everything that would be
written, and a list of what stands in the way. It reads the database only.
The task prints each plan and writes all of them to
`tmp/shopify/plan-<time>.json`. **Nothing is written to the shop**: there is
no code that could.

A plan has an `action`. `create`: the product would be a new draft.
`complete`: the prepared product is linked to a product the shop has
(`target`), and only what that product lacks would be added (see
[Products the shop already has](#products-the-shop-already-has)); the task
then reads that product and prints the additions instead of the plan.

| Part | Rule |
| --- | --- |
| Product | Title and description as prepared (`Imports::DescriptionHtml` builds the HTML and escapes every text; where a variant holds a letter, the description ends with the list of what the letters stand for and what an `Exclusive` adds that comes from an extra, [`IMPORT.md`](IMPORT.md), "What the letters stand for"), vendor in the shop's spelling of the studio, tag `SMM`, template `free-shipping-product`, status `DRAFT`. |
| Product type, category | The category is the one the shop's other products of the franchise carry; where they do not say (none with a category, or no majority), the one a person chose for the franchise on the page "Franchises" (#115; [`IMPORT.md`](IMPORT.md), "Franchises"). The product type follows from it and says what the object is: "Anime and Manga" gives `Collectibles > Comics > Figurines`, "Computer Games" gives `Collectibles > Video Games > Figurines`, "Books & Films" and "Other" give `Collectibles > Figurines` (`PRODUCT_TYPES`; the last two: owner, 2026-12-11). Without a clear category, or for a category without a rule, the field stays empty with a note. Apart from both, a product the import creates gets Shopify's standard product category `Arts & Entertainment > Hobbies & Creative Arts > Collectibles` (owner, 2026-12-11; `STANDARD_CATEGORY`), whatever its franchise and its category: the ID the references found for it, sent as `productSet`'s `category`. Without exactly one such category in Shopify's taxonomy a new product is not created (`product_category_missing`). A product the shop had before gets none, and its own stays. |
| Variants | The active variants in order. SKU, price and cost per item as decimals in text. Stock is tracked, cannot be oversold, weight 0. Edition, scale and colour are options only where the variants differ in them; one variant has no option. |
| Starting stock | The stock rule's number per variant (`Stock::Policy`, see [Stock](#stock)) at the shop's one active location of its own: 2, fewer where the supplier states fewer, 0 where it sold out. With several such locations nothing is chosen. A product the shop has gets no starting stock: its stock is kept by the maintenance run. |
| Metafields | `hsmc_meta.franchise`, `manufacturer`, `scale`, `edition`, `color`, `warehouse_location` as references to the shop's entries; `release_date`, `dimensions` (written as the shop's products have it: "H30 W19 D16 cm"), `edition_size` and `category` as values. A field the shop does not define, or defines with another type, is left out with a note. A product without a scale has no scale field. A release date that only stands in for one the supplier did not name is marked `assumed`. |
| Images | The approved images in gallery order, at the supplier's URL (`original_url`, else `source_url`). Nothing else is ever handed on. |
| Translations | For every published language other than the primary one: the title by rule (`Imports::Title.localize`: "1:6 Resin-Statue \| von Studio", "Statue en résine 1:6 \| par Studio"; names are not translated), the description as prepared (with the list of the letters under that language's heading; a name as it is, other words in that language, see [`IMPORT.md`](IMPORT.md), "The languages of a line"), the option names. |
| Sales channels | All the shop has. |
| Selling plan | For a pre-order: the group "Partial Payments", and the way into it (`via`): `shopify` for a group this app created, `seal` for a group of Seal Subscriptions, nothing for a group of an app the import knows no way into. |

A problem either blocks or is a note (what the page says for each: "What a
person reads", under [In the admin interface](#in-the-admin-interface)):

| Code | Blocks | Meaning |
| --- | --- | --- |
| `stock_only` | yes, all but the stock | The product was [taken in for its stock](#taken-in-for-the-stock) alone. Nothing else of it is created, completed, activated or priced; the stock rule applies in full, a refill included (owner, 2026-12-24; `ProductPlan::Plan#refills?`). |
| `on_hold`, `not_ready` | yes | A person paused or excluded the product, or it is not in state `ready`. An excluded or unprepared product has no plan at all. |
| `review_open` | yes, all but the stock | In place of `not_ready`: the product is in review and active in the shop when a push last looked. The stock rule applies in full, a refill included (owner, 2026-12-30, #182; `ProductPlan::Plan#refills?`); nothing else of it is written until the review is done. |
| `references_missing`, `references_outdated` | yes | No reading of the shop's references is stored, or the last is more than 24 hours old, or was stored before a reading looked for Shopify's standard category. A push reads them again before its plan; these remain where that reading did not go through, and say why (see [Read again by a push](#read-again-by-a-push)). |
| `product_category_missing` | yes | The last reading found no category in Shopify's taxonomy whose full name is exactly the standard category's, or several. The detail names the full name, the time of the reading and what was searched for. A new product is created with this category or not at all; where Shopify renamed it, the owner names the new full name (`Shopify::ProductPlan::STANDARD_CATEGORY`). It stops no product the shop has. |
| `title_missing`, `description_missing`, `no_variant`, `sku_missing`, `price_missing`, `cost_missing`, `no_image` | yes | The prepared product lacks something. A variant from 1000 USD on has a cost per item once a person entered its shipping, where the price rules name none (owner, 2026-12-11): until then `cost_missing` says so and what to do ([`IMPORT.md`](IMPORT.md), "Prices"). |
| `option_value_missing`, `variants_indistinct` | yes | A variant has no value for an option another variant has, or two variants have the same values. |
| `franchise_not_in_shop`, `studio_missing`, `scale_not_in_shop`, `edition_not_in_shop`, `color_not_in_shop`, `warehouse_location_not_in_shop` | yes | The shop has no entry for the value. **No entry is created automatically**, an edition least of all. A franchise's entry is created by a person's "Confirm" on the page "Franchises" ([A franchise's entry](#a-franchises-entry)), never by a plan or a push. Since #73 edition, colour and scale are proposed and taken from the shop's entries, so for them this arises only where an entry is gone from a later reading or a person's value was saved without a reading. |
| `studio_to_create` | no | The shop has no entry for the studio. This one kind of entry a push may create (owner, 2026-12-08), the scheduled run's included (owner, 2026-12-27, #159): the plan lists it under `creates`, and the `manufacturer` metafield waits for it (`pending`). |
| `studio_alike` | no | Beside `studio_to_create`: the shop has a studio of nearly the same name, which the detail names (see [A studio under another spelling](#a-studio-under-another-spelling)); one note per studio. A person's push goes on as without it; the scheduled run leaves the product to a person. |
| `studio_in_shop` | yes | Raised by the scheduled run's write, not the plan: the shop's studios, read anew right before the entry was to be created, have the studio or one of nearly the same name, were not read to the end, or could not be read. Nothing was sent. |
| `stock_location_unclear`, `no_sales_channel` | yes | The shop does not give one clear answer. |
| `stock_undecided` | yes | The supplier's listing of a variant is unknown or closed: no starting stock can be given. A listing that is unknown only because its last reading is too old is read again by the push itself before the plan is built (see [The starting stock](#the-starting-stock)); the detail says what became of that reading and what a person can do ("Re-fetch details" on the listing's page). |
| `preparation_due` | yes | Raised by the push, not the plan: it read a listing again for the starting stock, and the preparation is due again for it (`Imports::Pipeline#due_step`); or it would create the product while a step whose result is sent with the creating write would run (`Imports::Pipeline#due_for_creation`: the lines that say what the variants' letters stand for, #117, which nothing adds to a product the shop has; the content review, #120, while a picture is not the reviewed file or the listing's images changed), or it would send the images to a product the shop has without one while the content review would run. Nothing is created or sent; a person prepares the product again and reads the shop again. |
| `starting_stock_zero` | no | The supplier sold out the variant: it is created with 0. |
| `sku_in_shop`, `title_in_shop`, `similar_in_shop` | yes | The shop already has a variant with the SKU (drafts included), a product with the same title, or a similar one: a product whose studio and name agree with ours (`Shopify::ExistingProducts`; see [How the shop is asked](#how-the-shop-is-asked)). The product the prepared one is linked to does not count; any other one does, also for a linked product, unless a person said it is another statue (see [Another statue](#another-statue)). A similar product only the wider rule of #104 finds stops a new product; beside a link it is the note `similar_beside_link`. The detail names what agreed. |
| `shop_not_read`, `skus_not_read` | yes | The shop's products, or its variants with the planned SKUs, were not read completely (see [How the shop is asked](#how-the-shop-is-asked)): whether the shop has the product is not known. The next push reads them again. |
| `similar_beside_link` | no | The product is linked, and the shop has another product that only the wider rule finds as similar. Nothing stops: a refill, a price, a cost, a discount and a completion go on. A person says whether that product is another statue; until then the scheduled run does not activate such a draft. |
| `other_statue_in_shop` | no | The shop has a product a person said is another statue. |
| `sku_of_other_statue` | yes | That product has one of the planned SKUs: the prepared product is numbered on its next preparation, or a person changes the SKU they set. |
| `title_of_other_statue` | yes | That product has the whole title, and the product would be created: the prepared product is numbered on its next preparation, or a person changes the title they set. |
| `metafield_undefined`, `metafield_type`, `metafield_choice`, `translation_missing`, `warehouse_location_open` | no | Something is left out. |
| `product_type_open` | no | Product type, or product type and category, could not be decided; the note says why. |
| `selling_plan_through_seal` | no | The group belongs to Seal: the product gets into it through Seal's API. |
| `selling_plan_by_hand`, `selling_plan_group_missing` | no | The instalment plan cannot be assigned by this app. |

### A studio under another spelling

The supplier writes a studio's name with typing errors and variants, and a
second entry for a studio the shop has is work to undo. So a plan that
would create a studio compares its name with the name of every studio of
the shop (`Shopify::StudioNames`, #159; as built, not the owner's words).
Code decides, without a model, a score or a setting. Two names are nearly
the same where one of these holds; the examples are invented:

| Rule | Nearly the same | Not |
| --- | --- | --- |
| The same key without words such as "Studio" (`Imports::Names.studio_key`) | "JacksHat", "JacksHat Studio" | "Dream Studio", "Discovery Dream Studio" |
| The same without a last word that is one letter from "Studio" or "Studios" (one more, less or other, or two neighbours swapped), or without such a word glued to the end as it is written | "Wonder Moon Stuido", "Wonder Moon Studio", "WonderMoonStudio", "Wonder Moon" | "HB Stuido", "HC Studio" |
| The same once what stands in brackets is left out | "Badger Studio", "Badger (BGX) Studio" | |
| One letter more, less or other, or two neighbours swapped, where both keys have at least five letters | "BanLia", "BonLia"; "Grand Wrold Studio", "Grand World Studio" | "HB Studio", "HC Studio"; "Cop", "Cosh"; "Black Studio", "BlackCat Studio" |
| Two collaborations with a studio in common | "Alpha Studios & True Works", "Alpha Studios x TWS" | "Alpha Studio", "Alpha Studios x TWS" |

A name that differs only in spaces, hyphens, case or accents is the shop's
entry itself and is used. A name that is nearly the same is never used by
itself: a person corrects the field "Studio / manufacturer", or pushes the
product, which creates the studio. The scheduled run compares once more
with the shop's studios as they are at that moment
(`Shopify::StudioCheck`; [`IMPORT.md`](IMPORT.md), "The drafts").

## Products the shop already has

The earlier import created products that the supplier still lists, so the
import meets products the shop has. Such a product is never created a second
time. It is **linked**, and then **completed**: what it lacks is added, and
nothing it has is replaced (owner, 2026-12-08).

### How the shop is asked

Whether the shop has a product already is asked of a complete reading of its
products, and compared by code (#104). `Shopify::Catalogue` reads the ID, the
title, the vendor and the status of every product, 250 a request, to the last
page: drafts and unlisted products are in it. On 2026-12-22 the shop had 2,510
products, and a reading took 11 requests, 4 seconds and 243 cost points. Only
the SKUs are searched for, because that search is exact. A search for a title
or a character lags behind a write, matches a vendor only as it is written and
answers with a first few.

One run of a push makes one reading, and its plans share it. The next run
makes its own, so a write never rests on the reading of its dry run. No reading
is kept in a table or a cache, but for the shop's inventory as the page "Stock
sync" last read it, which that page alone reads (see
[The shop's inventory](#the-shops-inventory)).

A reading is complete or an error (`Shopify::NotReadError`), never "the shop
has none": where a page is missing or its request failed, a product lacks its
title, the shop counts more products than were read, or the list lacks a
product the import created within the last hour (`ExistingProducts::RECENT`).
The last one is a guard: that the shop lists a new product at once is assumed,
not checked against the live shop. The product a plan is linked to is not
looked for this way, and a product deleted in the shop right after its
creation stands in the way until that hour is over. The plan is then blocked
(`shop_not_read`), and the push records the step `shop_products` as `skipped`.
Nothing is created, completed or activated. A maintenance run goes on as with
any blocked plan: it lowers, offers the owner's own units and ends a discount,
while a refill, a price and the start of a discount of a product the import
created wait. A search for SKUs that has more variants than one answer holds,
or an answer that does not say so, blocks alike (`skus_not_read`). Where the
shop refuses the app, or throttles it for longer than the client waits, the
run ends as with any other request: the step `shop` is `failed`.

A product of the shop is **similar** when its studio agrees and one name
agrees (`Shopify::Likeness`).

**The studio** agrees when the shop's vendor is ours as written, or by its key
(`Imports::Names.studio_key`: without "Studio" and "Toys", spaces, hyphens,
case and accents). Ours is the vendor the plan would write, the prepared
studio, or the studio of a listing. The shop's is the vendor, or the studio
the title names after "by" or "von". A collaboration ("HX & LX Studio") has the
key of each of its parts as well.

**A name** of ours is the prepared character, or the character a listing
states. The shop's name is what its title has before the first `|` and after
the franchise. The name agrees when one of these holds:

| Agrees | When | Ours | The shop's title |
| --- | --- | --- | --- |
| `contains` | every word of our name is in the shop's whole title | "Reze" | "Chainsaw Man - Bomb Girl Reze \| …" |
| `contained` | every word of the shop's name is in our name (words like "the", "of" and "statue" aside) | "Leon S. Kennedy & Grace Ashcroft & T-501 Tyrant" | "Resident Evil Requiem - Leon & Grace \| …" |
| `letters` | both are the same letters without spaces | "HuTao" | "Genshin Impact - Hu Tao \| …" |
| `written` | our name has no Latin letter or digit, and the title has it as written | "胡桃" | "原神 - 胡桃 \| …" |

Not similar, on purpose: one figure of several ("Luffy & Zoro" and "Luffy &
Shanks"), a family name alone ("Illumi Zoldyck" and "Killua Zoldyck"), or some
of the words. No score, no model and no photo plays a part.

The key of each studio's name is worked out once per comparison (#151): the
shop's products name a few studios many times. A key follows from the name
alone, and nothing is kept for the next comparison.

Before #104 only `contains` counted, with the vendor as written and the
prepared character alone. A match keeps what agreed (`agreed` in
`shop_pushes.matches`), and `whole` in it says whether that rule found it too.
What only the wider rule finds stops a new product, and is a note beside a
link (owner, 2026-12-22).

Measured on 2026-12-22, with each of the shop's products taken as ours against
all the others: the rule before flagged 124 of 2,507 products (4.9 %), this one
flags 212 (8.5 %); of the 155 products since 2026-12-01, 7 and 13. Real second
statues of a character are among them.

`bin/rails shopify:duplicates` prints which of the import's products the shop
may have twice. It reads the shop's products once and writes nothing:

```bash
bin/rails shopify:duplicates                  # every product that is linked or ready
bin/rails shopify:duplicates PRODUCTS=13,15   # these supplier product IDs
```

It has three lists: products the import created, products linked to one the
shop had, and products without a link. Each pair says what agreed, whether it
is `new` (only the wider rule finds it) or `as before`, and whether a person
said that it is another statue. Duplicates among products the import does not
know are not in it (#51).

### The link

`shop_products` holds one row per prepared product that is a product of the
shop: the shop's ID, the origin (`existing`: the shop had it; `created`: the
import created it), how it was recognised and who said so. The row is the
guard against a second product, so it outlives everything: a prepared product
that has one cannot be deleted, and the link of a product the import created
cannot be removed.

```bash
bin/rails shopify:link                                   # what the shop has for products without a link; links nothing
bin/rails shopify:link CONFIRM=yes BY="<your name>"      # links what is certain
bin/rails shopify:link PRODUCT=13 SHOP_PRODUCT=10575761310025 BY="<your name>"   # links one by your word
bin/rails shopify:link PRODUCT=13 UNLINK=yes BY="<your name>"
bin/rails shopify:link PRODUCT=13 SHOP_PRODUCT=10575761310025 ANOTHER_STATUE=yes BY="<your name>"    # see "Another statue"
bin/rails shopify:link PRODUCT=13 SHOP_PRODUCT=10575761310025 ANOTHER_STATUE=undo BY="<your name>"
```

`PRODUCT` is the supplier product ID, `SHOP_PRODUCT` the number or the ID of
the shop's product. The task asks the shop with queries and writes rows of
this application only.

| Found by | Meaning | Linked |
| --- | --- | --- |
| `title` | A product of the shop has exactly the title. | By `CONFIRM=yes`, when it is the only one. |
| `sku` | A variant of the shop has one of the product's SKUs. | Only by a person's word, unless the product has the whole title as well. |
| `similar` | A product of the same studio whose name agrees with this one's (see [How the shop is asked](#how-the-shop-is-asked)). The task prints what agreed. | Only by a person's word. |

A SKU alone is not certain (owner, 2026-12-09): it names studio and
character, as many SKUs of the shop's older products do, and a studio makes
more than one statue of a character. The title twice, or the title on one
product and the SKU on another, is not certain either, and a product another
prepared product is linked to is not offered, nor one a person said is
another statue. A link is a person's decision
(`Imports::Decisions#link_shop_product`, `#unlink_shop_product`) and is
logged like every other one. `Shopify::ProductLinks` is what the task and the
admin interface call: the task asks the shop, the interface decides on a
product the latest reading found (`ProductLinks.link_match`; see
[In the admin interface](#in-the-admin-interface)).

### Another statue

A studio makes more than one statue of a character, so the shop may have a
product that is found for a prepared one (by a SKU, the title, or as similar)
and is not the same statue. Such a product stops the prepared one
(`sku_in_shop`, `title_in_shop`, `similar_in_shop`) until a person says what
it is: the same product (a link), or another statue (owner, 2026-12-09).
Nothing else lifts that: no theme, no numbered SKU, no model. The same word
settles the note `similar_beside_link` of a product that is linked.

The second is a decision of its own (`Imports::Decisions#declare_other_statue`,
`#withdraw_other_statue`, table `other_statues`). It concerns one pair, a
prepared product and a product of the shop, and records who said it, what the
shop's product was called, what it was found by and which of the prepared
product's SKUs it has. Only a product the shop finds for the prepared product
can be named: the task asks the shop (`Shopify::ProductLinks#declare_other_statue`),
the admin interface offers the products its latest reading found
(`ProductLinks.declare_other_statue`) and queues the preparation that numbers
the SKU.

| | What follows |
| --- | --- |
| The plan | The product no longer stands in the way; it is a note (`other_statue_in_shop`), also when another prepared product is linked to it. Every other product the shop finds stops the plan as before. |
| The SKU | Where the shop's product has one of the SKUs, those count as taken (docs/IMPORT.md, "Names, title and SKU"): the next preparation gives the product its theme or a number (`ane-studio-reze-2.0`, note `number_in_sku`). Until then `sku_of_other_statue` stops the plan: two products of the shop never share a SKU. A SKU a person set stays; the person changes it. |
| The title | The number stands in the title as in the SKU (owner, 2026-12-09): `Chainsaw Man - Reze 2.0 \| 1:8 Resin Statue \| by ANE Studio`. Where the shop's product has the whole title the prepared one would have, the next preparation numbers the product as well, also when the SKUs differ (the shop's older products have SKUs of another form). Until then `title_of_other_statue` stops the plan. A title a person set stays; the person changes it. |
| A link | Not to a product said to be another statue: that is taken back first, nothing is undone silently. Another product of the shop can be linked as before. |
| Taking it back | Only while the prepared product has no link: once it is a product of the shop, its SKU may carry the number the decision gave it. The next preparation gives the SKU back. |

### The completion

`Shopify::ProductState` reads the shop's product as it is (queries only; a
reading is complete or an error, because what was not read would look
missing). `Shopify::Completion` compares it with the plan:

| Part | Added when | Otherwise |
| --- | --- | --- |
| Description, vendor, product type | the shop's field is empty | left; a different vendor or type is listed |
| Standard category | never: the creating call sets it | in a product the import created, another category or none is listed as a difference, so that a write that lost it is not `done` and a draft without it is not activated; a product the shop had before is not compared and keeps its own |
| SKU, cost per item | the variant has none | left; a different value is listed. One exception, below: a SKU the import wrote itself. |
| Metafields | the product has no value for the key | left; a different value is listed. A text that differs only in spacing or capitals counts as the same. An **assumed** release date is not added (`assumption_not_added`): it is good enough for a draft a person looks at, and no fact about a product that is on sale. |
| Images | the product has no image at all | left. Each image is read with the status the shop gives it: one the shop gave up on (`image_failed`) or is not finished with (`images_processing`) is reported, and none is sent a second time or removed. In a product the import created, another number of images than the plan has is listed as a difference; the gallery of a product the shop had before is the shop's own. |
| Translations | the language has no title or no description | left. The title is the shop's title in the other language, not the prepared one. The description is the prepared text of that language: it describes the same product and is not a translation of the shop's own description. A description the shop has gets the list of the letters only after a person's release (below). |
| Option names | an option the import knows ("Scale", "Edition", "Color") has no translation | left |
| Sales channels | the product is not selected for a channel. A draft is published nowhere: a channel it is staged for counts as there. | |
| Selling plan | a pre-order is not in the group, and there is a way into it | |

**Never touched**: title, status, tags, template, standard category, price,
stock, stock tracking. A price that differs is listed and left; what a
changed supplier price does to a product in the shop is a later phase. The
status has one way of its own, and only for a draft the import created: see
[Activating a draft](#activating-a-draft).

**Variants** are paired before anything is added: by the same SKU; one
planned variant with a product without options; otherwise a variant of the
shop whose option values are all true of exactly one planned variant
("1/6" in an option called "Size" is the 1:6 variant). A pair is made only
where it is the one possibility. A planned variant without a counterpart is
reported (`variant_not_in_shop`) and not created.

**The lines of the letters in a description the shop has** (owner,
2026-12-23, #117: "the app shows the finished text per product, and a person
releases it. Nothing in the shop changes by itself."; the rest as built).
`Shopify::ReleasedLines` says what a push adds for a product whose lines a
person released ([`IMPORT.md`](IMPORT.md), "Products the shop has"):

* *Added, never replaced.* The shop's text stays in front byte for byte, and
  the block (the heading and one line per letter) is added behind it, once.
  The block is known again by its heading and its lines, however Shopify
  writes the HTML. A text that lists versions or names a letter in any other
  way is left alone (`version_lines_in_shop`): a person's words, and an
  earlier block of the import's own with another line in it. **A changed line
  replaces nothing**: it is changed in Shopify. A text whose end is not closed
  gets nothing, and neither does one that has HTML and no word
  (`<p>&nbsp;</p>`): the push says so. A text the shop does not have at all is
  written by the completion, the lines included.
* *Naming is read widely.* A letter names a version where it begins a line or
  fills an element (`<strong>A</strong> Kim`, "B Yoo", "• A - …", "A→ …"),
  stands in brackets, before a colon, beside "version", "set" and the like, or
  beside another letter ("A & B"); so does a line of at most four words with
  "versions", "variants" or "editions". Not: "Edition" in a specification
  cell, "A-grade paint", the letters of a size ("30 (A) x 20 (B)"), or a
  sentence that begins with "A". In doubt it names: nothing is added, the push
  says why, and the product stays in the filter of Products.
* *Once per language and release*, by recorded facts
  (`prepared_products.version_lines_release`, "done"). A language counts from
  the moment its block is sent, also where the answer was lost, and once a
  reading saw the block there; only a refusal by the shop takes it back. A
  language that counts never gets the block again under this release, whoever
  took it out (`version_lines_removed`): the release is taken back and given
  anew for that. A first release starts with what the creation or a completion
  had sent. Where the app was killed
  between the English text and the other languages, that push left no record:
  the next one does not touch those texts, which the shop calls outdated, and
  names each with the lines a person adds in Shopify. The same column keeps what the
  last reading found ("found", for the panel) and which letters the shop's text
  explained ("read", for the filter of Products, which outlives the release).
* *Every language or none.* Shopify keeps the translations of a text that
  changed and marks them as outdated (`Translation.outdated`; a translation is
  registered against the digest of the text it is of). So right after the
  English text, every language the shop has the description in is registered
  anew with its own lines and the new digest, in one request
  (`version_lines_translations`). Where that cannot be done for one of them,
  published or not, nothing is written (`version_lines_not_added`): its text
  is outdated already, the import has no lines in it, it names a letter where
  the English one does not, or the shop's main language is not English.
* *Only what was confirmed.* A write needs a dry run a person confirmed, and
  its texts have to be those the dry run listed; otherwise the push stops
  before it sends anything (`description_changed_in_shop`, or
  `lines_no_longer_released` where the release does not hold any more).
  The texts are read once more right before the update, and those of the other
  languages once more right before they are registered, since Shopify has no
  compare-and-set for a description. A run without a confirmed dry run and
  the scheduled run leave them out (`version_lines_not_confirmed`). **So does
  the task `shopify:push`**: its dry run lists the lines, since it reads what a
  push from the page would add, and its write leaves them out, whatever its
  `CONFIRM` says. They are added from the product's page alone. "Push &
  activate" ends where the text is not the one the page showed, and the page
  shows it unfolded above its button, since the click is the confirmation.
* *Read back.* Every language has to show the text that was sent and not be
  outdated, else the push is `incomplete`. Where the English text was taken
  and the translations were not, the next confirmed push finishes them, but
  only over the very texts the first one started from. Where it cannot, since
  a text or a line changed, the push names the language and the lines, and a
  person brings it up to date in Shopify.
* A draft that lacks released lines is not activated (`draft_incomplete`),
  also where no push can add them or the release does not hold any more: the
  note beside it says why, and what to do. Taking the release back lets it be
  activated without them. Lines that were there and that a person took out
  hold nothing up. For a product nobody released, no run asks for the
  description, writes one or says anything about it.

*What the app cannot see:* a translation for one market alone (it would need
the scope `read_markets`, which the app does not ask for), and an edit in the
moment between the last reading and the update.

**A linked product the shop no longer has** was deleted by a person. It is
not created again (`shop_product_missing` blocks); a person decides.

**A SKU the import wrote itself** is the one value that can give way (owner,
2026-12-09), and only when a run is told so: `REPLACE_OWN_SKUS=yes`. Then a
variant's SKU is replaced by the planned one if

* a push of this application wrote exactly that SKU to the product
  (`ShopPush.skus_sent_to`: an accepted `CreateProduct` or `UpdateVariants`
  step of a write, never a dry run or a refused step), and
* the shop still has it as it was written.

A SKU the product had before the import came, or that a person changed
since, stays whatever the run was told. The replacement is one
`UpdateVariants` call that names the SKU and nothing else, and is noted
(`own_sku_replaced`). It is there for a change of the SKU rule; without the
option a push replaces nothing.

What stands in the way of a plan stands in the way of a completion as well.

## What the shop showed

Read on 2026-12-08, with queries only.

* One location ("Nürnberg Warehouse"), six sales channels, English as the
  primary language, German and French published.
* The shop's product metafields are in the namespace `hsmc_meta`: franchise,
  manufacturer, scale, edition, colour, warehouse location (all references to
  entries), release date, dimensions, edition size, category (text with four
  choices). There is no metafield for the packed size.
* 285 franchises, 1063 manufacturers, 16 scales, 73 editions, 20 colours and
  4 warehouse locations.
* The known reference `76340855113` is the warehouse location entry "In
  Production", not a location.
* The selling plan group "Partial Payments" is visible to the app and belongs
  to Seal Subscriptions (948 products).
* The newest products follow two patterns (with and without SKU, one or all
  sales channels, a starting stock of 2 or 3). The owner decided on
  2026-12-08: SKU by the import's rule, all sales channels, title and
  description in every published language, starting stock 2, "Resin Statue".
* Of the first seven products that were ready, five exist in the shop
  already: three under exactly the title the import builds, two under a
  slightly different one. The earlier import created them. **The import must
  link what exists before it creates anything.**
* Those five are active, on all six sales channels, with German and French
  texts, tag and template. What they lack: a SKU (three of five), the scale
  or edition metafield, and in one case the instalment plan. Their SKUs,
  where they have one, are shorter than the import's
  (`qy-studio-mikasa-ackerman`), and their prices are a little higher than
  the import's rules give (600.00 against 595.00); both are left as they are.

### Decisions that are open

| Question | Until it is decided |
| --- | --- |
| How old may the dry run be that a push from the admin interface rests on? | 30 minutes (`Shopify::Preview::MAX_AGE`); then the shop is read again. |
| What does a stop of a discount stop? ([#14](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/14), open decision 2) | That variant's price and nothing else: a note, and the stock and the other variants go on (`Shopify::Maintenance#discount_write`). |
| A product the import created whose discounted price or compare-at price a person changed in the shop? (3) | The run stops for that variant, as for a product the shop had, and overwrites nothing (`discount_changed_in_shop`, `Discounts::Policy`). |
| On which day does a discount end? (4) | The last day entered is the last day it holds; it is over from the next day, Europe/Berlin (`Discount#on?`). |
| The way out of a stop? (5) | The two values the run names are set in the shop again; then the next run goes on. No code. |
| What does a proposed successor hold? ([#51](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/51), open decision 1) | A closed, a gone and a sold-out listing alike (`Stock::Policy::HELD`): #20 proposes a successor for a pre-order shown as out of stock too. |
| What is "proposed"? ([#51](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/51), open decision 2) | An `open` row of `successor_candidates` for the product (`Stock::Supply#for`). Until the step `successor` of the new listing wrote it, a closed listing is due for 0 already. |
| How long does a proposal hold the stock? ([#51](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/51), open decision 3) | Until it is decided or lapses; the daily report lists it every day. It lapses when a person pauses or excludes either listing, the new listing is gone, excluded or in the shop, the product of the shop loses its link or reads another listing, another proposal of either is joined, or the rule no longer names the pair ([#71](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/71); owner, 2026-12-14; [IMPORT.md](IMPORT.md), "When a proposal lapses"). No time limit. |
| A closed listing of a product the shop does not have? ([#51](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/51), open decision 4) | No starting stock and no product, as before (`Stock::Policy.starting`). |
| A listing replaced by another that is not "pre-order to in stock"? ([#51](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/51), open decision 5) | A ticket of its own, [#68](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/68): a listing that is gone or shown as discontinued gets a successor proposal from a new in-stock listing whatever it was before; its proposal holds the stock only where a photo of the two agrees (owner, 2026-12-13: "if a photo matches, it is the same figure"; see [What the supplier says](#what-the-supplier-says) and [IMPORT.md](IMPORT.md), "A successor listing"). A pre-order rebuilt as a pre-order still gets no proposal. |
| The words given? ([#51](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/51), open decision 6) | The person's word is gone; `import_decisions` keeps who said what and when. |
| A listing shown as closed whose last reading failed? ([#51](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/51), open decision 7) | Unknown until it is read again, like every listing that could not be read (`Stock::Supply#listing`). |
| StoreMate's export: units sold and not linked yet where the sale names no variant, or another one? ([#107](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/107), FD) | Shown beside the proposal, never subtracted (`Stock::Storemate::Holdings`). |
| StoreMate's export: a purchase without a unit, a unit with a cancelled or refunded sale, a purchase of a deactivated variant or of none? (#107, FE) | Not counted as free, and listed. |
| StoreMate's export: which sales are "sold and not linked yet"? (#107, FF) | Those of the console script under [StoreMate's export](#storemates-export): the active sales of StoreMate, and the ones on hold, pending or shipped in part. |
| StoreMate's export: who may upload and confirm? (#107, FG) | Every administrator, as for a purchase. |

Decided by the owner on 2026-12-08:

| Decision | State |
| --- | --- |
| A product the shop already has is completed: what is missing (SKU, translations, sales channels, …) is added. | Linked and planned (see [Products the shop already has](#products-the-shop-already-has)); written by the push; first done on 2026-12-08 for four products. |
| A studio the shop does not have is created by the app (`write_metaobjects`). An edition is still never created. | Planned and built into the push; first done on 2026-12-08 (one studio). Since 2026-12-27 (#159) the scheduled run does it too, for the drafts it creates; not run against the live shop yet. |
| The instalment plan is assigned automatically, through Seal (see [The selling plan group](#the-selling-plan-group)). | Built into the push and exercised once (2026-12-08, one product): the product joined Shopify's group within seconds and nothing else in the group changed. |
| The starting stock is always 2, also where the supplier has goods in stock and states no quantity. To be refined later. | Refined by the stock rule of the same day (below). |
| The stock rule: two on offer while the supplier delivers, refilled at 0 and not earlier; a purchase of X units is the new two, sales before it count against it; the supplier's stated number caps a refill, a number it does not state is not 0; sold out at the supplier is 0; a closed pre-order or a gone listing is not sold out (replaced on 2026-12-11, confirmed 2026-12-13: closed and gone are like sold out); nobody changes the stock by hand in the shop. | `Stock::Policy` and the maintenance run (see [Stock](#stock)); not run against the live shop yet. |

Decided by the owner on 2026-12-09:

| Decision | State |
| --- | --- |
| A scale nobody states is left out: of the title, the SKU and the scale field. It is not estimated from the height. | `Imports::VariantReading`; the estimate is removed. |
| A SKU names edition, colour and scale only where the variants of the product differ in them; a product with one variant is `studio-character`. | `Imports::SkuAssignment`, `Imports::Sku`. |
| The SKUs the import wrote under the older rule are corrected by the app. | `REPLACE_OWN_SKUS=yes`, limited to SKUs the import wrote and the shop still has as written; done for four SKUs on 2026-12-09. |
| A SKU alone does not link a product of the shop to a prepared one. | `Shopify::ProductLinks`: only the whole title is certain. |
| Another statue of a character by the same studio gets a numbered SKU (`…-2.0`, `…-3.0`), as a proposal. | `Imports::SkuAssignment`, between prepared products, and against a product of the shop a person said is another statue. |
| A person says that a product of the shop is another statue; then it no longer stops the prepared one. | `Imports::Decisions#declare_other_statue`, `shopify:link ANOTHER_STATUE=yes` and the admin interface (see [Another statue](#another-statue)). |
| A second statue of a character is created as the "2.0": the number stands in the SKU and in the title (`… - Reze 2.0 \| …`). | `Imports::SkuAssignment`, `Imports::Title`. A product that would have the SKU or the whole title of a statue a person said is another one is numbered on its next preparation; until then the plan is stopped (`sku_of_other_statue`, `title_of_other_statue`). |
| A push from the admin interface is confirmed with the button of the page that names the product and the shop; the domain is not typed. | `Admin::ShopController#confirm`: the form carries the domain the page showed, and the write is refused when another one is configured by then. |
| The admin interface may push one product a person confirmed: the second place that writes, beside the task; the third is the scheduled run (its drafts, #28; its stock, #30; its activations in the stage `activate`, #29). | `ShopPushJob`, off until the owner sets `SHOPIFY_ADMIN_PUSH_ENABLED` (see [Pushing from the admin interface](#pushing-from-the-admin-interface)); not run against the live shop yet. |

Decided by the owner on 2026-12-10:

| Decision | State |
| --- | --- |
| A draft the import created can be activated, by the task and from the admin interface, once it was verified. | `Shopify::Push` with `activate`, a run of its own (see [Activating a draft](#activating-a-draft)); not run against the live shop yet. Chosen where the decision leaves room, and one place in the code each: only a draft that lacks nothing and differs in nothing is activated; never in the run that created or completed it; from the admin interface behind the same switch as a push (`SHOPIFY_ADMIN_PUSH_ENABLED`), with no switch of its own. |
| Sales are followed through the shop's stock levels, not through orders: no `read_orders`, no customer data. A number a person changed in the shop counts like a sale or a return, except that a pre-order offer above the rule's number is cut back. | `Stock::Policy` (`sold`, `cut_back`), `Shopify::Scopes::STOCK`. |
| The stock of a product the shop had is written only after a person took it over and stated the owner's own units per variant. | `Imports::Decisions#take_over_stock`, the section "Shop" (see [Taking the stock over](#taking-the-stock-over)). |
| A closed pre-order or a listing that is gone keeps its stock and gets no refill, until a person says it is sold out or the supplier shows it again. | Replaced by the decision of 2026-12-11, confirmed on 2026-12-13 (below): such a listing is like one that sold out. The person's word and its decisions are gone; `import_decisions` keeps the words given. |
| Price (upward only), cost (both ways) and warehouse location are kept only for products the import created. | The maintenance run (`prices`, `warehouse_location`). A discount a person entered is the one way a price is lowered, for both origins (see [Discounts](#discounts)). Since the owner's decision of 2026-12-29 (#168) one value of the warehouse location is written for a product whose stock a person took over too: "Released in China" in place of "In Production" (see [Released in China](#released-in-china)). |
| Nothing runs by itself; the maintenance run is written only by the task and `ShopPushJob`, with their confirmations (the scheduled run never maintains). | Replaced for the stock by the owner's decision of 2026-12-16 (#30): where he switched `IMPORT_AUTOMATION_STOCK` on, the scheduled run keeps the stock by itself (`Imports::Automation::Maintenances`; [`IMPORT.md`](IMPORT.md), "The stock, by itself"), and since #168 (owner, 2026-12-29) it sets goods that arrived to "Released in China". Prices, cost, a warehouse location a person set and discounts too, where the owner switched `IMPORT_AUTOMATION_PRICES` on (#30, decisions B and E; `Imports::Automation::Prices`); without it only by the task and `ShopPushJob`; no entry in `config/recurring.yml`. |
| The owner enters the webhook subscription himself; the app registers none. | The receiver `POST /webhooks/shopify` (see [What the shop has](#what-the-shop-has)). |
| No StoreMate connector now: a person keeps the purchases up (admin interface, file import) until StoreMate is connected. | Table `purchases`, `bin/rails stock:purchases` (see [Purchases](#purchases)). |
| A discount on a product's price is made in this application, not by hand in the shop; the shop's discount codes and automatic discounts are not meant and stay untouched. | A fixed amount off a variant's price, entered in the section "Shop" (`Imports::Decisions#set_discount`, table `discounts`) and written by the maintenance run (`Discounts::Policy`, the step `prices`), for both origins; see [Discounts](#discounts). No discount scope and no discount mutation. Not run against the live shop yet; the questions still open, with the defaults built, are under [Decisions that are open](#decisions-that-are-open). A price a person lowered in the shop without a discount is still raised to the plan's again by a maintenance run of a product the import created (the dry run shows it before anyone confirms). |

Decided by the owner on 2026-12-11 (the questions of [issue #26](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/26)):

| Decision | State |
| --- | --- |
| The product type for the categories "Books & Films" and "Other" is `Collectibles > Figurines`. | `Shopify::ProductPlan::PRODUCT_TYPES`. |
| Every product the import creates gets Shopify's standard product category `Arts & Entertainment > Hobbies & Creative Arts > Collectibles`, whatever its franchise and its category. | `Shopify::ProductPlan::STANDARD_CATEGORY`, its ID read with the references (see [The shop's references](#the-shops-references)); without exactly one such category a new product is not created (`product_category_missing`). A product the shop had before keeps its own. Not run against the live shop yet. |
| The franchises whose products do not agree on a category, or that have no product with one (14 in the reading of 2026-12-10, named in #26), get no code: the owner makes the shop's own products of such a franchise agree on `hsmc_meta.category` in Shopify. A franchise new to the shop gets it on its first product, which the owner sets after the push. | The import takes the category over at the next reading of the references, as before; until then category and type stay empty (`product_type_open`). The standard category does not depend on either. Since #115 a person can also choose the category on the page "Franchises", which holds until the shop's products say another. |
| For a product the shop already has, the tag `SMM` and the template are not added where they are missing. | `Shopify::Completion` leaves them as they are, as before. |
| Every signed-in administrator may push, activate and keep the stock from the admin interface, not only named ones. | As before, once `SHOPIFY_ADMIN_PUSH_ENABLED` is on; the push records who. |

Decided by the owner on 2026-12-13 (open decision 1 of [issue #14](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/14)):

| Decision | State |
| --- | --- |
| The end of a discount is always written; for a product the shop had, the plan plays no part for discounts. | `Shopify::Maintenance#discount_moves?`: while something blocks the plan of a product the import created, a discount is not started or followed (its regular price is the plan's) and its end is written all the same; a discount of a product the shop had starts, follows and ends whatever blocks its plan (see [Discounts](#discounts)). Not run against the live shop yet. |

Decided by the owner on 2026-12-11 and confirmed on 2026-12-13 (part 1 of [issue #51](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/51)):

| Decision | State |
| --- | --- |
| A listing that closed or is gone is treated like one the supplier sold out: the owner's own units, otherwise 0, and nobody has to say so. It holds for a closed and a deleted listing alike, and it is the general rule, not only for the reconciliation of #51. It replaces the decision of 2026-12-10. | `Stock::Policy` (`listing_closed` writes 0), written by the maintenance run (see [The rule](#the-rule)); not run against the live shop yet. A listing that could not be read stays unknown. |
| While a successor listing is proposed for the product (#20), nothing is lowered until that is decided or the proposal lapses (#71: a pause or an exclusion of either listing ends it, owner, 2026-12-14). For a listing that was no pre-order (#68) only where at least one photo of the two listings agrees, identical or similar (owner, 2026-12-13: "if a photo matches, it is the same figure"); a title alone holds no stock. | `Stock::Supply` marks the state (`successor_proposed`) where the open row holds (`SuccessorCandidate#holds_stock?`), and `Stock::Policy` leaves the stock alone (see [What the supplier says](#what-the-supplier-says)). |

## The push

```bash
bin/rails shopify:push                    # DRY RUN for every product that is ready
bin/rails shopify:push PRODUCTS=1,8       # DRY RUN for these supplier products
bin/rails shopify:push PRODUCTS=1 WRITE=yes CONFIRM=<the shop's domain> BY="<your name>"   # writes
bin/rails shopify:push PRODUCTS=1 REPLACE_OWN_SKUS=yes   # DRY RUN that would also replace a SKU the import wrote itself
bin/rails shopify:push PRODUCTS=1 ACTIVATE=yes           # DRY RUN of activating the draft, and of nothing else
bin/rails shopify:push PRODUCTS=1 MAINTAIN=yes           # DRY RUN of keeping the stock (see "Stock")
```

`Shopify::Push` brings a prepared product into the shop, or says what that
would send. **A dry run is the default** and sends queries only. A write
needs three things said: who (`BY`), which products (`PRODUCTS`) and which
shop (`CONFIRM`, the configured domain, typed out). Only then the task builds
a client that may write, for that run. The admin interface is the second way
to write: one product at a time, resting on a dry run a person confirmed
(see [Pushing from the admin interface](#pushing-from-the-admin-interface)).
The third and last is the scheduled run (`Imports::Automation::Writer`, for
its drafts in the stages `drafts` and `activate`, #28; its stock alone under
`IMPORT_AUTOMATION_STOCK`, its prices alone under
`IMPORT_AUTOMATION_PRICES`, #30; and its activations in the stage
`activate`, #29): who is the scheduled run, which product
the one whose dry run the run has just made, which shop
`IMPORT_AUTOMATION_SHOP`, which the owner sets on the settings page or on the
app and which must be
the configured domain. It creates a new product as a draft, at most
`IMPORT_AUTOMATION_DRAFTS_PER_RUN` a run and `IMPORT_AUTOMATION_DRAFTS_PER_DAY`
a business day, and nothing else: no completion, maintenance run or
`REPLACE_OWN_SKUS` ([`IMPORT.md`](IMPORT.md), "The drafts"). In the stage
`activate` it activates a draft it created itself, at most
`IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN` a run and
`IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY` a business day, once it is
`IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS` old, with the conditions of
[Activating a draft](#activating-a-draft) unchanged, a Seal client that
reads, and the status alone ([`IMPORT.md`](IMPORT.md), "The activations"). All three ask
`Shopify::WriteConfirmation` whether the three were said. The task refuses
`BY` with the scheduled run's name, and no administrator can have it.

A fourth place writes, and it is no push: `FranchisePushJob` creates the
entry of one franchise a person confirmed
([A franchise's entry](#a-franchises-entry), #115). It asks
`Shopify::WriteConfirmation` the same way (who, which franchise, which
shop), is recorded in `franchise_pushes` and not in `shop_pushes`, and
sends `metaobjectCreate` and nothing else.

**The first writes** (2026-12-08, each with the owner's word for that run,
from a development machine):

| Run | What was sent | What the shop showed afterwards |
| --- | --- | --- |
| One product the shop had, lacking only the instalment plan | Seal's `append-product-variants` | The product in the group "Partial Payments"; nothing else in the group changed (see [The selling plan group](#the-selling-plan-group)). |
| One new product | `CreateProduct`, `UpdateProduct` (5 images), `RegisterTranslations` (German, French), `Publish` (6 channels), Seal's `append-product-variants` | A draft with SKU, price, cost, a stock of 2 at the shop's location, 9 metafields, 5 images (all `READY`), both translations, all six channels and the instalment plan. |
| Four products the shop had | `SetMetafields` (the edition) for each, `UpdateVariants` (the SKU) for one | The edition and the SKU where they were missing; title, status, tags, price, cost and stock as before. Two SKUs were held back: they named a scale that was only estimated. |
| One new product with two variants, of a studio the shop lacked | `CreateEntry`, then as above, with the option's name in both languages | The studio's entry, published, and a draft with both variants (SKU, price, cost, a stock of 2 each), 7 images, the instalment plan. |

Every request was accepted as it was built from the schema. One thing was
learned: **a draft is published nowhere.** Shopify lists the channels of a
draft as staged (`isPublished: false`) until the product is activated, so the
read-back, which asked for `isPublished`, reported all six channels as still
missing. `Shopify::ProductState` now counts a channel the product is selected
for, published or staged. With these runs every document of
`Shopify::Mutations` was sent to the shop at least once.

The four SKUs of these runs were built by the rule of that day, which named
edition and scale for every variant (`…-regular-1-to-6`). The rule changed
the day after (docs/IMPORT.md, "Names, title and SKU"): a SKU names them only
where the variants of the product differ in them, and a scale nobody states
is no longer estimated. On 2026-12-09, with the owner's word for each run:

| Run | What was sent | What the shop showed afterwards |
| --- | --- | --- |
| Two products the shop had, without a SKU | `UpdateVariants` for each | `deep-studio-sasaki-tayama` and `ane-studio-reze`; everything else as before. |
| Three products with the four SKUs of the older rule, `REPLACE_OWN_SKUS=yes` | `UpdateVariants` for each, the SKU and nothing else | `sculpting-soul-studio-rebecca`, `singularity-studio-messmer`, `cloudlslet-studio-light-yagami-1-to-6` and `…-1-to-4`; price, cost, stock, status and tags as before. |

Every further write to the live shop needs the owner's word: for a run of
the task, the word for that run; in the admin interface, the switch
`SHOPIFY_ADMIN_PUSH_ENABLED`, which only the owner sets, on the settings page
or on the app, and then a person's confirmation of each push.

What a push does, in this order:

| Step | What is sent | |
| --- | --- | --- |
| `references` | queries | Where the shop's references are missing or older than 24 hours, for every kind of run: they are read again first (see [Read again by a push](#read-again-by-a-push)). Where they still are afterwards, the run ends `blocked`, and nothing else is read or sent. |
| `listings` | the supplier's listing, through the synchronisation | For a product the push would create: the listings whose last reading is too old for the starting stock are read again first, each once, a dry run included (see [The starting stock](#the-starting-stock)). Not a request to the shop. |
| The plan | queries | Whatever blocks the plan ends the push (`blocked`); nothing is sent. The app's scopes are checked first, so that no write begins that would be refused halfway. A listing read again that leaves the preparation due ends it too (`preparation_due`), and so does a creation while the lines of the variants' letters are due. |
| `create_entry` | `metaobjectCreate` | A studio the shop lacks: its name and nothing else, visible. Not created when the shop's entries need more than a name. The scheduled run reads the shop's studios anew right before it (queries, one per 250 studios) and stops where one is the studio or may be, or where that reading fails (`studio_in_shop`). |
| `create_product` | `productSet` without an identifier | A new product only: a **draft** with Shopify's standard category, options, variants (SKU, price, cost, tracked, not oversold), the starting stock and the metafields. The row in `shop_products` is written at once. The step records the category's full name (`about`), which its line shows with the product type. |
| What the product lacks | | `Shopify::Completion` against the product as it is now; for a product the shop already had, this is the whole push. |
| `product_fields`, `images` | `productUpdate` | An empty description, vendor or type; the approved images for a product without any. Shopify fetches the images from the supplier's URLs. |
| `variants` | `productVariantsBulkUpdate` | A missing SKU or cost. |
| `metafields` | `metafieldsSet` | Missing values. |
| `translations` | `translationsRegister` | Per product and per option, against the digest of the text that is translated, read just before. |
| `sales_channels` | `publishablePublish` | The channels the product is not on. |
| `selling_plan` | Seal's `append-product-variants` | For a pre-order. Seal is asked first whether its rule lists the product; then nothing is sent. Without a token, or without exactly one rule of the group's name, the step is `skipped` and the product stays incomplete. |
| Reading back | queries | The product is read again and compared with the plan. `done` only when nothing is missing; for a new product also when nothing differs from what was sent, the starting stock and the standard category included; and for a run that sent images, when the shop has processed every one of them. |

**The starting stock is written by the creating call and by no other step of
a push.** A second push finds the product linked and only completes it, and a
completion never touches stock. That is what makes a retry safe. Later
numbers are the maintenance run's (see [Stock](#stock)).

**`productSet` is used for creating only.** On a product that exists it
would replace the lists it is given (variants, metafields).

A push is a row of `shop_pushes`, dry runs included: status (`blocked`,
`planned`, `done`, `incomplete`, `failed`), who started it, and every step
with the operation, its variables, and the `userErrors` the shop answered.
The task writes the same to `tmp/shopify/push-<time>.json`. A step the shop
refuses is recorded and the others are still tried; the next push adds what
is still missing.

The row also keeps what the push found in the shop and what it started from:
`matches`, every product of the shop that was found for the prepared one,
with what it was found by and the SKUs it has (null when the shop was not
asked), and `plan_digest`, the digest of the plan (`Plan#digest`: what would
be written, to which product; not the time and not what the shop was found
to have). They are what a person can decide about later without asking the
shop again, and what a write can be checked against.

A write can be told which dry run it rests on (`Push#call(prepared,
confirms: preview)`). It then checks, under the product's lock and before it
sends anything, that the preview still holds (`Shopify::Preview`): it is the
product's latest push, a dry run of the writer's kind (a person's write rests
on a dry run a person asked for, never on one of the scheduled run; the
scheduled run's write rests on a dry run of the scheduled run, never on a
person's: `Preview.refusal(…, by:)`, the push's own name) that found nothing
in the way and something to send, younger than 30 minutes, with no decision
about the product after it and no preparation waiting; and the plan, built
again, has the preview's digest. Otherwise the push ends `blocked` with
`preview_outdated`, and nothing is sent. The task does not use this: it
confirms by its options.

A push that a signal stops (SIGTERM, Ctrl-C) records what it had sent, as
`failed` for a write and `blocked` for a dry run, and lets the signal go on:
"Every push is recorded" holds also for a run Heroku stops.

If the shop created the product and the row that links it could not be
written, the next plan finds the product by its SKU and title and stops
(`sku_in_shop`, `title_in_shop`): a person links it. Nothing is created
beside it.

**An image the shop accepted is not yet an image the shop has.** Shopify
takes the URLs at once and fetches and processes the images afterwards; each
has a status (`UPLOADED`, `PROCESSING`, `READY`, `FAILED`). A write that sent
images reads them again until none is being processed, for a minute at most
(`Push::IMAGE_WAITS`). An image the shop gave up on (`image_failed`, with the
shop's reason) or is still working on after that minute (`images_processing`)
leaves the push `incomplete`. A later push sends no image again and removes
none: it reports what it sees, and a person settles it in the shop.

**The starting stock is read back once**, at the location it was sent to,
by the push that created the product (`differs_after_write` when the shop
has another quantity there, or none), and the created variants are entered
in `shop_variants` with their starting stock in the ledger. From then on the
stock is the maintenance run's: a later push does not read it, and a unit
that was sold is no difference.

Each push records the status the shop's product had when it was last read
(`shop_pushes.product_status`), so that the admin interface can say whether
the shop has a draft without asking the shop.

Not part of a push: the weight (Shopify's default of 0 is relied on) and
anything about a product that changed at the supplier after it was written.
Activating a draft is a run of its own, and so is keeping the stock (see
[Stock](#stock)):

### Activating a draft

A new product is created as a draft, and no push changes a status. A draft
becomes visible to customers by a run that was told to activate (owner,
2026-12-10) and that does nothing else: `ACTIVATE=yes` for the task, the
dry run "Check the draft for activation" in the admin interface. Such a run
has the action `activate` in `shop_pushes`. It reads the shop's product and
sends one thing, `productUpdate` with the status `ACTIVE`, and only when all
of this holds:

| Condition | Otherwise |
| --- | --- |
| Nothing blocks the plan: the product is `ready`, not on hold, the references are fresh, no other product of the shop stands in the way. | the plan's own code (`not_ready`, `on_hold`, …) |
| The shop has a product for it. | `nothing_to_activate`: it is pushed first, and created as a draft. |
| The import created that product (`shop_products.origin`). A product the shop had before keeps the status a person gave it, whatever it is. | `not_created_by_import` |
| The shop still has it. | `shop_product_missing` |
| It is a draft. An active product needs nothing (`already_active`, a note); an archived or unlisted one was made so by a person and stays. | `not_a_draft` |
| It lacks nothing the plan names: no field, SKU, cost, metafield, translation, sales channel, no instalment plan a pre-order needs, no variant. | `draft_incomplete`: it is pushed first. An activating run adds nothing. |
| It differs in nothing from the plan: title, vendor, type, tags, template, standard category, SKU, price, cost, metafields, and the number of images. | `draft_differs`, with each difference. A draft the import created before #58 has no standard category: a person sets it in the shop, or activates the draft there. |
| Every image is processed. | `images_not_ready` |

The rule behind the last three: **the import activates what it planned and
nothing else.** A draft a person changed in the shop, a price that rose
since the draft was written, a discount a run wrote to it, an image that
was left out after it was sent: each is a difference, and a difference is
for a person, who changes the prepared product, or the draft, or activates
the draft in the shop themselves. The stock is not compared: from the
moment the draft exists it is the maintenance run's. The scheduled run
looks at it before it activates (a draft with nothing on offer, or whose
stock the rule would lower, waits; owner, 2026-12-17, #29, decision F); a
person's activation does not.

After the write the status is read back like everything else: `done` only
when the shop says `ACTIVE` (`shopify.product_activated` in the log). A
sales channel that does not show the product as published by then is named
in a note (`channels_pending`): a channel may take a while, or want something
of its own first.

A run activates or replaces SKUs, never both, and an activation is never part
of a push that creates or completes: it is a run of its own, with a dry run
of its own, after the push was read back. Step by step, a person can look
at the draft in between; "Push & activate" (#97; see
[Pushing from the admin interface](#pushing-from-the-admin-interface))
makes the two runs one after another in one job, and nobody looks at the
draft in between: what stays in the way of a product that should not be
seen is the conditions above, unchanged. By itself, only the scheduled run activates, in the stage
`activate` (owner, 2026-12-17, #29): the drafts it created itself, after
their waiting time, on a dry run of the same run, with these conditions
unchanged ([`IMPORT.md`](IMPORT.md), "The activations").

Checked against the live shop on 2026-12-10, with queries only: the new
queries (`ProductStateMedia`, `ProductStateStock`, the published channels)
are valid in version 2026-10 and cost little (requested 79, 21 and 39
points); the ten linked products were read with them (every image `READY`,
a stock of 2 at the shop's location, a draft published nowhere and an
active product in all six channels); a dry run of the push over the seven
ready products finds nothing missing, as before; a dry run of the
activation refuses the five the shop had before (`not_created_by_import`)
and has nothing to do for the two the import created, which a person had
activated in the shop (`already_active`). **No activation has been written
to the live shop**: the write is exercised against the stand-in shop of the
specs only.

The shapes of the mutations were read from the API's schema (version
2026-10, introspection with the read-only app) and from nothing else; the
first writes above were the first time they were sent. Specs run them against
an in-memory shop (`spec/support/writable_shop.rb`) that keeps what they set.

## Stock

```bash
bin/rails shopify:push MAINTAIN=yes                      # DRY RUN of keeping the stock, for every linked product
bin/rails shopify:push MAINTAIN=yes PRODUCTS=1 WRITE=yes CONFIRM=<the shop's domain> BY="<your name>"   # writes
bin/rails stock:status                                   # what the database knows, and what a maintenance run would write
bin/rails stock:reconcile                                # read the shop's stock of every variant (queries only) and record it
bin/rails stock:check_suppliers                          # read the supplier listings behind the stock again
bin/rails stock:purchases FILE=purchases.csv             # DRY RUN of recording purchases from a file
```

The import keeps the stock of the products it created, and of a product the
shop had once a person took it over. Nobody changes that stock by hand in the
shop (owner, 2026-12-08). A write is a maintenance run: one a person
started with the task or confirmed in the admin interface, or, where the
owner switched it on (`IMPORT_AUTOMATION_STOCK`, owner, 2026-12-16,
[#30](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/30)),
one the scheduled run makes by itself for the stock and for
["Released in China"](#released-in-china), every hour, on
its own dry run ([`IMPORT.md`](IMPORT.md), "The stock, by itself"). Without
that switch nothing of it runs by itself (owner, 2026-12-10). What the daily
run does each morning is reading: the daily run (`bin/rails daily:run`) reads the listings behind
the stock from three hours before `REPORT_TIME` (03:30 in
`BUSINESS_TIME_ZONE` by default) and the shop's stock an hour before it
(05:30), and writes nothing to the shop.

### The rule

The owner's rule of 2026-12-08, per variant, is `Stock::Policy`, a function
of four numbers and of what the supplier says:

* **The owner's own units come first.** A proven purchase of X units is "the
  new two": X are on offer. Sales before the purchase count against it (one
  sold, three bought: two on offer). Once all X are sold the supplier decides
  again; when it is sold out, the X were all there is.
* **Otherwise two are on offer while the supplier can deliver.** Sold units
  are not replaced one by one: when both are sold and the supplier still
  delivers, the variant is refilled to two, at 0 and not earlier.
* **A number the supplier states caps a refill**: "1 left" gives 1. A number
  the supplier does not state is not 0.
* **Sold out at the supplier**, and no own units left: 0.
* **A closed pre-order or a listing that is gone is like one that sold out**
  (owner, 2026-12-11, confirmed 2026-12-13; it replaces the decision of
  2026-12-10, under which such a listing kept its stock until a person said
  it was sold out): the owner's own units, otherwise 0. Nobody has to say
  so; the next maintenance run writes it: a person's, or the scheduled
  run's where the stock is released
  ([#30](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/30)).
  It holds for a closed and a deleted listing
  alike. Gone is `NOT_FOUND_THRESHOLD` "not found" answers and nothing less
  (`AGENTS.md`, rule 9), and a listing that could not be read is unknown,
  never closed. A listing that delivers again (a restock) makes the rule
  apply again by itself.
* **While a successor listing is proposed** for the product (an `open` row
  of `successor_candidates`, #20), a listing that closed, is gone or sold
  out keeps its stock and is not refilled until the proposal is decided or
  lapses:
  for a pre-order that closed always, for a listing that was no pre-order
  (gone or discontinued, #68) only where at least one photo of the two
  agrees, identical or similar, as the step stored it on the row (owner,
  2026-12-13: "if a photo matches, it is the same figure"). A title alone
  holds no stock. The owner's own units come first all the same. The hold
  ends with the proposal: a pause or an exclusion of either listing lapses
  it at once (owner, 2026-12-14), and the next maintenance run applies the
  rule. After a release the next run of the new listing's step proposes the
  pair again where the rule still names it, and the proposal holds again;
  what a run lowered meanwhile stays lowered (the hold keeps the stock, it
  does not refill it).

In numbers: `offered` is the sum of the ledger (every number the import wrote,
and what the shop had when its stock was taken over), `available` what the
shop last stated, `sold = max(offered − available, 0)` and `own = bought −
sold`. Sales are followed through the stock levels and not through orders
(owner, 2026-12-10): no order is read and no customer data is stored. A unit
a person adds or removes in the shop counts like a return or a sale, and a
number above what the rule allows (more than the supplier's units, or more
than two without own units) is cut back.

| Reason | When | The run writes |
| --- | --- | --- |
| `own_goods` | own units are left | the own units |
| `refill` | nothing on offer, the supplier delivers | 2, or the supplier's smaller number |
| `refill_waits` | a refill is due, and the listing was not read in the last `STOCK_REFILL_READING_MINUTES` (30) and could not be read now, or something blocks the plan | nothing |
| `on_offer` | units on offer, the supplier delivers | nothing |
| `cut_back` | the supplier delivers, and more is on offer than 2, or than the supplier's smaller number | that number |
| `nothing_to_offer` | the supplier's number leaves nothing for this variant | nothing |
| `sold_out` | the supplier sold out | 0 |
| `listing_closed` | the listing closed or is gone (like `sold_out`) | 0 |
| `put_back` | a person gave the stock back ([Giving the stock back](#giving-the-stock-back)); no other reason counts then | what the shop had at the take-over, less what was sold since |
| `successor_proposed` | the listing closed, is gone or sold out, and a successor listing is proposed for the product that holds the stock (a closed pre-order's, or one with an agreeing photo) | nothing |
| `answer_open` | the last write got no answer from the shop, and its number was not read since ([A write without an answer](#a-write-without-an-answer)) | nothing |
| `supplier_unknown` | the listing was never read, not within `STOCK_SUPPLIER_MAX_AGE_HOURS` (72), or its last reading failed | nothing |
| `not_read` | what the shop has is not known | nothing |

### What the supplier says

`Stock::Supply` reads, from the database alone, the listings behind each
prepared variant, in this order:

* gone (delisted after `NOT_FOUND_THRESHOLD` "not found" answers):
  **closed**. First, because gone is made of readings that failed, and
  nothing reads a gone listing again;
* the last reading failed: **unknown**, also where the listing was shown as
  closed before (decision 7 of #51): one or two "not found" answers lower
  nothing, whatever the listing showed;
* closed (availability `discontinued`): **closed**, whatever the age of the
  reading;
* it was never read, or not within `STOCK_SUPPLIER_MAX_AGE_HOURS`:
  **unknown**;
* the variant or the listing is out of stock, or the supplier states 0:
  **sold out**;
* pre-order or in stock: **delivers**, with the units the supplier states,
  where it states some;
* anything else: unknown.

The supplier can take a variant out of a listing; its row goes, and with it
the base of the prepared variant, whether add-ons are left or not. Such a variant follows the product's
primary listing where that is closed or gone: own units, otherwise 0. While
that listing is open, or its last reading failed, what the supplier has of the
variant is unknown and its stock stays. The product's page says so ("not
paired with the supplier's listing any more"), and "Products",
`stock:status` and the daily report count these variants (`dropped`;
`Stock::Supply::DROPPED`). A variant that stayed with an earlier listing when
its product followed a successor listing follows that earlier listing instead,
never the new primary one (`Stock::Supply.listings_of`; #170).

A row that comes back is a new one. A product that is prepared gets its pair
again from its preparation. One [taken in for its stock](#taken-in-for-the-stock)
is prepared by nothing, so `OlderProducts::PairAgain` does it:

* by code, where exactly one variant of the listing has the options and the
  scale the pair was confirmed with (`stock_take_ins.shown`), exactly one had
  them then, and nothing here is paired with it. The scheduled run does this
  while it keeps the stock, before it asks what is due; it leaves out a
  product somebody is working on, a listing whose last reading failed, and a
  variant a person paired again or released the pair of since the product was
  taken in;
* otherwise by a person, on the product's page: "Pair with the listing again"
  offers the free variants of the listing. Where there is none, the page says
  to set the stock to 0 in Shopify if the supplier no longer sells it; where
  the listing could not be read, is closed or is gone, that nothing needs to
  be done.

Both are the decision `pair_again`. It writes import tables only; the stock
follows the listing from the next run on.

**A pair that is wrong.** The stock table names the listing's variant each
variant of the shop is paired with. For a product taken in for its stock a
person releases a wrong pair on its page ("A pair is wrong", the decision
`release_pair`), also where the supplier uses a label for another variant now.
The variant is then not paired: while the listing is open nothing is lowered
or refilled for it but the owner's own units, and code does not pair it again. The
person chooses the right one under "Pair with the listing again". One that had
stayed with an earlier listing at a join (#170) follows that listing again once
it is released: its own units while that one is closed, otherwise 0. A pair
that is given to the wrong variant is released first, so that it is free.

A refusal by the supplier (401, 403, 451, robots.txt, a challenge) stops
the run before anything is recorded on the listing, so the listing stays as
it was last read. One last read as closed stays closed and is due for the
owner's own units, otherwise 0; one that delivered goes on delivering until
its reading is older than `STOCK_SUPPLIER_MAX_AGE_HOURS` and it is unknown.
A refusal never makes a listing closed (rules 2 and 7).

A prepared variant made of several listings delivers only when every one of
them does: of their answers the first of sold out, closed, unknown, delivers
decides. A number several prepared variants draw from is shared out (the
number divided by how many draw from it, rounded down), so that together
they never offer more than the supplier has; a number the supplier states for
its listing as a whole is shared among every prepared variant of that
listing. Closed stays a kind of its own: it is a fact about the listing, so
that the ledger, the admin interface and the report tell it from sold out;
what follows from it is the rule's.

A state that is sold out or closed is marked `successor_proposed` where an
`open` row of `successor_candidates` names the variant's product and holds
the stock (`SuccessorCandidate#holds_stock?`; one query for all the
variants asked about), with a sentence in its detail. A row holds where its
old listing is known as a pre-order (a row written before #68 is one), or
where its stored evidence has at least one identical or similar pair of
photos. A pre-order's row without one pair of variants, which only a product
taken in for its stock can have (#170), holds only with such a pair of photos
or the same title. A row that does not hold marks nothing: its detail says "A
successor listing is proposed, but no photo of the two agrees: the stock
follows the rule." (or "neither the title nor a photo"). The stock code reads the rows and never compares photos
or titles itself. A state that delivers or is unknown is never marked.

A deleted listing behind stock the import keeps is gone eight to ten hours
after its first "not found" answer: on the same day where that answer came
in the morning, on the next where it came later (see
[A listing that was not found](#a-listing-that-was-not-found)). Any other
deleted listing is gone on about the third morning: a "not found" does not
move `last_scraped_at`, so the daily run reads it again each morning. A
listing shown as closed is seen within a day. Until a listing counts as
gone its stock stays and is not refilled.

**After a successor listing was joined** ([`IMPORT.md`](IMPORT.md), "A
successor listing"; owner, 2026-12-13): a pre-order that returns in stock
under a new URL, or a listing in stock that is gone or discontinued and
returns under a new one (#68), becomes the product's primary listing, and each paired
variant reads the new listing's variant as its base source (replaced, not
added). The shop's variants, the ledger, prices and surcharges stay with
the same rows, so the stock follows the new listing: it delivers, with the
number it states, shared with nobody, and the next maintenance run (which
a person confirms) plans the refill from the same sums of the ledger. A
variant of the product without a pair stays with the closed listing and follows
the rule for one, whether the supplier's row behind it is there or not. The join writes import tables only: nothing
is sent to the shop, no `shop_products` or `shop_variants` row changes, and
the new listing's prepared product, held `joined`, is never planned
(`on_hold`), so it cannot become a second product of the shop.

All of this holds for a product taken in for its stock as well (#170; owner,
2026-12-29): with the in-stock listing its pre-order returns as, its stock and
its "Released in China" follow that listing. What the rule compares for a
product nobody prepared, and what a person chooses, is in
[`IMPORT.md`](IMPORT.md), "A product taken in for its stock".

With the rule for a closed listing (part 1 of #51) the cases are:

| Case | The stock |
| --- | --- |
| A listing closes or is gone, no successor proposed | due for the own units, otherwise 0 (`listing_closed`) |
| A successor is proposed for a closed pre-order (an `open` row for the product) | stays, no refill (`successor_proposed`); the own units are offered all the same |
| A successor is proposed for a listing that was no pre-order, with at least one identical or similar photo stored on the row | stays, no refill (`successor_proposed`); the own units are offered all the same |
| A successor is proposed for a listing that was no pre-order, and no photo agrees (also where the title carries) | the rule applies: the own units, otherwise 0 (`listing_closed`); after a join the refill follows from 0 |
| The proposal is refused, or lapses (a person paused or excluded either listing, the new listing is gone or excluded, …; #71) | the rule applies: the own units, otherwise 0. Nothing writes stock for it: the next maintenance run, which a person confirms |
| A lapsed proposal opens again (the step names the pair after a release) | stays again (`successor_proposed`); what a run lowered meanwhile stays lowered; after a join the refill follows from 0 |
| Joined, by a person or by the import (`IMPORT_JOIN_SUCCESSORS`) | each paired variant reads the new listing, which delivers: on offer, or a refill at 0 |
| Joined after the 0 was written | the 0 does not linger: the next maintenance run for which nothing blocks the plan refills to 2, or to the supplier's smaller number, after it read the listing again where the reading is older than `STOCK_REFILL_READING_MINUTES`. The ledger goes on from the same sums (2 offered and 1 sold; minus 1 to 0; plus 2) |
| A variant without a pair after a join | stays with its closed listing: the own units, otherwise 0 |
| The join is undone | the variants read the closed listing again and the pair is `refused`: due for the own units, otherwise 0. What a run wrote meanwhile stays in the ledger |

After a join of a product whose listing was gone, the product is `excluded`
until it was prepared again; the refill waits for that (`refill_waits`), as
a refill waits for whatever blocks the plan but the two exceptions under
"Stock". Usually the hourly
synchronisation knows the new listing days before the old one counts as
gone, and the next scheduled run opens the proposal or joins once the old
listing is closed. Until that run the closed listing is due for 0 already
(decision 2).

The supplier's listings are read by the synchronisation, never here.
`Stock::SupplierCheck` reads the listings behind the stock again, a batch at
a time (`STOCK_CHECK_BATCH_SIZE`, those not read within
`STOCK_CHECK_AFTER_HOURS`; the listings of products whose stock the import
keeps first, then those of the other prepared products; among the kept ones
created products, then those taken over with units on offer, then those
taken over at 0), through
`Synchronization::Runner` in the mode `refresh`: its lock, its throttle, the
robots policy. The daily run starts it every morning (its job
`stock_listings`: `STOCK_CHECK_BATCH_SIZE` listings a day, over as many
ticks as that takes, each listing at most once a day, and those not read
within 20 hours where `STOCK_CHECK_AFTER_HOURS` is more, so that a listing
read yesterday morning is read again this morning); after a refusal by the
supplier it reads nothing more that day. `bin/rails stock:check_suppliers`
starts it by hand. A maintenance run that finds a refill due on a reading older
than `STOCK_REFILL_READING_MINUTES` reads that listing the same way first,
outside any transaction; when that fails, there is no refill. A push that
would create a product reads a listing older than
`STOCK_SUPPLIER_MAX_AGE_HOURS` the same way (see
[The starting stock](#the-starting-stock)).

### A listing that was not found

A listing whose page answers "not found" counts as gone only after
`NOT_FOUND_THRESHOLD` such answers in a row (3 by default, never fewer than
2; `AGENTS.md`, rule 9). Until then what the supplier has is unknown and
the stock stays. Read once a day, the third answer comes on the third
morning, and the shop offers the units for two days more
([#110](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/110),
which the owner agreed to on 2026-12-23; the numbers are the plan's). Two
things change that, and neither lowers the threshold.

**An answer counts only four hours after the one counted before it**
(`Synchronization::NotFoundCount`, in `Synchronization::ProductSync`,
which every reading of a listing goes through). That holds whoever asks:
the hourly synchronisation, the daily run, a task, a person's button. An
answer that comes earlier is recorded as a failed reading and changes
neither the count nor its moment (`products.not_found_counted_at`); a
reading that finds the listing, or the catalog showing it, begins the count
anew. Whatever reads listings in a batch leaves out a listing whose answer
would not count yet: the hourly synchronisation (a fetch that was asked for
stays queued until then, and so does its own retry of a failed listing),
`suppliers:retry_failed`, `suppliers:refresh_existing`,
`stock:check_suppliers` and the daily run's two jobs. Only a person's own
reading of one listing (the button that reads it again, a fetch asked for
in the admin interface) asks at once; its "not found" counts like any
other, so not within the four hours. Before, a listing asked three times
within two hours, by a queued fetch during an outage for instance, counted
as gone.

**A listing behind a variant whose stock the import keeps is read again as
soon as an answer counts** (`Stock::NotFoundCheck`), not the next morning:

| | |
| --- | --- |
| Which listing | Behind a variant whose stock the import keeps, not gone yet, and its last answer was "not found" (404 or 410). Not after a timeout, a 5xx or a page that could not be parsed: the morning's job reads such a listing the next day, as before. |
| When | At a tick of the daily run (every hour at :30), last in the tick, once four hours have passed since the answer that counted last (`GAP`). The ticks are an hour apart, so it is four to five hours. |
| How | A refresh of the synchronisation (`sync_runs.trigger` is `daily_not_found`): its lock, its throttle, the robots policy. One request while the answer stays "not found"; a listing that is back is read like any other. |
| How many | At most ten readings a business day (`PER_DAY`), the listing whose answer counted longest ago first. A reading that broke off with an error counts as one. |
| Many at once | Once more than five such listings are open at a tick (`MANY`), none is read again for the rest of that business day, also when fewer are open later: that points to an outage or a change at the supplier, not to sales. Each is read once a day by the morning's job, as before. The supplier's row keeps when that was found and how many they were (`not_found_held_at`, `not_found_held_open`); the daily report names it under "Problems", `bin/rails ops:check` shows `!!  not_found`, and `daily:run` prints it. |
| A catalog that cannot be read | Nothing while the supplier's last catalog scan failed or was refused, whatever was read since: a supplier whose catalog cannot be read is not asked whether single listings are gone. The next scan that goes through (the hourly synchronisation) ends it. |
| After a refusal | Nothing on a business day on which a run of any kind met a refusal (401, 403, 451, a CAPTCHA, robots.txt, 429), and nothing while the supplier's last run met one (rule 7). Where the check itself is blocked (not on a 429), the day's supplier jobs of the daily run end like after a block of their own. |

Why four hours: the issue recommends at least four. The distance decides
how long a page must have been missing before its listing counts as gone:
eight hours with three answers, four with the smallest threshold, however
often it was asked in between. An outage shorter than that delists
nothing. One that lasts longer can, as it could before over two days; the
holds for many at once and for a catalog that cannot be read are what
stands against that, and a listing that returns is relisted by the next
catalog scan or reading that finds it. A longer distance would push the
third answer of a listing first not found in the morning into the next
day.

With the default threshold, where the morning's job gets the first answer
at about 03:30: the second follows between 07:30 and 08:30 and the third
between 11:30 and 13:30. A first answer in the evening leads into the next
day: after one at 18:00 the second comes at 22:30 and the third at 02:30
or 03:30. From then the listing is gone, the rule says the owner's own
units, otherwise 0, and the scheduled run writes it at its next start
where the stock is released (`IMPORT_AUTOMATION_STOCK`); otherwise it is
due for a person's maintenance run. Before, the third answer came 48 hours
after the first.

The check writes nothing to the shop, asks no model, prepares nothing and
queues no job; what it remembers is on the supplier's row. The numbers are
constants, not settings.

### The starting stock

A new product gets the rule's number with its creating call: 2 per variant,
fewer where the supplier states fewer. Where the supplier sold out the
variant is created with 0 (`starting_stock_zero`, a note); where its listing
is unknown, closed or gone the plan is blocked (`stock_undecided`): no
product is created for a listing that closed (`Stock::Policy.starting`,
decision 4 of #51), although the rule gives 0 to the stock of a product the
shop has. This replaces the fixed 2 of 2026-12-08.

**A starting stock, like a refill, rests on a reading that is fresh**
(owner, 2026-12-11). A push that would create the product, a dry run
included (a person's, the scheduled run's, the task's), first reads the
listings that leave a variant unknown only because their last reading is
older than `STOCK_SUPPLIER_MAX_AGE_HOURS` (`Shopify::ListingReading`): each
once, through `Synchronization::Runner` in the mode `refresh` (its lock per
supplier, its throttle, the robots policy, `NOT_FOUND_THRESHOLD`), outside
any transaction and before the plan is built. The plan still reads the
database alone and decides on the new reading. A second dry run finds the
reading fresh and asks the supplier nothing.

| The listing | Read again | Why |
| --- | --- | --- |
| Read within 72 hours | no | That reading decides, also where it leaves the listing unknown (neither pre-order nor in stock). |
| Closed or gone | no | A reading gives it no starting stock: no product is created for it. |
| Its last reading failed | no | The refill does not read it either: a failed reading is not repeated by itself, and a failure may be a refusal (`AGENTS.md`, rule 7). "Re-fetch details" reads it. |
| Never read | no | As for the refill; the import takes only listings whose details were read. |
| Older than 72 hours, where nothing else leaves the variant unknown | yes | Only its age is in the way. |
| Of a supplier that is switched off, or whose latest synchronisation that got to it was refused | no | The supplier is not asked again until a synchronisation goes through. |

Nothing is read for a product the shop has (its stock is the maintenance
run's) or for one that cannot be planned (held, excluded, not `ready`): a
reading changes nothing for it until a person acts. Something else that
blocks the plan (a SKU missing) does not keep the listing from being read.
The shop's references do where the push could not read them again: the run
ends before it (see [Read again by a push](#read-again-by-a-push)).

There is no waiting and no retry. The push records the reading as its step
`listings` (`ok` when every listing was read, `skipped` otherwise, never
`failed`), with each listing's ID, the outcome and whether the supplier was
asked, and the IDs of the synchronisation's runs; it logs
`shopify.listings_read` with counts only. Where a listing was not read,
`stock_undecided` says why and what a person can do; the button it names is
"Re-fetch details" on the listing's page (tab "Supplier data"):

| Outcome | What `stock_undecided` says |
| --- | --- |
| `lock_held` | Another synchronisation of the supplier is running: read the shop again in a few minutes, or use the button. |
| `refused` | The supplier refused the reading (with the status). A refusal is not worked around: no push asks the supplier again until a synchronisation goes through; then the button reads it. |
| `supplier_refused` | Not asked: the supplier refused its last synchronisation (with the status and the time). The same as `refused`. |
| `supplier_inactive` | Not asked: the supplier is switched off. |
| `not_found` | The supplier answered "not found", and how many of the 3 such answers in a row after which a listing counts as gone this was: one answer is not a delisting (`AGENTS.md`, rule 9). The button reads it again. |
| `gone` | The third such answer: the listing counts as gone, and the variant is closed. |
| `failed`, `stopped`, `broke`, `not_read` | The reading failed (with the error's class and status), the synchronisation stopped before it, the reading broke off, or it did not happen. The button reads it again. |
| `not_permitted` | The scheduled run's sentence: its limit, or its stop after a refusal ([`IMPORT.md`](IMPORT.md), "The dry runs"). |

**A listing that changed** in what the preparation made of it (its
availability, edition size, variants, prices: the input of a step) makes the
preparation due again (`Imports::Pipeline#due_step`, which reads only). The
push then creates nothing (`preparation_due`), prepares nothing and asks no
model; a person prepares the product again ("Prepare again") and reads the
shop again. A number the supplier states is no step's input: the starting
stock follows it.

**A creation waits for what is created with the product.** Whether or not a
listing was read: a push that would create is blocked with
`preparation_due` while the step `version_lines` would run
(`Imports::Pipeline::CREATED_WITH`, #117). Its lines are part of the
description the creating call sends, and a product the shop has is
completed, never written again. The same holds while the content review
would run (`Imports::Pipeline::REVIEW`, #120): a picture of the listing is
not the file that was reviewed, or the listing's images changed, and no
image is sent with a creating call that the review has to look at again.
No other step holds a creation back this way. The push of a product the
shop has is blocked by the content review alone, and only where it would
send the images, because the shop's product has none.

A write runs the same code. A write from the admin interface rests on a dry
run of the last 30 minutes, which read the listing where it had to, so the
write finds it fresh and reads nothing. A listing that turned older than 72
hours after the dry run makes the plan, built from the database, differ from
the dry run's: the confirmation page no longer offers the write ("read the
shop again"), and a write that was queued reads the listing itself and sends
nothing where the plan is no longer the dry run's (`preview_outdated`).

### Which variant is which

`shop_variants` says which variant of the shop a prepared variant is
(`shopify_variant_id`, `inventory_item_id`), how that is known (`basis`:
`created` by the import's creating call, `paired` by the completion's
pairing of a product the shop had), who keeps its stock and since when
(`managed_since`, `managed_by`, `location_id`), and what the shop last stated
(`shop_available`, the shop's time for it, when it was read and how:
`reading`, `webhook`, `push`). An older statement never replaces a newer
one. A variant the import created is kept by the import from its creation; a
variant of a product the shop had is observed only, until a person takes its
stock over. A product the import created before these rows were kept gets
them from the first maintenance run, a dry run included: its variants are
paired from a reading of the shop's product as the completion pairs them,
and their starting stock is what the creating push recorded that it sent,
for the variant with the SKU it sent. Where the import itself replaced that
SKU since (`REPLACE_OWN_SKUS`; a written push names the variant), the
variant is the one with the option values the creating call gave it: no two
variants of a product share them, and the import never changes them. A
variant none of this identifies (its SKU was changed by someone else, or no
creating push was recorded) is entered and not kept (`stock_not_recorded`):
nothing is guessed. Every later reading looks at it again, so that it is
kept once it can be identified, for example after its SKU was set back.

### The ledger

`stock_entries` has a row for every number the shop accepted: the starting
stock of a created variant (`starting_stock`), and every write of a
maintenance run (`refill`, `cut_back`, `sold_out`, `listing_closed`,
`own_goods`, `put_back`), with the
number before and after, the change, the location, the run (`run_id`, the
same as the push's row) and who. Taking the stock over is a row too
(`take_over`): it writes nothing to the shop and records what the shop had.
A row is written as soon as the shop accepted the write, before the run
reads anything back, and is never changed.

What counts as offered are the rows from the variant's latest take-over on
(`StockEntry.counting`): one taken over again after an undo starts clean.
Without a take-over every row counts.

### A write without an answer

A request can be lost after the shop took it: the app then does not know
whether its number is there. So each stock write is recorded on the variant
before it is sent (`ShopVariant#stock_sent!`) and taken back once the shop
answered: with a ledger row where it took the write, with none where it
refused it (a sale in between, a token it turned down, `THROTTLED`, which
Shopify answers before it runs a request; a bare HTTP 429 proves nothing).
Without an answer nothing more is written for the variant until a reading of
the shop, at least a minute later, settles it. A webhook does not: it may come
late. Where a webhook's number is newer than the reading's, it stays, and the
reading settles the write by it. "Products", `stock:status` and the daily
report count the variants whose last write is still open (`unanswered`).

Whether anything arrived is read from the shop's own clock alone: the time the
shop gave for the number the write started from is kept with the write, and
compared with the time it gives now. The app's clock plays no part.

| The reading shows | What the app makes of it |
| --- | --- |
| the number the write started from, since the same moment | Nothing arrived. The rule decides anew; a `put_back` is sent again. |
| after a raise: more than before it | It arrived: the ledger gets its row, with `answer: lost`. |
| after a raise: as much as before, or less, and changed since | Not known: it may have arrived and been sold. It is entered as above, so its units count as sold and are not offered a second time. |
| after a lowering: more than it asked for | The rule decides anew, from the number that is there. |
| after a lowering: as few as it asked for, or fewer | Not known: the units may have been sold. No ledger row, so they count as sold. |
| after a `put_back`: anything else | It may have arrived, so it is not sent again. The stock is the shop's; a person sets the number in Shopify if needed. |

Where it is not known, the app may offer too few of the owner's units, never
units that were sold. The product's page names the write and says what to do:
units that are still there are recorded as a purchase. An answer that comes
after a reading settled the write enters nothing a second time. The simulation
(`take_over_simulation_spec.rb`) loses one write in three.

### Purchases

**Who fills them: a person, until StoreMate is connected** (owner,
2026-12-10). Since #21 the app can ask StoreMate, where the owner's purchases are
kept, over an API; what is read is proposed at a take-over and used for the
stock file, and records no purchase
([StoreMate over its API](#storemate-over-its-api)). A purchase is
entered in the section "Shop" of a product ("Record the purchase": variant,
units, date, reference) or read from a file:

```bash
bin/rails stock:purchases FILE=purchases.csv                                  # what the file would record
bin/rails stock:purchases FILE=purchases.csv WRITE=yes BY=anna@example.com    # records the new rows
```

The file is CSV with a header line, or JSON (a list of objects), with the
columns `shopify_variant_id` (the number or the ID of the shop's variant;
`shopify_id` is taken too), or `sku` where exactly one variant of the shop
has it; `quantity` (or `amount`); `purchased_on` (or `purchase_date`,
`date`; `YYYY-MM-DD`); and `reference` (or `order_reference`), which a file
row must have. StoreMate's own `variant_id` is not the shop's and is not
taken. Each row is a decision of `Imports::Decisions` like one entered by
hand.

A purchase is voided, never deleted. A reference is recorded once per source
and variant: the same row again records nothing, the same reference with
other numbers is refused until the first is voided. Which purchases count
(`ShopVariant#purchased`): for a variant the import created, every one,
whatever its date, because the shop had no unit of it before that a
purchase could be counted twice against; for a variant that was taken over,
those from the day after the take-over on, because the units the owner had
until then were stated with it. One dated before a take-over is kept and
not counted, and the page says so.

A purchase is dated as the owner counts days, in the shop's time zone
(`BUSINESS_TIME_ZONE`, `FeedSettings.business_day`): one dated after today
there is refused, by hand and from a file, and the day of a take-over is its
day there. In the first hour of a day in Berlin (two in summer) the UTC day
is still the one before; it is not the one that counts.

### StoreMate's export

The page "Purchases" (`/admin/storemate_uploads`)
takes StoreMate's own purchases export
([#107](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/107)).
It shows what the owner has, unit by unit, and proposes that number at
[Taking the stock over](#taking-the-stock-over). It records no purchase and
writes no stock; recording for the variants the import keeps already is part
2 of #107 and not built. `bin/rails stock:purchases` refuses this export: it
would record the whole amounts.

**What a person does.**

1. Makes the two files in StoreMate, right before the upload: the purchases
   export, and "sold and not linked yet" (below; optional).
2. Uploads them. The page of the upload shows the numbers and the lists.
   Nothing counts yet.
3. Says for each warehouse whether it counts, once per name. What is saved
   holds at once and for every upload, the one in use as well.
4. Presses "Use this export". It replaces the one in use.
5. Takes the stock over on a product's page, where the field has the
   proposal. The number stated there is the person's.

**An export gets old.** What was sold after it was made is not in it. The
pages and the line at "Take the stock over" say so with its day, and after
24 hours as a warning; they count from the older of the two files. Where the
two are more than a day apart, the upload's page says that too. Neither stops
anything.

**What is free** (owner, 2026-12-22): a unit no sale is linked to, in a
warehouse that counts. The warehouse for goods sent to customers and
"Waiting for Payment" do not count. The page preselects "left out" for these
two, compared by their letters alone, and, while nobody has decided about any
warehouse, "counts" for every other; a decision is saved by a person all the same
(`storemate_warehouses`), and a name without one counts nothing and stops
the confirmation. A warehouse renamed in StoreMate is a new name.

Per variant (`Stock::Storemate::Holdings`):

    proposal = free units − units sold and not linked yet, at least 0

| Example | Export | Proposal |
| --- | --- | --- |
| goods sent without a linked sale | 8 units: 6 sent (4 with a sale, 2 without), 2 on a shelf without a sale | 2 |
| pre-orders not delivered yet | 4 units on a shelf, 3 with a sale | 1 |
| more sold than bought | 2 free, 3 sold and not linked yet | 0, "1 owed" |
| a sale without a variant | 2 free, 1 of the product sold without a variant | 2, with a warning |
| no second file | 2 free | 2, "sales not linked yet are not known" |

Nothing is proposed where the export names no purchase of the variant, where
StoreMate has no unit of any of them (the file cannot say what is left of
them), and while a warehouse has no decision.

**Which variant a purchase belongs to**, the first that applies: a variant
deactivated in StoreMate, or none, matches nothing; the shop's number of the
variant (`shopify_variant_id`), where the import knows that variant; without
such a number the SKU, only where one of StoreMate's variants in the file and
one variant the import knows have it, the row names no other product of the
shop (`shopify_product_id`), and no purchase names that variant of the shop by
its number for another of StoreMate's. A title never matches. A proposal that
rests on a SKU says so. A row that did not read may name any SKU: where there
are such rows, the upload's page and the line at the take-over say how many.
The match is made when a page is shown, so that a product linked later is
found in the same upload.

**What is kept** (tables `storemate_uploads`, `storemate_purchases`): per
purchase its number, StoreMate's and the shop's numbers of the product and
the variant, the SKU, the titles, the date, the order reference, the amount,
and per warehouse how many units have a sale, a closed sale or none. Not
kept, not logged and not shown: the file and its name, customers, sales,
links, tracking numbers, carriers and prices. The files are read in the
request that uploads them and are gone when it ends. The rows of two uploads
exist at most, the one in use and one that waits; the row of an older upload
stays with its counts.

**What is refused.** A file above 20 MB, one that is not UTF-8 or not a
readable CSV, one without the columns the import reads or without a purchase,
one with such a column twice, one that names a purchase twice, one with more
than 20,000 purchases or 50,000 lines, and one with a row of more than 200
columns or 1 MB; the rows are measured before the parser builds one. A
row that does not read, or whose units do not agree with the export's own two
counts (`units_count`, `units_linked_to_sales`), or with a unit that names a
sale in a form the import does not know, is left out and listed with its
line. An upload without one purchase that was read cannot be put in use. A wrong value in the second file refuses the upload: a sale that is
left out would make a unit look free.

**The second file**, `unlinked_sales.csv`: what StoreMate sold and has not
linked to a unit yet. For StoreMate's production console; it only reads.
Paste it and save the printed lines:

```ruby
require "csv"
ActiveRecord::Base.transaction do
  ActiveRecord::Base.connection.execute("SET TRANSACTION READ ONLY")
  statuses = Sale::ACTIVE_STATUSES + %w[on-hold pending partial-shipped]
  linked = "(SELECT COUNT(*) FROM purchase_items WHERE purchase_items.sale_item_id = sale_items.id)"
  open = SaleItem.non_installment.joins(:sale, :product)
    .where(sales: { status: statuses }, products: { non_catalog: false })
    .where("COALESCE(sale_items.qty, 0) > #{linked}")
  sums = open.group("sale_items.product_id", "sale_items.variant_id").sum(Arel.sql("COALESCE(sale_items.qty, 0) - #{linked}"))
  at = Time.current.utc.iso8601
  puts CSV.generate { |csv|
    csv << %w[product_id variant_id sold_not_linked exported_at]
    sums.sort_by { |(product_id, variant_id), _| [ product_id, variant_id.to_i ] }.each do |(product_id, variant_id), units|
      csv << [ product_id, variant_id, units.to_i, at ]
    end
  }
end
```

It names no customer, no order and no price, and it writes whole numbers:
the import refuses any other. As built, it counts the lines of the sales in
StoreMate's active states (`Sale::ACTIVE_STATUSES`) and in `on-hold`,
`pending` and `partial-shipped`, which that list lacks: a unit that waits for
its payment is the customer's already. Completed, cancelled, failed,
refunded, draft and trashed sales stay out, and so do instalment follow-ups
and shipping or payment lines. It has not been run yet.

### StoreMate over its API

The owner asked on 2026-12-30 for StoreMate's API in place of the CSV files,
and said that with it the goods are kept only in StoreMate
([#21](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/21)).
Three parts are built: the app reads StoreMate's units and keeps the reading;
a person can put the readings in the place of the uploaded export for the
proposals at a take-over and the stock files; and the app counts the own units
of each variant by them and shows the number beside its own
([What StoreMate says, variant by variant](#what-storemate-says-variant-by-variant)). Until somebody does, the export
counts as before. **No stock moves by it**: a person states the number at a
take-over, and a person imports a stock file. What follows below is as built;
nothing of it is the owner's word but the two sentences above.

StoreMate's side of it does not exist yet. The path and the names of the
fields are in one file, `Stock::Storemate::Format`: a change over there is a
change of that file and of nothing else.

**The settings.** The first three are needed for a reading; without one,
nothing is asked and the task says which is missing.

| Setting | What it is |
| --- | --- |
| `STOREMATE_READING` | Whether StoreMate is asked. Off by default. |
| `STOREMATE_API_HOST` | The host name alone. An owner switch: it decides who receives the token. |
| `STOREMATE_API_TOKEN` | A secret, in the environment only. |
| `STOREMATE_SOURCE` | What counts: `upload`, the export a person confirmed (the default), or `api`, the last good reading. The page "Purchases" changes it with one button. |

**One place says what is in force** (`StoremateUpload.in_force`): the upload in
use or the kept reading, never both and never one in place of the other. Where
the API counts and there is no reading, nothing is proposed and no file is
made. The other source goes on as it is: an export can be uploaded and
confirmed, StoreMate is read, and the page says which of the two is in use.

**The task.** `bin/rails storemate:read`, from Heroku Scheduler every hour at
:20. It sends one GET with the token in the `Authorization` header to that
one host and follows no redirect. The answer may have 20 MB, and the app waits
at most 60 seconds for the next part of it; a failure on the way is tried once more, a refused token is not. One
reading runs at a time (`Stock::Storemate::ReadingLock`); an upload does not
wait for it. The task ends with an error where StoreMate should have been
read and was not. Before StoreMate it reads the shop's numbers, and afterwards
it counts the own units (the next section). The button "Read StoreMate again" on the page "Purchases"
queues the same work as a job (`StoremateReadingJob`), never retried; the
page looks for the answer for three minutes.

**What is kept.** The same two tables as for an upload, in rows of their own
(`source` is `api`):

| Kept | Where |
| --- | --- |
| Per purchase: its number, whether it is paid, StoreMate's and the shop's numbers of the product and the variant, the SKU, the titles, the date, whether the variant is deactivated, how many units it lacks, and per warehouse (number and name) how many units have a sale, a closed sale or none | `storemate_purchases`, of the last good reading and of the one that waits |
| The units sold and not linked yet, per product and variant, and the titles that name them | the reading's row |
| When StoreMate made the answer, until when it knows the shop's sales, and how many orders it could not load | the reading's row |
| A refused reading: when, and one sentence why | a row of its own |

A field the format does not have is not kept, not logged and not named,
and neither is a value of a wrong field: the sentence of a refusal has the
list, the number of the entry and the name of the field.

One field may be left out, as the first version of the endpoint does: whether
the variant is deactivated (`variant_deactivated`), in `purchases_without_units`
alone. What the units of the purchase say holds then. Without a unit the
variant is taken for an active one, so that it has a doubt and no number.

**The states of a reading.** `kept` is the last good one, and there is one.
`waiting` is one far from it that a person has to answer; there is one at
most. These two have their purchases. `passed` is one a newer one took the
place of, `left` one a person left alone: their counts stay, their rows are
deleted. `refused` had an answer that was not taken, or none. They are other
states than an upload's, and the database holds the two apart: no code that
asks for the upload in use, or the one that waits, can find a reading. 48 rows
of `passed`, `left` and `refused` are kept, two days of hourly readings; older
ones are deleted, but for those a stock file or the log of a take-over names.

**A reading far from the one before it waits.** Where the units, or the free
units less those sold and not linked yet, are more than 20 % more or fewer
than in the kept reading, both counted by today's decisions about the
warehouses (`Stock::Storemate::Figures`), the new one waits and the kept one
stays in force. The page "Purchases" shows both side by side, with two
buttons: "Use this reading" and "Leave it". The next good answer takes the
place of the one that waits; one near the kept reading is taken as always. The
first reading never waits. An answer a person left alone does not wait again
while StoreMate says the same, until the kept reading is a day old: from then
on nothing is in force anyway, and the page asks again.

**The warehouses go by StoreMate's number.** A decision for the readings is a
row of `storemate_warehouses` with `warehouse_id`; those without it are the
uploads', by the name. A decision by name is taken over once for the
warehouse of a reading that has exactly that name, not where two have it, and
follows the one by name until a person decides for the warehouse itself. It is
taken over with every good answer, also one that says the same as before. A
warehouse left out by its name is never preselected as counting. A renamed warehouse keeps its decision, and the page says how it was called.

**One warehouse without a decision holds up only its variants.** An upload
with one proposes nothing at all, because a person looks at each upload. A
reading comes every hour, so only a variant with a unit without a sale in
such a warehouse waits. The page names the warehouse and how many variants
wait.

**A doubt instead of a number.** For a variant the first of these that
applies means: no proposal, with the reason beside it. The stock file leaves
such a variant out ([The stock file](#the-stock-file)).

| Doubt (`Holdings::DOUBTS`) | What it means |
| --- | --- |
| `old` | StoreMate knew the shop's sales until more than 24 hours ago, or does not say until when. |
| `undecided` | A unit of it without a sale is in a warehouse nobody decided about. |
| `units_missing` | StoreMate has fewer units than were bought, all or some. |
| `units_unassigned` | A purchase names the product or the SKU, may have a free unit, and its variant cannot be told. |
| `sales_unassigned` | It has free units, and units of the product were sold without a variant, or on a variant the app cannot match, also under another of StoreMate's products (below). An upload shows these sales as a warning and proposes all the same (FD). |

**How old a reading is** goes by StoreMate's own word, until when it knows the
shop's sales, not by when it was read. For the comparison with a reading of
the shop five minutes are taken off: a variant with free units is in a stock
file only where that is not before the shop was read.

**Orders StoreMate could not load stop nothing.** A unit sold with one of them
looks free. So their number is said wherever the numbers of the reading in
force are used: on the page "Purchases", on "Take the stock over", at the
take-over on a product's page and on the page of the stock files.

**A sale under another of StoreMate's products** (`Stock::Storemate::SalesElsewhere`).
StoreMate may have one variant of the shop twice. A sale not linked yet that
names the shop's variant by its number, under another entry than its
purchases, is a doubt (`sales_unassigned`), here and in the stock file. Where
the sale has no number of the shop, the purchases of its product in StoreMate
tell it: by the product of the shop they name, or, for the same variant in
StoreMate, by their SKU. An open sale has neither of its own, so one without a
number of the shop and without a purchase is not noticed.

**The same answer again** makes no new row: the times and the number of orders
StoreMate could not load move on the row there is. Whether it is the same
does not depend on the order of the entries.

**What is refused**, always as a whole. The last good reading stays as it is.

| Refused | Why |
| --- | --- |
| No answer, a redirect, any status but 200, more than 20 MB, not JSON | There is nothing to read, or a part of it. |
| A list with another number of entries than `meta` says | A part would look like fewer units. |
| A field that is missing or of the wrong kind | One unit left out makes the numbers wrong. |
| A unit, a purchase without units, or a product and variant sold and not linked, named twice | It would count twice. |
| Units of one purchase, or of one warehouse, that disagree about it | One of them is wrong. |
| More than 20,000 purchases, the limit of the export too | They would not fit the memory of the smallest dyno. |
| A unit with a sale's status and no linked sale | It might look free. |
| An answer whose time is more than 15 minutes from now, or before the last good one's | It is not today's state. |
| Sales known until a time after the answer was made | The time is what later parts rest on. |
| No unit at all, where the last good reading had some | StoreMate did not lose everything in an hour. |

**Where it shows.** The page "Purchases": which source is in use, the last
reading, until when StoreMate knew the sales, what the last try brought, and a
reading that waits; its numbers are added up in the database, and it loads no
purchase. A reading has a page of its own (`/admin/storemate_readings/:id`)
with the warehouses and the same lists as an upload, and one more: units sold
whose variant is not clear. `ops:check` has the section "StoreMate": whether it is
read, when it was last asked, what came of it, which good reading stands,
which source counts, and whether a reading waits. The log has one line per
reading, `stock.storemate_reading`, with counts and a code, and one per
answer of a person, `stock.storemate_reading_answered`.

**Memory and space** (measured on 2026-12-30 on a Mac with made-up answers,
not on a dyno): an answer of 20,000 units in 5,000 purchases has about 12 MB
and is read in under two seconds. The process grows from about 140 MB to about
260 MB, to about 290 MB at the third reading in one process, and to about 320
MB where every unit is a purchase of its own. An answer of 20 MB took about
290 MB; the most that was measured is 414 MB, with far more purchases than
are taken today. The rows of 5,200 purchases take about 9 MB with their indexes.
A page that shows proposals or lists reads every purchase in force, as with an
upload: at 5,000 purchases that takes about 40 MB, at 20,000 about 100 MB. The
totals of the page "Purchases" take 15 and 35 MB.

### What StoreMate says, variant by variant

As built (#21, part 3): the app works out how many own units each variant
whose stock the import keeps has according to StoreMate, and shows it beside
what the import counts itself. **It is only shown.** The stock rule, a dry
run, a write, a proposal, a stock file and the daily report read none of it.

**When it is counted.** `bin/rails storemate:read` and the button "Read
StoreMate again" do three things, one after the other, under the lock of the
readings (`Stock::Storemate::CountedReading`):

1. The shop's numbers of the variants the import keeps are read, by queries
   (`Stock::Reconciliation`). Without such a variant the shop is not asked.
2. StoreMate is read, as described above.
3. The own units are counted (`Stock::Storemate::Counts`).

Where the shop cannot be read, StoreMate's reading is kept all the same and no
count changes. A single variant whose number the shop did not state keeps the
count it had. Only the kept reading is counted, never one that waits, was
left alone or refused. Whether the export or the API is chosen as the source
(`STOREMATE_SOURCE`) plays no part: the comparison is there to be looked at
before anybody chooses.

**A reading a person takes** with "Use this reading" is counted at once
(`CountedReading#use`), from the database alone: neither the shop nor
StoreMate is asked. Counted are the variants whose number the shop stated at
or after `S`. That is so where the shop was read right before that reading, as
always. What the shop sold since is taken off as far as its numbers tell, like
after every count. The others keep the count they had, with the remark
`not_counted_yet`, until the next reading.

**The count.** `S` is the time until which StoreMate certainly knew the shop's
sales: its own word less five minutes (`StoremateUpload#as_of`).

    own = free - (sold now - the lowest "sold" since the number that held at S)

`free` are StoreMate's free units less those sold and not linked yet, also
those sold under another entry of StoreMate's that names this very variant of
the shop. Such a sale stays a doubt (`sales_unassigned`), and at a take-over
nothing is proposed then. Where that entry's own purchases belong to another
variant of the shop, the sale is taken off both: too few, not too many. What is
taken off are the sales StoreMate may not know. A sale it knows already may
be taken off once more, until its next load: that offers too few and heals by
itself. The lowest "sold" counts and not the first, because after a cancelled
order and a new one StoreMate may know the first alone.

The number shown is the one of now: a sale the shop reports after the count is
taken off at once, without a new row. The exception is a stock write
[without an answer](#a-write-without-an-answer). Until it is settled, nobody
knows whether a lower number is a sale or the write. A sale in that time is
taken off as far as the number shows it either way, and the rest once a reading
settled the write. **So a count does not hold while a write has no answer**
(`ShopVariant#stock_unanswered?`).

**The log of the shop's numbers** (`shop_quantities`). One row per number the
shop stated of a kept variant and its time: the number, what was sold by it
(what the import had offered less the number), and since when the shop has it.
`ShopVariant#record_shop_quantity!` writes it and nothing else does. A write of
the import moves the offer and the number together, so "sold" stays the same.

Some numbers say nothing about what is sold now. They still say how few were
sold at their time, and that is what the lowest "sold" needs. They are logged
at their own time, marked `lowest_only`:

* a number older than the one known: a webhook that came late. So it makes no
  difference in which order the shop's webhooks arrive;
* a number that came while a write had no answer. Where the shop refused the
  write, the number is logged for "sold now" as well, as soon as the refusal is
  there;
* a number from before the last write in the ledger, where a reading began
  before the write or a webhook came after it.

Their "sold" is that of the ledger at their time. Within two minutes of a
write, or while one has no answer, it is not certain whether the number is from
before the write or from after it. The lower "sold" counts then: that takes off
more, never less. "Sold now" comes from the last row that is not marked, or
from the newest one where that has more. A number from before the take-over is
not logged.

The shop's times have whole seconds. Of two numbers of one second that
webhooks brought, nobody knows which came last, so both stay and the larger
difference is taken off, until the next reading of the shop leaves one.

"Sold" may be below 0 in the log, where the shop has more than was offered
(somebody raised the number in the shop). The stock rule reads that as
"nothing sold". The log keeps it, so that a sale behind such a number is seen.

**When a variant has no new count.** It keeps the count it had, which goes on
losing what the shop sells; one that never had a count is listed with the
reason (`Comparison::REASONS`):

| Reason | What it means |
| --- | --- |
| `no_reading` | StoreMate has not been read yet. |
| `sales_unknown` | StoreMate does not say until when it knows the sales. |
| `kept_since` | `S` is before the take-over, or before the import created the product. |
| `no_number` | No number of the shop is known that held at `S`. |
| `not_counted_yet` | The last reading did not count it: the shop could not be read right before. Shown also where StoreMate's sales are known until the same time as before. |

After a stock was given back and taken over again, everything starts anew: the
ledger does, so older rows of the log and older counts are of another one.

**A doubt never raises and never hides a fall.** The doubts are those of
[StoreMate over its API](#storemate-over-its-api) without `old`, which says
nothing about the units. With one, the count is the smaller of

* what counted before, less the sales since; before the first count, what the
  import counts itself;
* the most the reading allows: the free units and those in a warehouse nobody
  decided about, less the same sales. Units StoreMate lacks, and units of a
  purchase whose variant cannot be told, are not added.

**What is kept** (`storemate_counts`): one row per variant and change, with the
free units, the sales taken off, the own units, the doubts and, in doubt, the
two numbers above. While StoreMate comes out the same, only the times of the
last row move. 30 rows per variant stay. Of the log stay the row that held at
`S` and all later ones; of those older than two days only that one and the one
with the lowest "sold", so that a StoreMate silent for months costs next to
nothing. What is taken off can grow by that and never shrink.

**Where it shows.** The page "Purchases" says how many variants differ, are in
doubt and have no count. "Show the comparison" (`/admin/storemate_counts`)
lists them, 50 a page, those that differ first and the widest apart on top:
what the app counts and from what, what StoreMate says and from what, and the
doubt or the reason. Above them it names the orders StoreMate could not load: a
unit sold with one looks free. The database adds it up (`Stock::Storemate::Comparison`);
no purchase of StoreMate's is loaded. Neither number is shown below 0. There is
no button that writes. `ops:check` has the line "Own units by StoreMate"; it
marks a count that is more than 3 hours old while the reading is on, and never
a difference. The log line is `stock.storemate_counts`, with counts, or the
class of an error.

**What it cannot see.** In each of these cases it can be a unit too many:

* A cancelled order and a new one between two looks at the shop, where no
  webhook tells of them: the shop's number is then what it was. With the
  webhooks subscribed it is seen as soon as both arrived, in whichever order.
  Not where the shop gives both the same second: the next reading of the shop
  leaves one number of that second.
* A number somebody raises by hand after a sale StoreMate does not have yet, or
  names no variant of.
  With 3 units, one sold and the number set back to 3, the count is 3 and 2 are
  there: the raised number looks like a unit that came back. Once StoreMate has
  the sale with its variant, it is right again.
* A unit that is gone outside the shop, while a sale of the product names no
  variant in StoreMate. The doubt keeps the count from rising, but nobody can
  say of which variant the sale is, so it is not taken off, and the most the
  reading allows is one too many.

### Taking the stock over

The stock of a product the shop had stays the shop's until a person takes it
over (owner, 2026-12-10). A dry run of keeping the stock reads what the shop
has of each of its variants; within the 30 minutes after it the section
"Shop" offers "Take the stock over" with the owner's own units for each
variant (0 where everything on offer is the supplier's pre-order). Where an
export of StoreMate, or a reading of its API, is in use, the field has its
proposal and a line says where the number comes from (see
[StoreMate's export](#storemates-export) and
[StoreMate over its API](#storemate-over-its-api));
the person states the number, and the log keeps what was proposed. The
decision rests on exactly the reading the page showed: what the shop had then
counts as offered, the stated units as bought, and purchases from the next
day on count as well. From then on the rule keeps the variant's stock. Its
price, but for a discount a person enters (see [Discounts](#discounts)), its
cost and everything else stay the shop's.

### Taking over many

The fifth pull request of the revised plan of
[#51](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/51)
(section (d), as built). "Take the stock over"
(`/admin/shop_inventory/take_overs`, linked from "Take in for the stock")
shows the products [taken in for their stock](#taken-in-for-the-stock) whose
stock is still the shop's, 50 a page. **It writes nothing to the shop.**

**First the numbers.** "Read the shop's numbers" queues one reading of the
stock levels of exactly these variants (`StockReconciliationJob`, told
`awaiting: true`; queries only). A number counts for 30 minutes, as on a
product's page. A product with a variant whose number is older, or missing,
has no tick and no field, and the page says so.

**What a row shows** (`OlderProducts::TakeOvers`), per variant:

* what the shop has now, and when it was read;
* what the supplier's listing says;
* a field for the owner's own units, with a proposal and its reason: the
  units free in StoreMate's export in use, less those sold and not linked
  yet; 0 where the export names no purchase of the product. No proposal
  where there is no export, where it is more than a day old, where one of
  its warehouses is not decided yet, where the units are open, and where it
  names the product with a variant it cannot tell. Where the API counts, one
  warehouse without a decision holds up its own variants alone, and each
  doubt of [StoreMate over its API](#storemate-over-its-api) has its sentence;
* what the rule would make of the shop's number without own units, and that
  with own units exactly these are offered (`Stock::Policy`, asked as a run
  asks it);
* a remark where StoreMate has more free units than the shop offers: one may
  have been sold and not booked yet. That is how one unit would count twice.
  The number stays proposed, and "Tick all on this page" leaves the product
  out: it needs a tick of its own;
* a remark where the shop sells the variant at 0 too, or does not count its
  stock: a 0 does not stop the sale there. The import changes neither.

Those on offer without a supplier come first, then the others on offer, then
those at 0. Nothing is ticked beforehand.

**The save** (`OlderProducts::TakeOverRequests`) takes over the ticked
products, each in a transaction of its own, by the decision a product's page
uses (`Imports::Decisions#take_over_stock`). A row carries a signature of
what it showed: the shop's numbers and their times, what the supplier says,
the proposals and the outcome. Where anything of it is another by then, or a
number is older than 30 minutes, the product is left alone and named; the
others are taken over. The same form sent twice counts nothing twice.

**Who writes it.** A person's maintenance run, or the scheduled run where the
owner released the stock (`IMPORT_AUTOMATION_STOCK`), within its limits; the
page says which holds now. The first scheduled runs after 50 take-overs
together, by the default limits (10 products a run, 40 a business day, cuts
to 0 not counted, 10 listings read a run), as
`spec/services/stock/take_over_simulation_spec.rb` plays it: of 14 products no
longer delivered, 20 with more than two on offer and 16 at 0 that the supplier
delivers, the first run sets ten to 0, the second the other four to 0 and
cuts six to two, the third cuts ten, the fourth cuts four and refills six, the
fifth refills ten. The sixth has nothing to do. Nothing is refilled before
what lowers is done.

**How many it carries.** What the supplier says is known for
`STOCK_SUPPLIER_MAX_AGE_HOURS` (72), and the daily run reads at most
`STOCK_CHECK_BATCH_SIZE` listings behind the stock a day (40). So about 120
listings can be kept known; above that some go unknown, and their stock then
stays as it is, also where the supplier sold out. The page counts this and
warns before a take-over that would go past it. Where the daily run cannot
read every listing, those behind created products come first, then those
behind a product taken over that is on offer, then those at 0
(`Stock::SupplierCheck`).

**What the app cannot see.** Sales are read from the shop's numbers. Where
somebody else raises a number (a cancelled order, a person, another program),
a sale behind it stays hidden. "Products" and the daily report count the
variants whose number is above what the app
last wrote. A number a person types in Shopify looks like units that came back,
and the app cannot tell the two apart. A number the app and
another program both write is stopped after six writes a day (`restless`).

### Giving the stock back

The undo of a take-over, per product, on its page: "Give the stock back"
(`Imports::Decisions#give_stock_back`), for every variant of it. **It undoes
what the app changed and nothing else**: the shop gets what it had at the
take-over, less what was sold since (`Stock::Policy.put_back`), never below 0
and never more than it had. With 5 in the shop, cut to 2, and one sold: 4.

* Where the app changed nothing, the stock is the shop's again at once: by the
  ledger, with the shop's number read after the app's last write, and with no
  write [without an answer](#a-write-without-an-answer) still open. Whatever
  the shop has then stays, also more than at the take-over: those units are
  not the app's.
* After a cut without an answer that the shop's number may show, nobody knows
  whether the units were taken away or sold. They count as sold, so the number
  stays, and the page says what the shop had and to compare it in Shopify.
* Otherwise the next maintenance run writes the number, a person's or the
  scheduled run's, as a compare-and-set, and enters it in the ledger as
  `put_back`. It is sent again only where the shop refused it, or where its
  number shows that nothing arrived. Until then the variant is still kept, the rule no longer
  applies to it, and the page says "given back, not written yet". It is also
  done once the shop shows that number by itself.
* The units stated at the take-over no longer count (their purchase is
  voided). Other purchases stay recorded. No purchase is entered while it is
  being given back.
* Not written: a price, a discount, anything else of the product. The link
  and the pairs stay, so it can be taken over again. The link cannot be
  removed: the ledger's rows belong to it and are never deleted. So a wrong
  listing is not corrected this way; its stock then stays the shop's.
* Refused for a product the app created, and, for one taken in for its stock
  alone, while it has a discount: the regular price has to be back first.

What it puts back may be on offer although the supplier no longer delivers:
that is how it was before. The page shows each number before the button.

### The maintenance run

`Shopify::Push` with `maintain` (`MAINTAIN=yes`, or "Check stock and prices
(dry run)" in the admin interface) is a run of its own, like an activation:
the action `maintain` in `shop_pushes`, a dry run unless it was told to
write, written by the task, by `ShopPushJob`, and by the scheduled run where
the owner released the stock; that run is told to leave the values
(`values: false`): no `prices` step, no `warehouse_location` step but
["Released in China"](#released-in-china), and the note `values_left`.
Where the owner released the prices, the scheduled run makes further runs of
its own for them (`values: :by_itself`): no `stock` step and no reading of
the levels, and the note `stock_left` ([`IMPORT.md`](IMPORT.md), "The
prices, by themselves"). Read back. It creates
nothing and completes nothing. A run maintains or activates or replaces SKUs,
never two of these.

It reads the shop's product and the levels of its variants at the location
the import keeps the stock at (`StockLevels`, one query per 50 variants,
recorded), and sends:

| Step | What is sent | When |
| --- | --- | --- |
| `stock` | `inventorySetQuantities`, name `available`, reason `correction`, with `changeFromQuantity` and an idempotency key | For a variant the import keeps, where the rule wants another number than the shop has: one call per variant. |
| `prices` | `productVariantsBulkUpdate` | For a product the import created, while nothing blocks its plan: the plan's price where it is higher than the shop's (never a lower one: `price_kept`, a note), the cost where it differs, in either direction (owner, 2026-12-10). For a variant with a discount, of either origin: price and compare-at price as [Discounts](#discounts) says, in place of the upward-only price; of a product the shop had nothing else. |
| `warehouse_location` | `metafieldsSet` | For a product the import created, while nothing blocks its plan: the warehouse location the plan names, where the shop has another (goods in stock at the supplier: "Warehouse China", the entry `warehouse-china`). And for a product of either origin, whatever blocks its plan: from `in-production` to `warehouse-china` once its goods arrived ([Released in China](#released-in-china)). |

Never title, status, tags, template, images, description or translations,
and nothing of a product the shop had beyond its stock, "Released in China"
and the discounts a person entered for it.

**A stock write is a compare-and-set.** `changeFromQuantity` is the number the
run read moments before; when a sale came in between, the shop refuses the
write (`CHANGE_FROM_QUANTITY_STALE`), nothing is entered in the ledger, and
the run ends `incomplete` with `stock_changed_meanwhile`: the next run reads
again. The idempotency key (one per run and inventory item, required by the
API since 2026-04) makes a repeated request of the same run harmless.

**A refill needs a fresh reading of the supplier** and a plan nothing blocks,
with two exceptions: the hold `stock_only` (#51), and the open review of a
product this run reads as active in the shop (`review_open`, #182).
Lowering the stock and offering the owner's own units need neither: the shop
must not go on selling what the supplier no longer delivers, whatever else
the prepared product waits for. A lowering for a listing that sold out,
closed or is gone rests on the last reading and reads nothing. The run works
from the shop's variants, not from the plan's, so it lowers the stock of an
excluded product too: one whose listing is gone is excluded
(`supplier_delisted`). A price, a cost and the warehouse location the plan
names wait for a plan nothing blocks, and so does the start of a discount of a
product the import created, but not its end (owner, 2026-12-13: the end of
a discount is always written; for a product the shop had, the plan plays
no part for discounts). All of them need the shop's references,
which name the location the stock is kept at: a run that found them missing
or too old and could not read them again writes nothing (see
[Read again by a push](#read-again-by-a-push)).

A pre-order whose goods are in stock now stays in Seal's instalment plan
(owner, 2026-12-30, #22), and no run says anything about it. Nothing is sent
to Seal, whose API has no call that takes one product out of a rule.

A write from the admin interface rests on its dry run, like every write
from there, and so does a write of the scheduled run, on a dry run of the
same run: the run reads again and sends nothing when what it would send is
not what the dry run showed (`preview_outdated`: a sale, a purchase, a new
reading). A write of the task reads and decides in the same run. Either way
the numbers it wrote, and the prices and compare-at prices, are read back
afterwards (`differs_after_write`), and then the warehouse location by a
query of its own (`warehouse_location_not_shown`).

| Code | Blocks | Meaning |
| --- | --- | --- |
| `nothing_to_maintain` | yes | The shop has no product for this one yet: it is pushed first. |
| `stock_location_unclear` | yes | The shop has not exactly one active location of its own. |
| `shop_product_missing` | yes | The shop no longer has the linked product. Nothing is created again. |
| `preview_outdated` | yes | What the run would send is not what the confirmed dry run showed. |
| `plan_blocked` | no | Something blocks the plan (also `shop_not_read`: the shop's products were not read completely, and the detail says why): no refill, no price, no cost and no warehouse location the plan names ("Released in China" for goods that arrived is set), and for a product the import created no discount is started or followed. The end of a discount is written all the same, and a discount of a product the shop had does not wait (owner, 2026-12-13). |
| `stock_not_taken_over` | no | The shop had the product, and no person took its stock over. |
| `stock_not_recorded` | no | A variant the import created whose starting stock is not known: it is not kept. |
| `stock_location_changed` | no | The import keeps the variant's stock at another location than the shop's one location now. |
| `stock_item_missing`, `stock_not_at_location` | no | The shop no longer knows the variant's inventory item, or keeps no stock of it at the location. |
| `refill_waits`, `supplier_unknown` | no | See [The rule](#the-rule); nothing is written for the variant. |
| `successor_proposed` | no | The variant, the supplier's sentence, and that nothing is lowered or refilled until the proposal of a successor listing is decided. |
| `price_kept` | no | The shop's price is above the plan's and stays (not noted for a variant with a discount). |
| `compare_at_in_shop`, `discount_changed_in_shop`, `discount_not_below_price`, `discount_variant_missing` | no | See [Discounts](#discounts); nothing of that variant's price is written. |
| `review_open` | no | The product is active in the shop and its review is open (#182): the stock is kept, a refill included; no price or cost is written, and no discount is started or followed. |
| `stock_changed_meanwhile` | no | A write was refused because the shop's number changed; the run is `incomplete`. |
| `differs_after_write` | no | The shop does not show what the run wrote; the run is `incomplete`. |
| `warehouse_location_changed_meanwhile` | no | The shop refused the warehouse location (`STALE_OBJECT`), because the value changed after it was read; nothing was written over it, and the run is `incomplete`. It says nothing of the stock. |
| `warehouse_location_not_shown` | no | The shop accepted the warehouse location and does not show it, or it could not be read; the run is `incomplete`. It says nothing of the stock. |
| `values_left` | no | A run that leaves the values (the scheduled run's, `values: false`): price, cost and discounts are left as they are, and so is every warehouse location but "In Production" for goods that arrived; a person's maintenance run writes them, or the scheduled run's run of the prices. |
| `stock_left` | no | A run of the prices alone (the scheduled run's, `values: :by_itself`): the stock is left as it is. Every such run says so, whatever stopped it: its rows are told apart by it (`ShopPush.keeping_stock`). |
| `prices_wait` | no | A run of the prices of a product the import created whose plan something blocks: no price, cost or warehouse location is written and no discount starts or follows; the end of a discount is written. |
| `cost_kept` | no | A run of the prices: the shop's cost is not the one the import wrote last, and stays. A person's maintenance run writes the plan's. |
| `place_kept` | no | A run of the prices: the shop's warehouse location is not the one the import wrote last, and stays. A person's maintenance run writes the one on the product's page. |
| `scopes_missing` | yes (a write) | The shop has not granted `read_inventory`, `write_inventory` or `write_products`. |

### Released in China

The owner's wish (2026-12-29, #168): „"IN STOCK" bei FNC sollte bei uns
gleich zu "Released in CHina" werden". The supplier's listing is in stock,
and the shop's product has the warehouse location "In Production" (the
entry `in-production`): the maintenance run sets it to "Released in China"
(the entry `warehouse-china`). The step is `warehouse_location`, planned in
the dry run, sent with `metafieldsSet`, read back and recorded like every
other; its `about` carries `"rule": "goods_arrived"`. The rest is as built,
not the owner's words:

* **Whose products.** Those the import created, and those whose stock a
  person took over (a variant the import keeps and is not giving back), a
  product taken in for its stock alone included. Not a linked product
  nobody took over.
* **When the goods arrived** is `Imports::GoodsArrived`, from the database:
  the primary listing was read as `in_stock`, is not gone, and its latest
  reading did not fail. The shop has one warehouse location for the whole
  product, so nothing is said where a part of it is a pre-order: the title
  says so, or a version or an add-on behind a variant does, by its listing
  or by the words of its option. An active variant counts, and so does one
  that is excluded or withdrawn while the shop has it (`shop_variants`). One that
  stayed with an earlier listing (#170) counts only while that listing is
  offered: closed, gone or sold out, it is no pre-order. How old the reading is plays no
  part: a listing that could not be read, closed or is gone says nothing.
* **Only from `in-production`**, compared with what the run has just read
  of the shop's product. No value, "Warehouse Germany", "Container Shipped"
  or a value the app does not know stays, and nothing ever goes back to "In
  Production" by itself: a listing that is a pre-order again changes
  nothing. A run that writes reads the product again first. Where the step
  is not what the dry run showed, a run of this step alone sends nothing
  (`preview_outdated`). The scheduled run's write of a stock leaves the
  step out and sends the stock: the warehouse location never holds a
  lowering back.
* **A value set in between is not written over.** The value is read with its
  digest (`Metafield.compareDigest`), and `metafieldsSet` sends the digest
  along (`MetafieldsSetInput.compareDigest`, `null` where the shop has no
  value). Shopify's documentation of 2026-10 says: the value is set only
  where the stored one matches the digest; otherwise the answer is a user
  error, `STALE_OBJECT` ("The metafield has been modified since it was
  loaded"), and nothing of the call is saved. The run then ends
  `incomplete` with `warehouse_location_changed_meanwhile`. That is no
  failure and no try, and the next run reads again.
* **Both entries must be in the latest reading** of the shop's entries.
  Where one is missing nothing is written and none is created.
* **A plan that is blocked does not hold it back**, like a lowering of the
  stock. A place a person set on the product's page, and so locked, is
  obeyed.
* **Not by itself for a product that is paused or excluded**, by a person or
  by the import. Its stock is kept as before. A person's own run sets it.
* **A person's maintenance run** of a product the import created goes on
  writing what the plan names, also over another value. One thing is new: a
  plan that still names "In Production" for goods that arrived was made
  before they did, and does not take "Released in China" back.
* **By itself, once per arrival.** The scheduled run (`values: false`) does
  not write again where the shop had "Released in China" since the goods
  arrived (`shop_products.warehouse_location_released_at` against the
  feed's latest change to `in_stock`): a person set "In Production" back,
  and is not fought every hour. The next arrival moves it again, and a
  person's own run offers it at any time. A write that did not get there is
  tried on another business day, three times per arrival
  (`ShopProduct::PLACE_TRIES`).
* **Apart from the stock.** The step comes last in a run. Where it fails the
  run is `failed`, and the stock it wrote is read back all the same; where
  the shop does not show it the run is `incomplete` with
  `warehouse_location_not_shown`. Neither leaves the stock in doubt. Nor
  does it lift a doubt: where the shop does not show the stock, the run is
  `incomplete` with `differs_after_write` whatever became of this step, and
  the product waits for a person.
* **The product's page says why**, in the section "Shop", while the listing
  is in stock and the shop says "In Production"
  (`Imports::Automation::PlaceCheck#outlook`): the stock is not taken over,
  the product is paused or excluded, a try did not work, somebody set "In
  Production" again, or one of the next runs sets it.

`shop_products.warehouse_location` is the entry's ID as a run last read or
wrote it, `warehouse_location_read_at` when. Every run that reads the
product fills them: a push, its dry run, a maintenance run, and the
scheduled run's own query for many products (`Shopify::WarehousePlace.read`,
100 at once). What the scheduled run does with them, and its limits:
[`IMPORT.md`](IMPORT.md), "Released in China, by itself".

### Discounts

A discount is a fixed amount in euros off the price of one variant of the
shop, which a person enters in this application (owner, 2026-12-10;
[issue #14](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/14)).
The maintenance run writes the lower price with the regular price as the
compare-at price, which the theme shows crossed out, follows the regular
price while the discount is on, and puts the regular price back when it is
over. Nothing else lowers a price. The shop's discount codes and automatic
discounts are not meant and stay untouched: no discount scope, no discount
mutation.

**A person enters it per variant of the shop the import has paired**
(`shop_variants`): a product the import created has them from its
creation, a product the shop had from its first dry run of keeping the
stock. In the section "Shop" (`Imports::Decisions#set_discount`) a person
enters the amount, such as `50` or `49,90`, and optionally the last day; a
second entry changes the open discount in place, and "End the discount"
(`end_discount`) takes it back. Where the regular price is known (the
prepared price of a product the import created, or the regular price a run
recorded), the amount must be below it; otherwise the run checks it. Each
is a decision like the others: under the product's lock, logged, and a dry
run made before it no longer holds. The table `discounts` keeps one row per
variant and discount, at most one open per variant; a row is never deleted
and a closed one is not changed. The prepared price (`price_eur`) is never
touched: the amount stands beside it.

**The rule** is `Discounts::Policy`, numbers in and a decision out:

| The discount | The shop has | The run |
| --- | --- | --- |
| never written, not on | anything | nothing |
| never written, on | a compare-at price | nothing: `compare_at_in_shop`. A compare-at price the import did not write is not replaced (owner). |
| never written, on | no compare-at price | The regular price is the higher of the plan's price and the shop's; for a product the shop had, the shop's price. An amount not below it: `discount_not_below_price`. Otherwise it **starts**: the price is the regular price less the amount, the compare-at price the regular price. |
| written | a price or compare-at price other than the run wrote | nothing: `discount_changed_in_shop`, which names what the run wrote and what the shop has. Nothing is overwritten (owner). |
| written, on | what the run wrote | The regular price is the higher of the plan's price and the recorded one; for a product the shop had, the recorded one. An amount not below it: `discount_not_below_price`. The same regular price and amount: nothing. Otherwise it **follows**: both are written again. |
| written, not on | what the run wrote | It **ends**: the price is the higher of the plan's price and the recorded regular price (for a product the shop had, or while something blocks the plan: the recorded one), the compare-at price is removed. |

So the regular price of a product the import created rises as it does
without a discount, never falls, and the same amount comes off it. The
regular price of a product the shop had is the shop's price when the
discount starts, recorded and put back when it ends, and nothing else of
its price is ever written. A plan's price counts only for a product the
import created whose plan nothing blocks and has a row for the variant.

**A write without an answer** (as built). A request whose answer is lost
says nothing of what the shop did with it. So what is about to be sent (the
change, the regular price, the price and the compare-at price, with what
the shop had before) is committed on the discount right before the request
(`discounts.sent`, `sent_at`; `Discount#sent!`), as the stock's number is
([A write without an answer](#a-write-without-an-answer)), by a person's run
and by the scheduled one. An answer, a refusal included, clears it. Where
none came, or the process died, the next reading of the shop says what
became of it (`Discount#settle!`), a dry run's reading too, and whatever
blocks the plan:

| The shop has | Then |
| --- | --- |
| exactly what was sent | It arrived: it is recorded as written, and an end closes the discount. |
| exactly what it had before | It did not arrive: it is made anew. Within the first minute (`Discount::SETTLES_AFTER`) it may still arrive: nothing is written (`discount_unanswered`). |
| anything else | A person's: `discount_changed_in_shop`, which names what was sent and what was before. Once a person set one of the two in the shop, the run goes on. |

Until then the discount is due, it is never `lapsed`, and "End the
discount" keeps it open: nobody knows whether the shop has it. One a person
entered again while its end had no answer starts anew once the end arrived.

**While something blocks the plan** (owner, 2026-12-13: the end of a
discount is always written; for a product the shop had, the plan plays no
part for discounts): a discount of a product the import created is not
started or followed, since its regular price is the plan's, and a stop of
it is not reported; its end is written all the same, so that a discount
that is over does not stay in the shop. A discount of a product the shop
had starts, follows and ends whatever blocks its plan. `plan_blocked` says
which of the two applies (`Shopify::Maintenance#discount_moves?`).

**What a discount is** follows from the database alone, with the business
day in Europe/Berlin (`Discount#state`, `#run_due?`):

| State | Meaning | A run is due |
| --- | --- | --- |
| `waiting` | on, and no run wrote it yet, as far as an answer says | yes |
| `in_shop` | on, and written | where its amount was changed since, or its last write got no answer |
| `over_in_shop` | over (its last day passed, or a person ended it) and still in the shop, or sent there without an answer | yes |
| `lapsed` | over before any run wrote or sent it | no |
| `closed` | out of the shop: a run put the regular price back, or a person ended it before anything was written or sent | no |

**In the run.** The step stays `prices`, one `productVariantsBulkUpdate` per
product. A variant whose discount starts, follows or ends carries `price`
and `compareAtPrice` (a decimal in text, or `null` to remove it), and for a
product the import created whose plan nothing blocks its cost as before; a
variant of a product the shop had carries nothing else, no cost ever, and neither does the end of a discount written
while a plan is blocked. A variant without a discount is handled as
before. A stop is a note for that variant's price: the stock and the other
variants go on. When the shop has accepted the call, each row records at
once what the run wrote (`regular_price_eur`, `sale_price_eur`,
`written_at` the first time, `written_run_id`) or that the discount is out
of the shop (`closed_at`, `closed_run_id`), and `shopify.discount` is
logged (the prepared product, the shop's variant, `started`, `followed` or
`ended`). Then it is read back, the compare-at price included: a
difference makes the run `incomplete` (`differs_after_write`), the row
keeps what the run wrote, and the next run stops at
`discount_changed_in_shop` for a person to look. A discount entered,
changed or ended after the dry run, or one whose last day passed since,
changes what would be sent: the write sends nothing (`preview_outdated`).

**Who writes it.** A maintenance run a person confirms in the admin
interface or starts with `shopify:push MAINTAIN=yes`, which needs no option
for it; and, where the owner switched `IMPORT_AUTOMATION_PRICES` on, the
scheduled run: "an entered discount goes live at the next run and ends by
itself" (owner, 2026-12-16, #30, decision E; [`IMPORT.md`](IMPORT.md), "The
prices, by themselves"). Without that switch nothing writes a discount by
itself, also not when its last day has passed. There is no task that enters a discount.

**A stop is a person's to settle.** The two values the run names are set
in the shop again, and the next run goes on. A variant whose compare-at
price comes from a discount made by hand in the shop gets no discount
until a person removed it there.

| Code | Blocks | Meaning |
| --- | --- | --- |
| `compare_at_in_shop` | no | The shop has a compare-at price the import did not write: the discount does not start. |
| `discount_changed_in_shop` | no | The shop's price or compare-at price is not what the run wrote, or, after a write without an answer, neither what it sent nor what was before: nothing of the variant's price is written. |
| `discount_unanswered` | no | The last write of the discount got no answer less than a minute ago and may still arrive: nothing of the variant's price is written. |
| `discount_not_below_price` | no | The amount is not below the regular price: nothing of the variant's price is written. |
| `discount_variant_missing` | no | The shop no longer has the variant the discount is for: nothing of it is written. |

**A product or a variant the shop no longer has.** No run can take a discount
out of it. Once a run looked and did not find it, "End the discount" closes the
discount at once, also one that is over already, and nothing is sent.

**The list of the discounts** (`/admin/discounts`, "Discounts" in the head of
Products, with how many run; #16) shows every discount: product, variant,
price, regular price, amount, since when the shop has it, last day, who
entered it, and its state. `Admin::DiscountList` is its one reader. It reads
the database only, and the page changes nothing: a row leads to the form on
the product's page. As built:

| Tab | What it lists |
| --- | --- |
| Running | `in_shop`, also where another amount waits to be written |
| Waiting | `waiting` |
| Needs you | Of the three states that are not ended, those for which nothing goes on without a person |
| Over, still in the shop | `over_in_shop` |
| Ended | `closed` and `lapsed`, the latest first |

A discount needs a person where

* the latest run that looked at the discounts (`planned`, `done` or
  `incomplete`, a dry run included, without the note `values_left`) left it
  alone with one of the four codes above. The row says what
  `PlainWords::Pushes` says of the code, and when the run looked. The note
  stands until a later run no longer has it; `discount_not_below_price` also
  goes with another amount, or once the discount is over;
* the shop did not show the scheduled run's last price, or its writes failed
  three times (`PriceCheck#in_doubt`);
* a run is due (`Discount#run_due?`), and no scheduled run writes prices now
  (`Imports::Automation::Mode`), or `PriceCheck` makes the product wait for
  something other than `person_at` and `restless`, which end by themselves;
* a run is due for a product taken in for its stock alone whose stock is not
  taken over.

Every other discount that is due says that a scheduled run writes it by
itself. What a run would find in the shop today the page cannot know: a
crossed-out price made by hand shows once a run or a dry run read it.

`compareAtPrice` as a field of `ProductVariantsBulkInput`, and `null` as
the way to remove it, are taken from Shopify's reference and were not read
from the schema of `2026-10` (see
[Checked against the live shop](#checked-against-the-live-shop)).

### What the shop has

Two ways bring the shop's numbers in, and neither writes to the shop.
Each number of a variant the import keeps also goes into a log, for the
comparison with StoreMate alone
([What StoreMate says, variant by variant](#what-storemate-says-variant-by-variant)).

**The reconciliation** (`Stock::Reconciliation`) reads the levels of every
variant the import knows, at the location it keeps or would keep them at,
and records them. `bin/rails stock:reconcile` runs it, and so does
`StockReconciliationJob`, which "Read the shop's stock" on the page "Products" queues. The daily run runs it every morning, an hour before
`REPORT_TIME` (its job `shop_stock`), in its own process and not as a job;
without the shop's settings that job is `not_configured`, and without a
reading of the shop's references it fails (it reads none itself: see "Not
built yet"). Nothing else schedules it. With the stock released, the
scheduled run reads the levels of the variants the import keeps at its
start, every hour, by the same queries. So does `bin/rails storemate:read`
before it reads StoreMate, where that is switched on.

**The webhook receiver** takes what the shop announces at once. It is the one
endpoint without a session or a token (`AGENTS.md`, rule 11):
`POST /webhooks/shopify`.

1. It verifies the signature first: the HMAC-SHA256 of the raw body with the
   secret, base64, against `X-Shopify-Hmac-SHA256`, in constant time. Without
   a secret nothing is authentic, and neither is a body over 16 KB. A request
   that is not authentic is answered `401`, empty, and nothing else of it is
   looked at.
2. It takes `inventory_levels/update` of the configured shop
   (`X-Shopify-Shop-Domain`) with a webhook ID and an inventory level in the
   body; anything else is answered `200`, empty, and kept nowhere.
3. It keeps the inventory item, the location, the available number, the
   shop's time for it and when it was sent and received, under the webhook's
   ID, which is unique (`stock_webhook_events`): a delivery Shopify repeats is
   taken once. Then `StockWebhookJob` is queued and the answer is `200`,
   empty.
4. The job records the number on the variant, unless the import knows a newer
   one (webhooks may arrive late and out of order) or it is another
   location's.

Shopify waits five seconds for an answer and sends a delivery that was not
answered with a 2xx again, eight times over four hours, and it may deliver
the same webhook twice (Shopify's documentation); the receiver answers at
once, and a delivery that came twice is taken once.

**The app registers no subscription; the owner enters it** (owner,
2026-12-10). Either of the two, not both:

* in the app's configuration, as an app-specific subscription
  (`[[webhooks.subscriptions]]` in `shopify.app.toml`, released as a new
  version of the app with `shopify app deploy`): topic
  `inventory_levels/update`, the URI `https://<the app's host>/webhooks/shopify`,
  API version `2026-10`. Shopify signs these with the app's client secret,
  which `SHOPIFY_CLIENT_SECRET` holds already;
* in the shop's admin, under Settings → Notifications → Webhooks: the event
  for an update of an inventory level, format JSON, the same URL and
  version. Shopify signs these with a key of the shop that this page shows:
  set it as `SHOPIFY_WEBHOOK_SECRET`, which then is the only secret taken.

The topic needs `read_inventory`, which the app has. These steps follow
Shopify's documentation and have not been carried out: no subscription
exists yet.

**What follows** is `Stock::Status`, from the database alone: per variant
what the supplier says, bought, offered, sold, what the shop has and since
when, the rule's number and why, and who keeps the stock. The section "Shop"
shows it, `bin/rails stock:status` prints it, and the page "Products"
counts the variants not at the rule's number and the products with a closed
or gone listing that are still on offer: a managed variant whose listing is
closed or gone and for which the shop does not state 0 (units on offer, or a
number not known). At 0 the product leaves the count by itself. A variant
that will go to 0 needs no line of its own: it is not at the rule's number,
`bin/rails stock:status` prints `WRITE 2 -> 0 (listing_closed)`, and the
daily report lists it among the variants due. Where the stock is released,
the scheduled run writes what `Stock::Status` shows as due, within the hour
([`IMPORT.md`](IMPORT.md), "The stock, by itself").

### The shop's inventory

The reconciliation above reads the variants the import knows. The page
"Stock sync" (`/admin/shop_inventory`) shows all of
them: every product of the shop with its variants and what the stock
location has of each, as the shop was last read
([#51](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/51),
the first pull request of its revised plan). It is the list the later steps
of #51 start from; it classes nothing, matches nothing and writes nothing to
the shop.

**A person starts a reading**, with the button "Read the shop's inventory".
The request writes one row (`shop_inventory_readings`: who asked, for which
shop) and queues `ShopInventoryJob`; the page asks the shop nothing itself.
One reading at a time: while one is under way the button is not offered, and
a second request is refused. Nothing schedules a reading, and nothing but
the button starts one.

**The job reads by queries, with a client built to read**
(`Shopify::Inventory`, operation `ShopInventory`): the variants to the last
page, 50 a request, in the order of their IDs and without a search, drafts
and archived products included. It needs `read_products`, `read_inventory`
and `read_locations`, which the app has. The query was tried against the
live shop on 2026-12-23: a page cost less than a tenth of what one query may
cost, the shop counted its variants and its products exactly, and both
counts agreed with what the list gave. Per variant it keeps

| | |
| --- | --- |
| of its product | the ID, the handle, the title, the vendor, the status |
| of the variant | the ID, the position, the SKU, the option names and values, the inventory item |
| whether it sells without stock | `inventoryPolicy` (`DENY`, or `CONTINUE`: "Continue selling when out of stock") and `tracked` (whether the shop counts its stock at all) |
| at the stock location | `available`, `on_hand` and `committed`, or that the location does not stock the variant |

Keeping a reading replaces the variants of the one before in one
transaction, which also refreshes the table's statistics
(`TableStatistics`). PostgreSQL would do that by itself, but minutes later,
and until then it plans the page's queries for a reading without rows: on
2026-12-29 the page took two minutes instead of a second.

The numbers are counts. No order is read and nothing of a customer is asked
for: `committed` says how many units are ordered and not shipped yet, not
by whom.

The stock location is the one the stored reading of the shop's references
names (`Shopify::References#stock_location`: exactly one active location of
the shop's own). The job reads no references itself; it asks the shop for
that location again in the same query, by its ID, and takes its name from
the answer. Where the stored reading names no such location, or the shop no
longer knows it, the reading says so and where to read the shop's entries
again: the button of that name on a product's page (tab "Prepared data", at
the variants; see [The shop's references](#the-shops-references)).

**A reading is complete or it is not kept** (`Shopify::NotReadError`), as
[the reading of the shop's products](#how-the-shop-is-asked) is. It is not
complete where a page is missing or its request failed; where the shop
counts more variants (`productVariantsCount`) or more products
(`productsCount`) than were read, or does not count them exactly; where the
shop no longer knows the stock location, or it is no longer active (every
variant would then look like "not stocked there"); where a variant lacks its
ID, its product, its option values or its inventory item; where it does not
say `DENY` or `CONTINUE`, or whether it is tracked (neither is guessed: a
variant taken for one that stops at 0 would go on selling unseen); or where
a level does not state all three numbers. A variant the location does not
stock is no error: it is kept without a number, which is not a 0.

A complete reading is stored in one transaction: its variants
(`shop_inventory_items`), its counts and the location on its row, and the
reading before it loses its variants and stays as a row (`replaced`). A
reading that was not complete keeps no variant; its row says why (`failed`,
the reason as a sentence and the error's class), and the page goes on
showing the complete reading before it. The job takes a reading up once and
sends nothing again.

The page waits five minutes for a reading (`ShopInventoryReading::WAIT`):
meanwhile it reloads by itself, though not while a person has typed in its
filters, and offers no second one. A reading that has not finished by then
takes longer than expected, or the background jobs are not running, or its
job was broken off (a deploy in the middle of it, say); the page cannot tell
which, says so, and offers the button again. If the reading finishes before
anybody asks for the next one, it is kept. Once a person asks for the next
one, it is closed, and what its job reads after that is not kept. A reading
is of the configured shop: one made for another domain is not shown.

**The page reads the database only.** The variants, and the reading they
belong to, have one reader (`Admin::InventoryList`): the reading with its
time, who asked for it and the location; the figures of the whole reading;
and the products, 50 a page, each with all its variants. The controller
asks the readings' table itself for two rows more: the reading that is
under way, and the last that was not kept.

* **Tabs**, each with the number of products a click on it lists within the
  filters that are set: "All"; "Older products", none of whose variants the
  import keeps the stock of; the five classes of the comparison with the
  supplier's catalogue ([below](#the-older-products-and-the-suppliers-catalogue));
  "Stock kept by the import", with a variant
  whose stock the import keeps (`ShopVariant.managed`, found by the shop's
  ID of the variant); "Sells without stock".
* **Sells without stock**: a product with a variant whose `inventoryPolicy`
  is `CONTINUE` or that is not tracked. A number of 0 does not stop such a
  variant, so no file and no write of a 0 would either. The page counts
  them, lists them and marks each variant ("sells when out of stock",
  "stock not tracked"). The application changes neither setting. The
  warning counts the whole reading, and its link leads to the tab without
  the other filters, so that a click lists as many as it says.
* **Filters**: a search (title, handle, vendor, or the SKU of a variant), the
  vendor, the status in the shop, whether a unit is available, and the order
  (title, vendor, or available, most first). A filter chooses products; a
  product that matches is listed with all its variants.
* **Per variant**: its option values and SKU, available, committed and on
  hand, and what is said of it: the two marks above, "not stocked at this
  location", "stock kept by the import", or "known to the import, stock not
  kept" (a paired variant of a product whose stock was not taken over).
* **Per product**: its title as a link to the shop's admin, its status,
  vendor and handle, and, where the import knows it, "created by the
  import" or "linked to a listing" as a link to its page.

A reading more than a day old is marked as such. The numbers are the
reading's: they are not kept up to date by the webhook or the
reconciliation, which record what the shop states of the variants the
import knows (`shop_variants`).

**What a reading stores is read by this page alone**, with the comparison
and [the stock file](#the-stock-file) that are worked out from its list. No
push plan, dry run, write, link or take-over reads it, and `Shopify::ExistingProducts` never
does: a push still asks the shop itself, in the same run
(`spec/services/shopify/inventory_readers_spec.rb` finds every file that
names the reading). The reading writes none of the import's own records
either: no number on a `shop_variants` row, no stock entry, no link. The
one thing a complete reading writes beside its own rows is when a product
of the shop was first found (`shop_product_sightings`: the product's ID and
the time of that reading, once and never moved), which the comparison below
needs; and the job then notes what the reading says about the latest stock
file.

Not built yet, and the next pull request of #51: the take-over for many
products at once, and its undo.

### The older products and the supplier's catalogue

The second pull request of the revised plan of
[#51](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/51)
(section (a)). The page "Stock sync" compares the shop's older products
with the cards of [the catalogue walk](ARCHITECTURE.md#the-catalogue-walk),
and with the listings the hourly synchronisation met since, and gives each
a class. The class "no longer listed" is what
[the stock file](#the-stock-file) is made from, the one the owner sets stock
to 0 with: a
product wrongly in it stops selling, a product wrongly missing from it can
be oversold. So wherever the code is not sure, the class is "needs
clarification" (`not_clear` in the code), and a person decides.

Nothing here writes to the shop, asks the shop or the supplier, or
knows a score. No model is asked either: what one said before, in a run a person
started, is read from the database ([The class by the model](#the-class-by-the-model)). The classes are worked out from the database as it is when
they are asked for, and stored nowhere (`OlderProducts::Classes`, handed the
reading's products by `Admin::InventoryList#comparison`). Stored are only a
person's words.

**One comparison at a time** (`Admin::InventoryTurn`; #165, as built). A
comparison reads both sides whole, and the web dyno, which runs the jobs as
well, has no memory for three at once. So a process works out one at a time.
Whoever asks meanwhile waits, a page 8 seconds at most and a job 2 minutes, and
then gets a page that says to try again (HTTP 503; a save saved nothing). Who
waited is given the comparison that was just worked out, if nothing it was read
from has changed: the database is asked for the version of every row of every
table a comparison reads (`TABLES`, about 10 to 25 ms). So no comparison is used
past a change of the data, not even within the same second, and a save sees
under its lock what is there then. A comparison is not kept: it goes with the
last request that uses it, and none is shared after 10 seconds.

**Which products are compared.** Those of the complete reading of the shop
that the import does not know: none of its variants has its stock kept
(`ShopVariant.managed`), and the product is not linked to a listing
(`shop_products`). A product that is linked and not kept is counted on the
panel ("linked to a listing by the import already") and compared with
nothing: which listing it is, is known, and its stock is taken over on its
own page. The exception: a product [taken in for its
stock](#taken-in-for-the-stock) is compared until its stock is taken over. As
built: the plan compares every product none of whose variants
is kept.

**What it is compared with.** The cards of the one active supplier
(`OlderProducts::Catalogue`); with no active supplier, or several, nothing
is compared. Beside them stand the listings of `products`, which the hourly
synchronisation reads from the catalogue's first pages: a listing published
or put back since the last walk is known there first, and the walks alone
would call its product gone. A listing with a card counts as last seen when
either saw it; one without a card stands beside the cards, unless its page
was found gone and nothing saw it since. A card counts as shown by the catalogue where one of the
two walks of the basis saw it, or anything since the older of them began (a
walk under way, say). A card seen only before that is gone: it is no
candidate, and it still tells how the supplier spells a studio. One
exception, for the doubt it leaves: a listing whose own page the
application could read since the older walk began (`products.last_scraped_at`),
though nothing met it on the catalogue, stands beside the cards too.

Whether the catalogue *still* shows a card is in doubt where only the older
of the two walks saw it and nothing since, where only its page could be
read, or where the application found its page gone after it was last seen (`Catalogue#doubtful?`). Such a card
makes no product "still listed", and it keeps one from "no longer listed".

**The basis.** Two complete walks of the last 30 days that began at the
same address, were told how many listings there are and kept every card
(`CatalogWalk.absence_walks`; the rule of the walk). A complete walk that
does not count, because cards of it could not be kept or no page said how
many listings there are, is named on the panel with what to do; and a
further walk that is blocked is called stopped, not under way. Without it the code
says nothing of any product: neither "still listed" nor "no longer listed".
Every compared product then "needs clarification" (`no_basis`), apart from
what a person left out and the vendors that are not this supplier's. The panel
says which readings the comparison rests on, when the shop was read, until
when the basis holds, and, without one, what is missing and how a walk is
started.

**How two titles are compared** (`OlderProducts::Fit`, pure functions). A
title of the shop has the form "Franchise - Name | … | by Studio". The
studio is the vendor, and it has to be the studio the title's last part
names (`Shopify::Likeness.title_studio`), both by
`Imports::Names.studio_key`; the name is `Shopify::Likeness.title_name`.
Where the last part is the vendor after "vom" or without any word ("… |
Studio"), it names the studio as well. A
card names its studio right after its marker ("【PRE-ORDER】Studio 1:6
Name").

**The marker.** The tag in brackets a card begins with is the listing's
state, whatever it says: "【PRE-ODRER】" and "【Early Bird】" are taken out
as a whole, like "【PRE-ORDER】" (#162; `Fit.first_tag`). Only the first
tag, and not one that names a studio ("【Nimbus Studio】"). A scale in it
still counts, and a word of the figure's name in it still makes the card
near. As built, a tag that holds a number or a word that can tell two
statues apart ("【Bust】", "【EX Version】", "【2.0】"; `Fit::APART`, a closed
list) keeps the card from fitting: it is near, and a person decides. `Imports::Successors::Titles::STATE`, the successor rule's own list,
is another matter and did not change.

| | |
| --- | --- |
| of the studio | The card's first words, without the generic words of a studio's name (`Names::STUDIO_WORDS`), spell the studio's key: "Ling Vale Studio" and "LingVale" are one. Looked for in the first six words. For the cards a person is shown, each studio of a collaboration counts too, and the vendor as well as the title's studio where the two differ. |
| near | A card of the studio shares a word of the name, or of what the shop's title says beside it (a theme or an edition between the bars), or one holds the other's letters, for words of three letters and more ("Orrin" in "KalOrrin", "Tavi Orn" and "TaviOrn"); shorter words where they are written together on one side and apart on the other ("2B" and "2 B"), and a name of two letters at the beginning or the end of a word. Wider than the plan's "shares a word", on purpose: a near card keeps a product from "no longer listed". |
| fits | Near, of the studio's whole key, the card names every word of the name, beyond the listing's state, the studio, the name and the glue words nothing is left on the card (`Imports::Successors::Titles`, as for a successor listing), and the shop's title says nothing beside the franchise, the name, the scale, the material (`Fit::DESCRIPTION`, "PU" among them) and the studio either. A part both titles name leaves nothing over on either side ("… \| 1:1 Resin Bust \| by Nimbus Studio" and "Nimbus Studio 1:1 Mira Bust"; "POP/1:6" and "1:6/POP"), and "Lifesize" says no more than the 1:1 it stands beside (#165). What the supplier says of the listing and not of the statue is nothing left, on either side: "with LED" and "Licensed" (`Fit::LISTING_WORDS`; owner, 2026-12-27, on #162), and on the card a material the shop's title names too ("PVC" on both). A scale counts only where both titles state one, and then both have to state the same. The franchise the shop's title itself names may stand on the card as well ("Alien Stage Till" for "Alien Stage - Till"; below). |
| leaves a doubt | Not near, and it may be the product all the same (`Fit.doubt`): the name is written almost the same, or the studio is, or the shop's title may be the wrong way round, or the card does not say which figure it shows. These are reasons below. A doubt never makes a product "still listed"; it only keeps one from "no longer listed". Each is there or not: no score and no threshold a person sets. |

A number such as "2.0", an edition, a theme or a part on one side only
leaves a word: such a card is near and does not fit. A picture may settle a
theme all the same, never a number or an edition ([below](#the-class-by-the-picture)).

**The franchise on the card.** Its words count for nothing where they
cannot be a second figure (`Fit.fits?` with `repeats`,
`Classes#repeats?`): the whole franchise stands on the card, in its order
and once; the figure's whole name stands there beside it, and nothing else;
the two share no word; nothing joins the franchise to what stands right
before or after it ("&", "+", "×", a comma, a slash between words, "and",
"with", "vs"; `Fit.joined?`); and the franchise is not known as a figure's
name of it, be it the name of another product of the shop under that
franchise or a character of the directory of franchises. Of a franchise of
one word any word of such a name counts; one of several words is the
franchise, unless a figure's whole name is the same ("Hollow Kingdoms -
Hollow Kingdoms"). A joining sign elsewhere says nothing about the
franchise (#162): inside it ("Light and Shade Mira"), in the studio
("Nimbus × Zephyr Studio Made-up Saga Mira") or in the name. So
"Naruto Sasuke" stays near for "Naruto - Sasuke", since the shop has
"Naruto - Naruto Uzumaki": it may be a set of the two. A part of the
franchise ("Alien Till") stays near as well. What this cannot see: a
franchise named like its hero whom neither the shop nor the directory has
as a figure.

**Vendor and title name different studios** (`Classes#compared_as`, #162).
Where the catalogue has ever shown exactly one of the two as a studio, the
product is compared as that studio's: the usual case is a vendor that is no
studio, with the studio in the title. The catalogue decides, no list of
vendors and no likeness of names. The page says as which studio the product
was compared, and why. It can become "still listed" this way or get another
reason of "needs clarification". Where nothing is near and nothing leaves a doubt it
stays `studio_differs`: the code says "no longer listed" only of a title
whose studio is the vendor. What the title's last part says beside the
studio the product is compared as counts like a part between the bars
(`Fit.beside_studio`): with "by Nimbus Studio (EX Version)", "… 2.0", "…
Bust" or "… × Vale Studio" a card "Nimbus Studio Mira" is near and does not
fit; "with LED" is nothing there either. So does what the vendor says beside
that studio ("Nimbus Studio EX"). Where the last part names another studio
altogether, what stands after its "Studio" counts. Both known, neither known, or no vendor:
`studio_differs`, and nothing is compared.

**A pre-order and an in-stock listing of the same statue**
(`Classes#pair`, #162). In stock always comes before pre-order for the same
statue (owner, 2026-12-27): the supplier often lists a figure as a pre-order
first and in stock later, under the same title, and both cards fit. The
in-stock listing is then the product's card, whether the pre-order is open or
closed, whichever of the two is newer, and also while the in-stock one is
sold out: the stock rule then makes the stock 0, as long as there are no
units of the owner's own. As built, this holds where

* exactly two cards fit the title;
* the tag one title begins with says pre-order and that of the other in
  stock, and nothing else (`Fit.state`): a misspelt tag or "【Sold out】" does
  not say which;
* both say the same words and the same scales beyond "with LED" and
  "Licensed" (`Fit.same?`): the franchise, a material or a scale on one of
  them only is a difference, and so are letters of another script;
* neither fits another product of the shop, and neither belongs to one: the
  two are one statue, so the other product may be it (`card_for_several`,
  `card_taken`). For the same reason no other product gets the pre-order by
  code: it still fits this one;
* the later walk saw the in-stock listing, or something since did
  (`card_missed`); nothing is asked of the pre-order. An in-stock listing
  that neither walk nor anything since saw is no card any more, and the pre-order fits alone;
* no other version is on sale while the in-stock listing cannot be bought
  (`near_cards`). The pair's own pre-order is no other version and never
  counts there, open or not;
* the product was not taken in with the pre-order already. Then a person
  confirmed that listing and the import reads it, so the product stays
  `several_cards`.

The page names the pre-order beside the chosen listing. A person who chose
the pre-order while both were shown keeps it; an earlier choice lapses once
the in-stock listing appears (`new_card`). Two pre-orders, two in-stock listings, listings per
scale and three cards that fit are a person's.

**The classes.**

| Class | When |
| --- | --- |
| Not this supplier's | A person said so of the product's vendor on the vendors' page. Never the code. |
| Left out | A person left the product out. Never the code. |
| Still listed | Exactly one card fits; that card fits no other product of the shop (kept and linked ones included), belongs to none (the import linked its listing to a product of the shop, or a person chose it for another product), and the later walk saw it too, or something since. Other cards of the studio may be near: they do not fit, so such a card and this title do not say the same (one says more, less or something else: a "2.0", a second figure, another scale), and none holds it back (#162), but for the case of `near_cards` below. The page names them, folded, beside the one that fits. Or exactly two cards fit, a pre-order and an in-stock listing of the same statue: the in-stock one (above). Or one card shows the product's picture ([below](#the-class-by-the-picture)). Or a person said which card it is. |
| No longer listed | The catalogue shows no card of the studio that is near, and none that leaves a doubt; a walk has ever kept a card of that studio under this spelling; and a reading of the shop found the product before the older of the two walks began; and no card of the whole catalogue is known to show a picture of it. Or a person said so, of the product or, where the catalogue has never shown the studio, of the vendor (below). |
| Needs clarification | Everything else, with its reason. |

Why a product is not clear, as the page says it in a sentence and as the
filter "Why it needs clarification" names it:

| Reason | What it means |
| --- | --- |
| `near_cards` | A card of the studio is near and none fits: another version, edition, scale or theme, or a first version beside its "2.0", from either side. Or, as built, one card fits and is sold out or closed (`out_of_stock`, or a button the app does not know), while a near card that is not sold out names every word of the figure's name (`Classes#passed_over?`): "Mira" as a closed pre-order beside "Mira A version" in stock. The product may be either listing, and the page says so. A fitting card that says "Choose Options" is not taken for sold out. Of a pair the in-stock listing is asked, and the pair's own pre-order is no such near card. |
| `several_cards` | More than one card fits the title, and they are no pair of a pre-order and an in-stock listing of the same statue (above): two pre-orders, a listing per scale, three cards. |
| `card_for_several` | The one card that fits, or a card of the pair, also fits another product of the shop. |
| `card_taken` | The one card that fits, or a card of the pair, belongs to another product already; the page names that product. |
| `card_missed` | One card fits, or shows the product's picture, or the in-stock one of a pair would count, but whether the catalogue still shows it is in doubt (above). |
| `name_alike` | A card of the studio has a word that differs from one of the name's in one letter, or in the order of its letters ("Orrin" and "Orren"). From four letters on; digits have to be the same ("Unit18" and "Unit17" are two). Or the two differ in the length of their vowels: "ou" and "oo" are compared as "o" and "uu" as "u" (`Fit.fold`: "Toshiro" and "Toushirou", "Jotaro Kujo" and "Joutarou Kuujou"). |
| `studio_alike` | A card shares a word of the title, and its studio is written almost like the product's: one letter differs, one begins with the other, their first word is the same, or the studio stands further back on the card ("Vale × Nimbus Studio Mira"). |
| `title_order` | A card of the studio names what the shop's title has before the name, where the franchise belongs, and the directory of franchises does not know that as one: the title may be written the wrong way round. |
| `franchise_card` | A card of the studio names the franchise of the shop's title, or a part of it, and nothing else but what a card says of the listing ("Nimbus Studio 1:6 Made-up Saga" for "Made-up Saga - Mira"; #162): one listing may sell the figures of the series as its options. Where the directory does not know the franchise and the card has all of it, the reason is `title_order`. A person opens the listing. The code never chooses such a card. |
| `unnamed_card` | A card of the studio does not say in Latin letters which figure it shows. |
| `studio_unknown` | No walk has ever kept a card under this spelling of the studio: the supplier removed everything of it, or writes it differently. The code cannot tell which, so it does not say "no longer listed". A person can, for all products of the vendor at once (below). |
| `new_in_shop` | The product was first read from the shop after the older walk began: its listing may be newer than the walks and on no card yet. For a card, the walk's rule asks the same (`known_since`). |
| `title_form` | The title's last part names no studio ("… \| Limited"), or the name has no Latin letter or digit. |
| `studio_differs` | The vendor (or the studio a person said it is at the supplier) and the studio the title names differ, and the catalogue knows both or neither, or knows one and shows nothing of it that is near or leaves a doubt (above). Or the product has no vendor. |
| `not_at_studio` | A person said which studio the vendor is at the supplier, and that studio has no card that is near or leaves a doubt. A wrong pick would otherwise set stock to 0 for products nobody looked at, so a person says "none" of the product. |
| `picture_name`, `picture_version`, `picture_several`, `picture_taken`, `picture_other_studio`, `picture_elsewhere`, `picture_found` | A card shows a picture of the product, and it does not settle which listing the product is ([below](#the-class-by-the-picture)). |
| `no_basis` | The catalogue was not read completely twice within 30 days. |
| `title_changed`, `card_gone`, `card_renamed`, `card_taken`, `new_card` | A person decided, and what the decision rested on changed (below). |

**A card whose studio cannot be read** either (its title begins in another
script and none of the shop's studios follows, or it has no title) may be
any product's listing. As a doubt it would be one about every product at
once: a single such card would empty "No longer listed" and end every
"none" a person said. So it is no doubt about any product. The panel gives
their number and names the first 20 with their addresses, and the tab "No
longer listed" points there: a person looks at them before the list is
relied on, and leaves a product out that is among them
(`Classes#unreadable`).

**What a person decides**, each word a row with who and when
(`OlderProducts::Decisions`, the one writer; rows are only added, and the
latest of a product or a vendor holds):

* *Vendors*, on the vendors' page (`/admin/shop_inventory/vendors`): one
  word for all products of a vendor. See "One word per vendor" below.
* *Products*, under the tabs of the classes, 50 a page with one save: for a
  product that is not clear, "It is this listing" beside each card that is
  near or leaves a doubt (with the card's title, picture and address, all
  the supplier's), that it is none of them and the supplier no longer lists
  it, or "leave it out"; for a
  product that is still listed or no longer listed, "leave it out", and where its
  picture or the model found the listing (#165) and it was not taken in for its
  stock, that the supplier no longer lists it as well; and
  "take it back" wherever a word stands. The choice that is preselected
  ("Not decided yet", "Keep it as it is") saves nothing. As built: the plan
  preselects "leave out"; a save of a page would then write a word for
  every row nobody looked at.
* A save takes a word only for what the page showed. Each row carries a
  signature of the product as shown (title, vendor, class and reason, the
  cards beside it, its latest word); the save works the classes out again
  under a lock and leaves a row alone whose signature is another by then,
  and its answer says how many. The row keeps which cards the person was shown,
  with their titles (`candidates`). A card is taken only if it is beside the
  product and belongs to no other; "none" only on a basis.
* A card belongs to one product. One that another product has is not
  offered: its place says which product has it, by a person's word (which is
  taken back there first) or because the import linked it. Where one save
  chooses a card for two products, neither of the two is saved, both rows
  say why, and the other rows of the page are saved.

**One word per vendor** (#162, pull request 3; `VendorDecision::WORDS`,
`OlderProducts::Vendor`). A word about the product itself comes first, also
one that stopped counting.

| Word | What it does |
| --- | --- |
| Not this supplier's | The vendor's products are not compared. |
| The supplier lists nothing of this studio | The products the page names with it are "no longer listed", by a person (`nothing_listed`). |
| At the supplier this studio is … | The vendor's products are compared as that studio's, by every rule above: they can become "still listed", or "needs clarification" for another reason. Never "no longer listed" by the code: where that studio shows nothing near, a product is "needs clarification" (`not_at_studio`). |
| Take it back | The word before no longer holds. |

*"The supplier lists nothing of this studio"* sets stock to 0 through the
stock file, so it is asked last and says little. That it is one word for
all of a vendor's products is as built: question 3 of #162 is not
answered by the owner. It counts for a product only where all of this
holds:

* the page named the product with it, with its units, when it was saved
  (`vendor_decisions.products`). A product that came to the shop later
  keeps `studio_unknown`, and the page offers the word again for it;
* the reason would be `studio_unknown` on today's basis. A card that is near
  or leaves a doubt gives its own reason, whether it was there before the
  word or came after it, and so does a title that names another studio or
  none;
* the catalogue has shown no card first seen after the word that may be of
  this studio (`Classes#appeared`): one that names the studio, or a part of a
  collaboration ("A × B"), anywhere in its title, or one of a studio written
  alike (`Fit.alike?`). A studio written alike that was there before was
  offered beside the choice, and its later cards end nothing;
* no card is near the product, or leaves a doubt, under a studio the vendor
  was once said to be (`Classes#former`);
* the two complete walks are there.

Where such a listing ended the word, the page names it beside each product
concerned before the word can be said again, and so it does for a listing
that has the studio's name anywhere in its title (`Classes#listing_like`). The
listing is part of what a save checks. Said again, the word passes over that
listing.

*"At the supplier this studio is …"* takes a studio the catalogue knows
(`Catalogue#studios`, named as most of its cards write it); the server
refuses any other, and the vendor's own name. The page offers up to five
studios written like the vendor's, the most alike first, as choices of their
own, and every studio in a list to type into. Nobody chooses one but the
person. As built: the vendor's own words then are the studio's name in the
shop, but for those that tell two statues apart (`Fit::APART`: "Nimbus EX"
still says an edition); cards under the vendor's own name count as well; a
product whose title names a third studio follows the rule for "Vendor and
title name different studios", with the studio the person named in the
vendor's place; a "none" a person said of a product before stops counting
where a card of that studio is near or leaves a doubt (`new_card`).

*The page* shows 50 vendors with one save, those first whose products that
are not clear have the most units on offer. Tabs: "Not on the catalogue",
"Others that need clarification", "Decided". Per vendor: how many products it
has, how many are not clear, with how many units, and how many cards the
catalogue shows under the name; the products "nothing of this studio" would
touch, always in full with their units; the others that are not clear, folded,
each with its reason. Nothing is chosen beforehand. The form carries a
signature of each vendor as shown (its products with title, units, class
and reason, the studios offered, the latest word); the save works them out
again under a lock, writes one row for each vendor something was chosen for,
leaves a vendor alone that is another by then, and names it in the answer.

**A decision stays, and counts while its basis holds.** No reading of the
shop and no walk changes a row. What the code checks at every request:

| What changed | What follows |
| --- | --- |
| The product's title or vendor in the shop (by letters and digits: spacing, case and punctuation are no change) | The word no longer counts; "needs clarification" (`title_changed`), and the page shows the title it was made for. |
| The chosen card is no longer shown by the catalogue | "Needs clarification" (`card_gone`). |
| The chosen card has another title (its state, pre-order or in stock, and the place of its scale are no change; another first tag than these is one) | "Needs clarification" (`card_renamed`): the supplier may show another figure under the address now. |
| The chosen card was chosen for another product too, or the import linked its listing | "Needs clarification" (`card_taken`), for each product concerned. |
| A card of the studio is near that was not among those the person was shown, or had another title then | "Needs clarification" (`new_card`), the card marked "new". This also ends a "none", for which a card that leaves a doubt counts too: the listing may be back. Not a card that only the rules of #162 show beside the product and that the catalogue had when the person decided (`Classes#overlooked?`): one with the franchise alone, or one whose first tag hid its studio. The word was given while it was there, and stands as it did. |
| The basis is gone | "Needs clarification" (`no_basis`); the word counts again with the next basis. |
| A person says of the vendor which studio it is at the supplier | A word given before is asked again against that studio's cards: "needs clarification" (`new_card`) where one is near, or, for a "none", leaves a doubt. |
| That word about the vendor is changed or taken back | The cards of every studio the vendor was ever said to be go on being asked (`Classes#unseen`, `#former`; the vendor by letters and digits), so that a "none" a listing ended does not come back past it. They stand beside the product, and the word counts again once the person was shown them and repeats it. The code compares nothing with them. |
| A card that was shown and not chosen goes; another figure of the studio appears | Nothing: the word counts. |

"Left out", "not this supplier's" and "at the supplier this studio is …"
rest on nothing of the catalogue and stand whatever changes, until a person
takes them back; "the supplier lists nothing of this studio" stops counting
as described above, product by product. A word that no longer
counts stays as a row, is shown with the reason, and is replaced only by
the person's next word.

**Product by product, with the keys** (#162, pull request 4; as built). Under
"Needs clarification" a line says how many products are left with the filters,
and how many of them have units on offer. Beside a product the first three
listings stand open, and any further one that shows its picture (unless very many
listings show it) or that is new since a person decided; the rest is folded
under "n more listings", and each can be chosen as before. "Decide with the
keys", or a click on a product, marks a product, and while the focus is in the
list these keys work:

| Key | |
| --- | --- |
| n, p | the next product, the previous one |
| 1 to 9 | "It is this listing", in the order the listings stand in; a folded one opens |
| 0 | the supplier no longer lists it |
| x | leave it out |
| u | not decided yet |
| v | the pictures large (with keys of its own; Escape closes) |
| s | save the page |

A key does what a click on the page's own control does and nothing else
(`decide_controller.js`). Nothing is chosen beforehand, no key goes on to the
next product by itself, and nothing is saved before "s" or the button. A save
returns to the same filters and the same page, which then shows the next
products, or to the last page there is. After a save with "s" the product that
was marked is marked again, or, where it is decided, the next one still there.
Not with Control, Alt or Command, in a field, or on the other tabs.

**On the page.** A panel under the reading's figures: the basis and its
age, the five classes with their numbers (each a link to its tab) and what
each means, and when a decision stops counting. Five tabs with their
numbers, within the filters that are set. Under every tab an older product
carries its class and the reason; under the tabs of the classes also the
listings and the choices. `Admin::OlderProductsHelper` has the sentences.

**Limits, as built.**

* A studio the supplier writes differently than the shop does is never
  matched by code: only where the title names it as the supplier writes it
  (or the vendor does, and the title not) is the product compared with its
  cards. Its other products are `studio_alike` or `studio_unknown`, until
  a person says of the vendor which studio it is there. That
  word alone never makes a product "no longer listed": what is not found at
  that studio is decided product by product.
* A listing that was there before "the supplier lists nothing of this studio"
  was said, and whose title the supplier changes to a studio written alike
  afterwards, does not end that word: it is not new. It does where it is near
  the product or leaves a doubt.
* The list of studios lacks those whose cards say neither a scale nor a
  "Studio" after the name: the code cannot tell there where the name ends.
* "with LED" is taken for nothing also where the supplier listed a figure
  again with lighting and the listing without it is gone: the shop's product
  is then paired with the newer listing. Where both are shown, both fit, and
  a person says which, but where one is a pre-order and the other in stock:
  then the in-stock listing counts (above).
* A product taken in with a pre-order goes on with that listing while the
  pre-order is open, also when the supplier lists the figure in stock under
  another address: it is `several_cards` until its stock is taken over, while
  the catalogue shows both. Once the pre-order closed, the new listing is its
  successor (#170; [`IMPORT.md`](IMPORT.md), "A product taken in for its
  stock"). After the join the product is that listing, "still listed" with the
  reason `followed`: a card a person chose before the join is kept and no
  longer counts, one chosen later counts for the class alone.
* One listing for a whole series can be the listing of one product of the
  shop only; its other figures can be left out.
* A person chooses among the cards shown. A listing that shares no word
  with the name (the supplier names the figure differently) cannot be
  chosen; such a product can be left out. Where the studio is on the
  catalogue, the code calls it "no longer listed": that is the plan's
  rule, and the reason the page asks to look through that list. A nickname,
  a translated name and a romanisation that differs in more than one letter
  or a long vowel are such names; the class says in a sentence that the app
  cannot see them.
* Whether a walk ever showed a studio is read from the beginning of a
  card's title, which also holds the first words of the figure's name.
* A choice that is not saved is lost when the page is left.

### The pictures of the comparison

From
[#165](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/165).
The owner asked on 2026-12-28 that the photos of the products that are not
clear are compared, and that what is left goes into a list for a person. This
part reads the pictures and shows them. What follows from them for a class is
[the next section](#the-class-by-the-picture). The rest is as built.

One other use of the shop's pictures, since #170: for a product taken in for
its stock they are the photos by which a new listing is recognised as the
successor of its closed one, and the panel "A successor listing" shows them,
small ([`IMPORT.md`](IMPORT.md), "A product taken in for its stock").

**What is compared.** The one picture a listing's card shows in the
supplier's catalogue, with every picture of the shop's product. Each is
turned into a visual fingerprint (`Images::Fingerprint`, the one the
successor listings use), and two are the same picture where
`Fingerprint#alike?` says so, with its limits as they are: the same photo
saved again. No model sees a picture, and there is no score.

**What it says and what it does not.** The same picture says which figure a
listing shows. It does not say which version, edition or size: a supplier
shows one photo for several. "Another picture" says nothing about the figure:
many a listing shows a newer photograph of the same one.

| Beside a listing | Means |
| --- | --- |
| "Same picture as your 3rd" | The card's picture is the product's third in the shop. |
| "Showed your 3rd picture before" | The card shows another picture now; the one it showed when the app read it earlier is the product's third. |
| "Another picture" | Every picture of both sides was read, and none is the same. |
| "Pictures not read yet" | The card's picture, or one of the product's, was not read yet, or Shopify's picture server gave no answer about one of the product's. |
| "Pictures cannot be compared" | One of them could not be read, or has too little in it to compare (a flat graphic), and none of the others is the same. |
| "The listing has no picture" | The card has none. |
| "Your product has no picture in the shop" | The shop had none for the product when it was asked for the addresses last. A product that was not asked about then (new since, or its only picture was still being processed) says "Pictures not read yet": the app does not know what it has. |

**Three tables** (`shop_pictures`, `shop_picture_readings`, `card_pictures`)
keep addresses and fingerprints, never a picture. A file lies in a temporary
file while it is read and is gone after that (`Images::SmallFile`: at most
4 MB and 6 million pixels).

**The shop's pictures** are read when a person presses "Read the shop's
pictures" (`shop_picture_readings`: who, for which shop; one at a time).
`ShopPicturesJob`

* asks the shop's API for the addresses of every picture of the compared
  products, and after them of the other products taken in for their stock, also
  those whose stock was taken over (#170), 20 products with 20 media each a query, each product to its last
  picture (`Shopify::Pictures`, queries only, with a client built to read).
  The address is a small rendition the API itself names, at most 512 pixels a
  side. A reading that is not complete is an error and keeps nothing; it also
  remembers which products had no picture. The cost: one query may take 1,000
  points, whatever the plan. Shopify counts an object as 1 and a list by its
  `first`, and publishes no formula for a list; counted at the most, such a
  query is 840. In a trial on 2026-12-28 a query of 8 products took 18, about
  two points a product, from the app's rate allowance (a store of 2,000 points
  that refills by 100 a second on the standard plan; a rate, not a number of
  products). Where Shopify still says that a query costs too much
  (`MAX_COST_EXCEEDED`), half as many products are asked for, and the reading
  goes on;
* then asks Shopify's picture server (`cdn.shopify.com`, the only host its
  client knows, and it is sent no credential) for one picture after the
  other, at most five a second: first those of the products that are not
  clear, those with units on offer before the others;
* works in slices of three minutes, each a job of its own behind every other
  job that waits, so that nothing in the application waits for it. A slice
  that is cut off by a deploy or a restart is made up for five minutes after
  it began. Two never read at once;
* asks again for a picture that was not answered (a timeout, HTTP 5xx, a web
  page in its place): once all others were asked for, at least four minutes
  later, three times in all in one reading (`ShopPicture::ATTEMPTS`). One that
  is still not answered then counts as not read, and the next press asks for it
  again. That a picture is gone, is no picture or is too large is an answer;
* stops at a refusal (HTTP 401, 403, 429, 451) or where the server does not
  answer ten times in a row, and says so on the page. A web page in place of a
  picture is no answer: it may be a notice or a check of who asks. What was read is kept:
  the next press goes on from there, reads only pictures that are new or
  changed, and tries the ones that failed again, last.

Nothing schedules it. A product added to the shop, or a new picture of one,
is known after the next press.

**The cards' pictures** are read by the hourly `suppliers:sync` entry, as the
last thing it does (`Synchronization::CardPictures`): after its own run, the
slice of the catalogue walk and the listings asked for the stock, for at most
five minutes and never past minute 25, under the supplier's lock, one request
at a time with the interval, the allow-list and the robots policy of the
supplier. Each stored address is asked for once, as it is. A picture that did
not answer, or a web page in its place, is tried again a day later, three
times in all; one that is gone, was refused (but for HTTP 429) or is no
picture is not. So a full catalogue takes about ten to twelve hours
once, those beside products that are not clear first; after that an hour has
a handful.

A refusal by the supplier's picture server ends the portion and is recorded as
a run of the synchronisation (`trigger` "card_pictures"). What follows:

* No picture is asked for within a day of it. A server that goes on refusing
  is so asked once a day, not once an hour.
* What waits for the supplier's word waits until the next synchronisation has
  gone through, usually an hour: the listings for the stock, and the readings
  before a refill or a new product.
* The further readings of listings that answered "not found"
  (`Stock::NotFoundCheck`) stop for the rest of the business day, as after a
  refusal of any kind (`AGENTS.md`, rule 7), also once a synchronisation has
  gone through. Those listings are read by the morning's job, once a day, so
  one that is gone is found to be gone later than without the refusal, and
  the shop offers it until then.

**On the page.** A panel "Pictures": how many of both sides were read, why
others could not be, where a reading stands, and the button. Under the tabs
of the classes, each product shows its first three pictures and says beside
each listing what its picture is. A click on a picture opens both sides large,
one of each at a time: left and right change the listing, up and down the
product's picture, Escape closes. A listing that shows one of the product's
pictures opens beside that one. The tab "Needs clarification" has an order of its own:
products with units on offer first, and of each those whose picture a listing
beside them shows; the other orders can be chosen. Under "Still listed" a
product found by its picture carries "by its picture", and a link and the
filter "Listing found" list exactly those, for a look through them.

**Limits, as built.** The pictures the browser shows come from the shop's and
the supplier's servers at the stored addresses. The shop's own were never
through the import's content review: they are the pictures the shop publishes,
shown to a signed-in administrator on this page alone. A shop picture that is not at
`cdn.shopify.com` is neither read nor shown. The mark beside a listing says
that the pictures are the same also of a banner many listings show.

### The class by the picture

The second pull request of
[#165](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/165),
as built after its plan. After the titles gave a product its class, the
pictures are asked (`OlderProducts::Classes#by_picture`;
`OlderProducts::SamePictures`, over all listings of the catalogue at once,
from the stored fingerprints alone). They are "the same picture" by the rule
of the section above. Three sentences govern the rest:

* **A picture tells the figure, never its version, its size or its kind.** The
  supplier shows one photo for several of them.
* **A picture that was not found says nothing.** Many a listing has newer
  photographs. No product becomes "no longer listed" because of a picture.
* **A picture that was not read yet, on either side, changes nothing.**

What a picture can do, therefore: settle a product as "still listed", or bring
one to a person.

**Still listed by its picture** (`same_picture`). One card shows, or showed
before, a picture of the product, the titles alone left the product open, and

* no other card shows a picture of the product or of that card, but the
  pre-order or the in-stock listing of the same words and scales
  (`Fit.same?`);
* the card is of a studio the product is compared with, or of one written
  almost the same, and has a word of the figure's name or its letters;
* the two titles may name one figure (`Fit.same_name?`): the card names the
  whole figure, or it says less and nothing beyond the shop's title. Its
  studio, the franchise, "with LED", the material and words such as "statue" are
  left aside for that. Where each names what the other does not ("Captain Mira"
  and "Captain Tavi"), a person decides: a group's photo shows both;
* nothing in the two titles speaks against it (`Fit.against`): no word that
  can tell two statues apart, and no number, stands in one of them only (the
  closed list `Fit::TELLING`: editions, "version", letters beside "version" or
  "type", "V2", "bust", "cast off", "diorama", "set", colours, sizes …); no word
  in another script than the Latin one does ("豪华版"); the scales do not differ
  (one title may state none, and the card may state several with the product's
  among them); the card names no other material; and not one of the two alone
  names a second figure ("Mira & Tavi", "Mira x Tavi", "Mira ft. Tavi",
  "Mira - Tavi"). Nor is there a near card with the same words in another size
  that may be the product's. A theme or another spelling of the name is nothing against
  it: that is what the picture is for;
* the card belongs to no other product, fits none and shows no other one's
  picture; the catalogue still shows it (`card_missed` otherwise); and the
  product was not taken in with another listing;
* every picture of the product, and of every listing near it, was read, or
  cannot be (it is gone, no picture or too large). A picture of the shop that
  was not answered counts as not read, however often it was asked for
  (`ShopPicture.read?`); one of a card does until the last of its three attempts;
* no other listing may have come after the card or before it: a card that can
  no longer be bought does not count beside one that can and that names the
  whole figure, and a pre-order does not count beside another listing that
  fits the title. In-stock listings often have new photographs, so that such a
  one says nothing by showing another picture. Any pre-order beside the card is
  left aside here, also one that can be bought while the card cannot: a
  pre-order nearly always shows the picture the shop took. That is an
  assumption, so the page sets such a pre-order open beside the card and says
  that the product may be that one.

**In stock before pre-order** holds here as well (owner, 2026-12-27). Where the
pre-order shows the picture and exactly one in-stock listing says the same
words and scales, the in-stock listing is the card, and the page names the
pre-order. Where there are two such listings, or a tag does not say plainly
which it is, a person decides.

**What brings a product to a person.**

| Reason | When |
| --- | --- |
| `picture_name` | The card shows the picture and shares a word of the name, but each of the two titles names what the other does not. |
| `picture_version` | The card shows the picture, and something in the titles speaks against it, or a card with the same words has another size. The page quotes the words. |
| `picture_several` | Several cards show the product's pictures and are no such pair. |
| `picture_taken` | The card belongs to another product, fits one, or shows another product's picture as well. |
| `picture_other_studio` | The picture is on a card of a studio the product is not compared with. |
| `picture_elsewhere` | The title fits a card, but the picture is on another one, and not on the card that fits nor its pre-order. Only where the pictures of the product and of the cards that fit were all read. |
| `picture_found` | The titles say "no longer listed", or leave the product open, and the card that shows the picture does not name the figure. |

The guard before "no longer listed" is wider than the ticket on purpose: *any*
picture of the product on *any* card the catalogue shows keeps it from that
class, whatever the card's studio and however many listings show it.
What holds while a picture was not read, or not answered: the titles decide, as
without pictures. Otherwise one dead address would keep a product from "no
longer listed" for ever. The page says beside such a product that not every
picture of it could be read. So read the shop's pictures before a stock file is
made.

**A picture very many show** (a studio's banner, a size chart, a placeholder)
says nothing about a figure: one more than four listings show, or more than two
products of the shop (`SamePictures::CARDS`, `PRODUCTS`). It gives no product a
card and takes none away. Only the guard before "no longer listed" counts it.
A product [taken in for its stock](#taken-in-for-the-stock) counts among the
products of the shop, also once its stock was taken over and it is compared no
more: its pictures are read on (#170). So a take-over changes nothing for the
others: a product whose picture is on the listing of one taken in, or whose
picture that one has too, needs clarification as before.

**A person's word comes first.** A decision about a product and a word about
its vendor stand whatever a picture shows, and none ends because of one. Beside
a "no longer listed" of a person the page says so where a listing shows the
product's picture that the person was not shown. The vendors' page does not
offer "the supplier lists nothing of this studio" for a product a picture was
found for.

**When the pictures change.** The classes follow the data at once, so a reading
of either side can change one. A card keeps every picture
it ever showed (`card_pictures`), so what was found goes only where the shop's
own picture was replaced or removed and the shop's pictures were read again, or
where the listing left the catalogue, or, for the class, where a new card says
something else. The titles then decide again. A product settled by its picture
needs clarification while its card, or another that is near, is still in the
catalogue. Where the listing left the catalogue and no other is near, the
product is "no longer listed", as any other whose listing is gone. So is one
that was held back by `picture_found` alone. What reads the classes later:

| | What happens |
| --- | --- |
| The stock file | It is worked out from the classes when it is made, and every row again when it is downloaded: a product that a picture took out of "no longer listed" since makes the file out of date (`file_out_of_date`), and it is made anew without it. |
| A person's "I have looked" at that list | It holds for the products the person was shown. One that a picture takes out of the list needs no new look; one that comes back and was not among them does, and the whole file waits for it. |
| A file that was downloaded already | The app cannot call it back. The check after the import says what the shop has. |
| "Take in for the stock" | The page lists what is still listed now, marks a listing found by its picture, and a save leaves a row alone whose class, card or picture is another by then. What a person confirmed is carried out as confirmed: the job does not ask for the class again. |
| A product taken in | It is linked to the listing the person confirmed. A picture never moves the link. Its stock is taken over by the pairs of that listing, whatever the class says by then. |

A new version of the fingerprint (`Images::Fingerprint::VERSION`) makes every
stored one count as not read: "no longer listed" then loses this guard until
both sides were read again. Read them before a stock file is made.

### The class by the model

The fourth pull request of
[#165](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/165). For
what titles and pictures leave open, a person can have a model compare the
pictures ([`AI.md`](AI.md), "The statue comparison": the question, the pictures,
the costs, the run). The answers are asked after the pictures
(`OlderProducts::Classes#by_model`), and they can do two things.

**Still listed by the model** (`same_statue`). The owner's words (2026-12-29): a
"same statue" counts where the likelihood is at least 90, no difference is
named, exactly one listing gets a "yes", and the titles do not differ in a
version word, a number or a scale, which code checks. As built, all of this has
to hold:

* the titles and the pictures left the product open. The answers never change
  what these say, and never what a person said;
* one listing got that "yes", or a pre-order and an in-stock listing with the
  same words and sizes both did. Then the in-stock one counts. That two count as one
  here is as built; it follows the owner's rule that in stock comes before pre-order
  for the same statue (2026-12-27, on #162);
* the model was asked about **every** listing beside the product, and says of
  each other one that it is another statue. A listing it was not asked about, one
  without a picture, an "unsure" or a "yes" with a difference leaves the product
  to a person. So does an in-stock listing it calls another statue than the
  pre-order with the same title;
* nothing speaks against the listing that would speak against one with the
  product's picture (the section above): the studio, the name, a version, a
  number, another size, a material, a second figure, a listing with the same words
  in another size, another product of the shop, a listing that may be gone or
  followed by another, pictures not read yet;
* a size stands in both titles, or in neither. One that only one of them states
  may be a difference, and a picture does not show it. (Beside a listing with the
  same picture this is allowed.);
* no word stands in one of the two titles only, with one exception
  (`OlderProducts::Fit.one_sided`). An
  edition that only a title names is exactly what a model misses, and no list has
  every such word. The studio, the franchise, the listing's state, a scale and
  filler ("with LED", "Licensed", a material, "statue") are no such words. Of the
  figure's name the listing may not say more than the shop's title. Where a word keeps
  a "yes" from counting, the page names it. The exception: it may say less of the name
  ("Mira" for "Mira Vale" or "Harbour Mira"). Such a word may be a theme, so the page
  says beside the listing it found: "Your title also says “harbour”". A word the name
  sets apart does not pass: in brackets of any kind, in quotes or after a colon
  ("Mira (Harbour)", "Mira 【Harbour】", "Mira: Harbour");
* the model takes the listing for no other product of the shop, however sure it
  is of that, and the listing shows no other product's picture, also not one of a
  product whose stock was taken over;
* the model was asked about the listing for every other product that needs
  clarification and whose figure the listing names, and took it for another statue
  than each. Until then a second product of the same title holds the first one back;
* the product was not taken in for its stock. The import knows the listing of such
  a one, also where it follows another since (#170): no model is asked about it, and
  nothing of an earlier answer is shown.

The page says it with the badge "by the model", a sentence and the answer beside
the listing; the filter "Listing found" has "by the model"; and "Take in for the
stock" marks such a row, and nothing there is ticked beforehand. For the stock file it is "still
listed" like any other: the product is not in it. **The model can be wrong**,
most of all about the version or the size, so look through these products before
they are taken in. Beside a product found by the model or by its picture a person can say
"It is not this listing: the supplier no longer lists it". The page says what
follows: the product goes to "No longer listed", and the stock file sets what
customers can buy of it to the owner's own free units, else 0. The word stands
against any later answer, and is taken back there like every other. It is not
offered for a product taken in for its stock: a person confirmed that listing.

**Another statue** is a hint. Beside the listing stand the differences the model
names, the listing's picture, and those pictures of the product the model was
shown. Where it says so of every listing beside a product, a
button confirms that with one click: "Yes, another statue: the supplier no longer
lists it". The click is the person's word, saved like every other. Without it the
product stays under "Needs clarification": an answer never makes a product "no longer
listed". The filter "Listings beside it" ("Each is another statue to the model")
lists these products. The panel "Ask a model" counts how many of these products
people confirmed, and for how many they decided otherwise.

An answer holds for what was asked about. When a title, the listing's picture or
one of the product's first three pictures changes, it lapses, the class follows at
once, and the next run asks again.

### Every listing is another product's

A hint of the page, and no class (#165, question D; as built;
`OlderProducts::Classes#others_cards`). A product often needs clarification only
because listings of its studio share a word of its title, while each of them is
the listing of another product of the shop. Where the app knows that of every
listing beside the product, it says so beside each of them, with that other
product's name: "It fits your product “…” by its title, and shows its picture."
The filter "Listings beside it" ("Each fits another product") lists exactly
these products. Nothing is chosen for the person: "The supplier no longer lists
it" (key 0) is their click, as everywhere.

The hint is given only where all of this holds:

* without the listings beside it the product would be "no longer listed" by
  the rules above: a basis, a studio the catalogue knows, a product first read
  before the older walk, a vendor that is the studio its title names. No
  person has decided about the product before;
* the listings stand there for a word of the title or a studio written alike.
  Not where one is there for a name written alike, a title the wrong way round, the
  franchise alone or a title that does not name its figure;
* each listing fits another product of the shop by its title, the code
  calls that product "still listed" with this very listing (or with its pair),
  and that product's picture is on the listing now. No third product shows a
  picture of the listing, and the picture is not one very many show;
* each listing names one size at most, and nothing says that it may have been
  taken down;
* every picture of the product was read and can be compared, and none of the listings'
  pictures the app has read is one of them. It reads the one picture a listing has on
  the catalogue's cards, not the others on its page, and not every card's was
  read. A picture that is gone does not
  count as read here: the hint would rest on less than it says.

**Why the code does not decide this.** "No longer listed" leads to a stock of
0. The idea was to let the code say it where these conditions hold. A
measurement on the shop's own data spoke against it (ours, before this was
built):

* In a good part of the products the listing may be this product's as well, or
  the titles do not tell. Two products of the shop can be one figure under two
  spellings, under a short and a full name, or as one figure alone and in a
  group. The other product's picture on the listing does not exclude that.
* That the product's own picture is on no listing proves little. For a
  pre-order it nearly always is on the right listing; for a listing in stock
  it often is not there, since those have new photographs.
* The rules that would leave such cases out leave out most of the others too.
  What remained was too little to be worth an error.

So the page says what is known, and a person looks and chooses.

### The stock file

The third pull request of the revised plan of
[#51](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/51)
(section (b)). With one CSV file for Shopify's own inventory import a person
sets the stock of the products classed "no longer listed" to the owner's own
free units, otherwise to 0. The page "Stock file"
(`/admin/shop_inventory/files`, linked from the panel of the comparison)
makes it; the person downloads it and imports it in Shopify. **The
application sends it nowhere and writes nothing to the shop**: the places
that build a writing client stay as they are.

**What a row says** (`InventoryFiles::Plan`): one row per tracked variant at
the stock location whose number differs.

    On hand (new)     = the owner's free units + committed + unavailable
    On hand (current) = on hand, as the reading states it

`unavailable` is on hand less available and committed. What customers have
ordered stays covered, and what can be bought becomes the free units or 0.
The plan recommends this formula and asks the owner about it (question 1);
no answer is recorded yet, so it is built as recommended. Shopify compares
`On hand (current)` with the shop and refuses a row whose number has changed.

| Example (available, on hand, committed) | Free units | On hand (new) | Available then |
| --- | --- | --- | --- |
| 2, 3, 1 | 0 | 1 | 0 |
| 2, 6, 1: 3 are set aside | 0 | 4 | 0 |
| 5, 5, 0 | 1 | 1 | 1 |
| -2, 0, 2: sold more than there was | 0 | 2 | 0 |

**The order of steps**, as the page leads through them:

1. Paste the first line of an export of the shop's own inventory (once).
2. "Read the shop's inventory".
3. Export StoreMate's two files anew, upload them on the page "Purchases" and
   use them. After the reading, not before it (below). Where the API counts,
   "Read StoreMate again" there instead.
4. Look through the units no product was found for, where there are any.
5. Make a file with **one product**, best one with an open order; those are
   offered first. Import it in Shopify and read the shop again. Look at the
   product's columns the file leaves out.
6. The file's page says what the shop has. Where the product is as the file
   said and nothing else changed, the whole file is offered.
7. Look through the class "no longer listed", and at the listings of the
   catalogue the app cannot read, where there are any.
8. Export StoreMate's files anew and upload them, or read StoreMate again (the shop was read since), make the
   **whole file**, import it, read the shop again, and look at its page.

**The conditions.** All of them are checked when the file is made, in one
transaction that holds the reading, the export and the decisions about the
older products (`InventoryFiles::Maker`), and once more when it is
downloaded: a file with a row that would be another one by now is not given
out. What the page showed when it was opened decides nothing.

| Condition | Otherwise |
| --- | --- |
| A complete reading of the shop, at most 24 hours old, with all its variants | no file |
| Two complete walks of the catalogue that bear a basis | no file |
| An export of StoreMate in use, at most 24 hours old (the older of its two files counts), with all its purchases and a decision for each warehouse; where the API counts, a reading whose sales are known until at most 24 hours ago | no file: without the units every number would be 0 |
| Where the second file has its header alone: a person's word that both files were made right before the upload and no sale is open | no file: it names no time, and an old or empty file looks the same |
| The first line of the shop's own export was pasted | no file |
| A person looked at every unit that names no product of the shop | no file |
| The latest try with one product that a reading was compared with worked, for this shop, this location, today's columns and their names, and no undo was made of it | no whole file |
| A person looked through the products "no longer listed" | no whole file |
| A person looked at the listings of the catalogue whose studio cannot be read | no whole file |

**Never in it:** a product whose class is not "no longer listed" now (so
none of a vendor that is not this supplier's, none that is left out, not
clear or still listed), one the import keeps a variant of or has linked, a
variant that is not tracked, and one the location does not stock.

**The owner's units** (`Stock::Storemate::ShopUnits`, through
`Holdings#shop_units`): the free units of the export less those sold and not
linked yet, for every variant of the reading, by the matching rules of
[StoreMate's export](#storemates-export) over the whole shop. At a take-over
a person states the number; here it is taken as it is. So a variant whose
units are not sure is **left out of the file with its reason and keeps its
number**. It is never set to 0 silently:

| Reason | What it means |
| --- | --- |
| `units_unassigned` | A purchase with a unit that may be free names the product, or a SKU of it, and its variant is not sure (deactivated, none, a SKU two variants have, a number the shop no longer has). Every variant it may mean waits. |
| `warehouse_undecided` | Where the API counts: a unit without a sale is in a warehouse nobody decided about. An upload with such a warehouse gives no file at all. |
| `units_missing` | StoreMate has a purchase of the variant and no unit for it; where the API counts, also fewer than were bought. |
| `sales_not_known` | The variant has free units, and the second file (sold and not linked yet) was not uploaded: a unit sold already could be offered again. |
| `sales_unassigned` | It has free units, and units of the product were sold without a variant, or on a variant the app cannot match; where the API counts, also under another of StoreMate's products. |
| `export_before` | It has free units, and the export is older than the reading; where the API counts, StoreMate's sales, less five minutes. A unit sold in between would be in `committed` and free as well, and be offered twice. The other way round, a unit sold in between is offered once less, never once more. |

A variant no purchase names has no own unit and gets 0; the page says so. A
purchase with such units that names no product of the shop at all, and a row
of the export that could not be read, may be any product's: the page lists
them, and no file is made before a person says that they looked
(`units`). An export with only one of these doubts still sets the other
variants, and every variant without own units.

**What a person looks at** (`inventory_confirmations`, rows only added). A
row keeps what the page showed, its number, who and when. It holds as long as
nothing is there that was not shown; one entry less does not end it.

| Kind | What was shown | Asked again |
| --- | --- | --- |
| `units` | The purchases that name no product of the shop, with title, SKU and free units, and the rows of the export that could not be read | another purchase, another title or SKU, or **more units** than were shown (also units where there were none; that not all units of a purchase are entered is said beside it and asks nothing again); a row that could not be read with every export |
| `products` | The products of the class "no longer listed" | a product is added to it |
| `listings` | The catalogue's listings whose studio cannot be read, each a link | another listing, or a new title of one |
| `sales` | That the second file of this upload has its header alone | every such upload |

The units have a page of their own (`/admin/shop_inventory/files/units`): 50
a page, the most free units first, with a search by title and SKU and a link
that looks for the title in the shop's inventory. "I have looked at these 50
entries" saves the entries of that page and no others, and they leave the
list; the file waits until none is left. Before the shop was read completely
nothing is shown or saved there, because every purchase would look like one
without a product.

**Cancelled orders.** On hand covers what was ordered when the shop was read.
If such an order is cancelled and Shopify restocks it, the unit is offered
again and nobody has it: the products are no longer the supplier's, and the
import does not keep them. The application sees no orders, so it says so: on
the page, with the steps of the import and beside the check after it.

**Beside the file** the page lists what no number stops: the variants of
these products that go on selling when out of stock (their number is in the
file all the same) and those that are not tracked (not in it), each to be
changed in Shopify (question 2 of the plan, open; built as recommended). Then
the variants that are left out, by reason: the five above, "not stocked",
numbers that do not add up (on hand less than available and committed), and
cells that cannot be written.

**The text** (`InventoryFiles::Csv`): UTF-8 without a byte order mark, commas,
the columns of Shopify's format "All states".

**Their names are the shop's own.** Shopify's help page writes "Option1 Name"
and, in its sample, "Option 1 Name". So a person pastes the first line of an
export of the shop's inventory once (`InventoryFiles::Header`, table
`inventory_headers`: the names, who, when; rows only added, the latest
holds), and the file is written with those spellings. A name is found
whatever its spaces, signs and case. Every column of the file has to be
there, but for the four marked "not editable", which are for the reader and
are left out where the export has none; otherwise the page names what is
missing. Taken is one line of at most 2,000 characters, with commas, tabs or
semicolons, in which no name is empty, a number, longer than 80 characters or
there twice: a row of data is refused, kept nowhere, repeated in no message
and filtered from the log. A file keeps the names it was made with. Other
names, and a change of the columns (`FORMAT`), make the try due again.

As built, three columns are missing on
purpose: `Bin name`, which the plan lists, and `HS Code` and `COO`. Shopify
takes them from the file, the reading does not know them, and an empty cell
might clear them. Whether Shopify leaves a column alone that the file does
not have is not known either, so the page of a try names every column of the
shop's export the file leaves out (those three, "Variant Packed …") as
something to look at in Shopify after the import of the one product.
`Incoming (not editable)` is there and empty.

Every cell is written as the shop has it: quotes, commas, line breaks,
umlauts, other scripts, spaces at the ends. A text a spreadsheet program
would run as a formula (it begins with `=`, `+`, `-`, `@` or their full-width
forms, also behind spaces, a semicolon or a line break) cannot be changed
without Shopify looking for another variant, so the variant is left out and
named (`cells`), and so is one with more than three options. A file stays
below 15 MB (counted as 15,000,000 bytes): whole products as far as they
fit, and the page says how many are left for the next one.

**What is kept** (`inventory_files`, `inventory_file_rows`): who, when, the
reading, the export, the location, per row the handle, title, options, SKU
and all numbers, and how many variants were left out for which reason. None
of it is ever changed or deleted. The CSV itself is not stored; it is written
from the rows at the download.

**The check after an import** (`InventoryFiles::Check`), made by the job that
kept a reading, for the latest file only, with readings that were started
after it was made, at the same location:

| A row | |
| --- | --- |
| `as_said` | On hand is the file's number, and available and committed together are what follows from it. An order since moves a unit between the two and changes nothing here. |
| `not_changed` | On hand is what it was: not imported yet, or refused. |
| `other` | Neither. |
| `gone` | The shop has no such variant any more. |

A row that was `as_said` once stays so; the others are looked at again with
the next reading, until all were or another file is made. Beside the rows,
every other variant with another number on hand than when the file was made
is counted and named (at most 100). A shipped order, a return and the
import's own stock run do that too, and the code cannot tell them from the
import. So where such a variant changed during the try, the whole file waits
until a person says that the import did not do it (`others_confirmed_by`),
for the result they saw; and it cannot be said while a row of the try is not
as it should be.

**The undo** (`InventoryFiles::Reversal`): for each row of a file the number
from before, with the file's number as `On hand (current)`. It needs a
reading started after the file was made, at most 24 hours old, and no export.
A row is in it only where that reading found the file's number, and never
for a variant the import keeps, or a product it knows, by now. It is a file like the
others: kept, downloaded, imported by a person, checked.

**Limits, as built.**

* Shopify's import was not tried. Two assumptions of the plan are what the
  try shows: that a product the file does not name stays as it is, and that
  available follows from on hand.
* A sale between the reading and the import leaves on hand alone, so
  Shopify takes the row, and one unit less can be bought than the file says.
* A file that was downloaded can be imported later, whatever changed since.
  Only `On hand (current)` stands against that. The page asks to import it
  soon.
* An order the shop already has and StoreMate does not know yet when the
  export is made counts twice: as committed in the shop and as a free unit.
  Only an export made some time after the last order, once StoreMate shows
  it, rules that out; the code cannot see it.
* A purchase that StoreMate does not have is no unit of the owner's here.
* StoreMate's purchases export says no time at all. It counts as made when it
  was uploaded; the page asks to export both files anew.
* A file made on a reading of the API stays good while the next readings say
  the same, and also after one that changes none of its rows. It keeps until
  when StoreMate knew the sales as it was made (`units_known_until`).
* The undo of the whole file does not have the product of the try, whose
  number was right already: it needs the undo of its own file, and the page
  says so.

### Taken in for the stock

The fourth pull request of the revised plan of
[#51](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/51)
(section (c), as built). A product the shop had before the app, and that the
supplier still lists, needs three things before the stock rule can keep it:
its listing, the link, and which variant of the shop is which variant of the
listing. The page "Take in for the stock" (`/admin/shop_inventory/take_ins`,
linked from the panel of the comparison) makes them for the ticked products
of a page. **It writes nothing to the shop, takes no stock over and asks no
model.**

**The ways a product goes** (`OlderProducts::TakeIns`, worked out anew each
time from the products classed "still listed"):

| Tab | What it is | Who goes on |
| --- | --- | --- |
| Listing not read | The app has the listing's card from the catalogue walk and never read its page. | A person ticks it: "Read the listings of the ticked products". |
| Listing asked for | The page is to be read. | The hourly synchronisation. |
| Ready to take in | Read, and code found the pair of every variant. | A person compares the pairs and ticks: "Take in the ticked products". |
| Choose the variants | Read, and at least one variant has no certain pair. | A person chooses for each variant, or leaves its stock to the shop, and ticks. |
| Being taken in | Confirmed; the job links it. | Nobody: a few minutes. |
| Taken in | Linked; its stock is still the shop's. | A person takes its stock over, with others ([Taking over many](#taking-over-many)) or on its page. |
| Not possible here | Nothing shows that the listing is old; its page is gone; the import prepares it already; or its page names no variant. | The page says what to do. |

Nothing is ticked beforehand, and a page has one button. A row carries a
signature of what it showed; where anything of it is another by the time of
the save, the row is left alone and the page says so
(`OlderProducts::TakeInRequests`, the one writer of `stock_take_ins`).

**Reading the listings** (`Synchronization::StockListings`). The hourly
`suppliers:sync` entry reads the listings asked for, after its own run and
after the slice of the catalogue walk, through the synchronisation itself
(mode `refresh`): its lock per supplier, its throttle, the robots policy, a
`sync_runs` row (`stock_take_in`). At most ten minutes an hour and never past
minute 25 (with less than one listing's reading left, 40 seconds by the
defaults, nothing is begun), so that it never holds the lock when the entries of :30 or of the
next hour start; products with units on offer first. After a refusal nothing
is read until a synchronisation went through. A page that could not be read
three times is given up, with a sentence. A listing that was made from its
card and not read yet is read here only: the synchronisation's own queues,
new and failed listings alike, leave it out until its page was read once.
While a refusal holds the reading back, the page says so.

*How long.* The supplier's requests are 10 seconds apart
(`min_request_interval_seconds`). A listing with one variant needs three (its
page and two prices), about 30 seconds; with two variants five, about 50. The
checks of its pictures, half a second apart, are counted as 10 seconds (20
pictures). That is 10 to 15 listings an hour, and what the page says:

| Listings | Hours, about |
| --- | --- |
| 20 | 2 |
| 100 | 7 to 10 |
| 300 | 20 to 30 |

An hour in which the catalogue walk uses its ten minutes leaves five to ten
for this.

**It is not new.** The listing is made from its card with the date of its
first picture, and only where that picture is more than 7 days older than the
day the app first reads it (#114). So `published_at` lies in the past: it is
not among the latest listings of the API, the feeds or the admin interface,
not a new listing of the scheduled run, and the daily report counts it as
"older at the supplier". A consumer of the changes (`updated_since`,
`list_product_changes`) learns once that it exists, with that old date
([`MCP.md`](MCP.md), "How the delta works"). Where the picture's address
states no date, the product is "not possible here": a date is never guessed.

**Which variant is which** (`OlderProducts::Pairing`). By the option values
alone, by code. Values are compared as they are written, but for case and
spacing: "A+" is not "A", "白" is not "黑", "LED" is not "With LED", and a
letter is not read as an edition. A scale is read in either spelling ("1/6",
"1:6 Scale"). A pair is certain where

* under every option both sides name alike, both have the same value ("Head:
  Red, Body: Blue" is not "Head: Blue, Body: Red");
* of the options only one side names so, each side has at most one with a
  value beside a scale, and the two are the same;
* every scale the shop's variant states is the listing's variant's, or the
  one scale the listing has;
* and every other variant, on either side, says something that rules it out.

One variant on each side is a pair where neither names a version but
"Regular" and the scales do not disagree. Everything else is a person's: a
listing with several scales whose variant names none, for one, says nothing.
The supplier states no SKU, so the plan's comparison by SKU has nothing to
compare. The page has a choice for every variant, also where code was
certain: its pair is chosen beforehand, and a person can change it.

**The link** (`StockTakeInJob`, `OlderProducts::TakeIn`,
`Imports::Decisions#take_in_for_stock`). The job reads each product in the
shop once more, by queries. Where its title, its variants, their SKUs or
option values are not what the page showed, or the listing has other
variants, or one with another name, option or scale, nothing is linked and the row says why. Otherwise one transaction
makes the prepared product on the hold `stock_only`, a variant without a
price for each variant of the listing, the link (origin `existing`) and the
pairs, which are observed only, logged as a decision of the person.

**What the hold means.** No step runs, also not when a person starts a run;
no model is asked; the product is never `ready`, and no push creates,
completes, activates or prices it. A discount is refused until the stock of its
variant is taken over; then a person's discount is written as for every product
the shop had ([Discounts](#discounts)). It is in no count and no list of the
products being prepared; "Products" shows it under the hold "Taken in for
the stock only", and among those with a successor proposed (#170). A maintenance run does not pair further variants of it: one a
person left to the shop stays there. "Release" makes it an ordinary prepared
product, which costs model work; its page says so.

**The stock stays the shop's until it is taken over**, for up to 50 products
together ([Taking over many](#taking-over-many)) or on the product's page
([Taking the stock over](#taking-the-stock-over)). From then on it follows the
same rule as the stock of a product the import created, **a refill included**
(owner, 2026-12-24): own units first; otherwise two on offer while the
supplier delivers, filled up again once both are sold; 0 once it no longer
delivers. The hold keeps everything else of the product back, not the refill
(`ProductPlan::Plan#refills?`, the one place that says so). What else holds a
refill back holds this one too: the shop's entries not read or too old, a
listing that could not be read just now, a successor listing proposed. A
product that is released from this hold is an ordinary one: its refill then
waits until it is `ready`, or in review and active in the shop.

**Undoing it, before the take-over:** "Remove link" in the section "Shop" of
its page. The product then stands in the comparison and on this page again.
The app keeps the listing, and the product keeps its hold. It is linked anew on
the page "Take in for the stock" only: a link without pairs would leave its
stock with no way to be taken over, so "This is the product" is not offered and
`link_shop_product` is refused. The other way is "Release", which makes it an
ordinary prepared product. The section "Shop" says both.

**Limits, as built.**

* Between taking in and taking over the product stays in the comparison. Once
  the supplier no longer lists it, it is under "No longer listed" again and in
  the stock file. A listing that is only sold out and still in the catalogue is
  "still listed", as for every older product: nothing lowers it before the
  take-over.
* Pausing or excluding such a product is refused: nothing is prepared for it
  anyway, and the release of another hold would prepare it.
* A listing whose variants change after it was taken in keeps the pairs a
  person confirmed; a variant that is new at the supplier gets none.
* The product follows a new listing only once the one it was taken in with
  closed, by a join (#170). Its stock stays while such a successor is proposed,
  under the conditions of every product.

### Chosen where the rule leaves room

Each of these is one place in the code and has tests; a different decision
is a small change.

| Rule as built | Where |
| --- | --- |
| What was sold is never below 0: a unit that came back makes nothing sold, never something bought. | `Stock::Policy` |
| Every purchase of a variant the import created counts, whatever its date. For a variant that was taken over a purchase counts from the day after the take-over, while the units stated with the take-over count at once; one dated before is kept and not counted. | `ShopVariant#purchased` |
| A purchase is recorded once per source, reference and variant; a row of a file needs a reference and names the shop's variant, or a SKU exactly one variant has. | `Purchase`, `Stock::PurchaseImport` |
| Several listings behind a variant: sold out before closed before unknown before delivers. A stated number several prepared variants draw from is shared out, rounded down. | `Stock::Supply` |
| A listing not read within 72 hours is unknown. A refill rests on a reading of the last 30 minutes, which the run makes itself where it is older, in a dry run too: a dry run may send requests to the supplier, through the synchronisation. | `STOCK_SUPPLIER_MAX_AGE_HOURS`, `STOCK_REFILL_READING_MINUTES`, `Shopify::Maintenance` |
| A new product whose listing is unknown, closed or gone for a variant is not created (`stock_undecided`); a variant sold out at the supplier is created with 0. | `Shopify::ProductPlan`, `Stock::Policy.starting` |
| A push that would create reads again only the listings that are unknown by their age alone, once each, and none of a supplier that refused its latest synchronisation; a listing whose last reading failed waits for "Re-fetch details". | `Shopify::ListingReading` |
| A listing read again for the starting stock while a step of the preparation is due stops the push (`preparation_due`), whatever the step: the push does not tell a change that matters from one that does not. | `Shopify::Push#check_preparation` |
| Lowering and the owner's own units are written also while something blocks the plan; a refill, a price, a cost and the warehouse location the plan names are not ("Released in China" is, #168). For a discount the owner decided (2026-12-13; see [Discounts](#discounts)). | `Shopify::Maintenance` |
| Taking the stock over rests on a reading of at most 30 minutes, the one the page showed, of every variant the import does not keep yet. | `Imports::Decisions#take_over_stock` |
| On the page for many, an export of StoreMate older than a day proposes no units; a product's own page still shows its proposal. Where StoreMate's API counts, neither page proposes any. | `OlderProducts::TakeOvers` |
| Any signed-in administrator may take a stock over and give it back, for one product or for many. | `Admin::StockTakeOversController`, `Admin::ShopController#give_back` |
| A stock given back is never more than the shop had at the take-over, also where units came back meanwhile. | `Stock::Policy.put_back` |
| A listing shown as closed whose last reading failed is unknown until it is read again (decision 7 of #51); gone is checked first. | `Stock::Supply#listing` |
| A proposed successor holds a closed, a gone and a sold-out listing, after the own units (decision 1 of #51); a proposal for a listing that was no pre-order holds only with an identical or similar photo stored on the row (#68). | `Stock::Policy::HELD`, `SuccessorCandidate#holds_stock?` |
| A product taken in for its stock is recognised in a new listing by the listing a person confirmed, the shop's title, the supplier's option words and the shop's own pictures; a letter, or a person's word on "Stock sync" against it, makes it a person's case (#170). | `Imports::Successors::TakenIn` |
| The stock is written with the reason `correction`, without a reference document, and with one idempotency key per run and inventory item. | `Shopify::Maintenance` |
| The receiver takes one topic, a delivery once (`X-Shopify-Webhook-Id`, not the event ID, which several subscriptions share) and no body over 16 KB; the secret falls back to the client secret. A number for a variant whose stock is still the shop's is taken only at the location the import would keep it at. The deliveries are kept, never cleaned up. | `Stock::Webhook` |
| The reconciliation and the webhook's job are not retried: the next reading or delivery brings the number. | `StockReconciliationJob`, `StockWebhookJob` |
| The admin interface takes a purchase only for a variant whose stock the import keeps. | The section "Shop" |
| A variant the import created whose SKU it replaced itself is identified by the option values it was created with. | `Stock::Mapping::Creation#sent_for` |
| The last day of a discount is the last day it holds (Europe/Berlin); it is over from the next day. | `Discount#on?` |
| Where the shop's price of a product the import created is above the plan's, that price is the regular price a discount starts from. | `Discounts::Policy` |
| A new amount or last day changes the open discount in place; one a person ended that a run has not put back yet is wanted again. A closed discount is not opened again: a new entry is a new row. | `Imports::Decisions#set_discount` |
| A discount may be entered for a draft; the activation then refuses the draft, as it refuses every difference (`draft_differs`). | `Shopify::Push` |
| A variant the import has not paired gets no discount. | `Imports::Decisions#set_discount` |
| A link stays once a variant had a discount, open or closed, as it stays once purchases were recorded. | `Imports::Decisions#unlink_shop_product` |
| The scheduled run writes the stock of what only cuts to 0 first, then of what else lowers, then of the rest; within each, of the product it looked at longest ago first, then by ID. | `Imports::Automation::MaintenanceCheck#due` |
| The scheduled run writes one product's stock at most six times a business day (`restless`): something else changes the number back, and a person looks. | `Imports::Automation::MaintenanceCheck::PER_PRODUCT` |
| Three failed or unknown stock writes of the scheduled run in a business day end its stock writes for the day. | `Imports::Automation::Maintenances::DOUBTS_A_DAY` |
| A stock write of the scheduled run rests on its own dry run of at most ten minutes ago, of the same run. | `Imports::Automation::MaintenanceCheck::FRESH` |

### Checked against the live shop

Queries only, on 2026-12-10, from a development machine with the local
database (nothing was written to the shop, to Seal or anywhere else):

* **The level query** (`StockLevels`) is valid against `2026-10`: a full
  batch of 50 inventory items costs 3 points, requested and actual (bucket
  2000, refilled at 100 a second); all 50 had a level at the shop's
  location.
* **A dry run of keeping the stock** of the ten linked products: nothing to
  send. The eight products the shop had: `stock_not_taken_over`, three of
  them also `plan_blocked`. The two products the import created: at first
  `stock_not_recorded`, because the import had replaced their SKUs on
  2026-12-09; that is what the identification by option values above
  fixes. After it, and after their two listings were read again
  (`STOCK_CHECK_BATCH_SIZE=2 bin/rails stock:check_suppliers`: 9 requests
  to the supplier, both still pre-orders without a stated number), their
  three variants are kept, offered 2, the shop has 2: `on_offer`, nothing to
  write. Before that reading their listings were a week old in the local
  database: `supplier_unknown`, and nothing would have been written.
* **The reconciliation** read the 11 variants the import knows in one query
  and recorded their numbers.
* **Not checked live**: a stock write (there is no test shop, and the owner
  has not asked for one), the webhook receiver (no subscription exists), the
  take-over, a purchase and a refill. The specs cover them against the
  stand-in shop.
* **Discounts are not checked live**: nothing was sent to the shop for them.
  `compareAtPrice` as a field of `ProductVariantsBulkInput`, and `null` as
  the way to remove it, are taken from Shopify's reference and not read
  from the schema of `2026-10`. A field the schema does not have fails the
  whole request before anything is written (the step is `failed`); a
  `null` that removed nothing shows in the read-back (`differs_after_write`).
  Reading a variant's `compareAtPrice` ran against the live shop in the
  inspection. How the theme and Seal's instalment plan show a compare-at
  price, and whether the shop has markets with prices of their own, is not
  known: the run writes the variant's base price and nothing else.

## Reading only

* `Shopify::Client#query` looks at the document before it sends anything
  (`Shopify::Document`). A document with a mutation or a subscription raises
  `Shopify::ReadOnlyError`; no request is made.
* A client that may write has to be built with `allow_mutations: true`, and
  a Seal client that may write with `allow_writes: true`. Three places do
  both, each only when `Shopify::WriteConfirmation` says that who, which
  products and which shop were said: the task `shopify:push` with
  `WRITE=yes`, a name, the products and the shop's domain typed out;
  `ShopPushJob`, which a push confirmed in the admin interface queues (the
  button of a page that names the product and the shop), with
  `SHOPIFY_ADMIN_PUSH_ENABLED` on; and `Imports::Automation::Writer`, the
  scheduled run, with `IMPORT_AUTOMATION_SHOP` naming the configured shop.
  The first two write pushes, activations and maintenance runs; the third
  creates new products as drafts (stages `drafts` and `activate`), keeps
  the stock and sets "Released in China" under `IMPORT_AUTOMATION_STOCK`,
  writes the prices under `IMPORT_AUTOMATION_PRICES`, and activates the drafts
  it created itself (stage `activate`, #29), and nothing else. A fourth place
  builds a Shopify client that may write and no Seal client:
  `FranchisePushJob`, which "Confirm" of the page "Franchises" queues, with
  `SHOPIFY_ADMIN_PUSH_ENABLED` on, when who, which franchise and which shop
  were said, for one `metaobjectCreate`
  ([A franchise's entry](#a-franchises-entry)). `spec/services/shopify/push_spec.rb` checks that there is no fifth
  place, that the third is called by the scheduled run alone and not from a
  job, and that it names no activation, maintenance run or SKU replacement;
  that the fourth builds one client from a confirmation that names a
  franchise, is queued by the franchises' controller alone, and that
  nothing of the scheduled run or the recurring tasks names it.
  In the stage `dry_run` the scheduled run builds clients that read
  (`Shopify::Client.new`, `Seal::Client.new`) and makes dry runs only.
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
| `ThrottledError` | Shopify still throttled after six waits, or answered HTTP 429 (after the HTTP client's own retries for a query; at once for a mutation). |
| `GraphqlError` | Any other error in the answer, also when part of the data came with it: a caller never works with half an answer unknowingly. |
| `RequestError` | Network failure, an unexpected HTTP status, a body that is not JSON. |

All requests go through `Http::Client.for_service` with the shop's domain as
the only allowed host: SSRF guard, no redirects, size limit, no SDK
(`AGENTS.md`, rule 6).

**Rate limit.** The API charges points per query and refills them per second
(100 on the standard plans). A throttled query is repeated after the time the
API's own cost report implies, at least one second and at most thirty.

**A mutation is sent once** (#28), also at the transport level. A query keeps
the HTTP client's retries after a timeout, a failed connection, a 5xx or a 429.
A document that changes something goes through an HTTP client that retries
nothing (`max_retries: 0`), and so does Seal's append: a request whose answer
timed out or came back 502 or 504 may have been carried out, and a
`productSet` sent again would create a second product, since the link row is
written only once an answer arrived. Such a request raises `RequestError`,
and the push records the step as `failed`. A 429 on a mutation is not sent
again either: it raises `ThrottledError`, the push fails and is recorded, and
an attempt of the scheduled run is closed and never tried again. Two answers
are repeated for a mutation all the same, because Shopify refused the request
before it ran it: `THROTTLED` in the answer (waited out as above), and a
rejected token (401 or 403: one new token, one more try).

After a failed or unknown write, a person looks in the shop before anything
is pushed again. The product's next dry run finds a product that was created
without an answer by its SKU or its title (`sku_in_shop`, `title_in_shop`)
and stops; the person links it (`Imports::Decisions#link_shop_product`) and
completes it with a push of their own. An append to Seal that failed is
checked in Seal's rule, which the next push asks before it appends.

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

The reading of 2026-12-08 confirmed the first part: the group is visible
and belongs to Seal Subscriptions, not to this app. The owner assigns it by
hand today and would like it to happen by itself.

So the assignment goes through Seal's own Merchant API (owner, 2026-12-08:
it has to happen by itself). What Seal's documentation and its PHP client say
(read on 2026-12-08):

| | |
| --- | --- |
| Base URL | `https://app.sealsubscriptions.com/shopify/merchant/api/` |
| Token | per shop, from the Seal app (Settings, General Settings, API), sent in the `X-Seal-Token` header |
| Rules | `GET subscription-rules?page=1`, `GET subscription-rule?id=<id>` |
| Adding products | `PUT subscription-rule/append-product-variants` with `{"id": <rule>, "product_variants": [{"product_id": "<product>", "variant_id": null}]}`; `null` stands for all variants, and what the rule has stays |
| Limit | 10 requests at a time per token, HTTP 503 beyond |

"Edit subscription rule" (`PUT subscription-rule`) **replaces** the products
of a rule with the list it is given. The application has no call for it.

What exists: `Seal::Client` (reads; `append_products` is refused unless the
client was built with `allow_writes: true`, which only a confirmed write
does: the task `shopify:push` or `ShopPushJob`), `Seal::Rules` (finds the rule with a name and tells
whether a product is in it), the step `selling_plan` of the push, and

```bash
bin/rails seal:rules     # the rules and how many products each lists; reads only
```

`seal:rules` writes the first page as Seal answered it to `tmp/seal/`.

What the first reading with a token showed (2026-12-08):

* An answer is `{"success": true, "payload": {"subscription_rules": [...],
  "page": 1, "total_pages": 1}}`. A rule has `id`, `name`, `option`,
  `intervals`, `interval_unit`, `payment_type`, `product_variants` and
  `selling_plans` (each with Shopify's `selling_plan_id`). It does not name
  its selling plan group; rule and group are matched by their name.
* `product_variants` is a list of `{"product_id", "variant_id"}`: Shopify's
  numbers as text, `variant_id` null for a whole product.
* The shop has one rule, "Partial Payments" (`122349`), with 926 whole
  products and 821 single variants.
* **Seal's list is not the shop's.** Shopify's group has 948 products and
  1225 variants. 22 products (all but one created 2026-12-02 to 12-04) and
  468 variants are in Shopify's group and not in Seal's rule; nothing the
  rule lists as a whole product is missing in the group. The newest product
  the rule lists is of 2026-05-07. The reason (owner, 2026-12-08): the plan
  is assigned on the product's page in the Shopify admin, which may add a
  product to another app's group; Seal's rule does not learn of it.

What follows:

* Whether a product has the plan is asked of Shopify
  (`Shopify::ProductState`), never of Seal. Seal's list is only used to not
  append a product twice.
* A product the owner assigned by hand is in the group and not in the rule.
  The import leaves it so: it appends only where Shopify says the product
  lacks the plan.

**The first append** (2026-12-08, with the owner's word, one product through
`shopify:push`). The question was what Seal does to the group when its rule
is appended to: had it written the group again from its rule, the 22
products and 468 variants the rule does not list would have lost the plan.
The members of Shopify's group (`sellingPlanGroup.products`,
`.productVariants`: queries) and the entries of the rule were read before
and after:

| | Before | After |
| --- | --- | --- |
| Products in Shopify's group | 948 | 949 |
| Variants in Shopify's group | 1225 | 1225 |
| Entries of Seal's rule | 1747 | 1748 |

Nothing left the group; the one product joined it, and the rule gained the
one entry `{"product_id": "<product>", "variant_id": null}`. The product
was in Shopify's group when the push read it back, seconds after the call,
and a third reading seven minutes later showed the same.
So appending adds, as Seal documents it, and the push may append for every
product of a run. Should a read-back ever not show the group yet, the push
ends `incomplete`; the next run asks Seal first and appends nothing twice.

Appending is a write to the shop's configuration like any other: dry run by
default, the owner's word first.

## In the admin interface

The page "Prepared data" of a product has a section **Shop**. No request of
the interface contacts the shop: what the shop has is read in a job, and the
page shows what the job recorded, with its time.

Since #77, PR 4b the section reads in the order a person acts
([`design/README.md`](design/README.md), "The product page"): the status
(the link, the scheduled run's rows, what is being read or written), then
the action (the link to the page that confirms a write, where the latest
dry run offers one, and the three dry runs), then the latest push, which
is what the action rests on, then what the shop has with its two
decisions, and under that card the stock, the purchases and the discounts
as cards of their own. Three things are folded: "What the dry runs do"
(the sentences that explain the three buttons), "What it would send" (the
steps of a latest dry run, the same list the confirmation page shows) and
"Earlier pushes" (the four before the latest). The rebuild changed no
condition, no form and no sentence.

| | |
| --- | --- |
| The link | Which product of the shop this one is, how it was found, who said so, and the status it had in the shop when a push last read it (`shop_pushes.product_status`), with the time. A link the shop had can be removed; the link of a product the import created stays. |
| Other statues | The products of the shop a person said are other statues, with what they were found by and their SKUs. Taken back here while the product has no link. |
| What the shop has | The products the latest reading found, what each was found by, its SKUs, and what was decided about it: this product, another statue, linked to another prepared product, or nothing yet (then it stands in the way). |
| Stock | For a linked product, per variant: what the supplier says and when it was read, bought, offered, sold, what the shop has (and when, and how it was learned), the rule's number and why, and who keeps the stock since when (`Stock::Status`). The purchases, with "Record the purchase" and "Void"; for a product the shop had, "Take the stock over", with the proposal of what is in use of StoreMate, the export or the reading. For a closed or gone listing a sentence: the shop offers the owner's own units, otherwise 0, and the next run of keeping the stock writes it; where a successor listing is proposed, that the stock stays until it is decided, with a link to the proposal's panel. No button (see [Stock](#stock)). The discounts, for both origins once variants are paired: per variant the regular price as far as the database knows it and the open discount (amount, the price it leaves, last day, who entered it, its state and whether a run is due), with "Save the discount" and "End the discount", and the latest five closed ones (see [Discounts](#discounts)). |
| Pushes | The latest five rows of `shop_pushes`, dry runs and writes, with status, time, who (a person's address, or `scheduled run`), the steps and what stood in the way; the notes of the latest. Under a push that creates the product, one line with the product type and Shopify's standard category it gets. The latest is in sight, directly under the action; where it is a dry run with steps, "What it would send" lists each step with its operation and summary (`Shopify::PushReport.summary`); the four before it are under "Earlier pushes". |

The variants' table of the same page offers the shop's entries for scale,
edition and colour, and its button **"Read the shop's entries again"** reads
them in a job, by queries, and prepares the product afterwards (see [The
shop's references](#the-shops-references)).

**Reading the shop** ("Read the shop (dry run)") is a dry run of the push in a
job (`ShopPreviewJob`): queries only, recorded in `shop_pushes` with what it
found (`matches`) and the digest of its plan. For a product the shop does not
have, the job first reads the supplier's listing again where its last reading
is too old for the starting stock (see
[The starting stock](#the-starting-stock)); the button and the notice say
so. Before that, as every push does, it reads the shop's references again
where they are missing or older than 24 hours (see
[Read again by a push](#read-again-by-a-push)): they are the shop's, and the
notice "Reading the shop…" covers them. What was asked for is a row of
`shop_push_requests`; the job takes it up once (`started_at`), so a job that
runs again after a restart of the worker reads nothing again. While a request
is waiting or running the page refreshes itself and no second one is taken;
one that never started, or never finished, within ten minutes is shown as
such. A product that is being prepared at that moment is not read
(`product_busy`).

**The dry run without a click** (built as #97 asks: the owner's two
clicks, "Finish review und Push to shop", leave none for it).
`Shopify::AutoPreview.request(prepared, by:)` does what the button "Read the
shop (dry run)" does and nothing else: a row of `shop_push_requests` for the
person, marked as nobody's click (`automatic`), and `ShopPreviewJob`. It is
called by a person's POST about that product, and by nothing else:

| The POST | The dry run |
| --- | --- |
| "Finish review" that leaves the product `ready` | of a push |
| "Release" that leaves it `ready` | of a push |
| "This is the product"; "Another statue" where no preparation follows | of a push |
| Any POST that queues a preparation (a correction, an unlock, an image, a place, "Prepare again", "Read the shop's entries again", a successor's decision, "Another statue" with a SKU or the title), at the end of that preparation (`ProductPreparationJob`, which is told who asked), where it leaves the product `ready` | of a push |
| The confirmation of a push that left a draft the import created and read back `done` (`ShopPushJob`) | of the activation |

It queues none where Shopify is not configured; the product is held, not
`ready` or not eligible, or a preparation of it still waits; a request of
the product waits or runs; or the product's latest push is a person's dry
run, of whatever kind, that still shows the product as it is (younger than
30 minutes, no decision after it, the shop's domain unchanged, the plan's
digest): a preparation that ends after a person checked the stock, or a
draft for its activation, does not put another dry run in its place. So
one POST brings at most one dry run. It differs from the button's in one
thing: it lifts no doubt about a write (see "A write in doubt" below),
since nobody asked for it after looking at the shop. Never a page view (a GET),
a script, a timer, a webhook or the scheduled run, which makes its own
(`spec/services/shopify/auto_preview_spec.rb` finds every caller). What it
costs is what the button costs, since it is the same job.

**Something in the way.** While the product's latest push was blocked and
still shows the product as it is (no decision after it, the plan's digest;
`Shopify::Overview#in_the_way`), each blocker that has a place on the page
links to it (`Admin::ProductHelper#blocker_action`), and the main action is
the first of them:

| Blocker | Leads to |
| --- | --- |
| `sku_in_shop`, `title_in_shop`, `similar_in_shop` | "What the shop has" (`#shop-has`), with "This is the product" and "Another statue" |
| `franchise_not_in_shop`, `warehouse_location_not_in_shop`, `references_missing`, `references_outdated` | the variants (`#shop-entries`), with "Read the shop's entries again" |
| `option_value_missing`, `variants_indistinct`, `no_variant`, `sku_missing`, `price_missing`, `cost_missing` | the variants (`#shop-entries`) |
| `no_image`, `description_missing`, `studio_missing` | the images, the descriptions, the studio's field |
| `stock_undecided` | the listing on "Supplier data" (`#reading`), with "Re-fetch details" |
| `preparation_due` | "Prepare again", as the main action |

Settling one is a POST of the table above, so the dry run follows by
itself; the two exceptions are the listing's "Re-fetch details" and what is
settled in the shop, after which a person reads the shop with the button.
A blocker without a row here keeps the dry run as the main action.

**The decisions** are offered on the products of the latest reading and on
nothing else: no ID of the shop is typed in, and the server takes only an ID
the reading found. "This is the product" links it
(`ProductLinks.link_match`); "Another statue" says it is another statue
(`ProductLinks.declare_other_statue`) and, where the shop's product has one
of the SKUs, queues the preparation that gives this product a SKU of its own
(`ProductPreparationJob`; no decision runs a step). Each is a decision of
`Imports::Decisions`, logged, and refused while the product is being
prepared. The shop is not asked again for a decision: the reading may be
older than the shop, and the page says when it was made. A link to a product
the shop has deleted since is found by the next push (`shop_product_missing`)
and can be removed.

**The supplier catalog** (`/admin/products`) says in its column "Shop"
whether each listing is in the shop: a ring whose colour says who is next
(#171; [`design/README.md`](design/README.md), "The column Shop"). It is green when the prepared product
the listing belongs to has a link, whatever its latest push left open. A draft
is green too; an archived product and an unlisted one (only its link shows
it) are grey.
A word stands beside the ring: "Active", "Draft", "Archived", "Unlisted" or "In shop"
(while no push has read the status) of a product of the shop, "No longer in
the shop" (below), "Not prepared", and of a prepared listing that is not in the shop what happens
next (the table below, #158).
The ring's tooltip, which is also its text for screen readers, gives the
status the shop's product had when a push last read it, with the time, and
whether the import created the product or the shop had it; of one that is
not in the shop it says the word and why as one sentence. The ring of a
prepared listing leads to this section. The tabs
over the list go by these states (#171), each with the number of listings a
click on it lists within the other filters; the rarer states, "In the shop"
and "Not in the shop" are in the filter "Shop" (`?shop=`; `Admin::ShopStates`,
one query for all of them). The list reads the
links for its page from the database in two queries (`Admin::ShopLinks`), by
the rules of this section (`ShopPush.latest_state`, `ShopPush#status_of`),
and asks the shop nothing.

**A product the shop no longer has** (#171). A push that looks for the linked
product and does not find it records `shop_product_missing`. Where that is
what the latest push that looked says (`ShopPush.latest_state`,
`ShopPush#missing?`), the product is "No longer in the shop": in both lists,
each with a filter for it (`?shop=gone`), on the product's page with the time
of that reading, on the dashboard and in the daily report. Until #171 these
showed the status the product had before. It is from the database: a product
deleted in the shop since is found by the next push of it, also by one that
something else stops first (a pause, a product with the same SKU a person
made by hand): such a push asks the shop for the linked product by its ID
(`Shopify::ProductState.exists?`, one query), and is blocked as before. Only
a complete answer without the product counts. Where that request fails, or
the shop's products could not be read a moment before, nothing is recorded
and the lists show what they showed. A push that stops before its plan is
built (references missing or too old, a confirmed dry run that is refused at
once) and a maintenance run that something stops first do not look. A
product that is back shows its status after the next push that reads it to
the end, so "Read the shop (dry run)" stays offered. "Push & activate", "Check the draft for activation" and the line on the warehouse
location are not, and the scheduled run does not count it as a draft to
activate. It is in no number of the products in the shop, and "Something
open" is not said of it. It is not "Not in the shop" either: it is not
created again. Once a person excluded it, it is "Excluded" like any other.
A push that creates a product and does not find it right afterwards says
nothing of the kind: the shop may not show it yet.

**What happens next with a product that is not in the shop** (#158;
`Admin::ShopOutlook`), the same words in the supplier catalog, in Products
and on the product's page:

| Word | When | The line under it |
| --- | --- | --- |
| Planned | It is ready, and the scheduled run creates it as a draft by itself, or what holds it ends without a person | nothing, or what it waits for: "No dry run yet", "Somebody is working on it", "Side product, its turn has not come", "Has to be prepared again" |
| Ready, waits for you | It is ready, and the scheduled run does not create it by itself | why, with what stands in the way by name: "Maybe in the shop already", "Translation missing", "Scheduled run: its stage creates none", "Listed before the scheduled run's first day" |
| In review | A person has to look at it | nothing: Products names the reason |
| Paused | A person paused it | nothing |
| Excluded | The import or a person excluded it | why, in the supplier catalog; Products names it under "Open" |
| Joined | It went into another product of the shop | nothing |
| In preparation | It is new, or a step of its preparation waits | nothing |
| Failed | A step of its preparation failed | nothing |

"Planned" stands only where `Imports::Automation::DraftCheck`, which decides
for the run, says so ([`IMPORT.md`](IMPORT.md), "What the lists say of a ready
product"): not on a product the database says a person has to settle
something for, and on none at all while the run creates no products. The
run reads the shop and the listing again before it writes; what it finds then
changes the word. The words are read from the database. The number of
queries does not grow with the rows of a page, but with how many ready
products wait in line for the run.

**Products** (`/admin/imports`) says the same of each prepared product in
its column "Shop" (#77, PR 3): the shop's status when a push last read it
("Active", "Draft", "Archived", "Unlisted", "In shop, status not read"), that the shop no
longer has it, or what happens
next, in the words above; "Something open" where the latest push of a product
in the shop left something open; and what the latest dry run would do ("Dry
run: would create", and so on), but not "something in the way" where the line
before names it already. Its filter "Shop" has "Not in the shop: planned" and
"Not in the shop: ready, waits for you" too, and the two lists hand them to
each other. It reads the links and the dry runs for its page by the same rules:
`Admin::ShopLinks.for_prepared` (two queries: the links and the latest
readings), `.open_among` (one query, the filter "open"), and
`.dry_run_verdicts` (one query per verdict), and asks the shop nothing. A
product that is not linked has no status, whatever a push read.

**The dashboard** (`/admin`) counts the shop from the database and without
asking the shop (`Admin::ShopNumbers`). Under "More numbers" its strip "Shop"
shows:

| Number | What it counts | Leads to |
| --- | --- | --- |
| In the shop | Prepared products with a link, without those the shop no longer has, and how many of them the import created or the shop had | `/admin/imports?shop=yes`, `created`, `existing` |
| Something open | Of these, those whose latest push, a dry run or a write, was `incomplete`, `blocked` or `failed` | `/admin/imports?shop=open` |
| Status when last read | Of these, how many the latest reading found active, a draft or otherwise, how many no push has read, and the time of the oldest of these readings. Beside it, how many the shop no longer has | only "no longer in the shop": `/admin/imports?shop=gone` |
| Prepared | Every prepared product, with how many are `ready` and how many `excluded` | `/admin/imports`, `?state=ready`, `?state=excluded` |
| Supplier listings | The listings that are not delisted, excluded ones included | no list |

Further up on the page, the same reader gives (#77; `docs/design/README.md`,
"The dashboard"):

| Number | Where | What it counts | Leads to |
| --- | --- | --- | --- |
| ready, not in the shop (`ready_not_in_shop`) | the strip | `ready` and without a link (one the shop no longer has is not counted here); an excluded product is never `ready` | `/admin/imports?state=ready&shop=no` |
| Prepared products to review (`review`) | the strip, "wait for you"; "Waits for a person", "Products to review" | Prepared products in the state `review` | `/admin/imports?state=review` |
| Preparation failed (`failed`) | the strip; "Waits for a person" | Prepared products in the state `failed` | `/admin/imports?state=failed` |
| Successor listings to decide (`successors_proposed`) | "Waits for a person" | Prepared products with an open proposal of a successor listing, on either side | `/admin/imports?successor=proposed` |
| Franchises to confirm (`franchises_to_confirm`) | "Waits for a person" | Franchises a model proposed that no person confirmed | `/admin/franchises` |
| Side products that waited 14 days (`side_waited_out`) | "Waits for a person" | Side products that waited 14 days for their turn in the scheduled run and are a person's to decide (#121; `Imports::Automation::DraftCheck#waited`) | `/admin/imports?draft=side_waited_out` |
| Franchises not sorted (`franchises_not_sorted`) | "Waits for a person", only once a franchise is sorted as main; until then, where there is any franchise, a sentence says that side products are not spaced out | Franchises nobody sorted into main or side that the page "Franchises" asks to sort (`Admin::FranchiseList#unsorted`) | `/admin/franchises#sorting`, which says the same number |
| No longer in the shop (`gone`) | "Waits for a person"; the strip "Shop" | Linked products the latest push that looked did not find in the shop, without those a person excluded | `/admin/imports?shop=gone` |
| In the shop, something open | "Waits for a person" | As above | `/admin/imports?shop=open` |
| On offer, though the supplier no longer delivers (`Imports::Automation::MaintenanceCheck#to_zero`) | a tile of its own | Products whose stock the app keeps, with units on offer of a variant the supplier sold out or whose listing closed, where the stock rule therefore wants 0. Not among them: a variant the owner has units of, one whose successor is proposed, one the supplier says nothing certain of, a product whose stock the shop keeps itself, and a cut because the supplier states fewer. It says what is so, whether the scheduled run takes the product or not | `/admin/imports?stock=to_zero` |
| The shop's stock was read (`stock_read_at`) | the tile "Automation" | The time of the latest reading of the shop's stock levels the app recorded (`shop_variants.shop_read_at`); out of date after two days and a quarter of an hour (`Admin::StatusLine`) | no list |

`review`, `failed`, `ready` and `excluded` come from one grouped query
(`states`), which the page "Products" shows state by state.

A number is counted with the filter of the list it leads to
(`Admin::ShopLinks.prepared`), so that the two cannot differ. The latest push
and the status last read are those of this section: the push with the highest
ID, dry runs included (`ShopPush.latest_of`), and the latest push that looked at
the linked product (`ShopPush.latest_states`, `ShopPush#status_of`, `#missing?`).

**The page "Products"** (`/admin/imports`) counts the ready products by
what their latest push says when it is a dry run of a push, a person's or the
scheduled run's: would create the product, would complete it, blocked (with
the dry runs that could not read the product), nothing to send. Each number
leads to the list with that filter (`Admin::ShopLinks::DRY_RUNS`:
`?state=ready&shop=would_create`, `would_complete`, `dry_run_blocked`,
`nothing_to_send`), and the scheduled run counts its dry runs by the same
rules. A write after the dry run, or a dry run of an activation or a
maintenance run, leaves a product out of these numbers.

### What a person reads

The page shows for every blocker and every note of a push a plain sentence
and one thing to do (#118), as for the reasons of the preparation
([`IMPORT.md`](IMPORT.md), "What a person reads", which says how and why the
stored text stays as it is): `PlainWords::Pushes` makes it when the page is
drawn, from the stored problem. The code and the stored text are under
"Technical details" of the push, and in `bin/rails shopify:push`, which
prints them as before.

What is settled by a button or a field of this page does not ask for a dry
run, because it follows by itself (above); what is settled in Shopify, or
with "Re-fetch details", names the button that reads the shop again for the
kind of push: "Read the shop (dry run)", "Check the draft for activation
(dry run)" or "Check stock and prices (dry run)". Where only a write ends the
wait it names that too, since a dry run sends nothing: "Push into the shop…",
"Activate the draft…" or "Write the stock and prices…". The table shows the
sentences with the pushes switched on. A sentence that quotes the
codes of a dry run ("Push & activate", the scheduled run's checks) names
their labels.

With a made-up example each (`spec/support/plain_words_examples.rb`; the
specs hold this table against the code), for a dry run of a push:

| Code | Label | What the page says |
| --- | --- | --- |
| `on_hold` | Paused or excluded | A person paused this product. Press "Release". |
| `not_ready` | Not ready yet | This product is not ready for the shop yet. Do what the page asks for first. |
| `review_open` | Something is still open | Something about this product is still open, so no price of it is written and only its stock is kept. Do what the page asks for first. |
| `stock_only` | Taken in for its stock only | This product was taken in for its stock only, so nothing else of it is written. There is nothing to do. |
| `preparation_due` | Has to be prepared again | Something about the listing or the product changed, so it has to be prepared again first. Press "Prepare again". |
| `no_variant` | No variant to sell | No variant of this product can be sold. Press "Re-fetch details" on the tab "Supplier data" to see whether the supplier has one again. When it is done, press "Prepare again". |
| `sku_missing` | SKU missing | "Regular / 1:6" has no SKU. Enter it under "Variants & pricing". |
| `price_missing` | Price missing | "Regular / 1:6" has no price. Enter it under "Variants & pricing". |
| `cost_missing` | Cost missing | The shipping cost of "Regular / 1:4" is missing, so the app does not know what it costs you. Enter "Shipping EUR" under "Variants & pricing". The app does not know what "Regular / 1:6" costs you, because the supplier's price is missing. Press "Re-fetch details" on the tab "Supplier data". When it is done, press "Prepare again". |
| `option_value_missing` | Edition, colour or scale missing | "B: Sufolaki" has no edition, but other variants have one. Choose it under "Variants & pricing". |
| `variants_indistinct` | Variants look the same | Some variants look the same: they have the same edition, scale and colour. Give each its own edition, scale or colour under "Variants & pricing". |
| `stock_undecided` | Starting stock not known | The app does not know whether the supplier still has "Regular / 1:6", so it cannot set a starting stock. Press "Re-fetch details" on the tab "Supplier data" and wait until it is done, then press "Read the shop (dry run)". |
| `title_missing` | Title missing | This product has no title. Enter it in the field "Title" and save. |
| `description_changed_in_shop` | Description changed in the shop | Somebody changed the description in the shop after the dry run, so nothing was written. Press "Read the shop (dry run)". If it finds something to write, press "Push into the shop…" and confirm. |
| `lines_no_longer_released` | Lines no longer released | The lines of the letters are no longer released, so nothing was written. Look at them under "What the letters stand for" and release them again. Press "Read the shop (dry run)". If it finds something to write, press "Push into the shop…" and confirm. |
| `description_missing` | Description missing | This product has no description. Write it under "Descriptions" and save. |
| `no_image` | No image approved | No image of this product is approved. Press "Approve" at a good image in the "Gallery". |
| `studio_missing` | Studio missing | This product has no studio. Enter it in the field "Studio / manufacturer" and save. |
| `references_missing` | The shop's entries are not known | The app does not know the shop's editions, franchises and other entries yet. Press "Read the shop's entries again" under "Variants & pricing". |
| `references_outdated` | The shop's entries are too old | What the app knows of the shop's editions, franchises and other entries is too old. Press "Read the shop's entries again" under "Variants & pricing". |
| `shop_not_read` | The shop could not be read | The app could not read all products of the shop, so it cannot tell whether the shop has this one already. Wait a few minutes, then press "Read the shop (dry run)". |
| `skus_not_read` | The shop could not be read | The app could not find out whether the shop uses these SKUs already. Wait a few minutes, then press "Read the shop (dry run)". |
| `sku_in_shop` | SKU already in the shop | The shop already has the SKU studio-2-radahn: "Elden Ring - Radahn \| 1:6 Resin Statue \| by Studio 2". Decide under "What the shop has": "This is the product" or "Another statue". |
| `title_in_shop` | Title already in the shop | The shop already has a product with this title. Decide under "What the shop has": "This is the product" or "Another statue". |
| `similar_in_shop` | Maybe in the shop already | The shop already has a product that looks like this one: "Elden Ring - Malenia Blade of Miquella \| 1:6 Resin Statue \| by Studio 1". Decide under "What the shop has": "This is the product" or "Another statue". |
| `sku_of_other_statue` | SKU of another statue | "Elden Ring - Messmer" in the shop has the SKU this product would get. Two products cannot share one. Press "Prepare again": it then gets a SKU of its own. |
| `title_of_other_statue` | Title of another statue | "Elden Ring - Messmer \| 1:6 Resin Statue \| by Way Studio" in the shop has the title this product would get. Press "Prepare again": it then gets a title of its own. |
| `product_category_missing` | Shopify's category not found | A new product needs Shopify's category "Arts & Entertainment > Hobbies & Creative Arts > Collectibles", and the app did not find exactly one with this name. Press "Read the shop's entries again" under "Variants & pricing". If it stays like this, the app itself has to be changed. |
| `scale_not_in_shop` | Scale not in the shop | The shop has no scale "1:7". Create it in Shopify with exactly this name, then press "Read the shop's entries again". Or choose another scale under "Variants & pricing". |
| `edition_not_in_shop` | Edition not in the shop | The shop has no editions "Regular A" and "Regular B". Create them in Shopify with exactly these names, then press "Read the shop's entries again". Or choose another edition under "Variants & pricing". |
| `color_not_in_shop` | Colour not in the shop | The shop has no colour "Teal". Create it in Shopify with exactly this name, then press "Read the shop's entries again". Or choose another colour under "Variants & pricing". |
| `franchise_not_in_shop` | Franchise not in the shop | The shop has no franchise "Elden Ring". Create it on the page "Franchises", or in Shopify with exactly this name. After that, press "Read the shop's entries again". |
| `warehouse_location_not_in_shop` | Warehouse location not in the shop | The shop has no warehouse location "China". Create it in Shopify with exactly this name, then press "Read the shop's entries again". |
| `no_sales_channel` | No sales channel | The app knows no sales channel of the shop. Press "Read the shop's entries again" under "Variants & pricing". |
| `stock_location_unclear` | Location of the stock not clear | The app cannot tell where the stock belongs. It needs exactly one active location of your own. Check the locations in Shopify (Settings, Locations), then press "Read the shop's entries again" under "Variants & pricing". |
| `shop_product_missing` | No longer in the shop | This product is no longer in the shop. The app does not create it a second time. If it was deleted on purpose, press "Exclude from the import" under "More". |
| `studio_in_shop` | Studio not created | The scheduled run created no studio, because it found "BonLia" in the shop first. Nothing was sent. If it is the same studio, write it in the field "Studio / manufacturer" as the shop does, and save. If it is another one, push the product yourself: that creates the studio. |
| `scopes_missing` | The app lacks a permission | The shop does not allow the app to do everything this needs (missing: "write_products"). Approve the app's new version in Shopify, then press "Read the shop (dry run)". |
| `preview_outdated` | Something changed since the dry run | Something changed after the dry run, so nothing was written. Press "Read the shop (dry run)". If it finds something to write, press "Push into the shop…" and confirm. |
| `nothing_to_activate` | Not in the shop yet | The shop does not have this product yet. Press "Read the shop (dry run)". If it finds something to write, press "Push into the shop…" and confirm. |
| `nothing_to_maintain` | Not in the shop yet | The shop does not have this product yet, so there is no stock to keep. Press "Read the shop (dry run)". If it finds something to write, press "Push into the shop…" and confirm. |
| `not_created_by_import` | Not created by the app | The shop had this product before the app. The app does not change whether customers see it. Change its status in Shopify. |
| `not_a_draft` | Not a draft | In the shop this product is "archived", and the app only activates drafts. If you want to activate it from here, set it to "Draft" in Shopify, then press "Read the shop (dry run)". |
| `draft_incomplete` | The draft lacks something | The draft in the shop still lacks the images and a sales channel. Press "Read the shop (dry run)". If it finds something to write, press "Push into the shop…" and confirm. |
| `draft_differs` | The draft is different | The draft in the shop is not the same as this page. Different: the images. Change it here or in Shopify, then press "Read the shop (dry run)". |
| `images_not_ready` | Images not ready | The shop is still working on the images of the draft. Wait a minute, then press "Read the shop (dry run)". |
| `chain_outdated` | Something changed meanwhile | Something changed after the click, so "Push & activate" stopped. Press "Read the shop (dry run)". If nothing is in the way, click "Push & activate" again. |
| `chain_out_of_time` | It took too long | "Push & activate" took too long and stopped. Press "Read the shop (dry run)". If nothing is in the way, click "Push & activate" again. |
| `product_busy` | Somebody else was working on it | Something else was working on this product, so nothing was sent. Wait a minute. Press "Read the shop (dry run)". If it finds something to write, press "Push into the shop…" and confirm. |
| `push_not_released` | Pushes are switched off | Pushes from this page are switched off. An owner switches them on under "Settings". |
| `push_not_confirmed` | Nobody confirmed this push | The person who confirmed this is no longer an administrator, so nothing was sent. Press "Read the shop (dry run)". If it finds something to write, press "Push into the shop…" and confirm. |
| `starting_stock_zero` | Starts with stock 0 | "Regular / 1:6" starts with stock 0, because the supplier is sold out. |
| `other_statue_in_shop` | Another statue in the shop | The shop has "Elden Ring - Messmer \| 1:6 Resin Statue \| by Dragon Studio". You said that is another statue. |
| `similar_beside_link` | Another product looks like this one | The shop has another product that looks like this one: "Elden Ring - Impaler \| Resin Statue \| by Dragon Studio". Say whether it is another statue: "What the shop has", button "Another statue". |
| `product_type_open` | No product type | The app found no fitting product type, so it stays empty in the shop. |
| `metafield_undefined` | A field the shop does not have | The shop does not have the field: "release date". It is left out. |
| `metafield_type` | A field of another kind | In the shop this field is of another kind: "scale". It is left out. |
| `metafield_choice` | A value the shop does not offer | The shop does not offer "Polystone" for the field "material", so it is left out. |
| `studio_to_create` | New studio | The shop does not have the studio "Draft Studio" yet. It is created together with the product. |
| `studio_alike` | Studio maybe in the shop already | The shop has the studio "BonLia". That may be the studio of this product, written a little differently. If it is the same studio, write it in the field "Studio / manufacturer" as the shop does, and save. If it is another one, push the product yourself: that creates the studio. |
| `warehouse_location_open` | No warehouse location | The app does not know where the goods are (in production, or in a warehouse), so it leaves this empty. |
| `translation_missing` | Translation missing | There is no French text. Customers read the English one. |
| `selling_plan_group_missing` | No instalment plan | The shop has no instalment plan "Partial Payments", so the product gets none. |
| `selling_plan_through_seal` | Instalment plan through Seal | The app adds the product to the instalment plan in Seal. |
| `selling_plan_by_hand` | Instalment plan by hand | The app cannot add the product to the instalment plan "Pre-order". Add it by hand in the app that runs the instalment plan. |
| `variant_not_in_shop` | Variant not in the shop | The shop's product lacks the variant "Regular / 1:6". The app does not add variants to it. |
| `own_sku_replaced` | SKU replaced | The SKU dragon-studio-messmer becomes dragon-studio-messmer-2.0. |
| `assumption_not_added` | An assumed value is not added | The release date 2027-12-24 is only assumed, so it is not added to the shop's product. |
| `version_lines_in_shop` | The shop explains the letters already | The shop's description says something about the versions already. The app leaves it as it is. If it does not say what each letter stands for, change it in Shopify. |
| `version_lines_not_added` | Lines of the letters not added | The lines of the letters are not added, because the German description in the shop belongs to an earlier English one. Bring it up to date in Shopify. Press "Read the shop (dry run)". If it finds something to write, press "Push into the shop…" and confirm. |
| `version_lines_removed` | Lines of the letters not in the shop | The app sent the lines of the letters once, but the shop's English and German descriptions do not have them now. The app does not add them a second time. If you want them there, take the release back under "What the letters stand for" and release them again. |
| `version_lines_release_outdated` | Released lines no longer fit | The lines of the letters changed after they were released, or they cannot be sent now, so none is added. Look at them under "What the letters stand for" and release them again. |
| `version_lines_not_confirmed` | Lines of the letters left out | The lines of the letters are left out: only a push from this page adds them. |
| `description_rewritten` | Description saved in another form | The shop changed the form of the description when it saved it. Its words are the same. |
| `image_failed` | The shop could not use an image | The shop could not use 1 of 2 images. Look at the images in Shopify, and remove or replace what is broken. |
| `images_processing` | Images still in work | The shop is still working on the images. Wait a minute, then press "Read the shop (dry run)". |
| `still_missing` | Still missing in the shop | After the push the shop still lacks the images and the German title. Press "Read the shop (dry run)". If it finds something to write, press "Push into the shop…" and confirm. |
| `differs_after_write` | Different in the shop | The shop shows something else than this page for: the price, the crossed-out price or the cost. Change it here or in Shopify. |
| `warehouse_location_changed_meanwhile` | Warehouse location changed meanwhile | Somebody changed the warehouse location in the shop while the app was working, so the app did not write over it. Press "Check stock and prices (dry run)". If it finds something to write, press "Write the stock and prices…" and confirm. |
| `warehouse_location_not_shown` | Warehouse location not seen in the shop | The app set the warehouse location, and the shop does not show it. The stock is not affected. Look at the warehouse location of the product in Shopify. |
| `stock_not_recorded` | Stock not kept by the app | The app cannot tell some variants of the shop's product apart, so it does not keep their stock. Give each variant in Shopify the SKU the app gave it, then press "Check stock and prices (dry run)". |
| `already_active` | Active already | Customers can see this product already. |
| `channels_pending` | Not visible everywhere yet | The product is active. It is not visible yet in: Point of Sale. |
| `plan_blocked` | Only a part can be written | Something is in the way of this product, so nothing is refilled. The app still lowers the stock where it has to. Press "Read the shop (dry run)": it says what is in the way. When that is settled, come back to the stock. Press "Check stock and prices (dry run)". If it finds something to write, press "Write the stock and prices…" and confirm. |
| `values_left` | Prices and discounts left alone | This run looks after the stock, and sets "In Production" to "Released in China" once the goods are in stock. Price, cost and discounts stay as they are. |
| `stock_left` | Stock left alone | This run looks after the prices: your discounts, a price that rose, the cost and a warehouse location you set. The stock has a run of its own. |
| `prices_wait` | Prices wait | Something is in the way of this product, so no price is raised and no discount starts. A discount that is over still ends. Press "Read the shop (dry run)": it says what is in the way. When that is settled, come back to the stock. Press "Check stock and prices (dry run)". If it finds something to write, press "Write the stock and prices…" and confirm. |
| `cost_kept` | Cost kept | The cost of dragon-studio-messmer in the shop is not the one the app wrote last, so the scheduled run leaves it. To write the one from here, do it yourself. Press "Check stock and prices (dry run)". If it finds something to write, press "Write the stock and prices…" and confirm. |
| `place_kept` | Warehouse location kept | The warehouse location in the shop is not the one the app wrote last, so the scheduled run leaves it. To write the one from here, do it yourself. Press "Check stock and prices (dry run)". If it finds something to write, press "Write the stock and prices…" and confirm. |
| `stock_not_taken_over` | Stock not taken over | The shop had this product before the app, so the app does not touch its stock. |
| `stock_location_changed` | The stock's location changed | The app keeps the stock of dragon-studio-messmer at another location than the shop's one now, so it writes nothing. Check the locations in Shopify (Settings, Locations). |
| `stock_item_missing` | Variant unknown in the shop | The shop no longer knows the variant dragon-studio-messmer, so its stock is not written. Look at the product's variants in Shopify. |
| `stock_not_at_location` | No stock at the location | The shop keeps no stock of dragon-studio-messmer at its location, so nothing is written. Switch the location on for this variant in Shopify. |
| `refill_waits` | Refill waits | dragon-studio-messmer should be refilled, but something is in the way of this product. Press "Read the shop (dry run)": it says what is in the way. When that is settled, come back to the stock. Press "Check stock and prices (dry run)". If it finds something to write, press "Write the stock and prices…" and confirm. |
| `successor_proposed` | Stock waits for your decision | The stock of dragon-studio-messmer stays as it is, because the supplier may have listed this statue again. Decide that under "A successor listing". |
| `supplier_unknown` | The supplier's stock is not known | The app does not know whether the supplier still has dragon-studio-messmer, so the stock stays as it is. Press "Re-fetch details" on the tab "Supplier data". When it is done, come back. Press "Check stock and prices (dry run)". If it finds something to write, press "Write the stock and prices…" and confirm. |
| `price_kept` | Price kept | The price of dragon-studio-messmer is higher in the shop than here. A price never goes down by itself, so it stays. |
| `discount_variant_missing` | Discount for a missing variant | The shop no longer has the variant dragon-studio-messmer, so its discount is not written. End the discount under "Discounts". |
| `compare_at_in_shop` | A discount made by hand | dragon-studio-messmer already has a crossed-out price in the shop, so your discount does not start. Remove the crossed-out price in Shopify. Press "Check stock and prices (dry run)". If it finds something to write, press "Write the stock and prices…" and confirm. |
| `discount_not_below_price` | Discount too large | The discount of dragon-studio-messmer is not smaller than its price, so it is not written. Enter a smaller amount under "Discounts". |
| `discount_changed_in_shop` | Discount changed in the shop | Somebody changed the price or the crossed-out price of dragon-studio-messmer in the shop. The app does not overwrite that. Set them in Shopify to 1470.00 and 1520.00 (crossed out) again. Press "Check stock and prices (dry run)". If it finds something to write, press "Write the stock and prices…" and confirm. |
| `discount_unanswered` | Discount without an answer | The shop did not answer when the app wrote the discount of dragon-studio-messmer. It may still arrive, so nothing of its price is written now. Wait a minute. Press "Check stock and prices (dry run)". If it finds something to write, press "Write the stock and prices…" and confirm. |
| `still_in_instalment_plan` | Still in the instalment plan | The goods are in stock now, and the product is still in the instalment plan "Pre-order". If it should not be there any more, take it out in Seal. |
| `stock_changed_meanwhile` | Stock changed meanwhile | The shop's stock of dragon-studio-malenia changed while the app was working (maybe a sale), so nothing was written. Press "Check stock and prices (dry run)". If it finds something to write, press "Write the stock and prices…" and confirm. |

### Pushing from the admin interface

Off until the owner switches it on (`SHOPIFY_ADMIN_PUSH_ENABLED`, see
[`ENVIRONMENT.md`](ENVIRONMENT.md)). While it is off, the section reads the
shop and takes the decisions, says that pushes are not released, and
`ShopPushJob` builds no client that may write; the task is the way to write.
The same switch releases the one write of the page "Franchises"
([A franchise's entry](#a-franchises-entry)): as built, not the owner's
words, it has no switch of its own.

With it on, a push is one product, and it rests on the dry run a person
looked at. Step by step (the way under "Step by step" on the page; the one
button for all of it, "Push & activate", is described after it):

1. **Offered** only from the product's latest push, when that is a dry run
   a person asked for (one of the scheduled run is a report: "The scheduled
   run made this dry run: read the shop yourself before a write.") that
   found nothing in the way and something to send, is younger than 30
   minutes, has no decision about the product after it and no preparation
   waiting, and the plan, built again from the database, has its digest
   (`Shopify::Preview.refusal_with_plan`). Otherwise the section says why
   not.
2. **Confirmed** on a page of its own, not in a dialog
   (`GET /admin/products/:id/shop/push?preview=<the dry run>`): it names the
   product, the shop's domain and what the dry run would send. Its button
   is the confirmation: nothing is typed (owner, 2026-12-09). The page
   changes nothing.
3. **Checked** when the confirmation arrives (`POST …/shop/push` with the dry
   run and the domain the page named): the switch, the configuration, nothing else
   under way for the product, the dry run as in 1., and the domain equal to
   the configured one. Then a row of `shop_push_requests` names the dry run
   (`confirms`, unique: one dry run, one write), the domain and the person
   (`requested_by`, the e-mail address of the session), and `ShopPushJob` is
   queued.
4. **Written** by `ShopPushJob`, which checks again before it builds
   anything: the switch, that the person is still an administrator (who),
   that the request's product is the dry run's (which product) and that the
   confirmed domain is the configured one (which shop), the last three
   through `Shopify::WriteConfirmation` like the task. What fails is recorded
   as a blocked write and nothing is sent, not even a query. Then
   `Shopify::Push` writes with `confirms:`, so that the dry run is checked
   once more under the product's lock (`preview_outdated`), and everything
   else is the push as described above: references that turned too old
   since the dry run are read again first, and the write goes on only with
   the dry run's plan; a blocked plan sends nothing, a
   product is created once as a draft, a product the shop has is completed,
   only approved images, read back, recorded.
5. **Taken up once, never retried.** The job claims its request
   (`started_at`) before anything else, so a job Solid Queue hands back after
   a worker stopped sends nothing again; a write that broke is recorded as
   far as it got, ends the request, and is not repeated. A write that started
   and did not finish within ten minutes is shown as such: what it sent is not
   known here, and a person looks at the shop before anything is pushed
   again. (A product that was created and could not be linked is found by
   the next dry run by its SKU and title, which then stops.)

A double click writes once: the second confirmation finds a write under
way, a confirmation past that check finds the dry run confirmed already, and
a write resting on a dry run that another push followed is refused under the
lock (`spec/requests/admin/shop_spec.rb`, `spec/jobs/shop_push_job_spec.rb`).

What the jobs record when they do not go ahead:

| Code | By | Meaning |
| --- | --- | --- |
| `product_busy` | both jobs | The product was being worked on (a preparation, or another push); nothing was read or sent. |
| `push_not_released` | `ShopPushJob` | `SHOPIFY_ADMIN_PUSH_ENABLED` was off when the job ran. |
| `push_not_confirmed` | `ShopPushJob` | The person is no administrator any more, the dry run is of another product, or the confirmed shop is not the configured one. |
| `preview_outdated` | `Shopify::Push` | The dry run no longer holds (see [The push](#the-push)). |
| `chain_outdated` | `Shopify::PushAndActivate` | What the click confirmed no longer holds: the push shown is not the latest, the plan is another, a decision or a preparation came after the click, or the click was taken up later than ten minutes. Nothing was sent by that step. |
| `chain_out_of_time` | `Shopify::PushAndActivate` | The next run would begin later than seven minutes after the job took the request. |

**Activating a draft** goes the same way, with a dry run of its own (owner,
2026-12-10). For a product the import created, and that was not active when
it was last read, the section offers "Check the draft for activation (dry
run)": `ShopPreviewJob` with `activate` (a column of `shop_push_requests`),
which reads the draft and records a dry run with the action `activate`: the
one step it would send, or what stands in the way (see
[Activating a draft](#activating-a-draft)). From that dry run, and under the
same conditions 1. to 5., "Activate the draft…" opens the confirmation page,
which says that customers will see the product, and its button queues
`ShopPushJob`. The job does what the dry run it confirms was of
(`ShopPush#activation?`): a write has no kind of its own (a check constraint
keeps `activate` off a write's request), `Shopify::Push` refuses a dry run of
the other kind (`preview_outdated`), and the draft is read again and
activated only if it is still what the plan says. A product the shop had
before is not offered and not taken (`Admin::ShopController::NOT_OURS`).

**Keeping the stock** goes the same way, with a dry run of its own (owner,
2026-12-08 and 2026-12-10). For a linked product the section offers "Check
stock and prices (dry run)": `ShopPreviewJob` with `maintain` (a column of
`shop_push_requests`, which a check constraint keeps off a write's request
and apart from `activate`), which reads the shop's stock, and the supplier's
listing where a refill is due, and records a dry run with the action
`maintain`. From that dry run, under the same conditions 1. to 5., "Write
the stock and prices…" opens the confirmation page, which says what each
number becomes and that a sale in between stops it, and its button queues
`ShopPushJob`, which writes a maintenance run and nothing else. The
decisions about the stock (purchases, taking it over) and the discounts are
decisions of `Imports::Decisions` like the others; a closed or gone listing
needs none. The page "Products" counts the variants not at the rule's
number and the products with a closed or gone listing that are still on
offer, and "Read the
shop's stock" queues the reconciliation (`StockReconciliationJob`, queries
only).

**"Push & activate"** (owner, 2026-12-21: "Finish review und Push to shop -
das soll alles machen, anlegen, aktivieren"; the rest of this section is
built as #97 asks) is one click for the dry run, the push and the
activation, for one product: a ready product the shop has no product for,
or a draft the import created, a draft of the scheduled run included. Not
a product the shop had, not a maintenance run, not several products. The
steps one by one stay on the page, under "Step by step".

*Offered* (`Shopify::PushAndActivate.offer`, from the database alone) only
where the chain, asked now with what is stored, would not refuse the click:
the switch is on, nothing waits or runs for the product, the product is
ready, not held and not being prepared, its link is none or one the import
created, the shop's product was not active (nor anything but a draft) when
last read, no write is in doubt (below), no click confirmed the product's
latest push before, nothing of the draft keeps it from being activated
(below: its starting stock, an image, a difference, something no push
adds), no decision and no change of the shop's domain came after the
latest push, and that latest push is one of:

| The product's latest push | The button |
| --- | --- |
| A dry run of a push that found nothing in the way and has the digest of the plan as it is now: a person's or the scheduled run's, of any age | "Push & activate in <domain>" without a link; with one, "Complete & activate…" where it would send something, else "Activate…" |
| A push that left the draft, `done`, or `incomplete` for nothing but images the shop is still processing | "Activate in <domain>" |
| A dry run of the activation that would activate, or that nothing but `images_not_ready` blocked while the shop still processes the images | "Activate in <domain>" |

"Complete & activate" is offered on a dry run alone: that dry run shows
the steps the click sends. On a write, or on the dry run of an activation,
the button is "Activate" and adds nothing (step 1 below).

Where it is not offered, the page says why in one sentence that ends in
what to do (`PushAndActivate.refusal`), and where that sentence names one
of the page's dry runs ("Read the shop (dry run)", "Check stock and prices
(dry run)", "Check the draft for activation (dry run)"), the page's main
action is that dry run (`PushAndActivate.next_step`,
`Shopify::Overview#chain_next`). Every button a sentence names is on the
page; a button it promises for later is named as "is offered" from the dry
run that brings it. Under the sentence of a run that ended (below) the
reason is said only where that sentence neither sends to a dry run nor
ends in the reason itself (`Overview#chain_refusal_said?`).
`spec/requests/admin/push_and_activate_states_spec.rb` drives every end
through the POST and the jobs, does what the page says, and checks both:
there is a next step, and a button that is offered changes the shop.

*Confirmed* by that button: one form in the section "Shop", with one
`btn-danger` button that names the shop's domain, shown a second time as
the page's main action. Nothing is typed and no dialog opens. The form
carries the push the page showed (`basis_id`), the digest of the plan
(`digest`) and the domain (`shop`). `POST …/shop/push_and_activate` checks
the switch, the configuration, that nothing is under way, the offer again,
that `basis_id` is still the product's latest push, that the digest is the
plan's now, and that the domain is the configured one. Then one row of
`shop_push_requests` (`combined`, `confirms` the push shown, `plan_digest`)
and `ShopPushJob`. `confirms` is unique as before: one push shown, one
click. A click that was never taken up (no worker for ten minutes) is not
carried out later and is not replaced: the page says so and offers the dry
run, and the button comes back on the push that dry run makes.

*Written* by `ShopPushJob`, which checks as in 4. and builds its one pair of
writing clients, and then by `Shopify::PushAndActivate` with them: up to
four runs of `Shopify::Push`, each a row of `shop_pushes` for that person.

1. **The dry run of the push**, with clients built to read. Not made where
   the push shown is a person's dry run a write may rest on as it is
   (`Shopify::Preview`). The chain goes on only where it found nothing in
   the way, could ask Seal what it had to ask, has the digest the person
   confirmed, notes no code the push shown did not note, names nothing that
   no push adds, and plans no step the push shown did not show as planned
   (`PushAndActivate.unseen`). A
   write shows no step, nor does the dry run of an activation: where the
   button was "Activate", this dry run must plan nothing. Otherwise the
   chain ends here: that dry run is the product's latest push, the page
   says what is new, and the next click, "Complete & activate" for a
   draft, confirms it. So a note or a step is never passed over, and no
   list of harmless notes is needed: everything the click sends was on the
   page, a studio that is created with the product included. A draft whose
   images or sales channels a person removed in the shop is not given them
   again behind a button that says "Activate".
2. **The push**, with `confirms:` that dry run, checked by `Shopify::Preview`
   under the product's lock like every write. Not made where the dry run
   found nothing to send.
3. **The dry run of the activation**, after a push that read back `done`, or
   `incomplete` for nothing but images the shop is still processing
   (`images_processing`). It has to plan the status and nothing else, with
   the plan's digest (after a creation: the plan's as it is right after
   that push, which now names the product; after a completion the digest
   the person confirmed) and no note the push shown did not note.
4. **The activation**, with `confirms:` that dry run: `Shopify::Push` with
   `activate`, with every condition of [Activating a draft](#activating-a-draft).

The chain waits for nothing itself. A push gives the shop up to a minute
for its images, as it always did (`Shopify::Push::IMAGE_WAITS`); the
activation's dry run reads them once more, and where they are not ready
the chain ends and "Activate" is offered from that dry run. (A second
minute in the job would hold a worker's thread, so that three chains stall
every other job; a job queued for later would be a write a timer starts,
with the claim of the request handed from one job to another. One more
click costs less than either.)

Before each run the chain looks again: no decision about the product, no
preparation that ran or waits since the click, and not later than seven
minutes after the job took the request (`BUDGET`; a request counts as
broken off after ten). Before each write the job says again whether it may
write: the switch, the administrator, the product, the domain, with the
settings as they are then. A run that does not get the product's lock is
not made, and the chain ends there. Nothing is queued for later, nothing is
tried a second time, and the request is taken up once, like every write's.

**What the chain does not activate, although `Shopify::Push` with
`activate` would** (its conditions are unchanged). Each is read from the
database when the page is made and again by the job, and each has one way
out that the sentence names:

* *A new product whose starting stock is not known to be in the shop*
  (`PushAndActivate.stock_refusal`). The question is raised by the creating
  push: it noted the stock (`differs_after_write`, "variant.stock (<SKU>):
  …"), or it never read the product back (a request that only reads
  failed, the run broke, or it was stopped right after the creating call
  because the shop did not show the new product yet:
  `shop_product_missing`), or no row of it is there (the process was
  killed). It is answered by what the shop states now and
  by nothing else: every variant of the product has a number at the shop's
  location that was read after the product was created
  (`shop_variants.shop_read_at`, from a stock dry run, a maintenance run,
  the daily reading or a webhook), and the stock rule would not change it
  (`Stock::Status`); where the rule leaves the number as it is because the
  supplier's state is not known, the number is at least what the import
  put there; and for a variant the import does not manage, because its
  starting stock is not known, it is not 0. "Every variant" is every
  variant of the plan: one the import cannot tell in the shop's product
  has no number, and the sentence names it. A maintenance run that wrote a
  price alone answers nothing, and a number a person set in Shopify answers
  it once it is read. The
  sentence ends in "Check stock and prices (dry run)"; on that dry run it
  says "Write the stock and prices…" where the dry run plans the stock and
  may be confirmed, and where the app writes none (the shop keeps no stock
  of the variant at the location: `stock_not_at_location`) it names the
  variant and says where a person sets the number in Shopify, and to read
  the stock again. A completion does not write stock. The scheduled run's
  activation has its own check of the stock (`ActivationCheck`:
  `stock_unknown`, `nothing_on_offer`); it does not read this.
* *A draft with an image the shop could not process* (`image_failed`). It
  is not offered from the push or from a dry run of the activation that
  notes it: a click would end where it began.
* *A draft that is not what the plan says* (`PushAndActivate.differs`):
  the creating push read back another value (`differs_after_write` of
  anything but the stock), or a check of the draft found one
  (`draft_differs`). Only a later check of the draft that compared it and
  found none brings the button back ("Check the draft for activation (dry
  run)"); a dry run of a push compares nothing.
* *A product the plan names something for that no push adds*
  (`PushAndActivate.by_hand`): the instalment plan where Seal cannot be
  asked or has no rule of that name, the plan Seal was told already and
  the shop does not show on the product (`LISTED`: the push has nothing to
  send for it), a variant the shop lacks, an assumed value. The sentence
  carries the step's own words ("Seal is not configured (SEAL_API_TOKEN):
  "Partial Payments" has to be assigned by hand."), which the push on the
  page shows with its steps, and what to do in Seal (`HOW`: "That is done
  in the shop's Seal Subscriptions app: add the product to the
  subscription rule of that name."), and the button
  is not offered: for a new product the draft is created under "Step by
  step" and completed by hand; for a draft the next "Read the shop (dry
  run)" that no longer names it brings the button back.
* *A dry run that could not ask Seal* (`PushAndActivate.unread`: Seal
  answered with an error or rejected the token). Nothing stands in the way
  of the push, and what it would do about the instalment plan is not known:
  a draft without it is not activated. The button waits until a dry run
  read it all.
* *A scope the shop has not granted* (`scopes_missing`, a note of a dry
  run): a write would be refused, so the button waits until a dry run no
  longer notes it.
* *A request the shop did not keep* (`PushAndActivate.sent_before`): the
  last write sent a step, the shop did not show it when the draft was read
  back (`still_missing`), and the dry run plans the very same request
  again (translations are compared without the digest of their source text,
  which a dry run does not read). The sentence says to add it in the shop
  by hand. A step with other content, or one the shop showed then and lost
  since, is sent.

A draft the shop is still processing images of stays offered: that passes
by itself, and the chain reads the images again.

**What the page says of a chain that ended** (`PushAndActivate.outcome`,
`Shopify::Overview#chain_outcome`) is one sentence, read from the steps of
the chain's rows: what a row says the shop accepted, never what the run set
out to do, and it ends in what to do. It is shown while the chain's last
row is the product's latest push. After the chain's push, each sentence
begins with what that push sent ("The product was created as a draft." or
"The draft was completed (<steps>).").

| It ends | The sentence | The page's next step |
| --- | --- | --- |
| Active: the status read back | "Active in the shop", with the time | none; "Check stock and prices" as before |
| Its dry run found something in the way | "Nothing was written: reading the shop again found something in the way (<their labels>), named in the push below. Settle it, then read the shop (the button "Read the shop (dry run)")." | the place where the first blocker is settled |
| Its dry run noted something new, planned a step the page had not shown, or gave another plan | "Nothing was written: reading the shop again noted something the page had not shown (<their labels>). The button now rests on this dry run, which shows what it would send: click it if that is right." (or "planned a step the page had not shown (<steps>)", "gave another plan than the page showed") | the button, on that dry run: "Push & activate in <domain>", or "Complete & activate…" for a draft. Where the button is not offered on it (a scope the shop has not granted, say), the sentence ends in why and what to do instead |
| Its dry run named something no push adds | "Nothing was written. The app cannot add everything the plan names, so the button would leave a draft it could not activate: <the step's words> Create the draft under "Step by step", settle that by hand, then read the shop (…)." | "Push into the shop…" under "Step by step" |
| Its dry run could not read the shop | "Nothing was written: the shop could not be read (a request failed). Read the shop (the button "Read the shop (dry run)"): where that dry run finds nothing in the way, "Push & activate" is offered again from it." | "Read the shop (dry run)" |
| Its dry run could not ask Seal | "Nothing was written. The dry run could not find out everything a push would send (selling plan: <Seal's error>). Read the shop again (…): once that dry run reads it all, the button is offered from it." | "Read the shop (dry run)" |
| A studio's entry needs more than a name | "Nothing was written: <the step's words> Once the entry is in the shop, read the shop's entries (the button "Read the shop's entries again" above the variants), then read the shop (…)." | "Read the shop's entries again", then "Read the shop (dry run)" |
| The shop did not show what the push sent (`still_missing`) | "The product was created as a draft, not activated. The shop did not show <fields> when the draft was read back, although the push sent it. Read the shop (…): that dry run says whether the shop shows it by now, what a push would still send, or what is added in the shop by hand." | "Read the shop (dry run)" |
| The push left something no push adds | "…, not activated. The draft lacks something the app does not add: <the step's words> Settle that by hand, then read the shop (…): once that dry run no longer names it, the button is offered again." | "Read the shop (dry run)" |
| The push read back other values than the plan | "…, not activated: the shop has other values than the plan, and the push below names them. Settle that in the shop or in the prepared product, then check the draft again (the button "Check the draft for activation (dry run)"): where that dry run finds nothing in the way, "Activate" is offered from it." | "Check draft for activation" |
| The starting stock did not read back | "The product was created as a draft, not activated: the starting stock of <SKUs> was not in the shop when the product was read back. Read the shop's stock (the button "Check stock and prices (dry run)"): it reads each variant's number at the shop's location and says what the app would write." | "Check stock and prices" |
| The new product could not be read back | "The product was created as a draft, not activated: it could not be read back (a request that only reads failed; or: the push was stopped: <its reason>), so its starting stock is not known to be in the shop. Read the shop's stock (…)" | "Check stock and prices" |
| The shop could not process an image | "…, not activated: the shop could not process one of its images. Remove or replace the image in the shop, then read the shop (the button "Read the shop (dry run)")." (after the activation's dry run: "The draft was not activated: the shop could not process one of its images. …") | "Read the shop (dry run)" |
| The shop is still processing images | "The product was created as a draft. The draft was not activated: the shop is still processing its images. Click "Activate" in a minute." | "Activate in <domain>" |
| The draft is not what the plan says (`draft_differs`) | "The draft was not activated: it is not what the plan says, and the push below names what differs. Settle that in the shop or in the prepared product, then check the draft again (the button "Check the draft for activation (dry run)"): where that dry run finds nothing in the way, "Activate" is offered from it." | "See what differs" |
| The draft lacks something (`draft_incomplete`) | "The draft was not activated: it still lacks something the plan names, and the push below names it. Read the shop (…): that dry run says whether a push adds it, or what is done by hand." | "Read the shop (dry run)" |
| Another blocker of the activation (`not_a_draft`, …) | "The draft was not activated: reading it again found something in the way (<their labels>), named in the push below. Settle it, then read the shop (the button "Read the shop (dry run)")." | the dry run |
| The activation's dry run could not read the shop | "The draft was not activated: the shop could not be read for it (a request failed). Read the shop (…)" | "Read the shop (dry run)" |
| The activation's dry run noted something new or gave another plan | "The draft was not activated: reading it again noted something the page had not shown (<codes>). "Activate" now rests on this dry run: click it if that is right." | "Activate in <domain>" |
| A person activated the product meanwhile | "The shop's product is active already: nothing was sent, and there is nothing to do." | none |
| The switch was taken back, the person is no administrator, a decision or a preparation came in between, the time ran out, or another run held the product's lock (`push_not_released`, `push_not_confirmed`, `chain_outdated`, `chain_out_of_time`, `product_busy`) | the reason, then "Nothing was sent." or "The product was created as a draft and is not activated.", then "Read the shop (…)" | "Read the shop (dry run)" |
| The click was not taken up within ten minutes | "The click was not taken up within 10 minutes, and it is not carried out later. Nothing was sent. Read the shop (…)" | "Read the shop (dry run)" |
| A write of `Shopify::Push` was stopped before its plan (`preview_outdated`, the row names no kind) | "Nothing was sent: the write was stopped before it sent anything. <its reason> Read the shop (…)"; after the chain's push: "The product was created as a draft, not activated: its activation was stopped before it sent anything. <its reason> Read the shop (…)" | "Read the shop (dry run)" |
| A write was stopped after its plan | "Nothing was written: the push was stopped before it sent anything. <its reason> Read the shop (…)" (the activation: "The draft was not activated: the run was stopped before it sent the status. …") | "Read the shop (dry run)"; where the draft no longer is what the plan says, "Check the draft for activation (dry run)"; where it is no draft any more, its status in Shopify first; where the switch was turned off, the switch first |
| The shop could not be read before anything was sent (the scopes, the product) | "Nothing was written: the shop could not be read (a request that only reads failed), and nothing was sent. Read the shop (…)" (the activation: "The draft was not activated: the shop could not be read before the status was sent (a request that only reads failed), so nothing was sent. …"). No doubt | "Read the shop (dry run)" |
| The shop refused a request | "Nothing was written: <steps> did not go through (<the shop's words>). Settle what it names, then read the shop (…)."; a studio's entry: "Nothing was written: the shop refused to create the studio's entry "<name>" (<the shop's words>). Create it in the shop by hand. Once the entry is in the shop, read the shop's entries (…), then read the shop (…)."; the status: "The draft was not activated: the shop refused the status (<the shop's words>). Read the shop (…)". No doubt | "Read the shop (dry run)" |
| The creating request has no known answer | "The request that creates the product failed, or its outcome is not known: the product may be in the shop or not. Look at the product in the shop, then read the shop yourself with the button "Read the shop (dry run)": once that dry run read the shop to the end and found nothing in the way, "Push & activate" is offered again." | "Read the shop (dry run)" |
| A later request of the push has no known answer | "The product was created as a draft, and a later request of the push (<steps>) failed or has no known outcome. Look at the product in the shop, …" | "Read the shop (dry run)" |
| The activating request has no known answer, or the status did not read back | "The request that activates the draft failed, or its outcome is not known. Look at the product in the shop, …"; "The status was sent, and the shop's product did not read back as active. Look at the product in the shop, …"; where the shop accepted the status and the reading afterwards failed: "The status was sent and the shop accepted it, and reading the product back failed. Read the shop (…): it says whether the product is active." | "Read the shop (dry run)" |
| The job stopped and never finished | the page's line for a write that never finished ("What it sent is not known here…"), and under it the doubt's sentence | "Read the shop (dry run)" |

Where the product's latest push is a dry run that broke on a request or did
not begin (another run held the product's lock), the page says that, and
not that the product changed: "The shop could not be read by the latest dry
run (a request failed, named in the push below). Read the shop (…)", "The
latest dry run read nothing: <its reason> Read the shop (…)".

**A write in doubt.** A doubt is a request whose answer is not known: a
write of the product one of whose requests went out and failed (a
mutation, or Seal's append: a timeout, a failed connection, a 5xx), or
that broke while it ran (`PushAndActivate.unknown`); a request for a write
that started and has no recorded outcome (or ended without a row of what
it did); or an attempt of the scheduled run that is under way, failed or
has no known outcome. Then "Push & activate" is not offered and its POST
and its job refuse (`PushAndActivate.doubt`). A write that failed without
such a request is no doubt, and its sentence says what was sent: a request
that only reads (the scopes, the product before a completion or an
activation), the shop's refusal, which is an answer, and an entry that
needs more than a name. One thing lifts a doubt
(`.lifted?`): a dry run a person asked for with the button "Read the shop
(dry run)" (or "Check the draft for activation (dry run)") afterwards,
that read the shop to the end: it has a plan, its reading of the shop's
products was complete, no request of it failed, and for a product the shop
has it read that product. Not a dry run nobody clicked for (after "Pause"
and "Release", say: `automatic`), not one of the stock, not one that found
the product's lock held (`product_busy`) or that the shop did not answer
(a rejected token, a 502), and not the chain's own or the scheduled run's.

**No second product.** The guards are the push's: the link is written right
after the creating call, and a linked product is only completed; a product
that was created and could not be linked is found by the next dry run by
its SKU and title, which then stops; a request is claimed once and no job
is retried; one push shown takes one click, and a click while a request
waits or runs is refused.

**No dry run, and no chain, starts by itself**: both begin with a person's
POST. The scheduled run leaves a product alone while a request of a person
waits or runs and for 30 minutes after a person's push, so the two do not
write the same product at once; an attempt of the scheduled run that is
under way is a doubt for the chain, and the product's lock keeps one run
at a time in any case.

Not in the interface: a write on a schedule, several products at once, and
`REPLACE_OWN_SKUS`, which stays an option of the task.

**The scheduled run** of the import ([`IMPORT.md`](IMPORT.md), "The scheduled
run") makes dry runs of the push by itself, in the stage `dry_run`: the same
`Shopify::Push` without a write, recorded in `shop_pushes` with `scheduled
run` as who, for the ready products whose dry run is due. A person's work
comes first: a product with a request that is waiting, with a push of a
person younger than 30 minutes, or with a preparation a person queued is
left alone, under the product's lock. No write rests on such a dry run: a
person reads the shop and confirms their own. Its dry runs read a listing
again for the starting stock like a person's (see
[The starting stock](#the-starting-stock)), at most `IMPORT_AUTOMATION_LIMIT`
listings a run, and none further after the supplier refused one or another
synchronisation held the supplier's lock. The shop's references the run reads
once, before its dry runs; they do not read them again (see
[Read again by a push](#read-again-by-a-push)). What a scheduled dry run
costs the shop and the supplier is listed in [`IMPORT.md`](IMPORT.md), "The
dry runs".

## Not built yet

For a franchise's entry (#115): a collection for the entry the app
created (a person adds it in Shopify), a rename of the shop's entry from
the page, dry runs queued for the franchise's products once the entry
exists (#97 would be their place), and an entry created by the scheduled
run or for a proposal nobody confirmed, which stays out by rule.

Completions on a schedule, or pushes of several products at once from the
admin interface: releasing those is the owner's (the staged rollout; the
scheduled run's stage `dry_run` creates nothing, its stage `drafts`
creates new products as drafts and nothing else, its stage `activate` does
that and activates the drafts it created itself (#29), and its stock,
under `IMPORT_AUTOMATION_STOCK`, is the stock and "Released in China", its
prices, under `IMPORT_AUTOMATION_PRICES`, are the prices, the costs, a
warehouse location a person set and the discounts). An image the shop could not process is reported and not replaced:
sending it again, or removing one that was left out later, is a person's
work in the shop.

A reading of the shop's references on a schedule of its own, or from a
button of the admin interface: a push reads them where it needs them, and
`bin/rails shopify:references` reads them by hand (owner, 2026-12-11). The
daily run does not read them either: its reading of the shop's stock rests
on the last reading a push, the scheduled run or the task made.

For the stock:

* **StoreMate's units as what the stock rule counts** (#21, part 4): what the
  app reads is a proposal, the base of a stock file and a number that is shown
  ([What StoreMate says, variant by variant](#what-storemate-says-variant-by-variant)),
  and nothing else. For the rule, purchases are a person's entries.
* **Recording StoreMate's purchases** for the variants the import keeps
  already (#107, part 2): the page shows them side by side with what the
  import counts. Taking many products over at once, and a shortfall counted
  against the next purchases, are
  [#51](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/51),
  whose first three steps are built: the reading of the shop's whole
  inventory ([The shop's inventory](#the-shops-inventory)), the comparison
  with the catalogue, and [the stock file](#the-stock-file).
* **The pictures as a reason for a class** (#165): they are read and shown
  ([The pictures of the comparison](#the-pictures-of-the-comparison)) and
  decide nothing.
* **For the stock file:** a list of the products no longer listed for eBay,
  whose listings keep their quantity whatever the file says; the shop's
  "continue selling" and "track quantity", which a person changes in
  Shopify; and an upload of the file by the application, which stays out by
  rule.
* **Availability** beyond the stock (for example a product sold out for good
  set to unavailable). The daily report is built: it reads `shop_pushes`,
  whoever wrote, and asks the shop nothing.
