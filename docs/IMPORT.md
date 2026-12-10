# Preparing products for the shop

The import engine turns a supplier's listing into a product the shop can
offer. This document describes the part that exists: the **preparation**. It
reads the supplier data, asks a model where a picture or a text has to be
understood, and writes a *prepared product* with variants, prices, names, SKUs,
reviewed images and a description, together with everything a person has to
look at before the product is offered.

The preparation writes to no shop. A prepared product reaches the shop only
through a push a person confirmed ([`SHOPIFY.md`](SHOPIFY.md)): the task
`bin/rails shopify:push`, or the section "Shop" of the admin interface once
the owner released that. Its stock is kept afterwards by the owner's rule,
in a maintenance run, written in the same two places as a push
([`SHOPIFY.md`](SHOPIFY.md), "Stock"). Availability beyond the stock and the
daily report are later phases (see "Not built yet").

Related documents: [`ARCHITECTURE.md`](ARCHITECTURE.md) for the supplier feed
the preparation reads, [`AI.md`](AI.md) for the model work it uses.

## Principles

* **Beside the feed, never in it.** The preparation reads `products`,
  `product_variants` and `product_images` and writes only its own tables. The
  API, the feeds and the MCP endpoint keep delivering what the supplier
  stated. The synchronisation does not know that prepared products exist: the
  links to supplier rows are removed by the database when a supplier row goes
  away (`ON DELETE CASCADE`), the prepared rows stay.
* **Code decides, a model describes.** Prices, SKUs, titles, dates, states and
  every exclusion are fixed rules in code. A model reviews images, says what a
  product shows, writes and translates the description, and maps a franchise
  name. Its answers are checked by code before anything follows from them.
* **Nothing is guessed silently.** A value that is assumed (a release date
  nobody named) or uncertain (a character the model was not sure of) is
  marked as such and reported. A scale nobody states is not worked out: the
  product has none.
* **A person's correction is final** until that person takes it back
  (field locks, below).
* **Cheap to repeat.** A run over a product that did not change does nothing:
  no request to the supplier, no model call, no write.

## Data model

| Table | Content |
| --- | --- |
| `prepared_products` | One product of the shop in preparation: state, eligibility, reasons, names, title, description, translations, release date, where the goods are, the model's analysis, the origin of each field and the locked fields. `import_key` is its identity and unique. |
| `prepared_product_sources` | The supplier listings a prepared product is made from (N:M). Exactly one is `primary`: the listing that is read. Others are `alias`: former or parallel listings of the same product. |
| `prepared_variants` | The variants the shop will offer: edition, colour, scale (with its basis), SKU, the whole price calculation, status (`active`, `excluded`, `withdrawn`). |
| `prepared_variant_sources` | The supplier variants a prepared variant is made from: one `base`, and any number of `addon` variants whose full price is added. |
| `prepared_images` | Per gallery image: what the content review found (`reviewed_status`), what counts (`status`: `approved`, `manual_review` or `excluded`), the reasons, and a person's decision if there is one. |
| `import_decisions` | The log of what a person decided about a prepared product: who, when, what. Entries are never changed. |
| `import_steps` | One row per prepared product and step: status, input fingerprint, attempts, why it waits, the error, and what it reported. |
| `franchises`, `franchise_aliases`, `franchise_characters` | The shop's franchises under all their spellings, and the characters known to belong to them. A franchise the shop has carries the shop's entry (`shopify_metaobject_id`). |
| `shop_references` | What a product in the shop refers to, as last read from the shop: location, sales channels, languages, metafield definitions and their entries ([`SHOPIFY.md`](SHOPIFY.md)). |
| `shop_pushes` | What the import did, or in a dry run would do, to the shop for a prepared product: every step with what was sent and what the shop answered ([`SHOPIFY.md`](SHOPIFY.md), "The push"). |
| `shop_products` | Which product of the shop a prepared product is: one the shop already had (`existing`) or one the import created (`created`), how it was recognised and who said so. It is what keeps a product from being created twice; a prepared product that has one cannot be deleted. |
| `exchange_rates` | ECB reference rates with their day and source. |

Enumerations are check constraints in the database, not only validations.
Unique indexes guarantee: one prepared product per `import_key`, one primary
listing per prepared product, one base variant per prepared variant, and one
SKU per variant whatever its case (`lower(sku)`).

### Identity and duplicates

`Imports::Intake.call(product)` gives a listing its prepared product, exactly
once. The import key is `<supplier>:<supplier's product id>`, for example
`fnc:21577`; a listing without an ID is identified by a digest of its URL.
Asking again returns the same prepared product, and two processes asking at
once cannot create two: the unique index decides.

The same statue listed twice under different IDs (a pre-order that reappears
as goods in stock, a second listing by mistake) is caught one step later: both
would get the same SKU. See "SKUs".

### Field origins and locks

Every prepared field records where its value comes from (`field_origins`):

| Origin | Meaning |
| --- | --- |
| `supplier` | Taken over from the listing as stated. |
| `derived` | Calculated by a rule from supplier values (title, SKU, price). |
| `model` | From a model's answer. |
| `manual` | Set by a person. |

`PreparedFields` (a concern of `PreparedProduct` and `PreparedVariant`) is the
only way these fields are written:

```ruby
prepared.prepare("model", character: "Gojo Satoru")   # an automatic step; skipped if locked
prepared.correct(character: "Satoru Gojo")            # a person; sets the value and locks the field
prepared.unlock(:character)                           # hands the field back to the automatic preparation
```

A locked field survives every later run, a new analysis included. What is
built from it follows: a corrected character is used in the title and in the
SKU; a corrected description is the one that is translated. A person can also
empty a field and it stays empty.

## The steps

`Imports::Pipeline.new(prepared).run` runs nine steps in this order.

| Step | Class | Needs a model | What it does |
| --- | --- | --- | --- |
| `eligibility` | `CheckEligibility` | no | Excludes what the listing itself rules out: an action figure, a delisted product. |
| `variants` | `ReadVariants` | no | One prepared variant per supplier variant: edition, colour, scale, the full price in USD the calculation starts from. |
| `pricing` | `CalculatePrices` | no | Price and cost per variant, with the ECB rate of the moment. |
| `image_review` | `ReviewImages` | yes | Content review of the whole gallery; the verdict per image. |
| `analysis` | `Analyze` | yes | What the approved images and the listing show: product type, franchise, characters, theme, features. |
| `franchise` | `FindFranchise` | sometimes | Which franchise of the shop it is. A model is asked only about a name the directory does not know. |
| `identity` | `BuildIdentity` | no | Character, theme, studio, material, title, SKUs, release date, where the goods are, measurements. |
| `copy` | `WriteDescription` | yes | The English description, with the instructions in use (`AI.md`, "The description prompt"); its details name their version (`instructions`). |
| `translation` | `TranslateDescription` | yes | German and French. |

Each step declares the steps it requires. `pricing` requires only `variants`,
so prices are calculated whether or not a model may be asked.

### What makes a run repeatable

* **Input fingerprint.** Before a step runs, the pipeline takes a SHA-256 of
  everything the step reads (`Imports::Fingerprint`): supplier values, results
  of earlier steps, the fields a person locked. A step that succeeded for that
  fingerprint is not run again. A step's own results are never part of its
  fingerprint.
* **What changes a fingerprint** is a change of the supplier data or a
  correction by a person. A new exchange rate does not: nothing is repriced
  because a day passed. A new prompt version does not either: such a change
  takes effect when a step runs again for another reason, or when a person
  asks for it (`run(force: %w[analysis])`). The same holds for a new text of
  the description instructions a person saves: saving it writes no
  description again.
* **The result cache** of the model work (`AI.md`) lies underneath: even a
  forced step costs nothing when the question is the same.
* **Interruption.** Every step commits by itself. A run that is killed leaves
  finished steps finished; the next run continues behind them. A step that was
  left as `running` runs again.

### How a step ends

| Status | Meaning | Next run |
| --- | --- | --- |
| `succeeded` | Done for this input. Its report (review reasons, exclusions, notes) is stored in `import_steps.result`. | Skipped while the input stays the same. |
| `blocked` | Cannot run now. `blocked_reason` says why: `ai_disabled`, `ai_not_configured`, `ai_budget`, `ai_account`, `ai_price_unknown`, `no_exchange_rate`, or `waiting_for_<step>`. | Tried again. Waiting is not an attempt. |
| `failed` | Ended with an error (stored without secrets). | Tried again, `IMPORT_STEP_MAX_ATTEMPTS` times (default 3) for the same input. Then it waits for a person or for a changed input. |
| `skipped` | An earlier step excluded the product. | Runs when the exclusion is gone. |

An **exclusion ends the preparation**: the steps after it are skipped, so no
image is downloaded and no model is asked about a product the shop does not
sell.

When the **supplier's host refuses access** to an image (401, 403, a robots.txt
rule), the step fails with all attempts used, the run of that product ends,
and a batch ends with it. Nothing retries a refusal (`AGENTS.md`, rule 7).

**One process at a time** works on a prepared product
(`Imports::Lock`, a PostgreSQL advisory lock per prepared product). A second
run returns `locked` and changes nothing.

Steps that ask a model never run inside a database transaction; the writes of
a step that writes several rows do.

### Model work is off by default

A model is asked only when `IMPORT_AI_ENABLED=true` **and** `OPENAI_API_KEY`
is set. Otherwise the model steps are `blocked` (`ai_disabled`,
`ai_not_configured`) and everything else is still done: variants and prices
exist without any model. The budgets of `AI.md` apply to every call; when a
budget is used up during a batch, the rest of the batch is prepared without
model work instead of running into the same limit product by product.

## States

`Imports::State` derives the state of a prepared product from its steps after
every run and stores it, with the collected reasons.

| State | Meaning |
| --- | --- |
| `new` | Taken in, nothing prepared yet. |
| `waiting` | A step is blocked. |
| `failed` | A step failed. |
| `review` | Prepared, and at least one reason for a person exists. |
| `ready` | Prepared, nothing stands in the way. |
| `excluded` | Not to be imported. |

`eligibility` is `excluded`, `manual_review`, `eligible` (all steps succeeded
without a reason) or `undecided`.

Three kinds of findings are kept apart, each as a list of
`{ code, detail, step }`:

* `exclusion_reasons`: why the product is not imported.
* `review_reasons`: what a person has to decide.
* `notes`: worth knowing, in nobody's way.

### Exclusions

| Code | Step | When |
| --- | --- | --- |
| `action_figure` | eligibility | The title or the product type says "action figure". |
| `supplier_delisted` | eligibility | The supplier no longer lists the product. |
| `below_minimum_price` | variants | Every variant costs less than 50 USD at the supplier. |
| `explicit_content` | image_review | An image shows an explicit sexual act, a tentacle sexual act or a possibly sexualised minor. |
| `not_a_statue` | analysis | A model is sure it is an action figure, a plush, a model kit, an accessory or something else. |
| `manual_exclusion` | – | A person ruled the product out. It ends when the person releases the product. |

### Reasons for a person

| Code | Step | When |
| --- | --- | --- |
| `no_variants` | variants | The listing has no variant. |
| `full_price_unknown` | variants | A variant, or an addon attached to it, has no full price. Nothing is priced from a deposit. |
| `currency_not_usd` | variants | A price is not in USD. |
| `variant_option_unresolved` | variants | An option value is neither a scale, an edition nor a colour. |
| `manual_price_required` | pricing | A variant costs 1000 USD or more at the supplier. |
| `no_images` | image_review | The listing has no image. |
| `no_approved_image` | image_review | No image is approved. |
| `images_need_review` | image_review | A model could not decide about an image, and no person has yet. |
| `analysis_refused` | analysis | The model refused to answer. |
| `product_type_unclear` | analysis | The model is unsure, or sees a bust. |
| `model_concerns` | analysis | The model named something a person should check. |
| `franchise_conflict` | franchise | The listing names one franchise of the shop, the model recognised another. The supplier's is used. |
| `franchise_uncertain` | franchise | A model found a possible match but is unsure. |
| `franchise_unknown` | franchise | No franchise could be determined. |
| `franchise_unconfirmed` | franchise | The franchise is new and nobody confirmed it yet. |
| `character_missing` | identity | Neither the model nor the listing names a character. No title, no SKU. |
| `character_unconfirmed` | identity | The model was not sure; the supplier's wording is used. |
| `many_characters` | identity | More than three characters were recognised. |
| `studio_missing` | identity | The listing names no studio. |
| `possible_duplicate` | identity | Another prepared product already has the SKU, and no theme tells the two apart: the same statue listed twice, or another statue of the character. A numbered SKU is proposed; accepting the reason says it is another statue. Also when the number that follows from a product of the shop a person said is another statue is passed over because another prepared product has it. |
| `sku_not_unique` | identity | Two variants of the product would share a SKU. |
| `sku_incomplete` | identity | A SKU cannot be built without studio and character, or for a variant whose edition is not known while other variants have one. |
| `copy_refused`, `copy_length` | copy | The model refused, or the paragraph is not as long as the instructions it was written with ask (55 to 85 words in the built-in text). |
| `translation_refused`, `translation_incomplete` | translation | The model refused, or a language is missing a part. Only complete languages are stored. |
| `supplier_listing_gone` | – | The supplier row the product was made from no longer exists. |
| `manual_review` | – | A person asked for a review. It ends when a review is finished. |

`franchise_unknown`, `franchise_unconfirmed`, `no_approved_image`,
`images_need_review`, `supplier_listing_gone` and `manual_review` are derived
from how things stand, not stored with a step: confirming a franchise or
deciding about an image changes the state at once, without any step running
again.

### Notes

`variants_below_minimum`, `price_kept`, `images_excluded`,
`release_date_assumed`, `theme_in_sku`, `number_in_sku` (the product is
numbered, in the SKU and the title, because a product of the shop a person
said is another statue has its SKU or its title; see "Names, title and
SKU").

## What a person decides

`Imports::Decisions.new(prepared, by: email)` is the one way a person's
decision reaches a prepared product; the admin interface calls nothing else.
Every decision is made under the product's lock (while a run works on the
product, `Imports::Busy` is raised and nothing changes), written to
`import_decisions`, and followed by a new calculation of the state. No step
runs inside a decision and no model is asked.

| Decision | Effect |
| --- | --- |
| `correct`, `correct_variant` | Sets prepared fields and locks them. Only fields whose value differs are touched. Nothing but a prepared field can be set this way. |
| `unlock` | Hands a field back. The step that writes it runs again on the next run, also when its input is what it was before the correction. `release_date` takes its basis with it. |
| `finish_review` | Accepts every open reason that can be accepted, and ends a request for a review. |
| `flag` | Asks for a review (`manual_review`), with a note. |
| `pause` | No run works on the product, whoever starts it, until it is released. |
| `exclude` | Rules the product out (`manual_exclusion`) until it is released. |
| `release` | Ends a pause or a person's exclusion. It does not touch what a step excluded. |
| `decide_image` | Approves or leaves out an image, or takes that back. See "Images". |
| `link_shop_product`, `unlink_shop_product` | Says which product of the shop this one is, or takes that back ([`SHOPIFY.md`](SHOPIFY.md), "Products the shop already has"). One product of the shop belongs to one prepared product. The link of a product the import created cannot be removed. A product said to be another statue is not linked until that is taken back. |
| `declare_other_statue`, `withdraw_other_statue` | Says that a product the shop has is another statue than this one, or takes that back ([`SHOPIFY.md`](SHOPIFY.md), "Another statue"). One row of `other_statues` per pair, with who said it, what the shop's product was called, what it was found by and the SKUs of this product it has. Not for the product this one is linked to. It can be taken back only while this product has no link. |
| `record_purchase`, `void_purchase` | Records a purchase of the owner's own units for a variant of the shop, with units, date, reference and source (`manual`, or `file` from `bin/rails stock:purchases`), or voids one; a purchase is never deleted ([`SHOPIFY.md`](SHOPIFY.md), "Purchases"). |
| `take_over_stock` | The import keeps the stock of the variants of a linked product the shop had, from the reading of the shop a person saw, with the owner's own units per variant (owner, 2026-12-10; "Taking the stock over"). Not for a product the import created: its stock is the import's from the start. |
| `declare_listing_sold_out`, `withdraw_listing_sold_out` | Says that the closed or gone listing behind the product is sold out, or takes that back. The stock rule then treats it as sold out at the supplier: the owner's own units stay on offer, nothing else (owner, 2026-12-10). For a listing that is open it is refused: what the supplier says counts. The word holds for the closing it was said about; once the listing changed since, it is spent and can be said again. |

**Accepting a reason.** Some reasons are doubts: the model named a concern,
was unsure about the product type or the character, a paragraph is too long,
a translation is missing, a statue may be listed twice. A person can accept those
(`Imports::State::ACKNOWLEDGEABLE`); the reason stays in the list, marked
with who accepted it, and no longer keeps the product in `review`. An
acceptance is of the reason as it was worded: when a later run words it
differently, it is a new finding and counts again. Every other reason names
something that is missing or undecided (a price, a character, a franchise, a
SKU, an image) and goes away only when that is settled.

**A hold** is kept apart from the state the steps produce: `hold` is
`paused` or `excluded`, with a note. `Imports::Pipeline` does not work on a
held product, so a pause holds for the command line and for every later
scheduler as well as for the admin interface.

**A correction and what follows.** Locked fields are part of the fingerprints
of the steps that build on them. After a correction the admin interface
queues a run (`ProductPreparationJob`), which rebuilds what depends on the
field: a corrected character changes title and SKUs, and the description is
written again when model work is on. A release date a person sets has the
basis `manual`.

## The admin interface

A product's page (`/admin/products/:id`) has three tabs:

* **Supplier data**: what the supplier states, as before.
* **Prepared data** (`/admin/products/:id/preparation`): state and reasons
  with a hint how each is settled, every prepared field with its origin and
  lock, variants with the whole price calculation, images with the outcome
  of their review, the section **Shop** (the link, what a dry run found in
  the shop and the decisions about it, the stock with the purchases, the
  pushes, and a push or a maintenance run of the product once the owner
  released it; see
  [`SHOPIFY.md`](SHOPIFY.md), "In the admin interface"), the steps, and the
  decisions above. A listing that was never prepared is taken in from here.
* **History & AI**: the supplier's changes, the steps with their reports, the
  log of decisions, every model call about the product with tokens and
  estimated cost, and the review of each image.

`/admin/imports` is the overview: how many listings are not prepared, how
many prepared products are in each state, the model cost of the day and the
month against the budgets, and the list with search and filters: by state, by
hold, and by whether the product is in the shop (see
[`SHOPIFY.md`](SHOPIFY.md), "In the admin interface"). The list
shows each product's first approved image, small and larger while the
pointer is over it, and a grey placeholder for a product without one: an
image that is not approved is not shown there either (see "Images").
`/admin/franchises` is the directory: confirm a proposed franchise, rename
one, or merge a proposal into the franchise it really is. Confirming or
merging changes the state of the franchise's products at once; a changed
name reaches their titles with their next preparation, because nothing is
run from there.
`/admin/description_instructions` holds the instructions the model gets for
the English description: a person words them inside a frame that stays in the
code, takes an earlier text again or goes back to the built-in one, and sees
who did what and when (`AI.md`, "The description prompt"). Saving asks no
model and writes no description again; a description is written with the new
text the next time one is written, or when a person runs `copy` again for a
product. A description a person corrected stays as it is.

A run is never executed inside a request. It is queued
(`ProductPreparationJob`, Solid Queue) and obeys the same switches and
budgets as every other run: without `IMPORT_AI_ENABLED` and a key, no click
asks a model. "Run selected steps again" forces steps; a model's answer to an
unchanged question still comes from the result cache.

## Variants

`Imports::VariantReading` reads a supplier variant's options by fixed rules.
An option value is, in this order:

1. **a scale**, if it is nothing but a scale ("1/6", "1:4 Scale");
2. **an edition**, if it is one of `IMPORT_EDITIONS` (default `Regular`,
   `Deluxe`, `Exclusive`, `Naughty`, `A`, `B`, `C`, `Combo`), ignoring filler
   words ("Deluxe Version", "Ver. A"). `Standard` and `Normal` are read as
   `Regular`, `DX` as `Deluxe`, `EX` as `Exclusive`;
3. **a colour**, if it is a plain colour name, optionally with "dark" or
   "light" ("Pink", "Dark Blue");
4. otherwise **unresolved**: reported, not interpreted.

A variant without options is the `Regular` edition. A variant with an option
nobody could read has no edition until a person says what it is; where other
variants of the product have one, it has no SKU until then.

Colour is an option of its own, never a part of the edition.

**Scale.** The variant's own scale, else the listing's if it states exactly
one. **A scale nobody states is not estimated** (owner, 2026-12-09): the
variant has none, and so have the title, the SKU and the shop's scale field.
A person can set one on the product's page.

**Status.** `active`; `excluded` when the variant alone costs less than 50 USD
(the product stays, with a note); `withdrawn` when the supplier no longer
offers it. A withdrawn variant keeps its row and its price and loses its SKU;
it becomes active again when the supplier offers it again.

**The price basis** of a variant is the supplier's full price in USD. An
option the supplier offers within the listing ("Deluxe with extra head") is
already contained in that variant's price and is not added again. An addon
the supplier sells as a separate listing can be attached to a prepared variant
as an `addon` source; its full price is then added, which can move the variant
into another shipping tier.

## Prices

`Pricing::Calculator` implements the owner's rules (`Pricing::Rules`,
version `2026-12-07.1`). The calculation is exact: rationals inside, decimals
in and out, no floating point anywhere.

```
purchase price (EUR) = full price (USD) / USD per EUR + 30
shipping (EUR)       = by full price in USD:
                         50 to under 200   ->  50
                        200 to under 300   -> 100
                        300 to under 500   -> 150
                        500 to under 700   -> 250
                        700 to under 1000  -> 350
gross price (EUR)    = (purchase price / 0.69 + shipping / 0.62) * 1.19
price (EUR)          = the gross price, if it is exactly a multiple of 10;
                       otherwise rounded up to the next multiple of 10,
                       plus the variant's surcharge of 0, 5, 15 or 20
cost per item (EUR)  = purchase price + shipping, rounded to cents at the end
```

* Below 50 USD a variant is not imported. From 1000 USD on a person sets the
  price; the calculation still stores purchase price and cost.
* **The surcharge** is drawn once per variant with equal chances and stored
  (`price_surcharge_eur`). Every later calculation for that variant uses the
  stored value, so a price decision can be repeated and explained.
* Every calculated variant stores the whole calculation: full price, rate,
  day and source of the rate, purchase price, shipping, gross price,
  surcharge, price, cost, rule version and time.

Example, 609 USD at 1 EUR = 1.0865 USD:

```
purchase price = 609 / 1.0865 + 30          = 590.5154 EUR
shipping       = 250 EUR                      (500 to under 700 USD)
gross price    = (590.5154 / 0.69 + 250 / 0.62) * 1.19 = 1498.26 EUR
price          = 1500 + surcharge            = 1500, 1505, 1515 or 1520 EUR
cost per item  = 590.52 + 250                = 840.52 EUR
```

`bin/rails pricing:quote USD=609` prints this for any full price.

**Repricing.** The step runs again only when a basis changes (the supplier's
price, an addon, a person's price). Then:

* the price only goes **up**; a lower result leaves the price as it is and is
  noted (`price_kept`);
* the cost per item follows the supplier's price in both directions;
* a price a person set (`price_status: manual`) is never touched.

### The exchange rate

`Pricing::EcbFeed` reads the ECB's daily reference rates
(`https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml`) through
`Http::Client.for_service`; `Pricing::ExchangeRates` stores the USD rate with
its day and source. Before a calculation the rate is read again if the stored
one was last read more than six hours ago. A failed request does not fail the
calculation as long as a rate of the last `EXCHANGE_RATE_MAX_AGE_DAYS` days
(default 7) is stored. Without such a rate the pricing step waits
(`no_exchange_rate`): **a rate is never estimated.** A value outside 0.5 to
2.5 USD per EUR is refused as implausible.

`bin/rails pricing:rates` reads and stores the rate by hand.

## Names, title and SKU

**Character.** The characters a model recognised with high or medium
confidence, up to three, joined with "&". If it was not sure of any, the
supplier's wording is used and a person confirms it. More than three are left
to a person.

**Studio** comes from the listing as stated.

**Material** (`Imports::Material`): "Resin", unless the listing explicitly
names another material for the statue (PVC, vinyl, ABS).

**Title** (`Imports::Title`):

```
Franchise - Character | 1:6 Resin Statue | by Studio
Franchise - Character | 1:4/1:6 Resin Statues | by Studio
Franchise - Character (Theme) | 1:6 Resin Statue | by Studio     only where the theme tells two statues apart
Franchise - Character 2.0 | 1:6 Resin Statue | by Studio         another statue that no theme tells apart
```

Scales are those of the active variants, largest statue first. A part that is
not known is left out; nothing stands in for it. Without a character there is
no title. Theme and number stand in the title exactly where they stand in the
SKU (see below).

**SKU** (`Imports::Sku`, `Imports::SkuAssignment`):

```
studio-character[-theme][-n.0][-colour][-edition][-x-to-y]

ane-studio-reze                    one variant
ane-studio-reze-1-to-8             two scales, one edition
ane-studio-reze-1-to-4
ane-studio-reze-regular-1-to-8     two editions in two scales
ane-studio-reze-deluxe-1-to-8
ane-studio-reze-regular-1-to-4
ane-studio-reze-deluxe-1-to-4
```

Lower case, single hyphens, the edition directly before the scale, the scale
last. Studio and character must be known. **Edition, colour and scale are part
of a SKU only where the variants of the product differ in them** (owner,
2026-12-09): a product with one variant is `studio-character`, whatever its
edition and scale are. Which variants count:

* the active ones, and those the supplier withdrew: a SKU does not change
  because another variant is gone;
* not a variant that was never offered (below the minimum price).

Where the variants differ in a colour and one has none, that one stays plain
(`studio-character` next to `studio-character-pink`). Where they differ in
the edition and one has none, that one gets no SKU (`sku_incomplete`): its
edition is not known.

`Imports::Sku::VERSION` is part of the input of the step that assigns SKUs.
Raising it with a change of the rule gives every prepared product its SKUs
again on the next run. A SKU the shop already has is not changed by that
(docs/SHOPIFY.md, "The completion").

**The theme** (what the statue shows the character as, "Train Conductor") is
recognised by the model and stored, but it is **not** part of the title or the
SKU, with one exception: when another prepared product already has the SKU
(`Imports::SkuAssignment`). Then the theme tells the two statues apart and
goes into the SKU and the title of the new product (note `theme_in_sku`).

**Another statue of the same character** by the same studio, with no theme to
tell the two apart (owner, 2026-12-09): the new product's SKU gets a number
after the character, `ane-studio-reze-2.0`, the third `…-3.0`; with variants
`ane-studio-reze-2.0-regular-1-to-8`. The title carries the same number after
the character, as it carries a theme: `Chainsaw Man - Reze 2.0 | 1:8 Resin
Statue | by ANE Studio`. That is a proposal. The product is
reported as a `possible_duplicate`, because it may as well be the same statue
listed twice, and a person says which: finishing the review accepts it as
another statue, excluding the product treats it as the same. The product that
had the SKU first keeps it. Two variants never share a SKU; a SKU a person set
is left alone.

Whether the shop has an older statue of the character that never came through
the import is not known here: that is found when the product is planned, and
it stops the product until a person says what it is (docs/SHOPIFY.md,
"Another statue"). When the person says that it is another statue
(`declare_other_statue`) and the shop's product has one of this product's
SKUs, those SKUs count as taken, exactly as if another prepared product had
them: the theme first, then the first number that neither another prepared
product nor such a product of the shop has. The same holds where the shop's
product has the whole title this product would have: the shop's older
products have SKUs of another form, and then the title is what shows that
the statue is there already. A title a person set is theirs and is not
compared. The decision names the SKUs and the title, and they are part of
the input of the identity step, so the next run numbers the product, in the
SKU and in the title (the admin interface queues that run). A number that follows only
from the person's word is a note (`number_in_sku`), not a
`possible_duplicate`: the person has said already what that reason asks. A
collision with another prepared product stays a `possible_duplicate`, also
where it is a number on the way. Taking the decision back gives the SKU back
on the next run.

**Release date** (`Imports::ReleaseDate`): the supplier's date plus three
months.

| The supplier states | The shop's date |
| --- | --- |
| a day | that day plus three calendar months |
| a month, a quarter, a half year, a year, a range | the end of the month three months after the last day of that period |
| nothing | the day of the import plus one year, set once and kept (note `release_date_assumed`) |
| goods in stock | no date |

**Where the goods are** (`Imports::WarehouseLocation`): a pre-order is
"In Production", goods in stock at the supplier are "Warehouse China".

Dimensions, packed size and edition size are taken over from the listing.

## Images

`ReviewImages` stores the verdict of the content review (`AI.md`, "The image
check") per image. Only `approved` images are analysed, and only they will be
handed on to a shop.

* An image that shows too much (for example uncovered genitals) is left out;
  the product goes on with the others.
* An image a model could not decide about waits for a person; so does the
  product. The person approves it or leaves it out (`decide_image`).
* A person can leave out any image, also an approved one.
* **What the review excluded stays excluded.** No decision approves such an
  image: `Imports::Decisions` refuses it, the admin interface does not offer
  it, and a check constraint (`prepared_images_approval_has_a_basis`) makes
  the database refuse a row that counts as approved without the review's
  approval or a person's decision about an undecided image. A product that
  was excluded for its content stays excluded whatever a person releases.
* **An image that may show a minor in a sexualised way is never approved.**
  When that is the review's doubt (`possible_minor`), or a model named the
  rule about minors without a clear verdict (`sexualised_minor`), a person
  can leave the image out and nothing else
  (`PreparedImage::NEVER_APPROVED`, and the check constraint
  `prepared_images_no_approval_of_a_possible_minor`). The doubts a person can
  settle by approving are a censored image and an image the model could not
  make out.
* A person's decision belongs to the file it was made about: it survives a
  new review of the same file, and ends when the supplier replaces the file
  or when a later review excludes the image.
* The admin interface shows only approved images. For an undecided image it
  gives a link to the supplier's URL instead, so that looking at it is a
  deliberate step.
* An explicit sexual act, a tentacle sexual act or a possibly sexualised minor
  on any image excludes the whole product. No later step runs, and nothing of
  it is prepared for a shop, not even as a draft.
* A refusal, a missing answer or an error is never an approval.

The review is keyed by the hash of the file: an image that was reviewed once
is not downloaded or asked about again, in this product or any other.

## Franchises

`Franchises::Directory` is the shop's list of franchises. A franchise has a
`name` (the short form a title carries, "Re:Zero"), optionally an
`official_name` (the full title, used in the description), any number of
aliases, and the characters known to belong to it. Names are compared by a key
that ignores case, spacing and punctuation, so "Re:Zero", "Re Zero" and
"ReZero" are one franchise; an alias belongs to one franchise only.

`FindFranchise` looks first at what is known:

1. the supplier's statement and the name the model recognised, under all
   spellings in the directory;
2. if nobody names a franchise, the recognised characters;
3. only for a name the directory does not know, a model is asked
   (`Ai::Tasks::ResolveFranchise`): is it one of ours under another name, and
   if not, what is its short form?

A confident match is remembered as an alias, so the same spelling needs no
model next time. A franchise the shop does not have is stored as `proposed`;
its products stay in `review` (`franchise_unconfirmed`) until a person
confirms it. The directory starts empty: the shop's existing franchises come
with the Shopify phase.

## Commands

```bash
bin/rails imports:prepare                  # the 20 newest extracted listings
bin/rails imports:prepare LIMIT=50
bin/rails imports:prepare PRODUCTS=12,15   # by product id
bin/rails imports:status                   # states, waiting steps, reasons
bin/rails pricing:rates                    # read and store the ECB rate
bin/rails pricing:quote USD=609            # show a calculation (RATE=1.0865 to give the rate)
```

`imports:prepare` writes no shop and contacts the supplier only for images,
and only when model work is switched on. It can be repeated at any time.
Nothing runs it automatically: there is no scheduled job for the import yet.

## Settings

| Variable | Default | Purpose |
| --- | --- | --- |
| `IMPORT_AI_ENABLED` | `false` | Whether the preparation may ask a model. |
| `IMPORT_STEP_MAX_ATTEMPTS` | `3` | Attempts for a failed step with the same input. |
| `IMPORT_EDITIONS` | see above | Editions an option value may be read as. |
| `EXCHANGE_RATE_MAX_AGE_DAYS` | `7` | How old the ECB rate may be for a calculation. |

The model settings and budgets are those of `AI.md`.

## Decisions that still need the owner

These rules were chosen where the requirements leave room. Each is one place
in the code and has tests; a different decision is a small change.

| Rule as built | Where |
| --- | --- |
| Goods in stock at the supplier get no release date. | `Imports::ReleaseDate` |
| A period (month, quarter, half year, year, range) becomes the end of the month three months after its last day. | `Imports::ReleaseDate` |
| Without a supplier date: the day of the import plus one year, set once. | `Imports::ReleaseDate` |
| A price only goes up from its first calculation on, also before the product was ever offered. The cost follows in both directions. | `Steps::CalculatePrices` |
| The exchange rate is the one of the moment of each calculation; it is stored with the price. | `Steps::CalculatePrices` |
| A product the supplier delisted is excluded. | `Steps::CheckEligibility` |
| A bust is a case for a person, not an exclusion. | `Steps::Analyze` |
| One image with an explicit act, a tentacle act or a possibly sexualised minor excludes the product; uncovered genitals only drop the image. | `Steps::ReviewImages` |
| A variant without options is the "Regular" edition. Synonyms: Standard/Normal, DX, EX. | `Imports::VariantReading` |
| A withdrawn variant still counts when the SKUs say what the variants differ in; an excluded one does not. | `Imports::SkuAssignment` |
| When listing and model name different franchises of the shop, the supplier's is used and a person is asked. | `Steps::FindFranchise` |
| A franchise the shop does not have is a proposal a person confirms. | `Steps::FindFranchise`, `Imports::State` |
| Up to three characters are named in the title; more is a case for a person. | `Steps::BuildIdentity` |

## Known limits

* An addon is attached by creating a `prepared_variant_sources` row with role
  `addon`; there is no screen for it yet. If the supplier removes the addon's
  variant, the link goes with it and the basis is the variant's own price
  again.
* A listing that reappears under a new supplier ID is reported as a
  `possible_duplicate`, with a numbered SKU proposed in case it is another
  statue; linking it to the existing prepared product as an alias is a
  person's decision and has no screen yet. Until then one of the two is
  excluded by hand.
* Running the analysis again asks the model only when the question changed
  (other images, other listing data, a new prompt version). There is no
  switch yet that sets a cached answer aside.
* A prepared product whose supplier listing no longer exists has no page in
  the admin interface: it appears in the overview without a link. The
  synchronisation never deletes a listing, so this needs a manual deletion.
* The admin interface has been rendered against the local development data
  and is covered by request specs; nobody has worked a real backlog with it.
* The preparation has run against the model stand-ins of the test suite only.
  See `AI.md`, "What has not been exercised yet".

## Not built yet

Availability of a product after it was written beyond its stock, splitting
and joining listings, the daily report, and anything that runs the
preparation, a push, an activation or a maintenance run on a schedule.

The connection to the shop exists ([`SHOPIFY.md`](SHOPIFY.md)):
`bin/rails shopify:references` reads what a product refers to (and takes the
shop's franchises into the directory, so that a franchise the shop has needs
no confirmation), `bin/rails shopify:link` finds and links the products the
shop already has, and `bin/rails shopify:plan` shows what a prepared product
would be in the shop, or what the shop's product lacks, and what stands in
the way. `bin/rails shopify:push` is a dry run of the write unless it is told
who, which products and which shop; the first writes ran on 2026-12-08 (one
draft, one instalment plan). The section "Shop" of a prepared product does
the same for one product in the admin interface: it reads the shop in a dry
run (a job), takes the decisions about what it found, and pushes the product
a person confirmed, once the owner switched that on
(`SHOPIFY_ADMIN_PUSH_ENABLED`). A draft the import created is activated by a
run of its own, from the task (`ACTIVATE=yes`) or the same section, and only
when it lacks nothing and differs in nothing from what was prepared. The
stock of the shop's products is kept by the owner's rule in a maintenance
run (`MAINTAIN=yes`, or the same section), with the purchases a person
records ([`SHOPIFY.md`](SHOPIFY.md), "Stock").
