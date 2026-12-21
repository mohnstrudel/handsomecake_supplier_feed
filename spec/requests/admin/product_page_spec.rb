require "rails_helper"

# The product page as it is arranged since #77, PR 4 (docs/design/README.md,
# "The product page"): the head of every tab, the work area of the tab
# "Prepared data" with its section "Shop", and the tabs "Supplier data" and
# "History". Its forms are today's (spec/requests/admin/product_forms_spec.rb);
# what is checked here is the arrangement, the words and what may be shown.
RSpec.describe "Admin product page", type: :request do
  include ShopifyHelpers

  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:supplier) { create(:fnc_supplier) }
  let(:admin) { create(:admin_user, password: AdminHelpers::ADMIN_PASSWORD) }
  let(:attributes) do
    {
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6",
      release_date: Date.new(2027, 6, 30), release_date_precision: "day"
    }
  end

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
    sign_in_admin(admin)
  end

  def page = Nokogiri::HTML(response.body)
  def page_text = page.text.squish
  def tab(product) = admin_product_preparation_path(product)
  def listing(**changes) = supplier_listing(**attributes, **changes)
  def cards = page.css(".ai-row > a").map { |card| [ card.at_css(".ai-card-label").text, card.at_css(".ai-card-line").text.squish, card["href"] ] }

  # Every image with its own three addresses, so that each one can be looked for.
  def with_addresses(product)
    product.images.each do |image|
      image.update!(thumbnail_url: "https://cdn.example.com/thumb/#{image.id}.jpg", source_url: "https://cdn.example.com/source/#{image.id}.jpg",
                    original_url: "https://cdn.example.com/original/#{image.id}.jpg")
    end
    product
  end

  def addresses(image) = image.product_image.attributes.values_at("thumbnail_url", "source_url", "original_url")

  describe "the head" do
    it "is the same on all three tabs: one h1 with the name, the state beside it, the meta line, three cards and the tabs" do
      product = listing
      prepared = prepare(product).prepared

      [ tab(product), admin_product_path(product), history_admin_product_path(product) ].each do |path|
        get path

        expect(page.css("main h1").map(&:text)).to eq([ "Messmer" ])
        expect(page.at_css("main h1").parent.css(".pill")).to be_empty
        expect(page.at_css("main h1").parent.at_css(".badge").text).to eq(prepared.state)
        expect(page_text).to include("Elden Ring · Dragon Studio · Key #{prepared.import_key}")
        expect(page.css("main a[href='#{product.source_url}']").map { |link| link.text.squish }).to eq([ "Open supplier" ])
        # Below 640 px the line wraps after nearly every part: its dots are not shown there, so that none ends a line.
        dots = page.at_css("main a[href='#{product.source_url}']").parent.css("span[aria-hidden='true']").select { |span| span.text == "·" }
        expect(dots.size).to be >= 3
        expect(dots.map { |dot| dot["class"].to_s.split }).to all(include("max-sm:hidden"))
        # The written-out address of the listing is gone from the head.
        expect(page.at_css("main h1").ancestors("div").find { |block| block.at_css("nav[aria-label='Product']").nil? && block.parent.at_css("nav[aria-label='Product']") }.text)
          .not_to include(product.source_url)
        expect(cards.map(&:first)).to eq([ "AI review", "Image review", "AI usage" ])
        expect(cards.last.last).to eq("#{history_admin_product_path(product)}#ai-calls")
        expect(page.css("nav[aria-label='Product'] a[aria-current='page']").map { |link| link["href"] }).to eq([ path ])
        expect(page.css("[style]")).to be_empty
        expect(page.css("main script")).to be_empty
      end
    end

    it "names a product by its shop title where no character is named, and a listing nobody prepared by the supplier's title" do
      product = listing
      prepared = prepare(product).prepared
      prepared.update_columns(character: nil)

      get tab(product)
      expect(page.at_css("main h1").text).to eq(prepared.title)
      expect(page.at_css("main h1").parent.at_css(".pill").text).to eq("shop title")

      fresh = listing(studio: "Fresh Studio", external_id: "21789")
      get tab(fresh)
      expect(page.at_css("main h1").text).to eq(fresh.title)
      expect(page.at_css("main h1").parent.at_css(".pill").text).to eq("supplier title")
      expect(page.at_css("main h1").parent.at_css(".badge").text).to eq("not prepared")
      expect(page_text).to include("#{supplier.name} · ID 21789")
      expect(cards.map { |card| card[1] }).to eq([ "Not run.", "Not run.", "No calls." ])
    end

    it "leads the cards to the sections that settle them, also from the other tabs" do
      stub_openai_pipeline("product_analysis" => openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge("concerns" => [ "The base looks unfinished." ]))))
      product = listing
      prepare(product)

      get tab(product)
      expect(cards[0]).to eq([ "AI review", "The base looks unfinished.", "#open-points" ])
      expect(cards[1]).to eq([ "Image review", "2 / 2 approved.", "#images" ])

      get admin_product_path(product)
      expect(cards[0].last).to eq("#{tab(product)}#open-points")
      expect(cards[1].last).to eq("#{tab(product)}#images")
    end

    it "keeps back, previous and next as links, the way back to the list the listing belongs to written by the server" do
      prepared_listing = listing
      prepare(prepared_listing)
      fresh = listing(studio: "Fresh Studio", external_id: "12")

      get tab(prepared_listing)
      context = page.at_css("[data-controller='context']")
      expect(context["data-context-product-value"]).to eq(prepared_listing.id.to_s)
      expect(context.css("a").map { |link| [ link.text.squish, link["href"], link.key?("hidden") ] }).to eq(
        [ [ "Back to products", admin_imports_path, false ], [ "Previous", admin_imports_path, true ], [ "Next", admin_imports_path, true ] ]
      )
      expect(context.css("form")).to be_empty

      get admin_product_path(fresh)
      expect(page.at_css("[data-context-target='back']")["href"]).to eq(admin_products_path)
    end
  end

  describe "the gallery" do
    it "shows approved images only, at their own addresses: no address of another image in a panel, the strip or a large view" do
      stub_openai_pipeline("content_review" => openai_review(1 => "approved", 2 => [ "uncertain", "censored_genitals" ], 3 => [ "excluded", "exposed_genitals" ], 4 => "approved"))
      product = with_addresses(listing(images: 4))
      prepared = prepare(product).prepared
      first, undecided, excluded, fourth = prepared.images.order(:position).to_a

      get tab(product)

      gallery = page.at_css("#images")
      panels = gallery.css("ul > li")
      expect(panels.size).to eq(4)
      expect(panels.map { |panel| panel.at_css("[data-number]").text }).to eq(%w[#1 #4 #2 #3])
      shown = gallery.css("img").map { |image| image["src"] }
      expect(shown - addresses(first) - addresses(fourth)).to be_empty
      [ undecided, excluded ].flat_map { |image| addresses(image) }.each do |address|
        expect(response.body.scan(address).size).to be <= 1
        expect(gallery.css("[src='#{address}']")).to be_empty
      end
      # The one address of another image on the page: "Open at the supplier" of the one waiting for a person.
      expect(gallery.css("a").map { |link| [ link.text.squish, link["href"] ] }).to eq([ [ "Open at the supplier ↗", undecided.product_image.original_url ] ])
      expect(panels[2].at_css(".gallery-quiet").text.squish).to eq("Not shown Open at the supplier ↗")
      expect(panels[3].at_css(".gallery-quiet").text.squish).to eq("Not shown")

      # The panel's picture, the strip's small one, the large view's original; only the first picture loads at once.
      expect(panels[0].at_css("img")["src"]).to eq(first.product_image.source_url)
      expect(gallery.css("[role='tab'] img").map { |image| image["src"] }).to eq([ first.product_image.thumbnail_url, fourth.product_image.thumbnail_url ])
      expect(gallery.css("dialog.lightbox img").map { |image| image["src"] }).to eq([ first.product_image.original_url, fourth.product_image.original_url ])
      expect(gallery.css("img").reject { |image| image["loading"] == "lazy" }).to eq([ panels[0].at_css("img") ])
      expect(gallery.css("[role='tab']").map { |button| button["aria-label"] }).to eq([ "Image 1, approved", "Image 4, approved", "Image 2, manual review", "Image 3, excluded" ])
      expect(gallery.at_css("[role='tablist']")).to be_key("hidden")
      expect(gallery.css("button[data-viewer-target='opener']").size).to eq(2)
    end

    it "has no strip for one image, and says None approved where no image is" do
      stub_openai_pipeline("content_review" => openai_review(1 => [ "uncertain", "censored_genitals" ]))
      product = with_addresses(listing(images: 1))
      prepare(product)

      get tab(product)

      expect(page.css("#images [role='tablist'], #images dialog, #images img")).to be_empty
      expect(page.at_css("#images .badge").text).to eq("None approved")
      expect(page.css("#images ul > li").size).to eq(1)
    end
  end

  describe "the work area" do
    it "writes every product field into the form prepared-form and every variant field into its own form, and nests no form" do
      product = listing
      prepared = prepare(product).prepared

      get tab(product)

      fields = page.css("[name^='prepared[']")
      expect(fields.size).to eq(25)
      expect(fields.map { |field| field["form"] }.uniq).to eq([ "prepared-form" ])
      expect(page.at_css("form#prepared-form").css("input, select, textarea").map { |field| field["name"] }.compact - %w[_method authenticity_token]).to eq([])
      prepared.variants.each do |variant|
        expect(page.css("[name^='variant[']").select { |field| field["form"] == "variant-#{variant.id}" }.size).to eq(6)
      end
      expect(page.css("[name^='variant[']").map { |field| field["form"] }.uniq).to eq(prepared.variants.map { |variant| "variant-#{variant.id}" })
      expect(page.css("form form")).to be_empty
      %w[field-franchise field-character field-studio open-points variants descriptions successors steps images shop-entries].each do |id|
        expect(page.css("##{id}").size).to eq(id == "open-points" ? page.css("#open-points").size : 1), id
      end
      expect(page.css("h2").map { |heading| heading.text.squish }).not_to include("Locked fields", "Decisions")
      expect(page.at_css("#lock-note").text.squish).to eq("A value you change here is locked: no later run and no model overwrites it until you unlock it.")
      expect(page.at_css("#lock-note").ancestors("section").first.at_css("h2").text.squish).to eq("Product details")
    end

    it "opens every variant's fields while an open reason belongs to the variants, and shows the whole SKU and the price in EUR" do
      product = listing(variants: [ { variant_key: "big", name: "Regular", full_price: BigDecimal("1395") }, { variant_key: "small", name: "Deluxe", full_price: BigDecimal("609") } ])
      prepared = prepare(product).prepared

      get tab(product)
      expect(prepared.open_review_reasons.map { |entry| entry["code"] }).to include("shipping_cost_required")
      edits = page.css("#variants tbody details.disclosure > summary").select { |summary| summary.text.squish == "Edit" }.map(&:parent)
      expect(edits.size).to eq(2)
      expect(edits.map { |edit| edit.key?("open") }).to eq([ true, true ])
      prepared.variants.each do |variant|
        line = page.at_css("[form='variant-#{variant.id}']").ancestors("tbody").first.at_css("tr")
        expect(line.css("td")[1].text.squish).to eq(variant.sku || "—")
        expect(line.css("td")[1]["class"]).to include("break-all")
      end
      expect(page.css("#variants tbody tr:first-child td:last-child p").map(&:text)).to all(match(/\A(?:[\d,]+\.\d{2} EUR|—)\z/))

      calm = listing(studio: "Calm Studio")
      calm_prepared = prepare(calm).prepared
      expect(calm_prepared.open_review_reasons.map { |entry| Admin::ImportsHelper::REASON_SECTIONS[entry["code"]] }).not_to include("shop-entries")
      get tab(calm)
      expect(page.css("#variants tbody details.disclosure[open]")).to be_empty
      expect(calm_prepared.variants.sole.sku).to be_present
      expect(page.at_css("#variants tbody td.break-all").text.squish).to eq(calm_prepared.variants.sole.sku)
    end

    it "shows the three descriptions as tabs with their state, German and French by the origin of the translations" do
      product = listing
      prepared = prepare(product).prepared
      prepared.correct("translations" => { "de" => { "heading" => "Messmer", "paragraph" => "Text", "features" => [] }, "fr" => {} })
      prepared.save!

      get tab(product)

      tabs = page.css("#descriptions [role='tab']")
      expect(tabs.map { |button| button.text.squish }).to eq([ "EN English AI-generated", "DE German Locked", "FR French Locked" ])
      # Panels without script, tab panels once tabs_controller.js connects (it names them by their tabs).
      panels = page.css("#descriptions [data-tabs-target~='panel']")
      expect(panels.map { |panel| panel.at_css("h3").text }).to eq(%w[English German French])
      expect(panels.map { |panel| panel.css("[name^='prepared[']").size }).to eq([ 3, 3, 3 ])
      expect(page.css("[role='tabpanel']")).to be_empty
      # One lock for both translations, with its "Unlock" on each of the two panels.
      expect(page.css("#descriptions form[action*='unlock']").map { |form| form["action"] }).to eq([ unlock_admin_product_preparation_path(product, field: "translations") ] * 2)
      expect(panels.drop(1).map { |panel| panel.at_css(".origin").parent.text.squish }).to eq([ "German Locked Unlock", "French Locked Unlock" ])
      expect(page.at_css("#descriptions input[type='submit'][form='prepared-form']")["value"]).to eq("Save & prepare again")
      expect(page.css("#descriptions textarea").map { |area| area.parent["class"] }.uniq).to eq([ "field-grow" ])
    end

    it "writes the save bar with a button per form, hidden until a form is changed" do
      product = listing(variants: [ { variant_key: "big", name: "Regular" }, { variant_key: "small", name: "Deluxe" } ])
      prepared = prepare(product).prepared

      get tab(product)

      bar = page.at_css("[data-changes-target='bar']")
      expect(bar).to be_key("hidden")
      expect(bar.css("button").map { |button| [ button.text.squish, button["form"], button["name"] ] }).to eq(
        [ [ "Save & prepare again", "prepared-form", nil ] ] + prepared.variants.order(:id).map { |variant| [ "Save #{variant.name}", "variant-#{variant.id}", nil ] }
      )
      expect(page.css("form[data-changes-target='form']").map { |form| form["id"] }).to match_array([ "prepared-form", *prepared.variants.map { |variant| "variant-#{variant.id}" } ])
    end

    it "lists what was found in its groups, each concern on its own line, each with the way to the field that settles it" do
      stub_openai_pipeline("product_analysis" => openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge("concerns" => [ "The base looks unfinished.", "Two spears." ]))))
      product = listing(studio: nil)
      prepared = prepare(product).prepared
      prepared.steps.find_by!(name: "copy").update!(status: "failed", attempts: 3, error: { "class" => "Ai::Error", "message" => "boom" })

      get tab(product)

      points = page.at_css("#open-points")
      expect(points.css("h3").map(&:text)).to eq([ "To settle", "AI findings", "Technical errors" ])
      findings = points.css("h3").find { |heading| heading.text == "AI findings" }.next_element
      expect(findings.css("li li").map(&:text)).to eq([ "The base looks unfinished.", "Two spears." ])
      expect(points.css("a").map { |link| [ link.text, link["href"] ] }).to include([ "Enter studio", "#field-studio" ], [ "Read findings", "#open-points" ], [ "See steps", "#steps" ])
    end

    it "offers the menu's forms by the state, and the main action as the page's own button shown a second time" do
      product = listing
      prepared = prepare(product).prepared

      get tab(product)
      menu = page.at_css("details.menu")
      expect(menu.css("form").map { |form| form["action"] }).to eq(
        [ run_admin_product_preparation_path(product), review_admin_product_preparation_path(product, state: "flag"), hold_admin_product_preparation_path(product) ]
      )
      # Both notes are named note and post as they did; each has its own id, and the review's the whole width.
      expect(menu.css("input[name='note']").map { |input| [ input["id"], input["aria-label"] ] }).to eq([ %w[review-note Note\ for\ the\ review], %w[hold-note Reason\ for\ the\ hold] ])
      expect(menu.at_css("#review-note")["class"].split).to include("w-full")
      expect(page.css("[id]").map { |node| node["id"] }.tally.select { |_id, count| count > 1 }).to eq({})

      Imports::Decisions.new(prepared, by: admin.email).pause("Waiting.")
      get tab(product)
      expect(page.at_css("details.menu").css("form").map { |form| form["action"] }).to eq([ hold_admin_product_preparation_path(product, state: "release") ])
      main = page.at_css("button[form='main-action-form']")
      expect(main.text.squish).to eq("Release")
      expect(page.at_css("form#main-action-form")["action"]).to eq(hold_admin_product_preparation_path(product, state: "release"))
      expect(page.at_css("form#main-action-form input[name='_method']")["value"]).to eq("patch")
      # Written last, after the sections, so that a reader looking for the first such form finds the section's.
      expect(page.css("main form").last["id"]).to eq("main-action-form")
    end

    it "makes a fixed number of queries, whatever the number of images and variants" do
      small = listing(images: 1)
      prepare(small)
      large = listing(studio: "Large Studio", images: 6, variants: Array.new(4) { |index| { variant_key: "v#{index}", name: "V#{index}" } })
      prepare(large)

      get tab(small)
      queries = count_queries { get tab(small) }
      expect(count_queries { get tab(large) }).to eq(queries)
    end
  end

  # What holds on every page of the product: one heading, nothing styled or scripted in the markup, no form in a form.
  def expect_a_plain_page
    expect(page.css("main h1").size).to eq(1)
    expect(page.css("[style]")).to be_empty
    expect(page.css("main script")).to be_empty
    expect(page.css("form form")).to be_empty
    expect(page.css("[id]").map { |node| node["id"] }.tally.select { |_id, count| count > 1 }).to eq({})
  end

  describe "the section Shop" do
    let(:configured) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN } }

    # The shop configured and pushes from the admin interface released. Not nested: with_env clears its keys when it ends.
    def released(&block) = with_env(configured.merge("SHOPIFY_ADMIN_PUSH_ENABLED" => "true"), &block)
    def shop_path(product, action) = "/admin/products/#{product.id}/shop/#{action}"
    def confirmation_path(product, preview) = "#{shop_path(product, 'push')}?preview=#{preview.id}"
    def section = page.at_css("#shop")
    def folded(summary) = section.css("details.disclosure").find { |details| details.at_css("summary").text.squish == summary }
    def write_links = section.css("a").select { |link| link["href"].to_s.include?("/shop/push") }

    def ready_listing
      product = listing(variants: [ { full_price: BigDecimal("609.00") } ])
      expect(prepare(product).prepared.state).to eq("ready")
      product
    end

    def read_shop(product, **kind)
      post shop_path(product, "preview"), params: kind
      perform_enqueued_jobs(only: ShopPreviewJob)
      ShopPush.recent.first
    end

    # The places of the section's parts in the page as it was sent.
    def places(*marks) = marks.map { |mark| response.body.index(mark) || raise("#{mark} is not on the page") }

    it "puts the status and the action before what the shop has and before the stock, the latest push in sight and what is older folded" do
      released do
        product = ready_listing
        WritableShop.new(self)
        Shopify::ReferenceSync.call(client: shopify_client)

        # Never read: no write is offered, and nothing is folded but what the dry runs do.
        get tab(product)
        expect(write_links).to be_empty
        expect(section.css("details.disclosure > summary").map { |summary| summary.text.squish }).to eq([ "What the dry runs do" ])
        expect(section.at_css("#stock")).to be_nil
        expect_a_plain_page

        # A dry run a write may rest on: the one link to the page that confirms it, and what it would send, word
        # for word what that page lists.
        preview = read_shop(product)
        expect(Shopify::Overview.new(Imports::Intake.linked(product)).pushable?).to be(true)
        get tab(product)
        expect(write_links.map { |link| [ link.text.squish, link["href"], link["class"] ] }).to eq([ [ "Push into the shop…", confirmation_path(product, preview), "btn btn-primary" ] ])
        expect(places("Push into the shop…", "Read the shop (dry run)", ">Pushes<", "What the shop has")).to eq(places("Push into the shop…", "Read the shop (dry run)", ">Pushes<", "What the shop has").sort)
        would_send = folded("What it would send")
        expect(would_send).not_to be_key("open")
        sent = would_send.at_css("ul").css("> li").map { |step| step.text.squish }
        expect(sent).not_to be_empty
        expect(section.css("[role='alert'], [role='status']")).to be_empty
        expect(folded("Earlier pushes")).to be_nil
        expect_a_plain_page

        get confirmation_path(product, preview)
        heading = page.css("main h3").find { |h3| h3.text.squish == "What the dry run would send" }
        expect(heading.next_element.css("> li").map { |step| step.text.squish }).to eq(sent)
        expect_a_plain_page

        # Written: the write is the latest push, in sight and in no details; the dry run is an earlier one. A
        # write lists nothing it "would send", and offers no further write.
        post shop_path(product, "push"), params: { preview_id: preview.id, shop: ShopifyHelpers::SHOP }
        perform_enqueued_jobs(only: ShopPushJob)
        get tab(product)
        pushes = section.css("h3").find { |h3| h3.text.squish == "Pushes" }.parent
        earlier = folded("Earlier pushes")
        expect(earlier).not_to be_key("open")
        expect(earlier.css("ul > li").map { |row| row.at_css("span.font-semibold").text }).to eq([ "Dry run" ])
        expect(pushes.css("span.font-semibold").reject { |kind| kind.ancestors("details").any? }.map(&:text)).to eq([ "Write" ])
        expect(folded("What it would send")).to be_nil
        expect(write_links).to be_empty
        expect(Shopify::Overview.new(Imports::Intake.linked(product)).pushable?).to be(false)

        # The stock and the discounts belong to the section, after everything of its first card.
        expect(page.css("#stock").map { |stock| stock.ancestors("section").first["id"] }).to eq([ "shop" ])
        expect(page.css("#discounts").map { |discounts| discounts.ancestors.map { |node| node["id"] }.compact.first(2) }).to eq([ %w[stock shop] ])
        marks = places("Read the shop (dry run)", ">Pushes<", "What the shop has", 'id="stock"', ">Purchases<", 'id="discounts"')
        expect(marks).to eq(marks.sort)
        expect(section.css("#stock .card > h3.card-title").map { |title| title.text.squish }).to eq(%w[Stock Purchases Discounts])
        expect(section.css("[role='alert'], [role='status']")).to be_empty
        expect(section.css("img")).to be_empty
        expect_a_plain_page
      end
    end

    it "offers the link to the page that confirms a write only from a dry run a write may rest on, and says why not otherwise" do
      released do
        product = ready_listing
        WritableShop.new(self)
        Shopify::ReferenceSync.call(client: shopify_client)
        preview = read_shop(product)

        get tab(product)
        expect(write_links.size).to eq(1)

        # The same dry run, too old: the refusal in words, and no link.
        travel_to(preview.finished_at + Shopify::Preview::MAX_AGE + 1.minute) do
          overview = Shopify::Overview.new(Imports::Intake.linked(product))
          expect(overview.pushable?).to be(false)
          get tab(product)
          expect(write_links).to be_empty
          expect(section.text.squish).to include("A push, or an activation, is offered from the latest dry run. #{overview.push_refusal}")
        end
      end

      # Not released: the sentence of the release, and no link whatever the dry run says.
      with_env(configured) do
        get tab(Product.last)
        expect(write_links).to be_empty
        expect(section.text.squish).to include(Admin::ShopController::NOT_RELEASED)
      end
    end
  end

  describe "the tab Supplier data" do
    def reading = page.at_css("#reading")
    def run_buttons = reading.css("form").to_h { |form| [ form["action"], form.at_css("button") ] }
    def folded = page.css("main details.disclosure")

    it "keeps the three runs with the reading they act on, each disabled as before, and the review in the head" do
      product = listing
      prepare(product)

      get admin_product_path(product)

      expect(page.css("main h2").first.text.squish).to eq("Supplier reading")
      expect(run_buttons.transform_values { |button| [ button.text.squish, button.key?("disabled") ] }).to eq(
        refetch_admin_product_path(product) => [ "Re-fetch details", false ], reparse_admin_product_path(product) => [ "Re-run parser", true ],
        retry_images_admin_product_path(product) => [ "Retry image extraction", false ]
      )
      expect(run_buttons[reparse_admin_product_path(product)]["title"]).to eq("Parses the stored snapshot again without contacting the supplier. The time of the last reading stays.")
      expect(reading.css("dt").map { |term| term.text.squish }).to eq([ "First discovered", "Last seen in catalog", "Last scraped", "Content last changed" ])
      expect(reading.text.squish).to include('No stored snapshot. "Re-run parser" becomes available after the next fetch.')
      # The review is the tab's main action: in the head, beside the name, and not in the card.
      review = page.css("main form").select { |form| form["action"].start_with?(review_admin_product_path(product)) }
      expect(review.map { |form| form.at_css("button").text.squish }).to eq([ "Mark reviewed" ])
      expect(review.sole.ancestors("section")).to be_empty
      expect(review.sole.parent.parent.at_css("h1")).to be_present
      expect(review.sole.at_css("button")["class"]).to eq("btn btn-primary")
      # The supplier's changes stand on History alone (owner, decision AK).
      expect(page_text).not_to include("Change history")
      expect(reading.css("a").map { |link| [ link.text.squish, link["href"] ] }).to eq([ [ "Changes: see History", history_admin_product_path(product) ] ])
      expect_a_plain_page

      # While a fetch is under way, and with a snapshot.
      product.update!(refetch_requested_at: Time.current, needs_review: false, reviewed_at: Time.current)
      ProductSnapshot.store!(product, Suppliers::ProductSource.new(url: product.source_url, body: "<html></html>", status: 200, auxiliary: {}, fetched_at: Time.current))
      get admin_product_path(product)
      expect(run_buttons.values.map { |button| button.key?("disabled") }).to eq([ true, false, true ])
      expect(reading.text.squish).to include("Stored snapshot: fetched", '"Re-run parser" parses this snapshot again')
      flag = page.css("main form").select { |form| form["action"].start_with?(review_admin_product_path(product)) }.sole
      expect([ flag["action"], flag.at_css("button").text.squish, flag.at_css("button")["class"] ]).to eq([ review_admin_product_path(product, state: "reopen"), "Flag for review", "btn btn-secondary" ])
      expect(flag.ancestors("section")).to be_empty
    end

    it "shows the supplier's gallery at the addresses its rows store and at no other, every small picture with a name, and unverified in words" do
      product = with_addresses(listing(images: 4))
      first, second, third, fourth = product.images.order(:position).to_a
      second.update!(verification_status: "verified")
      third.update!(thumbnail_url: nil, source_url: nil)
      stored = product.images.reload.flat_map { |image| [ image.thumbnail_url, image.source_url, image.original_url ] }.compact

      get admin_product_path(product)

      gallery = page.at_css("[data-controller='gallery']")
      written = gallery.css("*").flat_map { |node| node.attributes.values.map(&:value) }.select { |value| value.include?("://") }
      expect(written).not_to be_empty
      expect(written - stored).to eq([])
      expect(page.css("main img").map { |image| image["src"] } - stored).to eq([])
      # The large picture, its link and its caption; then each small one, with what the script copies from it.
      stage = gallery.at_css(".gallery-stage")
      expect([ stage.at_css("a")["href"], stage.at_css("img")["src"], gallery.at_css("[data-gallery-target='caption']").text ]).to eq([ first.original_url, first.source_url, first.original_url ])
      buttons = gallery.css(".gallery-strip button.gallery-thumb")
      expect(buttons.map { |button| [ button.at_css("img")["src"], button["data-full"], button["data-original"] ] }).to eq(
        [ first, second, third, fourth ].map { |image| [ image.thumbnail_url || image.original_url, image.source_url || image.original_url, image.original_url ] }
      )
      expect(buttons.map { |button| button["data-action"] }.uniq).to eq([ "gallery#select" ])
      expect(buttons.map { |button| button["type"] }.uniq).to eq([ "button" ])
      expect(buttons.map { |button| button.at_css("img")["alt"] }).to eq([ "Image 1", "Image 2", "Image 3", "Image 4" ])
      expect(buttons.map { |button| button.at_css("img")["loading"] }.uniq).to eq([ "lazy" ])
      # A status is text: "unverified" on the picture, where a dot was.
      expect(buttons.map { |button| button.text.squish }).to eq([ "unverified", "", "unverified", "unverified" ])
      expect(gallery.text.squish).to include('1 of 4 originals verified. "Unverified" marks images served from the largest rendition found in the page.')
      expect(gallery.css("form, a[href^='/']")).to be_empty
      expect_a_plain_page
    end

    it "folds the breadcrumbs and categories, the description and the raw data, and keeps the rest in sight" do
      product = listing(description: "A statue of Messmer the Impaler.")
      product.update!(raw_data: {
        "source_values" => {
          "specifications" => { "Studio" => "Dragon Studio" }, "payment_options" => [ "Deposit: 209.00" ], "payment_plan" => [ "Two instalments" ],
          "breadcrumbs" => %w[Home Statues], "categories" => [ "Elden Ring" ], "variant_options" => { "Edition" => %w[Regular Deluxe] }
        },
        "note" => "kept as it was read"
      })
      product.variants.first.update!(raw_data: { "price_candidates" => [ { "source" => "option", "amount" => "609.00" } ] })

      get admin_product_path(product)

      expect(folded.map { |details| details.at_css("summary").text.squish }).to eq(
        [ "all sources", "Breadcrumbs and categories", "Description (text only)", "Raw JSON (products.raw_data)" ]
      )
      expect(folded.select { |details| details.key?("open") }).to be_empty
      expect(folded[1].css("h3, li").map { |node| node.text.squish }).to eq([ "Breadcrumbs", "Home", "Statues", "Categories", "Elden Ring" ])
      expect(folded[2].text.squish).to include("A statue of Messmer the Impaler.")
      expect(folded[3].text.squish).to include("kept as it was read")
      source_values = page.css("main h2").find { |heading| heading.text.squish == "Original source values" }.parent
      in_sight = source_values.css("dt, dd, h3, li").reject { |node| node.ancestors("details").any? }.map { |node| node.text.squish }
      expect(in_sight).to eq([ "Studio", "Dragon Studio", "Payment options", "Deposit: 209.00", "Payment plan text", "Two instalments", "Variant options", "Edition: Regular / Deluxe" ])
      outside = page.at_css("main").dup.tap { |main| main.css("details").each(&:remove) }.text.squish
      expect(outside).not_to include("Statues", "A statue of Messmer the Impaler.", "kept as it was read")
      expect(page.css("main h2").map { |heading| heading.text.squish }).to eq(
        [ "Supplier reading", "Gallery (2 images, supplier order)", "Attributes", "Variants and prices", "Original source values", "Raw extracted data" ]
      )
      expect_a_plain_page
    end

    it "asks the database nothing about the changes, which stand on History alone, and makes the same number of queries whatever was recorded" do
      product = listing
      create_list(:product_change, 2, product: product)
      get admin_product_path(product)
      queries = count_queries { get admin_product_path(product) }
      asked = []
      listener = ->(*, payload) { asked << payload[:sql] if payload[:sql].include?("product_changes") && payload[:name] != "SCHEMA" }

      create_list(:product_change, 5, product: product)
      ActiveSupport::Notifications.subscribed(listener, "sql.active_record") do
        expect(count_queries { get admin_product_path(product) }).to eq(queries)
      end
      expect(asked).to eq([])
      expect(page_text).not_to include("price change")

      ActiveSupport::Notifications.subscribed(listener, "sql.active_record") { get history_admin_product_path(product) }
      expect(asked.size).to eq(1)
    end
  end

  describe "the tab History" do
    let(:noon) { Time.utc(2026, 12, 1, 12, 0, 0) }

    def timeline = page.css("main h2").find { |heading| heading.text.squish == "Timeline" }.parent
    def entries = timeline.css("li[data-kind]")
    def kinds = entries.map { |entry| entry["data-kind"] }
    def times = entries.map { |entry| Time.iso8601(entry.at_css("time")["datetime"]) }
    def folded(summary) = page.css("main details.disclosure").find { |details| details.at_css("summary").text.squish == summary }

    # A prepared product whose steps finished at times of the example's choosing: none, until it says so.
    def prepared_listing
      product = listing
      prepared = prepare(product).prepared
      prepared.steps.update_all(finished_at: nil)
      [ product, prepared ]
    end

    def finish(prepared, name, at) = prepared.steps.find_by!(name: name).update_columns(finished_at: at)
    def decide(prepared, at, action: "pause", details: { "note" => "Waiting." }) = prepared.decisions.create!(action: action, decided_by: admin.email, details: details, created_at: at)

    it "lists a change, a decision and a step by their times, newest first, whatever their kind, each with its time, who and what came of it" do
      product, prepared = prepared_listing
      create(:product_change, product: product, detected_at: noon + 2.hours)
      create(:product_change, product: product, change_type: "availability_change", field_name: "availability",
                              previous_value: { "value" => "preorder" }, new_value: { "value" => "in_stock" }, detected_at: noon - 1.hour)
      decide(prepared, noon + 1.hour)
      decide(prepared, noon + 4.hours, action: "image_decision", details: { "decision" => "excluded" })
      finish(prepared, "eligibility", noon)
      finish(prepared, "copy", noon + 3.hours)
      prepared.steps.find_by!(name: "copy").update_columns(status: "failed", error: { "class" => "Ai::Error", "message" => "boom" })

      get history_admin_product_path(product)

      expect(kinds).to eq(%w[decision preparation supplier decision preparation supplier])
      expect(times).to eq([ 4, 3, 2, 1, 0, -1 ].map { |hours| noon + hours.hours })
      expect(entries.map { |entry| entry.at_css("[data-part='who']").text.squish }).to eq(
        [ admin.email, "Preparation", supplier.name, admin.email, "Preparation", supplier.name ]
      )
      expect(entries.map { |entry| entry.at_css("[data-part='result']").text.squish }).to eq(
        [ "decision: excluded", "copy failed", %("300.00" → "320.00"), "note: Waiting.", "eligibility succeeded", %("preorder" → "in_stock") ]
      )
      # The badge first and then what followed it before: the field's name, the person.
      expect(entries[0].text.squish).to include("image decision #{admin.email}")
      expect(entries[2].text.squish).to include("price change variants.default.full_price")
      expect(entries[1].css("p.text-error-ink").map { |error| error.text.squish }).to eq([ "copy: Ai::Error: boom" ])
      expect(timeline.at_css("ol")).to be_present
      expect(timeline.text.squish).not_to include("No changes recorded.", "Nobody has decided", "has not been prepared")
      expect_a_plain_page
    end

    it "makes one entry of steps that finished one after another, two where a decision stands between them, and none of a step that never finished" do
      product, prepared = prepared_listing
      finish(prepared, "eligibility", noon)
      finish(prepared, "image_review", noon + 20.seconds)

      get history_admin_product_path(product)
      expect(kinds).to eq(%w[preparation])
      expect(times).to eq([ noon + 20.seconds ])
      expect(entries.sole.at_css("[data-part='result']").text.squish).to eq("eligibility succeeded · image review succeeded")
      # The steps that never finished are in the folded table, and in no entry.
      expect(timeline.text.squish).not_to include("translation")
      expect(folded("Preparation steps").text.squish).to include("translation succeeded")

      decide(prepared, noon + 10.seconds)
      get history_admin_product_path(product)
      expect(kinds).to eq(%w[preparation decision preparation])
      expect(entries.map { |entry| entry.at_css("[data-part='result']").text.squish }).to eq([ "image review succeeded", "note: Waiting.", "eligibility succeeded" ])
    end

    it "keeps the first thirty entries in sight and the older ones folded, in the same order" do
      product, prepared = prepared_listing
      32.times { |index| decide(prepared, noon + index.minutes, details: { "note" => "Entry #{index}" }) }

      get history_admin_product_path(product)

      older = folded("Older entries")
      expect(older).not_to be_key("open")
      expect(entries.size).to eq(32)
      expect(entries.select { |entry| entry.ancestors("details").any? }.map { |entry| entry.at_css("[data-part='result']").text.squish }).to eq([ "note: Entry 1", "note: Entry 0" ])
      expect(times).to eq(times.sort.reverse)
    end

    it "shows the model work open where the card leads, as ai_requests stores it, and the two tables of the preparation folded" do
      stub_openai_pipeline(
        "content_review" => openai_review(1 => "approved", 2 => [ "uncertain", "censored_genitals", "Hard to say." ]),
        "product_analysis" => openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge("concerns" => [ "The base looks unfinished." ])))
      )
      product = listing
      prepare(product)

      get history_admin_product_path(product)

      calls = page.at_css("#ai-calls")
      expect(page.css("#ai-calls").size).to eq(1)
      expect(calls.ancestors("details")).to be_empty
      expect(calls.css("details")).to be_empty
      expect(calls["class"].split).to include("scroll-mt-4")
      expect(calls.at_css("h2").text.squish).to start_with("Model work (#{AiRequest.where(product_id: product.id).paid.count} paid calls, 0 from the cache,")
      expect(calls.css("thead th").map { |cell| cell.text.squish }).to eq(%w[Time Question Model Status Input Cached Output Cost])
      rows = calls.css("tbody tr")
      expect(rows.size).to eq(AiRequest.where(product_id: product.id).count)
      expect(rows.map { |row| row.css("td").size }.uniq).to eq([ 8 ])
      # No prompt and no answer: the analysis' concern is on the head's card, and not in this table.
      expect(page_text).to include("The base looks unfinished.")
      expect(calls.text).not_to include("The base looks unfinished.", "Hard to say.", Ai::Prompts::ProductAnalysis::INSTRUCTIONS.first(40))

      details = page.css("main h2").find { |heading| heading.text.squish == "Details of the preparation" }.parent
      expect(details.css("details.disclosure > summary").map { |summary| summary.text.squish }).to eq([ "Preparation steps", "Content review of the images" ])
      expect(details.css("details[open]")).to be_empty
      expect(page.css("main table").reject { |table| table.ancestors("details").any? }.map { |table| table.ancestors("section").first["id"] }).to eq([ "ai-calls" ])
      expect(details.css("table").map { |table| table.css("thead th").size }).to eq([ 6, 7 ])
      expect(folded("Content review of the images").text.squish).to include("censored genitals – Hard to say.")
      expect(page.css("main img")).to be_empty
      expect_a_plain_page
    end

    it "shows a listing nobody prepared in two short cards, with no table" do
      product = listing

      get history_admin_product_path(product)

      expect(page.css("main h2").map { |heading| heading.text.squish.sub(/ \(.*/, "") }).to eq([ "Timeline", "Model work" ])
      expect(page.css("main table, main details")).to be_empty
      expect(entries).to be_empty
      expect(timeline.css("li").map { |line| line.text.squish }).to eq(
        [ "No changes recorded.", "Nobody has decided anything about this product.", "The product has not been prepared yet." ]
      )
      expect(page.at_css("#ai-calls").text.squish).to include("No model has been asked about this product.")
      expect_a_plain_page
    end

    it "makes the same number of queries whatever the number of entries" do
      product, prepared = prepared_listing
      get history_admin_product_path(product)
      queries = count_queries { get history_admin_product_path(product) }

      6.times do |index|
        create(:product_change, product: product, detected_at: noon + index.hours)
        decide(prepared, noon + index.hours + 1.minute)
      end
      prepared.steps.each_with_index { |step, index| step.update_columns(finished_at: noon + index.hours + 2.minutes) }

      expect(count_queries { get history_admin_product_path(product) }).to eq(queries)
      expect(entries.size).to be > 12
    end
  end
end
