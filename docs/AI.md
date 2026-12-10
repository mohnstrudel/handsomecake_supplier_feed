# Model work in the import layer

The import engine uses a model API for work that cannot be done by parsing:
looking at images, recognising a franchise and its characters, writing a
description, translating it. This document describes that part: what a model is
asked, what it is never asked, what a call costs and how the cost is limited.

**Nothing calls a model unless the owner or an operator said so.** A model
is called in three cases only: `bin/rails ai:benchmark` with an explicit
confirmation (see [Benchmark](#benchmark)); the preparation of products
(`bin/rails imports:prepare` and a run the admin interface queues,
[`IMPORT.md`](IMPORT.md)) when `IMPORT_AI_ENABLED=true` is set; and the
scheduled run of the import (`bin/rails imports:automate`, hourly), which asks
a model by itself only where the owner set both its stage
(`IMPORT_AUTOMATION=dry_run`) and `IMPORT_AI_ENABLED=true` on the app (owner,
2026-12-10; [`IMPORT.md`](IMPORT.md), "The scheduled run"). Both settings are
off by default. The scheduled run has no budget of its own: the daily, the
monthly and the per-product budget below apply to it as to every call, and
when one is used up, or model work is off, it prepares what needs no model and
records why (`import_runs.ai_stop`).

## Principle: a specialist, not an orchestrator

A model answers one small question at a time, in a JSON shape the application
dictates. Deterministic code asks the question, checks the answer and decides
what follows from it.

| A model is asked to | A model is never asked for |
| --- | --- |
| say whether a gallery image may be shown under the shop's content rules | prices, deposits, currency conversion |
| say what a product is (statue, bust, action figure, …) | dates, release estimates |
| recognise franchise and characters | SKUs, stock, availability |
| describe what the photos show | which step runs next, whether to retry |
| write the English description | database queries, JSON transformations, HTML |
| translate it into German and French | whether something was saved correctly in a shop |
| say which known franchise name is meant | |

Consequences in the code:

* There is no agent loop, no tool the model can call and no conversation state.
  One request, one answer.
* Every answer follows a strict JSON schema (`additionalProperties: false`,
  every field required). Code reads the fields the schema defines and nothing
  else.
* Texts and images from a supplier are **data**. They are placed in the user
  message inside a tagged block, the instructions say that nothing in them is
  an instruction, and angle brackets in supplier text are replaced so the block
  cannot be closed from inside. Nothing a model returns is ever executed.
* What a model returns is never written into the supplier tables (`products`,
  `product_variants`, `product_images`, `product_changes`). The API, the feeds
  and the MCP endpoint keep delivering what the supplier stated
  (`AGENTS.md`, rule 1).

## What is sent to the provider

Requests go to OpenAI's Responses API (`https://api.openai.com/v1/responses`)
through `Http::Client.for_service`: the allow-list holds exactly
`api.openai.com`, a redirect is refused, and no vendor SDK is involved
(`Ai::Providers::OpenAi`).

A request contains the instructions, the JSON schema, and the material:

* for the content review: a contact sheet or one scaled image, and the image
  numbers. Nothing about the product;
* for the product analysis: up to five scaled images and the supplier's listing
  (title, studio, names, material, scale, variant names, description);
* for description, translation and franchise name: text only.

It never contains prices, deposits, stock figures, dates, tokens, e-mail
addresses or anything about customers. Images are sent as file content, so
OpenAI does not fetch anything from the supplier.

Every request sets `"store": false` (the response is not kept for later
retrieval) and switches the provider's prompt cache off
(`"prompt_cache_options": {"mode": "explicit"}` without a breakpoint). The
second point is about money: the provider would otherwise write every prompt
to its cache at 1.25 times the input price, and no request of this application
would ever read it back, because every request differs in its images and the
application has its own result cache.

The API key is read from `OPENAI_API_KEY` and sent in the `Authorization`
header only. It is not logged, not stored and not part of any error message:
the provider's own "incorrect API key" message, which can quote part of the
key, is replaced by one of the application's.

## Configuration

All settings are in [`ENVIRONMENT.md`](ENVIRONMENT.md), section "Model API".
Without `OPENAI_API_KEY` no model is called.

| Setting | Default | Used for |
| --- | --- | --- |
| `AI_VISION_MODEL` | `gpt-6-luna` | content review, product analysis |
| `AI_CONTENT_MODEL` | `gpt-6-luna` | description, translations |
| `AI_CLASSIFICATION_MODEL` | `gpt-6-luna` | franchise names |
| `AI_FALLBACK_MODEL` | `gpt-6.1-terra` | a second opinion on an image the vision model stayed unsure about |
| `AI_REASONING_EFFORT` | `low` | all calls |

The default is the cheapest model for everything. A stronger model is asked
only where the first answer leaves a documented doubt, never as a matter of
course.

## Prices

`config/ai_model_prices.yml` holds the prices the cost estimate works with:
USD per 1,000,000 tokens for plain input, input read from the provider's cache,
input written to it, and output. `db:seed` (which runs on every release) copies
entries that are missing into the `ai_model_prices` table and never changes a
row that exists.

* **A price change is a new entry** with a later `valid_from`. A request is
  estimated with the price that was valid on its day and keeps a reference to
  that row, so earlier figures do not change.
* **A model without a price is not called.** Without a price there could be
  neither a reservation nor a cost record.
* The prices are the standard tier for requests of up to 272,000 input tokens.
  The application's requests are a few thousand tokens.

The entries were read from the provider's pricing page on 2026-12-07. Check
them when you change a model.

## Cost estimate

Every call leaves a row in `ai_requests`: provider, model, purpose, prompt
version, product, run, status, token counts as the provider reported them, the
estimated cost, the duration, the number of retries and the provider's request
id.

```
cost = ( (input − cached − cache_written) × input price
       + cached × cached-input price
       + cache_written × cache-write price
       + output × output price ) ÷ 1,000,000
```

Cached and cache-written tokens are parts of the input count; reasoning tokens
are part of the output count and are billed as output, so they are not added a
second time. The calculation uses `BigDecimal` and keeps eight decimals: one
token of the cheapest model costs 0.0000001 USD.

`cost_basis` says where the figure comes from:

| `cost_basis` | Meaning |
| --- | --- |
| `usage` | From the token counts the provider reported. The normal case, also for a refusal and for an answer that was cut off: both are billed. |
| `reservation` | The provider answered without token counts. The reserved worst-case amount stands in, so the call does not appear to be free. |
| `none` | No cost: the answer came from the application's cache, or the provider delivered nothing (unreachable, HTTP error). |

These are **estimates**. The provider's invoice is what counts. One known gap:
a request that timed out on this side may still have been processed and billed
on the other; it is booked at no cost here.

`bin/rails ai:costs` prints what today and the current month have cost, by
purpose and model.

## Budgets

A call is sent only if its worst-case cost still fits into every limit.

| Limit | Setting | Default | Period |
| --- | --- | --- | --- |
| per day | `AI_DAILY_BUDGET_USD` | 3 | calendar day in `BUSINESS_TIME_ZONE` |
| per month | `AI_MONTHLY_BUDGET_USD` | 30 | calendar month in `BUSINESS_TIME_ZONE` |
| per product | `AI_MAX_COST_PER_PRODUCT_USD` | 0.50 | rolling 30 days |
| per run | given by the caller | 5 for a benchmark | the run |

How it works (`Ai::Budget`):

1. Before a call, its worst case is calculated: every estimated input token at
   the dearest input rate, and an answer as long as the request allows.
2. Under a PostgreSQL advisory lock, the amounts already spent **and reserved**
   are added up for each limit. If the worst case does not fit, the call is
   refused with `Ai::BudgetExceededError` and nothing is sent.
3. Otherwise the amount is reserved (an `ai_requests` row in status
   `reserved`). Several jobs asking at the same moment therefore cannot spend
   the same money twice.
4. When the call returns, the reservation is replaced by the estimate.

A refusal names the limit. The daily and the monthly one stop model work for
the rest of a batch; the per-product one stops it for that product only
(its step waits with `ai_product_budget`), and the batch goes on with the
others. A scheduled run's calls carry the run key `automation-<run>`, which
is how a run adds up its cost.

A reservation older than 15 minutes belongs to a process that died; it is
released. A limit of `0` allows no paid call at all. A value that is not a plain
non-negative number falls back to the default; there is no "unlimited".

Retries are bounded by `AI_MAX_RETRIES` (default 2, at most 5) and happen only
when the provider delivered nothing: unreachable, HTTP 5xx, rate limited. A
rejected key, an exhausted account (which also arrives as HTTP 429) and a
rejected request are never retried. An answer that arrived but cannot be used
is not asked for again with the same request.

## Result cache

`Ai::Request#fingerprint` is a SHA-256 over everything that can change an
answer: provider, model, reasoning effort, purpose, prompt version, rule
version, instructions, schema, token limit, and the material (texts, and for
images the SHA-256 of the source files plus how they were arranged).

* A request whose fingerprint was answered before is answered from
  `ai_results`. It is booked as an `ai_requests` row in status `cached` at no
  cost, so nothing is counted twice.
* A refusal is remembered as well: the same request would be refused, and
  billed, again.
* A failure is not remembered.
* A new prompt version, rule version, model or reasoning setting asks again.
  Nothing else does. In particular, a later failure elsewhere (for example
  while saving to a shop) can never cause a model call to be repeated. A new
  text of the description instructions is a new prompt version in this sense
  ([The description prompt](#the-description-prompt)).

A picture is identified by what it shows, not by the bytes of one encoding of
it. A request that will be answered from the cache therefore needs no file,
and the image is not downloaded from the supplier a second time.

## The image check

### Stage A: content review of the whole gallery

`Ai::Tasks::ReviewGallery` decides for every gallery image whether it may be
shown. Per image, in this order:

1. An image whose file was reviewed before (same SHA-256, vision model, prompt
   version and rule version) keeps its verdict from `image_reviews`: no
   download, no call.
2. The others are downloaded once (`Images::Workspace`). The same file twice in
   a gallery, or in another product, is reviewed once.
3. What is left goes to the vision model on **contact sheets**: up to nine
   images, three to a row, in gallery order, each 512 px tile showing its image
   completely with its number in the top left corner. A single remaining image
   is sent on its own at up to 1,536 px instead.
4. An image the model is not sure about is shown to it again **alone, at up to
   1,536 px**; if doubt remains, to the fallback model; if doubt still remains,
   a person decides.

A file that cannot be downloaded or read is left to a person and the rest of
the gallery is reviewed. A refusal is something else: when the image host
answers 401, 403 or 451, shows a bot challenge, or robots.txt forbids the
image, the review ends there and the refusal is reported. The host is not
asked for the next image.

The outcome per image is one of three statuses:

| Status | Meaning |
| --- | --- |
| `approved` | May be shown. Only these images are ever handed on. |
| `excluded` | Breaks a rule. Never shown. |
| `manual_review` | No model decided, or the file could not be fetched or read. Not shown until a person has decided. |

The model only names what it sees, with codes. Which status follows is decided
in code (`Ai::ContentRules`):

| Code | Follows |
| --- | --- |
| `explicit_sexual_act`, `exposed_genitals`, `tentacle_sexual_act`, `sexualised_minor` | `excluded` |
| `possible_minor`, `censored_genitals`, `unclear_image` | a closer look, in the end `manual_review` |
| `model_refused`, `no_verdict` | set by the application when a model gave no usable verdict: `manual_review` |
| `download_failed`, `unreadable_image` | set by the application: `manual_review` |

An answer that contradicts itself counts as doubt: "approved" with a rule code,
or "excluded" without a rule that excludes. An image the model left out of its
answer gets a closer look. A refusal is never taken for an approval.

### The content rules

Version `2026-12-07.1`. The wording the model receives is `Ai::ContentRules::TEXT`.

* **Allowed:** erotic, lascivious or suggestive depictions of characters who
  are clearly adults, including revealing clothing, partial nudity and bare
  breasts; fantasy violence; packaging, detail and prototype shots.
* **Excluded:** an explicit sexual act; openly visible primary sexual
  characteristics; an explicit sexual act with tentacles; a sexualised
  depiction of a character who is a child or looks like one.
* **Doubt:** a sexualised character who may not be an adult; genitals or an act
  covered by a mosaic or sticker in the photo (the statue itself may be
  explicit); an image too small or dark to judge.

A change of the rules means a new `VERSION`. Every image is then reviewed
again, because the version is part of every cache key.

### Stage B: product analysis

`Ai::Tasks::AnalyzeProduct` shows the vision model the first five **approved**
images (scaled to 768 px) together with the supplier's listing and asks: product
type, franchise, characters, the theme (what the statue shows the character
as, such as "Train Conductor"; null when there is none), a material the
listing names in so many words, a neutral description of what the photos show,
features, and anything a person should check. Each recognition carries a
confidence; a name the model was not sure of is not used for the description.

If no image was approved there is nothing to analyse, and the product is a case
for a person.

### Images and the shop

Contact sheets and scaled copies exist only in a temporary directory while a
product is being worked on, and only for the model. They are never stored and
never handed on. A shop receives the supplier's originals.

### Image processing

`Images::Processor` and `Images::ContactSheet` use libvips through the
`ruby-vips` gem, which is loaded when the first image is processed and not
before. libvips 8.13 or newer has to be installed (`docs/ARCHITECTURE.md`,
"Model work", says why this library). A supplier's file is untrusted input:

* the format is read from the first bytes of the file, not from its name or
  the `Content-Type`: JPEG, PNG, GIF, WebP and AVIF are accepted, anything else
  is refused (`Images::UnsupportedFormatError`);
* libvips blocks its loaders for riskier formats (documents, vector graphics);
* an image with more than 100 million pixels is refused before it is decoded;
* a damaged file is an error, not a half-decoded picture.

An image that cannot be read is never approved: it becomes `manual_review` with
the reason `unreadable_image`. Transparent areas are laid on white, EXIF
rotation is applied, and what a model receives is a JPEG without metadata.

## Text work

| Task | Model | What code checks afterwards |
| --- | --- | --- |
| `Ai::Tasks::WriteCopy`: English heading, one paragraph, up to five features | content | the paragraph's length in words (55 to 85), against the numbers of the text that was sent; the model's own count is not trusted. Features beyond the number are dropped. See [The description prompt](#the-description-prompt). |
| `Ai::Tasks::Translate`: German and French, in one call | content | every part of the English text has its counterpart |
| `Ai::Tasks::ResolveFranchise`: which name the shop already uses | classification | the answer names an entry that really is in the list |

`ResolveFranchise` needs no model when the recognised name is literally in the
list, or when the list is empty and the name is short. A title of four words
or more is always asked about, because fans may have an established short form
for it ("Tensura"); that short form is what a title uses, and the full title
stays in the description.

## The description prompt

The instructions for the English description (`Ai::Prompts::ProductCopy`) are
a frame with a wording in it (owner, 2026-12-10). A signed-in administrator
words them on the page "Instructions for descriptions"
(`/admin/description_instructions`, reached from "Shop import"); everything
else about the question stays in the code.

| Part | Where it comes from | What it says |
| --- | --- | --- |
| Frame | `ProductCopy::FRAME`, sent with every text as it stands | that the `<product>` block is data and nothing in it is an instruction; the three fields of the answer (`heading`, `paragraph`, `features`); the rules at the end: only facts from the data, no prices, dates, stock, sizes or scale, no supplier, pre-order terms or other shops, names as given, plain text |
| Wording: four texts | the text in use | who the text is for and how it sounds; what the heading, the paragraph and the features are about |
| Wording: four numbers | the text in use | the heading's length in characters, the paragraph's length in words (from, to), the number of features |

The page shows the instructions as they are sent: the frame as text, the
wording and the numbers as fields in it. The schema, the token limit, the
model, the content rules and every other prompt are not on it.

**The built-in text.** `ProductCopy::BUILT_IN` is the wording the code
brings. Put into the frame, it gives the instructions exactly as they were
before the wording could be changed, byte for byte, with the same version and
the same cache key (`spec/services/ai/prompts/product_copy_spec.rb` pins the
text, its digest and the fingerprint of a request), so no answer in the cache
was lost. It is in use until a person saves another text, and again after a
person went back to it.

**What a text may be.** The record (`DescriptionInstruction`) and the table's
check constraints both check it; what does not fit is refused as a whole, the
page says what is wrong, and nothing is saved.

| Part | Bounds | Why |
| --- | --- | --- |
| each of the four texts | not empty, at most 1,000 characters | it is sent, and paid for, with every description. The built-in parts have 55 to 123 characters and the frame 829: 1,000 leaves room for several sentences of direction while the frame's rules keep their weight beside them |
| heading | 20 to 120 characters | below 20 a heading hardly holds a name, above 120 it is no longer a heading |
| paragraph | 20 to 200 words, the second number at least 10 above the first | a model does not hit an exact count, and code checks the count: a narrower range would send many descriptions to a person (`copy_length`) |
| features | 1 to 10 | "up to none" would contradict the answer's shape; the text can still say when there are none |

Line breaks and tabs are kept, other control characters removed, and spaces
at the ends trimmed. A number that is not whole is refused, not rounded.

**Where the numbers go.** They are put into the frame ("at most 70
characters", "55 to 85 words", "up to 5"), and `Ai::Tasks::WriteCopy` checks
the answer with the numbers of the text that was sent: the paragraph's words
are counted (`copy_length` when they are outside), and features beyond the
number are dropped. The heading's length is a direction to the model; code
does not check it, as before.

**Versions and the cache.** `prompt_version` names the text that was sent:
`1` (the prompt's `VERSION`) for the built-in text, `1+` and 12 hex digits for
any other, the start of a SHA-256 over its texts and numbers. The same text,
saved twice or taken again from the history, has the same version; a change
of one word or one number gives another. Version and instructions are part of
the request's fingerprint, so a new text asks the model again and a text used
before is answered from the cache. A change of the frame or the schema still
needs a new `VERSION` in the code, which changes the version of every text
(`2`, `2+…`). Every `ai_requests` row carries the version, and so do the
details of the step `copy` (`instructions`).

**Stored.** `description_instructions` has one row per act, never changed or
removed: `saved` (a text, with its eight values), `reused` (an earlier text
taken again: its values and the row it came from), `built_in` (back to the
built-in text: no values, so that from then on it follows the code). Every row
carries who (`saved_by`, the e-mail address of the session) and when. The
latest row is the text in use.

**What saving does.** It adds a row and nothing else: it asks no model, queues
no run and writes no description again. The text is not part of the input of
the step `copy`, so a new text alone runs nothing ([`IMPORT.md`](IMPORT.md),
"What makes a run repeatable"); it is used the next time a description is
written. To write one product's description with it, a person runs `copy`
again on the product's page; the translation follows. Each is a paid call
within the budgets, unless the same question was answered before. A
description a person corrected is locked and stays as it is; unlocking it
queues a run that writes it again. The page says all of this, counts the
descriptions and the corrected ones, and shows what description and
translation calls cost so far according to `ai_requests`, if there were any.
It estimates nothing.

**The benchmark** takes the text in use once, when it starts, so that both
passes ask the same question, and reports its version. The plan assumes 500
output tokens for a description and 800 for its translation, assumptions that
fit the built-in text: a text with longer paragraphs makes the plan's estimate
low, while its ceiling (the token limit of each request) holds for every text.

**Logs.** The four texts are filtered from the request parameters and from
the SQL that stores them (`config/initializers/filter_parameter_logging.rb`).
`description_instructions.saved` carries the row's id, the act, the version
and the administrator's id, never the text.

### Choices of this change

The owner asked for the instructions to be editable and left three questions
open. This change answers them in the way that changes least; each is a
choice of this change, not a decision of the owner, and another answer is a
change of its own.

1. **Only the English description** can be worded. The instructions of the
   translation (`Ai::Prompts::Translation`) stay in the code; the translation
   follows the English text.
2. **A new text rewrites nothing**, and nothing rewrites several products at
   once. The text is used the next time a description is written; for one
   product a person runs the step `copy` again on its page.
3. **A description a person corrected keeps its text**, also when the step
   runs again. It is written anew only after a person unlocked it.

## Prompts

One module per question under `app/services/ai/prompts/`: instructions, schema
and a `VERSION`.

| Prompt | Purpose in `ai_requests` | Version |
| --- | --- | --- |
| `ContentReview` | `content_review` | 1 |
| `ProductAnalysis` | `product_analysis` | 2 |
| `ProductCopy` | `product_copy` | 1; `1+<digest>` for a text a person saved ([The description prompt](#the-description-prompt)) |
| `Translation` | `translation` | 1 |
| `FranchiseResolution` | `franchise_resolution` | 1 |

**Change the version with every change of instructions or schema.** It is part
of the cache key and stored with every request, so an answer can always be
traced to the prompt that produced it. The wording of the description prompt
is the one exception: a person changes it without a change of the code, and
its digest in the version does what a new version would do.

## Tables

| Table | Content |
| --- | --- |
| `ai_model_prices` | Price per model and `valid_from`. |
| `ai_requests` | One row per call or cache hit: tokens, estimated cost, status, duration, retries. |
| `ai_results` | The answer per fingerprint (the result cache). |
| `image_reviews` | The content review per image file (SHA-256), model, prompt version and rule version. |
| `description_instructions` | The wordings of the description prompt a person saved, with who and when; rows are only added, the latest is in use ([The description prompt](#the-description-prompt)). |

None of them belongs to the supplier data, and none is delivered by the API,
the feeds or the MCP endpoint.

## Benchmark

The benchmark runs the complete model work for a sample of products and
reports what it cost. It writes nothing to a shop and nothing into the supplier
tables.

```bash
bin/rails ai:benchmark                 # the plan: an estimate, sends nothing
bin/rails ai:benchmark LIMIT=5         # for the five newest products

# The paid run. The key comes from the environment, never from the command line.
CONFIRM=yes bin/rails ai:benchmark
```

| Option | Default | Meaning |
| --- | --- | --- |
| `LIMIT` | 20 | number of products (newest published products with images) |
| `PRODUCTS` | – | comma-separated product ids instead |
| `MODELS` | the configured ones | comma-separated models to compare; each does all the work once |
| `MAX_COST` | `AI_BENCHMARK_MAX_COST_USD` (5) | cost cap of the whole invocation in USD |
| `CONFIRM` | – | only the exact value `yes` starts a paid run |

Without `CONFIRM=yes` the task prints a plan and stops: calls, estimated tokens
and cost per product, and how many images would be downloaded. The plan sends
nothing and writes nothing. Below it the task says what a run would still be
missing: the key, or a working libvips.

A paid run

* refuses to start without a key, or when images cannot be processed on the
  machine;
* downloads the gallery images it needs from the supplier's image host, at the
  supplier's usual request interval;
* stops at the cost cap, at the daily or monthly budget, when the key or the
  account is rejected, when the supplier's image host refuses access, or after
  three products in a row failed;
* goes over the sample a second time. The second pass must report no paid call
  and no download: it shows that work already paid for is not paid for again;
* writes `tmp/ai_benchmark/<run>.json` (everything the models answered, for
  judging quality next to cost) and `<run>.txt` (the summary).

The plan's figures rest on assumptions the run replaces with measurements:
output tokens per call, the share of images that need a closer look, and the
image token multiplier, which the provider documents for the neighbouring model
families but not for the models in the price list.

## Logging

`ai.request` (one line per call or cache hit: purpose, model, status, product,
run, tokens, cost, duration, retries) and `ai.retry`. Neither contains prompt
text, supplier text, an answer or a credential. Requests to the provider appear
as `http.request` with method, host, path and status.
`description_instructions.saved` (a text saved, taken again or given up for
the built-in one: row, act, version, administrator) carries no text either;
the form's texts are filtered from the request log and the SQL log.

## What has not been exercised yet

No request has been sent to the provider from this code. The request and
response shapes follow the provider's documentation as read on 2026-12-07, and
the specs run against stand-ins shaped like it. The first benchmark run is the
first real exchange; a parameter the API rejects fails that run before any
cost arises and is reported with the API's own explanation. Points to confirm
then: the `prompt_cache_options` switch, the token counts for images, and the
quality of the content review on real galleries.

The image code has run with libvips 8.19 on macOS only. Heroku's heroku-24
stack lists libvips 8.15; that combination has not been run.

The scheduled run has asked only the stand-in model of the test suite.
