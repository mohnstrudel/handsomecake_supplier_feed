# Fanatic Anime Store (FNC) integration

Supplier slug: `fnc` · adapter: `Suppliers::Fnc::Adapter` ·
catalog: `https://www.fanaticanimestore.com/shop-all/?sort=newest`

Everything below was established by inspecting the live site on 2026-12-03 and
is covered by tests against real (sanitised) pages in `spec/fixtures/fnc/`.

## Permission and robots.txt

FNC's `robots.txt` contains `User-agent: *` → `Disallow: /`. The application
respects robots.txt by default (**`enforce`**): with that policy it refuses to
crawl FNC and every run ends `blocked` before a single catalog request is made.

The operator confirmed that HandsomeCake has FNC's permission for automated
catalog access. That is recorded explicitly on the supplier row as
`configuration["robots_policy"] = "permission_granted"` together with a note
(`robots_permission_note`). In this mode the Disallow rules are not enforced,
but robots.txt is still fetched, its `Crawl-delay` is honoured and the verdict
stays visible.

* The seed writes the policy only when the supplier row is first created
  (`FNC_ROBOTS_POLICY`, default `permission_granted`).
* To withdraw: `Supplier.find_by!(slug: "fnc").tap { |s| s.update!(configuration: s.configuration.merge("robots_policy" => "enforce")) }`
  in `heroku run rails console`.
* **Keep the written permission on file**, and consider asking FNC to allow the
  `HandsomeCakeSupplierFeed` user agent in robots.txt, which would make the
  permission machine-readable.

Independent of the policy, the application never works around access controls:
401/403/451 answers and CAPTCHA / bot-challenge pages stop the run immediately
(`blocked`), with one request and no retry.

## Request footprint

* 10 seconds between requests to `www.fanaticanimestore.com`, 0.5 s between
  `HEAD` requests to the image CDN (`cdn11.bigcommerce.com`), enforced across
  all dynos.
* An hourly incremental run with nothing new costs **2 requests** (two catalog
  pages; robots.txt once a day).
* A new product costs 1 page request, 2 price lookups per variant and one
  `HEAD` per gallery image (first time only; positive checks are reused for 30 days).
* The synchronisation downloads no image. `Images::Download` fetches one on
  demand: one `GET` to the CDN per image, in the same 0.5 s spacing.
* The catalogue walk ([`ARCHITECTURE.md`](ARCHITECTURE.md), "The catalogue
  walk") costs one request per catalogue page, in the same 10 s spacing, in the
  ten minutes after an hourly run: at most about 60 pages an hour, one of them
  the page read last, read again. The recorded pages state 5,767 listings,
  which are 289 pages: about six hourly slices. Where a page says the
  catalogue lost a listing since the page before, the page before is read
  again and then this one (two requests more). It asks for no product page,
  no price lookup and no image.
* The listings a person asked for on "Take in for the stock"
  ([`SHOPIFY.md`](SHOPIFY.md)) cost what a new product costs, in the ten
  minutes after that and never past minute 25: 10 to 15 listings an hour.
* The cards' pictures ([`SHOPIFY.md`](SHOPIFY.md), "The pictures of the
  comparison") cost one `GET` to the CDN per card, once, in the same 0.5 s
  spacing, in what is left of the time before minute 25, five minutes at most:
  up to 600 an hour until every card's picture was read, then only new ones.

## Site facts

FNC is a BigCommerce Stencil storefront.

| What | Where |
| --- | --- |
| Catalog cards | `#product-listing-container article.card[data-entity-id]`, 20 per page |
| Next page | `<link rel="next">` (never computed) |
| A page's place | `.pagination-count`: "Showing 21 to 40 of 5767". The numbered links are a window of pages, no total. |
| Kind of listing, on a card | The title's marker `【PRE-ORDER】` or `【IN-STOCK】`, with the card's category `Shop All/Pre-Order` or `Shop All/IN-STOCK` (`data-product-category`) |
| Whether a card's listing can be bought | The word on `.card-btn a.card-figcaption-button`: "Add To Cart", "Choose Options" (it depends on the option) or "Out of stock" |
| Product ID | `.productView[data-entity-id]` (BigCommerce numeric ID, stable across URL/title changes) |
| Specifications | `dl.productView-info` (`Brand`, `Product name`, `ES`, `Scale`, `Size`, `Price`, `Deposit`, `Materials`, `Estimated release time`) |
| Options | `[data-product-option-change] [data-product-attribute]` radio groups |
| Structured data | JSON-LD `Product`, `var BCData = {…}` |
| Gallery | `.productView-thumbnails a[data-image-gallery-item]` |

## Prices: the listed price is the deposit

For pre-orders, the price shown on the catalog card, on the product page, in
JSON-LD and in Open Graph is the **deposit** (Messmer: `$209.00`). The full
price exists in three places, used in this order:

1. **Storefront option price** – the theme's own
   `POST /remote/v1/product-attributes/<id>` call with the "Full payment"
   choice of the *Payment Choice* option selected (and "Deposit Only" for the
   deposit). No session or login is involved; it is the request the page makes
   when a visitor clicks the option.
2. **`Price` specification field** (`609USD`; `239USD/349USD` for two scales,
   mapped to variants by position and scale).
3. **`Price:` line of the payment plan** in the description.

All candidates are kept (`price_candidates`, API `view=full`). If they disagree
the storefront price wins and a `full_price_mismatch` warning is raised. If no
reliable full price exists, `full_price` is `null`, the product is `partial`,
flagged for review and carries a `full_price_unknown` warning. The deposit is
never promoted to a full price.

*Payment Choice* (Deposit Only / Payment plan / Full payment) is a payment
option, **not** a variant. Variants come from the other options (`figure scale`,
`Version`, …). Products without payment options (in-stock items) use the listed
price as the full price and have no deposit.

Verified live:

| Product | Variants (full / deposit) |
| --- | --- |
| 21577 Singularity Studio Messmer with LED | Default 609.00 / 209.00 USD, balance 400.00, instalments 200.00 + 200.00 |
| 21615 Cloudlslet Studio Yagami Light | 1:6 239.00 / 79.00 · 1:4 349.00 / 129.00 |
| 21632 WeArtDoing Costume Party Ruri & Hiyoko | Regular 249.00 / 89.00 · Pink 249.00 / 89.00 |
| 21624 Rocket Toys Naruto Sage Mode (in stock) | Default 285.00 / no deposit |

## Stock quantity

The theme's `BCData` carries `stock`, and so does each storefront price lookup:

| Product | `stock` |
| --- | --- |
| 21624 Rocket Toys Naruto Sage Mode (in stock) | `1` |
| 21577 Messmer, 21615 Yagami Light, 21632 Ruri & Hiyoko (pre-orders) | `null`, on the page and in every lookup |

So FNC states a quantity for goods in stock and none for pre-orders.

* `products.stock_quantity` is the figure of the page as shown.
* `product_variants.stock_quantity` is the figure of the variant's own lookup.
  A product without options has one variant, which takes the page's figure. A
  variant whose lookup states nothing stays empty; the page's figure is not
  handed down to it.
* Empty means "not stated". A sold-out product without a number is
  `out_of_stock` with an empty quantity, not a quantity of `0`.

The quantity is stored on every fetch, is not a recorded change and is not in
the API (`docs/ARCHITECTURE.md`, "Stock quantity").

## Shipping costs

The description of a product page carries a table headed "Estimated
Shipping cost" (on some pages "Shipping cost"), with the columns *Region*,
*Scale/Version* and *Shipping cost range*:

| Product | Rows that state a number |
| --- | --- |
| 21615 Yagami Light | United States `$40/40-65USD` · CANADA/AU `$50/50-75USD` · EU `$50/50-75USD` |
| 21624 Naruto Sage Mode (in stock) | United States `$40USD` · EU `$40USD` |
| 21577 Messmer, 21632 Ruri & Hiyoko | none: every row says `$USD` |

`PageDocument#shipping_costs` keeps those rows as a source value
(`products.raw_data` → `source_values.shipping_costs`), each as
`{ "region", "scale_version", "cost" }` in the supplier's words and in page
order:

* the table is recognised by its heading row (a *Region* and a *Shipping
  cost* column), not by where it stands; it is read from the one copy of the
  description the page is read from (the page carries it twice);
* a row is kept only where its cost states a number: `$USD` states none and
  is left out; a scale or version only where one is stated: `/` states none;
* nothing is read as an amount, converted or normalised: `$40/40-65USD`
  stays as written. No currency is assumed and no range is resolved.

The rows are for a person who enters the shipping of a variant from 1000 USD
on, where the price rules name none (owner, 2026-12-11; `docs/IMPORT.md`,
"Prices"): the tab "Prepared data" shows them beside that field, as the
supplier's statement. They are provenance, not a column and not content:
`ContentState` leaves source values out, so a reading that differs only in
them records no change. The API's full view and the MCP tool `get_product`,
which deliver the other source values, leave this one out
(`Product::IMPORT_ONLY_SOURCE_VALUES`), and the feeds carry no source value.
A product gets the rows with its next reading or with "Re-run parser" on its
page.

The table's text is part of the description as well (its rows flattened to
`Region | Scale/Version | Shipping cost range`), as it was before: a change of
the table at FNC changes the description, and that is a change of content.

## Images: original resolution

The gallery markup offers width renditions up to `2560w` and a "zoom" URL that
is a 1280×1280 *bounding box* (a downscaled image). BigCommerce's CDN also
serves the untouched upload when the size segment is `original`:

```
…/images/stencil/2560w/products/21577/455643/file.jpg?c=2      printed in the page
…/images/stencil/original/products/21577/455643/file.jpg?c=2   original upload
```

Because the `original` URL is not printed in the page, the adapter confirms it
with a `HEAD` request (HTTP 200, `image/*`) before exposing it
(`url_origin: derived_verified`). If the check fails or is disabled, the largest
URL that literally appears in the page is used (`url_origin: page`) and an
`original_image_unverified` info warning is added. No URL is ever invented.

Only the gallery container is read, so logos, payment icons, tracking pixels
and "related products" never appear. Images are de-duplicated by BigCommerce
image ID, kept in gallery order, the first one is primary, and CDN query
parameters (`?c=2`) are preserved. Only URLs are stored, never image files.

## When a picture was uploaded

FNC states no publication date, on the card or on the product page. The
address of every product picture on the card and in the gallery ends in the
Unix time of its upload, in every rendition:

```
…/images/stencil/698x707/products/21632/457211/6__90744.1796300199.png   uploaded 2026-12-03 12:16:39 UTC
```

`Suppliers::Fnc::PictureTime` reads it, and gives nothing unless the path is
`/products/<id>/<image>/<name>.<ten digits>.<extension>`, the ID is the
listing's own, and the time lies between 2009 and the moment of the reading.
The page's `og:image` has another form, with a size after the time
(`…/products/21632/images/457211/6__90744.1796300199.386.513.png`), and gives
nothing. All 40 cards and every gallery picture of the recorded pages have such a time.
The earliest one is `products.first_picture_at`
([`ARCHITECTURE.md`](ARCHITECTURE.md), "The date of the first picture").

## Normalisation examples

| Source | Normalised |
| --- | --- |
| `H68 W59 D42CM` | `{"height": 68, "width": 59, "depth": 42}` cm |
| `Q3 2027` | `release_date: 2027-09-30`, `release_date_precision: quarter`, raw kept |
| `1:6/1:4` | scale `1:6/1:4`, one variant per scale |
| title tag `【PRE-ORDER】` / `【IN-STOCK】` + stock data | `preorder` / `in_stock` |
| category `PRODUCTS/Video Game/Elden Ring` | franchise `Elden Ring` |

## Known limitations

* **Franchise** is taken only from an explicit specification field or from a
  category path of the form `PRODUCTS/<group>/<franchise>`. Many FNC products
  sit in generic buckets ("Others anime"); their franchise is `null`.
* **Image width/height** are not known (a `HEAD` request does not reveal them);
  the API returns `null`.
* **`byte_size`** comes from the CDN's `Content-Length` for the request made and
  can differ slightly from a browser download (content negotiation).
* **Variant IDs**: when an option is a BigCommerce *modifier* every combination
  reports the same base variant ID; such shared IDs are not exposed as
  `external_id` (the stable `key` built from option IDs identifies the variant).
* **Variant-specific images** are not published by FNC's gallery markup.
* **No publication date** is stated. `first_picture_at` is the upload of the
  first picture; where the supplier replaced every picture before the app first
  saw the listing, it is the time of the replacement.
* **A card's marker is not its state.** On the two recorded catalogue pages
  all 40 titles carry a marker that the category confirms (32 pre-orders, 8 in
  stock), and the buttons say "Choose Options" 33 times, "Add To Cart" 6 times
  and "Out of stock" once, on a card titled `【IN-STOCK】`. So the marker says
  what kind of listing it is and the button whether it can be bought. How the
  card of a closed pre-order looks is not in the recordings: until a walk
  showed one, such a card is "listed, state not told". Whether "Shop All"
  holds every listing is an assumption the first complete walk checks (its
  count of known listings it did not see).
* **A card whose link is not a listing's address** (a slug with a dot, such
  as `/reze-2.0/`, is none to the adapter) is no entry of the synchronisation,
  as before. The page hands it on apart, and the catalogue walk keeps it by
  its ID, without an address. A card no ID can be read from is counted and
  kept nowhere; a walk that read one bears no "not on the catalogue".
* **"Showing 21 to 40 of 5767"** is on both recorded pages. The walk reads
  the total: as its progress, to notice listings removed between two pages,
  and to refuse an end that comes far short of it. That every page states it
  is an assumption; a walk no page told a total bears no "not on the
  catalogue".
* **No "last modified" timestamp** is exposed by the storefront;
  `source_updated_at` stays empty and change detection relies on comparing content.
* More than 24 option combinations per product are not enumerated
  (`too_many_variants` warning).
* Markup changes at FNC surface as `partial`/`failed` products with warnings and
  as failing fixture tests after refreshing the fixtures; they are not silently
  papered over.

## Refreshing the fixtures

```bash
ruby script/sanitize_fixture.rb saved_page.html > spec/fixtures/fnc/<name>.html
```

The sanitiser redacts storefront/API/request tokens, Cloudflare parameters and
personal e-mail addresses. Review the output before committing. The `*.aux.json`
files are the `auxiliary` column of the corresponding `product_snapshots` row.
