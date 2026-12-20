require "rails_helper"

# The product page as it is arranged since #77, PR 4a (docs/design/README.md,
# "The product page"): the head of every tab, and the work area of the tab
# "Prepared data". Its forms are today's (spec/requests/admin/product_forms_spec.rb);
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
end
