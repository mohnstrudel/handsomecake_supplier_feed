# The look of the admin interface

What the admin interface looks like, where each part of that look lives, and
how to change it. The look is called "Docket" (#111): the docket that
travels with a parcel through a workshop. Tiles lie on a warm ground with one
soft shadow, buttons can be pressed, words of state are pills, headings and
figures are set narrow, and a strip of masking tape lies on what waits for a
person.

#111 was built in five steps: the foundation (the colours and the three
grounds, the fonts, the components, the frame, the sign-in page), the
dashboard, the lists, the product page, and the further pages.

The stylesheet has one file per area (`components/base`, `frame`,
`dashboard`, `lists`, `product`, `rest`), so that work on
one area does not touch another's file. What more than one area uses belongs in `base`.

## The preview and the mockups

| File | Shows | Used for |
| --- | --- | --- |
| `docket.html` | the preview the owner chose: the dashboard, Products and a product, on the three grounds, with everything in it made up. Open it from the disk; the app does not serve it. Its fonts are the app's own files | the direction of every step of #111 |
| `dashboard.png`, `product.png` | the owner's two mockups for #77 | how the pages of #77 are arranged; their colours and type are history |

They are the direction, not a specification to the pixel: where a preview
shows something a rule of `AGENTS.md` forbids (a product picture that is not
approved, a name the app does not have), the rule holds. The preview's
drawings are its own, made of simple shapes; its products, numbers and
people do not exist, and none may be replaced by a real one.

## Where to change what

| To change | Edit | Then |
| --- | --- | --- |
| a colour, a radius, the shadow, a font's name, the rail's width | `app/assets/tailwind/tokens.css` | `spec/assets/design_tokens_spec.rb` holds the colours the owner chose and computes every contrast on each ground |
| a colour of one ground, or a further ground | the six colours in `tokens.css` (`body[data-ground="…"]`) and the sample; for a further one `AdminUser::GROUNDS`, the check constraint `admin_users_ground_known` and `Admin::NavigationHelper::GROUND_SAMPLES` ("The ground" below) | `design_tokens_spec.rb`, `spec/requests/admin/grounds_spec.rb` |
| a font file | `app/assets/fonts/`, its `@font-face` in `base.css`, the `preload_link_tag`s of the two layouts, `LICENSES.md` | the checksums in `spec/assets/stylesheet_build_spec.rb` |
| an icon | `Admin::IconHelper::ICONS` (`app/helpers/admin/icon_helper.rb`): the inner shapes of the icon's SVG, under its name | `LICENSES.md` if the source changes |
| the logo | `app/assets/images/logo.svg`: the grid of letters in its comment, then the rectangles (below) | `spec/assets/logo_spec.rb` compares the two |
| an entry of the rail, its order, its icon, what it marks; an entry of the bar of a narrow screen | `Admin::NavigationHelper::ENTRIES`, `BAR` (`app/helpers/admin/navigation_helper.rb`) | `spec/helpers/admin/navigation_helper_spec.rb`, and `ENTRIES` and `PAGES` of `spec/requests/admin/frame_spec.rb` |
| a button, a badge, a card, a field, the tape, the flash | `app/assets/tailwind/components/base.css` | `spec/assets/stylesheet_build_spec.rb`; views name the class |
| where the tape lies | the helper that decides it ("Tape" below) | its spec |
| a part of the dashboard | its partial under `app/views/admin/dashboard/`; a wording in `Admin::DashboardHelper`; a number in its reader ("The dashboard" below) | `spec/requests/admin/dashboard_spec.rb` |
| the chart of the model cost | `Admin::ChartHelper` (the geometry), `admin/dashboard/_cost_chart` (the drawing), the `chart-*` classes, `chart_controller.js` | `spec/helpers/admin/chart_helper_spec.rb`, `spec/javascript/chart_controller_source_spec.rb` |
| how a day or a time is written | `Admin::UiHelper::DAY` (a day the server writes), `local_time_controller.js` (a time, in the viewer's zone) | `spec/helpers/admin/ui_helper_spec.rb`, `spec/javascript/local_time_controller_source_spec.rb`: the two read alike ("Days and times" below) |
| the frame (rail, phone bar, drawer, profile) | `app/views/layouts/admin.html.erb`, `app/views/admin/shared/_sidebar`, `_phonebar`, `_profile`, `_logo`, `components/frame.css`, `app/javascript/controllers/sidebar_controller.js` | `spec/requests/admin/frame_spec.rb`, `spec/javascript/frame_controllers_source_spec.rb` |
| a filter of a list, its words, a tab | the list's reader (`Admin::ImportList`, `Admin::CatalogList`: the filter, its words, `FILTERS` for the order of the chips), the field in the list's `_filters`, the chip's words in its `_list` ("The lists" below) | `spec/services/admin/import_list_spec.rb`, `catalog_list_spec.rb`; the list's request spec |
| a column of a list | the list's `_row` (a cell with its `data-cell`) and the heading in its `_list`; what a card shows of it with `cards:` | the list's request spec, which reads the cells by `data-cell` |
| the reason a row of Products shows, its words, where it leads, the card's action | `Admin::ImportsHelper`: `main_reason`, `REASON_WORDS`, `REASON_SECTIONS`, `REASON_ACTIONS` | `spec/helpers/admin/imports_helper_spec.rb`, which reads every anchor from the product page's source |
| the three layouts of a list | `.product-list` and the variant `cards:` in `components/`, `listview_controller.js` | `spec/assets/stylesheet_build_spec.rb`, `spec/javascript/listview_controller_source_spec.rb`; the screenshots |
| the head of a product's page, its label, the main action | `Admin::ProductHead` (what it reads), `Admin::ProductHelper` (the words), `admin/products/_header`, `_context`, `_label` ("The product page" below) | `spec/services/admin/product_head_spec.rb`, `spec/helpers/admin/product_helper_spec.rb`, `spec/requests/admin/product_page_spec.rb` |
| a part of the tab "Prepared data" | its partial under `app/views/admin/preparations/` (`_gallery`, `_image`, `_open_points`, `_details`, `_variants`, `_variant`, `_descriptions`, `_version_lines`, `_savebar`, `_steps`, `_step`, `_menu`) | `spec/requests/admin/product_forms_spec.rb` (every form posts what it posted), `product_page_spec.rb` |
| the section "Shop" of that tab, the stock, a successor panel | `admin/preparations/_shop` (the status, the action, the pushes, what the shop has), `_push` (one push), `_stock` (the stock, the purchases, the discounts), `_successors`; the words of a stock row in `Admin::StockHelper`; every condition in `Shopify::Overview` | `product_forms_spec.rb`, `product_page_spec.rb`, `shop_spec.rb`, `successors_spec.rb` |
| the page that confirms a write | `admin/shop/confirm`, and `admin/shop/_sends` (the list of what a dry run would send, which the section "Shop" shows too) | `product_forms_spec.rb` (one form, its three controls, the red button), `shop_spec.rb`, `frame_spec.rb` |
| the page "Purchases" (StoreMate's export, #107; its API, #21) | `admin/storemate_uploads/index`, `show`, `_warehouses`, `_list` (the tabs); `admin/storemate_readings/_source` (which of the two counts), `_last`, `_waiting`, `show`; the words in `Admin::StockHelper` and `Admin::StoremateHelper`; every list in `Stock::Storemate::Holdings`, the numbers of the first page in `Stock::Storemate::Figures` | `spec/requests/admin/storemate_uploads_spec.rb`, `storemate_readings_spec.rb`, `spec/services/stock/storemate/holdings_spec.rb`, `figures_spec.rb` |
| the page "Franchises" (#115) | `admin/franchises/index`, `_row` (one franchise); the words of an attempt and of the button in `Admin::FranchisesHelper`; every row, the categories and whether the app creates an entry in `Admin::FranchiseList` | `spec/requests/admin/franchises_spec.rb` (the cells by `data-status`, `data-products`, `data-known-as`, `data-category`, `data-shop`, `data-similar`, `data-attempt`, `data-hint`; the forms by `data-entry-form`, `data-same-form`, `data-unlink-form`; the roles and the two layouts), `spec/services/admin/franchise_list_spec.rb` |
| the page "Stock sync" (the shop's products and their stock as last read, #51) | `admin/shop_inventory/show`, `_reading`, `_figures`, `_filters`, `_list`; the words of a status and of a variant's marks in `Admin::InventoryHelper`; every number, tab and row in `Admin::InventoryList`. One table with its roles written out, laid out by utilities in `_list`: from 768 px a table, below that a block per product and a grid per variant, where each number shows its column's name from the cell's `data-label` | `spec/requests/admin/shop_inventory_spec.rb`, `spec/services/admin/inventory_list_spec.rb` |
| the comparison on "Stock sync" and the vendors' page (the older products against the supplier's catalogue, #51) | `admin/shop_inventory/_comparison` (the panel: what the comparison rests on and how old it is, the classes with their numbers as links to their tabs), `_verdict` (a product's class as a `badge` with its reason as a sentence; under a class's tab the listings beside it, each with the supplier's picture through `shared/_thumbnail`, and the choices as radio buttons; below an in-stock listing that counts before a pre-order of the same figure, that pre-order by its title; beside the one listing the code found, the similar ones of its studio by their titles, folded as a `disclosure`; a neutral `badge` "by its picture" where a picture found the listing, with a link above the list of "Still listed" to exactly those; a listing is `_listing`, and beside a product that needs clarification more than three are folded as "n more listings", a `disclosure` whose choices are fields of the form all the same; where every listing is another product's, each says whose, as a sentence with a link and no badge; what the model said of it is a sentence, with the differences as a list beside both pictures; where it calls every listing another statue, a `note` with the one `btn-secondary` that confirms it), `_list` (under "Needs clarification" the line with how many products are left, the button "Decide with the keys" and the line that names the keys, both hidden on a phone; `decide_controller.js` moves the focus among the products, each a `<tbody>` with an `id` and `tabindex="-1"` and a ring while it has the focus, and clicks the page's own controls, which name their key in `data-key` and, for the eye alone, behind the label), `admin/inventory_vendors/show` with `_vendor` and `_products` (a table of the vendors: what the catalogue shows, the products not clear with their units, and the words as radio buttons with a `<datalist>` of the studios; the products a word would make "No longer listed" are never folded). The sentences are `Admin::OlderProductsHelper`'s; every class and number is `Admin::InventoryList`'s. The choices of a page are fields of one form outside the table (`form="decisions"`), with one `btn-primary` below the list; what is preselected saves nothing. A class is its words; the badge's tone only supports them | `spec/requests/admin/inventory_comparison_spec.rb`, `inventory_by_keys_spec.rb`, `spec/javascript/decide_controller_source_spec.rb` |
| the pictures on "Stock sync" (the shop's and the supplier's side by side, #165) | `admin/shop_inventory/_pictures` (the panel: how many were read, what could not be, a reading's state as a `note`, the button), in `_verdict` the product's first three pictures and the mark beside each listing (a `badge` where the same picture was found, else words), `_opener` (a small picture as a button), `_pair` (the large view: one `<dialog class="lightbox">` a product, both sides in two columns also at 390 px, every figure written by the server and shown or hidden by `compare_controller.js`, one fixed height for the pictures); the words in `Admin::OlderProductsHelper` (`picture_words`, `pictures_not_read`), the numbers in `Admin::InventoryPictures`, the marks in `OlderProducts::Pictures` | `spec/requests/admin/inventory_pictures_spec.rb` (`data-picture`, `data-cell="shop-pictures"`, `data-side`), `spec/javascript/compare_controller_source_spec.rb` |
| the model on "Stock sync" (#165) | `admin/shop_inventory/_model` (the panel: the latest run in numbers, what all runs cost together, what people said to the hint "another statue", its end as a `note`, the button that stops it, the way to the next page, or a `note` why there is none; how many products have questions without an answer and how many have a picture held back), `_picture` (a small picture beside a product, here and on "Take in for the stock", or, where the content review did not approve it, the empty `thumb` with its status as text, which opens nothing; the large view has a quiet area of the same size), `admin/inventory_model/show` (the confirmation: a `fact-list` with the questions, the estimate, what is left of the ceiling and of today's budget, and the one `btn-primary` that starts the run); the words of an answer in `Admin::OlderProductsHelper` (`model_words`). The form of the decisions begins with a plain submit button of its own, so that the Enter key never presses the one that confirms | `spec/requests/admin/inventory_model_spec.rb` |
| the pages "Stock file" (the CSV a person imports in Shopify, #51) | `admin/inventory_files/index` (three numbered cards: what has to be in place, each point a `badge` with its sentence; the try with one product; the whole file, which names what holds it back in place of its button), `_columns` (the first line of the shop's export, a `field` in a `<details>` that is open until one was saved), `_sales`, `_products` and `_listings` (what a person looks at, with a `btn-secondary` that says how many), `_units` (how many are left, with the link to their page), `units` (the units without a product: a search, 50 entries, one `btn-primary` that saves the page shown), `_beside` (what the file cannot do, a `<details>` per reason); `admin/inventory_files/show` (a file: the steps in Shopify as a numbered list with the download as the one `btn-primary`, what the shop says since, the rows, the undo). The sentences are `Admin::InventoryFilesHelper`'s, one per reason the code gives; every number is `InventoryFiles::Plan`'s or the stored file's. The rows are one table with its roles written out, laid out by utilities like the inventory's | `spec/requests/admin/inventory_files_spec.rb` |
| the page "Take in for the stock" (older products and their listings, #51) | `admin/stock_take_ins/show` (where it stands; a tab per stage; the one form of a page with its one `btn-primary`), `_row` (a product, its listing with the supplier's picture through `shared/_thumbnail`, and its variants side by side, each with a labelled `field`: the pair code found chosen, the others open); the sentences in `Admin::StockTakeInsHelper`, every row and number in `OlderProducts::TakeIns`; "Tick all on this page" is `ticks_controller.js`, hidden without it | `spec/requests/admin/stock_take_ins_spec.rb` |
| the page "Take the stock over" (many products at once, #51) | `admin/stock_take_overs/show` (the shop's numbers with their button; who writes; the one form of a page with its one `btn-primary`), `_row` (a product, and per variant the shop's number, the supplier's word, a labelled number `field` and what the rule makes of it); the sentences in `Admin::StockTakeOversHelper`, every row and number in `OlderProducts::TakeOvers`. The undo is a `<details>` of `admin/preparations/_stock` | `spec/requests/admin/stock_take_overs_spec.rb` (the cells by `data-cell`) |
| a further page: settings, runs, purchases, stock file, vendors, connected apps, the instructions for descriptions | its views ("The further pages" below), `components/rest.css`; the sentence a setting has in the list `Admin::SettingsHelper::IN_SHORT`; the stages and the counts of the runs `Admin::RunsHelper` | `spec/assets/design_tokens_spec.rb` (no colour of the palette), the page's request spec |
| the tab "Supplier data" | `admin/products/show` | `spec/requests/admin/products_spec.rb` (the words), `product_page_spec.rb` (where the buttons stand, the gallery's addresses, what is folded) |
| the tab "History" | `Admin::HistoryHelper` (the order and the grouping of the timeline), `admin/products/history`, `_history_entry` (one entry) | `spec/helpers/admin/history_helper_spec.rb`, `product_page_spec.rb`, `imports_spec.rb` |

`bin/rails tailwindcss:build` compiles the stylesheet; `bin/dev` watches it.

## Colours

Colours, radii, the shadow and the fonts are CSS variables, defined once in
`@theme` (`tokens.css`). Each is a variable (`var(--color-ink)`) and a
utility (`text-ink`, `bg-canvas`, `rounded-card`, `shadow-card`,
`font-display`). No other stylesheet and no view writes a colour: a shade in
between is `color-mix` of two tokens.

**What a colour means.** Yellow is "your turn": the tape, the marker, the
one main action. Petrol is "where you are": the rail, a chosen tab, a link,
the focus. A tone's `-ink` on its `-soft` is a state. Amber (`ai`) is a value
a model wrote, and nothing else; a chip, a chosen tab or a word that is no
state is petrol (`accent-soft`).

| Token | Value | Use |
| --- | --- | --- |
| `ink` | `#1E1A14` | text, the borders of buttons and fields |
| `muted` | `#5A5347` | secondary text |
| `disabled` | `#6B6354` | the text of a control that is off |
| `primary`, `primary-deep` | `#0D5B66`, `#0C4A53` | links, the focus ring, meters; the rail, what is chosen, a petrol button |
| `accent-soft` | `#D7E8E7` | a chip, a person's value |
| `rail-text` | `#CFE3E2` | text on the rail |
| `tape`, `tape-soft` | `#F2CE4A`, `#F9E08A` | the tape and the yellow button; the marker |
| `ai-ink`, `ai-soft` | `#7A4E00`, `#FBEBC4` | a model's value |
| `success-ink`, `success-soft` | `#2A6418`, `#E0EFD6` | success |
| `review-ink`, `review-soft` | `#874800`, `#FCE6C4` | needs review |
| `error-ink`, `error-soft` | `#A5261B`, `#FADBD4` | error; the face of a button that writes for good |
| `info-ink`, `info-soft` | `#3344A8`, `#E0E4F8` | information |
| `chart-bar` | `#45838B` | the chart's earlier days; today is `primary-deep` |
| `--radius-card`, `--radius-control` | 14 px, 10 px | tiles; buttons and fields |
| `--shadow-card` | a hairline of shade, an edge of 1 px, a soft shadow below | tiles |
| `--font-sans`, `--font-display` | Barlow; Barlow Condensed | text; headings, figures, buttons, labels |
| `--spacing-rail`, `--spacing-phonebar` | 116 px, 62 px | the frame |

**Contrast.** Text reaches 4.5:1 on every surface it stands on, and a mark
(the border of a field, a bar of the chart, the focus ring) 3:1, on all three
grounds: `design_tokens_spec.rb` computes each pair on each ground. A new
colour gets its pairs there. Below 3:1, and therefore never the only sign of
anything: the tape against a tile, a tile against the ground, a hairline, and
the chart's two bar colours against each other (today's bar also has its
word in bold). `disabled` does not stand on `canvas-deep`.

**No palette.** No view and no helper names a colour of Tailwind's own
palette (`zinc-500`, `red-600`): a view names the tokens (`text-ink`,
`text-muted`, `border-line`), so that it follows the ground
(`design_tokens_spec.rb`).

## The ground

A person chooses the ground of the interface in the panel under their
initials: Cream, Sage or Mist. It is their own taste, not a setting.

| Token | Cream | Sage | Mist | Is |
| --- | --- | --- | --- | --- |
| `canvas` | `#F3EAD6` | `#E1EADC` | `#E0E7F1` | the page |
| `canvas-deep` | `#E7DBBF` | `#CEDAC7` | `#CAD5E4` | a meter's track, a neutral pill, the mat under a picture |
| `card` | `#FFFCF5` | `#FCFDF9` | `#FCFDFE` | a tile |
| `subtle` | `#FAF4E7` | `#F0F4EC` | `#EFF3F8` | a row under the pointer, a fold |
| `line` | `#E6DCC6` | `#DCE4D6` | `#DAE1EB` | a hairline |
| `line-strong` | `#7D725C` | `#6B7765` | `#667187` | the border of a field in a table, of a checkbox |

* These six differ and nothing else does.
* The choice is `admin_users.ground`, one of `AdminUser::GROUNDS`, with a
  check constraint. `PATCH /admin/ground` writes it for the signed-in person
  and leads back to the page they were on; an unknown value changes nothing
  and is answered with an alert.
* The layout writes it as `data-ground` on `<body>`, from the row alone.
  Turbo replaces `<body>` from page to page and keeps `<html>`: on `<html>`
  the choice would show only after a reload.
* The sign-in page and the OAuth pages carry no such attribute and are
  Cream, also for somebody who is signed in.
* No row of `settings`, no log line, no script, no inline style.

## Type, depth, motion, focus

* **Type:** Barlow for text, Barlow Condensed for headings, figures,
  buttons and labels, five files served by the app, one per weight (Barlow's
  releases have no variable font). `font-synthesis: none`: no browser draws
  a weight the files do not have. Text is 15 px; `text-sm` and `text-xs` are
  14.5 and 13 px, a little larger than Tailwind's, since Barlow runs small.
  A page title is 40 to 60 px, 30 on a phone; one of more than 28
  characters, as a supplier's title often is, 28 to 36 px, 24 on a phone
  (`Admin::UiHelper#page_title_class`). No capitals for a label:
  `label-text` is Condensed in the muted colour. Figures in a table stand
  under each other (`tabular-nums`).
* **Depth:** one shadow, for tiles, and no border around one. A button has
  an ink border; a petrol, a red and the yellow one also an ink edge below.
* **Motion:** a pressed button sinks by the height of its edge, a tile that
  is a link lifts its shadow, a loading list has a line running along its
  top. On `transform` and `box-shadow` only. `prefers-reduced-motion`
  switches every transition and movement off (`base.css`); the loading list
  says "Loading…" then.
* **Focus:** one ring everywhere: `:focus-visible`, 3 px petrol, 2 px
  offset; on the rail and the phone bar it is the tape's yellow.
* **More contrast**, where the system asks for it (`prefers-contrast`,
  `forced-colors`): tiles get a border, secondary text becomes ink, what is
  chosen a thicker border.
* **A finger** gets 44 px: on a screen narrower than 768 px, and on any that
  is touched, buttons, fields, tabs, chips and the summaries of a fold grow.

## Tape

The tape says "this waits for you". It lies on a title while something in
its tile waits for a person, and is gone when nothing does. The server
decides it, in a helper with a spec (`Admin::UiHelper#tape_title(waiting,
inside: false)` writes the class); no script and no `:has()`.

| Title | While | Decided by |
| --- | --- | --- |
| "Waits for a person" on the dashboard | it has a row | the card's rows |
| "On offer, though the supplier no longer delivers" on the dashboard | it has a row | `Imports::Automation::MaintenanceCheck#to_zero` |
| "What was found" on a product's page | something is to settle, was found or failed; never for an excluded product: nobody is asked anything there | `Admin::ProductHelper::OpenPoints#waiting?` |

It lies on these three and nowhere else: not on a list, a notice, a fourth
title or a decoration. The marker (`mark-wait`) is its small sister inside a
table: a stroke under one line of a row that waits.

## Components

A component is a class of `components/`, or a partial under
`app/views/admin/shared/` where it has structure. A view names the class; it
does not repeat a string of utilities for a button or a card. Layout stays
with utilities beside the class (`class="field block w-full"`,
`class="card p-4"`): a component class says what a thing looks like, not
where it stands.

| Component | Class or partial | Notes |
| --- | --- | --- |
| Button | `btn` with `btn-primary`, `btn-secondary`, `btn-danger`, `btn-ghost`, `btn-main`; `btn-sm` (32 px instead of 38), `btn-icon` (square, for an icon alone) | An ink border on a tile. `btn-primary` is petrol with an ink edge below, which gives way when pressed; `btn-danger` the same in the error colour, for a confirmation that writes; `btn-main` the same in yellow and larger, for the one main action of a page where it is a person's turn, one per page and never on a confirmation. `btn-ghost` is an underlined word. Disabled, or in a form that is being sent (`form[data-sending]`, the mark of `submit_controller.js`), a button is flat, in the colour `disabled`. |
| Badge | `Admin::UiHelper#badge(text, tone = nil, icon: nil)` → `badge badge-success`, `-review`, `-error`, `-info`, `-ai`, `-accent`, `-neutral` | A pill. A status is always text; the colour and an icon only support it. `ai` is for a model's work alone, `accent` (petrol) for a word that is no state. |
| Tile | `card`, `card-title`, `card-subtitle` | `card` sets the surface, never the padding. `card-title` has the room of a tile without padding; in one that has its own (`p-4`) it takes `p-0`. `card-subtitle` is a sentence that belongs to the title, directly under it (the bracketed sentences of Stock, Purchases and Discounts). |
| Tape | `tape` on a title, `tape-inside` in a tile with its own padding, `tape-note`; `Admin::UiHelper#tape_title` | "Tape" above. |
| Marker | `mark-wait` | A stroke of the tape's soft yellow under a line that waits, one per row. It is inline: as the child of a flex box it gets a span around it (`Admin::ShopLinksHelper#marked_shop_word`), or it would be one block over two lines. |
| Ring of the shop | `admin/shared/_shop_mark` (`state:`); `Admin::ShopLinksHelper::MARKS`, `#shop_state` | Always a whole ring, 24 px, with a thick border: its colour says who is next, a sign in it tells the states of a colour apart. Decoration beside a word, never without it ("The column Shop" below). |
| Label | `label-text` | A small label over a value or a column: Condensed, muted, no capitals. |
| Field | `field`, `field-sm`, `field-label` | `field` sets the look of an input, a select or a textarea, never its width. In a table (`field-sm`) it is 34 px high with the border `line-strong`; `aria-invalid="true"` gives the red border, and the sentence that says why stands below it. |
| Page title, page header | `page-title`, `page-title-long` (`Admin::UiHelper#page_title_class`); `Admin::UiHelper#back_link` for the way back above it; `admin/shared/_page_header` (title, a note, a block of actions) | Exactly one `<h1>` a page. |
| Flash | `admin/shared/_flash` | A notice (`role="status"`) and an alert (`role="alert"`), each with a button "Dismiss". Neither vanishes by itself. A tile with a green or a red edge at the left, never yellow. |
| Icon | `Admin::IconHelper#icon(name, **attributes)` | Inline SVG in the colour of the text, hidden from screen readers. An unknown name raises. |
| Logo | `admin/shared/_logo` (`variant: :rail`, `:mark`) | The one logo; the favicon is the same file. |
| Navigation | `rail`, `nav-item`; `phonebar`, `phonebar-item`; `Admin::NavigationHelper` | The page's entry carries `aria-current="page"`; an item of the phone bar also `"true"` on the other pages it stands for. |
| Pill | `pill` | A small rounded label that is no status. |
| Key figure | `stats` (the list), `stat`, `stat-wait`; inside it `stat-value`, `stat-label`, `stat-note` | A tile that is a link: a large figure in Condensed, its label beside it and a sentence under both. `stat-wait` is the tape's yellow, for the one figure that waits for a person, and only while it is above 0. |
| Row link | `list-row` | A row of a card's list that is one link, as a grid; the view gives the columns (`grid-cols-[…]`) and the lines (`divide-y divide-line`). |
| Switch of two or three | `segmented`, `segmented-item` | Links or buttons beside each other, each with its border; the chosen one is petrol and carries `aria-current="true"` or `aria-pressed="true"`. Where they replace a Turbo frame they are in, `segmented_controller.js` on the frame puts the focus back on the chosen link once the frame has rendered (the link that was followed is gone by then); it moves no focus on a page that is loaded. |
| Table in a tile | `table-tile` | Hairlines between the rows, an ink line under the head, a row turns `subtle` under the pointer; the room at the sides is the table's own. On the dashboard `dash-table` beside it makes blocks of the rows below 768 px, with the table's roles written out, so that nothing scrolls sideways and a row still reads as one. |
| Label strip | `label-strip` | A `<dl>` in cells: a small label over its value, lines between them. How many stand beside each other is the view's; `numbers-strip` beside it writes the values as figures and links ("More numbers" of the dashboard). |
| Ladder | `ladder`, `ladder-below`, `ladder-number` | The stages of the scheduled run, an `<ol>`; the one in force carries `aria-current="step"`. |
| Meter | `<progress class="meter">`, `meter-full` once the limit is reached | A share of a limit: petrol, red once it is used up. The value and the maximum are attributes; the text beside it says both. |
| Disclosure | `<details class="disclosure">` | What most visits do not need: a summary with a chevron that turns. Open without JavaScript. |
| Chart | `chart-plot`, `chart-grid`, `chart-label`, `chart-bar`, `chart-bar-today`, `chart-value`, `chart-floor`, `chart-gap`, `chart-day` | "The chart" below. |
| Page header with something beside the title | `admin/shared/_page_header`, local `beside:` | Without it the header is as before. |
| Tabs | `tabs`, `tab`, `tab-count`; `Admin::FiltersHelper#filter_tabs` | The status filter of a list: links that wrap, each with its number. Pills with an ink border; the current one carries `aria-current="true"` and is petrol. |
| Chip | `chip`; `Admin::FiltersHelper#filter_chips` | A filter that is set: a link that removes it, 32 px high, `accent-soft` with `primary` and a cross. Its text is "Label: value", its name "Remove filter Label: value". |
| Picture of a product | `admin/shared/_thumbnail` → `thumb`, `thumb-image`, `thumb-preview`, `thumb-empty` | 48 × 64 px in a list and on the dashboard (#111; 60 × 80 before), never squeezed; in the grid the card's width at 3:4, the same file. The placeholder is `subtle`. The larger preview beside it (`preview_controller.js`) is the same file, and off in the grid. |
| Product list | `product-list-frame` (on the card) and `product-list` (on the table); the variant `cards:` | "The lists" below. |
| Switch List · Grid | `admin/shared/_list_toggle`: `segmented` with two buttons, the pressed one `aria-pressed="true"` (drawn as `aria-current`) | Shown by `listview_controller.js`; without JavaScript there is no grid and no switch. |
| A frame that loads | `turbo-frame[busy]` | A line runs along its top while Turbo loads it and the list stays readable; with reduced motion the word "Loading…". |
| Tabs of a page | `tabline`, `tabline-item`, `tabline-note` | Pills like `tab`: the tabs of a product's page (links, the current one `aria-current="page"`) and the descriptions' tabs (buttons, the chosen one `aria-selected="true"`), the chosen one petrol. A tab's word (`tabline-note`) is not shown below 640 px, where the panel's heading says it. |
| Label of the product | `label-strip product-label` (`admin/products/_label`), its links `product-label-link` | The label strip under the name: the facts, and the three words about the work and the one about the shop, each a link to the section that settles it. Six and four cells beside each other from 1180 px, two on a phone, where the links are rows. |
| Table of the product page | `product-data` (label, field, origin); `product-table` (`-wide`, `-whole`, `-number`) | `product-data` has the origin in a column of its own, on a phone under the label. `product-table` is whole from 1180 px, with `product-table-late` from 1400 px (the stock, what the shop has: wide tables beside the gallery); below, each row is a block whose cells carry their column as `data-label`. Its roles are written out. |
| Parts of a tile of the product page | `card-title-note`, `part-title`, `product-link`, `fact-list`, `sends`, `step-table`, `timeline-entry` | What stands beside a tile's title in the text's type; a heading inside a tile; a link in a line of a tile, 44 px high on a phone; names beside their values (`<dl>`), on a phone under one another; the list of what a write sends; a step with its details; one entry of the timeline, its time in a column of its own from 640 px. |
| Gallery | `gallery-stage`, `gallery-stage-small`, `gallery-quiet`, `gallery-round` with `gallery-zoom` and `gallery-step`, `gallery-strip`, `gallery-thumb`, `gallery-thumb-mark`, `gallery-thumb-flag`; `lightbox` | One large picture at 3:4, round buttons for the image before and after and for the large view on it, the strip of small ones under it, the large view a `<dialog>` on a backdrop of `ink`. An image that is not approved is a quiet tile (`gallery-quiet`) with its status, never a picture. `gallery-thumb-mark` is a word at the foot of a small picture ("1st"), `gallery-thumb-flag` a word across its top on `review-soft` ("unverified" in the supplier's gallery): a status is text, never a dot. |
| Note | `note` with `note-success`, `note-review`, `note-error`, `note-info` | A boxed sentence inside a card or a page: a tone's soft surface with its ink, `radius-control`. For what a person should read before acting (a write that never finished, a stock in doubt, a closed listing, a last error, the refusal of the confirmation page), and with `note-success` for what a check found in order. It carries no role by itself: the flash is the page's `role="alert"` and `role="status"`, and a note takes a role only where it is the page's one message (the refusal). |
| Origin of a value | `origin`, `origin-ai`, `origin-locked`, `origin-unlock`; `Admin::ProductHelper#origin_mark`, `#locked_mark` | After a field's label, a pill with an icon and a word, from the stored origin: "Supplier", "Rule" (`derived`: what the code worked out), "Model" with a star in amber, "Person". At a locked field "Person" carries a lock and "Unlock". A value without a stored origin shows nothing. |
| Save bar | `savebar` | At the foot of the window while a form is changed: "Unsaved changes" and the button of each changed form. On the vendors' page it holds the one button of the page's save and always stands: fifty vendors are long on a phone. |
| Menu | `<details class="menu">`, `menu-panel` | "More" beside the main action: a summary and a panel of forms, closed by Escape or a click outside (`menu_controller.js`); on a phone a sheet above the bar. Open without JavaScript as a disclosure. |
| Field that grows | `field-grow` around a `<textarea>` | The textarea grows with its text (`autogrow_controller.js`); without JavaScript it keeps its rows and its handle. |

## The frame

`layouts/admin.html.erb`: a skip link, the phone bar, the rail, and the
page in `<main id="main">`, whose first element is the flash: the skip link
lands on a notice or an alert and does not jump over it.

* **1024 px and wider:** the rail is fixed to the left, 116 px wide: the
  logo, each entry with its icon over its name, all on one level (owner,
  2026-12-30, #181), and at the foot the initials of the signed-in person.
  Nothing collapses it, and nothing about it is remembered. On a low screen
  its list scrolls and the initials stay.
* **The panel under the initials** (`_profile`, a `<details>`): the e-mail
  address, the ground, "Sign out".
* **Below 1024 px:** a bar at the foot of the screen with the four pages
  used most (`Admin::NavigationHelper::BAR`) and "Menu", which opens the
  rail as a drawer over the page, with every entry and the profile. While it
  is open the page and the bar are `inert`; Escape, the backdrop, a tap on
  an entry or a wider window close it, and the focus returns to "Menu". A
  page starts with the drawer closed; only the same page drawn again while
  it is open (a busy product's page reloads itself every few seconds) keeps
  it. A field the keyboard jumps to never hides behind the bar
  (`scroll-padding-bottom`), and what is fixed to the foot of the window (the
  save bar) stands above it.
* **One attribute on `<html>`** carries the drawer, and the stylesheet reads
  it through the variant `drawer:`: `data-drawer="open"`. Turbo keeps
  `<html>` between two pages.
* **Without JavaScript** the rail is there on a wide screen, and the profile
  opens (it is a `<details>`). On a narrow one the bar leads to its four
  pages; the drawer needs JavaScript to open.
* The frame is built from `aside`, `nav`, `ul`, `details`, `form`,
  `fieldset`, `button` and `main`. It holds no `section`, `table`, `dl`,
  `time` or `h1`: those are the page's, and specs select the pages' content
  by them.

`layouts/admin_login.html.erb` (the sign-in page and the two pages of the
OAuth consent) shows the logo's drawing above one card on Cream, and nothing of the
frame.

Three Stimulus controllers belong to it, each importing Stimulus only:
`sidebar` (the drawer), `flash` (removes a message on
"Dismiss") and `submit` (on `<body>`: a form that writes is sent once and
carries `data-sending` meanwhile; a form that only reads, a filter, is left
alone. A form the browser sends without Turbo is released again after ten
seconds, when the page is shown again or when the tab comes back to the
front, so that an answer that is no new page cannot leave it disabled).

## The dashboard

`/admin`: what is where, what cost how much and what waits for a person, on
the first screen of a window of 1440 × 900 (#111, step 2, arranged as
`docket.html` has it). Every number has one reader and is a link to
the list that shows exactly that number (`spec/requests/admin/dashboard_spec.rb`
follows each link and compares); the controller counts nothing itself. The
page asks no model, the shop, Seal or the supplier, and writes nothing. It
takes the same number of queries whatever the number of products, which the
same spec counts.

| Part | Partial | Shows | Read from |
| --- | --- | --- | --- |
| Header | `show` | "Dashboard", under it the business day (`BUSINESS_TIME_ZONE`, written by the server: it is the day the budgets and the daily report count, not the viewer's), the button "Import by URL" | `FeedSettings` |
| Strip | `_figures` | Prepared products to review ("wait for you", on the tape's yellow while there is one), failed, ready and not in the shop, in the shop with how they stood when last read, and today's model cost with its budget. A cost below a cent is "<0.01", never 0.00 | `Admin::ShopNumbers`, `Ai::Budget#summary` |
| Waits for a person | `_waits` | Up to twelve reasons, each a row: the reason, which is the link to its list, the first three names of that list, and the number; a reason with 0 is left out, and without any the tile says "Nothing waits for a person." and has no tape. A name is a product's character, else its title, or a franchise, cut at 32 characters with the whole in the link's `title`; on a phone the names are left out. Two reasons are of the distance of side products (#121): "Side products that waited 14 days", and "Franchises not sorted", which is a row only once a franchise is sorted as main; until then, where there is any franchise, sorted as side or not, a quiet sentence at the tile's foot says that side products are not spaced out and links to the sorting (`data-sorting-idle`); it stands in for "Nothing waits for a person." where the tile has no row | `Admin::ShopNumbers`, `Admin::CatalogNumbers`; the names from `Admin::AttentionNames` |
| On offer, though the supplier no longer delivers | `_on_offer` | The products whose stock the app keeps, that the shop still offers and the supplier sold out or closed: what the supplier says, how many the shop offers, and what happens next (the reason it waits, in the check's words; that the next scheduled run sets it to 0, only where the run's own order and limits are sure to reach it, otherwise that a coming one does with the limit of a run, or that today's limit is used up; or the button a person presses where the run writes no stock now). Five, the most units first, and the link to the list of all (`/admin/imports?stock=to_zero`). The foot says when the shop's stock was read and what is not here: the older products the supplier no longer lists are in Stock sync, and in neither place are a product linked to a listing whose stock nobody took over and an older one whose listing is still there but sold out. A stock that was never read says nothing: no check then | `Imports::Automation::MaintenanceCheck#to_zero`, `#to_zero_refusal`, `#to_zero_turn` |
| Latest products | `_latest_products` | The five newest listings whose details were read: the supplier's own thumbnail at its stored URL, the character, else the title (cut after two lines; the link's `title` is the whole title), the studio, when first seen, the state in the import, the supplier's price. In the tile's head how many are new today at the supplier (by the date of the first picture; the UTC day, as the list behind it filters, and it says so) | `Product`, `Admin::ShopLinks`, `Admin::CatalogNumbers` |
| Automation | `_automation` | In the first line whether everything is up to date, or which of the three below is not and why (`Admin::DashboardHelper#overall_verdict`; what a run left for the next one does not change it, and a scheduled run that is off is no news); what the scheduled run writes to the shop now, in a sentence, and a note where a stop or a setting holds it; the stage on the ladder; when the supplier's listings, the scheduled run and the shop's stock were last at work and what came of it, of the run every count that is not 0 (`RUN_COUNTS`, one line for every count of `ImportRun`): what went wrong in red and what is blocked, waits or was left in amber, each with the triangle, and a check only where there is none of these; and how much of each limit of the business day is used, with a link to where the page of the scheduled runs says how it is counted. A limit that is not in force says so ("not at this stage", "switched off"), one that is used up is red and says that. It has no control | `Imports::Automation::Mode`, `Admin::StatusLine`, `Admin::AutomationNumbers` |
| Model cost | `_ai`, `_cost_chart` | Today and the month against their budgets, each as text and as a meter; whether model work is on, and why not; the estimated cost per day for 7 or 30 days as a chart, and the same days as a table | `Ai::Budget#summary`, `#daily` |
| More numbers: Supplier catalog | `_catalog` | Seven numbers of the supplier's listings, as a label strip | `Admin::CatalogNumbers` |
| More numbers: Shop | `_shop` | The products in the shop and how they stood when last read, as a label strip ([`SHOPIFY.md`](../SHOPIFY.md), "The dashboard") | `Admin::ShopNumbers` |
| Recent syncs | `_recent_syncs` | The three newest synchronisation runs, and the last one that failed. A skipped run is among them as "skipped", neutral and without an icon; it is no failure | `SyncRun` |
| Suppliers | `_suppliers` | Each supplier with its last successful synchronisation and its three buttons; checkpoint, robots.txt policy and request interval folded into "Technical details" | `Supplier` |

**The layout is the stylesheet's** (`components/dashboard.css`): the strip
in five columns, the first wider; two columns of tiles, 1.55 to 1, that are
one below 1200 px; the strip in two columns below 960 px, the yellow figure
over them; the tables as blocks below 768 px. A line reaches 44 px on a phone,
or the whole row is its link's target. Where the window does not say how wide
a tile is, its own width decides: "Recent syncs" puts a run's mode under its
start and drops its heading row, and the chart names fewer days (Tailwind's
`@container`; "The chart" below).

**The panel "Catalogue walk"** (`admin/sync_runs/_catalogue_walk`, #114, part
2) stands on the page "Supplier syncs": a `card` with `card-title` and
`card-subtitle`, the walk's status as a `badge` with its word, an error as a `note`, the figures as a `<dl>`
(the cards it could not keep only where there are any), a `note` where the
complete walk cannot bear "not on the catalogue", and no colour of Tailwind's
palette. The command that starts a walk is folded away under "How a walk is
started". It reads `Admin::CatalogueWalks` (the
database alone) and has no control: no form, no button, no link. It shows
nobody's name.

**Days and times.** A time is written by the server in UTC and turned by
`local_time_controller.js` into the viewer's zone, in one fixed wording
whatever the browser's language is: "03 Dec 2026, 19:47" (`en-GB`, 24
hours), since the pages are in English. A day the server writes itself (the
business day, a day of the chart and of its table) reads the same way, "03 Dec
2026" (`Admin::UiHelper::DAY`), and a day under the chart's axis is that
without the year ("03 Dec"). The controller is the one every page with a
time uses, so this holds for the whole admin interface.

**Out of date** is a rule, not a setting: a thing that happens every hour
is out of date after two intervals and a quarter of an hour (2 h 15 min),
the daily reading of the shop's stock after two days and a quarter of an
hour. It is the rule of `bin/rails ops:check` (`Ops::Check.too_old_after`),
and the daily report names its out-of-date feeds through the same reader.

**The mode pill** of Products' status bar says what the scheduled run may
write to the shop now, in short; the dashboard's tile "Automation" says the
same in a sentence (`Admin::DashboardHelper#mode_sentence`, `#mode_note`),
from the same reader (`Imports::Automation::Mode`, which reads the stage and the releases the
writer itself checks, and decides nothing). It is a link to the page of the
scheduled runs, and its `title` adds one sentence: the stage, and that a
person's confirmed push is not meant.

| Case | Pill | Tone |
| --- | --- | --- |
| The stage is off, or the setting is no stage of this version | Scheduled run off | neutral |
| `dry_run`, the stock not released | Preview only · No Shopify writes | info |
| writes the stock only | Dry runs · Keeps the stock | accent |
| writes drafts | Creates drafts | accent |
| writes drafts and the stock | Creates drafts · Keeps the stock | accent |
| writes drafts and activations | Creates and activates drafts | accent |
| writes drafts, activations and the stock | Creates and activates drafts · Keeps the stock | accent |
| something is released, and `IMPORT_AUTOMATION_SHOP` does not name the configured shop | No Shopify writes · IMPORT_AUTOMATION_SHOP does not name the shop | review |
| something is released, and an administrator's stop is in force | No Shopify writes · stopped by an administrator | review |

It never prints a domain. A stop for the rest of the day after a write in
doubt is not part of it: that is on the page of the scheduled runs.

**Where the page differs from the preview, and why.** The preview shows
figures for the eye; the page keeps every number the dashboard had, below
"More numbers" (owner, 2026-12-18, decisions M to R), and the reasons that
wait keep the names Products and the supplier catalog use. "First of
them" heads the names, since franchises are among them. Products on offer
though the supplier no longer delivers are a tile of their own and not a row
of "Waits for a person" as well: one number, one place. A cost is "USD",
written out, as everywhere in the app. The thumbnails are the supplier's, at
the size the list shows them.

## The chart

The estimated model cost per day is drawn by the server as SVG: no chart
library, no script that draws, no `<canvas>`.

* **Geometry in Ruby.** `Admin::ChartHelper#cost_chart(days, values:)` takes
  the days of `Ai::Budget#daily`. Thirty days have a cost axis: the scale
  (the smallest step of 1, 2 or 5 times a power of ten that fits the largest
  day in five steps or fewer) and its labels. Seven days have none and carry
  their cost over the bar instead (`values: true`), in two decimals, below a
  cent as "<0.01"; the largest day then fills the plot but for the room of
  its figure. Both give, per day, the band, the bar's top and
  height and its sentence. A cost is a `BigDecimal` from the query to the
  attribute; the helper refuses a `Float`.
* **No size is a style.** The drawing has no `viewBox`: horizontal positions
  are per cent of the card's width, vertical ones px, so the text keeps its
  size at every width. Each day is a nested `<svg>` as wide as its band; the
  bar is at most 40 px wide (`width: min(70%, 2.5rem)` in `chart-bar`).
  Rounded at the top only, by a nested drawing that cuts off the lower
  corners.
* **A day without a record is not a day of 0.** Before the first recorded
  call a day has no bar but a short dash, and its sentence says "no
  record"; a later day without a call is 0 and says so.
* **A narrow chart names fewer days.** On a phone a day's band is narrower
  than its label. The helper marks the labels only a wide chart has room for
  (`chart-label-wide`: of seven days every second, of thirty those within a
  week of today), and the stylesheet hides them by the chart's own width (a
  container query on `chart`, 26 rem), not by the window's.
* **No label reaches past the plot.** A label stands under the middle of
  its band; of thirty days the bands are narrower than "Today" is long, so
  today's label ends where the plot ends (`Bar#label_x`, `#label_anchor`).
* **Colour is never the only sign.** Today's bar is `primary-deep` and its
  label says "Today" in bold; earlier days are `chart-bar`. Every text of the chart
  is `ink` or `muted`, never a bar's colour.
* **Each day carries its sentence three times:** as the group's
  `aria-label` (`role="img"`), as its `<title>` (the browser's tooltip, also
  without JavaScript) and as the text `chart_controller.js` puts into the
  line under the chart on hover, focus or a tap. The controller only copies
  text (`textContent`) and moves the focus: today's bar is in the tab
  order, and the arrow keys, Home and End go from day to day. It imports
  Stimulus and nothing else.
* **The table has the same numbers.** "The days as a table" under the chart
  is a `<details>` with one row per day, newest first, from the same reader
  in the same request. It is what a screen reader, a printout and a browser
  without JavaScript read.
* **7 or 30 days** is a link (`/admin`, `/admin?days=30`), so it works
  without JavaScript and can be bookmarked. With Turbo the card is a frame
  (`ai-usage`): the switch replaces the card alone, and the server answers
  a request of that frame with the card alone. The address moves with it
  (`data-turbo-action="advance"`), so a reload shows the period that was
  chosen, and the focus goes back to the chosen link
  (`segmented_controller.js`). Any other value of `days` is 7.

A further chart is drawn the same way: a helper for the geometry, a partial
for the drawing, a table of the same numbers beside it.

## The lists

Products (`/admin/imports`) and the supplier catalog (`/admin/products`),
rebuilt in PR 3 of #77 (owner, decisions S to Z) and in step 3 of #111.
Both show the same order: the header, (Products only) the status line,
the tabs, the search with its tools, the chips, the list and its pages. In
the page the form stands before the list's Turbo frame, which holds the
rest; the stylesheet (`list-page`) sets the two beside each other where a
line has room for both, and the form under the tabs where it has not. The
keyboard goes through the form first, then the tabs: the tabs' numbers come
with every answer of the frame, and the form must stay outside it to keep
the focus while a person types, so that neither can stand on the other's
side in the page. Neither page
writes: the three forms Products had stay (the stop of the scheduled run,
its release, "Read the shop's stock") and post what they posted.

| Part | Partial | Shows | Read from |
| --- | --- | --- | --- |
| Header | `index` | The title, Products' note and its two links ("Instructions for descriptions", "Franchises (N to confirm)"); the catalog's "Import by URL"; beside the title the switch "Products · Supplier catalog", which takes the search and, where the other list knows it, the state in the shop (in it, no longer in it, not in it, "Planned", "Ready, waits for you") to the other list and nothing else (decisions X, Y) | the list's reader (`#compatible`), `Admin::ShopNumbers` |
| Status line (Products): pills and links on the page, no tile (`list-status`) | `imports/_status_bar` | The mode pill, the last scheduled run, the last reading of the shop's stock (or "never read": unknown, never 0), the line on the model work where it stops (grey for the owner's switch and a budget of 0, amber for a missing key and a budget that is used up; decision T), a warning per number of the stock above 0, the successors proposed, the listings not prepared | `Admin::StatusLine`, `Imports::Automation::Mode`, `Admin::ShopNumbers`, `Stock::Status`, `Ai::Budget`, `Imports::Pipeline.ai_blocker` |
| Folded parts (Products) | `imports/_automation` (`#automation`), `imports/_stock` (`#stock`) | "Scheduled run": the whole of the old panel, open while a stop is in force, so that a stop is never hidden. "Stock in the shop": the three numbers and "Read the shop's stock". A warning of the line leads to `#stock`, the folded part itself, which every browser shows open or closed (an anchor inside closed details is opened on the way by Chromium only) | as before |
| Form | `_filters` | The search; the catalog's order ("Sort by", the direction); "More filters", a panel over the list with the rarer fields and "Apply", which Escape, a click outside and the focus that goes on close (`menu_controller.js`); on a phone it stands in the page under its button and covers nothing; the switch "List · Grid" at the line's end | the list's reader |
| Tabs | `Admin::FiltersHelper#filter_tabs` | Products: "All" and each state of the preparation; "Review" leaves out what is active in the shop, "All" has it (owner, 2026-12-30, #180). The catalog: "All" and the states of the column "Shop" (#171, below). Each has the number a click on it lists within the other filters (decision W) | `ImportList#state_counts` (`PreparedProduct.tabs`, `.on_tab`), `CatalogList#shop_counts` (`Admin::ShopStates`) |
| Chips | `Admin::FiltersHelper#filter_chips`, `#clear_all` | Every other filter that is set; Products' `#draft-filter`, `#stock-filter` and `#activation-filter`, which the page of the scheduled runs links to, among them | the list's reader (`#active`) |
| List | `_list`, `_row` | Products: picture, product (name, studio · franchise, then the key, up to three SKUs and how many more, on one line that is cut at its width and has them all in its `title`; a search that only a SKU has names that SKU first, its match underlined and never cut), state with its icon, the one reason that is open (decision V), price in EUR, the time of the change; the shop stands right after the product (#171). The catalog: picture, product (title, studio · franchise, supplier ID · supplier), the shop, attention, full price, "At the supplier" (the availability as a word, with the counts of variants and images under it), the date of the first picture ("no date" where none is known) with the first discovery under it | the list's reader, `PreparedImage.first_approved_urls`, `Admin::ShopLinks`, `Admin::ShopOutlook` |
| Pages | `admin/shared/_pagination`, `live: true` | "N results · page x of y", announced (`role="status"`) when a search changes it | `Admin::BaseController#paginate` |

**The catalog's tabs** go by the shop (the owner's wish, #171): All, Active,
Draft, Planned, "Ready, waits for you", In review, Failed, Excluded, Not
prepared, in the words of the rows. "No longer in the shop" is a tab only
while there is such a listing. The rarer states (In preparation, Paused,
Joined, Archived, Unlisted, "In shop, status not read", "Not in shop, for its stock
only"), and "In the shop" and "Not in the shop" as a whole, are in the
select "Shop" under "More filters", with a chip. The extraction is a filter
there too ("Extraction"), with a chip: an address with `status=` from before
lists what it listed. On a phone the tabs take four or five lines, so that
none is hidden. Which one is chosen as a tab is as built.

A row gets its state from `Admin::ShopLinks` and `Admin::ShopOutlook`; the
tabs count the same states in the database, in one query over all listings
(`Admin::ShopStates`), and `shop_states_spec.rb` compares the two for every
state. A new state needs both, and a ring. Which ready products are planned
is the answer of the scheduled run's check: while the run creates drafts, the
page asks it every time, and its cost grows with the ready products that wait,
not with the listings. For the numbers alone it asks for the IDs without the
reasons (`DraftCheck#going_on`). A page with a ready product in its rows shows
reasons and walks the whole line, once, and the numbers come from that walk.

**The catalog's order** is "First picture" by default (#114): the listing's
place in the supplier's time (`Product::SUPPLIER_TIME`), which is when its
first picture was uploaded, or when the app first saw it where that is not
known or earlier. "New at the supplier" (today, 7 or 30 days) filters by the
same time, and the dashboard's two numbers of new listings count by the same
scope. "Attention: Older when first seen" lists what was old at first sight,
which the scheduled run leaves to a person; the daily report links to it. "First discovered" stays an order of its own. No page calls the date a
publication date: the supplier states none.

**The form stands outside the frame.** It is a GET to the page into the
frame (`data-turbo-frame`, `advance`), so that typing keeps the focus and
the address follows: a select applies at once, the search after 300 ms
(`autosubmit_controller.js`), "Apply" without JavaScript. Since the form is
not drawn again with the frame, the controller counts the fields of "More
filters" that hold a value before it submits and writes the number beside
the summary, in the server's words ("(2 set)"), as text. What the tabs and
the chips set is kept in the form, so that a search stays on a tab: in Products
 as hidden fields, in the catalog in the select "Shop" of "More
filters", which has every state of the column. That select is not among the
numbers of "More filters", since a tab or a chip always shows what it holds.
A tab, a chip, "Clear all" and a sort link in a heading change
what the form holds, so they load the whole page (`data-turbo-frame="_top"`)
and the form is drawn again with them; a page link stays in the frame. A
request of the frame gets the list's partial alone, as the dashboard's
`ai-usage` does: on Products a keystroke reads none of the status line's numbers.

**Addresses** start from the values the list's reader took (`#query`), with
the page number dropped unless it is the change: an address never carries a
value the list ignored. They are the path and a query, never `url_for` of
the request's parameters, so that no parameter can name another host.

**Seven rows on a screen.** At 1440 x 900 at least seven whole products
stand under the head of either list, with their pictures of 48 x 64 px, two
lines of name, a line of facts and a line of keys: a row is 85 px high, and
the first begins at about 265 px in Products (its status in two lines)
and 220 px in the catalog; a line of chips takes 40 px and leaves seven,
also with a field of "More filters" set and numbers of three digits on the
tabs, which then still share their line with the tools.
Measure it in a browser after a change of a row, the status line or the
tools. The heading row stays at the top while the page scrolls, and
`scroll-padding-top` (`base.css`) keeps what the keyboard goes back to
clear of it.

**One markup, three layouts.** The list is one `<table>` whose roles are
written out (`role="table"`, `rowgroup`, `row`, `columnheader`, `cell`), so
that it stays a table for a screen reader however it is laid out; every cell
names itself (`data-cell`). The stylesheet chooses:

1. a table, where the list itself is 61 rem wide or more (a container
   query on `product-list-frame`), which is a window of about 1180 px;
2. narrower, each row a block: the picture at the left, the product beside
   it across the width, the other cells under it. Nothing scrolls sideways;
3. a grid of cards where `<html>` carries `data-list="grid"`: two columns on
   a phone, as many of at least 200 px as fit elsewhere. A card shows the
   picture, the reason (Products) or what needs attention (catalog), the
   name in two lines with the whole as its `title`, studio and franchise
   (and, in Products while a franchise is main, "main product" or "side
   product", #121), the shop's ring with its word (#171), the price, the state (in the catalog the
   supplier's availability), and one action; key, SKUs, why the shop says so and the time
   are on the product's page (`cards:hidden`). The order of a card is the
   stylesheet's (`cards:-order-*`): the keyboard reaches the name before the
   reason.

In the second and the third the heading row is out of sight, not out of
reach of a screen reader. The cell of a card's action is hidden in the
other two (`hidden cards:block`). An empty reason (Products) or
attention cell (catalog) keeps its dash in the table's column and is left
out of a block and a card (`@max-[61rem]/product-list:hidden`,
`cards:hidden`). The product's column keeps 14 rem in the table only
(`components/`): a utility on a cell would beat the component and hold a
card wider than its column.

**List or grid** is one choice for both lists, kept in the browser (decision
Z): `listview_controller.js` keeps it in `localStorage` under `hsmc:list`
and sets `data-list` on `<html>`, which Turbo keeps from page to page. The list is the default. Without JavaScript
the switch is hidden and the list is a list.

**Pictures.** Products shows a prepared product's first approved image
and nothing else: a product without one gets the placeholder, and no
address of another of its images is in the page. An excluded product keeps
it small: the list shows the small picture, and the grid the placeholder
in its place (`_thumbnail`, `large: false`: the picture stands inside
`cards:hidden`, so the grid does not display it and no pointer reaches its
preview). Nothing shows a product excluded for its content large. The
catalog shows the listing's stored `thumbnail_url`, and keeps it small in
the same way for a listing whose prepared product the import excluded (its
state, or a person's hold; `Admin::ShopLinks` reads that with the shop's
link, in the same query). Both at the supplier's address, lazily, without
a referrer, through `_thumbnail`: no proxy, no copy, no other size (rule
5). The grid enlarges the same file.

**The reason a row shows** (Products, decision V): an excluded product's
first exclusion; otherwise the first open reason that names something
missing or undecided, then the first doubt a person may accept, never one
a person accepted; without one, the step that failed or waits. It is a
link to the field or the section of the product's page that settles it
where the page has one (`#images`, `#shop-entries`, `#field-franchise`,
`#field-character`, `#field-studio`, `#descriptions`, `#successors`,
`#open-points`; PR 4), else to the page. The model's concerns are named by
the first of them, cut to 60 characters. "+N more" counts the other reasons
and leads to the open points, where they are listed. A card's action is worded by the same reason
("Set variant values", "Review images", "Open"). The marker (`mark-wait`)
lies on a reason only where a person is asked for something: a value is
missing, a doubt is to be decided, a step failed or waits for a person
(`WAITS_FOR_A_PERSON`: the product's budget, the key, the provider's
account, a model without a price), and the product is not held. A wait for the next run, an exclusion and a paused or
joined product carry none. "Failed" and "still on offer" though the listing
is closed carry a triangle beside their word.

**The column "Shop"** (both lists, #158, #171) stands right after the
product, on a phone as the first line under the name. It has a ring, a word
beside it and, where there is something to say, why under it. Of a product
that is not in the shop the word is what happens next: "Planned", "Ready, waits for you",
"In review", "Paused", "Excluded", "Joined", "In preparation", "Failed"
([`SHOPIFY.md`](../SHOPIFY.md), "What happens next with a product that is not
in the shop"). "Ready, waits for you"
has the marker, and no other word of the column has it: a ready product has
no marked reason, so a row still has one marker. The line under the word
(`list-next`) takes two lines and is cut after them; the whole sentence is the
link's `title` and, in the catalog, its text for screen readers, which the
word and the line are hidden from. In the narrowest table (61 to 66 rem) the
marked word may take two lines, so that the table does not outgrow its tile.
A card of the grid has the ring and the word, without the line.

The ring is always whole, with a thick border and without steps (the
owner's choice, #171). Its colour says who is next, and the sign in it tells
the states of a colour apart, also in greyscale:

| Colour | Says | States and signs |
| --- | --- | --- |
| Green (`success-ink`) | it is in the shop | Active: a check. Draft: a dot. In shop, status not read: a question mark |
| Blue (`info-ink`) | the app goes on by itself | Planned: a clock. In preparation: three dots |
| Yellow (`tape` between edges of `ink`) | a person's turn | Ready, waits for you: a play sign. In review: an exclamation mark |
| Red (`error-ink`) | excluded, failed or gone | Excluded: a cross. Failed: an exclamation mark. No longer in the shop: a slash |
| Grey (`line-strong`) | nothing happens now | Archived: a minus. Unlisted: a link of a chain. Paused: two bars. Joined: an arrow. Not prepared, Not in shop: no sign, the only two that look alike |

"No longer in the shop" (#171) is what the latest push that looked for the
product recorded ([`SHOPIFY.md`](../SHOPIFY.md), "A product the shop no
longer has"). It takes the place of the status the product had, on both
lists, in the label of the product's page, in the section "Shop" there and on
the dashboard. In Products nothing else stands in the cell then.

There is no legend: the word stands beside every ring. The ring is hidden
from screen readers, which read the sentence. Yellow alone reaches 1.4:1 on
a tile, therefore its two edges are ink. The other rings reach 3:1 on a tile
and on a row under the pointer, on every ground (`design_tokens_spec.rb`).
The signs are the app's own drawing, inline (`Admin::ShopLinksHelper::SIGNS`).

**Extraction** has no column in the catalog (#171). A page that was read completely says
nothing; "extraction partial", "details not read yet" and "extraction
failed" are labels under "Attention" (`Admin::CatalogList::EXTRACTION_FLAGS`).
The heading "At the supplier" sorts by the availability, and "Sort by" still
offers "Extraction".

**Stock sync** (`/admin/shop_inventory`) keeps its order: the reading,
its figures as a `label-strip`, the comparison with a line per class, the
form, the tabs and the table, in which each product heads its variants.
Below 768 px a variant is a block whose numbers carry their column's name
(`data-label`).
Under the tabs of the classes the shop's own pictures of a product stand
above the listings, small, at the shop's stored addresses, and open large
beside the supplier's on a click (#165). A picture is never the only thing
that says something: the mark beside a listing is words, and every picture in
the large view has its alt text.

## The product page

`/admin/products/:id` and its tabs, rebuilt in PR 4 of #77 (owner, decisions AA to AL) and arranged after
`docket.html` in step 4 of #111: the name, the label under it, the tabs,
then the gallery at the left and the work at the right. Every
form of the page posts what it posted
(`spec/requests/admin/product_forms_spec.rb`), and no file of the product
page names a colour of Tailwind's palette.

**The head** (`admin/products/_header`) is the same on the three tabs:

| Part | Shows | Read from |
| --- | --- | --- |
| Context line (`_context`) | "Back to products", and "Previous", "2 of 12" and "Next" where the product is one of the rows of the list it was opened from | `context_controller.js` (below); without it "Back" leads to Products for a prepared listing, else to the catalog |
| Name | The `<h1>`: the character, else the shop's title (with the pill "shop title"), else the supplier's (with "supplier title"); beside it the state, or the hold, or "not prepared" | `Admin::ProductHead#name` |
| Label (`_label`), the facts | Franchise, studio, scale (every scale an active variant has), edition size, "At the supplier" (the availability, "delisted", and "Open supplier", the one link to the supplier's page on every tab), and "Key" with a button that copies it, or the supplier and its ID. What is not stated is a dash | `Admin::ProductHead#franchise`, `#studio`, `#scales`, `#edition_size`, `#key` |
| Label, the work | "Review": the first open point, a failed step, what waits, "Not run." where a step that asks a model has not run, and "Analysis complete." only where nothing is open, failed, waiting or not run. "Images": approved of all, to decide, excluded. "Model cost": calls, cached, the cost; it leads to History's `#ai-calls`. Each leads to the section that settles it, and says its label in its accessible name ("Images: 3 of 3 approved."). "Review" has a neutral icon; the star, the origin "Model", stands there only while the open finding is a model's. (They were three cards, "AI review", "Image review" and "AI usage", until #111.) | `Admin::ProductHelper#ai_review_card`, `#image_review_card`, `#ai_usage_card` |
| Label, "In the shop" ("Prepared data") | The shop's status, or what happens next with a product that is not in the shop, with the ring and in the words of Products' row, a link to `#shop` | `Admin::ShopLinks`, `Admin::ShopOutlook`, `Admin::ShopLinksHelper#prepared_shop_words` |
| Actions | On "Prepared data" the main action and "More"; on "Supplier data" the review of the listing ("Mark reviewed" or "Flag for review"); on "History" nothing | `Admin::ProductHelper#main_action` |
| Tabs | "Prepared data", "Supplier data", "History"; the current one `aria-current="page"` | |

**The main action** is one of the page's own buttons shown a second time
(decision AD), chosen in this order by `main_action`: "Prepare product" for
a listing nobody prepared; "being prepared…" (a word, no button) while a
run waits; nothing for a joined product; "Release" for a held one; "Retry
failed steps" where a step failed; in review, a link to the field or the
section of the first reason that names something to do ("Enter studio",
"Set variant values", …), else "Finish review" (where it accepts more than
one open doubt, a line under it and under the same button in "More" says how
many, and names a possible duplicate: `finishing_note`, #118); "Prepare again" for a new
or waiting product; and for a ready one the shop's next step: while "Push
& activate" runs, its step as a word ("Push & activate: step 2 of 4…");
"Push & activate in <domain>", "Complete & activate in <domain>" or
"Activate in <domain>" where `Shopify::Overview#chain_offered?` says so
(#97): the `btn-danger` button of the section's form, shown a second time
with `form=`, which names the shop as that one does; else "Push into
the shop…", "Write the stock and prices…" or "Activate the draft…" (a link
to the page that confirms it, labelled as in the section "Shop") only where
`Shopify::Overview#pushable?` says so, and for a draft the import created
not while the sentence of "Push & activate" sends to a dry run first (that
dry run is the main action then; the write of a stock dry run stays one),
else, where the latest push was blocked and still shows the product as it
is, a link to where its first blocker is settled ("Decide what the shop
has", "Set variant values", …; #97, `blocker_action`, [`SHOPIFY.md`](../SHOPIFY.md),
"Something in the way"),
else the dry run that comes first ("Run dry run", "Check draft for
activation", "Check stock and prices"; "Read the shop (dry run)" where the
sentence of "Push & activate" names that button, and for a draft that
lacks something; "Check stock and prices" where that sentence says the
stock comes first, and "Check draft for activation" where it says the
draft is checked again: `Shopify::Overview#chain_next`). Its form is written last in the
page, after the section "Shop", and its button names it with `form=`. A
maintenance run stays behind its confirmation page, and so do a push and
an activation asked for step by step; "Push & activate" is confirmed by its
own button.

**The work area** of "Prepared data" (`product-body`): from 768 px the
gallery at the left, sticky, and at the right the line of the preparation,
what was found, the prepared data, the variants, the descriptions, what
the letters stand for, the successor panel, the section "Shop", the
supplier's listings and, last and folded, the steps. On a phone they stand
under one another in the order of the page, and that order is the server's:
what was found comes before the gallery while something is open, and after
it while nothing is. On the wide screen Tab and a screen reader follow the
eye, the gallery first, by `reading-flow: grid-rows`; a browser that does
not know it (today every one but Chrome and Edge) goes in the order of the
page there too.

* **The gallery** (`_gallery`, `_image`, `#images`): one panel per image in
  the shop's order (`PreparedProduct#shop_images`), the strip of small
  pictures as tabs and a large view per approved image (a `<dialog>`, its
  original loaded lazily). Only an approved image is a picture, at the
  supplier's stored address; any other is a quiet tile with its status, and
  one waiting for a person links to the supplier ("Open at the supplier").
  Of a product the import excluded the picture is the small one and there
  is no large view, as on the lists. The buttons on the picture step to the
  image before and after, round and round (`tabs_controller.js`).
  Every picture but the first loads lazily. A place a person set
  carries the mark "Person" with a lock at its image, and "Hand back". For a product the shop has, no
  image carries a place and there is no place button; a place a person set
  before the shop had the product, like one whose image no panel shows any
  more, carries it under the gallery with its "Hand back". There is no
  strip for one image.
* **What was found** (`_open_points`, `#open-points`): one list: what
  excludes the product, what is to settle, the model's findings (each
  concern on its line) and the steps that failed, each with a small word
  that says which of these it is, and with the marker while it waits for a
  person. The title carries the tape with the number of what is open
  ("Tape" above). Each says in plain words what is missing and for which variant,
  below it in the muted colour the one thing to do, and has a link to the
  field or section that settles it (`Admin::ImportsHelper::REASON_SECTIONS`;
  the sentences: `PlainWords`, #118, `docs/IMPORT.md`, "What a person
  reads"). The code, the step and the stored text are folded under
  "Technical details" (`admin/shared/_stored`); the accepted ones and the
  notes are folded too.
* **"Prepared data"** (`_details`, `_field_row`, `#details`), the heart of
  the page: under the heading the four origins ("Where a value comes from:
  Supplier, Rule, Model, Person"), one line that a value
  a person changes is locked and that no later run and no model overwrites
  it until it is unlocked; then a table with a row per value: its label,
  its field, its origin with "Unlock" at a locked one. A value without a
  stored origin has none. The fields stand in a table and not in their
  form: all of them name the empty form `prepared-form` (`form=`),
  so that the descriptions, further down, are saved with them.
* **The variants** (`_variants`, `_variant`, `#variants`): one row per
  variant: the supplier's option with the variant's name under it, the
  edition, colour and scale with their origins, the whole SKU, the price in
  EUR with the USD it was calculated from, or the mark "Person" where a
  person set it, and for a product the shop has what the shop has on offer
  (the numbers of the section "Stock"; "no match in the shop found yet" for
  a variant that is not paired); its fields in "Edit",
  open while a reason of the product leads to `#shop-entries` (decision
  AF), each variant its own form; the calculation folded.
* **The descriptions** (`_descriptions`, `#descriptions`): English, German
  and French as tabs, each with its state ("Model", "Person",
  "Missing"; German and French by the one origin of the translations,
  decision L, each with its "Unlock" where they are locked, which hands
  back both); from 80 rem "Compare with English" shows English beside the
  chosen one. The text fields grow with their text. Without script the
  three panels stand one under the other; `tabs_controller.js` makes them
  tab panels when it shows the tabs, as it does the images of the gallery.
* **What the letters stand for** (`_version_lines`, `#version-lines`;
  #117): under the descriptions, only for a product one of whose
  variants holds a letter. A card with a row per label ("A", "B",
  "Combo", "Exclusive") and in it one `field` per language: the English
  one, whose label is the letter, across the card, and below it "German"
  and "French", beside each other from 40 rem and one under the other on
  a phone, so that a line of some length is read whole. Beside each
  label the origin mark ("Model" at a translated line and at an English one
  read from the photos; "Person" with a lock and "Unlock" at a person's), under
  each field a line of muted text that says where it is from. An empty
  field of another language shows as its placeholder what the shop gets
  there. The fields belong to one form of their own ("Save lines"),
  which the save bar offers like the others; with each field goes a
  hidden one with what the page showed, so that a field nobody touched
  locks nothing. Where the step has not written the lines yet, the muted
  text says "Not written yet" and not that nothing names the letter.
  Under a person's line whose letter is on other variants than when it
  was written, the muted text says that it is kept and not sent, and a
  checkbox with its label ("Still right for A") belongs to the same
  form; the same under a person's line in another language whose English
  line changed ("Still right for A in German"). Words typed in another
  language beside an English line that changed meanwhile come back in their
  field, which has the focus and is marked invalid, with "Not saved: …" in
  `text-error-ink` below it and the alert above; the page does not reload
  itself then. For a product the shop
  has, a sentence says that its description there gets these lines only
  by a release, and that the app translates them no more. Below the form
  stands "The description in the shop" (`_version_lines_release`): the state
  of the release in one sentence, per language the heading and the lines
  that would be added (three columns from 40 rem), or the one thing that is
  missing; and the buttons "Release these lines", "Take the release back"
  and "Ask the photos", the last with a sentence that it costs money. What a
  dry run lists of it (`admin/shop/_sends`) has per language the added lines
  and the whole text as text, folded in the section "Shop" and open on the
  page that confirms.
* **The save bar** (`_savebar`): while a form is changed, "Unsaved
  changes" and the button of each changed form at the foot of the window;
  leaving the page, or sending another of its forms, asks first, and the
  page's reload waits. Words of a refused line count as unsaved from the
  start (`data-refused` on their form). While the bar shows, the page
  keeps its height free at the foot (`scroll-padding-bottom`), so that a
  field the keyboard goes to is not left under it; of a text higher than
  the room, the line with the caret is what stays in sight.
* **The steps** (`_steps`, `_step`, `#steps`): one fold at the very end,
  open while a step failed or waits, which is when a link leads there; in
  it those in sight, the rest folded.
* **"More"** (`_menu`): "Prepare again", "Retry failed steps", "Finish
  review", "Mark for review", "Pause" and "Exclude from the import", or
  "Release" for a held product, each the form it was.

**The section "Shop"** (`_shop`, `#shop`; PR 4b) is a section of cards.
Every condition in it is the one `Shopify::Overview` gave before, every
sentence of "Push & activate" is #97's, the others are plain since #118, and it asks the shop nothing: it
shows what the jobs recorded. Its first card, "Shop", reads from top to
bottom in the order a person acts:

| Part | In sight | Folded |
| --- | --- | --- |
| The status | "Link": which product of the shop this is, how it was found, by whom, its status when it was last read, and "Remove link" for a product the shop had; the scheduled run's rows (`#scheduled-draft`, `#scheduled-activation`); what is being read or written; a request that never finished or was not taken up, as a `note` | |
| The action (`#shop-action`) | What the last "Push & activate" came to (`#push-and-activate-outcome`: a good badge "Active in the shop" with the time, else a `note` with one sentence that says what was sent and ends in what to do, in the error colour after a write that failed). Then "Push & activate" (#97) where `Shopify::Overview#chain_offered?` says so: one form (`#push-and-activate-form`) with three hidden fields (the push shown, the plan's digest, the shop's domain), one `btn-danger` button that names the domain ("Push & activate in <domain>", "Complete & activate in <domain>", "Activate in <domain>") and one sentence on what it does; above the button, where it would add the lines of the letters to a description the shop has, their whole text per language, unfolded (`#chain-released-texts`, `admin/shop/_released_texts`, as on the confirmation page; #117); else why not, in a sentence that ends in what to do (`#push-and-activate-refusal`: "“Push & activate” is not offered. …", or a `note` in the error colour after a write in doubt; under the sentence of a run that ended only where that sentence neither sends to a dry run nor ends in the reason itself, `Shopify::Overview#chain_refusal_said?`). A sentence names only buttons the page has, by their labels, and a button that comes later as "is offered". While it runs, the status above says "Push & activate: step n of 4" with the step's words, and the four steps stand under it in a line (`ladder`), the one under way in petrol with `aria-current="step"`. A stock in doubt (`#stock-in-doubt`) as a `note` | "Step by step" (`#step-by-step`), open where "Push & activate" is not offered: the write where the latest dry run offers one, a link to the page that confirms it ("Push into the shop…", "Activate the draft…", "Write the stock and prices…"), only where `Shopify::Overview#pushable?` says so, else why not; and the dry runs in one row, each a secondary button with the `title` it had. "What the dry runs do": the three sentences that stood beside the buttons |
| "Pushes" | The latest push (`_push`): dry run or write, what for, for whom, when, what stood in the way in plain sentences (`PlainWords::Pushes`, #118), each blocker with what to do and a link to where it is settled while the push still shows the product as it is (#97), and its notes. The steps in a line, the codes and the stored texts are folded under "Technical details". Under the head, what a step said for itself, one line each ("selling plan: Seal is not configured (SEAL_API_TOKEN): …"): in the error colour for a step that failed or was refused, in the review colour for one that was skipped; a sentence of "Push & activate" that says something is done by hand quotes these words. It is what the action above rests on | "What it would send": the list of the confirmation page (`admin/shop/_sends`), for a latest dry run with steps. "Earlier pushes": the four before it |
| "What the shop has" | The products the latest reading found, with "This is the product" and "Another statue": one table with its roles written out, whole from 1400 px and below it a block per product (the product, then what it was found by, its SKU, what was decided and the two buttons under one another), so that no button is off the screen. A product nobody has decided on has the marker (`mark-wait`) | |
| "Said to be other statues" | The list, with "Take back" while the product has no link | |

The section has no `role="alert"` and no `role="status"`: the page's flash
is found by them. No summary of a disclosure carries a number. A
disclosure stays as the person left it when the page reloads itself while
the shop is read (`refresh_controller.js`); any other visit shows it as
the server writes it ("Step by step" open where "Push & activate" is not
offered).

"Push & activate" is its own confirmation (#97; the owner asked for two
clicks, 2026-12-21: "Finish review und Push to shop"): the one form of the page that writes to the shop, with
the one button in the error colour, which names the domain, in the section
and as the main action. No dialog, no script, nothing typed; the latest
push it rests on, with its notes and "What it would send", stands directly
under it.

**The stock** (`_stock`, `#stock`, inside `#shop`, for a linked product) is
three cards: "Stock" (the table of `Stock::Status`, eight columns, whole
from 1400 px and below it a block per variant, so that nothing scrolls
sideways; the note of a proposed successor or of a closed
listing; "Take the stock over" with a field per variant, each with its
label), "Purchases" (the list, a voided one struck through and "voided by"
in words, "Void", and the form "Record the purchase") and "Discounts"
(`#discounts`: per variant the regular price, the open discount with its
state in words, "Save the discount" and "End the discount"; the closed
ones). The rows keep their ids (`dom_id`), which the lists' links and the
redirects use. No form stands in a paragraph or in another form.

**A successor panel** (`_successors`, `#successors`, `#successor-<id>`)
shows what each kind of evidence says as names beside values
(`fact-list`), the pairs of photos and the two buttons. Its photos are approved images of the
two listings, each at the supplier's stored address, a pair only while
both are still approved. A product taken in for its stock (#170) has none:
the panel shows the small pictures the shop itself shows of it, at the shop's
addresses, and above the buttons a form with one row per variant of the shop
(`_successor_pairs`): its SKU and its name at the old listing, and a
`<select>` with the new listing's variants. "The same statue: join" is that
form's button. The line "The rule" names the variants that are left over and
the listing that has them.

**The page that confirms a write** (`admin/shop/confirm`) is one page for a
push, an activation and a maintenance run: what would be written and where,
the dry run it rests on with what it would send (`_sends`), and one form
with two hidden fields, the dry run and the shop's domain, and one
`btn-danger` button that names the domain ("Write to <domain>", "Activate
in <domain>"). No dialog, no second button, no script, nothing typed. A
dry run a write may not rest on shows the refusal as a `note` with
`role="alert"` and no form. The way back stands above the title
(`back_link`), and the page is one column of at most 56 rem.

**"Supplier data"** (`admin/products/show`) shows what the supplier's page
said, as the feed stores it:

| Part | Shows | In sight or folded |
| --- | --- | --- |
| "Supplier reading" (`#reading`) | The supplier, its ID, the extraction status, "needs review", "reviewed", "fetching…"; the four times; "Re-fetch details", "Re-run parser" and "Retry image extraction", each disabled as before; the sentences about the stored snapshot; "Changes: see History" | in sight |
| Last error, warnings | "Last fetch failed (…)" as a `note`; the extraction warnings | in sight |
| Gallery | The large picture as a link to the original, with the original's address as its caption; the strip of small pictures as buttons, each named by its picture ("Image N"); "1st" on the primary one, "unverified" on one whose original is not verified, and the sentence that says what that marks | in sight, at the left without a tile from 768 px |
| Attributes | "Attribute", "Normalised value", "Original source value", thirteen rows; below 1180 px a name beside its value, and the original value under it | in sight, beside the gallery |
| Variants and prices | Nine columns: full price, deposit, remaining balance, instalments, price source; the storefront's listed price | in sight; "all sources" per variant folded |
| Original source values | The specification fields, "Payment options", "Payment plan text", "Variant options" | in sight; "Breadcrumbs and categories" folded |
| Description, raw data | "Description (text only)"; "Raw JSON (products.raw_data)", "Auxiliary supplier responses (…)" | folded |

The gallery shows every image of the listing, since the tab is the
supplier's data and not a prepared product's, at the addresses its rows
store and at no other (rule 5): the large picture `source_url`, else
`original_url`; a small one `thumbnail_url`, else `original_url`; the link
and the caption `original_url`. `gallery_controller.js` puts a chosen small
picture's stored addresses into the large one. The supplier's changes are
not listed here (owner, decision AK): the tab keeps "Content last changed"
and leads to History, and its action loads no change.

**"History"** (`admin/products/history`; owner, decision AJ) has three
cards and makes no query beyond what its action loads:

* **"Timeline"**: one list, newest first, of three kinds of entries
  (`Admin::HistoryHelper#history_entries`): a change of the supplier (at
  `detected_at`: the badge of its type, the field, the supplier's name,
  the old and the new value), a decision (at `created_at`: the badge of its
  action, who, its details) and the preparation (a step counts at the time
  it last finished: `finished_at`). Steps that finished one after another
  with nothing between them are one entry at the time of the latest, "image
  review succeeded · … · copy failed", a failed step's error under it; a
  step that never finished is no entry. At the same time the later cause
  stands first: a decision, the preparation, the supplier's change. Dry
  runs and pushes are not entries: they are in the section "Shop". The
  first thirty entries are in sight, older ones folded ("Older entries"),
  which the browser lays out only when they are opened
  (`content-visibility`).
  Where a kind has nothing, a muted line says so. The timeline counts
  nothing.
* **"Model work"** (`#ai-calls`, where "Model cost" in the head leads): open,
  never folded. The totals are the head's (`Admin::ProductHead#usage`);
  the table shows what `ai_requests` stores of each call (time, question
  with its prompt version, model, status, tokens, cost) and never a prompt
  or an answer. Without a call it is one sentence and no table.
* **"Details of the preparation"**, for a prepared product: the table of
  the steps and the table of the image review, each folded.

The tab shows no picture.

**What works without script.** Every form, link and disclosure. The strip,
the descriptions' tabs, "Compare with English", the copy button, "Previous"
and "Next" are hidden without it: the panels and the three descriptions
stand one under the other, every picture is in its panel, and "Back"
leads to the list the server knows. On "Supplier data" the small pictures
of the gallery are buttons that do nothing without script; the large
picture and its link are the primary image's.

**The controllers**, each importing Stimulus and nothing else, building no
markup, setting no style and sending no request:

| Controller | Does |
| --- | --- |
| `context_controller.js` | On a list (its frame), stores the list's address and its rows' product links in `sessionStorage` (`hsmc:context`), and the scroll position when a row's link to a product is followed. On a product, puts the stored list behind "Back" and shows "Previous", "Next" and the product's place ("2 of 12") where the product is one of the stored rows. A list reached by "Back" scrolls to the stored position once. It takes a stored address only if it is one of the two lists or a product's page (decision AB). |
| `tabs_controller.js` | Tabs by the ARIA pattern (arrow keys, Home, End, roving `tabindex`); one panel shown by `hidden`; a key keeps the choice in `sessionStorage`; "Compare with English"; the two buttons on a picture, which move the focus to the same button of the panel shown then. The gallery and the descriptions. |
| `viewer_controller.js` | Opens an image's large view, previous and next among approved images, the focus back on close. |
| `changes_controller.js` | Marks a changed form (`data-changed`), shows the save bar and its buttons, and asks before the page is left with a changed form: by a link, a reload, or the submit of another form (a decision, an unlock, a run). A form with the words of a refused line (`data-refused`) counts as changed from the start. When the bar appears or grows, the field in hand is moved out from under it. The submit of a changed form itself asks nothing, and nor does the visit after it once its request was sent. |
| `autogrow_controller.js` | Copies a textarea's text into `data-value`, so that the grid of `field-grow` grows with it. |
| `copy_controller.js` | Copies the key and shows "Copied" in an `aria-live` text the server wrote. |
| `menu_controller.js` | Closes "More" by Escape or a click outside. |
| `refresh_controller.js` | Reloads a page that waits for a run, and leaves the person where they are: scroll position, folds, focus and caret, also at the last reload. It waits while a form is changed (one `changes_controller.js` marks, or one that marks itself with `input->refresh#changed`: the filters of "Stock sync", while a reading is under way), while any other field differs from what the server wrote, while the list of a searchable field or the large view is open; and an answer that arrives after somebody began to type is not shown. |
| `gallery_controller.js` | On "Supplier data": puts the stored addresses of the chosen small picture into the large picture, its link and its caption. |

**Where the page differs from the preview.** The preview shows a product
with a few values; the page has every field, each of its kind and with its
parameter (owner, decision K of #77): a text field stays a text field, the
franchise a select beside a field for a new one, the dimensions three
numbers. "What was found" and "Variants & pricing" keep their names, which
the sentences of the app name in other places, where the preview writes
"Open points" and "Variants". An answer that needs a place of its own on the
page is a link there and no button that settles it.

## The page "Franchises"

One table of the directory, rebuilt with the tokens for #115: the franchise
with its state, origin and number of products, its name and official name
with its spellings and characters under them, its category, main or side,
what the shop has, and what a person decides (a rename, a merge, "Confirm", and which
entry of the shop a franchise is).
It reads the database only (`Admin::FranchiseList`); no request of the page
contacts the shop.

One markup in two layouts, chosen by the width of the card (`@container`,
`@5xl:`), not of the window: a table with fixed columns where the card is
64 rem wide or more (a window of 1440 px), and narrower each
franchise a block with its cells under one another, "Category", "Main or
side" and "In the shop" under a small heading of their own. Nothing scrolls sideways at any
width. The roles are written out (`role="table"`, `"row"`, `"cell"`), so
that it stays a table for a screen reader, and the heading row is out of
sight in the blocks, not out of reach.

* **Category**: the shop's category as text where the shop's products
  agree, otherwise a `<select>` of the shop's categories with "Save", and
  nothing to choose while the shop's entries were not read.
* **Main or side** (#121): two radio buttons, "Main" and "Side", in a
  `<fieldset>` whose legend names the franchise. They name the one form of
  the table (`form="sorting-form"`), which stands above the table with its
  one button, "Save the sorting", and holds nothing else; below a table of
  more than eight rows the button stands a second time, for the same form.
  Beside its radio buttons each row carries a hidden field of the same
  form with what the page shows for it (`shown[<id>]`), so that a save
  writes only what a person changed.
  A franchise nobody sorted shows the badge "not sorted" and, in words, the
  proposal the form preselects and the number it comes from; a sorted one
  shows who chose it and when. A proposed franchise shows "chosen with
  “Confirm”": its two radio buttons stand in the form of "Confirm". The
  spec finds them by `data-standing`, `data-sorting-form`,
  `data-not-sorted`, `data-proposal`, `data-sorted-by` and
  `data-confirm-standing`. Above the form, one sentence says whether the
  scheduled run keeps the distance of side products now and what to do
  (`data-sorting-use`): no franchise is main yet; the run creates nothing
  by itself at the moment, and why (its stage, no shop named, an
  administrator's stop, no first day of new listings;
  `DraftCheck.resting`); or the rule. Once a franchise is main it adds
  that a side product that waited 14 days stays a person's also if its
  franchise is sorted as main afterwards, with a link to those products
  in Products. A second sentence counts the franchises nobody sorted
  that the form can save (`data-unsorted`), and a third the proposed ones,
  which get main or side with "Confirm" (`data-sorted-with-confirm`).
* **In the shop**: the entry's name, "No entry", "Not read", "Not linked
  yet" (the shop has the entry under a spelling of the franchise) or
  "Linked to an entry the shop no longer shows", and under it the latest
  attempt to create the entry as a badge with its words ("creating…",
  "created", "already there, linked", "not created", "not known: look in
  Shopify"; the tone only supports the words), who asked and when, the
  sentence of an attempt that created nothing, and after an outcome that
  is not known what a person can do now (`attempt_hint`). An attempt is
  shown while it is the news of the row (`attempt_shown`): not once the
  franchise has its entry another way.
* **The one button that leads to a write** is `btn-danger`, names what it
  creates and the shop's domain ("Confirm and create "‹name›" in
  ‹domain›", "Create "‹name›" in ‹domain›", "Try again: create …", or "Not
  the same: …" where the row names similar entries) and stands in a form
  that carries the domain, the name and a digest of those entries: no
  dialog, no script, one such button a row. Its label wraps in the column,
  and a long name or domain breaks inside the button. While the app
  creates no entry (the switch is off, or Shopify is not configured) the
  button is the plain "Confirm" it was, and no `btn-danger` is on the
  page.
* **"It is …"** (`btn-secondary`) stands under the entries of the shop a
  row names: one button where it names one, a `<select>` and "It is this
  one" where it names several; the first six names stand in the sentence,
  the rest behind "and … more" (`<details>`, no script). "Forget the
  link" likewise, for a franchise linked to an entry the shop no longer
  has. Neither is a write to the shop, and neither looks like one.
* **"is the same as …"** offers every other franchise in every row. The page
  has these options once, in a `<template>` of the table (#151):
  `options_controller.js` clones them into a row's `<select>` when a person
  comes to it (the focus, a key or a press), without the row's own
  franchise, and once. A page Turbo restores keeps what was filled in and
  chosen; after a whole load of the page nothing is chosen. The `<select>`
  has an ID, by which `refresh_controller.js` puts the focus back. Without
  JavaScript it offers nothing, and "Merge" answers "Choose the franchise it
  belongs to."
* **While an attempt is under way** the card reloads every four seconds
  (`refresh_controller.js`, as the section "Shop" of a product does) and
  the row offers no second button. It does not reload while a person is at
  a field of a row (a name being typed, a category being chosen): the
  field's form marks itself changed (`input->refresh#changed`).
* No two fields of the page share an `id`: a field of a row has none, and
  its accessible name is its `aria-label`.

The merge keeps its `data-turbo-confirm`, as before: it writes the
directory only.

## The further pages

What #111, step 5, rebuilt. The preview does not show these pages; they take
its tiles, its label strip, its ladder and its tables. Each keeps its forms,
its addresses and the order of its parts. A page begins with a sentence that
says what it means for the owner; the exact description stands behind a
`disclosure`, never left out. Only an explanation is folded: a warning, a
cost, a present state and what a person has to do stay in sight.

| Page | How it is arranged |
| --- | --- |
| Settings | A tile per group, with links to the groups above them. A row has the name, a plain sentence or two (`IN_SHORT`), the value and where it comes from; the description of `FeedSettings::Registry` is folded under it. The sentence is true of the code that reads the setting, and carries what a person has to heed ("Set it to 1 for the first live run"); the search finds it. An owner switch keeps its badge. |
| One setting, its confirmation, the takeover | One tile, at most 46 rem wide. The button that writes an owner switch or takes values over is `btn-danger` and names what it writes. |
| Purchases | The upload with its numbered `steps`, the numbers as a `label-strip`, the tables below. The comparison of the own units is a tile with one sentence of numbers and a link. |
| Your own units compared | One tile with four tabs (different, in doubt, not counted, the same) and one table; each number has what it comes from in small below it. The first sentence says that it is only to look at. Links only. |
| Scheduled runs | The four stages as the `ladder`, with the one in force; what the run does in `run_does`, which says first what holds its writes back and never that the run writes what it does not write now; what a run would do now in a card each (drafts, activations, stock, prices; all four stand two by two) as `run-figure` and `wait-list`, each a link to its products; the table of the runs. |
| Supplier syncs | The panel "Catalogue walk", then the table of the syncs; one sync as `facts` with its errors as a `note`. |
| Stock file | The numbered cards of #51; the steps in Shopify as `steps`. |
| Option words | A tile that says first that the app adds nothing and where an edition is added; the rest folded. Then one table in a tile with two tabs, "In 2 or more listings" and "In one listing". Links only: no button, no form. |
| Discounts | Tabs with their numbers, then one table in a tile (`table-stack`), whose first line says whether a scheduled run writes discounts. The state is a badge, "needs you" a second one beside it, and under them one sentence on what happens next or what to do. An empty list says how a discount is entered. Links only: no button, no form. |
| Vendors, franchises | One table in a tile, for the vendors with tabs, a search and one save a page, and above it a tile that says what each word does; "The page "Franchises"" above holds for the second. |
| Instructions for descriptions | The frame, which is sent as it stands, on the deep ground (`prompt-frame`); the fields a person fills in lie on it as tiles do. What is shown of the prompt is the prompt, to the character. |
| Connected apps | The address and the hosts as `facts`, the table of the apps. The client secret, shown once, in a `code-box` under a `note`. |
| Sign-in, the OAuth pages | Always Cream: the logo and one tile. |

What these pages have in `components/rest.css`:

| Component | Class | Notes |
| --- | --- | --- |
| Table of up to ten columns | `table-tile table-stack` in a `table-frame`; `number`, `cell-wide`, `table-top` | A table where its tile is 52 rem wide or more; narrower, each row is a block whose cells show their column's name from `data-label`. The roles are written out in the view. Nothing scrolls sideways. |
| Table of a run, up to 15 columns | `table-tile table-runs` in a `table-scroll` | Scrolls inside its tile: the first column stays, a shadow lies at an edge while something is out of sight. The frame is a named `role="region"` with `tabindex="0"`, so that the arrow keys scroll it. A count of 0 is quiet, `count-some` and `count-bad` are not; the column's head says what is counted. |
| Facts | `facts` | A `<dl>`: the name at the left, what holds at the right; over one another on a phone. |
| Text to copy | `code-box` | An address, an ID, a command, a text as it is sent. It breaks anywhere and is never cut. |
| Steps | `steps` | An `<ol>` with its numbers in discs. |
| A choice | `choice` | A radio button or a checkbox with its words; on a phone the line is 44 px high. |
| A link that is a row's name | `row-link` | 44 px high on a phone, without making the row higher. |

## The logo

A slice of cake with a cherry and two sparkles, as pixel art on a grid of
20 × 20, after the logo of the dashboard mockup. It is the application's own
drawing: no file of a supplier, no traced photo, no embedded bitmap.

`logo.svg` carries the grid as rows of letters in a comment (`.` is empty;
the legend of the eight colours stands beside it) and below it one `<rect>`
per run of equal letters in a row. To change the drawing, change the grid and
write the rectangles from it again; `spec/assets/logo_spec.rb` fails while
the two differ.

## Rules

They are in `AGENTS.md`, "Changing the look of the admin interface". In
short: everything is served by the app, the content security policy stays as
it is (no `style` attribute, no inline script or style, no other host), no
Node build and no dependency, a status is text, a control has a name, the
focus is visible, and `prefers-reduced-motion` is respected.

## Looking at it

The repository has no browser tests (owner, 2026-12-18): no
Capybara, no Cuprite, no package for it. Request, helper and source specs
prove what the markup, the sources and the compiled stylesheet can prove.
The look itself is looked at once per pull request, on screenshots made by a
script that is not part of the repository:

1. `bin/rails tailwindcss:build`.
2. The server without credentials and without jobs, in a shell where
   `.env.local` was not loaded: `SOLID_QUEUE_IN_PUMA=false bin/rails server
   -p 3077` (any free port). Not `bin/dev`, which runs the jobs.
3. A sign-in for the pictures: `bin/rails admin:create
   EMAIL=screens@example.test PASSWORD=…` with a random password that is
   written nowhere; the administrator is removed afterwards.
4. Headless Chrome with `--remote-debugging-port` and a profile directory of
   its own.
5. A script in plain Node that speaks the DevTools protocol: it signs in
   through the form and from then on sends GET requests only (it presses no
   "Sync now"). Per page and size (1440 × 900, 1280 × 800, 390 × 844 as a
   phone, 768 and 1024 px wide where a layout changes, and 1580 × 990
   beside a mockup) it takes a picture of the window and of the whole
   page, and records whether the page is wider than the window, every
   console message and every violation of the content security policy.
6. **Other hosts.** The script holds every request (`Fetch.enable`) and
   lets through the app's own. Since the dashboard shows the supplier's
   thumbnails (PR 2, decision F of #77), it also lets through a `GET` of the
   type image to the supplier's image host (`cdn11.bigcommerce.com`), and
   only for an address that is the `src` of an `<img>` of the page the app
   has just sent. Each address is fetched once and shown again from that
   answer, also when the script runs again (it keeps the answers in its
   own directory until the pictures are done, then deletes them); a picture
   the host does not give stays missing in the screenshot, and nothing is
   tried again or disguised. The browser's user
   agent is left as it is. Everything else fails in the browser. The script
   writes every outside request with its answer to `requests.txt`, and the
   pull request names their number.
7. The states a spec cannot see: the rail with a focus on it, the panel
   under the initials, each of the three grounds, the
   drawer closed and open, the primary button at rest, hovered and pressed,
   the keyboard focus on an entry, a notice and an alert; on the dashboard
   the focus on a key figure and on a bar of the chart, the pointer over a
   bar, thirty days, and the folded parts open; on the lists the list and
   the grid at each size, a tab chosen with chips, "More filters" and the
   folded parts open, the empty state, the switch between the lists, and
   the focus on a tab, a chip, a row's link and the switch. To keep the
   outside requests few, one picture shows a whole page of 30 rows and
   every other a search of twelve rows or fewer. On the product page: a
   ready product with one image, one with many, one without an approved
   image, one in review with open points and a locked field, a long title,
   many variants with "Edit" open, a listing nobody prepared, a product of
   the shop; the German tab, "Compare with English", the save bar after
   typing (nothing is sent), "More" open, the large view open, the focus on
   a card, a strip button and a tab, and the cards on a phone; at 1440 ×
   900 scrolled to the French description the gallery is in view, at 390 ×
   844 it has scrolled away. Products with six images or fewer, but for the
   one case of many images. On the section "Shop" (scrolled to `#shop`): a
   product the shop lacks that was never read, one whose dry run is too old
   (the refusal in words), a product the import created with its stock, a
   purchase and a discount, a product the shop had that is not taken over,
   a product of the shop that stands in the way with the two decisions, a
   row of the scheduled run, the three disclosures open, and a successor
   panel with agreeing photos, a joined one and a lapsed one. The page that
   confirms a write in its three kinds, once with the focus on the red
   button, and once refused. "Supplier data": a listing with several
   images, one with warnings and a last error, a pending one, the folded
   parts open, the focus on a small picture. "History": a product with all
   three kinds of entries, "Older entries" and the two tables open, a
   listing nobody prepared, and the page opened at `#ai-calls` from the
   card. No button that posts is pressed for any of them; a `GET` of the
   confirmation page is allowed, since it shows and writes nothing.
8. The pictures show the development database as it is. Nothing is
   inserted for a picture: a database without model calls shows a chart of
   days with "no record", and the pull request says so. A case the
   development database does not have, or that needs the shop's
   credentials (without them the server says "Shopify is not configured"
   and offers no dry run), is rendered in the test database instead: by a
   spec file kept outside the repository, against the stand-ins, with a
   release set for that example only, written to a file and shown to the
   browser as that file. Such a page gets no outside request at all: a
   picture it names is shown only where a page of the development server
   was given the same address before, and stays missing otherwise. The
   pull request names the cases that came from the test database.
9. Chrome and the server are stopped, the profile is deleted.

**That a page shows what it showed** is checked without a browser, for a
pull request that changes only how pages look: every view's version on
`main` and on the branch are compared after the value of every `class`
attribute, every `class:` argument and every variable that holds classes is
blanked. The two must be equal.
