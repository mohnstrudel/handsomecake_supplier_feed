# The look of the admin interface

What the admin interface looks like, where each part of that look lives, and
how to change it. The redesign is ticket #77, built in four pull requests:
the foundation (this document's subject so far), the dashboard, the lists,
and the product page.

## The mockups

| File | Shows | Used for |
| --- | --- | --- |
| `dashboard.png` | the dashboard the owner asked for | the frame (sidebar, logo, profile), the type, the primary button, the shape of a card; its content is PR 2 |
| `product.png` | the page of one product | the same, and the product page of PR 4 |

They are the direction, not a specification to the pixel: where a mockup
shows something a rule of `AGENTS.md` forbids (a product picture that is not
approved, a name the app does not have), the rule holds.

## Where to change what

| To change | Edit | Then |
| --- | --- | --- |
| a colour, a radius, the shadow, the font's name, the sidebar's width | `app/assets/tailwind/tokens.css` | `spec/assets/design_tokens_spec.rb` holds the ten colours of the brief and every contrast |
| the font file | `app/assets/fonts/`, the `@font-face` in `base.css`, the two `preload_link_tag`s of the layouts, `LICENSES.md` | the checksum in `spec/assets/stylesheet_build_spec.rb` |
| an icon | `Admin::IconHelper::ICONS` (`app/helpers/admin/icon_helper.rb`): the inner shapes of the icon's SVG, under its name | `LICENSES.md` if the source changes |
| the logo | `app/assets/images/logo.svg`: the grid of letters in its comment, then the rectangles (below) | `spec/assets/logo_spec.rb` compares the two |
| an entry of the sidebar, its order, its icon, what it marks | `Admin::NavigationHelper::ENTRIES` (`app/helpers/admin/navigation_helper.rb`) | `spec/helpers/admin/navigation_helper_spec.rb`, and `ENTRIES` and `PAGES` of `spec/requests/admin/frame_spec.rb` |
| a button, a badge, a card, a field, the flash | `app/assets/tailwind/components.css` | nothing: views name the class |
| the frame (sidebar, top bar, drawer, profile) | `app/views/layouts/admin.html.erb`, `app/views/admin/shared/_sidebar`, `_topbar`, `_profile`, `_logo`, `app/javascript/controllers/sidebar_controller.js` | `spec/requests/admin/frame_spec.rb` |

`bin/rails tailwindcss:build` compiles the stylesheet; `bin/dev` watches it.

## Tokens

Colours, radii, the shadow and the font are CSS variables, defined once in
`@theme` (`tokens.css`). Each is a variable (`var(--color-ink)`) and a
utility (`text-ink`, `bg-canvas`, `rounded-card`, `shadow-card`).

| Token | Value | Use |
| --- | --- | --- |
| `--color-canvas` | `#F7F8FC` | page background |
| `--color-card` | `#FFFFFF` | cards, sidebar |
| `--color-ink` | `#22243A` | main text |
| `--color-muted` | `#596176` | secondary text |
| `--color-line`, `--color-line-strong`, `--color-subtle` | `#E6E8F0`, `#CFD4E1`, `#F1F3F9` | hairlines, field borders, hover |
| `--color-primary`, `--color-primary-deep` | `#5946C8`, `#3F3096` | the primary action with white text; the key's bottom edge |
| `--color-ai-soft` / `-strong` / `-ink` | `#EEE9FF` / `#5946C8` / `#4A38B0` | what a model wrote or found; the marked entry of the sidebar |
| `--color-success-soft` / `-strong` / `-ink` | `#DDF6EA` / `#2FB56B` / `#17693F` | success |
| `--color-review-soft` / `-strong` / `-ink` | `#FFEBD9` / `#F28A2E` / `#98480A` | needs review |
| `--color-error-soft` / `-strong` / `-ink`, `--color-error-deep` | `#FDE4E7` / `#EE5A74` / `#B0233D`, `#7F162A` | error; the face and the edge of the danger key |
| `--color-info-soft` / `-strong` / `-ink` | `#E3EFFF` / `#3D83F0` / `#1F55A8` | information |
| `--radius-card`, `--radius-control` | `1rem`, `0.625rem` | cards (16 px); buttons and fields (10 px) |
| `--shadow-card` | `0 2px 4px rgb(34 36 58 / 0.04), 0 8px 24px rgb(34 36 58 / 0.05)` | cards |
| `--font-sans` | `"Inter", ui-sans-serif, system-ui, sans-serif` | everything |
| `--spacing-sidebar`, `--spacing-rail` | `15.5rem`, `4.5rem` | the sidebar (248 px) and its rail (72 px) |

The ten colours of the owner's brief (canvas, card, ink, muted, primary and
the five `-soft`) are exact, and a spec holds them. The `-strong` and `-ink`
colours were read off the mockup and may be adjusted: the spec only demands
that every text colour reaches 4.5:1 on the surface it stands on. White on
`error-strong` does not (3.3:1), which is why the danger key's face is
`error-ink`.

**The bridge.** The pages not yet rebuilt name Tailwind's `zinc` scale.
`tokens.css` re-points its steps at the new neutrals, so that those pages
fit the frame without a change of their markup. A rebuilt page names token
classes (`text-ink`, `text-muted`, `border-line`) and no `zinc` class; the
spec counts the files that still do (`VIEWS_THAT_NAME_ZINC`), and the number
only goes down. The last pull request of #77 removes the block.

## Type, depth, motion, focus

* **Type:** Inter, one variable file served by the app. The page title is 28
  to 40 px (`clamp`), weight 800; a card title 20 px, weight 700; text 15 px.
  Figures in a table stand under each other (`tabular-nums`).
* **Depth:** one shadow, for cards. Only a card that is a link lifts on
  hover (`card-link`, 1 px). No border inside a border.
* **Motion:** 160 ms on hover and focus, 80 ms when pressed, on `transform`
  and `box-shadow` only. `prefers-reduced-motion` switches every transition
  and movement off (`base.css`).
* **Focus:** one ring everywhere: `:focus-visible`, 2 px primary, 2 px
  offset.

## Components

A component is a class of `components.css`, or a partial under
`app/views/admin/shared/` where it has structure. A view names the class; it
does not repeat a string of utilities for a button or a card. Layout stays
with utilities beside the class (`class="field block w-full"`,
`class="card p-4"`): a component class says what a thing looks like, not
where it stands.

| Component | Class or partial | Notes |
| --- | --- | --- |
| Button | `btn` with `btn-primary`, `btn-secondary`, `btn-danger`, `btn-ghost`; `btn-sm` (32 px instead of 40), `btn-icon` (square, for an icon alone) | `btn-primary` is the key: a bottom edge that grows by 1 px on hover and gives way when pressed. `btn-danger` is the same key in the error colour, for a confirmation that writes. Disabled, or in a form that is being sent (`form[data-sending]`, the mark of `submit_controller.js`), a button is flat. |
| Badge | `Admin::UiHelper#badge(text, tone = nil, icon: nil)` → `badge badge-success`, `-review`, `-error`, `-info`, `-ai`, `-neutral` | A status is always text; the colour and an icon only support it. |
| Card | `card`, `card-title`, `card-link` | `card` sets the surface, never the padding. |
| Field | `field`, `field-sm`, `field-label` | `field` sets the look of an input, a select or a textarea, never its width. |
| Page title, page header | `page-title`; `admin/shared/_page_header` (title, a note, a block of actions) | Exactly one `<h1>` a page. |
| Flash | `admin/shared/_flash` | A notice (`role="status"`) and an alert (`role="alert"`), each with a button "Dismiss". Neither vanishes by itself. |
| Icon | `Admin::IconHelper#icon(name, **attributes)` | Inline SVG in the colour of the text, hidden from screen readers. An unknown name raises. |
| Logo | `admin/shared/_logo` (`variant: :sidebar`, `:topbar`, `:mark`) | The one logo; the favicon is the same file. |
| Navigation | `nav-item`, `nav-item-child`; `Admin::NavigationHelper` | The page's entry carries `aria-current="page"`. |

## The frame

`layouts/admin.html.erb`: a skip link, the top bar, the sidebar, and the
page in `<main id="main">`, whose first element is the flash: the skip link
lands on a notice or an alert and does not jump over it.

* **1024 px and wider:** the sidebar is fixed to the left, 248 px wide. The
  button "Collapse sidebar" turns it into a rail of icons, 72 px wide; each
  entry keeps its name for screen readers and shows it as a tooltip on hover
  and on keyboard focus. The choice is kept in the browser (`localStorage`,
  key `hsmc:sidebar`).
* **Below 1024 px:** a top bar with the button "Open menu" and the logo. The
  sidebar is a drawer over the page. While it is open the page behind it is
  `inert` and does not scroll; Escape, the backdrop, a tap on an entry or a
  wider window close it, and the focus returns to the menu button. A page
  starts with the drawer closed; only the same page drawn again while it is
  open (a busy product's page reloads itself every few seconds) keeps it.
* **Two attributes on `<html>`** carry the states, and the stylesheet reads
  them through two variants: `data-sidebar="collapsed"` (`rail:`) and
  `data-drawer="open"` (`drawer:`). Turbo keeps `<html>` between two pages.
* **Without JavaScript**, 1024 px and wider, the sidebar is there,
  expanded, and the profile opens (it is a `<details>`). Below 1024 px the
  drawer needs JavaScript to open: without it the top bar shows the logo,
  which leads to the dashboard, and the sidebar stays out of sight.
* The frame is built from `header`, `aside`, `nav`, `ul`, `details`,
  `button` and `main`. It holds no `section`, `table`, `dl`, `time` or
  `h1`: those are the page's, and specs select the pages' content by them.

`layouts/admin_login.html.erb` (the sign-in page and the two pages of the
OAuth consent) shows the logo's drawing above one card, and nothing of the
frame.

Three Stimulus controllers belong to it, each importing Stimulus only:
`sidebar` (the drawer and the rail), `flash` (removes a message on
"Dismiss") and `submit` (on `<body>`: a form that writes is sent once and
carries `data-sending` meanwhile; a form that only reads, a filter, is left
alone. A form the browser sends without Turbo is released again after ten
seconds, when the page is shown again or when the tab comes back to the
front, so that an answer that is no new page cannot leave it disabled).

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
   -p 3077`. Not `bin/dev`, which runs the jobs.
3. A sign-in for the pictures: `bin/rails admin:create
   EMAIL=screens@example.test PASSWORD=…` with a random password that is
   written nowhere; the administrator is removed afterwards.
4. Headless Chrome with `--remote-debugging-port` and a profile directory of
   its own.
5. A script in plain Node that speaks the DevTools protocol: it signs in
   through the form and from then on sends GET requests only, and it lets no
   request leave for another host. Per page and size (1440 × 900, 1280 ×
   800, 390 × 844 as a phone) it takes a picture of the window and of the
   whole page, and records whether the page is wider than the window, every
   console message and every violation of the content security policy.
6. The states a spec cannot see: the sidebar expanded and collapsed, the
   drawer closed and open, the primary button at rest, hovered and pressed,
   the keyboard focus on an entry, a notice and an alert.
7. Chrome and the server are stopped, the profile is deleted.

**That a page shows what it showed** is checked without a browser, for a
pull request that changes only how pages look: every view's version on
`main` and on the branch are compared after the value of every `class`
attribute, every `class:` argument and every variable that holds classes is
blanked. The two must be equal.
