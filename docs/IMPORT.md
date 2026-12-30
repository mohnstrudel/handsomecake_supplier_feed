# Preparing products for the shop

The import engine turns a supplier's listing into a product the shop can
offer. This document describes the part that exists: the **preparation**. It
reads the supplier data, asks a model where a picture or a text has to be
understood, and writes a *prepared product* with variants, prices, names, SKUs,
reviewed images and a description, together with everything a person has to
look at before the product is offered.

The preparation writes to no shop. A prepared product reaches the shop
through a push a person confirmed ([`SHOPIFY.md`](SHOPIFY.md)): the task
`bin/rails shopify:push`, or the section "Shop" of the admin interface once
the owner released that; or, in the stages `drafts` and `activate`, through
the scheduled run, which creates it as a draft and, in the stage `activate`,
activates it once it has waited (see "The activations"). A scheduled run prepares what is new and
what is due again, and reads what a push would do, once the owner released
its stage (see "The scheduled run"). Its stock is kept afterwards by the
owner's rule, in a maintenance run, written in the same two places as a
push, and by the scheduled run where the owner switched that on
(`IMPORT_AUTOMATION_STOCK`, in every stage but `off`; "The
stock, by itself"), and so are its prices (`IMPORT_AUTOMATION_PRICES`; "The
prices, by themselves") ([`SHOPIFY.md`](SHOPIFY.md), "Stock"). A mail once a day says what the
import did and what waits for a person (see "The daily report"). A
pre-order that returns in stock under a new URL, and a listing in stock the
supplier replaces with a new one, joins the product of the shop it was (see
"A successor listing").
Availability beyond the stock is a later phase (see "Not built yet").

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
  product shows, writes and translates the description, maps a franchise
  name, and compares two listings where the photos' fingerprints do not tell
  whether they show the same statue. Its answers are checked by code before
  anything follows from them.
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
| `prepared_products` | One product of the shop in preparation: state, eligibility, reasons, names, title, description, translations, release date, where the goods are, the model's analysis, the first and the second image in the shop by the SHA-256 of their files (`first_image_sha256`, `second_image_sha256`; see "The image order"), the origin of each field and the locked fields. `import_key` is its identity and unique. |
| `prepared_product_sources` | The supplier listings a prepared product is made from (N:M). Exactly one is `primary`: the listing that is read. Others are `alias`: former or parallel listings of the same product. |
| `prepared_variants` | The variants the shop will offer: edition, colour, scale (with its basis), SKU, the whole price calculation with what its shipping rests on (`shipping_cost_basis`), the shipping a person entered from 1000 USD on (`manual_shipping_cost_eur`), status (`active`, `excluded`, `withdrawn`). |
| `prepared_variant_sources` | The supplier variants a prepared variant is made from: one `base`, and any number of `addon` variants whose full price is added. |
| `prepared_images` | Per gallery image: what the content review found (`reviewed_status`), what counts (`status`: `approved`, `manual_review` or `excluded`), the reasons, a person's decision if there is one, and the visual fingerprint of its file (`visual_hash`, see "A successor listing"). |
| `prepared_version_lines` | What a letter of the variants stands for, one row per prepared product and label ("A", "B", "Combo", "Exclusive"): the line's text, where it is from (`source`: `option`, `description`, `photos`, `letters`; empty for a line only a person wrote), what it rests on (`details`; for a person's line the variants its label was on, `held_by`), and the origin and the lock of the text; and per other language the line's translation (`translations`: its text and `of`, the English line it is of) with an origin and a lock of its own. Beside the description, never part of `copy` or `translations` of the product (see "What the letters stand for"). |
| `successor_candidates` | A new listing that may be the successor of a product of the shop whose listing is a closed pre-order, or is gone or shown as discontinued: the two prepared products and the two listings, what the rule matched and how the old listing is known (`basis`), what the photos and, under `title`, the titles say (`evidence`; `old_from` is `shop` where the shop's own pictures stood in for the approved photos of a product taken in for its stock, #170), the model's comparison where it was asked (`answer`), why the code did not join (`reasons`), and the outcome: `open`, `joined` (with what it rests on, `carried_by`, who and when), `refused` or `lapsed` (with why and when, `lapse_reason` and `lapsed_at`; a row that lapsed before #71 has neither; see "A successor listing", "When a proposal lapses"). |
| `import_decisions` | The log of what a person decided about a prepared product: who, when, what. Entries are never changed. |
| `import_steps` | One row per prepared product and step: status, input fingerprint, attempts, why it waits, the error, and what it reported. |
| `franchises`, `franchise_aliases`, `franchise_characters` | The shop's franchises under all their spellings, and the characters known to belong to them. A franchise the shop has carries the shop's entry (`shopify_metaobject_id`). |
| `franchise_pushes` | Every request to create a franchise's entry in the shop (#115): who, which franchise (by ID and by the name the button named), which shop, the similar entries the row had named, and once it ended its status, its sentence, its steps and the entry's ID. One open row per franchise; a finished row is never changed, and none is deleted. |
| `shop_references` | What a product in the shop refers to, as last read from the shop: location, sales channels, languages, metafield definitions and their entries ([`SHOPIFY.md`](SHOPIFY.md)). |
| `shop_pushes` | What the import did, or in a dry run would do, to the shop for a prepared product: every step with what was sent and what the shop answered ([`SHOPIFY.md`](SHOPIFY.md), "The push"). |
| `shop_products` | Which product of the shop a prepared product is: one the shop already had (`existing`) or one the import created (`created`), how it was recognised and who said so. It is what keeps a product from being created twice; a prepared product that has one cannot be deleted. |
| `draft_waits` | Since when a side product waits for its turn in the scheduled run (#121): one row per prepared product, written by the run the first time it passes the product over, with that run and the moment. Never changed, never deleted; it goes with its prepared product. See "The distance of side products". |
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

A pre-order that reappears as goods in stock under a new listing, or a
listing in stock that the supplier replaces with a new one, is found by
the step `successor`, right after the new listing's content review, and joins
the product of the shop it was (see "A successor listing"). Any other statue
listed twice under different IDs (a second listing by mistake, a pre-order
whose product is not in the shop) is caught by the step `identity`: both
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

`Imports::Pipeline.new(prepared).run` runs thirteen steps in this order.

| Step | Class | Needs a model | What it does |
| --- | --- | --- | --- |
| `eligibility` | `CheckEligibility` | no | Excludes what the listing itself rules out: an action figure, a delisted product. |
| `variants` | `ReadVariants` | no | One prepared variant per supplier variant: scale, measurements, the full price in USD the calculation starts from. |
| `pricing` | `CalculatePrices` | no | Price and cost per variant, with the ECB rate of the moment. |
| `image_review` | `ReviewImages` | yes | Content review of the whole gallery; the verdict per image, and the visual fingerprint of every file it fetched. |
| `variant_values` | `ProposeVariantValues` | sometimes | Edition and colour of every variant, from the supplier's option values and the shop's entries: code first, one question per listing to a model where code does not settle the options, then code's checks (see "Variants"). |
| `version_lines` | `ExplainVersions` | only for a letter the supplier's words leave open | What each letter of the variants stands for, as a line for the description, from the supplier's option values, a labelled line of its description, or the approved photos (see "What the letters stand for"). Nothing for a product none of whose variants holds a letter. |
| `successor` | `CompareSuccessor` | sometimes | Whether the new listing is the successor of a product of the shop whose listing is a closed pre-order, or is gone or shown as discontinued: the rule, the title, the photos' fingerprints, and a model only where they do not carry. Joins by itself where everything agrees and the owner switched it on, else stops for a person (see "A successor listing"). For a listing without a candidate it reads nothing and costs nothing. |
| `analysis` | `Analyze` | yes | What the approved images and the listing show: product type (what the object is: statue, bust, action figure; not the shop's product type, which the plan takes from the franchise's category), franchise, characters, theme, features, and as a note what the photos show of the listing's versions. It reads the listing with its options and their values, and the description as code cuts it (`Imports::ListingDescription`). |
| `franchise` | `FindFranchise` | sometimes | Which franchise of the shop it is. A model is asked only about a name the directory does not know. |
| `identity` | `BuildIdentity` | no | Character, theme, studio, material, title, SKUs, release date, where the goods are, measurements. |
| `copy` | `WriteDescription` | yes | The English description, with the instructions and the model in use and, where the text in use says so, the photos the analysis is shown (`AI.md`, "The description prompt"); its details name the version of the instructions (`instructions`) and how many photos were shown (`photos`). Code looks for a money amount in it (`copy_money_amount`). |
| `translation` | `TranslateDescription` | yes | German and French, by the model of the description; with it, in the same call, the lines of the versions that are words and no names (see "The languages of a line"). |
| `image_order` | `OrderImages` | sometimes | The first and the second image of a new product in the shop, from a model's description of the approved photos and a rule of code (see "The image order"). Nothing for a product the shop has, with one approved image, or where a person set both. |

Each step declares the steps it requires. `pricing` requires only `variants`,
so prices are calculated whether or not a model may be asked.
`variant_values` requires only `variants` too, and comes after the content
review: what code settles is written whether or not the review ran, and
where a model is to be asked the step waits for the review
(`waiting_for_image_review`), so that nothing is asked about a product the
review has not passed and the photos of a mixed option are approved ones.
Its input then names whether the review succeeded: while the review is
given up or waits for the product's own budget, the step is not due again
(`Pipeline#stays_blocked?`), and once the review succeeded it runs.
`version_lines`, `successor` and `identity` require `variant_values`. `analysis`
requires `successor`, so that nothing is spent on describing a statue that
is joined. `image_order` requires `image_review` and `analysis`, so that
nothing is asked about a listing that joins another product or that the
analysis excluded as no statue.

### What makes a run repeatable

* **Input fingerprint.** Before a step runs, the pipeline takes a SHA-256 of
  everything the step reads (`Imports::Fingerprint`): supplier values, results
  of earlier steps, the fields a person locked. A step that succeeded for that
  fingerprint is not run again. A step's own results are never part of its
  fingerprint.
* **A wait keeps the record.** A step that waits because a step it requires
  was not done (`waiting_for_<step>`) keeps the input its record was taken
  with and what it reported. Once that step is done and the input is the
  same, the record stands again as it was: nothing is executed, nobody is
  asked, nothing is written (#120). Before, such a step ran again, which
  was free only while the same question was in the result cache: a record
  of version 2 of the analysis was asked the present question and paid
  for, a description was written again with the wording in use now, and a
  product prepared before the image order had its images ordered. A record
  that failed, was blocked for a reason of its own or was skipped before
  it waited runs as before, and so does one whose input changed
  meanwhile. Two records never stand again: that of a step a person asked
  to run again, also where that run could only let the step wait (the
  record loses its input there, so that the step runs once the one it
  requires is done, whoever starts that run), and that of a step whose
  output a decision has emptied (a person left out the image the image
  order had placed: the decision empties the record's input, as a
  decision that makes a step due does).
* **What changes a fingerprint** is a change of the supplier data or a
  correction by a person. A new exchange rate does not: nothing is repriced
  because a day passed. A new prompt version does not either: such a change
  takes effect when a step runs again for another reason, or when a person
  asks for it (`run(force: %w[analysis])`). The same holds for a new text of
  the description instructions a person saves, and for the model chosen with
  it: saving writes no description or translation again.
* **An input with parts only at times.** The step `copy` reads the
  product's material, and the photos the analysis is shown (the SHA-256 of
  their files, as the analysis' input names them), each only while the text
  in use sends it. Whether they are sent is part of the text, and a text is
  not part of the input, so the step names the digests of its input in all
  four shapes (`Steps::Base#alternate_fingerprints`), and a record taken in
  any of them holds while the values are the same: switching the material or
  the photos on or off makes no step due, and a later change of the material
  or of the approved photos makes `copy` due only where the description was
  written with it. A run records the input in its present shape.
* **A description from before the cut** (owner, 2026-12-24, #100). The step
  `copy` reads the supplier's description as code cuts it
  (`Imports::ListingDescription#long_lines`), the lines the model is given.
  Until then it read the stored text, so it names the digests of the four
  shapes with the stored text among its alternate fingerprints as well: a
  record taken in one of them holds while what it read is the same, under
  every text of the instructions, and the deploy writes no description and
  no translation again, whether `ready`, waiting for a person, accepted,
  locked or in the shop. One that is due for another reason is written from
  the cut description, and its record then has the present shape: a new
  price or shipping table makes it due no longer, a changed line about the
  product does. A record of before still ends with any change of the stored
  text. Where the cut keeps no line, the description is written without one,
  from the names, the title and what the photos show.
* **A record from before the analysis' third version** (#98). The step
  `analysis` reads the listing as version 3 of its question shows it: the
  options with their values and the cut description. It names the digest of
  the shape version 2 read (the variants' names and the stored description)
  among its alternate fingerprints, so a record taken in it holds while what
  it read is the same, and the deploy makes nothing due: not what is
  `ready`, accepted, excluded or in the shop. The exception is a product not
  in the shop that waits for a person because of a concern nobody accepted
  (`Steps::Analyze.waits_for_concern?`): its record of version 2 does not
  hold, the step runs once with version 3, and a concern that stays is not
  asked about a third time. A paused one is asked once after its release. A
  product that is `ready` or in the shop is not asked by the deploy, but
  with version 3 when its analysis is due for another reason. (A listing with neither an option nor a
  description reads the same in both shapes and is not asked again.) Once a
  record is of version 3, a new price or shipping table in the description
  makes the analysis due no longer, a changed line about the product does;
  a record of version 2 still ends with any change of the description.
* **A record from before a step existed.** A record a migration wrote for a
  product prepared before a step existed carries a marker in place of a
  digest (`Steps::OrderImages::BEFORE`), which the step names among its
  alternate fingerprints, and holds until a person's decision resets it or
  a person runs the step. The owner decided so for the image order
  (2026-12-16): products prepared before keep the supplier's order, and the
  deploy makes nothing due. The step `version_lines` (#117) has such a
  record too (`Steps::ExplainVersions::BEFORE`), for every product none of
  whose variants held a letter at the deploy; it holds only while none
  does.
* **The result cache** of the model work (`AI.md`) lies underneath: even a
  forced step costs nothing when the question is the same.
* **Interruption.** Every step commits by itself. A run that is killed leaves
  finished steps finished; the next run continues behind them. A step that was
  left as `running` runs again.

### How a step ends

| Status | Meaning | Next run |
| --- | --- | --- |
| `succeeded` | Done for this input. Its report (review reasons, exclusions, notes) is stored in `import_steps.result`. | Skipped while the input stays the same. |
| `blocked` | Cannot run now. `blocked_reason` says why: `ai_disabled`, `ai_not_configured`, `ai_budget`, `ai_account`, `ai_price_unknown`, `ai_product_budget`, `no_exchange_rate`, `successor_busy` (a join by itself waits: the product of the shop is being worked on, or a person is at it), `picture_changed` (a photo the step was to show a model is no longer the file the content review approved: the review is due again, see "A picture that changed"), or `waiting_for_<step>`. | Tried again. Waiting is not an attempt. A step that only waited for another and has the same input stands again as it was, without being run. |
| `failed` | Ended with an error (stored without secrets). | Tried again, `IMPORT_STEP_MAX_ATTEMPTS` times (default 3) for the same input. Then it waits for a person or for a changed input. |
| `skipped` | An earlier step excluded the product. | Runs when the exclusion is gone. |

An **exclusion ends the preparation**: the steps after it are skipped, so no
image is downloaded and no model is asked about a product the shop does not
sell. A **stop** ends it the same way until a person decided: the step
`successor` reports one (`successor_undecided`) where a new listing may be
the successor of a product of the shop and the code does not join by
itself. A stopped product is in `review`, has no `prepared_at` and is never
`ready`, so it gets no dry run. A step that **joined** the product (it is
held `joined` now) ends the run there as well.

When the **supplier's host refuses access** to an image (401, 403, a robots.txt
rule), the step fails with all attempts used, the run of that product ends,
and a batch ends with it. That holds for every step that fetches images: the
review, the analysis, and `copy` where it shows photos. Nothing retries a
refusal (`AGENTS.md`, rule 7).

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
model work instead of running into the same limit product by product. The
product's own budget (`AI_MAX_COST_PER_PRODUCT_USD`, 30 days) holds for that
product alone: its step is blocked with `ai_product_budget`, and the batch
goes on with model work for the others. The scheduled run does not take such
a product up again by itself; a person's run, or a changed input, does.

## States

`Imports::State` derives the state of a prepared product from its steps after
every run and stores it, with the collected reasons.

| State | Meaning |
| --- | --- |
| `new` | Taken in, nothing prepared yet. |
| `waiting` | A step is blocked. |
| `failed` | A step failed. |

One step is **optional**: `image_order` (owner, 2026-12-16, decision 4 of
#80; `Steps::Base.optional`, `Pipeline::OPTIONAL`). Whether it succeeded,
waits or failed counts for neither the state, the eligibility nor
`prepared_at`: a product whose image order is blocked, failed or given up
is `ready` all the same, and the shop then keeps the supplier's order. The
step is still run, retried and given up like every step, shows in the step
list and on the page, and its notes are collected; the run still ends where
the image host refuses (rule 7). Every other step is required, and holds
readiness as before.
| `review` | Prepared, and at least one reason for a person exists; or a step stopped for a person (`successor_undecided`). |
| `ready` | Prepared, nothing stands in the way. |
| `excluded` | Not to be imported. |

`eligibility` is `excluded`, `manual_review`, `eligible` (all required
steps succeeded without a reason) or `undecided`.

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
| `joined` | – | The listing was joined into a product of the shop, which reads it now (hold `joined`, see "A successor listing"). Only the undo on that product's page ends it. |

A fourth hold, `stock_only`, is no exclusion: the product was in the shop
before the app and was taken in for its stock alone
([`SHOPIFY.md`](SHOPIFY.md), "Taken in for the stock"). No step runs for it,
it keeps the state `new` and is in no count of the products being prepared.
Once a person took its stock over, the stock rule keeps it, refills
included.

### Reasons for a person

| Code | Step | When |
| --- | --- | --- |
| `no_variants` | variants | The listing has no variant. |
| `full_price_unknown` | variants | A variant, or an addon attached to it, has no full price. Nothing is priced from a deposit. |
| `currency_not_usd` | variants | A price is not in USD. |
| `variant_option_unresolved` | variants | Reported by no step since #73. A record written before keeps it until `variants` runs again; it can still be accepted. |
| `variant_values_missing` | variant_values | An edition or a colour is missing: the shop's entries have not been read, the model refused or its answer failed a check of code, a value the shop lacks, some values of an option name an edition (more than a letter) and others do not, also after the photos, a letter in the supplier's order would cross one the supplier wrote, versions that hold nothing could not be told apart while a photo of the listing waits for a person's decision, a version added beside others told apart by their colours has none of its own, a bare letter stands beside editions written out, the model named Regular, Deluxe or Exclusive for a version and no photo bore it out, a variant without a value other variants have, two variants alike, more values than a question takes, a value every variant has that the model was not sure of, the shop lacks `Regular`, `Deluxe`, `Exclusive` or `No LED` for versions the photos told, the shop lacks a name two options give together (`Exclusive B`, `Exclusive Combo`; #116), a variant added beside such names has none. Not that lettered versions are not told apart: they hold as letters since #101. The detail says which. Settled by a person's values in the variants' table (an edition they set for a value ends the wait for that value; where they set the edition of every variant that is offered, the reason goes with their decision, see "What a person set ends the wait"), by the decision about the photo, or by an entry created in Shopify and "Read the shop's entries again"; it cannot be accepted. The values behind it are in `prepared_variants.unresolved_options`. |
| `variant_values_unconfirmed` | variant_values | The proposal is complete and distinct and every value is an entry of the shop, but the model was not sure of a value that took its edition, its colour or its set from it, or a colour it named for an option that is not compared is written neither in the option values nor right after the value's label in a line of the description. Not a value code letters, nor a colour of a compared option (#101). Or the variants with one value hold different colours. While the doubt is open, a value a later run does not say again, or says no surer, stays, and stays in doubt. The values are written; the detail names the doubt and what was proposed. A person corrects them or accepts the finding. |
| `manual_price_required` | pricing | A variant costs 1000 USD or more at the supplier. |
| `shipping_cost_required` | pricing | A variant on offer costs 1000 USD or more at the supplier, where the price rules name no shipping, and no person entered one. Without it the variant has no cost per item and its plan is blocked (`cost_missing`). Only a shipping a person enters settles it; it cannot be accepted. See "Prices". |
| `no_images` | image_review | The listing has no image. |
| `no_approved_image` | image_review | No image is approved. |
| `few_images_left` | image_review | The content review excluded at least one image, and fewer than half of the product's images, or only one, are approved (owner, 2026-12-11; see "Images"). The detail names the numbers: "The content review excluded 5 of 7 images; 2 are approved." A person looks at the images, then accepts the finding (the product goes on with the images it has) or excludes the product. Not together with `no_approved_image`, and never where only a person left images out. |
| `images_need_review` | image_review | A model could not decide about an image, and no person has yet. |
| `analysis_refused` | analysis | The model refused to answer. |
| `product_type_unclear` | analysis | The model is unsure, or sees a bust. |
| `model_concerns` | analysis | The model named something a person should check: a doubt about the product type, several products the options do not offer, another character or product, more statues than versions, something the listing says of every version that the photos lack, another doubt that photos and listing are of one product, or anything else to check, such as a size chart that contradicts the scale. The detail has the sentences as the model wrote them, joined by " \| " and cut at 600 characters. Not that the photos show the listing's versions without a label, or lack one or what it adds (#98; `AI.md`, "Stage B: product analysis"): that is the note `versions_in_photos`. |
| `franchise_conflict` | franchise | The listing names one franchise of the shop, the model recognised another. The supplier's is used. |
| `franchise_uncertain` | franchise | A model found a possible match but is unsure. |
| `franchise_unknown` | franchise | No franchise could be determined. |
| `franchise_unconfirmed` | franchise | The franchise is new and nobody confirmed it yet. |
| `character_missing` | identity | Neither the model nor the listing names a character. No title, no SKU. |
| `character_unconfirmed` | identity | The model was not sure; the supplier's wording is used. |
| `many_characters` | identity | More than three characters were recognised. |
| `studio_missing` | identity | The listing names no studio. |
| `successor_undecided` | successor | The new listing may be the successor of a product of the shop whose listing is a closed pre-order, or is gone or shown as discontinued, and the code does not join by itself: the detail names the product, how its listing is known, what the titles say and why (a title leaves a word the other lacks, the photos do not carry, a listing that was no pre-order lacks the same title and an agreeing photo, the model doubts or was not asked, two candidates, the switch is off, …; of a product taken in for its stock also what a person said against it on "Stock sync", see "A product taken in for its stock"). A person joins the two or says they are different statues; it cannot be accepted. Until then the preparation ends at the step. |
| `possible_duplicate` | identity | Another prepared product already has the SKU, and no theme tells the two apart: the same statue listed twice, or another statue of the character. A numbered SKU is proposed; accepting the reason says it is another statue. Also when the number that follows from a product of the shop a person said is another statue is passed over because another prepared product has it. |
| `sku_not_unique` | identity | Two variants of the product would share a SKU. |
| `sku_incomplete` | identity | A SKU cannot be built without studio and character, or for a variant whose edition is not known while other variants have one. |
| `copy_refused`, `copy_length` | copy | The model refused, or the paragraph is not as long as the instructions it was written with ask (55 to 85 words in the built-in text). |
| `copy_money_amount` | copy | The description names a money amount: a currency sign or code next to a number in the heading, the paragraph or a feature (`Ai::MoneyAmounts`; `AI.md`, "The description prompt"), whatever the rules of the text in use say. The detail names up to three amounts and where they are. A person corrects the description where it is a price, or accepts the finding. |
| `translation_refused`, `translation_incomplete` | translation | The model refused, or a language is missing a part. Only complete languages are stored. `translation_incomplete` also where a line of the versions has no usable translation in a language: the description's is stored, the English line stands there, one reason per language, whose detail quotes the lines; it goes as soon as a person wrote them, and an acceptance covers those lines in those words only (see "The languages of a line"). |
| `supplier_listing_gone` | – | The supplier row the product was made from no longer exists. |
| `manual_review` | – | A person asked for a review. It ends when a review is finished. |

`franchise_unknown`, `franchise_unconfirmed`, `no_approved_image`,
`few_images_left`, `images_need_review`, `supplier_listing_gone` and
`manual_review` are derived from how things stand, not stored with a step:
confirming a franchise or deciding about an image changes the state at once,
without any step running again.

### Notes

`variant_values_proposed` (a model read option values, every check passed
and it was sure; the detail names each value and what it became and,
where the photos decided, what each version shows and which named edition
was not used, or the photos an entry or a colour rests on, and what the
photos named and code did not use, and, where the description told a version, which of its
lines, by number),
`versions_in_photos` (what the model saw of the listing's versions in the
first five approved photos, in its own words, cut at 300 characters;
nothing follows from it),
`variants_below_minimum`, `price_kept`, `manual_shipping_unused` (the
supplier's price fell under 1000 USD: a tier names the shipping again, and
the shipping a person entered is kept but does not count; see "Prices"),
`images_excluded`, `images_not_fetched` (the file of an image the product
has a verdict of could not be fetched or read in this run of the content
review, and the verdict stands as it was: what holds an image back always,
an approval only where nothing says that the file changed; nothing
follows; see "A picture that changed"), `release_date_assumed`, `theme_in_sku`, `number_in_sku`
(the product is numbered, in the SKU and the title, because a product of the
shop a person said is another statue has its SKU or its title; see "Names,
title and SKU").

`version_lines_missing` (step `version_lines`: a variant holds a letter,
and neither the supplier's option values nor a labelled line of its
description says what it stands for, nor surely the photos; the detail names the letters and
where a person writes the lines. Nothing waits for it: owner, 2026-12-23,
#117; see "What the letters stand for"; or the supplier names an extra an
`Exclusive` stands for, in words code is not sure of: the detail quotes
them, see there, "What an "Exclusive" adds").

`version_lines_outdated` (step `version_lines`: a person wrote the line of
a letter when the letter was on other variants than now; the line is kept
and not sent, and the detail names the letters and what a person does:
confirm, change or unlock. The same code notes a line a person wrote in
another language ("A (German)") for another English line than there is now.
Nothing waits for it; #117).

The image order notes what it did, and is never a reason (see "The image
order"):

| Code | Step | When |
| --- | --- | --- |
| `image_order_chosen` | image_order | The shop's first two images differ from the supplier's first two approved ones. The detail names both and why: "First in the shop: #3 (the whole statue, centred). On hover: #4 (a closer view of the first)." Where the choice is the supplier's own order, there is no note. |
| `image_place_gone` | image_order | A place a person set named a file no approved image has any more (the supplier replaced or removed it): it was handed back and chosen again. |
| `image_order_kept` | image_order | Nothing was placed first and the supplier's order stays: no photo shows the whole statue, or most of it centred, for sure; the model refused, or its answer was cut off or garbled; or a photo is gone at the supplier or cannot be read. Never a reason for a review (owner, 2026-12-16). |

### What a person reads

The owner on the texts the pages showed until #118: "Finde die Texte auch
unverständlich an sich". The reader is no developer, and wants to know at
one look what is missing and which one thing to do. So a page shows, for
every exclusion, reason and note:

1. what is missing or unclear, and for which variant, in the names the page
   shows; several variants with one problem are one sentence;
2. one thing to do: a button, a field or a section of this page by its
   name, or what to create in Shopify with its exact name. Where nothing is
   to be done it says so, or, in a note, says nothing;
3. where it helps, a link there ("Set variant values", "Review images").

The code, the step and the text that was stored stand under "Technical
details", folded.

`PlainWords::Reasons` makes the sentences when a page is drawn, from the
code and the text that was stored with it (the column "When" above says
what the text holds). **The stored texts are not changed for the wording**,
because

* a finding a person accepted is recognised by its stored text
  (`Imports::State.same?` compares code, step and detail): another text
  would bring back every accepted reason;
* code reads some of them (`Shopify::PushAndActivate`, the checks of the
  scheduled run, the daily report);
* a record made before reads as plainly as one made today, and no step runs
  again for a wording: no `VERSION`, no fingerprint and no input knows of it.

A stored text no pattern of `PlainWords` knows (an older one, a new one that
nobody told it) gives the general sentence of its code. A sentence is true
in the state it is shown in: "Finish review" is named only where that button
is on the page, "Approve" only where an image can be approved
(`PlainWords::Context`). And doing what it says ends the wait
(`spec/requests/admin/plain_sentences_end_spec.rb`):

* a dry run only looks. What has to get into the shop names the write that
  follows it: "If it finds something to write, press "Write the stock and
  prices…" and confirm." Where pushes are switched off that button is not
  there, and the sentence ends with the dry run;
* "Re-fetch details" prepares nothing, so "Prepare again" follows it;
* a variant is named only where the stored text says that this one lacks
  something. Where it does not say so surely, the variants as they are now
  do (`Imports::VariantCompleteness`), or the sentence stays general;
* why a product is not ready is read from its state now, not from when a
  dry run noted it.

"Finish review" accepts every open doubt at once. Where more than one is
open, a line beside the button says how many, and that one of them may be
the same statue as another product (`possible_duplicate`).

The reasons the scheduled run gives why it waits (`DraftCheck`,
`ActivationCheck`, `MaintenanceCheck`) are made anew at every look, so their
own texts are plain; a code in them is put into words by
`Imports::Automation.in_words`. The daily report names what waits by the
same labels (`Reports::Daily::Format#report_reason`); its row keeps the
codes.

For a product in review, with a made-up example each
(`spec/support/plain_words_examples.rb`; the specs hold this table against
the code):

| Code | Label | What the page says |
| --- | --- | --- |
| `supplier_delisted` | No longer at the supplier | The supplier no longer lists this product, so it is left out. There is nothing to do. |
| `action_figure` | An action figure | The supplier calls it an action figure ("Elden Ring Messmer Action Figure"), and the shop does not sell those. There is nothing to do. |
| `below_minimum_price` | Too cheap for the shop | Every variant costs less than 50 USD at the supplier. There is nothing to do. |
| `explicit_content` | Shows what the shop does not sell | The image check found an explicit sexual act. The shop does not sell that. There is nothing to do. |
| `not_a_statue` | Not a statue | In the photos this is not a statue: the AI sees "plush". There is nothing to do. |
| `manual_exclusion` | Excluded by a person | A person excluded this product. To import it after all, press "Release". |
| `joined` | Joined into another product | This listing now belongs to another product of the shop. To undo that, press "Undo" on that product's page. |
| `supplier_listing_gone` | The supplier's listing is gone | The supplier's listing of this product no longer exists. If you do not want the product any more, press "Exclude from the import" under "More". |
| `no_variants` | No variant with a price | The supplier's listing has no variant with a price. Press "Re-fetch details" on the tab "Supplier data" to see whether that changed. When it is done, press "Prepare again". |
| `full_price_unknown` | Full price missing | The supplier names no full price for "Regular" and "Deluxe". A price is never made from the deposit alone. Press "Re-fetch details" on the tab "Supplier data" to see whether that changed. When it is done, press "Prepare again". |
| `currency_not_usd` | Price not in US dollars | The supplier's price of "Regular" and "Deluxe" is not in US dollars, and the app cannot calculate with it. Press "Re-fetch details" on the tab "Supplier data" to see whether that changed. When it is done, press "Prepare again". |
| `manual_price_required` | Price missing | "Regular" costs 5000 USD or more at the supplier. The app sets no price for that. Enter "Price EUR" of the variant under "Variants & pricing". |
| `shipping_cost_required` | Shipping cost missing | The shipping cost of "Regular" is missing, so the app does not know what it costs you. Enter "Shipping EUR" of the variant under "Variants & pricing". |
| `variant_values_missing` | Edition, colour or scale missing | The edition of the option "Version" is not clear. Choose the edition of each variant under "Variants & pricing". |
| `variant_values_unconfirmed` | Edition or colour not certain | The variants with "Tokomaki" have different colours: Red and Black. Check edition and colour under "Variants & pricing". If they are right, press "Finish review". |
| `variant_option_unresolved` | Option not understood | The app does not understand one of the supplier's options. Check edition and colour under "Variants & pricing". If they are right, press "Finish review". |
| `no_images` | No image | The supplier's listing has no image. Press "Re-fetch details" on the tab "Supplier data" to see whether that changed. When it is done, press "Prepare again". |
| `no_approved_image` | No image approved | None of the 4 images may be used in the shop. Press "Approve" at a good image in the "Gallery". |
| `images_need_review` | Images to decide on | 2 of 3 images need your decision. Choose "Approve", where it is offered, or "Leave out" at each of them in the "Gallery". |
| `few_images_left` | Few images left | The image check left out 2 of 4 images. 1 can be used. Look at the "Gallery". If the images that are left are enough, press "Finish review". |
| `analysis_refused` | Not looked at by the AI | The AI did not look at this product, so nobody checked what the photos show. Look at the photos, the character and the franchise yourself. If all is right, press "Finish review". |
| `product_type_unclear` | Maybe not a statue | The AI is not sure that this is a statue: it may be "action figure". Look at the photos. If it belongs in the shop, press "Finish review". |
| `model_concerns` | Something to look at | The AI found a possible problem, listed below. Compare it with the photos. If nothing is wrong, press "Finish review". |
| `franchise_unknown` | Franchise missing | No franchise was found for this product. Choose it in the field "Franchise" and save. |
| `franchise_unconfirmed` | Franchise not confirmed | "Hollow Knight" is not confirmed as a franchise of the shop yet. Confirm it on the page "Franchises", or choose another one in the field "Franchise". |
| `franchise_conflict` | Two possible franchises | The supplier says "Elden Ring", the AI sees "Dark Souls". Check the field "Franchise". If it is right, press "Finish review". |
| `franchise_uncertain` | Franchise not certain | The name "Shadow of the Erdtree Chronicles" may mean the franchise "Elden Ring". The app is not sure. Check the field "Franchise". If it is right, press "Finish review". |
| `character_missing` | Character missing | No character was found for this product. Enter it in the field "Character" and save. |
| `character_unconfirmed` | Character not certain | The AI did not recognise the character, so the supplier's words are used: "Messmer". Check the field "Character". If it is right, press "Finish review". |
| `many_characters` | Several characters | The AI sees 4 characters: Messmer, Malenia, Radahn, Ranni. Check the field "Character". If it is right, press "Finish review". |
| `studio_missing` | Studio missing | The supplier names no studio. Enter it in the field "Studio / manufacturer" and save. |
| `possible_duplicate` | SKU already used | Another product already has the SKU dragon-studio-messmer. If it is another statue, press "Finish review": this one then keeps the new SKU dragon-studio-messmer-2.0. If it is the same statue, press "Exclude from the import" under "More". |
| `sku_incomplete` | SKU missing | The app cannot make the SKU yet. Missing: the studio, the character. Fill in "Studio / manufacturer" and "Character" and save. |
| `sku_not_unique` | Same SKU twice | Several variants would get the same SKU: some-studio-pair-type-b-sufolaki. Give each its own edition, colour or SKU under "Variants & pricing". |
| `copy_refused` | Description missing | The AI wrote no description. Write it under "Descriptions" and save. |
| `copy_length` | Length of the description | The English description has 3 words. It should have 55 to 85. Read it under "Descriptions". If it is right, press "Finish review". |
| `copy_money_amount` | Money amount in the description | The description names an amount of money: "$609" in the heading and "609 USD" in feature 1. Customers must not read a price there. Correct it under "Descriptions" and save. If it is not a price, press "Finish review". |
| `translation_refused` | Translations missing | The AI did not translate the description. Write German and French under "Descriptions". If you want to go on without them, press "Finish review". |
| `translation_incomplete` | Translation incomplete | There is no German text: the AI's translation was not complete. Write it under "Descriptions" and save. If customers may read the English text there, press "Finish review". In German there are no words yet for what A ("with wings") stands for, so customers read the English ones. Write them under "What the letters stand for". If the English words are fine, press "Finish review". |
| `successor_undecided` | Maybe in the shop already | This may be the same statue as "Elden Ring - Messmer 2.0 \| 1:6 Resin Statue \| by Dragon Studio" in the shop, listed again by the supplier. Compare them under "A successor listing" and press "The same statue: join" or "Another statue". |
| `manual_review` | Review asked for by a person | A person asked for a look: "The price looks low". When you have looked, press "Finish review". |
| `variants_below_minimum` | Variants left out | "Small bust" and "Key ring" are left out, because they cost too little at the supplier. |
| `variant_values_proposed` | Edition and colour filled in | The app filled in edition and colour from the supplier's options. |
| `manual_shipping_unused` | Shipping cost not used | The shipping cost you entered for "Regular / 1:6" is not used now: below 1000 USD the app knows the shipping cost itself. |
| `price_kept` | Price kept | "Regular / 1:6" would cost 650 EUR now. A price never goes down by itself, so it stays at 820 EUR. |
| `images_excluded` | Images left out | The image check left out 1 of 2 images. |
| `images_not_fetched` | Images not loaded | 1 of 2 images could not be loaded this time. What the image check said about them before still counts. |
| `versions_in_photos` | What the photos show | Two versions: one on a plain base, one on a ship's deck. The Ex parts are in none of these photos. |
| `release_date_assumed` | Release date assumed | The supplier names no release date, so 2027-12-24 is used. |
| `theme_in_sku` | Theme in the SKU | The SKU contains "Train Conductor" to tell it apart from this character's other statue. |
| `number_in_sku` | Number in the SKU | The shop has another statue with the same SKU or title, so this one got a number: dragon-studio-messmer-3.0. |
| `version_lines_missing` | A letter without an explanation | The description does not say what B stands for. Write it under "What the letters stand for". |
| `version_lines_outdated` | A line that no longer fits | The line a person wrote for A (German) may no longer fit: the English line changed since. It is kept, but the shop does not get it. Tick "Still right" under "What the letters stand for", or change the line. Then press "Save lines". |
| `image_place_gone` | Image place free again | The image you placed first in the shop is no longer there. The app chooses that place again. |
| `image_order_kept` | Supplier's image order kept | A photo could not be loaded. The images stay in the supplier's order. |
| `image_order_chosen` | Image order chosen | First in the shop: #3 (the whole statue, centred). On hover: #4 (a closer view of the first). |

## What a person decides

`Imports::Decisions.new(prepared, by: email)` is the one way a person's
decision reaches a prepared product; the admin interface calls nothing else.
Every decision is made under the product's lock (while a run works on the
product, `Imports::Busy` is raised and nothing changes), written to
`import_decisions`, and followed by a new calculation of the state. No step
runs inside a decision and no model is asked.

| Decision | Effect |
| --- | --- |
| `correct`, `correct_variant` | Sets prepared fields and locks them. Only fields whose value differs are touched. Nothing but a prepared field can be set this way. A variant's shipping cost (`manual_shipping_cost_eur`) only where the price rules name none, from 1000 USD on: elsewhere, for a variant without a full price, and for a negative amount or a fraction of a cent it is refused with a sentence (see "Prices"). |
| `unlock` | Hands a field back. The step that writes it runs again on the next run, also when its input is what it was before the correction. `release_date` takes its basis with it. A shipping cost a person handed back is emptied by the step "pricing", which owns it: nothing else fills it. The two places of the image order (`first_image_sha256`, `second_image_sha256`) are handed back the same way, to the step `image_order`. |
| `finish_review` | Accepts every open reason that can be accepted, and ends a request for a review. |
| `flag` | Asks for a review (`manual_review`), with a note. |
| `pause` | No run works on the product, whoever starts it, until it is released. An open successor proposal of the product, on either side, lapses in the same transaction (`listing_paused`, `product_paused`; owner, 2026-12-14; see "When a proposal lapses"). |
| `exclude` | Rules the product out (`manual_exclusion`) until it is released. An open successor proposal of the product lapses as with a pause (`listing_excluded`, `product_excluded`). |
| `release` | Ends a pause or a person's exclusion. It does not touch what a step excluded. It opens no successor proposal that lapsed: the new listing's step `successor` is due, and its next run proposes the pair again where the rule still names it. |
| `decide_image` | Approves or leaves out an image, or takes that back. See "Images". An image that is no longer approved frees the place of the image order it holds, also one a person set, unless another copy of the same file stays approved; the log entry names it (`"freed" => "first"`), and the admin interface queues a run that chooses again. Taking the decision back does not bring the place back. An image that becomes approved while the listing does not say that its file is still the reviewed one makes the content review due again (`"review_again" => true`; docs/AI.md, "A verdict that stands"). |
| `place_image` | Sets the first or the second image of a new product in the shop (`first`, `second`) to an approved image and locks that place; the step `image_order` keeps it and chooses the other around it (see "The image order"). Refused for an image that is not approved and for a product the shop has. Where the other place holds the same image, that place is freed: the newer word wins. `correct` refuses the two fields. |
| `correct_version_lines` | Sets what a letter of the variants stands for, for the labels the form names (see "What the letters stand for"): each line that differs is set and locked alone, the log entry names their labels. A line of more than 80 characters, or a label no active variant holds, refuses the whole form. An emptied line is a person's too: the description gets none for that letter, and no note asks for it. A line in another language is set and locked alone too, by label and language (the log's `translations`), with the English line it is of; it needs one, an emptied one gives that language the English words, and one typed or confirmed beside an English line that is another by now is refused. Each line keeps the variants its label was on (`details.held_by`); a line given again as it is counts only where its label has moved to other variants since, and confirms it. |
| `unlock_version_line` | Hands one line back: the step `version_lines` writes it again on the next run, also when its input is what it was before. The text stays until then, but for a line whose label is on other variants than when it was written: that one is emptied at once. With a language it hands back the line in that language alone: its text goes at once, and the step `translation` writes it again where the line is one it translates. |
| `release_version_lines`, `withdraw_version_lines` | Releases exactly the lines the page showed for the description of a product the shop has, or takes that back (see "Products the shop has"). It sends nothing: only a push a person confirms adds them. Refused while a letter or a language has no line, or the product is on hold. |
| `ask_version_photos` | Wants the photos of a product the shop has asked about an open letter: one paid question, by the next run of the step `version_lines`. |
| `link_shop_product`, `unlink_shop_product` | Says which product of the shop this one is, or takes that back ([`SHOPIFY.md`](SHOPIFY.md), "Products the shop already has"). One product of the shop belongs to one prepared product. The link of a product the import created cannot be removed. A product said to be another statue is not linked until that is taken back. A link of a new listing lapses its open successor proposals (`listing_in_shop`), an unlink of a product of the shop its own (`product_unlinked`). |
| `declare_other_statue`, `withdraw_other_statue` | Says that a product the shop has is another statue than this one, or takes that back ([`SHOPIFY.md`](SHOPIFY.md), "Another statue"). One row of `other_statues` per pair, with who said it, what the shop's product was called, what it was found by and the SKUs of this product it has. Not for the product this one is linked to. It can be taken back only while this product has no link. |
| `record_purchase`, `void_purchase` | Records a purchase of the owner's own units for a variant of the shop, with units, date, reference and source (`manual`, or `file` from `bin/rails stock:purchases`), or voids one; a purchase is never deleted ([`SHOPIFY.md`](SHOPIFY.md), "Purchases"). |
| `take_over_stock` | The import keeps the stock of the variants of a linked product the shop had, from the reading of the shop a person saw, with the owner's own units per variant (owner, 2026-12-10; "Taking the stock over"). Where StoreMate, by the export or the reading in use, names a variant, the entry keeps beside the stated units what it proposed and from which of the two (`export`; "StoreMate's export", "StoreMate over its API"). "History" writes every variant's stated units in full, and the proposals behind them. Not for a product the import created: its stock is the import's from the start. The page "Take the stock over" takes it for up to 50 products, one decision each. |
| `give_stock_back` | Undoes a take-over for every variant of the product the import keeps ([`SHOPIFY.md`](SHOPIFY.md), "Giving the stock back"). It voids the units stated at the take-over and marks the variants; the next maintenance run puts back what the shop had less what was sold since, or nothing is written where the import changed nothing. The log says per variant what the shop had, what the import changed and what goes back. Refused for a product the import created, and on the hold `stock_only` while a discount is open. |
| `pair_again` | Says which variant of the supplier's listing a variant of the shop is, after the supplier's row it was paired with is gone. Only for a product taken in for its stock ([`SHOPIFY.md`](SHOPIFY.md), "What the supplier says"). By a person on the product's page, or by the scheduled run where the options it was confirmed with leave one possibility. The log names both variants. |
| `release_pair` | Takes back which variant of the supplier's listing a variant of the shop is, because the pair is wrong. Only a person does it, on the page of a product taken in for its stock; the variant is not paired until a person pairs it (`pair_again`), and one that had stayed with an earlier listing at a join follows that one again. The log names both variants. |
| `join_successor` | On the product of the shop: the new listing is its successor (see "A successor listing"). Under the locks of both prepared products, with a log entry on each: the new listing becomes the product's primary listing, the old one an alias, each paired variant reads the new listing's variant, and the new listing's prepared product is held `joined`. A person's join needs the proposal to stand (the product and the new product still read the two listings it names) and a pair of variants, not the evidence; the code's join (who: `the import itself`) needs everything of the rule and one kind of evidence again, under the locks. For a product taken in for its stock a person's join says of each variant of the shop which one of the new listing it is, or that it is none of them (see "A product taken in for its stock"). Refused while the product of the shop is held (on another hold than `stock_only`), or the new listing's product is in the shop itself, joined already, or said to be another statue than it. |
| `refuse_successor` | On the product of the shop: the new listing is another statue. The pair is not proposed again, and the new listing is prepared as a product of its own, with the guards against a second product of the shop as before (`possible_duplicate`, `similar_in_shop`): a refusal is no word that the shop's product is another statue. |
| `undo_join` | A person's only: puts back what the join logged (the sources, the variants' keys and base sources, the new listing's prepared product with its hold and variants) and refuses the pair. A variant the product got since the join is withdrawn. Refused where the product reads another listing by now, or a variant it had is gone. What a maintenance run wrote in the meantime stays. A proposal opened for the product since the join names the listing it no longer reads, and lapses (`product_listing_changed`). |
| `take_in_for_stock` | Takes a product the shop had in for its stock alone: the hold `stock_only`, a variant without a price for each variant of the listing, the link and the pairs a person confirmed, in one transaction ([`SHOPIFY.md`](SHOPIFY.md), "Taken in for the stock"). Refused for a listing the import works on, a product or a variant of the shop that is linked elsewhere, and a pair with a variant the listing does not have. Afterwards `set_discount` is refused until the variant's stock is taken over, and `link_shop_product` once its link was removed. `pause` and `exclude` are refused afterwards; `release` makes it an ordinary prepared product, which the next run prepares. |
| `set_standing` | Sets the product apart from its franchise as a main or a side product, or hands it back ("as its franchise"; see "Main and side"). No prepared field: no step writes it, nothing is run for it, and it is never sent to the shop. |
| `set_discount`, `end_discount` | Enters a fixed amount in EUR off a variant of the shop the import has paired, with an optional last day, or takes it back ([`SHOPIFY.md`](SHOPIFY.md), "Discounts"; owner, 2026-12-10). The amount is above 0 with at most two decimals, a `Float` is refused, and the last day is not before today in Europe/Berlin; where the regular price is known (the prepared price of a product the import created, or the regular price a run recorded) the amount is below it. A second entry changes the open discount in place; an unchanged one logs nothing. A discount no run wrote is closed at once when it is taken back; one that was written stays open until a maintenance run put the regular price back. Neither contacts the shop: the maintenance run writes it. A product with a discount, open or closed, keeps its link. |

A closed or gone listing needs no decision any more: like one that sold
out, it gives the owner's own units, otherwise 0 (owner, 2026-12-11,
confirmed 2026-12-13; [`SHOPIFY.md`](SHOPIFY.md), "The rule"). The two
decisions that said such a listing is sold out, or took that back
(`declare_listing_sold_out`, `withdraw_listing_sold_out`, 2026-12-10), are
gone; the words given stay in `import_decisions`, which is never changed,
and change no number.

**Accepting a reason.** Some reasons are doubts: the model named a concern,
was unsure about the product type or the character, the content review left
few images, a paragraph is too long, a description may name a price, a
translation is missing, a statue may be listed twice. A person can accept
those (`Imports::State::ACKNOWLEDGEABLE`); the reason stays in the list,
marked with who accepted it, and no longer keeps the product in `review`. An
acceptance is of the reason as it was worded: when a later run or a decision
words it differently, it is a new finding and counts again. Every other
reason names something that is missing or undecided (a price, a character, a
franchise, a SKU, an image) and goes away only when that is settled.

**A hold** is kept apart from the state the steps produce: `hold` is
`paused`, `excluded` or `joined`, with a note. `Imports::Pipeline` does not
work on a held product, so a pause holds for the command line, the
scheduled run and the admin interface alike. `joined` is the hold of a new
listing's prepared product that went into a product of the shop: no
`release` ends it, only `undo_join` on the product of the shop. A pause or
an exclusion of either listing of an open successor proposal ends the
proposal (owner, 2026-12-14); a release brings it back only through the
next run of the new listing's step.

**A correction and what follows.** Locked fields are part of the fingerprints
of the steps that build on them. After a correction the admin interface
queues a run (`ProductPreparationJob`), which rebuilds what depends on the
field: a corrected character changes title and SKUs, and the description is
written again when model work is on. A release date a person sets has the
basis `manual`.
One reason goes with the decision itself, before that run (#116): the
variants' gap (`variant_values_missing`), where a person set the edition of
every variant that is offered ("Variants", "What a person set ends the
wait"). Every other reason a step reported stands until the step ran again.

## The admin interface

A product's page (`/admin/products/:id`) has three tabs, in this order since
#77, PR 4 ([`design/README.md`](design/README.md), "The product page"):
"Prepared data", "Supplier data" and "History". A link from a list or the
dashboard opens "Prepared data" where the listing is prepared, otherwise
"Supplier data" (owner, decision AC). The head is the same on all three:
the name (the character, else the shop's title, else the supplier's) with
the state beside it, and a label with the franchise, the studio, the
scale, the edition size, the supplier's availability and the key, and with
"Review" (what the model's steps left open), "Images" (how many images are
approved) and "Model cost" (the product's model calls and their cost,
which lead to History's `#ai-calls`). On "Prepared data" the head
carries the one main action, which is one of the page's own buttons shown a
second time, and the menu "More" with "Prepare again", "Retry failed
steps", "Finish review", "Mark for review", "Pause" and "Exclude from the
import", or "Release" for a held product: the decisions that were the card
"Decisions" are there now, each the form it was.

For a ready product the main action is the shop's next step (#97): "Push &
activate in <domain>" (or "Complete & activate…", "Activate…") where the
section "Shop" offers it, the one button for the dry run, the push and the
activation, which is its own confirmation; else where the first thing in
the way is settled; else a dry run. With the dry run that follows "Finish
review" by itself, a new product takes two clicks: "Finish review", and
"Push & activate" once the shop was read
([`SHOPIFY.md`](SHOPIFY.md), "The dry run without a click" and "Pushing
from the admin interface").

* **Prepared data** (`/admin/products/:id/preparation`): the open points in
  four groups (excluded, to settle, the model's findings, technical errors),
  each with a hint how it is settled and a link to the field or the section
  that settles it (`#field-franchise`, `#field-character`, `#field-studio`,
  `#shop-entries`, `#images`, `#descriptions`, `#successors`, `#steps`;
  `Admin::ImportsHelper::REASON_SECTIONS`), the accepted ones folded; every
  prepared field with its origin as a word ("Supplier", "Rule", "Model",
  "Person"), with a lock and "Unlock" at a field a person set; one form for the
  product's fields and the three descriptions ("Save & prepare again"),
  which a bar at the foot of the window offers while something is changed,
  a form for what the letters of the variants stand for where a variant
  holds one ("Save lines", `#version-lines`; see "What the letters stand
  for"), and a form per variant; variants with the whole price calculation (from 1000 USD on with the
  field for the shipping and what the supplier's page states about it; see
  "Prices"), the gallery beside them with the outcome
  of each image's review in the shop's order (approved images as pictures,
  any other as a tile with its status), the first two marked "1st in shop"
  and "On hover" with where they come from, a place a person set locked at
  its image with "Hand back" (under the gallery for a product the shop has,
  whose images keep the shop's order), the model's few words on each
  photo and, on a product the shop does not have and with at least two
  approved images, the buttons "First in shop" and "Second (hover)" (see
  "The image order"), the section **Shop** (the link, then a push, an
  activation or a maintenance run of the product once the owner released
  it and the dry runs, then the latest push, what a dry run found in the
  shop and the decisions about it, and the stock, the purchases and the
  discounts as cards of their own; see
  [`SHOPIFY.md`](SHOPIFY.md), "In the admin interface"), and the steps,
  those that succeeded folded. A listing that was never prepared is taken in
  from here.
  Where a successor listing is proposed or was joined, the pages of both
  listings show a panel **A successor listing**: the other product, how its
  old listing is known (a pre-order, gone, shown as discontinued), what the
  rule matched, what the titles say ("The title": the same, they differ
  with the words each says beyond the other, a title does not name the
  character, or not compared yet), the photos' evidence with the pairs of
  photos that agreed
  side by side (approved images only, at the supplier's URLs), the model's
  answer, why the code did not join, and the buttons "The same statue:
  join", "Another statue" or, once joined, "Undo" (see "A successor
  listing"). Of a product taken in for its stock the panel shows the shop's
  own pictures, small, and a choice for each variant of the shop (see "A
  product taken in for its stock"). A proposal that lapsed is one paragraph with the badge
  "lapsed": when and why, that the stock no longer waits for it, and that
  the next preparation of the new listing proposes it again if the two
  listings still fit together; no photos and no buttons (see "When a proposal
  lapses"). Pausing or excluding either listing on its page ends its
  proposal.
* **Supplier data** (`/admin/products/:id`): what the supplier's page
  said, as the feed stores it. First the card "Supplier reading": the
  extraction status, the five times (first picture, with the sentence that
  the supplier states no publication date; first discovered, last seen in the
  catalog, last scraped, content last changed), the three runs of the
  listing ("Re-fetch details", "Re-run parser" on the stored snapshot,
  "Retry image extraction") and what the stored snapshot is. The review of
  the listing ("Mark reviewed", "Flag for review") is the tab's action in
  the head. Then the last error and the extraction warnings, the
  supplier's gallery (every image of the listing at its stored addresses;
  "unverified" on one whose original was not confirmed) beside the
  attributes with their source values, the variants with full price,
  deposit, remaining balance and instalments, and the original source
  values; the breadcrumbs and categories, the description and the raw data
  are folded. The supplier's changes are not listed here: the tab leads to
  History for them (owner, decision AK of #77).
* **History** (owner, decision AJ of #77): one list by time, "Timeline",
  newest first, of what the supplier changed (`product_changes`), what a
  person decided (`import_decisions`) and what the preparation did. A step
  stands in it at the time it last finished; steps that finished one after
  another, with no change and no decision between them, are one entry
  ("image review succeeded · … · copy failed", with a failed step's
  error), and a step that never finished is none. Dry runs and pushes are
  not in it: the section "Shop" lists them. The first thirty entries are
  in sight, older ones folded. Under it "Model work" (`#ai-calls`), always
  open: every model call about the product with tokens and estimated cost,
  the totals being the head's, and never a prompt or an answer. Last, for
  a prepared product and folded: the steps with their reports and the
  review of each image. The tab orders what its action loaded
  (`Admin::HistoryHelper`): the latest 100 changes, 100 decisions and 100
  calls, and it counts nothing.

`/admin/imports` is the overview (#77, PR 3; [`design/README.md`](design/README.md),
"The lists"). Its status bar says what the scheduled run may write (the
mode pill), its last run, when the shop's stock was last
read (or that it never was: a stock not read is unknown, never 0), a warning
for each number of the stock above 0, how many products have a successor
proposed and how many listings are not prepared; and one line where model
work is off or a model budget stops it ("No AI at the moment: …", "The daily
model budget is used up (3.00 USD)."; of a limit of 0 it says "Model work
has no budget: the daily model budget is 0.", as the dashboard says "no
budget": which budget stops it is read once, by
`Admin::DashboardHelper#budget_stopping`, and worded by `#budget_stop` on
both pages), grey where the owner switched model work off or set no budget
and amber where a key is missing or a budget is used up (the tone from
`budget_stopping` too); with model work on and room in both
budgets the page says nothing about it. Two folded parts follow: "Scheduled
run" (its stage, its start date, its last run, the stop and its release,
and how many ready products have a latest dry run that would create the
product, would complete it, is blocked or has nothing to send, each number
a list), open while an administrator's stop is in force; and "Stock in the
shop" with "Read the shop's stock". Then the list: a search, the states as
tabs whose numbers are what a click lists within the other filters, and in
"More filters" the hold (`joined` included), whether a successor is
proposed, whether the letters are not explained in the shop (see "Products
the shop has"), and whether the product is in the shop, what its latest dry run
says, or, of the ready ones the shop does not have, whether they are planned
or wait for you (see [`SHOPIFY.md`](SHOPIFY.md), "In the admin interface"); every
filter that is set is a chip that removes it. The filters, the counts and
the chips come from one reader, `Admin::ImportList`. A row shows the one
reason that is open first (what is missing or undecided before a doubt a
person may accept, never one a person accepted; for a product that failed
or waits without one, the step), with a link to the section of the
product's page that settles it and "+N more"; and where the product stands
in the shop. A joined product links to the product of the shop it went
into.
`/admin/import_runs` lists the scheduled runs as they recorded themselves.
Neither page starts a run or changes the stage. What the model work cost,
today, this month and day by day, is on the dashboard (`/admin#ai`, linked
from that line; [`AI.md`](AI.md), "Budgets"), which also says what the
scheduled run may write now ([`design/README.md`](design/README.md), "The
dashboard"). The list
shows each product's first approved image, small and larger while the
pointer is over it (in the grid of cards larger at once), and a quiet
placeholder for a product without one: an image that is not approved is not
shown there either (see "Images").
`/admin/franchises` is the directory: confirm a proposed franchise, rename
one, or merge a proposal into the franchise it really is, and file a
franchise under one of the shop's categories (see "Franchises"), and say
of each whether it is a main or a side franchise ("Main and side"). Confirming
or merging changes the state of the franchise's products at once; a changed
name reaches their titles with their next preparation, because nothing is
run from there. Where pushes from the admin interface are released,
"Confirm" also asks for the franchise's entry in the shop, in a job, and
the row shows what came of it ([`SHOPIFY.md`](SHOPIFY.md), "A franchise's
entry").
`/admin/description_instructions` holds the instructions the model gets for
the English description: a person words them inside a frame that stays in the
code (texts, numbers, what the text may draw on, further rules, whether the
material is part of the data, whether the model is shown the product's
approved photos), chooses the model of the descriptions and
their translations, takes an earlier text again or goes back to the built-in
one, and sees who did what and when (`AI.md`, "The description prompt").
Saving asks no model and writes no description or translation again; a
description is written with the new text and model the next time one is
written, or when a person runs `copy` again for a product. A description a
person corrected stays as it is.

**The variants' table** offers, for scale, edition and colour, the shop's
entries from the latest reading of its references (a searchable list per
field that shows every entry whatever the field holds, typing filters it
anywhere in the name, case and accents ignored; a plain select without
JavaScript; the shop's edition `Ex` is not offered), names under each value
where it came from, and under each variant's name the supplier's own option
values. A value the variant holds that is not an entry (an older value, or
`Ex`) is offered once more, marked "not an entry of the shop", so that
saving another field keeps it. Text typed and left without a choice takes
the one entry it names (case and accents ignored), and otherwise the value
chosen before.
Saving a changed value that is not an entry is refused with what to do
instead; an entry is stored under its own name ("deluxe" becomes
"Deluxe"); an unchanged value is not checked, so that another field can be
saved. Without a reading there is no list, nothing is refused for it, and the
page says the entries have not been read. **"Read the shop's entries
again"** queues `ShopReferencesJob`: the job, never the request, reads the
shop's references by queries with a client built to read
(`Shopify::ReferenceReading`), then prepares the product (`ProductPreparationJob`),
whatever the reading's outcome. A held product is not prepared. Without
Shopify's settings the button refuses (owner, 2026-12-14).

`/admin/option_words` counts the words of the supplier's options the shop has
no entry for ("Option words without an entry"). `/admin/discounts` lists every
discount a person entered, with what happens next
([`SHOPIFY.md`](SHOPIFY.md), "Discounts").

A run is never executed inside a request. It is queued
(`ProductPreparationJob`, Solid Queue) and obeys the same switches and
budgets as every other run: without `IMPORT_AI_ENABLED` and a key, no click
asks a model. "Run selected steps again" forces steps; a model's answer to an
unchanged question still comes from the result cache.

## Variants

**Edition, colour and scale of a variant are the shop's entries** (owner,
2026-12-14): the shop's references as `Shopify::References` stored them last
(`Imports::ShopValues`: the entries of the types the definitions
`hsmc_meta.edition`, `hsmc_meta.color` and `hsmc_meta.scale` point to). There
is no built-in list and no setting (`IMPORT_EDITIONS` is gone; a value still
set on the app is ignored). The step never reads the shop: a reading of any
age is used, its time is in the step's details (`read_at`), and a new one is
made by a push that needs it or by "Read the shop's entries again". The
shop's edition `Ex` is never proposed nor offered: every "ex" is `Exclusive`
(owner, 2026-12-14), and products the shop has with `Ex` are left as they are.

**The order per option** (owner, 2026-12-21, #101): the supplier's words
first ("die FNC Optionen haben immer Priorität"); where they name no entry of
the shop, the photos ("wenn es bei uns im Shop keinen Eintrag zu dem gibt, was
FNC hat, dann soll schon als next Step kurz verglichen werden. Vielleicht
erkennt man ja Farben oder eben regular/deluxe/bonus/was-auch-immer. Erst im
letzten Step soll dann A/B verwendet werden"); letters last, and then without
a person ("wenn wir nach all den Schritten doch beim simplen A/B/C oder
A/B/Combo angekommen sind, dann nicht mehr warten"). The first line that
applies:

| # | Case | Result | Origin | Waits? |
| --- | --- | --- | --- | --- |
| 1 | The words name an entry for every value: the value itself, "A: Regular", or the description's labelled line | that entry; nothing is compared | `supplier` | no |
| 2 | A compared option whose versions are of strictly increasing scope | `Regular` / `Deluxe` (/ `Exclusive`), whatever the values or the model name | `model` | no |
| 3 | The model reads Regular, Deluxe or Exclusive in a value's words and the scope does not bear it out | nothing written | | yes |
| 4 | Same scope, a letter beside "With LED" / "No LED", and the lighting does not say otherwise | the counterpart | `model` | no |
| 5 | Same scope, every version in a photo and identified, the model sure, an entry of the shop from the photos for every version without a word of its own, all different (checks 18 to 20) | those entries; a worded value keeps its own | `model` | no |
| 6 | Same scope, as 5, and the versions differ in a colour and in nothing else (check 21) | those colours, and `Regular`: a bare letter is no edition | colour `model`, edition `derived` | no |
| 7 | Colours written in the values, or right after the label in the description, that tell the versions apart | those colours | `supplier` / `model` | no |
| 8 | Nothing names a version beyond a letter | letters: the supplier's own, else A, B, C in its order; a set is `Combo` | `supplier` / `derived` | no, also where the photos did not tell |
| 9 | Some versions are named and others are not, after all of this | nothing for the unnamed | | yes |

Colours that are written (7) are looked at before the photos are: where they
tell the versions apart, neither the scope nor a name from the photos is
used.

**Two options that both give an edition** (owner, 2026-12-23, #116: "Kim
Dokja ohne DLC -> Regular A, Yoo Joon ohne DLC -> Regular B, Kim mit dem
BüstenDLC -> exclusive A, Yoo mit BüstenDLC -> exclusive B, combo ohne DLC
-> combo, combo mit DLC -> combo (exclusive)") are put together by code,
before the order above and before anybody is asked (`Imports::VariantPair`).
It applies to a listing with exactly two options that have values to read
(scales aside), one a tier and one a which-one, where every listed variant
has a value in both. The lists are closed; every word has an example in
`spec/services/imports/variant_pair_spec.rb`.

* **The tier option** is worded (every value read by code as `Regular`,
  `Deluxe` or `Exclusive`, at least two, all different) or an extra that is
  there or not: exactly two values, one absent and one present. Nouns:
  `dlc`, `extra`, `bonus`, `add-on` / `addon`. Absent: `no`, `none` or
  `without`, alone, or with a noun and nothing else, before it ("No DLC")
  or after it ("DLC: No", "Bonus: none"), and a noun before "not included".
  Present: a noun first, or `with` and a noun ("With DLC", "Extra … bust",
  "Bonus head"), or `yes`. A negation in any other place is not read as
  either, and neither is a value that offers the extra by itself (`only`,
  `alone`, `separate`, `separately`, `just`: "DLC only", "DLC part alone",
  "DLC purchased separately"), that has a word of its sale or stock (`sold`,
  `out`, `stock`, `order`, `preorder`, `pre`, `available`, `unavailable`,
  `free`, `sale`, `discount`, `early`, `bird`, `purchased`) or of a size
  (`size`, `small`, `large`, `big`, `mini`, `medium`: "Extra large" is no
  extra), or a number or a bracket ("Bonus (early bird)"). A bare "No",
  "None", "Without" or "Yes" counts only where the option's name is a noun
  or the other value names one. Absent is `Regular`, present `Exclusive`,
  whatever their order.
* **The which-one option** is not called `Size`, `Sizes`, `Scale` or
  `Height`, and has at least two values that are no set and at
  most one set. **A set** consists of the words for one (`set`, `combo`,
  `bundle`, `both`), the names and the letters of the other values, what
  joins them (`&`, `+`, `,`, `/`, `×`, `x`, `and`), `of`, `the`, `full` and
  a count that is theirs (`both`, `two`, `2`, `three`, `3`, and "N in 1":
  "2in1", "2 in 1", "3-in-1"), and nothing else; where
  it names other values it names all of them ("Kim Dokja & Yoo Joonghyuk",
  "A+B", "C: Nami & Robin" beside "A: Nami" and "B: Robin", "Set of two",
  "Full set"). "3in1" beside two figures speaks of another number, and is
  a person's.
  A value that joins names or has a word of a set and is no such set
  ("C + LED", "A + Bonus head", "C (18+)", "Deluxe Set", "A+B with DLC",
  two of three figures, names that are no other value) is no further
  figure either: the listing is a person's. So it is with a value that has
  a word for several figures that is no word of a set (`all`, `duo`,
  `trio`, `pair`, `pack`, `double`, `triple`, `twin`, `twins`, `couple`,
  `together`, `team`, `group`, `full`, `complete`, `whole`, `figures`,
  `characters`, `statues`, `pieces`, `pcs`, `everything`, `collection`,
  `ensemble`), that names another value and
  adds to it ("Kim Dokja Bust" beside "Kim Dokja"), that is the same name
  as another, or that says what it comes with or without. No value is one code reads as a written-out
  edition or a colour of the shop, none has a word of a tier or a noun of
  the extra. **A value that is no letter must look like a name**, and what
  does not is a person's by default (second review of #116: a list of
  words that are no name always misses one): every word of it is letters,
  with a full stop, a hyphen or an apostrophe inside or behind them
  ("C.C.", "K-On", "D'Artagnan"); a number passes only where the listing's
  title has the value whole ("Android 18"), a bracket or another sign
  never ("(B) Yoo", "Yoo (Ver. B)", "B_Yoo", "Type B: Yoo", "Kim Dokja
  (Sold out)"); and it has no word of the trade: of the supplier's for a
  kind, a part or a state of a product (`Imports::VariantPair::TRADE`:
  "Statue" / "Bust", "Painted" / "Unpainted kit", "Battle damage", "Head
  A", "Random"), of the sale or of a size (the two lists of the tier
  option), nor a word of three letters or more of the shop's own editions
  and colours ("Naughty Kim" in a shop that has `Naughty`). Bare letters
  that may be sizes ("M" / "L", only S, M and L) are no letters of
  versions, unless the option is called `Figure` or `Character`. Where the
  listing's title names two of the values or more and not another, that
  one may be a word for several of them together that no list has
  ("Completo"), and the listing is a person's. And for
  every value that is no set there is evidence that it
  is one of several: a letter (bare after the filler words, or the
  supplier's label: "A", "Version B", "A: Kim Dokja", "B) Yoo", "C -
  Third"; "C.C." and "D.Va" are names), every word of the value in the
  listing's title, side by side and in its order, or an option called
  `Figure`, `Figures`, `Character` or `Characters`. Letters are stated by
  every value or by none, each another: a letter beside names ("L" beside
  "Light") may be a name, and is a person's to read.
* **Letters**: the supplier's own where the values state them, else A, B,
  C in the supplier's order, a value added later taking the next free one.
  A letter the order would give a value that may state another itself, in
  the wider reading of check 10 ("Type B" first, "B-Yoo", "Mr. X",
  "C.C."), is not given: whether that is the supplier's lettering or part
  of a name is not sure, and the listing is a person's, with that reason
  (a letter a person set for the value is their word, and stands). The
  letters a value may state are one list for this check, for check 10 of
  one option and for the lines of the letters
  (`Imports::VersionLines.letters_in`): the letter of each form the lines
  read ("(B) Yoo", "Yoo (B)", "[B] Yoo", "B_Yoo", "B：Yoo") and every
  capital that stands alone in the value ("Type-B", "Type B: Yoo", "Yoo
  (Ver. B)", "E.T"); the initial of a name ("Monkey D. Luffy") is none
  where the listing's title has the name with it. For one option this
  holds for a letter that is new: what a variant holds stays, and the
  step's input is the same, so that no record becomes due. Nor is a letter
  given against the supplier's description: where a line of it is a letter
  and nothing but the name of a value ("A: Kim Dokja"), and the order
  would give that value another letter, the listing is a person's (the
  description's lines are part of the step's input for two options read
  together).
  The letter belongs to the value: what a variant with the value holds
  fixes it, a name the rule gave and a person's edition alike, where that
  is a tier with a letter or a bare letter ("Regular A" set by hand on one
  variant of a figure gives its other variant `Exclusive A`). Where two
  variants of a value hold different letters, two values the same, or a
  value another than the supplier writes, no letter is given, every
  variant keeps what it has, and `variant_values_missing` says which
  editions disagree and what to do; not where a person set every edition.
* **The names**, each an entry of the latest reading: tier and letter
  (`Regular A`, `Exclusive B`, `Deluxe C`); the set is `Combo` for the
  regular tier and `Exclusive Combo` or `Deluxe Combo` for a richer one, as
  the shop has it (the owner's entry of 2026-12-23), else `Combo
  (Exclusive)` or `Combo (Deluxe)` where the shop has that. Origin
  `derived`; no colour comes from it, and the SKU follows the name's slug
  (`…-regular-a`, `…-exclusive-combo`), with the scale after it where the
  scales differ. Prices stay the supplier's per variant.
* **All variants or none.** Where a name is no entry, nothing is written,
  every variant keeps what it holds, and `variant_values_missing` says so
  per entry: the name, the variants that would get it, and what to do
  ("Create the edition … in Shopify and read the shop's entries again, or
  set the edition of this variant yourself"). A variant whose edition a
  person set, or that is left out for its price, is not asked for.
* **No model**: both options count as settled, nothing is asked and no
  photo is compared, and the step does not wait for the content review.
* **A first proposal.** Not where a listed variant is the shop's or holds
  an edition or a colour the rule did not give it (a person's value, which
  stays on its variant and counts in check 12, and the regular edition a
  variant got because no option gave one, aside), nor while a doubt about a
  variant is open: the listing is then read as before. Where variants
  hold names the rule gave and the two options are not read together any
  more (the supplier added a value nothing shows to be a figure, or a
  third option, or withdrew the figures and left the set; the product is
  in the shop), every variant keeps what it holds, nobody is asked, and a
  variant without an edition is named for a person to set. That is known
  by a tier with a letter that code gave a variant of the product, listed
  or withdrawn, which only the two options together give: a `Combo` beside
  the versions of one option is no sign of it. Letters an earlier run left
  on the variants are not replaced either: `bin/rails
  imports:variant_evidence` counts such listings, and a person sets their
  editions.
* **Stays a person's**, read as before. Where two options each give an
  edition, a sentence says why they were not combined and what to do; so it
  does where the listing waits anyway with a variant that is not a
  person's, and the two were read but for what the variants hold, or the
  which-one option offers figures but for a value that is not read (the
  sentence is never a wait of its own): three options with
  values to read (a colour option included); two tiers; no tier; an extra
  in other than two choices, or two values not read as one with it and one
  without; "With LED" / "No LED" as the extra; a which-one value without
  evidence, one that is an entry of the shop ("Naughty" beside Regular /
  Deluxe), or one of those named above; a variant with a value for one of
  the two only; a variant that is the shop's, or holds an edition or a
  colour from an earlier run. "With DLC" / "No DLC" alone in a listing stay
  the shop's entries they are.

The step `variant_values` (`Imports::Steps::ProposeVariantValues`,
`Imports::VariantProposal`) reads all listed variants of a listing together.
An **option** is one key of the supplier's options; its values are taken in
the supplier's order. In this order:

1. **Code** (`Imports::VariantReading`), per value, after the filler words
   ("ver.", "version", "edition", "colour"): a spelling (`Standard`,
   `Normal` → `Regular`; `EX` → `Exclusive`) whose entry the shop has; else
   an edition of the shop by its exact name (spaces, punctuation and case
   aside); else a colour of the shop by its exact name; else not read. A
   supplier's own letter is noted ("A: Red apple" → `A`), and is filler
   for the rest (owner, 2026-12-21, on #96: "bei 'A: regular' und 'B:
   deluxe' will ich bei uns schon regular/deluxe sehen. Aber wenn da jetzt
   A:Tokomaki, B:Sufolaki ist, dann soll er stattdessen nur A/B
   verwenden"): "A: Regular" is `Regular`, "B. Deluxe ver." `Deluxe`,
   "C) EX" `Exclusive`, "A: Pink" the colour, each the supplier's; "A:
   Tokomaki" and "A: Red apple" are not read. That reading is a first
   proposal: where a variant of the option holds another edition or
   colour (a letter given before, the shop's variant, a person's value),
   the option is read as before and every variant keeps what it holds,
   whenever the step runs; the step's earlier shapes read the values as
   before, so that a deploy makes nothing due but the listings BF asks
   again. **The supplier's wording in
   the description** (#96, BB): where every version of an option of
   versions (below) is labelled with its letter in a line of the
   description ("A: Regular version", "Version B: Deluxe", "C ver.: EX",
   a closed list of forms, each with an example in the spec) whose rest,
   after the filler words, is exactly an edition of the shop, no letter
   and no combination, each version a different one, those are its
   editions, origin `supplier`, and the option is neither asked about nor
   compared; the note `variant_values_proposed` names the lines. A line
   with more words, a version without a line, two alike or a letter worded
   twice apart reads nothing. It is a first proposal, like the comparison:
   an option one of whose variants holds an edition, is the shop's or has
   a person's value is left alone. A value that is
   nothing but a scale is the scale's. Code settles a listing where every
   value is read, each option gives only editions or only colours, and no
   option of versions has a letter among its values none of whose variants
   holds an edition yet (below, "A simpler and a richer version"); then no
   model is asked. A listing without option values, or whose option
   values are nothing but scales, is the `Regular` edition, without a
   reading and without a model.

   **A value every variant has** (a listing with one variant, or an option
   that tells no variant apart) is not taken for the regular edition by
   itself (AGENTS.md, rule 2; the review of 2026-12-14): code takes it where
   it reads it ("EX" is `Exclusive`); otherwise it is part of the one
   question to the model, and a sure answer that it names no edition leaves
   `Regular`, a sure edition is taken. An answer the model was not sure of
   is a gap (`variant_values_missing`): it decides the edition of every
   variant, and nothing else of the listing tells. While model work is off
   the step waits (`ai_disabled`) and writes no edition; without a reading
   of the shop's entries it is a gap. "Exclusive Pre-order Edition" is
   therefore never `Regular` without a sure answer.
2. **A model**, one question per listing, only where a value is open on a
   variant that is not the shop's and has not both edition and colour set
   by a person (`AI.md`, "The variant options"). Text only, except for an
   option that mixes a value naming an edition with one that does not
   ("Regular | Pink"): then the approved photos are shown (`Ai::Photos`);
   and for an option of versions that is compared: then up to ten
   approved photos, spread over the gallery, and the model describes what
   each version contains. **The supplier's description is evidence**
   (owner, 2026-12-21, #96): the lines of the stored description code
   keeps (`Imports::ListingDescription`: no table row, no money amount and
   no currency word beside a number, no label of a price, deposit, month
   of the plan, edition size, scale or release time, no line about a
   price, a cost, a total, a balance, payment, shipping, stock, a quantity,
   an arrival, a deadline or a release beside a time, none of the
   supplier's standing lines; at most 60 lines and 2,500 characters)
   follow the listing, numbered, as data. The model reads a value with a
   line that names it ("A: red dress"), and describes a version from the
   photos and from the lines that name it (`AI.md`, "The variant options").
   `products.description` stays as the supplier wrote it.
3. **Code's checks.** A failed check is a gap (`variant_values_missing`) or
   a doubt (`variant_values_unconfirmed`). Code's own reading of a value
   stands whatever the answer says. Where nothing of the answer is used, the
   open values stay open and no letter is given.

| # | Check | Where it fails |
| --- | --- | --- |
| 1 | The answer is no refusal and names every asked value once and no other. | Gap; nothing of the answer is used. |
| 2 | Every edition and colour is an entry of the shop; the entry's own name is taken. "Ex" counts as `Exclusive`. | Gap, naming the value the shop lacks; nothing of the answer is used. |
| 3 | A combination names at least two other values of the option, none a combination itself. | Gap; nothing of the answer is used. |
| 4 | A letter is never the model's: a single-letter edition counts as none. | Code letters the values itself (9). |
| 5 | The model was sure (`certainty` `high`) of a value that took its edition, its colour or its set from it. | Doubt; the values are written. A value code letters or reads itself has none (#101). |
| 6 | A colour is written: its words stand in the value, or in another value of the option sharing a label with it ("A" in "EX A" and "Regular A (red)"). For the edition value of a mixed option, the approved photos shown, or the title, count as well; a title that names more than one of the shop's colours is no evidence. A line of the supplier's description labelled with the value's letter that states the colour right after the label, filler words aside, and no other colour of the shop counts too ("A: Red dress", "B - Blue version"; not "A: Regular statue on a red base"; "Dark red" is one colour, "red or blue" two; #96, BD). | Doubt; the values are written. For a compared option: the colour is not used, and the note says so, unless the photos bear it out (21). |
| 7 | A colour is used only where every value of the option that is no combination has one, and they are not all the same. | The option gives no colour; the note names the colour not used. |
| 8 | A combination gets the colour `Combo (both)` where the option's colours are used (owner, 2026-12-14), and the edition `Combo` where it has none (an answer `Combo (both)` as edition is `Combo`). Both must be entries of the shop. | Gap. |
| 9 | Editions of an option: all named → those (a lettered entry such as `Regular A` gives way to `Regular` where the colours tell the values apart). None named → no edition where the colours tell the values apart or there is one value; else **letters, by code**: the supplier's own where every value has one and they differ, else `A`, `B`, `C` in the supplier's order. A letter must be an entry. A bare letter beside editions written out ("C" beside "Regular" / "Deluxe") is none, unless its variant holds it (#101, as built). Only bare letters named beside values nothing names ("A" / "Tokomaki") → letters for the option as a whole, each bare letter keeping its own (#101, as built); not where such a value names a colour of the shop, itself ("A" / "Black ver.", "A: Red" / "B") or in its labelled line: that counts as named. Some named and some not → a mixed option (below), else gap. A letter the order would give a value that states another ("B (with LED)" before "A: Foo", "Tokomaki" before "A"; also one that opens or ends its words, "B with LED", "Type B") is not given (#101, as built); a value whose edition a person set takes no letter. | Gap. |
| 10 | A letter, once given, stays while its variant is listed; a new value takes the next letter no variant of the product holds. | – |
| 11 | One edition and one colour per variant; a variant no option gives an edition is `Regular`. | Gap; none for a variant whose value a person set, that the shop has, or that is left out for its price (#116). |
| 12 | Complete and distinct (`Imports::VariantCompleteness`), over the listed variants that are not excluded, a person's values included: each of edition, colour and scale for all or none, no two alike. | Gap. |
| 13 | For a compared option, the description of the versions names every value once and no other, photos and lines of the supplier's description that were shown, as what a version exceeds only other values of the option, and every fact as one of the answers the question allows. | Gap; nothing of the answer is used, and the compared option gets no edition, no letter either. |
| 14 | Every version is told: in at least one photo and identified (`label`, `words`, `description` where a line states it; `remaining` at most once, only of two versions, and only where the other is identified by `label`, `words` or `description`, not merely stated), or stated by the description (17), a stated version's photos the model did not identify counting as none; no scope fact `unclear`, certainty `high`. "Stated" counts only where the question carried the description. | The versions follow the words, with a note: worded ones as worded, unnamed ones and bare letters lettered, without a person (#101); a bare letter beside a worded version waits (gap). |
| 15 | Tiers only where the versions form a strict chain of scope (base, backdrop, further figures, extra parts; lighting never) and the model's `exceeds` states the same order; level only where every scope fact is the same and nothing exceeds anything. | As 14. |
| 16 | `Exclusive` only for the third of exactly three versions, strictly richer than the second. | As 14: "A" / "B" / "C" stay letters. |
| 17 | A version is stated by the supplier's description only where a line the model names was shown and names the version, by its label ("A: …", "Version B", "C ver.: …") or its own words (`ListingDescription#naming`); `identified_by: description` counts only there (owner, 2026-12-21, #96). | The version is not stated: in no photo, it is not told (14); `description` is recorded as `unclear`. |
| 18 | A name from the photos is an entry of the latest reading (never `Ex`), and none of `Regular`, `Deluxe`, `Exclusive`, a single letter, a lettered entry or one that joins entries ("Regular A", "A+B"), `Combo`, `Combo (both)`. A colour from the photos is a colour of the shop and not `Combo (both)` (`Imports::VariantDifference`, 18 to 21; #101). | That name counts as none. |
| 19 | The versions are of the same scope (15), and every one is in a photo and identified there, none told by the description alone. | No name and no colour from the photos is used. |
| 20 | Every version, sets aside, ends with an edition that is no letter: its own where the words gave one, else the name from the photos; all different; `With LED` only for a version the photos show lit, `No LED` only for one they show unlit; no version is said to differ in colour only. | None of the names is used; the note says which and why. |
| 21 | Every version is said to differ in a colour and in nothing else, each has a colour, all different ("Gray" and "Grey" are one), the lighting is the same, no version has a name from the photos or a worded edition, and a colour the words were read with is the same one. | None of the colours is used; the note says which and why. |

**A mixed option** (owner, 2026-12-14: "Version: Regular | Pink",
WeArtDoing's Ruri & Hiyoko): first the value that names an edition gets a
colour, read from the approved photos or the text (Regular → White, Pink →
Pink: both are colours of the regular edition, SKUs `…-white` and `…-pink`);
else the other value is an edition of the shop written out (Pink →
`Deluxe`); else the product waits for a person. Either holds only where the
model was sure and every check passed.

The three examples of the owner, as the specs build them:

| Listing | Option values | Edition / colour / scale | SKUs |
| --- | --- | --- | --- |
| VN Studio Rossi | "A: Red apple", "B: Blue apple" | Regular / Red, Regular / Blue; 1:6 | `vn-studio-rossi-red`, `vn-studio-rossi-blue` |
| Night Wings Studio Yor | "Black pantyhose", "Bareleg" × 1:6, 1:4 | A, A, B, B; no colour | `night-wings-studio-yor-a-1-to-6`, `…-a-1-to-4`, `…-b-1-to-6`, `…-b-1-to-4` |
| BanXiao Studio Phrolova | "Regular A (red)", "Regular B (white)", "EX A", "DX: EX A+Reg B" | Regular / Red, Regular / White, Exclusive / Red, Combo / Combo (both); 1:6 | `banxiao-studio-phrolova-red-regular`, `…-white-regular`, `…-red-exclusive`, `banxiao-studio-phrolova-combo` |

**A simpler and a richer version** (owner, 2026-12-15, #79: Yunyu Studio's
Caleb, "A" / "B (with LED)", one version the character on a simple base,
the other on a large, elaborate base with a background: "a classic case of
Regular / Deluxe / Exclusive"). An **option of versions** has two or three
values that are no set, and at most one set beside them (a value code
reads as the shop's `Combo`, or with "+", "set", "combo", "bundle" or
"both" in it); at least one a letter or a value code does not read ("A:
Tokomaki"; "A: Regular" is read); none worded Regular, Deluxe or Exclusive by the supplier, a
spelling of one or an abbreviation (`DX`, `EX`, `Reg`:
`VariantProposal::SCOPE_ABBREVIATIONS`, a closed list); and not every
value a colour. Four versions without a set are read as before. Where the supplier writes the shop's entries exactly ("No LED" /
"With LED", "Bikini" / "Nude") nothing is compared (the owner's decision
1). Such an option is **compared** while none of its listed variants is the
shop's, has an edition or a colour a person set, or holds an edition or a
model's colour already: after the content review, with its approved photos and the lines of the supplier's
description (`Imports::VariantScope` reads the model's description of the
versions; `AI.md`, "The variant options"). A version no photo shows is
told where a line that names it says what it contains (check 17; owner,
2026-12-21, #96): galleries often show only the richest version. The
verdict covers the values that are no combination, where there are two
or three:

| The photos and the description say | Every value worded ("Without LED" / "With LED") | Letters only ("A" / "B") | A letter beside a worded value ("A" / "B (with LED)") |
| --- | --- | --- | --- |
| Tiers | `Regular` / `Deluxe` (/ `Exclusive`) | the same | the same |
| Same scope, every version shown, entries pass checks 18 to 20 | as worded | the entries | `No LED` / `With LED` as below; otherwise the worded value and the entry for the other |
| Same scope, every version shown, colours pass check 21 | as worded, with the colours the words state | `Regular`, with the colours | not used: an edition is worded |
| Same scope otherwise | as worded | letters | `No LED` / `With LED` where the worded value reads as one of the two; otherwise waits (owner, 2026-12-14) |
| Not told | as worded, with a note | letters, with a note | waits |

An option that ends with letters holds without a person (owner, 2026-12-21,
#101). **A failure is no such case**: after a refusal, an error, a timeout, a
cut-off answer, a photo that could not be fetched for the question, or an
answer that fails a structural check (1, 2, 3, 13), nothing is written and no
letter is given. Nor is a listing one of whose photos the content review
left to a person, whatever its reason (it could not be fetched or read, got
no verdict, or may show what the rules exclude), while nobody has decided
about it: where the other photos do not tell the versions apart, the option
waits, since the version may be shown in that photo. A photo approved later
has the versions compared, and once the last such photo is decided, left out
included, the step is due and the listing waits for it no longer.

Where the colours tell the values apart ("A: Red apple" / "B: Blue
apple"), the colours carry and the verdict is not used. So they do for
bare letters (#96, BD): "A" / "B" whose colours the description writes
("A: Red dress", "B: Blue dress") are `Regular` / `Red` and `Regular` /
`Blue`, SKUs as Rossi's, the bare letter no edition; a letter a variant
holds stays, and so do the letters where a colour is not written so
(later in the line: "A: Regular statue on a red base") and the photos do
not bear it out (check 21; #101): the colour is then not used, and the note
says so. **A model's
Regular, Deluxe or Exclusive is a claim, not the supplier's word** (review
of #79): where the model reads the words of a compared option ("Collector",
"Fan") as one of the three, it stands only where the photos show tiers and
give that value the same edition; where they show versions of the same
scope, tiers in another order, or do not tell, the option waits for a
person and no edition is written for it. The supplier's own words and
abbreviations ("Reg" / "DX") are not compared and stand. Regular/Deluxe wins over a
feature the words name, and over an entry the photos name (#101): "With LED" is not written, stays visible as the
supplier's option in the variant's row ("Version: B (with LED)"), and the note
says it was not used. The names are the shop's entries, looked up before
they are used; all of them or none ("the shop has no edition `Deluxe`" is
a gap, and nothing is written for the option).

| Listing | Option values | What the photos show | Editions |
| --- | --- | --- | --- |
| Yunyu Studio Caleb | "A", "B (with LED)" | A on a plain base; B on a scenic base with a backdrop, lit, containing A | `Regular`, `Deluxe` (`…-regular`, `…-deluxe`) |
| the same, the same base | "A", "B (with LED)" | the same statue, B lit | `No LED`, `With LED` |
| "A" / "B" | "A", "B" | tiers / level / not told | `Regular`, `Deluxe` / `A`, `B` / `A`, `B` with a note |
| "A" / "B", the same contents | "A", "B" | the model names `Naughty` and `Bikini`, both entries of the shop / the same statue in red and in blue | `Naughty`, `Bikini` / `Regular` in `Red` and in `Blue` |
| three versions | "A", "B", "C" | a plain base; a scenic base; a scenic base, a backdrop and a further figure | `Regular`, `Deluxe`, `Exclusive`; a third that adds only lighting: `A`, `B`, `C` |

While model work is off the step waits (`ai_disabled`) and gives such an
option no edition and no letter; a review that left no approved photo
means no comparison, and the option is read as before. **The comparison is
a first proposal**: once a variant of the option holds an edition, the
option is not compared again, and the editions it holds are kept on later
runs, like a letter (the regular edition a variant got because the option
gave none aside). A later run reads the words again, so a doubt about a
value the model gave stays a doubt, but does not move them.

**What a variant holds is never dropped for a letter** (#101, as built).
A model's colours the variants hold stay, with their origin, and `Regular`
beside them, for every option they are the colours of: the listing's only
option, or of several the one whose values tell the colours apart (another
option's colours stay on their variants, and no bare letter replaces a
`Regular` beside them). An option with a model's colour, or with one a person
set, is not compared again; what is left of it when the supplier takes a
version away or replaces it keeps its colour. Only colours a run gives every
value, all different and written in the listing, take their place. A letter
held beside a colour stays, and no bare letter comes back beside colours.
Where the variants with one value hold two colours, each keeps its own, and
that is a doubt a person accepts or corrects. A colour or an edition the
supplier's words gave is read anew from the words: where they change, it
changes. An option that is not one of versions keeps an edition the model
named where a later run would give a letter or nothing; another entry the run
names takes its place.

**What a person set is theirs.** A locked value stays on its variant. It is
not given to a scale the supplier adds with the same value later, colour and
edition alike: that variant waits. A value a person unlocked goes back to the
automatic preparation; where the option is not compared again, because
another version holds a value, the variant waits for a person.

**What a person set ends the wait** (#116). What the options read is not
asked for where a variant's value is not theirs to give: two options that
each give an edition, or each a colour, are no gap for a variant whose
edition, or colour, a person set, that the shop has, or that is left out for
its price (until it returns); and more values than one question takes are no
gap once every variant with such a value has its edition from a person. Where
every variant that is offered has its edition from a person or is the shop's
and check 12 finds nothing among them, no gap is left at all, also none about
an entry the shop lacks or an answer that could not be used; a doubt stays. Check
12 then counts what the variants end up with (`Imports::VariantCompleteness`).
The variants' gap also goes **with the decision**, before the run it queues
(`Imports::State`): where the step has not read the variants as they are now
(its record is of another input), every variant that is offered (not
withdrawn, not left out) is the shop's or has its edition from a person, check
12 finds nothing among them, and the step's record notes no open doubt. No
step runs for it and nobody is asked. From the run on the step's record
stands, whatever it says; where code cannot say so at the decision (a variant
left without a person's edition, two alike, a doubt), the reason stays until
the run. The product is `ready` with the decision only where nothing else
waits: variants that had no edition have no SKU either, and that reason
(`sku_not_unique`, `sku_incomplete`) is the step `identity`'s, which the
queued run writes.

**A doubt that is open stays open** for what the run does not say again ("The
colour Red of "A" was in doubt, and this run did not confirm it.") or says no
surer than before: also after a run that was blocked, failed, ended with a gap
or skipped the step because the listing or its prices were out for a while.
The step's record names the variants it is about (`doubted` in the details).
A variant that is left out for its price, or withdrawn, is not named to a
person; its doubt is raised when it returns. A doubt a person accepted does
not come back.

**A model's `Regular`, `Deluxe` or `Exclusive` that no photo bore out** is not
used for a version of an option that is not compared (any more) either: the
value keeps the edition it holds, and one that holds none waits until a person
sets that very value. What they set for another version proves nothing.

A version the supplier adds later is proposed alone: the next letter beside
letters; beside colours the regular edition with its own colour, and without
one it waits for a person while the others keep what they hold; beside
written-out editions it waits for a person, also where it is a bare letter of
the shop ("C" beside `Regular` and `Deluxe`): a person sets it, that letter
included. A bare letter a variant holds already stays. A version that is left
out for its price takes its letter all the same, so that the others do not
move when it returns. Existing proposals made before this rule
(Caleb's "A" / "With LED" among them) stay as they are; a person corrects
them in the variants' table (the owner's decision 3).

**Origins and locks.** Everything is written through `PreparedFields#prepare`:
edition and colour `supplier` where the value is the entry's name (also
after a supplier's letter), the supplier's letter or the supplier's
wording in the description (#96, BB), `model` where the model named it or the edition rests on
the photos or on what the model described from the supplier's description
(`Regular`, `Deluxe`, `Exclusive`, `No LED` given as a counterpart, and an
entry or a colour the photos name, #101; `Regular` beside such a colour is
`derived`;
#96 changes no origin, and `IMPORT_AUTOMATION_MODEL_VARIANTS` keeps its
meaning), `derived` for `Regular`, a letter in the supplier's order,
`Combo` and `Combo (both)`, and a name two options give together (#116);
the name `derived` (edition / colour / scale; the supplier's name where
neither edition nor colour is known). A value a person set is kept, and the
checks count it. **A variant the shop has is left alone**, nil included.

**What becomes due.** The step's input is the supplier's options (ordered by
name, so the cache key does not move with `jsonb`), the prepared variants,
a person's values and the rule's version (`VariantProposal::VERSION`,
`2026-12-23.2`); for a listing with values to read also the title, the
shop's lists and, for a mixed option, the approved photos; for a listing
with an option of versions the photos a comparison is shown, whether the
content review succeeded and whether a photo waits for a person's decision,
whether or not its variants hold editions; and
the lines of the supplier's description, as code cut them, where they are
read (a listing a model is asked about by its words, or with an option of
versions that has an open value) and one is left. Not the stored
description (a new price in the payment plan or a new shipping table makes
nothing due; a changed line about the product does), the reading's time,
the prompt, the model, the letters given before or the editions an option
of versions holds. A reading with the same entries makes
nothing due; a new entry makes the listings with option values due, and
asks the model again for those it was asked about. A record taken in the
shape of 2026-12-14 (rule `2026-12-14.1`, before the photos were compared)
holds while what it read is the same (`alternate_fingerprints`): the deploy
of #79 made nothing due and asked no model again. So does a record taken
in the shape of 2026-12-15 (rule `2026-12-15.1`, before the description
was evidence, #96), with one exception (owner's basis of 2026-12-21, BF): a
product not in the shop that waits for a person because of its variants
(an open `variant_values_missing`, or a `variant_values_unconfirmed` nobody
accepted) and whose description is read and leaves a line is asked once
more, with the description; its new record holds the present digest, so
nothing loops. A record taken in the shape of 2026-12-21 (rule
`2026-12-21.1`, before the photos could name an entry, #101) holds too, with
one exception (as built): a product not in the shop with such an open reason
that has an option of versions none of whose variants holds a value
(`VariantProposal#pending_options`) is asked once more, with the present
question, whatever gap left it waiting; `bin/rails imports:variant_evidence`
counts them without a model. A listing that waits with letters and a doubt, or
with a model's colours and a doubt (`Regular` / `Red`, `Regular` / `Blue`), is
not asked again: a person accepts or corrects it. A record taken in the
shape of 2026-12-23 (rule `2026-12-23.1`, before two options were put
together, #116; each option read by itself) holds too, also for a listing
#101 asked once and that still waits, with one exception, by code and
without a model (`ProposeVariantValues#read_again`): a product not in the
shop that waits for a person because of its variants and whose two options
are now put together is read once more, and so is one whose record reports
the variants' gap although a person set the edition of every variant (the
gap of two options did not end for them before); `bin/rails
imports:variant_evidence` counts both. A product in the shop is
never asked (a variant the shop has is not open), and a proposal that holds
stays: no letter and no edition moves. Where what it read
changes, or a person runs the step again, the step runs with the present
rule.

Colour is an option of its own, never a part of the edition.

**Scale** (`ReadVariants`). The variant's own scale, else the one scale the
option values state (a value with exactly one 1:N scale among other words,
"1:4 Deluxe", gives it, and the rest is read further), else the listing's if
it states exactly one. A scale of the shop that is not 1:N (`POP`, `S`,
`S plus`, `S minus`) is taken from an option value only where the value is
exactly that entry's name (owner, 2026-12-14); never from a model. **A scale nobody states is not estimated** (owner, 2026-12-09): the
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

### Option words without an entry

The page "Option words" (`/admin/option_words`, linked from Products; #99)
counts the words of the supplier's options that are no edition and no colour
of the shop (owner, 2026-12-21: "Vielleicht können wir irgendwie mitzählen,
wieviele solche neue Optionen auftauchen und dann die Shopwerte bei Bedarf
anpassen"), so that the owner can add an edition in Shopify where it pays
off. `Admin::OptionWords` is its one reader. It reads the database only,
proposes no entry and changes nothing.

* **What counts.** The option values of the listing each prepared product is
  read from, excluded products aside. They are read afresh with
  `Imports::VariantProposal` and `Imports::VariantReading`, as the step reads
  a listing whose variants hold nothing yet. What a variant holds therefore
  plays no part, and the steps' records are not needed.
* **A word** is the value without the scale, the filler words and the
  supplier's letter (`VariantReading.word`), grouped by its key
  (`Shopify::References.key`): "Anime ver.", "anime version" and "A: Anime"
  are one. It counts once per listing. The page keeps a word whole that the
  step's reading takes apart ("X-Mas", "Full-color").
* **Not counted**: what code reads as an edition or a colour; bare letters
  and numbers; the supplier's short words for Regular, Deluxe and Exclusive
  (`VariantProposal::SCOPE_ABBREVIATIONS`: with an entry "DX" a listing would
  get that in place of `Deluxe`); a value that names a set of the others (the
  words of `VariantProposal::SET`, or letters, or other values of the option,
  joined, "A & B", "A/B"; the shop's `Combo` is for it); and a listing whose
  two options are read together (#116). A word the shop has as a colour is
  read as that colour and so never listed.
* **The lists.** Words at least two listings use come first, the most used at
  the top; the words of one listing are behind the second tab, 50 a page.
  Beside each word: how many of its listings the shop does not have, how the
  supplier writes it, the editions its variants have now, whoever gave them,
  and the three listings the import took in last.

**After the owner added an entry** and the entries were read again (the button
on a product's page, or a push or scheduled run that needed a new reading),
the names of the shop's lists have changed, and they are part of the input of
the step `variant_values`: every prepared listing with an option value to read
is due once. Where the scheduled run is switched on, it takes them up within
its limit, the least recently worked on first; where it is off, nothing is
prepared again by itself. "Prepare again" on a product's page takes one at
once in both cases. What a listing gets then:

| The listing | What it gets |
| --- | --- |
| Every word of the option is an entry now ("Anime ver." / "Realistic ver.", "Regular" / "Anime") | the entries, by code, also in place of letters or of a model's edition; its SKUs follow |
| Only one of its words is an entry ("Anime ver." / "Bareleg") | the one edition for its word, also where it had letters; the other word is left to the model, which may choose an edition the shop has, and otherwise the listing waits for a person (`variant_values_missing`): add all words of a listing |
| The supplier lettered the values ("A: Anime") | the entries where its variants hold nothing yet; letters they hold stay |
| A variant of the shop, or an edition a person set | nothing changes |

Listings code does not settle are asked about again, because the question
carries the shop's lists: a small cost of model work once per change of the
lists, within the budgets. That was so before this page.

### What the letters stand for

A customer who reads "A" or "Regular B" in the shop does not know which
figure that is. The owner, 2026-12-23 (#117): "Ja, bitte bei A/B/C immer in der
Beschreibung dazu schreiben, um wen es sich handelt". Part 1 of #117 writes
those lines by code from the supplier's own words, part 3 gives them their
languages (below), and part 2 asks the photos where those words are silent
("The photos as a source"); the products the shop has are a later part.

**Where a line lives.** Table `prepared_version_lines`, one row per product
and label. A label is a letter an active variant's edition is or ends with
("A", "Regular B"), "Combo" where a variant holds a set beside letters, or
"Exclusive" where a letter or the set stands with that tier ("Exclusive A",
"Exclusive Combo"; below, "What an "Exclusive" adds").
The lines are no part of the product's `copy` or `translations`: the
description a model wrote and a person edits stays as it is. The one
English line a model words is the checked phrase from the photos.
`PreparedProduct#version_lines_for(language)` is the one reader: the lines
of the labels the active variants hold now, in their order (the letters,
the set, "Exclusive"). A row whose letter no variant holds any more stays in
the table and is not shown or sent.

**A wrong line is worse than none.** Wherever something is in doubt there
is no line, and the note says which letter lacks one.

**Where a line is from** (`Imports::VersionLines`, pure code, no model), in
this order, per letter:

1. **The supplier's option value** (`option`). The one option of the
   listing in which every lettered variant has its own value: the value
   without its letter, the scale and the filler words ("A: Tokomaki" is
   "Tokomaki", "Tokomaki (A)" too, "Version B - Red dress" is "Red dress").
   The letter a value states is read in every form the spec has an example
   of (`VersionLines::FORMS`): the label forms of a description's line
   ("A: …", "A - …", "A) …", "Version A - …"), before a filler word ("A
   version with LED"), with brackets ("A (with LED)", "Tokomaki (A)",
   "(A) Tokomaki", "【A】Tokomaki"), with a wide colon or an underscore
   ("A：Tokomaki", "A_Tokomaki"), and as a capital letter alone before or
   behind the words ("A with LED", "Tokomaki A", "Type A"). A value that
   states another letter than the variant holds gives nothing, in any of
   these forms: nothing says which of the two the words belong to. Nor
   does a value with a capital that stands alone in a form that is not
   read ("Yoo (Ver. B)", "Type B: Yoo", "Type-B"; #116): nothing says
   whose letter it is, and the line would repeat it ("A: Yoo ( B)"). The
   initial of a name ("Monkey D. Luffy") is no such capital. The
   price of the last form: a name that ends in a capital letter alone
   ("Mr. X") states that letter and gives no line for another.
2. **A labelled line of the supplier's description** (`description`): a
   line of the description as code cuts it (`Imports::ListingDescription`)
   that begins with the letter as its label ("A: Girl in the red kimono"),
   only where the option value itself states that letter, only where
   exactly one such text exists, and not where the labelled lines run on
   past the letters the listing knows: a letter no variant holds and no
   value of the listing states (a version the import leaves out is
   known), with every letter from A up to it labelled too. "A) Figure
   body / B) Base / C) Effect parts" beside the versions A and B lists
   parts, not versions, and gives nothing. A stray label is no such list
   ("P.S. …", "H: 45cm"). The letter of a figure of a tier ("Regular A",
   "Exclusive A"; #116) gets no line that has a word for a tier ("A:
   Regular version"): the description labels its lines for the other
   option with the same letters.
3. **The photos** (`photos`), below, for a product the shop does not have.
4. Otherwise there is no line. The step notes `version_lines_missing` with
   the letters, and nothing waits (owner, 2026-12-23: a hint, so that a
   person can add the text).

Two letters whose words are the same, case aside, are not told apart by
them: neither gets a line.

A set's line is built from the letters (`letters`): "Combo: A and B".
Where its value names letters ("A+B", "Combo (A+B)", "Bundle: A and B"),
those are its members: at least two, none twice, and each one a letter an
active variant holds; a set that names a letter that is not on offer
("A+C" where C is left out) has no line. Where its value is nothing but a
set word (`VersionLines::BARE_SET`: "Combo", "Combo set", "Set", "Full
set", "Both", "Bundle"), the members are the two letters, only where
there are exactly two and the listing offers no other value of that
option, a version the import leaves out included. Any other value
("A+Bonus", "B+Deluxe", "Set of 3", "A+B+C" with C left out) names
something code does not know: no line. One set more is known (#116):
where two options of the listing are a tier and a which-one
(`Imports::VariantPair`, read from the supplier's variants, the listing's
title and the shop's entries) and the which-one option tells the letters
apart, the value that rule reads as the set of all the other values is
the set of every letter, however the supplier words it ("Kim Dokja & Yoo
Joonghyuk", "Set of two"), only where every other value the option offers
has a letter. The set of a richer tier ("Exclusive Combo", "Deluxe
Combo") is a set like "Combo", under the same label: one line for both.
The word between the letters is
each language's own ("and", "und", "et"); every other line is the
supplier's words, in the other languages as "The languages of a line" says.

**What an "Exclusive" adds** (owner, 2026-12-23, #117 on question 1 of
#116: yes, for example "Exclusive: Extra Kim Dokja Bust"). Where two
options are put together (#116) and one of them is an extra that is there
or not, the edition `Exclusive A` tells a customer nothing about the extra.
One line under the label "Exclusive", after the letters and the set, says
the supplier's own words for it: the value of that option with the extra,
without the filler words, whole. It holds for every `Exclusive` of the
product, its set included; the edition's name stays as it is. By code
(`VersionLines#extra`), and only where

* the listing's two options are read together now (`Imports::VariantPair`)
  and the tier option is an extra: where the supplier words Regular and EX
  itself, where it offers a second extra (the rule then reads no pair; the
  editions stay) and for one option alone there is no such line;
* at least one `Exclusive` of the product is the one that rule gave
  (origin `derived`): where a person set every edition, they write the
  line where they want one;
* every variant with an edition of that tier ("Exclusive", "Exclusive C",
  "Exclusive Combo", "Combo (Exclusive)") is one with the extra: a person
  who put `Exclusive` on another variant means something else by it. A
  variant with the extra that a person gave another edition ("Deluxe B")
  changes nothing: what the others add is as true as before;
* the words surely name a thing (`VersionLines#names_extra?`): they end
  with a word of the closed list `THINGS` (bust, head, body, face, hand,
  sword, cape, mask, base, light, print, …), no word of the trade stands
  anywhere in them (`TRADE_TALK`: fee, charge, usd, dollars, worth, tba,
  soon, while, supplies, for, first, orders, purchase, contact, please,
  read, see, pictures, random, …), none for a tier ("Bonus deluxe bust"),
  and no letter of another script, which code does not read. Each word of both lists has its example in the spec. So "Extra
  Kim Dokja Bust" and "Bonus head and sword" are lines; "Yes", "With DLC",
  "Extra fee", "Extra bust fifty usd", "Bonus TBA", "Extra set" and "Bonus
  content pack" are none. The option's name is not asked, and the checks
  below hold as for every line.

Rather no line than a wrong one: a thing the list lacks costs a line, never
a wrong one. Where the first three hold and the words name no such thing,
the step notes `version_lines_missing` with the supplier's words, so that a
person can write the line; nothing waits. Where one of the first three fails
there is no note either: the `Exclusive` is not known to be that extra's. The
panel offers the field all the same. The words are part of the step's input
(`extra`), so that a changed word, a second extra or a person's edition
makes the step due and the line follows; a person's line is kept like every
other.

**The checks** (`VersionLines#passes?`). A text is a line only where

* it has at most 80 characters;
* it says something: a word of two letters is left once the words that
  say nothing alone are gone (`EMPTY`: yes, no, none, n/a, type, style,
  option, model, variant, choice, kind, with, without, and, or, the,
  only). "No", "Type" and "Type A" are no lines; "Dr. No" and "With LED"
  are;
* it is not the rest of a sentence about another letter and announces
  nothing (`OPEN`): "Version A and B share the same head" would leave
  "and B share the same head", "Version A: includes:" would leave
  "includes:";
* it says nothing about the shop, the sale or the listing (`NO_VERSION`,
  closed lists matched whole, each with an example in the spec): a
  pre-order, "buy now", "order now", "add to cart", "in stock", "out of
  stock", "on sale", "for sale", "sale", "discount", "coupon", "free
  gift", "early bird", "limited", and "shop", "store", "web", "online",
  "event" or "convention exclusive"; a web address; a number of pieces
  ("100pcs", "x 300", "1 of 500"); a scale ("1/6", "1:4"); and the name or
  the slug of the listing's supplier as a whole word, read from its row
  (the import layer has no list of suppliers). "Bonus", "exclusive" and
  "order" alone are in no list: "Bonus head" and "Order of the Phoenix"
  are lines;
* it passes the cut of the description (`ListingDescription#cut?`): no
  money amount (`Ai::MoneyAmounts`), no currency word beside a number, no
  word of price, payment, shipping, stock, deposit or the other closed
  lists, none of the supplier's standing lines.

A text that fails is not shortened or reworded: it is no line, and the
next source is asked. `Ai::ContentRules` is the wording of the image
review for a model and has nothing code can hold a text against; what a
description is checked for by code is `Ai::MoneyAmounts`, which the cut
applies. A person's line is checked for its length only, as a person's
description is.

**The photos as a source** (owner, 2026-12-23: only where the model was
sure, marked as the model's, open to a person's change; #117, the plan's part
2). Where the words above leave a letter open, the step asks a model one
question about the approved photos: what a customer sees of each version and
of no other. The question, the six checks of code and the cost are in
[`AI.md`](AI.md), "What the photos say of a letter".

* **All or none.** The phrases are used where every check holds for every
  version of the option. They then fill the open letters alone: a letter the
  supplier names keeps its words, and a person's line stays. Where a phrase
  has the words another letter has already, from the supplier or a person,
  none is used.
* **Marked.** Source `photos`, origin `model` (the mark "Model" on the page),
  with the hashes of the photos; the page shows the numbers they have in the
  gallery now, and none of a photo that is not approved any more. A person changes or
  empties the line like every other; unlocked, the phrase comes back without
  a question.
* **When it is asked:** the shop does not have the product; one option tells
  two to six letters apart; one of them has no line and no person's; no value
  states another letter than its variant holds (a photo labelled "A" would
  show what the shop calls B); and no open letter has a labelled line in the
  description that gave no line (two texts for "A", or one that may not
  stand), which the photos could contradict: the note says so, and a line
  the photos gave before goes. It is asked after the content review, and not
  while a photo waits for a person's decision, which the note says; once that
  is decided, the step is due.
* **Once.** The record keeps what became of the answer (`details.photos`)
  with a digest of what was asked: the title, the listing's character, the
  versions, the lines of the description, the photos. Only a change of these
  asks again. An answer that does not hold is a note
  (`version_lines_missing`, with the reason), and nothing waits.
* **What waits:** a new product whose question cannot be asked yet, because
  model work is off, the day's or the month's budget is used up, or the
  content review is not done. It is `waiting` and not created, as for its
  description. Where the product's own budget is used up
  (`AI_MAX_COST_PER_PRODUCT_USD`), the step does not wait: the letter gets the
  note, and the next run of the step for another reason asks. An error of the
  provider fails the step, which is tried again up to
  `IMPORT_STEP_MAX_ATTEMPTS` times.
* **The scheduled run** does not create a product with such a line while
  `IMPORT_AUTOMATION_MODEL_VARIANTS` is off (`version_lines_from_model`); a
  person's push does.
* **A product of the shop** is asked about only where a person presses "Ask
  the photos" on its page, once (see "Products the shop has"), and waits for
  nothing. One that came into the shop with lines from the photos keeps them,
  and its record holds, while the letters are on the same values of the same
  listing.

**The languages of a line** (#117, the plan's part 3). The labels ("A",
"Combo", "Exclusive") are the same in every language, and code joins the
letters of a set. For the rest:

* **A name stays as it is.** A line is a name (`Imports::LineNames`) where
  it is the whole name of a prepared character or the franchise ("Kim
  Dokja"), or where all its words stand in the listing's title, the
  prepared character or the franchise's names and none of them is a word
  that is no name: the lists #116 has for what is no figure ("statue",
  "bonus", "without", "large", "set", …), the words for a tier, and the
  words of the shop's editions and colours. "Red Dress" and "with LED" are
  no names though the title has them. In doubt a line is no name: it is
  asked about, and the translation is told to keep names.
* **Any other line is translated with the description**, in the same call
  (step `translation`, [`AI.md`](AI.md), "The lines of the versions"):
  "with LED" gives "mit LED" and "avec LED", "Extra Kim Dokja Bust" gives
  "Zusätzliche Kim-Dokja-Büste" and "Buste supplémentaire de Kim Dokja".
* **Code checks each language**, all of its lines or none of them. The
  model answers under each line's label: every label that was sent once and
  no other. No line is without a letter or over 80 characters, no two are alike whose
  English lines are not, none has a money amount (`Ai::MoneyAmounts`) or a
  currency word beside a number, each has the numbers of its English line in
  the same digits, no fewer and no others, and none is the English line
  itself where that has a word only English has ("with", "without", "and"):
  "with cape" is no German, "Diorama" may be. Whether an answer is in the
  right language is checked no further.
* **A name has to be in the translation where it surely stands as one**
  (`LineNames#kept?`): a whole name of a character or the franchise, with
  the capitals it has, of several words, or of one word behind the first
  word of a line whose other words are written small. Not a name with a
  word any line may have (a colour or an edition of the shop, a word of the
  trade, a number, "piece"). "Extra Kim Dokja Bust" has to keep its name;
  "one piece swimsuit", "Red dress" and "Angel wings" may be translated
  whatever the franchise and the character are called. In doubt nothing is
  asked of the translation. The other way round a line all of whose words
  stand in the title counts as a name and stays English ("Summer Beach"),
  and a person writes its translation where they want one.
* **A language whose lines did not pass** keeps for each line the
  translation it has of that very line, and the English words for the rest.
  `translation_incomplete` says which, one reason per language, quoting the
  lines. It is read anew with every state (`Imports::State`), not written
  once: a person who wrote every line it names ends it at once, without a
  run or a question, and an accepted one covers these lines in these words
  and is raised again for others.
* **The lines cost the description nothing.** What became of the
  description's own translation is kept beside the lines (the record's
  `details.description`, with the digest of its words): where only a line
  is another, the description's translation stays as it is, with the
  finding it had, and only the lines are taken from the answer. Where the
  first answer with lines is refused, or lacks a part of the description in
  a language, the description is asked for once more without them, as for a
  product that has none; usable lines of the first answer stay.
* **A translation is of one English line**, which it keeps (`of`). Once the
  line is another, the translation is not shown: the English line stands
  until the step has run, never the words for the old one.
* **A person's line in a language** is locked alone, by label and language.
  It stays through every run. Where the English line changed since, it is
  kept, not sent, and noted (`version_lines_outdated`), until the person
  says it still fits, changes it or unlocks it. An emptied one is a
  person's too: that language has the English words. A person's English
  line is translated like the supplier's, and where a person locked the
  description's translations, only the lines are taken from the answer.
  Where every open line is a person's and the description is settled,
  nobody is asked, also with model work off.

**Which products this asks a model about again.** One question each, for
both languages, by the model of the description and within its budget: a
product the shop does not have, with a description, a variant with a letter,
and a line in use that is no name and no set's. The lines are part of the
step's input only there; for every other product the input is what it was,
digit for digit, and its record holds. `bin/rails imports:version_lines`
counts these products before anything is asked.

**What waits for it, and what does not.** The lines are sent with the write
that creates a product, and with nothing else. So such a new product waits:
while model work is off or a budget is used up it is `waiting` and not
created, until the step has run, or a person has written every open line of a
description that is translated already. A product of the shop never waits for
a line: it is asked about its description alone, as before there were lines;
the record it came into the shop with holds whatever becomes of its lines; no
line is among its reasons; and its state, its pushes, its activation and its
maintenance run are what they were
(`spec/services/imports/version_lines_deploy_spec.rb`). A
product of the shop that has no description there gets the prepared one from
a person's push with the lines as they stand: translated where they were
before, else in English.

**The step** `version_lines` runs after `variant_values`, needs a model and
images only for the photos (above), and writes the rows through
`PreparedFields`: the origin `supplier` for the supplier's words, `model` for
the photos', `derived` for a set's line. Its input
names the rule's version, the lettered variants with the keys of their
listing's variants and their option values, every value the listing offers
of the option that tells the letters apart, the labelled lines of the
description with the letters they carry, the lines a person locked with
the variants their label was on, and those a person locked in another
language with the English line each is of, so that a changed letter, value or
line makes it due and nothing else does. A line whose source is gone is
emptied; a line a person locked is left alone entirely. It reports no
reason and excludes nothing.

**A person's line belongs to the variants its letter was on.** The
decision keeps, with the line, the keys of the listing's variants its
label is on (`details.held_by`). Once the label is on other variants (the
editions were swapped, a second variant got the letter, one lost it), the
words may be another version's: the line stays in its row, locked and
unchanged, is not shown by `version_lines_for` and so not sent, and the
step notes `version_lines_outdated` with its label. Nothing waits. It is
sent again once the person confirms it (the mark "Still right for A" of
the panel, or the same text given again to the decision), changes it, or
the editions are back. Nothing of a person's is deleted by the move.
"Unlock" hands the line back to the preparation, and such a line's words
go with the lock: unlocked, nothing would keep them from being sent for
the other version until the step has run.

**In the shop's description.** `Imports::DescriptionHtml.render` puts the
lines after the features, as a list under a heading of the language
("Versions", "Versionen", "Versions"), each line as "A: Tokomaki", escaped
like every other text. `Shopify::ProductPlan` hands them to the description
and to each translation, so they reach a new product with the write that
creates it, a person's or the scheduled run's alike, and they are part of
the plan's digest: a dry run older than a changed line is no basis for a
write. A product the shop has keeps the description it has there: the
completion adds a description only where the shop has none (then the
prepared one, with its lines, on a person's push). To a text of the shop's
the lines are added only after a person released them (below).

**Products the shop has** (owner, 2026-12-23, #117: "the app shows the
finished text per product, and a person releases it. Nothing in the shop
changes by itself."; the rest as built). The panel shows, per language,
exactly the heading and the lines that would be added.

1. **"Release these lines"** (`release_version_lines`) writes the word down:
   who, when, the shop's product and the lines themselves
   (`prepared_products.version_lines_release`). The form carries a digest of
   what the page showed; other lines by now are not released. The shop is
   read next, by queries, where a dry run can be made.
2. **The dry run** lists the whole text of every language as it would be, the
   shop's own in front. The page that confirms the write shows it unfolded.
3. **The confirmed push** writes that text, or nothing
   ([`SHOPIFY.md`](SHOPIFY.md), "The lines of the letters in a description
   the shop has").

A release is of a text (`Imports::VersionLineRelease`): once a line, a line
in one language or the linked product is another, it holds no longer, and the
page asks for a new one. It cannot be given while a letter has no line, the
step has not written them, the product is on hold (`stock_only` too), or a
line that is words has no German or French one: the app translates no line of
a product the shop has, so a person writes it. "Take the release back"
(`withdraw_version_lines`) ends it; what the shop has by then stays there.
A release allows one addition per language, and keeps what became of it
beside the lines: the panel says whether the shop has them, or why a push does
not add them. The scheduled run, the maintenance run and the task
`shopify:push` write none of this, and a product nobody released is not even asked for its
description.

*The photos of such a product* are asked about only by the button "Ask the
photos" (`ask_version_photos`), which is offered for an open letter with
approved photos that were not asked for it yet, while model work is on. It is
one question to a model, within the budgets, and costs money; the button says
so. The next run of the step asks and empties the wish
(`version_photos_asked_at`). Nothing waits for it: where model work is off, a
budget is used up or the question failed in whatever way, the product stays as
it was, the note says why, and the button
is offered again. The lines it gives need a person's German and French words,
and a release, like every other.

*Products' filter "Letters not explained in the shop"*
(`letters=unexplained`, `Admin::UnexplainedLetters`, the one reader of the
rows and of the tabs' numbers): products of the shop with a lettered variant
whose description there does not say what every letter stands for, as far as
the app knows: from the last reading of a product somebody released once, in
every language the shop has the description in (also after the release was
taken back or given anew, for the same product of the shop), else from the last description the app sent
(one whose answer was lost counts where the shop was read afterwards, and one
the shop did not show does not). A text that only names a letter somehow
explains nothing: the product stays in the list. The shop is not asked for it,
so a description a person wrote in Shopify counts as not explaining the
letters until a dry run after a release has read it.

**No creation while the lines are due.** Nothing adds the lines to a
product once the shop has it, so no product is created while the step
would run (`Imports::Pipeline::CREATED_WITH`, `#due_for_creation`): a push
that would create is blocked with `preparation_due`, a person's and the
scheduled run's dry run alike, and `DraftCheck` refuses the write for the
same where the step became due after the run's dry run. This asks about
that step alone, with the records as they are: another step that is due
holds no creation back, as before, and a product without a letter, whose
record the deploy wrote, is not held back at all. The one other step asked
about this way is the content review (#120, `Imports::Pipeline::REVIEW`):
the product's images are sent with the creating write, and none is sent
that the review has to look at again. Its record stays a success until a
run gets to it, and the step that found a picture that is not the reviewed
file may be the optional image order, whose wait leaves the product
`ready`: without the guard the scheduled run made a draft of it in the
same run. The push of a product
the shop has is not blocked by it.

**The page.** The panel "What the letters stand for" under the
descriptions, for a product one of whose variants holds a letter: per label
a field for each language, where its line is from in words, the origin and
the lock, and "Unlock" for a person's line. An empty field of another
language shows in grey what the shop gets there: the name, the letters as
that language joins them, or the English line. "Save lines" is the decision
`correct_version_lines`, followed by a queued run. The form carries what
the page showed in each field (`version_lines_shown`): a field that is as
the page showed it sets and locks nothing, whatever a run wrote into the
row since the page was loaded, so that a tab left open locks only what
was typed. Under a person's line whose letter moved, the panel says so
and offers "Still right for A" (`version_lines_keep[]`), which confirms
the line with the same save; for a line in another language whose English
line changed it is "Still right for A in German" (`A/de`). What a person
types or confirms in another language is a translation of the English line
that stood beside it. Where the product has another by now (a run, another
tab), that field is refused, an emptied one too: the other fields are
saved, and the page comes back (422) with the English line there is now and
the person's words still in the field, marked as not saved. No run is
queued then, since it would load the page anew under those words; the next
save queues it. The decision checks the same under the product's lock. Where the step has not written the lines yet
(no record, the deploy's marker, a wait or a failure), a letter without a
line reads "Not written yet", not "Nothing says it".

**The deploy.** The migration writes a record of the step for every
prepared product whose `variant_values` succeeded and none of whose active
variants holds a letter (`Steps::ExplainVersions::BEFORE`): nothing is due
for them. A product with a lettered variant gets no record and is taken up
once, by the scheduled run or the next run a person starts, in the shop or
not: the step writes its lines, asks no model, sends nothing, and changes
no other field, state or reason of the product. Until then it is not
created (above): a ready lettered product the run has not got to yet shows
`preparation_due` in its dry run, and "Prepare again" ends that. `bin/rails
imports:version_lines` counts, without writing: the prepared products with
a lettered variant, those with a line for every letter by the rule (or a
person's line that is not outdated), and of both those the shop has. The
migration's way back deletes every record of the step, not only its own
(docs/HEROKU_DEPLOYMENT.md, "Rolling back below the release of #117").

The deploy of part 3 needs no migration. The new version of the rule makes
the step `version_lines` due once for every product with a lettered
variant, by code alone, and the step `translation` for those named under
"Which products this asks a model about again", none of them a product of
the shop. No such product is created
while its lines are due (above), and a run that writes them goes on to
their translation.

The deploy of part 2 needs no migration. The step is due once for a product
the shop does not have with a letter nothing explains, and for no other: the
input of every other product is what it was, digit for digit. That is one
question each, and one translation more for each that gets its lines and has
its description already. `bin/rails imports:version_lines` counts before
anything is asked: the questions, how many of these products are ready now,
and how many have a description that is translated once more if the photos
give lines. A ready product stays ready where its question is answered,
also where the answer is no line. It becomes `waiting` only once a run takes
it while model work is off or the day's or the month's budget is used up,
and `failed` where the provider failed; the run that asks later ends both.

The deploy of part 4 has a migration that adds two empty columns to
`prepared_products`. It makes no step due, asks no model and changes no plan's
digest: nothing is released, and so nothing of any product of the shop is
written until a person releases its lines and confirms the push.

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
                       from 1000 on: what a person enters for the variant
gross price (EUR)    = (purchase price / 0.69 + shipping / 0.62) * 1.19
price (EUR)          = the gross price, if it is exactly a multiple of 10;
                       otherwise rounded up to the next multiple of 10,
                       plus the variant's surcharge of 0, 5, 15 or 20
cost per item (EUR)  = purchase price + shipping, rounded to cents at the end
```

* Below 50 USD a variant is not imported.
* **From 1000 USD on** the rules name neither a price nor a shipping: a
  person sets the price and enters the shipping cost in EUR, 0 or more,
  next to the price on the tab "Prepared data" (owner, 2026-12-11). Gross
  price and price are not calculated. The calculation stores the purchase
  price, and once a person entered the shipping, the shipping and the cost
  per item: purchase price plus that shipping, exact and rounded to cents at
  the end. Until then the variant has no cost, it is reported
  (`shipping_cost_required`, which cannot be accepted), and its plan is
  blocked (`cost_missing`). Beside the field the page shows what the
  supplier's page states about shipping, region by region and as written
  ([`FNC_INTEGRATION.md`](FNC_INTEGRATION.md), "Shipping costs"); nothing is
  filled in from it. A person's shipping is a field of its own
  (`manual_shipping_cost_eur`, origin `manual`, locked), so no run and no
  tier overwrites it. It is handed back like a price, and the next run takes
  it out of the cost. A variant without a full price stays without a cost.
* **Under 1000 USD a tier is the shipping**, whatever a person entered: the
  field is not offered there and an entry is refused. When the supplier's
  price falls under 1000 USD after a person entered a shipping, the tier
  counts for the cost (and for the price, where it is calculated), the
  entry is kept, a note says so (`manual_shipping_unused`), and it counts
  again from 1000 USD on. The rules give no way to replace a tier.
* **The surcharge** is drawn once per variant with equal chances and stored
  (`price_surcharge_eur`). Every later calculation for that variant uses the
  stored value, so a price decision can be repeated and explained.
* Every calculated variant stores the whole calculation: full price, rate,
  day and source of the rate, purchase price, shipping and what it rests on
  (`shipping_cost_basis`: `rules` for a tier, `manual` for a person's
  shipping), gross price, surcharge, price, cost, rule version and time. A
  calculated price always rests on a tier. A person's shipping changes no
  number of the rules, so `Pricing::Rules::VERSION` stayed as it was.

Example, 609 USD at 1 EUR = 1.0865 USD:

```
purchase price = 609 / 1.0865 + 30          = 590.5154 EUR
shipping       = 250 EUR                      (500 to under 700 USD)
gross price    = (590.5154 / 0.69 + 250 / 0.62) * 1.19 = 1498.26 EUR
price          = 1500 + surcharge            = 1500, 1505, 1515 or 1520 EUR
cost per item  = 590.52 + 250                = 840.52 EUR
```

`bin/rails pricing:quote USD=609` prints this for any full price.

A discount does not touch any of this: it is an amount a person enters for
a variant of the shop, beside the prepared price, which the maintenance
run takes off the shop's price for a while ([`SHOPIFY.md`](SHOPIFY.md),
"Discounts"); `price_eur` stays what the rules made of it.

**Repricing.** The step runs again only when a basis changes (the supplier's
price, an addon, a person's price, a person's shipping). Then:

* the price only goes **up**; a lower result leaves the price as it is and is
  noted (`price_kept`);
* the cost per item follows the supplier's price in both directions;
* a price a person set (`price_status: manual`) is never touched, and
  neither is a shipping a person entered;
* a discount is not a price and takes no part: for a product the import
  created, the regular price it is taken off rises with the prepared price
  while it runs, and never falls.

A person's shipping is part of the step's input only where one was entered:
every other variant has the input, and the fingerprint, it had before, so
that nothing is priced again with today's rate because the shipping became
a field. A product of 1000 USD or more prepared before that is therefore
reported (`shipping_cost_required`) only when its pricing runs again; until
then the field is offered on its page and its plan's `cost_missing` says what
to do.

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
banxiao-studio-phrolova-combo      the combination beside coloured variants
dragon-studio-messmer-s-plus       a scale of the shop that is not 1:N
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
(`studio-character` next to `studio-character-pink`); since #73 the import
reports such a product (`variant_values_missing`, check 12), so this arises
from a person's values only.

**A combination** beside coloured variants has the colour `Combo (both)`,
written `combo`, and where its edition is `Combo` the word stands once:
`banxiao-studio-phrolova-combo`, never `…-combo-both-combo` (owner,
2026-12-14).

**A scale of the shop that is not 1:N** is written as its slug where the
variants differ in scale: `studio-character-pop`, `studio-character-s-plus`.
Only an entry of the shop is written; any other word gives no SKU. The title
names 1:N scales only, and none of these (owner, 2026-12-14). Where they differ in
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
| nothing | the day of the import (in `BUSINESS_TIME_ZONE`) plus one year, set once and kept (note `release_date_assumed`) |
| goods in stock | no date |

**Where the goods are** (`Imports::WarehouseLocation`): a pre-order is
"In Production", goods in stock at the supplier are "Warehouse China".

Dimensions, packed size and edition size are taken over from the listing.

## Images

`ReviewImages` stores the verdict of the content review (`AI.md`, "The image
check") per image. Only `approved` images are analysed, only they are shown
to the model that writes the description where the text in use says so
(`Ai::Photos`), and only they will be handed on to a shop.

* An image that shows too much (for example uncovered genitals) is left out;
  the product goes on with the others.
* **A verdict the product has only ever gets stricter by a later run**,
  unless the picture is proven to be another (#120; `AI.md`, "A verdict
  that stands"): an exclusion, a possible minor and a person's decision to
  leave an image out are lifted by no run, whatever bytes arrive, whatever
  a model answers the second time and whichever download fails.
* **A product the review left few images of waits for a person** (owner,
  2026-12-11; [issue #26](https://github.com/mohnstrudel/handsomecake_supplier_feed/issues/26),
  question 6): the review excluded at least one image, and fewer than half
  of the product's images, or only one, are approved (`few_images_left`). It
  is prepared all the same, from the approved images, and is not `ready`
  until a person looked at them and accepted the finding, or excluded the
  product. Of 7 images with 5 excluded the product waits (2 are approved);
  of 4 with 2 excluded it does not (half are); of 3 with 2 excluded, or 2
  with 1, it does (one is left). Where none is approved, the reason is
  `no_approved_image` instead.
* **How it counts.** All of the product's images; excluded by the review
  (`reviewed_status`), whatever a person decided since; approved now, a
  person's decisions included. An undecided image is not approved (it keeps
  the product waiting by itself as well, `images_need_review`), nor is one a
  person left out. What a person left out raises nothing where the review
  excluded nothing (six images, four of them left out, is no case), and
  counts once the review excluded one (one excluded and three left out of
  six leaves two approved: the product waits).
* **An acceptance holds while the numbers stay the same.** The detail names
  how many images there are, how many the review excluded and how many are
  approved, and an acceptance is of the reason as worded: a person who later
  leaves out another approved image, or a new review that counts otherwise,
  makes the product wait again, until the new numbers are accepted; numbers
  that were accepted before, as after a decision taken back, are accepted
  still. Approving an undecided image changes the numbers too; once at least
  half of the images, and more than one, are approved, the reason is gone.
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

### A picture that changed

The supplier's CDN compresses a file again after it was first asked for:
the same picture arrives with other bytes, and with the hash of the origin
it had before (#120). Whether a fetched file is the one a verdict is of is
one rule (`Images::ReviewedFile`; [`AI.md`](AI.md), "The reviewed file"):
the reviewed bytes, or the origin's hash the verdict keeps
(`prepared_images.origin_hash`) stated by the response. A file that passes
is the reviewed picture: it is shown under the SHA-256 it was reviewed
under, so no input of a step, no cached answer, no place of the image
order and no fingerprint moves, and nothing is asked twice.

A file that does not pass is not known to be the reviewed picture, and it
is never shown to a model unreviewed. The step that was to show it (the analysis, the variant
question, the description, the image order) sends nothing and has not
failed:

1. the pipeline makes the record of `image_review` due, as a decision makes
   a step due (its input fingerprint is emptied; `import.review_due`), and
2. the step waits with `picture_changed`. No attempt is counted.

The next run reviews the files the supplier has now, and a verdict the
product has only ever gets stricter by it, unless the picture is proven to
be another ([`AI.md`](AI.md), "A verdict that stands"):

* A picture that was only compressed again keeps its verdict and the
  SHA-256 it was reviewed under. Nobody is asked.
* A picture proven to be another (at the address its verdict was taken
  at, the origin states another hash than for the reviewed file) is looked
  at by the model as a new one. Another address proves nothing: the same
  image is listed at another rendition for a reading, with other bytes and
  another hash.
* An approved image whose file is neither (other bytes, and the verdict or
  the response names no hash of the origin, or the image is at another
  address) is looked at as a file nobody reviewed. Whatever comes of it is
  no less strict than "approved".
* A verdict that holds an image back (excluded, undecided, left out by a
  person) stands wherever the picture is not proven to be another. Its file
  is not even looked at then: other bytes, another rendition and a second
  answer of a model lift no exclusion, a product's least of all.
* A file that cannot be fetched or read is no finding. What holds an image
  back stands as it was, and the step notes it (`images_not_fetched`). An
  approval stands the same way only where nothing says that the file
  changed: the image is at the reviewed address, and the listing's hash is
  not another than the origin's (where one of the two is unknown: not
  another than the listing stated at the review), and a file that arrived
  unread is the reviewed one. Otherwise nobody reviewed what the address
  has now, and the image is a person's case (`manual_review` with
  `download_failed` or `unreadable_image`, the product `review` with
  `images_need_review`), as an image the product has no verdict of is.
  "Prepare again" reviews it once the host answers, and fetches the file
  for that whatever the last download was.
* The same file listed twice has one verdict: the strictest the product
  has of these bytes.

So an approved picture the supplier replaced by a file that cannot be read
ends as a person's case in the run that reviews it, and no run goes round:
before, the review kept the approval, the next step found another file and
made the review due again, for good.

The steps after the review go on in that same run, with the files
the review saw. The product is `waiting` meanwhile, and the scheduled run
takes it up by itself (`due_step`). Where the content review cannot run (no
budget, model work off), the product waits for it like any other. The
listing comparison is the exception, as before: a photo of either listing
that is not the reviewed file is a photo that could not be had, and the
pair is a person's case (`photos_unavailable`), never a join.

What it means for a product of the shop while a step waits or has failed:
its plan is blocked (`not_ready`), so nothing is created, completed or
activated and a draft of the scheduled run is not activated; a maintenance
run still lowers the stock, offers the owner's own units and ends a
discount, and sets goods that arrived to "Released in China" (#168); a
refill, a price, a cost and the warehouse location the plan names wait. For
an open review of a product that is active in the shop the same holds, but
the refill does not wait (`review_open` in place of `not_ready`, #182).

**The deploy of #120** runs three migrations and asks nobody. The first
adds four columns to `prepared_images`: what a row knows of its file
(`origin_hash`, `reviewed_url`, `listed_hash`) and the file that is known
of (`seen_sha256`). The second gives a verdict the address it was taken
at, the listing's `content_hash` as what the listing stated then, and the
same as its origin hash, where the record of `image_review` succeeded for
the input as it is now (what that proves, and the two cases it does not,
are in `AI.md`, "The reviewed file"). A verdict it gives nothing, because
its record does not hold for the input as it is, has no reviewed address:
an approval among them is fetched at its next review, and ends there if
that download fails. The third gives the steps that had failed with "changed
at the supplier after its content review" their attempts back, so that
the scheduled run takes these products up, at its own rate
(`IMPORT_AUTOMATION_LIMIT` products a run, those worked on longest ago
first) and within the budgets. What that costs, per product:

| Question | When | Estimate (`AI.md`) |
| --- | --- | --- |
| the analysis | always: the failed attempt left no answer | 0.09 to 0.10 cent |
| the description and its translations (one request for both languages) | nearly always: a new analysis describes the photos in other words (`visual_summary`, `features`), and both are part of the description's input | with the analysis 0.2 to 0.25 cent at `gpt-6-luna`, or 1.0 to 1.4 cents where the descriptions are written by `gpt-6.1-terra` |
| the variant question | where it was the step that had failed, or its input moved | 0.3 to 0.5 cent with text alone, 1.0 to 1.4 cents with photos |
| the franchise names, the image framing (a product not in the shop only) | only where the new analysis names another franchise or character, or the approved photos changed | the framing 0.05 cent for six photos; the names are a short text question |
| the content review | only for an approved image without an origin hash whose file arrives with other bytes: one sheet per nine images, and a closer look per doubtful one. Its SHA-256 then moves, and the analysis reads the new one | 0.05 cent a sheet |

So about three questions for a product (the analysis, the description, the
translations), a quarter of a cent with the models as configured and up to
1.4 cents with the dearer model for the descriptions, and the variant
question on top where it had failed: at most about 3 cents. A hundred
products are 25 cents to about USD 3. A product whose own budget of 30 days
is used up waits (`ai_product_budget`).

**The visual fingerprint.** The review stores the visual fingerprint
(`Images::Fingerprint`, `prepared_images.visual_hash`) of every file it
fetched anyway, whatever the verdict: no further request, and no model sees
it. A file it did not fetch (its verdict was known by its hash) takes the
fingerprint of a row with the same file. A row whose file changed loses its
fingerprint with its verdict. Only approved photos are ever compared (see
"A successor listing").

### The image order

The first image of a new product in the shop is its first image there; the
second is shown when a customer hovers over it. The owner (2026-12-15,
#80): the first a large overview, zoomed out, the whole statue as centred
as possible, and where it sits far to one side of a wide picture, rather a
centred one that is zoomed in a little more; the second a detail, as
prominent as possible, ideally the first a little closer, not a foot or a
leg on its own; and where the gallery has no prominent detail, another full
view from a different angle. New products only: the images of a product
the shop has keep the order they have there.

**The model describes, code places.** The step `image_order` (last, after
`image_review` and `analysis`) asks the image framing once per product
([`AI.md`](AI.md), "The image framing"): of each approved photo, each file
once, the first 27 in gallery order, what kind of picture it is and how it
frames the statue. `Imports::ImageOrder` chooses from that.

**The first.** Candidates: photos of the statue the model was sure of
(`confidence: high`). The first tier that has one wins:

| Tier | Facts | The owner's words |
| --- | --- | --- |
| 1 | `whole` and `centre` | "a large overview, zoomed out, as centred as possible" |
| 2 | `most` and `centre` | "prefer pictures where it is centred, even if they are zoomed in a little more" |
| 3 | `whole`, `left` or `right` | still the whole statue; better than a banner |

Within a tier the larger statue (`fill` large, then medium, then small),
then the supplier's order: the supplier's first photo stays first wherever
it is as good as any other. No tier has one: nothing is placed, for neither
place, and the supplier's order stays (`image_order_kept`).

**The second**, given the first (the rule's or a person's). Candidates:
photos of the statue the model was sure or fairly sure of (`high`,
`medium`), not the first's file and not the same photo saved again
(`Images::Fingerprint#alike?` where both have a fingerprint). The first tier
that has one wins:

| Tier | Facts | The owner's words |
| --- | --- | --- |
| 1 | a closer view of the first, not a foot, a leg or the base (`most` before `detail`) | "ideally the first picture, only zoomed in a little" |
| 2 | `detail: face_upper_body` | "a picture with details, as prominent as possible" |
| 3 | `detail: prop` or `other` | a prominent detail that is no foot, leg or base |
| 4 | `whole` or `most` from another side than the first (`centre` first, then `fill`) | "another full view from a different angle" |
| 5 | any other photo of the statue that is no foot, leg or base | |
| 6 | `detail: foot_leg` or `base` | "only if the gallery has nothing else" |

Within a tier the supplier's order. A comparison picture, the packaging or
a banner is never first or second. A close-up of a weapon or another prop
counts as a prominent detail, and the base counts with the foot and the leg
(owner, 2026-12-16: the plan's assumptions stand).

**Where it is stored.** Two prepared fields of the product,
`first_image_sha256` and `second_image_sha256`, written through
`PreparedFields`: `prepare("model", …)` by the step, the place a person set
with `correct` and locked. No origin means the supplier's order.
`prepared_images.position` stays the supplier's order and is never changed;
it is what `Ai::Photos` reads. A place names the file, as a person's
decision about an image does: when the supplier replaces the file, the
place matches nothing and counts for nothing. A check constraint keeps the
two places apart.

**One reader.** `Imports::ImageOrder.arrange` (`PreparedProduct#shop_images`)
gives the shop's order: the approved images only, checked at every reading;
the one placed first at the front and the one placed second behind it, the
rest in the supplier's order. A place whose file no approved image has is
ignored. Without a first place, the first approved image that is not
placed second leads and the one placed second follows it: where a person
placed the supplier's first image second, the supplier's next one comes
first.

| Case | What happens | Model asked |
| --- | --- | --- |
| Model work off, a budget used up, no key | the step waits (`ai_disabled`, `ai_budget`, …) like every model step, and the product is `ready` without it: the shop keeps the supplier's order meanwhile, and the page says so | no |
| The provider answers with an error (a 5xx, a timeout), or the image host fails | the step fails and is tried again like every step; the product is `ready` without it | once |
| The model refuses, or its answer is cut off or garbled | nothing placed, the supplier's order stays; note `image_order_kept` | once |
| A photo is gone at the supplier | the same: note `image_order_kept`; the product does not fail | no |
| A photo changed since its review | the step waits (`picture_changed`) and the content review is due again ("A picture that changed"); the product is `ready` without the step, and a push waits for the review (`preparation_due`) | no |
| The image host refuses (401, 403, robots) | the run ends, as for every step that fetches images (rule 7) | no |
| No approved image, or one | nothing to place | no |
| No photo fits as first, or nothing sure | nothing placed; note `image_order_kept` | yes |
| A person set one place | kept; the other is chosen around it | yes |
| A person set both places | nothing to choose; details `set_by_person` | no |
| A place a person set names a file no approved image has any more (the supplier replaced or removed it) | handed back (unlocked, emptied) and chosen again; note `image_place_gone`, event `import.image_place_freed` | yes |
| The shop has the product | nothing is chosen or asked; places chosen before stay as they are; details `in_shop` | no |

The image order is **never a reason for a review**: a product is complete
in the supplier's order and stays `ready` (owner, 2026-12-16), also while
the step waits or failed (it is optional, see "States"). The step's input
is the SHA-256 of the photos it would show, the places a person locked
whose file an approved image still has, whether the shop has the product
and `ImageOrder::VERSION`; not the places it writes itself, the prompt's
version or the model. Nor the photos' visual fingerprints
(`prepared_images.visual_hash`), which the rule reads to keep a copy of the
first out of the second place (`ImageOrder.same_photo?`), nor the model's
facts: they are read outside the input, as other model steps read what the
content review stored. The facts the model gave are kept in the step's
result (`details["shots"]`, a few words per photo) for the page and are
never read to decide anything later.

The step's details: `ordered` (whether a place was chosen), `photos` (how
many were shown), `first` and `second` (the supplier's numbers of the
places), `shots`, `answer` (`refused`, `unusable`, `unavailable` where no
description came), `set_by_person` (a person set both places: nothing
asked), `in_shop` (the shop has the product: nothing asked) and `before`
(the record the migration wrote for a product prepared before the step).

**Products prepared before.** A migration recorded the step as succeeded,
with the marker `before-image-order` in place of a digest, for every product
whose analysis had succeeded when it was deployed: they keep the supplier's
order, and the deploy made nothing due (owner, 2026-12-16: the backlog is
not ordered). Such a record holds until a person sets or hands back a place,
or runs the step from the page.

**What the shop gets.** Nothing yet: until #80, part 2, the push still sends
the supplier's order, so that the owner can read the choices on real
galleries first. The page says so.

## A successor listing

FNC often lists a statue twice: first as a pre-order, later, once the goods
arrived, as a new listing in stock under a new URL, while the pre-order
listing closes. FNC also takes down a listing that was in stock and puts
the same statue up again under a new URL, in stock as well (#68). Where the
old listing's product is in the shop, the new listing is its successor: the
product of the shop reads the new listing from then on (its variants,
prices, stock and warehouse location), and no second product is made (#20).

The owner decided on 2026-12-13 that the application joins the two by
itself where everything agrees and asks him only otherwise; the same day
that our own image fingerprints come first and a model only where they do
not tell; and later the same day, on #68, that a listing that is gone or
shown as discontinued counts as well, whatever it was before (decision 5
of #51: a ticket of its own, before #30), and that the title comes first,
compared by its parts: "first compare the title, and where there is doubt,
the photos in a second step; mostly the title will be enough". His answers
on the plan's open choices, also 2026-12-13: a word left on one title only
makes the pair a person's case, whatever the photos say; the title alone
joins a pre-order, while a listing that was no pre-order needs the title
and at least one agreeing photo ("if a photo matches, it is the same
figure"); studios are compared without their generic words and spaces, and
DX is Deluxe.

### The rule

`Imports::Successors::Rule` finds the candidates, from the database alone:
no model finds one. A pair is a candidate when

* the new listing is in stock, extracted, not delisted, and names a studio
  and a character; its prepared product has an active variant, no hold and
  no product of the shop;
* the old listing is another listing of the same supplier, the primary
  listing of a prepared product that has a product of the shop and no
  hold, or the hold `stock_only` (see "A product taken in for its stock"),
  and closed, known as one of three (`Rule#closing`, in this order):

  | The old listing, as the feed stores it | A pre-order (its title says so, or the last open availability recorded is `preorder`) | Known as |
  | --- | --- | --- |
  | delisted (gone) | yes | `pre_order` |
  | delisted (gone) | no | `gone` |
  | not delisted, shown as discontinued | yes | `pre_order` |
  | not delisted, shown as discontinued | no | `discontinued` |
  | not delisted, sold out | yes | `pre_order` |
  | not delisted, sold out | no | no candidate: the supplier refills it under its own URL |
  | pre-order, in stock, unknown | | no candidate |

  Gone is `products.delisted_at`: `NOT_FOUND_THRESHOLD` answers "not found",
  one missing page proves nothing. A delisted listing is shown as
  discontinued too, so gone is read first, and a pre-order first of all: a
  pre-order that is gone stays a pre-order, with its sentences and its
  question to the model. There is no time window: a statue gone for long
  stays an old side;
* studio and character agree: the studio without its generic words
  (`Imports::Names::STUDIO_WORDS`: Studio, Studios, Toy, Toys), spaces,
  hyphens, punctuation, case and accents ("Ling Yue Studio" and "LingYue"
  are one); the character by its words in any order, or by its letters
  without spaces and hyphens ("Hu Tao" and "HuTao" are one);
* at least one variant of the product (active, or one the shop has) and
  one active variant of the new listing agree in scale, edition and
  colour, one to one;
* nobody refused the pair, and nobody said the product of the shop is
  another statue than the new listing (`other_statues`).

The pair is **complete** when every such variant on both sides is in
exactly one pair and every pair states a scale and an edition: a scale or
an edition neither listing states is never taken as agreeing. **A letter
given in the supplier's order** (an edition `A`, `B`, … with the origin
`derived`, see "Variants") means nothing across two listings: a pair where
either variant has one is not complete, and a person decides. Rows written
before #73 carry `derived` for every edition: until their step ran again,
and for a variant the shop has, an "A" counts as such a letter. That is the
careful side.

**A new listing with old pictures is not proposed by itself.** The step
`successor` runs when the new listing is prepared, and the scheduled run
does not prepare a listing that was old at first sight (#114, "What a run
takes"). A listing that comes back under a new URL with old pictures, whose
addresses still name the time of the first upload, is such a listing. Until
a person prepares it from its page, which makes the proposal, nothing holds
or refills the stock of the shop's product: its listing is closed or gone,
so the number in the shop only goes down, to the owner's own units or 0. The
supplier catalog's filter "Older when first seen" lists such listings.

How the old listing is known is stored with the pair
(`basis["former_listing"]["known_as"]`); a row written before #68 has no
such key, and every one of them was a pre-order
(`Imports::Successors.known_as`).

### The evidence, in its order

0. **The title** (`Imports::Successors::Titles`): code, no model. Each
   title is read in its parts. Taken out: the markers of the listing's
   state (`Titles::STATE`: pre-order, in stock, sold out, out of stock, in
   any bracket or none); the new listing's studio and character, in any
   order and in either spelling (words, or letters without spaces), with
   the generic words of a studio's name; and glue (`Titles::GLUE`: statue,
   statues, scale, ver, version, edition, with, the, and, of). Every scale
   is one word ("1/6" and "1:6" are one, "1/4" is another), "2.0" is the
   words "2" and "0", and two spellings of one word are one
   (`Titles::EQUAL`: DX is Deluxe, EX is Exclusive). What is left of each
   title is compared:
   * **the same words, or none, on both sides, and both titles name the
     character**: the title carries. "(PRE-ORDER) Singularity Studio
     Messmer" and "(IN STOCK) Messmer Singularity" are one statue;
   * **a word left on one side only** (an edition or a grade, a scale, a
     version or a number, a theme, a part or a kind, a feature, a franchise
     only one title names, a tag in brackets that is no state): the pair is
     a person's case, never a join by itself, whatever the photos or the
     model say (`title_differs`). They are still weighed and shown;
   * **the same words, but a title does not name the character** (or has
     no Latin letters): the title says nothing, and the photos decide.

   Nothing that tells two statues apart is taken out: a state says nothing
   about the statue; the names are one set of words, the new listing's,
   taken out of both titles alike (a word only the old listing's own
   "Product name" has stays); glue holds no letter, number, edition,
   version, size, part or kind ("figure" is no glue, nor is "a": "Version
   A" stays). `STATE`, `GLUE` and `EQUAL` grow only by a change of the code
   with an example in the spec. The result is stored with the pair
   (`evidence["title"]`: what is left of each title, whether each names the
   character, whether it carries).
1. **Identical files** (`Imports::Successors::Evidence`): a SHA-256 the
   approved photos of both sides have. The content review hashed them;
   neither the old photos nor a model is needed, so this works also when
   the supplier deleted the pre-order's photos with the listing. **Two**
   identical files carry a join (`Evidence::SAME_FILES`).
2. **Similar photos**: a photo the supplier saved again, with another
   compression or at another size, has another SHA-256 but the same
   **visual fingerprint** (`Images::Fingerprint`): a dHash of 64 bits (the
   picture in grey at 9 x 8 pixels, a bit per pixel brighter than its right
   neighbour) and the 16 mean colours of the picture at 4 x 4 pixels, so
   that a recoloured edition is not taken for the same photo. Two
   fingerprints are alike at most 4 of 64 bits and 16 of 255 per colour
   value apart; a fingerprint with fewer than 12 or more than 52 bits set
   (a flat graphic) is alike to nothing. Pairs are one to one, the closest
   first. Identical and similar photos together, **three** of them, carry a
   join (`Evidence::ALIKE`): a similar photo counts for less than an
   identical file.
3. **The model's comparison, as the fallback** (`Ai::Tasks::CompareListings`;
   [`AI.md`](AI.md), "The listing comparison"): only for a complete pair
   whose title and photos do not carry, where both sides have approved
   photos, and only behind `IMPORT_AI_ENABLED` and the budgets. A pair
   whose old listing was no pre-order is asked in a second wording, which
   says nothing of pre-orders, renders or prototypes. It is shown the two
   titles and up to three approved photos a side (`Ai::Photos`) and answers
   the same statue `yes`, `no` or `unsure`, a likelihood from 0 to 100 and
   the differences it sees. It carries a join only with `yes`, a likelihood
   of at least **90** (`Verdict::MIN_LIKELIHOOD`) and no difference named.
   At most three pairs a run are asked about; a repeated question costs
   nothing (the result cache).

A photo that is not approved is never evidence. A photo other listings
have is none either (a studio's banner, a size chart): a file another
prepared product or another listing has, or a photo a fingerprint of
another prepared product is alike to. A photo without a fingerprint is no
evidence, for or against. The thresholds are constants of the code, not
settings.

### Joined by itself, or by a person

`Imports::Successors::Verdict` joins only when **all** of this holds, and
names what fails:

* exactly one candidate for the new listing, and exactly one successor for
  the product of the shop;
* the pair is complete;
* no title leaves a word the other lacks (`title_differs`);
* where the old listing was no pre-order (gone or discontinued), the title
  carries and at least one photo agrees, identical or similar
  (`title_and_photo_needed`): neither the title alone, nor the photos or
  the model without the title, join such a pair by itself;
* one kind of evidence carries, in the order above: `same_title` first,
  then `identical_photos`, `similar_photos`, `model`. The likelihood of 90
  is a further hurdle, never enough on its own; a `no`, an `unsure` or a
  difference the model named on the row (from an earlier run) keeps the
  title and similar photos from carrying, while two identical files still
  carry.

Then, and only where `IMPORT_JOIN_SUCCESSORS` is on, the step joins
(`Imports::Decisions#join_successor`, who: `the import itself`), under the
locks of both products, after checking the rule and the evidence again; a
product of the shop that is being worked on, or that a person is at (a
waiting request, a push of theirs younger than 30 minutes, a queued
preparation), blocks the step (`successor_busy`) and it is tried again.
Everything else is a case for a person: the step stops the new listing's
preparation (`successor_undecided`), and a person joins the two or says
they are different statues on either listing's page. No model work
(switched off, a budget used up, an error), a refusal, a photo that could
not be had and a missing fingerprint never become a join.

What a join changes, in the import tables only, under both locks and in one
transaction: the new listing becomes the product's primary listing and the
old one an alias; each paired variant takes the new listing's variant key
and base source (replaced, not added), so that the shop's variants, the
ledger, prices and surcharges stay with the same rows; a variant without a
pair keeps its source and gets a key no listing has. The new listing's
prepared product is held `joined`, its variants withdrawn. The product of
the shop is then prepared again from the new listing, by the existing
rules: the stock follows the new listing (`Stock::Supply`), the warehouse
location follows it too (goods in stock: `Warehouse China`), a higher full
price raises the price and a lower one does not. Nothing is sent to the shop: the next maintenance run,
which a person confirms, writes what follows ([`SHOPIFY.md`](SHOPIFY.md),
"What the supplier says").

Every join is logged on both products with what the rule matched, the
evidence, the model's answer and what carried it (`same_title`,
`identical_photos`, `similar_photos`, `model` or `person`); the panel and
the daily report show
it, and a person can undo it (`undo_join`): the sources, keys, base sources
and the new listing's prepared product are put back exactly, and the pair
is refused. Nothing is deleted.

### A product taken in for its stock

A product the shop had before the app, taken in for its stock alone (hold
`stock_only`; [`SHOPIFY.md`](SHOPIFY.md), "Taken in for the stock"), is an
old side like every other (#170). The owner, on 2026-12-29, asked whether the
app shall change to the new in-stock listing when the pre-order of such a
product closes: "Yes". The rest of this section is as built.

Nothing was prepared for such a product: it has no prepared studio and
character, no edition or colour, and no approved photo. The rule, the
evidence, the verdict and the switch stay what they are. This is what
stands in for what is missing (`Imports::Successors::TakenIn`), from the
database alone, without a model and without a request:

| The rule compares | For a prepared product | For one taken in for its stock |
| --- | --- | --- |
| Studio and character | its prepared ones and its listing's | those of the listing a person confirmed when it was taken in, and those the shop's title names ("Franchise - Name \| … \| by Studio") |
| The titles | the two listings' | the same |
| Scale, edition and colour of a variant | the prepared ones | what code alone reads in the supplier's words of the variant it is paired with, by the rules a new listing is read by (`VariantReading`, `VariantProposal`): a listing without options is `Regular`, "Deluxe" is `Deluxe`, a scale is the variant's or the listing's |
| Photos | the approved ones, as identical files and as similar photos | the pictures the shop itself shows (`shop_pictures`; "The pictures of the comparison"), by their fingerprints alone: always similar, never identical, so three of them carry a join |
| The model | the fallback | never asked: the product has no approved photo it could be shown |

The gallery of the old listing is not used. It was never reviewed, and a
fingerprint is made of an approved photo only.

A shop picture says nothing where the shop shows one alike of another
product, or another prepared product has one. Until somebody pressed "Read
the shop's pictures" on "Stock sync" there are none; then only the title
can carry. That button reads the pictures of the products taken in as well,
also once their stock was taken over.

**A variant that is not told.** A letter ("A", "Version B") means nothing
across two listings; a word code does not read is a question to a model for a
new listing, and here nobody is asked; and a variant may have lost its pair.
None of them is paired by code, so the pair is not complete and a person
decides. It is still proposed, unless the scales both sides state rule it
out: a pre-order that comes back is not lost because its versions are called
"A" and "B".

**Joined by itself** only where everything above holds as for every product,
and where no person's word speaks against it. That word is looked up on
"Stock sync" (`TakenIn#against`):

| Reason on the row | What was said |
| --- | --- |
| `chose_another` | The page showed the new listing beside the product, and a person chose another one. |
| `said_not_listed` | The page showed the new listing, and a person said that it is none of them. |
| `left_out` | A person left the product out of the comparison. |
| `chosen_elsewhere` | The new listing was chosen, or asked to be read, for another product of the shop. |

The pair is a person's case then, and the word is asked again at the moment
of the join. Once it is taken back, the step is due again.

**A person's join** says for each variant of the shop which one of the new
listing it is, or "None of these: it stays with the old listing". The panel
"A successor listing" has the choices on both listings' pages. Chosen
beforehand is what the rule paired, and what the supplier's option values
leave no other possibility for (`OlderProducts::Pairing`), never by a letter
and never against a scale. Every variant needs a word, no variant of the new
listing is taken twice, and at least one is joined; otherwise nothing changes.

**What a join does** is what it does to every product. The product stays taken
in for its stock: no step runs, no model is asked, no price or description
follows, and nothing is sent to the shop. The take-over, the owner's own
units, the ledger and the purchases stay with the same variants of the shop.
The next maintenance run follows the new listing: it refills what is sold
out, and it sets "Released in China" (#168). A version of the old listing the shop does
not have is withdrawn. Where the supplier's page loses a variant for a while,
its pair is made again as the join made it (`OlderProducts::PairAgain`). A pair
that is wrong is released and made again on the product's page, also after a
join the import made by itself.

A variant that stays with the old listing follows it for good: while that
listing is closed or gone, it gives the owner's own units, otherwise 0. That
holds as well for one that had lost its pair before, and for one whose row the
supplier removes later (`Stock::Supply.listings_of`): its key names the listing
it stayed with. With the new listing, which is open, it would count as "not
paired any more", and its units would stay on offer for good. It does not hold
"Released in China" back unless its listing takes orders again. A person may
pair it with the new listing after all ("Pair with the listing again"); from
then on it is that listing's. Where that pair was wrong and is released, the
variant follows the listing it had stayed with again
(`Imports::Successors::Join.released`), so that its units do not stay on offer
for good.

The undo puts all of it back, also after a sale, a purchase, a refill, or a
pair made again; the ledger stays. It is refused once the product was unlinked
and taken in again with the new listing.

**"Stock sync" and the join.** Before a join the comparison says what it
says, and it moves nothing. After it the listing the product follows leads:
the product is "still listed" with that listing (`followed`), whatever the
other cards say, while the catalogue shows it. A listing a person chose there
before the join is kept and no longer counts; one chosen after it counts for
the class alone. "Leave it out" stands. Where the join is undone, the word
from before it counts again.

**No second product.** An open proposal stops the new listing's preparation
(`successor_undecided`). Before the pre-order closed there is no proposal: the
new listing is prepared, and the product of the shop stops its creation by its
name (`similar_in_shop`, `title_in_shop`, `sku_in_shop`). Once the pre-order
closes, the step `successor` of the listing that is already prepared is due,
and proposes or joins it. Where the new listing became a product of the shop
itself, linked or created, there is no candidate: two products of the shop
are put together there, by a person.

**Limits, as built.** A new listing that was old at first sight is not
prepared by the scheduled run (above), and one whose every variant costs less
than the import takes (`below_minimum_price`) is excluded before the step.
Neither is proposed: the stock of the shop's product goes to the own units,
otherwise 0, until a person acts. Pictures say which figure a listing shows
and not which version: that is what the pairs are for.

### When a proposal lapses

An open proposal that no longer stands lapses (#71). The owner's answers
of 2026-12-14: a pause ends a proposal too, not only an exclusion; after a
release it comes back at the next hourly run of the step where the rule
still names the pair, and what a maintenance run lowered meanwhile stays
lowered; there is no time limit for an open proposal.
`Imports::Successors::Lapse` is the only code that sets a row `lapsed`: it
records the reason (`lapse_reason`) and the time (`lapsed_at`), writes an
entry `lapse_successor` on both prepared products (the candidate, the
reason, what caused it, the two listings, the run, and for
`listing_ruled_out` the exclusion's codes) and deletes nothing.

| Way | Reason | Written by | Who is logged |
| --- | --- | --- | --- |
| A person pauses the new listing | `listing_paused` | `Decisions#pause` on it | the person |
| A person excludes the new listing | `listing_excluded` | `Decisions#exclude` on it | the person |
| A person pauses the product of the shop | `product_paused` | `Decisions#pause` on it | the person |
| A person excludes the product of the shop | `product_excluded` | `Decisions#exclude` on it | the person |
| The new listing is linked to a product of the shop | `listing_in_shop` | `Decisions#link_shop_product` (a person, or `shopify:link` for the one whole-title match) | who linked |
| The product of the shop is unlinked | `product_unlinked` | `Decisions#unlink_shop_product` | the person |
| A join is undone and the product reads its former listing again | `product_listing_changed` | `Decisions#undo_join` | the person |
| Another proposal of one of the two is joined | `another_joined` | `Successors::Join` | who joined |
| The new listing is gone | `listing_gone` | `Imports::Pipeline`, at the end of the new listing's run | `the import itself` |
| A step excluded the new listing (the content review, an action figure, …) | `listing_ruled_out` | `Imports::Pipeline`, at the end of the new listing's run | `the import itself` |
| The rule no longer names the pair (the old listing is offered again, the new one sold out, names or variants no longer agree) | `no_longer_candidate` | the step `successor` | `the import itself` |

`Lapse.reason` reads both prepared products as the database has them and
names the first cause that applies, in this order: the hold of the product
of the shop (`joined` reads as `another_joined`); it has no product of the
shop; it reads another listing than the row names (only where the row names
one); the hold of the new listing's product; it has a product of the shop;
its listing is gone; it has an exclusion. An exclusion of the product of
the shop is never a cause: once its listing is gone the product is excluded
itself (`supplier_delisted`), and that is what a successor is proposed for.
A lapse written by a decision or by the run of the new listing makes the
new listing's step `successor` due again (its record forgets its input),
so that its stop (`successor_undecided`) does not stay where nobody can end
it; the step's own lapse does not, or the step would be due after every
lapse. The step's input is not touched: no product becomes due because a
row changed.

**What brings a pair back.** Only the step `successor` opens a lapsed row
again, the same row (there is never a second one for a pair), where the
rule names the pair: with fresh evidence, logged on both products
(`reopen_successor`, with the reason it had lapsed for), and from then on
it holds the stock again. A release, a relisting, a new link or an undo
open nothing; they leave the new listing's step due, and its next run (the
scheduled run, or one a person starts) decides. Where the rule no longer
names the pair, the row stays `lapsed` and the new listing is prepared on
as a product of its own, with the guards against a second product of the
shop.

**The locks.** A row of `successor_candidates`, and the record of the step
`successor`, are written under the lock of the row's new side. A decision
that may lapse a proposal takes the lock of the product it is made on
first, then those of the other products of its open proposals in ascending
ID (an undo: the product, the new listing's product, then the rest). The
locks are try-locks: one that is not free raises `Imports::Busy` and
nothing changes, also where a proposal was opened after the other products
were read. A decision on a product without an open proposal takes one lock,
as before. The run of the new listing holds its own lock and lapses only
the rows it is the new side of; on the product of the shop it writes one
log entry. A join does not lock the third products of the proposals it
lapses: it changes what their step reads, so the step is due anyway.

Shown on both listings' pages as one paragraph with the badge "lapsed":
the other listing or product, when and why it lapsed, that the stock no
longer waits for it, and that the next preparation of the new listing
proposes it again if the two listings still fit together. No photos, no buttons. A row
that lapsed before #71 has no reason and is not shown.

**After the deploy of #71** the operator runs `bin/rails
imports:lapse_proposals` once: it lapses the open rows whose cause came
before the deploy (a new listing paused or gone last week), which no
decision and no run would look at any more. It takes every open row under
the locks of both products, leaves one a process is working on, prints what
lapsed (the candidate, both products, the reason), how many stay open and
how many were busy, and changes nothing when run again. It reads and writes
import tables only: no model, no shop, no supplier, no job, no schedule.

### The stock while a successor is proposed

A listing that closed or is gone gives the owner's own units, otherwise 0
(part 1 of #51; [`SHOPIFY.md`](SHOPIFY.md), "The rule"). While a successor
listing is proposed for the product of the shop (an `open` row of
`successor_candidates`) and the proposal holds the stock
(`SuccessorCandidate#holds_stock?`), its stock is not lowered and not
refilled until the proposal is decided (`successor_proposed`); the owner's
own units are offered all the same:

| The old listing | The open proposal | The stock |
| --- | --- | --- |
| A closed pre-order (also sold out or gone) | any with a pair of variants, also a row from before #68 | stays (`successor_proposed`) |
| A closed pre-order of a product taken in for its stock, where code can pair no variant (#170, as built) | the title carries, or at least one identical or similar photo is stored on the row | stays (`successor_proposed`) |
| The same | neither | the rule: the own units, else 0; any other product would have no proposal at all |
| Gone or discontinued, no pre-order | at least one identical or similar photo stored on the row | stays (`successor_proposed`) |
| Gone or discontinued, no pre-order | no photo agrees, also where the title carries | the rule: the own units, else 0 (`listing_closed`); the detail says that a proposal holds nothing |

The owner's words for the last two rows (2026-12-13, on #68): "if a
photo matches, it is the same figure". A title alone holds no stock. The
stock code reads what the step stored on the row and compares nothing
itself. Refused or lapsed, the rule applies: the hold ends in the
transaction of the lapse, and the next maintenance run gives the owner's
own units, otherwise 0; a proposal that opens again holds again, and what
a run lowered meanwhile stays lowered (owner, 2026-12-14). Joined, each paired variant
reads the new listing (the refill follows from 0), and a variant without a
pair, or a product whose join was undone, reads the closed listing again.
The cases are in [`SHOPIFY.md`](SHOPIFY.md), "What the supplier says". The
daily report lists an open proposal under "Waiting" every day.

### False candidates

* Two editions as two variants of one listing are one product. Two
  listings that state different editions, scales or colours in their
  options do not pair: no candidate.
* Two listings **without options** both read as `Regular` with the
  listing's scale, so two different statues of a studio and character can
  be a complete candidate. Their titles tell most of them apart (a form, a
  version, a number, an edition, a size): a word left on one side makes the
  pair a person's case. Two different statues under the same title (a new
  sculpt sold under the old name) join by themselves on the title where the
  variants pair completely, there is one candidate on each side and the
  switch is on (for a listing that was no pre-order only with an agreeing
  photo). That is the price of "the title comes first"; the join is logged,
  in the daily report, and undone exactly by a person.
* Two listings both in stock, none closed: no candidate.
* A statue gone for long stays an old side for every later in-stock
  listing of its studio and character; a character with two gone statues
  in the shop gives a new listing two candidates, always a person's case
  (`several_candidates`).
* A listing that is gone and comes back at the same URL is no old side any
  more once it is read again (`relisted`): an open proposal lapses at the
  new listing's next run (`no_longer_candidate`). A join made meanwhile stays until a person
  undoes it.
* The candidate is found by the pages' fields (studio and character), not
  by the title: a page that names no studio is no candidate, and no title
  is compared.

**A known limit:** a pre-order rebuilt as a pre-order, and any pair whose
new listing is not in stock, gets no proposal: its product goes to the
owner's own units, otherwise 0, and the new listing stops as a possible
duplicate (`possible_duplicate`, `sku_in_shop`, `title_in_shop`,
`similar_in_shop`). Nothing
joins the two (joining any two listings is #25). A proposal nobody decides
stays open and holds the stock, with no time limit (owner, 2026-12-14),
and the daily report lists it every day. A new listing whose earlier step
waits or failed keeps its proposal open until that step ran; without the
scheduled run, what the synchronisation changed lapses at the next
preparation a person starts; a pause of the product of the shop frees the
new listing to be prepared as a product of its own, model work included.

### Photos reviewed before fingerprints existed

```bash
bin/rails imports:fingerprints                  # at most 100 photos
bin/rails imports:fingerprints LIMIT=500 AFTER=12345
```

The content review makes the fingerprint of every file it fetches from
2026-12-13 on. For the photos it reviewed before, the operator runs this
task once after the deploy, and again with `AFTER` until nothing is left. A
visual fingerprint can only be made while the photo is online; identical
files are found without one. It takes the approved photos of products in
the shop that were not excluded for their content and have no fingerprint
of the current version, by ID: a row with the same file elsewhere gives
its fingerprint without a request; otherwise the file is fetched through
`Images::Download` (the supplier's `Http::Client`, its allow-list, robots
policy and the image host's rate) into a temporary file, with
`record: false`, so that no supplier row is written. A file that is not
the one the row's verdict is of (`Images::ReviewedFile`: by its bytes, or
by the origin's hash) changed since the review, and nothing is stored. It prints
what it made, what it took from another row, what was gone, changed,
unreadable or failed to arrive, the last ID (for `AFTER`) and how many are
left; a refusal by the image host ends it with status 1 (`AGENTS.md`,
rule 7). It asks no model, makes no decision, queues no job and keeps no
file. `bin/rails ops:check` says how many photos have a fingerprint.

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

The category the shop files a franchise under (`hsmc_meta.category` of its
own products) gives a new product its product type in the shop, for "Books &
Films" and "Other" `Collectibles > Figurines` (owner, 2026-12-11). Where the
franchise's products disagree, or the franchise is new to the shop, a person
chooses the category on the page "Franchises" (#115; owner, 2026-12-23, who
agreed that "Confirm" asks for the category as well):

* **The choices are the shop's.** `Shopify::References#categories`: the
  choices of the definition of `hsmc_meta.category` in the latest reading;
  where the definition names none, the categories the shop's own products
  carry. No list is built in, and without a reading there is nothing to
  choose. `Franchises::Directory#set_category` refuses any other value.
* **It is a person's value, kept with the franchise**
  (`franchises.category`, with who and when), written by the form of the
  column "Category" or with "Confirm". "Confirm" of a proposed franchise
  asks for it wherever the shop's categories are known; where they are not,
  it confirms as before.
* **The shop's own products come first.** Where more than half of the
  shop's products of the franchise carry one category, the page shows that
  one and offers no choice, and the plan uses it
  (`Shopify::ProductPlan#category`). The person's category gives category
  and product type only where the shop has no product of the franchise with
  one, or its products do not agree. Until one of the two says it, both
  stay empty (`product_type_open`).
* **It changes the plan, and so its digest**: a dry run made before the
  choice is no basis for a write (`Shopify::Preview`). Nothing is run or
  sent when it is saved.

After the first product of a new franchise is in the shop with that
category, the next reading counts it, and the shop says the same as the
person did. Shopify's standard product category does not depend on the
franchise: every product the import creates gets the same one
([`SHOPIFY.md`](SHOPIFY.md), "The plan").

"Confirm" changes the app's own directory and says so: its message names
the category and what the latest reading shows of the shop's entry (there,
not there yet, or not read).

**"Confirm" also creates the franchise's entry in the shop** (#115; owner,
2026-12-23: "nach dem Confirm soll ein Push an Shopify erfolgen"), where
the owner released pushes from the admin interface
(`SHOPIFY_ADMIN_PUSH_ENABLED`) and Shopify is configured. The button then
names the shop's domain; the request confirms the franchise and queues
`FranchisePushJob`, which checks everything again, reads the shop's
franchise entries anew, links an entry the shop has under that name and
otherwise sends one `metaobjectCreate` with the name alone
([`SHOPIFY.md`](SHOPIFY.md), "A franchise's entry"). Where the row names an
entry of the shop that the franchise may be (a similar name, or a spelling
of it), "It is …" links the two without a request to the shop; a rename
and a merge wait while an entry is being created. The row shows the
attempt and its outcome; the entry is in the stored references at once, so
the next dry run of a product of the franchise is no longer blocked by
`franchise_not_in_shop` and has the person's category. Nothing is run for
those products from there: a person's dry run, or the scheduled run's next
one, finds the entry. A franchise confirmed earlier has the same button
("Create … in …") until it has its entry. A merge keeps the category a
person chose where the remaining franchise has none.

While the switch is off, "Confirm" works as it did and its message says
what is left to do: the entry is created in Shopify (Content, Metaobjects)
and the shop's entries are read again. The scheduled run creates no
franchise's entry in any stage; the one kind of entry it creates is the
studio of a new product ("The drafts"). What it does with the first product of a franchise a person
confirmed and filed is what it does with every product: as built, not the
owner's words, such a product is created as a draft where nothing else
stands in its way, since the person decided the franchise and its
category.

### Main and side

Each franchise is a main franchise of the shop or a side one, and a person
says which (#121; owner, 2026-12-23: "Ja, so eine Einstellung pro Franchise
finde ich gut."). The scheduled run reads it for one thing, the distance
it keeps between side products ("The distance of side products").

* **A franchise** has `standing`: `main`, `side`, or nothing, with who said
  it and when (`standing_set_by`, `standing_set_at`). Nothing means "not
  sorted", and counts as side.
* **A product** follows its franchise. A person can set one product apart
  on its page ("Main or side", beside the franchise): `main`, `side`, or
  "as its franchise" again. That is `prepared_products.standing`, written
  by `Imports::Decisions#set_standing` under the product's lock and logged
  in `import_decisions`. It is no prepared field: no step writes it, so it
  has no origin and no lock, like a hold.
* **One reader**: `Imports::Standing.of(prepared)` gives `main` or `side`
  and whose word it is (`product`, `franchise`, `not_sorted`,
  `no_franchise`). A product without a franchise counts as side.
* **The sorting** is the column "Main or side" of the page "Franchises":
  two radio buttons per row and one button, "Save the sorting", for the
  whole table (`Franchises::Directory#sort`). The form sends, beside each
  choice, what the page showed for the row, and a save writes only a
  person's word: a row they changed, and the preselected proposal of a row
  nobody had sorted. A row they left as the page showed it is not written,
  so a page loaded earlier never puts back what another person saved
  since; an unsorted row somebody sorted otherwise meanwhile stays, and the
  message names it. A value that is neither main nor side, or a form that
  does not say what its page showed, saves nothing. A franchise that has
  the standing already keeps who said it.
* **The proposal** is what the form preselects for a franchise nobody
  sorted: `main` where the shop has 5 or more products of the franchise
  (`Imports::Standing::PROPOSE_MAIN_FROM`), otherwise `side`. The number is
  what the latest reading of the shop's references counted for the
  franchise's entry (the tally of its products' categories, so a product
  without a category is not in it); the page asks the shop nothing. It is a
  hint: nothing is stored until a person saves, and the page says so.
* **A new franchise** is "not sorted". The page lists proposed franchises
  first, then confirmed ones the shop has no entry for, then the other
  franchises nobody sorted, then the rest, each group by name.
  "Confirm" of a proposed franchise asks for main or side beside the
  category, with `side` preselected (as built, not the owner's words); such
  a row has no radio buttons of the table's form, and the page counts as
  "not sorted yet" only the rows that form can save.
* **A merge** keeps the remaining franchise's standing. Where nobody
  sorted the remaining one, it takes the merged franchise's, with who said
  it and when, so that merging the only main franchise away does not end
  the distance of side products unsaid. Where one was main and the other
  side, the message says which holds and where to change it.

No model, count, title or character sorts a franchise or a product, and no
migration, seed, task or reading of the shop sets a standing. The standing
is in no step's input, is not part of the plan and is never sent to the
shop; the API, the feeds and the MCP endpoint do not carry it. Saving the
sorting changes the directory alone: no product's state changes, nothing is
run or queued. Setting one product apart is a decision, so a dry run made
before it is no basis for a write any more (`Shopify::Preview`).

## The scheduled run

`bin/rails imports:automate` is the entry point for Heroku Scheduler, every
hour, in a one-off dyno of its own like `suppliers:sync`
([`HEROKU_DEPLOYMENT.md`](HEROKU_DEPLOYMENT.md), section 17, "The scheduled
run", and the checklists "Switching on stage 1 of the scheduled run" and
"Switching on stage 2 of the scheduled run", and "Switching on stage 3 of
the scheduled run"). Nothing in the repository creates that entry.
`bin/rails ops:check` says, from the environment and the database alone,
what stages 1, 2 and 3 still lack. What a run does is the
stage the owner set, on the settings page or on the app (owner, 2026-12-10):

| `IMPORT_AUTOMATION` | What a run does |
| --- | --- |
| `off`, the default; unset; any other value | Nothing. It says so: the event `import.automation_off` and the task's output name a value that is not a stage (a stage of a later version included). No run is recorded. |
| `dry_run` | Prepares what is new and what is due again, then reads what a push would do for the ready products whose dry run is due. It creates, completes and activates nothing and writes nothing to Seal; it writes the stock only under its own switch (below). |
| `drafts` | What `dry_run` does, and then creates the new products nothing stands in the way of as drafts, in the shop `IMPORT_AUTOMATION_SHOP` names, within its limits (see "The drafts"). It creates and does nothing else: no completion, activation or price; the stock only under its own switch. |
| `activate` | What `drafts` does, and before its preparation activates the drafts the scheduled run created itself, once they have waited `IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS` and are what was planned, within its own limits (see "The activations"; owner, 2026-12-17, #29). Customers see them. |

The stock is no stage (owner, 2026-12-16, #30): where the owner switched
`IMPORT_AUTOMATION_STOCK` on, on the settings page or on the app, a run in
any stage first keeps the stock of the variants the import keeps, in the
shop `IMPORT_AUTOMATION_SHOP` names, within its own limits (see "The stock,
by itself"). The stage `off` stops it too. The switch is off after the
merge.

Only the owner sets the stage, on the settings page (an administrator marked
as owner, on its confirmation page with the password) or on the app; never
code, a seed, a migration, CI or a development environment (`AGENTS.md`). A
run reads the stage again before each product and each dry run: a stage set
to `off` on the settings page while a run works ends the run there (the note
`stage_off`; the rest waits), and `drafts` set back to `dry_run` creates no
further draft. For what it may write, a run keeps the stage it started
with: one that started in `drafts` activates nothing, and `activate` set
back to `drafts` activates no further draft. The stock's switch is read the
same way, before each product. Model work switched off there holds from the
next product. Each stage names what it does: `drafts` and `activate` create
drafts, only `activate` activates (`FeedSettings::IMPORT_AUTOMATION_DRAFT_STAGES`,
`…_ACTIVATE_STAGES`); a value that is no stage of this version counts as
`off`. A release before #29 reads `activate` as off: set the stage to
`drafts` before rolling back below it ([`HEROKU_DEPLOYMENT.md`](HEROKU_DEPLOYMENT.md),
section 13).

### What a run takes

`Imports::Automation::Selection` says which, from the database alone:

* **New listings**: extracted (`published`), not delisted, not taken into
  the import yet, and first seen by the feed on or after
  `IMPORT_AUTOMATION_SINCE`, a day in the business time zone
  (`BUSINESS_TIME_ZONE`, Europe/Berlin by default). "First seen" is
  `products.first_seen_at`: the catalog scan (or the manual import) that met
  the listing sets it once, a merge of two rows for one listing keeps the
  earlier, and nothing moves it later. `published_at` is when the details
  were extracted, which can be much later than the listing appeared. Without
  the start date no new listing is taken in, and the run says so. A
  `suppliers:initial_sync` reads older catalog pages, and the listings it
  finds are first seen then: move the start date past such a sync, or those
  of them that are not old at first sight count as new.
  A listing that was **old at first sight** is not taken: its first picture
  was uploaded more than 7 days before the feed first saw it
  (`Product::OLD_AT_FIRST_SIGHT`; #114; [`ARCHITECTURE.md`](ARCHITECTURE.md),
  "The date of the first picture"). It is one a person imported by its
  address, or an older one the synchronisation met late, and a person
  prepares it from its page. The supplier catalog lists them: "More filters",
  Attention, "Older when first seen"; after a synchronisation that stood
  still for more than 7 days, what is new from its first days is among them.
  This only narrows what the run takes: a listing without the date of a
  first picture is taken as before.
* **Prepared products whose steps are due again**: what a run of the
  pipeline would do something for now (`Imports::Pipeline#due_step`, the
  same walk over the steps and their fingerprints as a run, without running
  anything): a step that was interrupted, whose input changed, that failed
  with attempts left, or that waits for something that can come (an
  exchange rate, model work that may be asked again). Not due: a step that
  succeeded for its input, one that failed as often as allowed, one that
  waits for model work while none may be asked, and one its product's own
  budget stopped. Least recently worked on first. A product a person queued
  a preparation for is left to that run. The products are loaded and asked 50
  at a time (`Selection.in_slices`; #151), and only their IDs are kept, so
  that a run's memory does not grow with the products that are due; the
  checks of the drafts and of the activations (`DraftCheck`,
  `ActivationCheck`) load theirs the same way.
* **At most `IMPORT_AUTOMATION_LIMIT`** (10) in all, newest listings first.
  While both kinds wait, half of the limit (rounded down) is kept for the
  products due again and the rest goes to the new listings; what one kind
  does not use, the other takes. The rest waits for the next run.

Holds, exclusions and open review cases are not looked at here: the
pipeline obeys them, whoever starts it. A delisted listing is not taken in
as new; a prepared product whose listing was delisted later is taken up
again (its eligibility input changed), so that the pipeline excludes it.

### What a run does

1. Reads the stage. Off: nothing more.
2. Takes the run's lock (`Imports::Automation::Lock`, a PostgreSQL advisory
   lock). A run that finds it taken records itself as `skipped` and does
   nothing. A run still recorded as `running` belongs to a process that died:
   it is closed as `interrupted`.
3. Records the run (`import_runs`, `running`).
4. Where the stock is released: keeps the stock (see "The stock, by
   itself"). A refusal by the supplier there ends the run.
5. In the stage `activate`, where the supplier did not refuse: activates
   the drafts that are due (see "The activations").
6. Prepares the products the selection took, one after the other, through
   `Imports::Runner`, under each product's lock as before. Model work only
   under `IMPORT_AI_ENABLED` and within the budgets that exist: a daily or
   monthly budget that is used up when the run starts means no model is
   asked at all; one used up during the run means the rest is prepared
   without it. Either way the steps that need a model wait, and the run
   says why (`ai_stop`). A change of quantity, availability or price asks no
   model: none of them reaches the input of a step that asks one. The step
   `successor` is part of the preparation: where the owner switched it on
   (`IMPORT_JOIN_SUCCESSORS`), a run joins a successor listing by itself
   where everything agrees, and leaves a product of the shop alone that a
   person is at (`successor_busy`; see "A successor listing").
7. Stops at its time box (`IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS`, 40
   minutes, below the hourly interval): what was not reached waits for the
   next run. A supplier that refuses access ends the run (`AGENTS.md`,
   rule 7).
8. Makes the dry runs that are due (below).
9. In the stages `drafts` and `activate`, where the dry runs did not stop
   and the supplier did not refuse: creates the drafts (see "The drafts").
10. Finishes the record: how it ended, the counts, the model calls and their
   cost, what it said; and logs `import.automation_finished`.

A run that is stopped (SIGTERM at a restart, Ctrl-C) records itself as
`interrupted`; a step it left `running` runs again in the next run.

### The dry runs

`Imports::Automation::DryRuns` reads what a push would do for each ready
product nobody holds whose dry run is due: the product's latest push is not a
dry run, is older than `IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS` (24), is older
than the product's last preparation, change or decision, or was blocked
before it read the product (`product_busy`, `references_missing`,
`references_outdated`) or because the shop's products were not read completely
(`shop_not_read`). Products without a dry run first, then the oldest;
at most `IMPORT_AUTOMATION_LIMIT` a run.

A dry run is the path of a person's preview: `Shopify::Push` without a
write, with clients that read, recorded in `shop_pushes` with `scheduled run`
as who. It counts as would create, would complete, blocked (something stands
in the way, recorded with the reason), or nothing to send.

* **A person comes first.** Under the product's lock, so that neither can
  come between the check and the dry run, a product is left alone when a
  person asked for a dry run or a write that is still waiting, a push of a
  person is younger than a preview may be confirmed in (30 minutes), or a
  person queued a preparation. A person's preview that may be confirmed is
  therefore never followed by a dry run of the schedule, which would make it
  unconfirmable. A person who asks for a preview while the schedule's dry
  run of the product is running (a few seconds) gets "The product is being
  worked on right now".
* **A dry run a person's POST queued counts as a person's** (#97;
  [`SHOPIFY.md`](SHOPIFY.md), "The dry run without a click"): "Finish
  review", a decision or the end of a preparation a person queued reads the
  shop for that person, so the product is left alone for 30 minutes, as
  after a click on "Read the shop (dry run)". (It counts as a person's
  for the schedule; it is not a click, and lifts no doubt about a write
  of "Push & activate".) One POST queues at most one,
  and nothing queues one by itself, so the schedule is kept off a product
  only as long as a person keeps working on it. In the stages that create
  drafts, such a dry run that would create makes the product a candidate
  like one of the schedule's own (`DraftCheck#candidates`), and the run
  then makes its own dry run before it writes.
* **A person's write never rests on a dry run of the schedule**
  (`Shopify::Preview`). The confirmation page and the job refuse it ("The
  scheduled run made this dry run: read the shop yourself before a write.");
  a person reads the shop in the section "Shop" and confirms that. "Push &
  activate" (#97; [`SHOPIFY.md`](SHOPIFY.md), "Pushing from the admin
  interface") may be offered on a dry run of the schedule, since that is
  what the page showed: the job then makes the person's own dry run first,
  and the write rests on that one, and only where it shows what the
  schedule's showed. The other
  way round, the scheduled run's write in the stages `drafts` and `activate` rests on a dry
  run it made itself, and never on a person's ("A person made this dry run:
  the scheduled run writes on its own dry runs only.").
* **Without the shop's credentials** no dry run is made and the run says so
  (`shop_not_configured`); the preparation is done all the same. A product
  whose instalment plan belongs to Seal (a pre-order) gets no dry run
  without Seal's token (`seal_not_configured`).
* **The first request** is one query that says whether the shop answers at
  all. The shop's references are read again (queries only, as
  `bin/rails shopify:references` does) when they are older than a plan
  accepts minus the time box, so that no plan of the run is refused for
  them. It is the reading every push makes where they are too old
  (`Shopify::ReferenceReading`; [`SHOPIFY.md`](SHOPIFY.md), "Read again by
  a push"), and the run's only one: its dry runs do not read them again
  (owner, 2026-12-11). One that finds them too old after all (a run past
  its time box) is blocked, says so, and is made again by the next run.
* **A refusal of access, a throttle the client could not wait out, an
  answer it could not use, or a failure of Seal** ends the dry runs of the
  run (`shop_stop`: `shop_refused`, `shop_throttled`, `shop_unreadable`,
  `seal_failed`); the run then ends as `blocked`. The preparation is done by
  then. A dry run that broke off is recorded like any other, with the
  shop's message, and counts as the product's reading: it is made again
  after `IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS` or after a change, not every
  hour.
* **Where the shop's products were not read completely** (`shop_not_read`;
  [`SHOPIFY.md`](SHOPIFY.md), "How the shop is asked"), the run notes it and
  reads them no further: it makes no further dry run of a product to create,
  complete or activate, and all of them are due at the next run. That is no
  stop and does not make the run `blocked`. The stock run goes on without that
  reading: it cuts to 0 and lowers, and refills wait. Its write takes over
  that its dry run went without it.
* **The supplier's listing is read again** where a dry run of a product it
  would create needs it for the starting stock, as a person's dry run does
  ([`SHOPIFY.md`](SHOPIFY.md), "The starting stock"; owner, 2026-12-11):
  through the synchronisation, at most `IMPORT_AUTOMATION_LIMIT` listings a
  run (`listings_read`). Where the limit is reached, the supplier refused a
  reading (`reading_refused`; the run then ends as `blocked`) or another
  synchronisation of the supplier held its lock (`reading_busy`), the run
  reads no further listing: the dry runs go on, and the stock of a product
  whose listing was not read stays undecided, with the run's reason in
  `stock_undecided`. A supplier that refused its latest synchronisation is
  not asked at all (`reading_held_back`). Its dry runs stay dry runs,
  whatever they read: no person's write rests on them.

What a dry run costs the shop, in queries (no mutation is ever sent):

| What | Queries |
| --- | --- |
| A run with nothing due | none |
| A run with dry runs due | 1 (the scopes the app was granted: whether the shop answers) |
| The references, about once a day, at most once a run | those of `bin/rails shopify:references` |
| A dry run of a new product | 1 (scopes) + up to 3 (its SKUs, its title, its studio and character) + 1 per entry it would create (a studio the shop lacks). Before the draft of such a studio is written, and once more in the write: 1 per 250 studios of the shop |
| A dry run of a product the shop has | the same, + its state: 2 (the product, the first page of its images), + 1 per further page of images, + 1 per language it is translated into |
| A pre-order whose plan belongs to Seal | + Seal's rules, page by page until a page brings nothing new, and the rule: GET requests only |

What the dry runs cost the supplier: nothing, unless a product they would
create has a listing whose last reading is older than
`STOCK_SUPPLIER_MAX_AGE_HOURS` (72 hours). Then one reading of the
synchronisation per such listing, at most `IMPORT_AUTOMATION_LIMIT` a run:
the listing's page and, at FNC, two option-price requests per variant (at
most 24), each after the supplier's request interval (10 seconds at FNC),
and the checks of gallery images it has not seen. The time box is checked
before each dry run, so a run goes past it by at most one product's
reading.

### The drafts

In the stages `drafts` and `activate` (owner, 2026-12-10: the automation also pushes
products that have no problem; #28) the run creates, after its dry runs,
the new products nothing stands in the way of, as drafts, through
`Imports::Automation::Drafts`. It is the third place that builds a client
that may write (`AGENTS.md`; [`SHOPIFY.md`](SHOPIFY.md), "The push"), and
`Imports::Automation::Run` is its only caller: in the task's process, under
the run's lock, one product after the other. No job and no recurring task
calls it.

**What it creates.** A product it would create is a ready product nobody
holds, eligible, without a product in the shop, whose listing the feed first
saw on or after `IMPORT_AUTOMATION_SINCE` (in the business time zone, as the
new listings the run prepares) and whose latest dry run would create
(`Imports::Automation::DraftCheck#candidates`), newest listing first. A
product prepared from an older listing, which a person may have left
unpushed on purpose, is not the schedule's, nor is one whose listing was old
at first sight ("What a run takes"), and without a start date no
product is created. The page of the scheduled runs and the daily report
count by the same rule.
For each, under the product's lock, `DraftCheck` says whether it waits for
a person:

| Code | It waits because |
| --- | --- |
| `not_ready` | It is no longer ready, is held, or is not eligible (not counted as waiting). |
| `side_waited_out` | It is a side product that waited 14 days for its turn: the run no longer creates it, and a person decides ("The distance of side products"). Asked second, before every other reason, so that the product stays on its list whatever else is open; its sentence names the other reason too. |
| `old_at_first_sight` | Its listing was old at first sight ("What a run takes"). `candidates` leaves it out already (not counted as waiting); asked again under the lock, because the run's own dry run may read the listing again and date its first picture. |
| `in_shop` | The shop has it: completing it is a person's push (decision D). |
| `attempted` | The scheduled run set out to create it before: a second attempt is a person's push. |
| `person_at` | A person is at it: a waiting request, a push of theirs younger than 30 minutes, a queued preparation. |
| `person_write_failed` | A person's write of it failed: it is theirs to settle. |
| `successor_open` | A successor listing is proposed for it, on either side. |
| `variant_values_from_model` | A model named an edition or a colour of an active variant, and `IMPORT_AUTOMATION_MODEL_VARIANTS` is off (decision B). A value a person set passes. |
| `version_lines_from_model` | A line in use that says what a letter stands for is a model's words from the photos (#117), and `IMPORT_AUTOMATION_MODEL_VARIANTS` is off. A line a person wrote passes. |
| `no_dry_run` | Its latest push is no dry run. |
| `dry_run_blocked` | Its dry run found something in the way (`sku_in_shop`, `title_in_shop`, `similar_in_shop`, also where the shop has the statue under a shorter or differently written name, #104; `stock_undecided`, `preparation_due`, an entry the shop lacks, …). |
| `not_a_creation` | Its dry run would not create it. |
| `step_not_planned` | A step of its dry run could not be planned: Seal without exactly one rule of the name, a group this app cannot fill, or Seal could not be asked. |
| `draft_would_lack` | Its dry run noted something other than `selling_plan_through_seal`, `other_statue_in_shop` and `studio_to_create` (`DraftCheck::NOTES_THAT_PASS`, an allow-list): a missing translation, metafield, type or warehouse location, an instalment plan a person adds, a missing scope (`write_metaobjects` for a new studio included), a new listing that is sold out, or any note added later. |
| `studio_alike` | Its studio is new, and the shop has one of nearly the same name ("A new studio" below). The sentence names the shop's studio. |
| `preparation_due` | A step whose result is sent with the creating write would run now (`Imports::Pipeline#due_for_creation`: the lines of the letters, #117; the content review, #120, where a step found a picture that is not the reviewed file or the listing's images changed): the run prepares the product first and creates nothing without what the step writes. Asked for a product nothing else but its turn (the row below) holds back; a dry run made while the step is due is blocked for the same and shows as `dry_run_blocked`. |
| `side_distance` | It is a side product whose turn has not come: the run passes it over, and creates it once three main products went out or a day passed ("The distance of side products"). |

**What the lists say of a ready product** the shop does not have (#158;
`Admin::ShopOutlook`) follows from the same check. It is "Planned" where
nothing holds it, or only what ends without a person:
`DraftCheck::BY_ITSELF`, which is `no_dry_run` (the run makes one),
`preparation_due` (the run prepares it), `side_distance` (its turn comes, or
after 14 days it is a person's) and `person_at` (it lapses after minutes).
For every other code it is "Ready, waits for you", with why. The list is an
allow-list: a code that is added later waits for a person until it is named
there. As built, not the owner's words:

* `DraftCheck.resting` is asked first. While the run creates no product (its
  stage, no shop named, an administrator's stop, no first day) no product is
  planned, and each names that as why.
* The lists read `DraftCheck#line_verdicts`: the walk of `#verdicts`, and
  after it every other ready product of a listing the run takes, one without a
  dry run or whose latest would not create it. They come last, so that they
  stand in no side product's way.
* The numbers on the supplier catalog's tabs need no reason, and are asked on
  every page: `DraftCheck#going_on` (#171) gives the IDs that nothing holds or
  only what ends without a person. It asks the same refusals in the same
  order, but for the last two, `preparation_due` and `side_distance`: both end
  without a person and nothing is asked behind them, so that leaving them out
  changes a reason and never the word. A code that is asked behind them, or
  one of the two that comes to wait for a person, ends that; the spec compares
  both ways over every code.
* `person_at` and `no_dry_run` can hide what a person has to settle: a dry run
  a person made minutes ago is "somebody is working on it" also where it found
  the SKU in the shop. For these two the lists name what the database says
  already behind them. The run's own walk and the pages that count by it name
  the first reason, as before.
* A ready product the run never takes, because its listing is from before the
  first day, was old at first sight or is gone, says so (`DraftCheck::APART`).
* No run and no writer reads any of this.

What the word does not know: that Shopify's or Seal's credentials are
missing or the shop refused, how many products the run's limits leave for the
next run, that a write of the day failed (`doubt_today`), and that a listing
closed since the product was prepared, which the run's own dry run finds. And
some of what blocks a dry run the run settles by itself later (a stock that
was undecided because no reading was fresh, a shop that could not be read):
such a product waits for you until then. A person's write that was refused
without a word on the product (`DraftCheck::NOT_CARRIED_OUT`: something
changed since the dry run, somebody else was at it, the push was not
confirmed or not released) does not make it wait.

The write rests on a dry run of this run: the product's latest push where
this run made it, at most 10 minutes ago (`Drafts::FRESH`), never one of an
earlier run however young, or
one the run makes now (`DryRuns#make_for`, which may read the listing again
within the run's limit). A product whose dry run is not the run's own and
fresh, or that waits for one of the reasons above after it, is left
(`drafts_left`); nothing ends. The write is `Shopify::Push` as it is, told
the dry run it rests on (`confirms:`), so that the push checks it again
under the lock (`Shopify::Preview`: the latest push, no decision or run
after it, the same plan). It sends what a person's push of the product
sends, in the same order, creates the product as a draft with its starting
stock, links it at once (`shop_products`, `linked_by: "scheduled run"`) and
reads it back. The write asks the supplier nothing: the dry run before it
read the listing where that was due; a reading that became too old in
between leaves the stock undecided and the write blocked.

**A new studio.** A studio the shop lacks is created with its product, as a
person's push creates it: its name and nothing else, right before the
product (owner, 2026-12-27, #159: "Ja, Automatik soll fehlende Studios
selbst anlegen"; until then such a product waited, decision E of #28). No
other kind of entry is created. How the run keeps from creating a second
entry for one studio is as built, not the owner's words:

* **A name that is nearly the same waits for a person** (`studio_alike`).
  The supplier's names carry typing errors and variants. What counts as
  nearly the same is a rule of code (`Shopify::StudioNames`;
  [`SHOPIFY.md`](SHOPIFY.md), "A studio under another spelling"). If it is
  the same studio, a person writes the shop's spelling into the field
  "Studio / manufacturer"; if it is another one, they push the product, and
  that creates the studio.
* **The shop's studios are read anew** (`Shopify::StudioCheck`), every one,
  to the last page, since the stored reading may be hours old: before the
  attempt's row, and again as the last request before the entry is created.
  What the first reading finds is kept in the stored references, and the
  product gets a new dry run: where the shop has the studio by now, that
  dry run takes it and the product is created in the same run; where the
  shop has one of nearly the same name, the product waits. Neither uses the
  product's attempt. What only the second reading finds, seconds later,
  blocks the write (`studio_in_shop`), and the attempt is used.
* **A reading that does not end, or fails, creates nothing.** At the first
  reading no attempt is used. A list that does not end: the products with a
  new studio are left (`drafts_left`, the run's note `studios_not_read`) and
  taken again by the next run, and the others go on. A shop that refuses or
  fails: the run sends it nothing further (`shop_stopped`). At the second
  reading the attempt's row is written, so the attempt is used. Either way
  the write is blocked (`studio_in_shop`) and the run creates no further
  draft (`write_blocked`). Nothing was sent, so nothing is in doubt: the
  next run of the day creates drafts again, and a person may push the
  product at once.
* **A stop holds here too.** The gates ("The stops" below) are asked before
  the first reading and once more after it, before the attempt's row.
* **Two products of one new studio** share one entry. The first one's push
  creates it. The dry run of the second no longer says what a push would
  do, so the run makes it anew before the attempt's row
  (`Drafts#outdated?`; the same holds whatever else changed the plan): it
  is created in the same run, or, where a limit is reached, in the next.
* **An entry whose product then failed stays** in the shop and in the stored
  references, and the push's step `create_entry` names it. The next push of
  a product of that studio, a person's or the run's, takes it.
* **The app without the scope `write_metaobjects`**, or a type of entry that
  needs more than a name, shows in the dry run: no attempt is made.

**The limits.** At most `IMPORT_AUTOMATION_DRAFTS_PER_RUN` (3) a run and
`IMPORT_AUTOMATION_DRAFTS_PER_DAY` (10) a business day
(`BUSINESS_TIME_ZONE`), counted by attempts, not by successes (decision A).
The first live run uses 1 and 1. No product is begun after the run's time
box or later than 45 minutes into the run (`OneWrite::LATEST_START`); a write
that has begun is finished. What qualified and was not reached waits for
the next run (`drafts_waiting`).

**The stops.** Before every product the run reads again:

| Code | What ends the writes |
| --- | --- |
| `stage_changed` | The stage is not `drafts` (any more). |
| `shop_not_named` | `IMPORT_AUTOMATION_SHOP` does not name the configured shop. |
| `stopped_by_person` | An administrator stopped the drafts (`automation_stops`). |
| `doubt_today` | A draft of this business day failed, or its outcome is not known. |
| `shop_stopped` | The shop or Seal stopped the run's dry runs. |
| `supplier_refused` | The supplier refused the reading of a listing in this run, also one a dry run of the drafts asked for: nothing further is written in the run (`AGENTS.md`, rule 7), and the run is `blocked`. |
| `write_incomplete` | A draft does not read back as complete (an image still processing): the next run writes again. |
| `write_blocked` | A write was blocked (its dry run no longer held, the stock became undecided): the next run writes again. |
| `write_failed` | A write failed, or the shop's client met an error: no further draft is created this business day, and the run is `blocked`. |

The two limits and the time are notes, not stops. The stop of an
administrator is the button "Stop the scheduled run's writes" on `/admin/import_runs`
and on the panel of the page "Products": read from the database before
every product, so that it also holds a run that is going, and in force
until an administrator releases it. It only stops: releasing it gives back
what the stage allows, never more. Who pressed it is kept in its row, never
in a log.

**One attempt per product, ever.** Before anything is sent, the attempt is
a row of `scheduled_drafts`, committed outside any transaction; its outcome
(`done`, `incomplete`, `failed`, `blocked`, the push's status) is written
once the write returned, in an `ensure`. Where the write raised or the
shop's client met an error, the outcome is `failed` whatever the push says,
since the run ends the day's writes on it, and the next runs of the day go
by the row (`doubt_today`, #88); the row's push still shows what the push
recorded. A product with a row is never
attempted again by the run, whatever came of it. A process that died during
the write (a signal: Heroku stops a dyno with SIGTERM) leaves the row open;
the push records what it had sent as `failed`; the next run closes the row
as `unknown`, notes `draft_unknown`, ends as `blocked`, and creates no draft
that business day. A draft that was created and not linked (the answer
never came) stands in the way of its product's next dry run (`sku_in_shop`,
`title_in_shop`): a person looks in the shop and links it. Each write reads
the shop's products itself (docs/SHOPIFY.md, "How the shop is asked"), so of
two new products for one statue the second finds the draft of the first
(`similar_in_shop`) and is not created. This assumes that the shop lists a new
product at once, which was not checked against the live shop. The guard for
it: where the list lacks a product the import created within the last hour,
the reading is not complete (`shop_not_read`), and nothing is created on it. A
write that is blocked for this is the product's one attempt all the same: a
person pushes it. A draft the run created and left unfinished (Seal failed
after the creation, an image that failed) is linked, so every later push of it
is a completion: a person's (decision D).

**Who it contacts.** The shop, with queries for the dry run and the
mutations of the creation; Seal, to append a pre-order to its rule, as a
person's push does. Not the supplier, in the write.

### The distance of side products

Side products are not created several in a row (#121; the setting per
franchise and the list a person decides: owner, 2026-12-23: "Ja, so eine
Einstellung pro Franchise finde ich gut. Und aus der Stau-Liste nichts
veröffentlichen, das entscheide ich dann manuell"). Whether a product is
main or side is `Imports::Standing` ("Main and side");
`Imports::Automation::Spacing` says whether a side product may go now, from
the database alone. The rule only holds back: it never makes the run create
anything, and every check and limit of "The drafts" stays.

**The rule.** It holds once a person sorted at least one franchise as main;
until then the run creates as before. Then the run creates a side product
only where

* no side product went out in the last 24 hours, or
* at least 3 main products went out after the last side one.

A main product is never held. The numbers are constants of the rule
(`Spacing::MAINS_BETWEEN`, `SIDE_EVERY`, `WAIT_LIMIT`), not settings.

**What went out.** The products the import created (`shop_products` with
the origin `created`, by the time of creation and then the ID): the
scheduled run's and a person's alike, so a side product a person pushes
closes the turn for the next. A product the shop had before does not count.
Main or side is read now, so a franchise a person sorts anew counts as what
it is. An attempt of the run whose outcome is not known (`scheduled_drafts`
open, `failed` or `unknown`) counts as a side product that went out where
it was one, also once a person found the draft in the shop and linked it,
and does not count as a main product: in doubt, more distance. A day is 24 hours, not a
calendar day.

**What the rule counts, and what it does not promise.** It counts
products as they are created, as drafts, not as they go live: the
activation knows no main or side. So two side products can still stand
next to each other in the shop where the main drafts between them were not
activated yet, a person's drafts above all (the run activates only its own;
"The activations"). And where no main product is created, the 24 hours
alone open the gate: one side product a day, one after the other.

**What the run does.** It takes the candidates newest listing first, as
before. A side product whose turn has not come is passed over
(`side_distance`): no dry run of the drafts, no reading of its listing, no
attempt, nothing against a limit, and the run goes on with the next
candidate, so main products behind it are created. The run counts what it
passed over (`drafts_spaced`) and says so in a note. The distance is asked
last, after every other reason of the product, and again before the
attempt's row.

**The wait.** The first time the run passes a product over, it writes since
when it waits (`draft_waits`, one row per product; `Drafts` is its only
writer, and no row is ever changed or deleted). From 14 days after that
moment the product is `side_waited_out`: the run creates it no more,
whatever the distance says, also while no franchise is main. From then on
it is a person's, product by product (owner, 2026-12-23: "Und aus der
Stau-Liste nichts veröffentlichen, das entscheide ich dann manuell"):
nothing hands the list back to the run in bulk. What ends it:

| A person | Then |
| --- | --- |
| pushes the product | It is created like any product; a person's push is never held back. |
| pauses or excludes it | It leaves the list. |
| marks that product itself as a main product ("Main or side" on its page) | The run creates it at its next turn, like any main product. |

Sorting its franchise as main does not end it, nor does a merge into a
main franchise or another franchise for the product: the product then
counts as main for the distance of the others, and still waits for its
person. Its page says so beside "Main or side", in every stage, and the
page "Franchises" says so under "Main or side". There is no button that
puts a product back in line, and no time limit moves: a product a person
marked as main and hands back to its franchise later is a person's again.
The 14 days count from the first pass-over whatever happened in between (a
pause, a reason that held the product for a while).

A product that waited out stays on its list ("side product that waited 14
days, yours to decide") until a person decides, also where something else
is open by then: its dry run is blocked because the pre-order closed, a
translation is missing, somebody is at it. `side_waited_out` is asked
before those reasons, its sentence names the other one ("Something else is
open too: …"), and `DraftCheck#verdicts` lists such a product after the
candidates although its latest dry run would create nothing.

**The dry runs.** The run makes no dry run for a product that waited out:
it would never create it, and a person's button makes one
(`DryRuns#due_ids`). A side product the run passed over keeps its dry run
fresh like every candidate, but after all the others, so that it does not
cost a main product its place within the run's limit.

**What the pages count.** `DraftCheck#verdicts` walks the candidates in the
run's order and counts each product it lets through as created: of four
side products in line, one is "would be created" and three wait; a side
product behind three main ones is "would be created" with them. The page of
the scheduled runs, the filters of Products ("side product, its turn has
not come", "side product that waited 14 days, yours to decide") and the
daily report read that. A product's page says the sentence beside "Main or
side" where the run passes the product over, in a stage that creates
drafts. The sentence says only what is so: which products were created
since the last side one, which stand before it in line, and of an attempt
without a known outcome that it is one. A row of Products names "main
product" or "side product" while the rule holds; the page "Franchises" says
whether the run keeps the distance now, and that it creates nothing by
itself, and why, where its stage creates no drafts, no shop is named for
its writes, an administrator stopped them or the first day of new listings
is not set (`DraftCheck.resting`, which the daily report and `ops:check`
read too).

**The dashboard, the daily report and `ops:check`.** Three numbers, each
from one reader: the side products that wait for their turn
(`DraftCheck#summary`, the walk above); those that waited out their 14 days
and are a person's (`DraftCheck#waited`, one query that gives exactly the
products the walk calls `side_waited_out`;
`Admin::ShopNumbers#side_waited_out`); and the franchises nobody sorted
(`Admin::ShopNumbers#franchises_not_sorted`, the number the page
"Franchises" says, `Admin::FranchiseList#unsorted`). The dashboard has a
row "Side products that waited 14 days", which leads to Products'
filter (it is opened by a link and is not among the filters to choose there,
so `ops:check` names the dashboard's row), and a row "Franchises not
sorted", which leads to the sorting. The daily report has the section "Side
products" ("The daily report"), in a stage that creates drafts, and
`ops:check` one line. While no franchise is sorted as main the rule does
not hold, and a number of the sorting would mean nothing: each of the
three says that in a sentence, with where to change it, and gives no
number of the franchises. On the dashboard the sentence stays until a
franchise is main, also where every franchise is sorted as side or only
proposed ones are left. What waited out is counted all the same: it is a
person's whatever the rule does now. While the run creates nothing by
itself (`DraftCheck.resting`), the report and `ops:check` say that and why,
not that side products are created or wait for a turn.

**What it leaves alone.** The activation (`Imports::Automation::Activations`)
knows no main or side: a draft is activated as before. The preparation and
the stock are untouched. Nothing is sent to the shop for it, no model is
asked, and the supplier is not contacted.

### The activations

In the stage `activate` (owner, 2026-12-17, #29: a fourth stage, not a
switch of its own) the run does what the stage `drafts` does and, before
its preparation, activates the drafts it created itself, once they have
waited and are what was planned, through
`Imports::Automation::Activations`. It writes through
`Imports::Automation::Writer`, the third place that builds a client that
may write (`AGENTS.md`; [`SHOPIFY.md`](SHOPIFY.md), "Activating a draft"),
and `Imports::Automation::Run` is its only caller: in the task's process,
under the run's lock, after the stock and before the preparation, one
product after the other. No job, webhook or recurring task calls it, and a
run that started in another stage activates nothing, whatever the stage is
set to while it works.

**Which drafts.** `Imports::Automation::ActivationCheck` says it from the
database alone, for the run, the page of the scheduled runs, `ops:check`
and the daily report. A candidate is a prepared product whose
`shop_products` row has the origin `created` and was linked by the
scheduled run (the creating write of the drafts records its name), and
whose product a push last read as `DRAFT`. A draft a person pushed is a
person's to activate; one a person activated, archived or deleted in the shop
drops out at the next reading. Oldest draft first (`shop_products.created_at`,
then the ID), the drafts the run created before this release included
(decision C). A candidate waits where the first of these holds:

| Code | It waits because |
| --- | --- |
| `attempted` | The scheduled run set out to activate it before (`scheduled_activations`): a second attempt is a person's activation (decision E). |
| `on_hold` | A person paused or excluded the product, or its listing was joined into another product. Pausing is how a person keeps one draft back. |
| `not_ready` | It is not `ready` (a review case, a failed step) or not eligible. |
| `waiting_time` | The draft is younger than `IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS` (48), counted from `shop_products.created_at`. The page and the report say from when it is due. |
| `draft_in_doubt` | Its creation by the run is still open, or ended `failed` or `unknown` (`scheduled_drafts`), and no push of a person ended `done` since. A creation that ended `incomplete` is no doubt: the activation reads the images itself. |
| `person_at` | A person is at it (`Imports::Automation.person_at?`): a waiting request, a push of theirs younger than 30 minutes, a queued preparation. |
| `person_write_failed` | The product's latest write is a person's and failed: it is theirs to settle. |
| `successor_open` | A successor listing is proposed for it, on either side. |
| `preparation_due` | A required step of its preparation is due again (`Imports::Pipeline#due_step(required_only: true)`): it is prepared first, and a later run looks again. Right after a draft was created the step `variant_values` is due once (its variants are the shop's then); it runs again within an hour or two, long before the waiting time ends, so in practice it delays nothing. |
| `stock_unknown` | The shop has not stated the stock of a variant the import keeps: the daily run, or the stock run where it is released, reads it first. |
| `supplier_unknown` | What the supplier's listing says of a variant the import keeps is not known: never read, not read within `STOCK_SUPPLIER_MAX_AGE_HOURS`, or its last reading failed. The stock rule cuts nothing then, and the draft would go live with what the shop states: it waits until the synchronisation reads the listing (the conservative reading of decision F, review of #29). |
| `stock_to_lower` | The stock rule wants a lower number for a variant than the shop last stated (`Stock::Status`): the maintenance run lowers first (decision F). |
| `nothing_on_offer` | The stock rule leaves no variant a unit: sold out, closed or gone at the supplier and no own units, or the import keeps none of its variants (decision F). |

The four stock reasons are asked in this order: what is not known first
(the shop's number, then the supplier's state), since a cut and a unit on
offer are judged on known numbers alone.
| `activation_error` | The run's work for it broke off with an error this business day (`import_runs.activation_errors`): it waits until the next one. |
| `looked_at` | The run's latest activation dry run of it, younger than `IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS`, found something in the way or noted something that waits, and no push of a person, decision or preparation came after it. The page and the report name what it found. |

**The write** rests on an activation dry run the same run made of the
product at most ten minutes before (`ActivationCheck::FRESH`): the
scheduled run's, `planned`, sending something, its one step after the
readings the planned step `activate`, and noting nothing but what
`ActivationCheck::NOTES_THAT_PASS` names (`selling_plan_through_seal`,
`other_statue_in_shop`, the two the drafts pass). Every other note of a
plan, a completion or a push waits (`NOTES_THAT_WAIT`), among them
`similar_beside_link`: the shop has another product that may be the same
statue, and a person says whether it is (`notes_wait`; #104). What the
activation itself refuses stays in `Shopify::Push` and reaches the run as
a blocked dry run (`nothing_to_activate`, `not_created_by_import`,
`shop_product_missing`, `not_a_draft`, `draft_incomplete`, `draft_differs`,
`images_not_ready`, and every blocker of the plan); the write checks all of
it again against the shop, under the product's lock.

**One run, in order.**

1. An attempt a dead process left without an outcome is closed as
   `unknown` (`activation_unknown`); the run ends `blocked`.
2. The gates, before the first product and before each one; the first
   that holds ends the activations of the run (`import_runs.activate_stop`):

   | Code | Gate |
   | --- | --- |
   | `stage_changed` | The stage, or the stage the run started with, is not `activate`. |
   | `shop_not_named` | `IMPORT_AUTOMATION_SHOP` is not the configured domain. |
   | `stopped_by_person` | An administrator stopped the scheduled run's writes (`automation_stops`). |
   | `doubt_today` | An activation of this business day ended `failed` or `unknown`, or a draft did, or a draft's attempt is still open (decision E). |
   | `shop_stopped` | The shop is not configured, does not answer or its references could not be read, or a request of the run met a refusal, a throttle or an answer it could not use. |
   | `supplier_refused` | The supplier refused a reading in this run. |
   | `activate_run_limit`, `activate_day_limit`, `time_box` | The limits, counted by attempts (3 a run, 10 a business day; decision D), and the run's time box. |

3. Per candidate, oldest first, under the product's lock (not obtained:
   left): the check above; the activation dry run (`Shopify::Push` with
   `activate`, clients that read, the shop alone: not the supplier, not
   Seal), within `IMPORT_AUTOMATION_LIMIT`; nothing to send (a person
   activated it in the shop) or blocked: next; the check of the write and
   the gates again; the attempt's row, committed before anything is sent
   (one per product, never deleted); the write
   (`Writer#activation`, the push told which dry run it rests on), which
   sends the status `ACTIVE` and nothing else, once, and reads it back.

   | The write | What follows |
   | --- | --- |
   | `done` | Counted; on to the next. |
   | `blocked` | Nothing was sent; the run's activations end (`write_blocked`). |
   | `incomplete` | The shop accepted the status and does not show it; the run's activations end (`write_incomplete`). |
   | `failed`, an error, no push | The activations end for the business day (`write_failed`, then `doubt_today`); the run is `blocked` and the task exits 1. |
   | the process died | The row stays open; the next run closes it as `unknown`, which counts like `failed`. |

   In every case the product is `attempted`: the run never sends it a
   second status. A write that raised, or whose client met an error of the
   shop, counts as `failed`, whatever the push read back, and so does its
   attempt's row (#88).
   An error of one product's work outside its write notes
   `activation_error` and keeps that product back for the business day;
   the run goes on with the next draft, as the stock does. An error of the
   activations as a whole (outside one draft's work) ends them for the run
   (`activate_stop`: `activation_error`); the rest of the run goes on.
4. The run goes on as in the stage `drafts`: the preparation, the dry runs,
   the drafts.

**What the code shows.** The activation does not compare the stock: the
check holds back a draft that would go live with nothing to offer, that
offers more than the rule wants, or whose shop number or supplier state is
not known, from the database alone. A price that rose
after the creation makes the draft differ from its plan (`draft_differs`),
and it waits for a person's maintenance run. A pre-order's draft goes live
only once Shopify shows it in Seal's selling plan group (`draft_incomplete`
before). The activation compares the number of images, not their order. An
activation dry run of the scheduled run is the product's latest push: a
person cannot confirm it and reads the shop themselves.

**Who it contacts.** The shop, with queries for the dry run and
`productUpdate` with the status for the write. Not the supplier, not Seal.

### The stock, by itself

Where the owner switched it on (`IMPORT_AUTOMATION_STOCK`, owner,
2026-12-16, #30: "The scheduled run may write the stock by itself once the
owner switches `IMPORT_AUTOMATION_STOCK` on"), a
run in the stage `dry_run` or `drafts` first keeps the stock of the
products the import keeps it of, through
`Imports::Automation::Maintenances`, before anything else. The stock is no
stage: the switch holds in both stages that run and in none other, and
setting the stage back to `dry_run` does not stop the cuts (decision C).
Each write is a maintenance run of the stock (`Shopify::Push` with
`maintain` and `values: false`: no price, cost or discount, no warehouse
location but "Released in China" (below), nothing to Seal, the note
`values_left`), on a maintenance dry run
the run made minutes before, and every rule of the stock holds as for a
person's run ([`SHOPIFY.md`](SHOPIFY.md), "Stock"): the compare-and-set, a
fresh reading for a refill, no refill while units are on offer, the owner's
units first, closed or gone is 0 or the owner's units, an open successor
proposal holds the stock, a listing that could not be read keeps its stock,
no orders, the ledger, every mutation sent once. It writes through
`Imports::Automation::Writer`, the third place that builds a writing
client, with a Seal client that reads; `Imports::Automation::Run` is the
only caller, in the task's process, under the run's lock.

**What calls for a run** is `Imports::Automation::MaintenanceCheck`, from
the database alone: a product with a variant the import keeps
(`ShopVariant.managed`) for which `Stock::Status` says the rule wants
another number than the shop last stated. A refill counts only where the
plan, built from the database, lets it through (`Plan#refills?`: nothing
blocks it but the hold `stock_only`, or the open review of a product that
is active in the shop, #182). Every trigger (a sale, a
return, a person's change in the shop, the supplier sold out, delivers
again, states another number, closed or is gone, a purchase, a take-over, a
successor proposal opened, decided or lapsed, a stock given back) is a
change of that comparison: nothing signals a run, and a webhook starts nothing. The run
reads the shop's levels of the variants it keeps at its start
(`Stock::Reconciliation`, queries only), so that the comparison rests on
numbers minutes old, with or without a webhook subscription. Then it pairs
again what lost its pair with the supplier's listing, where that is certain
(`OlderProducts::PairAgain`; [`SHOPIFY.md`](SHOPIFY.md), "What the supplier
says"). It takes what
only cuts to 0 first (every variant due goes to 0, none is raised), then
what else lowers, then the rest; within each, the product it looked at
longest ago first, then by ID.

**A product that waits**, though something is due (the first that holds):

| Code | It waits because |
| --- | --- |
| `person_at` | A person is at it: a waiting request, a push of theirs younger than 30 minutes, a queued preparation. |
| `stock_in_doubt` | A stock write of the scheduled run failed, did not read back, or has no outcome, and no maintenance run of a person came after it: any push of a person with `maintain` started after the write, a dry run ("Check stock and prices") included, lifts it. Where it failed or has no outcome, a later reading of the shop that shows every number the write started from lifts it: the next run writes it anew (decision D). |
| `restless` | The scheduled run wrote its stock six times this business day: something else changes the number back, and a person looks. |
| `stock_error` | A run of this business day met an error in its stock work for the product outside a write (its dry run, the checks; `import_runs.stock_errors`): it waits until the next business day, so that it does not come first again every hour. |
| `looked_at` | The run's latest look at it, less than `IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS` ago, had nothing to send for a reason only a person lifts: blocked for `shop_product_missing` or `stock_location_unclear`, or noted `scopes_missing`, or `stock_location_changed`, `stock_item_missing` or `stock_not_at_location` for the variant that is due. |
| `supplier_refused` | Only a refill is due, and the supplier refused its latest synchronisation: nothing asks it again until one goes through (`AGENTS.md`, rule 7). |

**On offer, though the supplier no longer delivers** is a question of its
own beside these (`MaintenanceCheck#to_zero`): the products with a variant
the rule takes to 0 because the supplier sold out or the listing closed, and
of which the shop still offers units, whether the run takes them or they
wait for one of the reasons above. The dashboard shows them with what
happens next, and `/admin/imports?stock=to_zero` lists them. When the run
comes to such a product (`#to_zero_turn`) follows from the order and the
limits the run takes: "the next run" only where nothing before it can use
up the limit of a run or, for a product that changes more than cuts to 0,
of the day. So that a page need not load every variant, the database first
names those a rule could lower at all (`Stock::Status.may_lower`), and the
rule is asked about these. It reads the database and decides nothing.

**The write rests on its own dry run**: the scheduled run's, of this run,
at most ten minutes old, a maintenance run that is `planned`, would send
something, plans stock steps and "Released in China" and nothing else, and notes nothing but what
`MaintenanceCheck::NOTES_THAT_PASS` names (`plan_blocked`,
`stock_not_taken_over`, `stock_not_recorded`, `stock_location_changed`,
`stock_item_missing`, `stock_not_at_location`, `refill_waits`,
`supplier_unknown`, `successor_proposed`, `values_left`). Every other note waits for a person; a spec fails when a
note the maintenance run can make is in neither list. The push checks the
dry run again under the product's lock and sends nothing unless what it
would send is exactly what the dry run showed (`preview_outdated`).

**One run, in order.** (1) An attempt a process that died left open is
closed as `unknown`. (2) The gates, before the first product and before
each one; the first that holds ends the stock writes of the run
(`import_runs.stock_stop`, a note, `import.automation_stock_stopped`); the
limits and the time are notes only:

| Code | Gate |
| --- | --- |
| `stock_not_released` | The switch is off, or the stage is `off`. |
| `shop_not_named` | `IMPORT_AUTOMATION_SHOP` is not the configured domain. |
| `stopped_by_person` | An administrator stopped the scheduled run's writes. |
| `doubts_today` | Three stock writes of this business day ended `failed` or `unknown`, or `incomplete` with `differs_after_write` (the shop did not show what they wrote). |
| `shop_stopped` | The shop is not configured, does not answer, its references or its levels could not be read, or a request met a refusal, a throttle or an unusable answer. |
| `supplier_refused` | The supplier refused a reading in this run: nothing further is written in it. |
| `stock_run_limit`, `stock_day_limit`, `time_box` | The limits (the day's not for a product the rule only cuts to 0) and the run's time box. |

(3) The shop's levels are read. Where the shop refuses that reading,
throttles it past the client's wait or answers what cannot be used, the
run's stock writes end (`shop_stopped`) and the run sends the shop nothing
further: no dry run and no draft follow (`shop_stop`, as after such an
answer in a dry run; the run is `blocked`). (4) Per due product, under its lock: what
makes it wait (skipped without a request); its dry run, which for a product
that lowers asks the supplier nothing, and for a refill reads the listing
again within the run's limit of listings (`IMPORT_AUTOMATION_LIMIT`, shared
with the dry runs' readings for a starting stock; none of a supplier that is
switched off or refused its latest synchronisation, and none further after
a reading was refused or found another synchronisation's lock held);
nothing to send (`stock_nothing`) or blocked (`stock_left`): the next
product; the write's own checks and the gates again; the attempt
(`scheduled_maintenances`, a row committed outside any transaction before
anything is sent, never deleted); the write (`Writer#stock`); its outcome
on the row, in an `ensure`:

| The write | What follows |
| --- | --- |
| `done` | `stock_written`; on to the next product. |
| `blocked` with `preview_outdated`, or `incomplete` with `stock_changed_meanwhile` | Something came in between (a sale, a decision). Nothing was overwritten. On to the next product; the next run reads again. |
| `blocked` for anything else | Nothing was sent. The run's stock writes end (`write_blocked`). |
| `incomplete` with `differs_after_write` | The shop does not show what the run wrote: the product is in doubt, and the run's stock writes end (`write_differs`). It counts among the day's doubts: the third ends them for the day. |
| `failed`, an error, an error of the shop's client, no push | The product is in doubt; the run's stock writes end (`write_failed`); the run is `blocked`. The third of a business day ends them for the day. Where the write raised or the client met an error, the row reads `failed` whatever the push says (#88). |
| The process died | The row stays open; the next run closes it as `unknown`, which counts like `failed`. |

An error outside the write (the product's dry run, the checks) is caught
per product: the run notes `stock_error` with the error's class alone (a
message may carry data; `import.automation_stock_error`), records the
product in `import_runs.stock_errors`, where it waits until the next
business day (`stock_error` above), and goes on with the next product. An
error of the stock work as a whole (the closing of open attempts, the list
of what is due) ends the stock work of the run (`stock_stop`
`stock_error`, `import.automation_stock_failed`), and the run goes on with
the preparation, the dry runs and the drafts. Either way the run ends as
`failed`.

(5) The warehouse locations ("Released in China, by itself", below), where
nothing ended the stock writes. (6) The run goes on as before: the
preparation, the dry runs, the drafts. A
refusal by the supplier during a refill's reading ends the run, as one
during the preparation does.

**The limits** (owner, 2026-12-16, decision A): at most
`IMPORT_AUTOMATION_STOCK_PER_RUN` (10) products a run and
`IMPORT_AUTOMATION_STOCK_PER_DAY` (40) a business day, counted by attempts,
a failed one included. "A cut to 0 does not count against the day": a
product the rule only cuts to 0 (every variant that is due goes to 0, and
none is raised; `scheduled_maintenances.cuts_to_zero`) is not counted
against the day and is not held back by it, since the shop must not go on
selling what the supplier no longer delivers. Every other product counts:
a cut to a number above 0 (it still comes before what raises), and a
product that lowers one variant and raises another. The run's limit counts
every attempt. The first run against the live shop uses 1 and 1.

**No loop.** The run asks whether the rule wants another number than the
shop states, never whether something happened. Its own write moves both
sides at once: the ledger entry changes what is on offer, and the
read-back records the shop's new number. The webhook about that write
brings the number the read-back recorded already. Where the read-back
failed, the product looks due once more; the next run reads the level
first, sees the truth, and has nothing to send.

**The stop.** The button "Stop the scheduled run's writes" on
`/admin/import_runs` and on the panel of the page "Products" stops the
drafts and the stock alike, at once, also in a run that is going; a write
under way is finished.

**What it shows.** The page of the scheduled runs says what the run would
lower and raise now and what waits for which reason
(`MaintenanceCheck#summary`, each count a link to the products), names the
products in doubt, and has a column of each run's stock numbers; a
product's section "Shop" says when a stock write of the run left it in
doubt; `bin/rails ops:check` says whether the stock is ready to be switched
on; the daily report has a section of its own.

### Released in China, by itself

Goods in stock at the supplier become "Released in China" in the shop where
the shop says "In Production" (owner, 2026-12-29, #168: „"IN STOCK" bei FNC
sollte bei uns gleich zu "Released in CHina" werden"). The rule of the step
is in [`SHOPIFY.md`](SHOPIFY.md), "Released in China". The scheduled run
does it where it keeps the stock: the same switch, stage, shop, stop and
gates, through `Imports::Automation::Maintenances` and the same writer. The
rest is as built, not the owner's words.

**With the stock, where the stock is due.** The dry run of a product whose
stock is due plans the step too, and one write sends both, the stock first.

**After the stock, where it is not.** `Imports::Automation::PlaceCheck`
names, from the database, the products whose stock the import keeps, whose
goods arrived and whose warehouse location was "In Production" when a run
last read it. After every stock write of the run, and only where nothing
ended them:

1. The products in stock whose warehouse location no run read since the
   goods arrived are read, at most 100 a run, by one query. So after the
   deploy, and after many take-overs, the first readings spread over the
   next runs, and an hour in which nothing arrived reads nothing. A reading
   that fails is noted (`places_not_read`) and made again the next hour;
   only a shop that refuses the app or throttles it ends the run's requests.
2. Each due product gets a dry run and a write like a stock write, the one
   the run looked at longest ago first: at most 10 a run
   (`Maintenances::PLACES_A_RUN`), and none once the run's time is over. The
   stock's limits do not count them: they are set also where the stock used
   its limit of the run or the day up. The supplier is asked nothing. A
   product whose dry run plans stock after all is left to the next run,
   which takes it with the stock, in the stock's order.

**The attempt** is a row of `scheduled_maintenances` with `place_only`. It
counts for no limit of the stock, and has no limit of the day: a try a
business day per product, and 10 products a run, bound it.

**It says nothing of the stock.** A failed write, one without an outcome or
one the shop does not show ends the writes of the warehouse location alone
for the run (`place_failed`) and no stock write; the run does not end
`blocked`, the product is not `stock_in_doubt`, and the day's three doubts
do not count it. The same holds where the step went with a stock write whose
stock steps were all answered and read back
(`ScheduledMaintenance#only_the_place_failed?`). A stock the shop does not
show is in doubt also where the warehouse location failed beside it, and
waits for a person (decision D of #30). Where the process died
during a write of both, what came of the stock is not known, and the
product is in doubt as before.

**It never holds the stock back.** Where the warehouse location changed
between the dry run and the write, or a reading failed in between, the step
is left out of a write that has stock to send. A value set at the last
moment is not written over: the shop refuses the write (`STALE_OBJECT`), and
that is neither a failure nor a try.

**Not for a product that is paused or excluded**, by a person or by the
import; its stock is kept as before. It waits with that reason, and a
person's own maintenance run sets it.

**It does not repeat.** An attempt is counted on `shop_products` right
before it is sent: one a business day, three per arrival; then the product
is given up, and the page, the report and `ops:check` name it. "In
Production" set back by a person after the shop had "Released in China" is
left until goods arrive anew. A product something was in the way of is
looked at again after `IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS`. What holds
its stock back (a person at it, a stock in doubt) holds this back too.

**What it shows.** The page of the scheduled runs, the report and
`ops:check` say how many products the next runs would set, how many wait
and why (`PlaceCheck::LABELS`), how many are still to be read and which were
given up. The section "Shop" of a product says why its own is not set. Each
run's row on the page has its numbers (`places_read`, `places_written`, `places_failed`,
`places_waiting`); the task prints a line "Released in China". The events
are `import.automation_stock` as for the stock,
`import.automation_place_failed` and `import.automation_place_error` (the
error's class).

### The prices, by themselves

Where the owner switched it on (`IMPORT_AUTOMATION_PRICES`, which needs
`IMPORT_AUTOMATION_STOCK`; owner, 2026-12-16, #30, decisions B and E), a
run writes the prices after the stock, through
`Imports::Automation::Prices`: "an entered discount goes live at the next
run and ends by itself", and "a price lowered by hand in Shopify is raised
back to the plan's price, as a person's maintenance run does today". The
rest of this section is as built. With the switch off nothing of it is
read, asked or sent.

| What | Of which products | When |
| --- | --- | --- |
| A discount a person entered: its start, a changed amount, a regular price that rose | linked, of either origin; not one taken in for its stock alone before that stock is taken over | A created product: while nothing blocks its plan. One the shop had: whatever its plan says. |
| The end of a discount | the same | Always: after its last day, or once a person took it back. |
| A price that rose | created by the import, its stock kept by it, ready | The plan's price is above the shop's. Also one a person lowered in Shopify, when the run next writes that product's prices: nothing tells the app that it was lowered, so that alone calls for no run. |
| The cost | the same | It differs, and the shop has the one the import wrote last (`ShopPush.costs_sent_to`), or exactly one it sent after that without an answer, or neither has one. Else `cost_kept`. |
| The warehouse location | the same | A person set it on the product's page, and the shop has the one the import wrote last, or exactly one it sent after that without an answer (`ShopPush.places_sent_to`). Else `place_kept`. "Released in China" for goods that arrived is the stock run's alone (above): a run of the prices never writes it, so it is never written twice. |

`price_eur` never changes, a compare-at price the shop had is not replaced,
and a price a person changed during a discount stays
([`SHOPIFY.md`](SHOPIFY.md), "Discounts").

**Runs of their own.** Each write is a maintenance run that leaves the
stock (`Shopify::Push` with `maintain` and `values: :by_itself`; the note
`stock_left`), on a dry run the run made minutes before. The runs of the
stock send what they sent before. So a price the shop refuses, or a note
that waits for a person, never holds a cut to 0 back and never leaves the
stock in doubt.

**What calls for a run** is `Imports::Automation::PriceCheck`, from the
database alone: a discount that is over and still in the shop; a discount
not written yet or with another amount than the one written, or
whose last write got no answer (`Discount#run_due?`); and, for a created product, prepared values (prices,
costs, a location a person set) other than those the run last compared with
the shop (`shop_products.prices_seen`, a digest). The database does not
know the shop's price, so the first runs after the switch-on look at every
such product once, `Prices::LOOKS_A_RUN` (10) a run, and mostly find
nothing to write.

**It cannot loop.** What a run looked at is recorded, whatever came of it
(`prices_looked_at`, `prices_looked_for`). Values that were compared are
not due again before they change. They do not count as compared where the
dry run left a price out that is still due: something blocks the plan, or a
discount of the product stopped (`PriceCheck::NOT_COMPARED`). A price, a
cost or a location of the shop that stays (`price_kept`, `cost_kept`,
`place_kept`) is the outcome of the comparison and counts. A look that could not settle what is due
(a price a person changed, a blocked plan) is not made again for the same
reason before `IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS`, or before a person
pushed or decided something about the product.

**The order**: discounts that end, then those that start or change, then
the values; within each the product looked at longest ago, then by ID.

**A product that waits** (the first that holds):

| Code | It waits because |
| --- | --- |
| `person_at` | A person is at it, as for the stock. |
| `prices_in_doubt` | The shop did not show what a run wrote, or three writes in a row failed, and no maintenance run of a person came after it ("Check stock and prices", a dry run included). |
| `restless` | The run set out to write its prices six times this business day. |
| `plan_blocked` | Something blocks the plan of a created product: no price, no start. The end of a discount does not wait for it. |
| `looked_at` | The run looked for the same reason, as above. |

**The write** rests on its own dry run, as for the stock: of this run, at
most ten minutes old, `planned`, with the steps `prices` and
`warehouse_location` and no other, and with no note but
`PriceCheck::NOTES_THAT_PASS` (`stock_left`, `prices_wait`, `price_kept`,
`cost_kept`, `place_kept`, `discount_variant_missing`, and the three stops of a discount). Each of
them says that one value was left alone.

**The gates** are the stock's, asked before each product
(`import_runs.price_stop`, a note, `import.automation_prices_stopped`):
`prices_not_released`, `shop_not_named`, `stopped_by_person`,
`doubts_today`, `shop_stopped`. A refusal of the supplier does not end
them, because a run of the prices asks the supplier nothing.

**After the stock's writes ended** for another reason, `stock_ended` is the
stop. Where a doubt or an error of the stock ended them
(`Run::STOCK_DOUBTS`: `write_failed`, `write_differs`, `write_blocked`,
`doubts_today`, `stock_error`), the discounts that are over still end in
that run, and nothing else of the prices is written (`values: :ends_alone`):
the end of a discount is always written (owner, 2026-12-13; that it holds
here is as built). The gates above and the time box hold for these ends
too. After a person's stop, a release taken back, or a shop that refused or
is not named, no price is written at all.

**The limits** are the numbers of the stock, `IMPORT_AUTOMATION_STOCK_PER_RUN`
and `IMPORT_AUTOMATION_STOCK_PER_DAY`, counted apart, by attempts
(`scheduled_maintenances.prices_only`): a price takes no place of the
stock. A write that ends a discount (`ends_discount`) is not counted for
the day and not held back by it; the limit of a run holds for it too. Notes
only: `price_run_limit`, `price_day_limit`.

**A write that goes wrong** ends the price writes of the run
(`write_failed`, `write_differs`), the third of a business day those of the
day. One that failed or has no known outcome is made anew by a later run,
on what the shop says then: a price only goes up, and a discount is written
only over the prices the run recorded or sent. What became of a discount
whose write got no answer the next reading says
([`SHOPIFY.md`](SHOPIFY.md), "Discounts"). After three in a row the product
waits for a person; one the shop does not show waits at once. None of it
says anything about the stock.

**What a write cannot rule out.** Shopify takes a price without comparing
it with the one that was read (a stock write has such a check): a price a
person sets in the seconds between the reading and the write is written
over, as in a person's run.

**What a product's page says.** Beside a discount that is due, and after one
was saved or ended, the page says who writes it: the scheduled run, or why
that does not take it now (`PriceCheck#discount_refusal`, the check the run
itself asks), or a person where the prices are not released.

**What it shows.** The page of the scheduled runs ("What the scheduled run
would write of the prices now", and a line per run), the mode pill and the
day's limits on the dashboard, the section "Shop" of a product whose prices
are in doubt, `ops:check`, the daily report, and the line "Prices" of the
task. The events are `import.automation_prices`,
`import.automation_prices_stopped`, `import.automation_prices_unknown`,
`import.automation_price_error` and `import.automation_prices_failed`.

### The record

Every run that took its lock, and every run that was skipped, is a row of
`import_runs`, added when the run starts and finished when it ends; a
finished row is never changed (the database checks the shapes and that a
finished row has an end).

| Status | Meaning |
| --- | --- |
| `running` | Not finished yet, or its process died (the next run closes it). |
| `done` | It did what was due, as far as its limit reached. |
| `time_box` | It stopped at its time box; the rest waits. |
| `blocked` | The supplier refused access (the run ended) or the reading of a listing (no further listing was read), or the shop or Seal stopped its dry runs, or a draft failed or its outcome is not known (stages `drafts` and `activate`), or an activation failed or its outcome is not known (stage `activate`), or a stock write failed or its outcome is not known. |
| `failed` | An error it did not expect; the record says which class. An error of its stock work does not end the run: the rest is done, and the run ends as `failed`. |
| `skipped` | Another run was working; this one did nothing. |
| `interrupted` | Its process was stopped, or died, before it finished. |

The counts: new listings taken in and those waiting, products taken up again
and those waiting, products left to a person, products that failed, steps
run, model calls; dry runs that would create, complete, were blocked, had
nothing to send, were left to a person or wait; listings its dry runs asked
the supplier for again (`listings_read`, a refused or failed reading
included); in the stages `drafts` and `activate`, drafts created, incomplete, failed and
blocked, left to a person and waiting, and side products passed over because
their turn had not come (`drafts_spaced`); in the stage `activate`, activations
done, incomplete, failed and blocked, drafts with nothing to send, left and
waiting; where the stock is released
(`keeps_stock`), stock writes done, incomplete, failed and blocked, products
with nothing to send, left and waiting, and the warehouse locations read,
written, failed and waiting (#168). `ai_stop` and `shop_stop` say why
model work or the dry runs stopped, `write_stop` why the drafts stopped,
`stock_stop` why the stock writes stopped, `activate_stop` why the
activations stopped, `activation_errors` the products whose activation
broke off with an error, `ai_cost_usd` what the run's model calls cost (`BigDecimal`), and
the notes say it in sentences, also why no further listing was read
(`reading_limit`, `reading_refused`, `reading_busy`, `reading_held_back`), or
that the shop's products (`shop_not_read`) or its studios
(`studios_not_read`) were not read completely.
The page of the scheduled runs (`/admin/import_runs`) shows the listings
read and why the readings ended. Nothing of a prompt, a supplier's text or
a credential is in the row or the log. The events are
`import.automation_started`, `…_finished`, `…_skipped`, `…_interrupted`,
`…_refused`, `…_failed`, `…_dry_runs_stopped`, `…_reading_stopped`,
`…_off`, and for the drafts `import.automation_draft` (the run, the
product, the status and the steps), `import.automation_drafts_stopped` (the
code), `import.automation_draft_unknown`, `import.automation_studio_found`
(the run, the product and how many), `import.automation_stop` and
`import.automation_stop_released` (the stop's row), and for the stock
`import.automation_stock` (the run, the product, the status and the steps'
names and statuses), `import.automation_stock_stopped` (the code) and
`import.automation_stock_unknown`, and for the activations
`import.automation_activation` (the run, the product, the status and the
steps' names and statuses), `import.automation_activations_stopped` (the
code), `import.automation_activation_unknown`,
`import.automation_activation_error` (the error's class) and
`import.automation_activations_failed`. The task ends with
status 1 when a run failed or was blocked. The page of the scheduled runs
says, in every stage but `off`, what the scheduled run would create now and how many
products wait for which reason (`DraftCheck#summary`), and, where the stage
creates drafts, what it would activate now, the first it takes, what
waits for which reason and the drafts due with their hour
(`ActivationCheck#summary`), each count a link to the products; a
product's section "Shop" says when the scheduled run set out to create it
and what came of it, and of a draft it created, from when it activates it,
why it waits, or what its attempt came to.

### What it never does

Write to the shop or to Seal, but for the drafts of the stages `drafts` and
`activate`, the activations of the stage `activate`, the stock under
`IMPORT_AUTOMATION_STOCK` and the prices under `IMPORT_AUTOMATION_PRICES`;
in the drafts, complete a product, activate one,
keep the stock, write a price or a discount, replace
a SKU, create an entry of the shop other than the studio of the product it
creates, attempt a product twice, or try a write again; push in the stage `dry_run`; activate outside the stage `activate`,
or a product that is not a draft the run created itself; archive a product
or set one back to a draft; in an activation, send anything but the status;
keep the stock without
its switch; without `IMPORT_AUTOMATION_PRICES`, write a price, a cost, a
discount or a warehouse location other than "Released in China" in place of
"In Production"; lower a price but by a discount a person entered; keep
the stock of a variant the import does not keep; ask a model
without `IMPORT_AI_ENABLED` or beyond a budget; work on a held product or
one a person is at; join a successor listing while `IMPORT_JOIN_SUCCESSORS`
is off, or undo a join; make visual fingerprints of photos reviewed before
they existed (`imports:fingerprints` is the operator's); read the
supplier's catalog (the synchronisation does that), or more listings than
its limit, or any after the supplier refused one; change its own stage.

Whom a run contacts: the ECB for the exchange rate, as every preparation
does; with model work on, the model API and the supplier's image host for
the gallery images the content review looks at, as `imports:prepare` does;
the shop with queries and Seal with GET requests, for the dry runs, and in
the stages `drafts` and `activate` the shop's mutations and Seal's append
for the drafts; in the stage `activate` the shop's `productUpdate` with the
status for an activation;
where the stock is released, the shop's stock mutation
(`inventorySetQuantities`); and the supplier, through the synchronisation,
for a listing whose reading is too old for a starting stock or a refill (in
a dry run, never in a write, and never for a lowering).

## The daily report

One mail a day says what the import did since the previous report and what
waits for a person (#23). It is built from the database alone, stored
whether or not it can be sent, and a day never gets two. The daily run
(`bin/rails daily:run`, which Heroku Scheduler starts every hour) sends it
at `REPORT_TIME`, 06:30 in `BUSINESS_TIME_ZONE` by default, summer and
winter (see "Who sends it, and when";
[`HEROKU_DEPLOYMENT.md`](HEROKU_DEPLOYMENT.md), step 5 and section 15).
`bin/rails report:send` builds and sends it by hand, and
`bin/rails report:show` prints it.

### What a report covers

* A report has a **day**: the business day (`BUSINESS_TIME_ZONE`,
  Europe/Berlin by default) on which it is built. It is the date in the
  subject, `HandsomeCake | FNC-Neuzugänge | DD.MM.YYYY`. One row per day,
  table `daily_reports`.
* It has a **period**: from the end of the previous report's period, sent
  or not, to the moment it is built. The first report covers the 24 hours
  before. So nothing is reported twice and nothing is left out, whenever
  the task runs; a day without a report is covered by the next one.
* What it shows is of two kinds: what happened in the period (rows with a
  time in it), and how things stand when it is built. It is stored with the
  report as it was built (`daily_reports.content`, with a version), and the
  mail is rendered from it alone: a report shown or sent later says what it
  said that day.

### What it shows

`Reports::Daily::Content` builds it. What the admin interface counts, the
report reads through the same readers, counted no second way. A list shows the first 50 new products, or the
first 30 rows, and says how many there are. A sentence the application
stored is cut at 200 characters. A value that is not known is shown as "–",
never filled in.

| Section | What it says | Read from |
| --- | --- | --- |
| Header | The stage of the scheduled run; each active supplier's last successful synchronisation. | `FeedSettings`, `suppliers` |
| New products | The listings the import took in during the period, newest first: title, state, the reasons a person has to look at (an excluded product's reasons for the exclusion), the first approved image, the supplier's page, the variants with SKU, the supplier's full price in USD and the shop's price where it is calculated, whether the shop has the product and its status as a push last read it, or that the shop no longer had it then (version 15, #171; a stored report of version 14 or older shows the status such a product had before), and what the latest dry run says. Also how many listings first seen since `IMPORT_AUTOMATION_SINCE` were not taken in yet, without those that were old at first sight, which no run takes. | `prepared_*`, `PreparedImage.first_approved_urls`, `Admin::ShopLinks`, `ShopPush.latest_states`, `Imports::Automation::Selection` |
| Joined listings | Each join of a successor listing in the period and each undo, from the log of the product of the shop: the listing it reads now and the one it read before, whether the code joined by itself or a person did, and what it rested on (the same title, identical or similar photos with their numbers, the model's likelihood, a person's decision). Who decided is not part of it. | `import_decisions` (`join_successor`, `undo_join`) |
| Numbers | Listings the app first saw in the period, and how many of these were older at the supplier (old at first sight, "What a run takes"; version 9, #114; a stored report of an earlier version shows the first number alone), with a link to the supplier catalog's filter "Older when first seen", which lists those of every period, the last seen first; listings changed, by kind of change; products taken in, and products taken up again; the scheduled runs by status, with their counts summed; the writes to the shop by action and status; the stock ledger's entries by reason. | `products.first_seen_at`, `first_picture_at`, `product_changes`, `prepared_products`, `import_steps`, `import_runs`, `shop_pushes`, `stock_entries` |
| Problems | Scheduled runs that failed, were blocked or were interrupted, and why model work or the dry runs stopped; synchronisations that did not succeed; active suppliers without a successful synchronisation for 2 h 15 min (what `ops:check` allows an hourly entry; `Admin::StatusLine.stale_suppliers`, the reader of the dashboard's status line, so that the two cannot name different suppliers); writes to the shop that failed or are incomplete; requests of the admin interface that never finished; failed jobs; a previous report whose delivery failed, is unknown or never ended; the daily run's jobs of the day that were not finished when the report was built (not finished yet, still running, failed, or stopped because the supplier refused), with an error's class; a supplier of which more than five listings behind the kept stock answered "not found" at once in the period, so that none was read again that day (version 10, #110; a stored report from before has no such line and renders without it). A run, a synchronisation or a write counts in the period in which it ended. | `import_runs`, `sync_runs`, `shop_pushes`, `shop_push_requests`, Solid Queue's failed executions, `daily_reports`, `daily_job_runs` (`Daily::Status`), `suppliers.not_found_held_at` (`Stock::NotFoundCheck.held_in`) |
| Review cases | The products in state `review` with their open reasons, without those the shop has as active (#180); those in state `failed` with the step that failed and its error's class. | `prepared_products`, `import_steps` |
| Missing metadata | From each product's latest push that creates or completes it, the problems that name something the shop lacks (an entry for the franchise, scale, edition, colour or warehouse location; the studio, the category, a metafield definition, a translation), by code; and how many products carry an assumed release date. Excluded products are left out. Then the option words the shop has no entry for whose fifth listing the import took in during the period, counted by the listings that count now. Nothing is stored about it: a word is named again where a listing left the count (excluded, joined, its options changed) and a later one makes it five again, and not named where an older listing comes back into the count. It comes with a link to the page "Option words" (version 12, #99; 5 is `Content::OPTION_WORD_LISTINGS`, as built; a stored report of version 11 or older has no such line and renders without it). | `shop_pushes.problems` (the codes of `Shopify::ProductPlan`), `prepared_products.notes`, `Admin::OptionWords` |
| Waiting | Products waiting, by step and reason; products not prepared yet; ready products the shop does not have, with what their dry runs say, those that would be created and those blocked, with what blocks them; drafts the import created that a push read as a draft, with what a dry run of their activation found; paused products; open proposals of a successor listing, with both products, what the titles say (the same, they differ, a title does not name the character; not on a row the step has not weighed since #68), the photos' numbers, the model's answer and why the code did not join. | `import_steps`, `Admin::ShopNumbers`, `Admin::ShopLinks`, `shop_products`, `shop_pushes`, `successor_candidates` |
| Instalment plan | Products of the shop whose latest push left the instalment plan open (its step planned, skipped or failed, or a note that a person has to do it). Up to version 15 also products in stock and still in the plan: they stay in it (owner, 2026-12-30, #22). | `shop_pushes`: the step `selling_plan`, the notes `selling_plan_by_hand` and `selling_plan_group_missing` |
| Stock | The counts of the stock status (version 13: among them the variants with more units in the shop than the app last wrote; a sale behind such a number is not seen), when the shop's levels were last read, the variants whose stock is due to be written (a closed or gone listing among them, with the reason `listing_closed`), and the products with a closed or gone listing that are still on offer: the shop does not state 0 for a variant of theirs. At 0 a product leaves that list by itself. | `Stock::Status`, `shop_variants` |
| Model work | Images reviewed, by status; paid requests by purpose, and cache hits; the period's cost; what the business day before cost against the day's budget; the month's spending against its budget; why model work stops, if it does. | `image_reviews`, `ai_requests`, `Ai::Budget` (`#summary`, `#spent_on`), `Imports::Pipeline.ai_blocker` |
| Scheduled drafts (version 5, #28) | The drafts the scheduled run created in the period, with the link to the shop's admin; those whose attempt did not end `done`, with the push's codes and the steps that did not go through (`unknown`: look in the shop); what stage 2 would create now, what waits for which reason, and the first the next run would take; the two limits and today's attempts; an administrator's stop in force; why the runs' writes ended. Shown in the stage `drafts`, and in another stage where something happened. A stored report of version 4 has no such section and renders without it. | `scheduled_drafts`, `Imports::Automation::DraftCheck`, `automation_stops`, `import_runs.write_stop` |
| Scheduled stock (version 7, #30) | What the scheduled run wrote of the stock in the period (lowered, raised); the products whose latest attempt did not end `done`, with the push's codes (`unknown`: look at the product's stock in the shop); the products in doubt; what it would lower and raise now and what waits for which reason; the two limits and today's counted attempts; an administrator's stop in force; why the runs' stock writes ended. Shown while the stock is released, and otherwise where something happened or a product is in doubt. Beside the stock, and counted for nothing of it (version 14, #168): the products set to "Released in China", those that did not get there, those given up after three tries, how many would be set now, and why others wait; a stored report of version 13 or older has no such lines. A stored report of version 6 or older has no such section and renders without it. | `scheduled_maintenances`, `Imports::Automation::MaintenanceCheck`, `automation_stops`, `import_runs.stock_stop` |
| Scheduled prices (version 17, #30, part 2) | What the scheduled run wrote of the prices in the period, and how many of these ended a discount; the products whose latest attempt did not end `done`, with the push's codes; the products whose prices are in doubt; what it would write now (discounts that end, that start or change, values to compare) and what waits for which reason; the two limits and today's counted attempts; an administrator's stop in force; why the runs' price writes ended; the warehouse locations a person set that it wrote, and those that did not get there. Shown while the prices are released, and otherwise where something happened or a product is in doubt. A stored report of version 16 or older has no such section and renders without it. | `scheduled_maintenances` (`prices_only`), `Imports::Automation::PriceCheck`, `automation_stops`, `import_runs.price_stop` |
| Scheduled activations (version 8, #29) | The drafts the scheduled run activated in the period, with the link to the shop's admin; those whose attempt did not end `done`, with the push's codes (`unknown`: look in the shop whether it is active); the drafts whose waiting time ends before the next report, with their hour; what stage 3 would activate now, what waits for which reason, and the first the next run would take; the waiting time, the two limits and today's attempts; an administrator's stop in force; why the runs' activations ended. Shown in the stage `activate`, and in another stage where something happened. A stored report of version 7 or older has no such section and renders without it. | `scheduled_activations`, `Imports::Automation::ActivationCheck`, `automation_stops`, `import_runs.activate_stop` |
| Side products (version 11, #121) | While a franchise is sorted as main: how many side products wait for their turn, with the rule (after 3 main products, or a day after the last side one); how many waited 14 days and are a person's to decide, with a link to Products' filter, and of these the ones whose 14 days ended in the period, named (at most 30, with how many more) with since when they waited. A product is named at most once: one that was paused or in review when its 14 days ended is in the number once it is back, and is never named; how many franchises nobody sorted, with a link to the page "Franchises". While no franchise is main: one sentence that the scheduled run does not space side products out and where to change that, no number of the franchises, and what waited out all the same. Where the stage creates drafts and the run still creates nothing (no shop named for its writes, an administrator's stop, no first day of new listings): that and why, in the words of the page "Franchises", who can change it and where, instead of who waits for a turn. Shown in a stage that creates drafts, and in another stage only where a product waited out, with that alone. The rule's numbers and why the run creates nothing (`resting`) are stored with the report. A stored report of version 10 or older has no such section and renders without it. | `Imports::Automation::DraftCheck` (`#summary`, `#waited`, `.resting`), `draft_waits`, `Admin::ShopNumbers` (`#main_franchise?`, `#franchises_not_sorted`) |
| Settings (version 6, #76) | The owner switches changed in the period, newest first (at most 30, with how many more): the key and its label, saved, cleared or taken over from Heroku, when, and the values in effect before and after with their sources; a personal value (`SCRAPER_CONTACT`) as "changed", without values. Never who changed it. Then the saved values that are no longer accepted, so that their default holds. Shown where there is something. A stored report of version 5 or older has no such section and renders without it. | `setting_changes`, `FeedSettings::History` (the reader of the settings page) |

Each product links to its page in the admin interface, at the host of the
mailer's URL options (`APP_HOST`; without it the links point to localhost),
and a product of the shop to the shop's admin. The body is in English, like
the admin interface: the reasons and notes it quotes are stored in English.
The report holds codes, counts, titles and the sentences the application
stored; never an address, a credential, the variables of a push or a
supplier's description. An image is the product's first approved image, at
the supplier's https URL (`AGENTS.md`, rule 5); an excluded product shows
none. There is no page for the stored reports in the admin interface: the
task prints them, and a page would be a ticket of its own.

### Who sends it, and when

The daily run (`Daily::Run`) sends it, at its first tick at or after
`REPORT_TIME` (06:30 by default) in `BUSINESS_TIME_ZONE`: the time is worked
out for each day, so it is the same in summer and winter. Its other jobs
come before it on the same business day: from three hours before, the
listings behind the stock and then the known listings read longest ago;
an hour before, the shop's stock. The report does not wait for them. At the
tick where it is due, the shop's stock is read first if that is still open,
then the report is sent, and the reading of listings goes on after it. What
was not finished when the report was built, it names under "Problems".
Beside its jobs, every tick reads again the listings behind the kept stock
that were not found some hours before ([`SHOPIFY.md`](SHOPIFY.md), "A
listing that was not found"); that is no job, and the report does not wait
for it. Where more than five such listings of a supplier were open at
once in the report's period, so that none was read again that day, the
report says so under "Problems" (`problems.not_found_held`, from
`Stock::NotFoundCheck.held_in`: the supplier's name, when, how many).

| What the delivery says | The report's job |
| --- | --- |
| Sent, already sent, or stored without a recipient or without mail | Done for the day. |
| Refused, or the server was not reached (`failed`) | Tried again at the next tick; the delivery keeps its own limit of three attempts a day. |
| Refused three times today (`gave_up`), or a delivery broke off after it began (`unknown`, `not_again`) | Ended for the day: only a person's `report:send AGAIN=yes` sends a report again whose delivery is unknown. |
| Another delivery was running (`locked`) | Waiting: the next tick tries again. |

A tick that did not happen is made up by the next one of the same day; a
day without a tick gets no report, and the next report's period covers it.
`report:send` by hand calls the same delivery; called before `REPORT_TIME`,
it sends the day's report then, and the daily run finds it sent. On an app
without the daily run's entry the report finds no jobs of it and names none.

### Sending it once

`Reports::Daily::Delivery` is the only way the report is sent; the daily
run's job `report` and `bin/rails report:send` call it. Under an advisory
lock of its own, it

1. takes the row of today's business day. A row left in `sending` belonged
   to a process that died during its delivery and becomes `unknown`;
2. builds and stores the report where there is none (`built`);
3. stops if the report was sent, if the outcome of its delivery is unknown
   (unless `AGAIN=yes`), or if the server refused it three times;
4. without a valid address in `REPORT_TO`, or without the SMTP settings,
   keeps the report stored with the reason (`no_recipient`,
   `mail_not_configured`) and calls no delivery;
5. marks the report `sending`, counts the attempt and commits both, then
   hands the mail to Action Mailer, outside any transaction;
6. records the outcome: `sent`, with the time and the number of recipients;
   `failed` when the server refused the mail or could not be reached (an
   SMTP error reply, a refused login, no connection), which a later call of
   the same day sends again from the stored content; `unknown` for any other
   error once the delivery had begun, which is not sent again by itself,
   because the mail may have arrived.

| Status | Meaning |
| --- | --- |
| `built` | Stored, not sent yet. `not_sent_reason` says why, where a call found no recipient or no mail. |
| `sending` | A delivery began and has not ended, or its process died (the next call makes it `unknown`). |
| `sent` | The SMTP server accepted it. A sent report cannot be changed. |
| `failed` | Refused, or the server was not reached. Tried again the same day, three attempts at most. |
| `unknown` | The delivery broke off after it began: the mail may have arrived. Only `AGAIN=yes` sends it again. |

A report of an earlier day is never sent later: what happened since is in
the next report's period. The database checks the shapes (one row a day, a
known status, a sent report has a time and recipients, a period ends after
it starts), and the model keeps the day, the period and the content from
changing, and a sent report from any change. The row keeps no address: it counts the recipients, and keeps
a failed delivery's error as its class and a message without any address.
The events are `report.built`, `report.sent`, `report.not_sent`,
`report.failed`, `report.unknown` and `report.skipped`, with the day, the
status, the attempt, the number of recipients, the sizes of the main lists
and an error's class; never an address or a text of the report. Action Mailer's
own log lines, which print the server's reply and at debug level the whole
mail, are off in production.

### The tasks

```bash
bin/rails report:show                   # today's stored report, else a preview of what it would cover, built now
bin/rails report:show DAY=2026-12-13    # the report stored for that day
bin/rails report:show HOURS=24          # a preview of the last 24 hours (1 to 168)
bin/rails report:show FORMAT=html       # the HTML part, not the text part
bin/rails report:send                   # build, store and send today's report, at most once
bin/rails report:send AGAIN=yes         # send it again when the outcome of its delivery is unknown, and only then
```

`report:show` writes nothing and sends nothing; a preview is not stored.
`report:send` prints one line with the day, the period and the outcome
("sent to 2 recipients", "built and stored; not sent: REPORT_TO is not
set", "already sent at …"), never an address. It ends with status 1 when
the report was refused or the outcome of its delivery is unknown. It is
safe to call at any time and more than once.

```bash
bin/rails daily:run                     # the daily run's jobs that are due and open: the listings, the shop's stock, the report
```

`daily:run` does by hand what the Scheduler's call does, nothing more:
the jobs of today that are due and not finished. It prints one line per
job of the day, with its time in `BUSINESS_TIME_ZONE`, its state and its
counts, and ends with status 1 when a job failed or the supplier refused in
this tick. No option forces a job: the single tasks are for that.

## Commands

```bash
bin/rails imports:automate                 # the scheduled run, in the stage IMPORT_AUTOMATION says
bin/rails imports:prepare                  # the 20 newest extracted listings
bin/rails imports:prepare LIMIT=50
bin/rails imports:prepare PRODUCTS=12,15   # by product id
bin/rails imports:status                   # states, waiting steps, reasons
bin/rails imports:variant_evidence         # listings waiting for the variants, with lines of the description after the cut, with an option of versions that holds nothing, and those #116 reads once more by code (PRODUCT=<id>: those lines)
bin/rails imports:version_lines            # prepared products with a lettered variant, and for how many something says what every letter stands for, and for how many a line is to be translated: one question to a model each, and for how many the photos would be asked (see "What the letters stand for")
bin/rails imports:concerns                 # listings waiting because of a concern of the analysis, and where each with a concern of version 2 stands (LIST=yes: both answers)
bin/rails imports:fingerprints             # visual fingerprints of photos reviewed before they existed (see "A successor listing")
bin/rails imports:lapse_proposals          # once after the deploy of #71: lapse open proposals that no longer stand (see "When a proposal lapses")
bin/rails pricing:rates                    # read and store the ECB rate
bin/rails pricing:quote USD=609            # show a calculation (RATE=1.0865 to give the rate)
bin/rails report:show                      # the daily report: today's stored one, or a preview (see "The daily report")
bin/rails report:send                      # build, store and send today's daily report, at most once
bin/rails daily:run                        # the daily jobs that are due: the listings, the shop's stock, the report (see "The daily report")
```

`imports:prepare` writes no shop and contacts the supplier only for images,
and only when model work is switched on. It can be repeated at any time.
A person runs it; the scheduled run is `imports:automate` (see "The
scheduled run"), which does nothing until the owner set its stage.

## Settings

| Variable | Default | Purpose |
| --- | --- | --- |
| `IMPORT_AI_ENABLED` | `false` | Whether the preparation may ask a model. |
| `IMPORT_STEP_MAX_ATTEMPTS` | `3` | Attempts for a failed step with the same input. |
| `EXCHANGE_RATE_MAX_AGE_DAYS` | `7` | How old the ECB rate may be for a calculation. |
| `IMPORT_AUTOMATION` | `off` | The stage of the scheduled run: `off`, `dry_run`, `drafts` (creates drafts) or `activate` (creates drafts and activates the run's own; #29). Any other value counts as `off`. Set by an owner only, on the settings page or on the app. |
| `IMPORT_AUTOMATION_SHOP` | not set | The shop the stages `drafts` and `activate` and the stock write to: its `<name>.myshopify.com` domain, which must be the configured one. Not set, or another: no draft, no activation and no stock. Set by an owner only, on the settings page or on the app. |
| `IMPORT_AUTOMATION_STOCK` | `false` | Whether the scheduled run keeps the stock by itself, in every stage but `off` (#30). Only `true` switches it on. Set by an owner only, on the settings page or on the app. |
| `IMPORT_AUTOMATION_PRICES` | `false` | Whether the scheduled run writes the prices by itself, while it keeps the stock (#30, part 2). Only `true` switches it on. Set by an owner only, on the settings page or on the app. |
| `IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS` | `48` | Hours between the creation of a draft and its earliest activation by the stage `activate` (1 to 336; there is no 0). Set by an owner only. |
| `IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN` | `3` | Drafts a scheduled run sets out to activate at most, counted by attempts (1 to 20). Set by an owner only. |
| `IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY` | `10` | Activations a business day, counted by attempts (1 to 100). Set by an owner only. |
| `IMPORT_AUTOMATION_STOCK_PER_RUN` | `10` | Products whose stock a scheduled run writes at most, counted by attempts (1 to 50). The same number holds for the prices, counted apart. |
| `IMPORT_AUTOMATION_STOCK_PER_DAY` | `40` | Products a business day, counted by attempts; a product the rule only cuts to 0 is not counted and not held back, every other is (1 to 500). The same number holds for the prices, counted apart, the end of a discount not counted. |
| `IMPORT_AUTOMATION_DRAFTS_PER_RUN` | `3` | Drafts a scheduled run creates at most, counted by attempts (1 to 20). |
| `IMPORT_AUTOMATION_DRAFTS_PER_DAY` | `10` | Drafts a business day, counted by attempts (1 to 100). |
| `IMPORT_AUTOMATION_MODEL_VARIANTS` | `false` | Whether the stages that create drafts create a product whose edition or colour a model named, or for which it read from the photos what a letter stands for. Off: it waits for a person. Set by an owner only, on the settings page or on the app. |
| `IMPORT_AUTOMATION_SINCE` | not set | The day (`YYYY-MM-DD`, business time zone) from which on a listing the feed first saw is new to the scheduled run. Without it no new listing is taken in, and in the stages `drafts` and `activate` no product is created: the drafts are bounded by the same day. |
| `IMPORT_AUTOMATION_LIMIT` | `10` | Products a scheduled run prepares, dry runs it makes, and listings its dry runs read again, at most (1 to 100). |
| `IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS` | `2400` | Time box of a scheduled run (60 to 3300). Keep it below the scheduler's interval. |
| `IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS` | `24` | Age after which a ready product's dry run is made again (1 to 336). |
| `IMPORT_JOIN_SUCCESSORS` | `false` | Whether a preparation joins a successor listing by itself where the rule and the evidence agree (see "A successor listing"). Off, a person joins every proposal. Set by an owner only, on the settings page or on the app. |

The model settings and budgets are those of `AI.md` (the variant options:
`AI_VARIANT_MODEL`). The editions, colours and scales a variant takes are the
shop's entries; there is no setting for them.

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
| A variant without options is the "Regular" edition. Spellings: Standard/Normal → Regular, EX → Exclusive; what "DX" means is read from the listing. | `Imports::VariantReading`, `Imports::ShopValues` |
| Some values of an option name an edition and others do not: the product waits for a person unless the mixed-option rule settles it (owner, 2026-12-14). | `Imports::VariantProposal` |
| A withdrawn variant still counts when the SKUs say what the variants differ in; an excluded one does not. | `Imports::SkuAssignment` |
| When listing and model name different franchises of the shop, the supplier's is used and a person is asked. | `Steps::FindFranchise` |
| A franchise the shop does not have is a proposal a person confirms. | `Steps::FindFranchise`, `Imports::State` |
| Up to three characters are named in the title; more is a case for a person. | `Steps::BuildIdentity` |
| A daily report covers everything since the previous report, sent or not; the first covers 24 hours. | `DailyReport.period_start_for` |
| The daily report's body is in English; its subject is the owner's wording. | `DailyReportMailer`, `app/views/daily_report_mailer/` |
| The daily report's new products are the listings the import took in, whether or not the shop has them. | `Reports::Daily::Content#new_products` |
| A refused delivery of the daily report is tried again on the same day, three attempts at most; one that broke off after it began is sent again only with `AGAIN=yes`. | `Reports::Daily::Delivery` (`MAX_ATTEMPTS`, `REFUSED`) |
| The import joins a successor listing by itself only once the owner set `IMPORT_JOIN_SUCCESSORS`. | `FeedSettings.import_join_successors?` |
| The title comes first: what is left once the state, the studio, the character and glue are taken out carries a join where it is the same on both sides and both name the character (owner, 2026-12-13). | `Imports::Successors::Titles` (`STATE`, `GLUE`, `EQUAL`) |
| A word left on one title only makes the pair a person's case, whatever the photos or the model say (owner, 2026-12-13). | `Imports::Successors::Verdict` (`title_differs`) |
| The title alone joins a pre-order; a listing that was no pre-order joins by itself only on the title and at least one identical or similar photo (owner, 2026-12-13). | `Imports::Successors::Verdict` (`title_and_photo_needed`) |
| Where neither title carries nor differs (a title does not name the character), two identical photos, or three identical and similar ones together, carry a join of a pre-order; similar is at most 4 of 64 bits and 16 of 255 per colour value apart. The fingerprint keeps colour. | `Imports::Successors::Evidence` (`SAME_FILES`, `ALIKE`), `Images::Fingerprint` |
| An open proposal for a listing that was no pre-order holds the stock only with an identical or similar photo stored on the row; a pre-order's always (owner, 2026-12-13), but without one pair of variants only with such a photo or the same title (#170, as built). | `SuccessorCandidate#holds_stock?` |
| Studios are compared without Studio, Studios, Toy and Toys; DX is Deluxe and EX is Exclusive (owner, 2026-12-13). | `Imports::Names::STUDIO_WORDS`, `Imports::Successors::Titles::EQUAL` |
| A joined product is prepared again from the new listing by the existing rules (names, texts and images included). | `Imports::Successors::Join` |
| An old listing counts once it is gone (`NOT_FOUND_THRESHOLD`) or shown as discontinued, whatever it was before; a listing that is only sold out counts only where it was a pre-order; no time window (owner, 2026-12-13, #68). | `Imports::Successors::Rule#closing` |
| A scale or an edition neither listing states is not taken as agreeing: a person decides. | `Imports::Successors::Rule` (`complete`) |
| Refusing a successor says only "not joined"; whether the shop's product is another statue is still asked (`declare_other_statue`). | `Imports::Decisions#refuse_successor` |
| A: the stage `drafts` creates at most 3 drafts a run and 10 a business day, counted by attempts; the first live run uses 1 and 1 (owner, 2026-12-15, #28). | `FeedSettings.import_automation_drafts_per_run`, `…_per_day` |
| B: a product whose edition or colour a model named waits for a person until `IMPORT_AUTOMATION_MODEL_VARIANTS` is on (owner, 2026-12-15). As built, the same switch holds back a product with a line a model read from the photos (#117). | `Imports::Automation::DraftCheck` (`variant_values_from_model`, `version_lines_from_model`) |
| C: the owner learns of a draft from the daily report and the page of the scheduled runs; no mail of its own (owner, 2026-12-15). | `Reports::Daily::Content#scheduled_drafts` |
| D: the stage `drafts` creates and does nothing else; a draft it left unfinished, and a product the shop has, are a person's push (owner, 2026-12-15). | `Imports::Automation::DraftCheck` (`in_shop`, `attempted`) |
| E: a studio the shop lacks is created by the scheduled run with its product, and no other kind of entry (owner, 2026-12-27, #159; until then it waited for a person: owner, 2026-12-15). As built, a studio of nearly the same name in the shop makes the product wait. | `Imports::Automation::DraftCheck::NOTES_THAT_PASS` (`studio_to_create`), `studio_alike`, `Shopify::StudioNames`, `Shopify::StudioCheck` |
| #30 A: the scheduled run keeps the stock once the owner switches `IMPORT_AUTOMATION_STOCK` on; 10 a run and 40 a business day, counted by attempts; a cut is not counted against the day; the first live run uses 1 and 1 (owner, 2026-12-16). | `FeedSettings.import_automation_stock_per_run`, `…_per_day`, `Imports::Automation::Maintenances#gate_code` |
| #30 B: part 1 keeps the stock alone (`values: false`); prices, cost, warehouse location and discounts are part 2, under a switch of their own, `IMPORT_AUTOMATION_PRICES` (owner, 2026-12-16). As built: in runs apart from the stock's, a cost and a location only over what the import wrote, the stock's limits counted apart. | `Imports::Automation::Writer`, `Imports::Automation::Prices` |
| #168: "IN STOCK" at FNC becomes "Released in China" with us at once (owner, 2026-12-29); for this one value it replaces "the stock alone" of #30 B and the decision of 2026-12-10 that only products the import created get a warehouse location. As built: only from "In Production", for products created or taken over, after the stock, once per arrival. | `Shopify::WarehousePlace`, `Imports::GoodsArrived`, `Imports::Automation::PlaceCheck` |
| #30 C: the stock runs in every stage but `off` (owner, 2026-12-16). | `FeedSettings.import_automation_keeps_stock?` |
| #30 D: a failed or unknown write is written again only where a later reading shows the number it started from; otherwise the product waits for a person (`stock_in_doubt`); the third in a business day, a write the shop did not show as written counted too, ends the day's stock writes (owner, 2026-12-16). | `Imports::Automation::MaintenanceCheck#in_doubt?`, `Maintenances::DOUBTS_A_DAY` |
| #29 A: a fourth stage `activate` does what `drafts` does and activates; no switch of its own; it needs `IMPORT_AUTOMATION_SHOP`; the first live run is the owner's word, with both limits at 1 (owner, 2026-12-17). | `FeedSettings::IMPORT_AUTOMATION_ACTIVATE_STAGES`, `ImportRun#activates?` |
| #29 B: a draft waits 48 hours from its creation; 1 to 336, never 0 (owner, 2026-12-17). | `FeedSettings.import_automation_activate_after_hours` |
| #29 C: only drafts the scheduled run created itself, those created before the release included, oldest first (owner, 2026-12-17). | `Imports::Automation::ActivationCheck#candidate_ids` |
| #29 D: at most 3 activations a run and 10 a business day, counted by attempts (owner, 2026-12-17). | `FeedSettings.import_automation_activations_per_run`, `…_per_day` |
| #29 E: one attempt per product, ever; a failed or unknown activation, or a failed or unknown draft, ends the business day's activations (owner, 2026-12-17). | `scheduled_activations`, `Imports::Automation::Activations` (`doubt_today`) |
| #29 F: a draft that is sold out or closed, or whose stock the rule would lower, waits for a person (owner, 2026-12-17); and, as the conservative reading, one whose shop number or supplier state is not known waits too. | `Imports::Automation::ActivationCheck` (`stock_unknown`, `supplier_unknown`, `stock_to_lower`, `nothing_on_offer`) |
| #101: the supplier's words, then the photos with any entry of the shop's editions or the versions' colours, then letters (owner, 2026-12-21). | `Imports::VariantProposal#decide`, `Imports::VariantDifference` |
| #101: an option that ends with letters holds without a person (owner, 2026-12-21). | `Imports::VariantProposal#scope`, `#relevant_doubts` |
| #101 GA, as built: an entry or a colour from the photos that fails a check is not used, the note says so, and the versions are lettered. | `Imports::VariantDifference::Finding` (`unused`) |
| #101 GB, as built: a version named beyond a letter beside one nothing names, also after the photos, waits for a person. | `Imports::VariantProposal#scope`, `#lone_letter`, `#editions` |
| #101 GC, as built: the deploy asks again, once, the waiting listings not in the shop with an option of versions that holds nothing. | `Imports::Steps::ProposeVariantValues#alternate_fingerprints` |
| #101 GD, as built: a letter by code that would cross one the supplier wrote is not given; the option waits. | `Imports::VariantProposal#letters` |
| #101, as built: a bare letter beside a value nothing names ("A" / "Tokomaki") is lettered as a whole; beside one that names a colour of the shop the option waits. | `Imports::VariantProposal#editions`, `#names_colour?` |
| #101, as built: a colour or an edition a variant holds is not dropped for a letter: it stays with its origin and its open doubt, or the listing waits. | `Imports::VariantProposal#held?`, `#keep_colours`, `#keep`, `#unconfirmed` |
| #101, as built: an open doubt is about variants, and outlives every way a run can end; one a person accepted does not come back. | `Imports::Steps::ProposeVariantValues#doubted`, `Imports::Pipeline#skip`, `Imports::VariantProposal#unconfirmed` |
| #101, as built: a model's Regular, Deluxe or Exclusive no photo bore out waits until a person sets that value. | `Imports::VariantProposal#unproven`, `#refused` |
| #101, as built: a bare letter beside editions written out waits for a person, unless its variant holds it. | `Imports::VariantProposal#bare_beside_named` |
| #101, as built: versions not told apart get no letter while a photo waits for a person's decision. | `Imports::Steps::ProposeVariantValues#unseen_photos?` |
| #30 E: an entered discount goes live at the next run and ends by itself, and a price lowered by hand is raised back to the plan's (owner, 2026-12-16). As built: when the run next writes that product's prices. | `Imports::Automation::Prices`, `Imports::Automation::PriceCheck` |

## Known limits

* The variant question sees the supplier's description up to 60 lines and
  2,500 characters: lines beyond the bound are not seen. The tab
  "Specifications" is not sent. A listing prepared before #96 whose
  proposal holds is not read again; `bin/rails imports:variant_evidence`
  counts the waiting listings with lines before and after the deploy.
* A picture the supplier replaces under the same address is noticed when a
  step fetches it, or when the synchronisation asks for its `ETag` again
  (after `IMAGE_CHECK_TTL`, 30 days): until then the shop, which fetches
  the supplier's address itself, may show a file no review saw. A response
  without an `ETag` is told by its bytes alone, so that a file compressed
  again counts as changed there and is reviewed again. The same picture in
  two products is reviewed once only while both arrive with the same bytes.
  A listing comparison that could not fetch a photo before #120 stays a
  person's case. A description's record from before #100 (and an analysis'
  of version 2) still names the squished description with its payment plan
  and shipping table: a new price there makes those steps due, once.
* The cut of the supplier's description knows closed lists of words and
  labels, and drops whole lines. A line with a listed word ("pieces",
  "shipping") or a money amount is missing from the description prompt with
  whatever it says about the statue; a line that names a date, a scale or an
  edition size in other words is kept ("Pre-order closes on June 30",
  "Expected Q3 2027", "Scale 1/4 and 1/6 available", "Edition size is 299").
  What passes 2,500 characters in all is not sent.
* The analysis sees the first five approved photos only: a version, a part or
  another product shown further back in the gallery is not seen. A concern
  the model does not raise is seen by nobody; `bin/rails imports:concerns
  LIST=yes` shows what version 2 raised and version 3 did not.
* An addon is attached by creating a `prepared_variant_sources` row with role
  `addon`; there is no screen for it yet. If the supplier removes the addon's
  variant, the link goes with it and the basis is the variant's own price
  again.
* A pre-order that reappears in stock under a new listing, and a listing in
  stock that is gone or discontinued and reappears in stock under a new
  one, joins its product of the shop (see "A successor listing"). Any other
  listing that reappears under a new supplier ID (a pre-order whose product
  is not in the shop, a pre-order rebuilt as a pre-order, a second listing
  by mistake) is reported as a `possible_duplicate`, with a numbered SKU
  proposed in case it is another statue; joining two such listings has no
  screen yet (#25). Until then one of the two is excluded by hand.
* The comparison of titles has met few real titles: the panel shows what
  was left of each, so that the first proposals can be read before the
  owner switches `IMPORT_JOIN_SUCCESSORS` on. A candidate is found by the
  pages' studio and character, not by the title.
* The listing comparison and the thresholds of the visual fingerprints have
  met no real photo: the specs make their pictures. The panel shows the
  pairs of photos that agreed, so that the first proposals can be read
  before the owner switches `IMPORT_JOIN_SUCCESSORS` on.
* Running the analysis again asks the model only when the question changed
  (other images, other listing data, a new prompt version). There is no
  switch yet that sets a cached answer aside.
* A prepared product whose supplier listing no longer exists has no page in
  the admin interface: it appears in the overview without a link. The
  synchronisation never deletes a listing, so this needs a manual deletion.
* The reading of variant options has met no real listing beyond the
  owner's examples, which the specs build as rows with their verbatim
  values: the first proposals after the deploy are to be read in the admin
  interface before stage 2 (#28) pushes by itself.
* The comparison of versions sees at most ten approved photos; a version
  shown only in a photo beyond them is not seen, and the versions are then
  not told, and are lettered. An option of four versions without a set, or
  of two sets, is not compared: it is lettered without a look at the photos,
  and holds. A listing without an approved photo gets its letters at once,
  and they stay when a photo is approved later (it is not `ready` before).
  A set code does not recognise by its
  words makes the option one of four values. A product prepared before the rule keeps what it was
  proposed and is corrected by a person.
* A listing that waited before #101 with a missing value and, unsaid, a doubt
  about another keeps no trace of that doubt: a record of that time names
  the missing value only. Once the missing value is settled, the doubtful one
  counts as settled too, also where the model is no surer. The page shows
  what the model proposed; it stays back from the scheduled drafts while
  `IMPORT_AUTOMATION_MODEL_VARIANTS` is off.
* Where versions wait for a photo nobody decided about, the reason offers to
  approve the photo or to leave it out. A photo that could never be fetched
  cannot be shown to a model once it is approved: the step then fails, up to
  its last attempt. Leaving such a photo out works.
* The image order is chosen and shown, not sent: the push still sends the
  supplier's order (#80, part 2). The first 27 approved photos are
  described. With model work off, or a budget used up, the step waits and
  the product is `ready` in the supplier's order: a place a person set is
  kept and shown, and the other is chosen once model work is on.
  Products prepared before the step existed keep the supplier's order
  unless a person places an image.
* The admin interface has been rendered against the local development data
  and is covered by request specs; nobody has worked a real backlog with it.
* The preparation has run against the model stand-ins of the test suite only.
  See `AI.md`, "What has not been exercised yet".
* The scheduled run has run against the stand-ins of the test suite only:
  not on Heroku Scheduler, not against the live shop, Seal or a model. Its
  stage `drafts` has created no draft in the live shop yet: the first run
  is the owner's, with both limits at 1 (`HEROKU_DEPLOYMENT.md`, "Switching
  on stage 2 of the scheduled run"). Its stage `activate` has activated
  nothing in the live shop yet: the first run is the owner's, with both
  activation limits at 1 ("Switching on stage 3 of the scheduled run").
* `ProductPreparationJob` does nothing when another process works on the
  product at that moment, a scheduled run included: the page then shows the
  steps as they were, and the person queues the run again. The scheduled run
  leaves a product alone once a person queued a run for it, so this needs a
  click while the schedule works on that very product (its preparation,
  which takes longer with model work, or its dry run).

## Not built yet

Availability of a product after it was written beyond its stock, splitting
listings and joining any two listings (#25, #24; a successor listing is
joined, see "A successor listing"), and anything that runs a completion on
a schedule: the scheduled run prepares and makes
dry runs (stage `dry_run`), creates new products as drafts (stages
`drafts` and `activate`, #28), activates the drafts it created (stage
`activate`, #29), and keeps the stock where the owner switched that on
(#30, part 1), with "Released in China" for goods that arrived (#168), and
the prices where the owner switched those on too (#30, part 2).

The connection to the shop exists ([`SHOPIFY.md`](SHOPIFY.md)):
`bin/rails shopify:references` reads what a product refers to (and takes the
shop's franchises into the directory, so that a franchise the shop has needs
no confirmation; a push reads it again where it is older than a day),
`bin/rails shopify:link` finds and links the products the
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
