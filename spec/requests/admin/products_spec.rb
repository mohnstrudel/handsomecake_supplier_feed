require "rails_helper"

RSpec.describe "Admin products", type: :request do
  # The application runs jobs on the in-process :async adapter; in specs they are only recorded.
  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:fnc) { create(:fnc_supplier) }
  let(:t0) { Time.utc(2026, 11, 20, 12, 0, 0) }
  let(:now) { t0 + 6.hours }
  let(:messmer_url) { "https://www.fanaticanimestore.com/pre-order-singularity-studio-messmer-with-led/" }

  around { |example| travel_to(now) { example.run } }

  before { sign_in_admin }

  def page = Nokogiri::HTML(response.body)
  def page_text = page.text.squish
  def listed_titles = page.css("table tbody tr td:nth-child(2) > a").map { |link| link.text.strip }
  def alert_text = page.at_css("[role='alert']")&.text&.strip
  def notice_text = page.at_css("[role='status']")&.text&.strip

  def expect_no_supplier_request
    expect(a_request(:any, /.*/)).not_to have_been_made
  end

  # The attributes of the product row that differ from an earlier state, as { name => [ before, after ] }.
  def changed_attributes(product, before_attributes)
    after_attributes = product.reload.attributes.except("updated_at")
    after_attributes.filter_map { |name, value| [ name, [ before_attributes[name], value ] ] unless before_attributes[name] == value }.to_h
  end

  # A published product as the FNC adapter stores it: variants, images, a warning, source values and a change history.
  def create_messmer
    product = create(
      :product, :published,
      supplier: fnc, external_id: "21577", source_url: messmer_url,
      original_title: "Alpha Messmer Statue", studio: "Singularity Studio", character: "Messmer", franchise: "Elden Ring",
      product_type: "Statue", scale: "1:4", material: "Resin, PU", availability: "preorder",
      release_date: Date.new(2027, 9, 30), release_date_raw: "Q3 2027", release_date_precision: "quarter", edition_size: 288,
      dimensions: { "height" => 68, "width" => 59, "depth" => 42, "unit" => "cm", "raw" => "H68 W59 D42CM" },
      packaging_dimensions: { "unlabeled" => [ 80, 70, 50 ], "unit" => "cm", "raw" => "80 x 70 x 50 cm" },
      features: [ "LED" ], description: "A statue of Messmer the Impaler.\nSecond paragraph.",
      currency: "USD", min_full_price: BigDecimal("609"), max_full_price: BigDecimal("689.5"),
      thumbnail_url: "https://cdn11.bigcommerce.com/s-x/images/stencil/100x100/products/21577/1/front.jpg?c=2",
      extraction_warnings: [
        { "code" => "full_price_unknown", "message" => "No full price could be confirmed for variant EX", "field" => "variants.ex.full_price", "severity" => "review" },
        { "code" => "image_unverified", "message" => "One original image could not be verified", "severity" => "info" }
      ],
      needs_review: true,
      raw_data: {
        "source_values" => {
          "specifications" => { "Studio" => "Singularity Studio", "Scale" => "1/4", "Size" => "H68 W59 D42CM" },
          "listed_price" => "$209.00", "payment_options" => [ "Deposit", "Full Payment" ], "payment_plan" => "Deposit 209USD, balance 400USD",
          "breadcrumbs" => [ "Home", "Elden Ring" ], "categories" => [ "Elden Ring" ], "variant_options" => { "Version" => %w[Standard Deluxe EX] },
          "title_tag" => "Pre-order", "structured_availability" => "https://schema.org/PreOrder"
        },
        "page" => { "product_id" => "21577" }
      },
      first_seen_at: t0 - 3.days, last_seen_at: t0, published_at: t0 - 3.days, content_changed_at: t0 - 1.day, last_scraped_at: t0
    )
    standard = create(
      :product_variant,
      product: product, variant_key: "standard", external_id: "501", name: "Standard", options: { "Version" => "Standard" }, scale: "1:4",
      full_price: BigDecimal("609"), deposit_price: BigDecimal("209"), remaining_balance: BigDecimal("400"),
      installment_plan: [ { "label" => "Deposit", "amount" => "209.00" }, { "label" => "Balance", "amount" => "400.00" } ],
      availability: "preorder", position: 0, dimensions: { "height" => 68, "unit" => "cm" },
      raw_data: { "price_candidates" => { "storefront_option_price" => "609.00", "specification_field" => "609USD" } }
    )
    create(:product_variant, product: product, variant_key: "deluxe", name: "Deluxe", full_price: BigDecimal("689.5"), deposit_price: BigDecimal("259"),
                             remaining_balance: BigDecimal("430.5"), price_source: "specification_field", position: 1)
    create(:product_variant, product: product, variant_key: "ex", name: "EX", full_price: nil, deposit_price: nil, remaining_balance: nil,
                             currency: nil, price_source: nil, position: 2)
    front = create(
      :product_image,
      product: product, image_key: "front", position: 0, primary: true, alt_text: "Front view",
      original_url: "https://cdn11.bigcommerce.com/s-x/images/stencil/original/products/21577/1/front.jpg?c=2",
      source_url: "https://cdn11.bigcommerce.com/s-x/images/stencil/1280x1280/products/21577/1/front.jpg?c=2",
      thumbnail_url: "https://cdn11.bigcommerce.com/s-x/images/stencil/100x100/products/21577/1/front.jpg?c=2",
      url_origin: "derived_verified", verification_status: "verified", content_type: "image/jpeg", byte_size: 123_456, last_verified_at: t0
    )
    create(:product_image, product: product, image_key: "back", position: 1,
                           original_url: "https://cdn11.bigcommerce.com/s-x/images/stencil/original/products/21577/2/back.jpg?c=2")
    ProductVariantImage.create!(product_variant: standard, product_image: front)
    run = create(:sync_run, supplier: fnc, started_at: t0 - 1.day, finished_at: t0 - 1.day + 5.minutes)
    create(:product_change, product: product, change_type: "created", field_name: nil, previous_value: nil,
                            new_value: { "variants" => 3, "images" => 2 }, detected_at: t0 - 3.days)
    create(:product_change, product: product, sync_run: run, detected_at: t0 - 1.day)
    product
  end

  def create_pending(**attributes)
    create(:product, supplier: fnc, external_id: nil, original_title: nil, source_url: "https://www.fanaticanimestore.com/delta-pending-import/",
                     first_seen_at: t0, last_seen_at: t0, refetch_requested_at: t0, **attributes)
  end

  def create_failed(**attributes)
    create(:product, :failed, supplier: fnc, external_id: "21700", original_title: "Echo Failed Fetch", first_seen_at: t0 - 2.days, last_seen_at: t0,
                              needs_review: true, last_error: { "class" => "Http::StatusError", "message" => "HTTP 503 from supplier", "at" => "2026-11-20T09:00:00Z", "status" => 503 },
                              **attributes)
  end

  describe "GET /admin/products" do
    # Five products: A (complete, rich), B (complete, no images), C (delisted, unknown price), D (pending), E (failed).
    let!(:alpha) { create_messmer }
    let!(:bravo) do
      create(:product, :published, supplier: fnc, external_id: "21624", original_title: "Bravo Naruto Figure", studio: "Rocket Toys", character: "Naruto Uzumaki",
                                   franchise: "Naruto", availability: "in_stock", min_full_price: BigDecimal("129"), max_full_price: BigDecimal("129"),
                                   first_seen_at: t0 - 1.day, last_seen_at: t0, published_at: t0 - 1.day)
           .tap { |product| create(:product_variant, product: product, full_price: BigDecimal("129")) }
    end
    let!(:charlie) do
      create(:product, :published, supplier: fnc, external_id: "20001", original_title: "Charlie Delisted Bust", studio: "Old Studio", franchise: "Bleach",
                                   availability: "discontinued", min_full_price: nil, max_full_price: nil, delisted_at: t0 - 1.day,
                                   first_seen_at: t0 - 10.days, last_seen_at: t0 - 5.days, published_at: t0 - 10.days)
           .tap do |product|
             create(:product_variant, product: product, full_price: nil, deposit_price: BigDecimal("50"))
             create(:product_image, product: product)
           end
    end
    let!(:delta) { create_pending(original_title: "Delta Pending Import") }
    let!(:echo) { create_failed }

    it "lists every known product, newest discovery first" do
      get "/admin/products"

      expect(response).to have_http_status(:ok)
      expect(listed_titles).to eq([ "Delta Pending Import", "Bravo Naruto Figure", "Echo Failed Fetch", "Alpha Messmer Statue", "Charlie Delisted Bust" ])
      expect(page_text).to include("5 results")
    end

    # Seven cells (#77, PR 3; the shop right after the product: #171): the picture, the product with studio, franchise,
    # supplier ID and supplier, the shop, what needs attention, the full price, the supplier's word with the counts, and the
    # time. The eighth is the card's action, which the table does not show. An extraction is named only where something is
    # missing, among what needs attention.
    it "shows the key facts of each product" do
      get "/admin/products"
      rows = page.css("table tbody tr").to_h { |row| [ row.at_css("td:nth-child(2) > a").text.strip, row.css("td").to_h { |cell| [ cell["data-cell"], cell.text.squish ] } ] }

      expect(page.css("table thead th").map { |heading| heading["data-cell"] }).to eq(%w[picture product shop attention price state time])
      expect(rows["Alpha Messmer Statue"]).to eq(
        "picture" => "", "product" => "Alpha Messmer Statue Singularity Studio · Elden Ring #21577 · fnc", "attention" => "needs review full price unknown",
        "price" => "609.00 – 689.50 USD", "state" => "Preorder 3 variants · 2 images", "shop" => "Not prepared Not in the shop: not prepared yet",
        "time" => "no date found 2026-11-17 12:00 UTC", "action" => "Open Alpha Messmer Statue"
      )
      expect(rows["Bravo Naruto Figure"]).to include("price" => "129.00 USD", "state" => "In stock 1 variant · 0 images", "attention" => "no images")
      expect(rows["Charlie Delisted Bust"]).to include("product" => "Charlie Delisted Bust Old Studio · Bleach #20001 · fnc", "attention" => "delisted full price unknown",
                                                       "price" => "unknown", "state" => "Discontinued 1 variant · 1 image")
      expect(rows["Delta Pending Import"]).to include("product" => "Delta Pending Import fnc", "attention" => "details not read yet", "price" => "—", "state" => "Unknown 0 variants · 0 images")
      expect(rows["Echo Failed Fetch"]).to include("product" => "Echo Failed Fetch #21700 · fnc", "attention" => "extraction failed needs review", "state" => "Unknown 0 variants · 0 images")
      expect(page.css("table tbody td[data-cell='price'] span.text-error-ink").map(&:text)).to eq([ "unknown" ])
      # The dash of nothing to attend to stands in the table's column only: a block and a card leave the cell out.
      attention = page.css("table tbody tr").to_h { |row| [ row.at_css("td:nth-child(2) > a").text.strip, row.at_css("td[data-cell='attention']")["class"].split ] }
      create(:product, :published, supplier: fnc, original_title: "Quiet Statue", min_full_price: 300, max_full_price: 300).then do |product|
        create(:product_image, product: product)
        create(:product_variant, product: product, full_price: 300)
      end
      get "/admin/products"
      quiet = page.css("table tbody tr").find { |row| row.text.include?("Quiet Statue") }.at_css("td[data-cell='attention']")
      expect([ quiet.text.squish, *quiet["class"].split ]).to include("—", "cards:hidden", "@max-[61rem]/product-list:hidden")
      expect(attention["Echo Failed Fetch"]).not_to include("cards:hidden", "@max-[61rem]/product-list:hidden")
    end

    it "is one table in one markup, with its roles written out for the layouts the stylesheet gives it" do
      get "/admin/products"
      table = page.at_css("table.product-list")

      expect(table.ancestors(".product-list-frame")).to be_present
      expect(table["role"]).to eq("table")
      expect(table.css("thead, tbody").map { |group| group["role"] }).to eq(%w[rowgroup rowgroup])
      expect(table.css("tr").map { |row| row["role"] }.uniq).to eq([ "row" ])
      expect(table.css("th").map { |heading| heading["role"] }.uniq).to eq([ "columnheader" ])
      expect(table.css("td").map { |cell| cell["role"] }.uniq).to eq([ "cell" ])
      expect(table.css("tbody tr").map { |row| row.css("td").map { |cell| cell["data-cell"] } }.uniq).to eq([ %w[picture product shop attention price state time action] ])
      # The card's action is out of the table and the blocks; the grid shows it.
      expect(table.css("td[data-cell='action']").map { |cell| css_classes(cell) }.uniq).to eq([ %w[hidden cards:block cards:mt-auto] ])
      expect(table.css("td[data-cell='time']").map { |cell| css_classes(cell) }).to all(include("cards:hidden"))
      # A card says where its product stands in the shop, as the row does (#171).
      expect(table.css("td[data-cell='shop']").flat_map { |cell| css_classes(cell) }).not_to include("cards:hidden", "hidden")
    end

    it "links each row to the product page" do
      get "/admin/products"

      expect(page.css("table tbody tr td:nth-child(2) > a").map { |link| link["href"] }).to eq(
        [ delta, bravo, echo, alpha, charlie ].map { |product| "/admin/products/#{product.id}" }
      )
    end

    # Owner, decision AC (#77, PR 4): a prepared listing opens on the tab of its page that has its work.
    it "links a prepared listing to its tab Prepared data, the others to Supplier data, and keeps the list for back, previous and next" do
      create(:prepared_product, supplier_product: bravo)

      get "/admin/products"

      links = page.css("table tbody tr td:nth-child(2) > a")
      expect(links.map { |link| link["href"] }).to eq(
        [ "/admin/products/#{delta.id}", "/admin/products/#{bravo.id}/preparation", "/admin/products/#{echo.id}", "/admin/products/#{alpha.id}", "/admin/products/#{charlie.id}" ]
      )
      expect(links.map { |link| link["data-context-target"] }.uniq).to eq([ "link" ])
      frame = page.at_css("turbo-frame#products")
      expect([ frame["data-controller"], frame["data-action"] ]).to eq([ "context", "click->context#follow" ])
    end

    it "shows each product's image at the overview size with its larger preview, and the placeholder where there is none" do
      get "/admin/products"
      images = page.css("table tbody tr").to_h { |row| [ row.at_css("td:nth-child(2) > a").text.strip, row.at_css("td:nth-child(1)") ] }

      expect(images["Alpha Messmer Statue"].at_css("a[href='/admin/products/#{alpha.id}'][tabindex='-1']")).to be_present
      expect_thumbnail(images["Alpha Messmer Statue"], alpha.thumbnail_url)
      [ "Bravo Naruto Figure", "Charlie Delisted Bust", "Delta Pending Import", "Echo Failed Fetch" ].each { |title| expect_placeholder(images[title]) }
      expect(page.at_css("table thead th:nth-child(1)")["data-cell"]).to eq("picture")
      expect(page.at_css("table thead th:nth-child(1) .sr-only").text).to eq("Picture")
    end

    # The grid enlarges a picture to the card's width (#77, PR 3). A listing whose prepared product the import excluded
    # keeps its small picture in the list, as on main, and the grid shows the placeholder, as in Shop import: nothing
    # shows a product excluded for its content large (AGENTS.md). Read with the shop's link, in the same query.
    it "keeps the picture of a listing the import excluded small: the grid shows the placeholder, with no further query" do
      queries = count_queries { get "/admin/products" }
      listing = lambda do |title, number|
        create(:product, :published, supplier: fnc, original_title: title, first_seen_at: t0, last_seen_at: t0,
                                     thumbnail_url: "https://cdn11.bigcommerce.com/s-x/images/stencil/100x100/products/2170#{number}/1/front.jpg?c=2")
      end
      excluded = listing.call("Explicit Listing", 1).tap { |product| create(:prepared_product, supplier_product: product, state: "excluded") }
      ruled_out = listing.call("Ruled Out Listing", 2).tap { |product| create(:prepared_product, supplier_product: product, state: "review", hold: "excluded") }
      paused = listing.call("Paused Listing", 3).tap { |product| create(:prepared_product, supplier_product: product, state: "review", hold: "paused") }

      expect(count_queries { get "/admin/products" }).to eq(queries)
      images = page.css("table tbody tr").to_h { |row| [ row.at_css("td:nth-child(2) > a").text.strip, row.at_css("td[data-cell='picture']") ] }

      { "Explicit Listing" => excluded, "Ruled Out Listing" => ruled_out }.each do |title, product|
        cell = images.fetch(title)
        holder = cell.at_css("[data-controller='preview']")
        expect(css_classes(holder)).to eq(%w[thumb cards:hidden])
        expect(holder.css("img").map { |image| image["src"] }).to eq([ product.thumbnail_url, product.thumbnail_url ])
        expect(css_classes(cell.at_css("span.thumb-empty"))).to eq(%w[thumb thumb-empty hidden cards:block])
        # What the grid displays: the cell without what `cards:hidden` takes out of it.
        in_grid = cell.dup
        in_grid.css("[class~='cards:hidden']").each(&:remove)
        expect(in_grid.css("img")).to be_empty
        expect(in_grid.to_html).not_to include(product.thumbnail_url)
        expect(in_grid.at_css("[data-controller='preview']")).to be_nil
      end
      # A listing whose prepared product is only paused, and one not prepared, keep their picture in both layouts.
      { "Paused Listing" => paused, "Alpha Messmer Statue" => alpha }.each do |title, product|
        expect_thumbnail(images.fetch(title), product.thumbnail_url)
        expect(images.fetch(title).at_css(".thumb-empty, [class~='cards:hidden']")).to be_nil
      end
    end

    it "shows the source URL as the title of a product that has none yet" do
      delta.update!(original_title: nil)

      get "/admin/products"

      expect(listed_titles.first).to eq("https://www.fanaticanimestore.com/delta-pending-import/")
    end

    describe "search" do
      it "finds products by title, studio, character and franchise" do
        { "messmer" => "Alpha Messmer Statue", "ROCKET" => "Bravo Naruto Figure", "uzumaki" => "Bravo Naruto Figure", "bleach" => "Charlie Delisted Bust" }.each do |term, title|
          get "/admin/products", params: { q: term }

          expect(response).to have_http_status(:ok)
          expect(listed_titles).to eq([ title ]), "q=#{term} listed #{listed_titles}"
        end
      end

      it "finds a product by its exact supplier id" do
        get "/admin/products", params: { q: "21577" }

        expect(listed_titles).to eq([ "Alpha Messmer Statue" ])
      end

      it "shows an empty state when nothing matches" do
        get "/admin/products", params: { q: "gundam" }

        expect(response).to have_http_status(:ok)
        expect(listed_titles).to eq([])
        expect(page_text).to include("No products match these filters.")
        expect(page_text).to include("0 results")
        # Its own way back: "Clear all" in the empty card, beside the one under the chips, both leaving the frame.
        empty = page.css("turbo-frame#products .card").find { |card| card.text.include?("No products match these filters.") }
        expect(empty.css("a").map { |link| [ link.text, link["href"], link["data-turbo-frame"] ] }).to eq([ [ "Clear all", "/admin/products", "_top" ] ])
      end

      it "treats wildcards and quotes as plain text" do
        [ "%", "_", "' OR 1=1 --", "\\", "%' ; DROP TABLE products; --" ].each do |term|
          get "/admin/products", params: { q: term }

          expect(response).to have_http_status(:ok)
          expect(listed_titles).to eq([]), "q=#{term.inspect} listed #{listed_titles}"
        end
        expect(Product.count).to eq(5)
      end

      it "escapes the search term when it is shown again" do
        get "/admin/products", params: { q: %("><script>alert(1)</script>) }

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("<script>alert(1)</script>")
        expect(page.at_css("input[name='q']")["value"]).to eq(%("><script>alert(1)</script>))
      end
    end

    describe "filters" do
      it "filters by extraction status" do
        { "pending" => [ "Delta Pending Import" ], "failed" => [ "Echo Failed Fetch" ],
          "complete" => [ "Bravo Naruto Figure", "Alpha Messmer Statue", "Charlie Delisted Bust" ], "partial" => [] }.each do |status, titles|
          get "/admin/products", params: { status: status }

          expect(response).to have_http_status(:ok)
          expect(listed_titles).to eq(titles), "status=#{status} listed #{listed_titles}"
        end
      end

      it "filters by availability" do
        get "/admin/products", params: { availability: "in_stock" }
        expect(listed_titles).to eq([ "Bravo Naruto Figure" ])

        get "/admin/products", params: { availability: "unknown" }
        expect(listed_titles).to eq([ "Delta Pending Import", "Echo Failed Fetch" ])
      end

      it "filters by supplier" do
        other = create(:supplier, slug: "other", name: "Other Supplier")
        create(:product, :published, supplier: other, original_title: "Foxtrot Other Statue", first_seen_at: t0 - 5.hours, last_seen_at: t0)

        get "/admin/products", params: { supplier: "other" }
        expect(listed_titles).to eq([ "Foxtrot Other Statue" ])

        get "/admin/products", params: { supplier: "fnc" }
        expect(listed_titles.size).to eq(5)
        expect(listed_titles).not_to include("Foxtrot Other Statue")

        get "/admin/products", params: { supplier: "unknown-supplier" }
        expect(response).to have_http_status(:ok)
        expect(listed_titles).to eq([])
      end

      it "filters by a part of the studio or franchise name" do
        get "/admin/products", params: { studio: "rocket" }
        expect(listed_titles).to eq([ "Bravo Naruto Figure" ])

        get "/admin/products", params: { franchise: "ELDEN" }
        expect(listed_titles).to eq([ "Alpha Messmer Statue" ])

        get "/admin/products", params: { studio: "%" }
        expect(listed_titles).to eq([])
      end

      it "filters by discovery date" do
        get "/admin/products", params: { days: "today" }
        expect(listed_titles).to eq([ "Delta Pending Import" ])

        get "/admin/products", params: { days: "7" }
        expect(listed_titles).to eq([ "Delta Pending Import", "Bravo Naruto Figure", "Echo Failed Fetch", "Alpha Messmer Statue" ])

        get "/admin/products", params: { days: "30" }
        expect(listed_titles.size).to eq(5)
      end

      it "filters by attention flag" do
        { "needs_review" => [ "Echo Failed Fetch", "Alpha Messmer Statue" ], "missing_images" => [ "Bravo Naruto Figure" ],
          "unknown_price" => [ "Alpha Messmer Statue", "Charlie Delisted Bust" ], "delisted" => [ "Charlie Delisted Bust" ] }.each do |flag, titles|
          get "/admin/products", params: { flag: flag }

          expect(response).to have_http_status(:ok)
          expect(listed_titles).to eq(titles), "flag=#{flag} listed #{listed_titles}"
        end

        # #114: the address the daily report links to.
        Product.find_by!(original_title: "Bravo Naruto Figure").then { |product| product.update_columns(first_picture_at: product.first_seen_at - 8.days) }
        get "/admin/products", params: { flag: "old_at_first_sight", sort: "first_seen" }
        expect(listed_titles).to eq([ "Bravo Naruto Figure" ])
        expect(page.at_css("#flag-filter").text.squish).to eq("Remove filter Attention: Older when first seen")
      end

      it "combines filters" do
        get "/admin/products", params: { status: "complete", flag: "needs_review", q: "statue", studio: "singularity", availability: "preorder", supplier: "fnc", days: "7" }

        expect(listed_titles).to eq([ "Alpha Messmer Statue" ])
      end

      it "ignores filter values it does not know" do
        get "/admin/products", params: { status: "exploded", availability: "sometimes", flag: "everything", days: "soon", page: "abc" }

        expect(response).to have_http_status(:ok)
        expect(listed_titles.size).to eq(5)
      end

      it "does not fail on nested or repeated search, status, sort and flag parameters" do
        get "/admin/products?q[]=a&status[]=pending&availability[]=preorder&supplier[]=fnc&sort[]=title&direction[]=asc&flag[x]=y"

        expect(response).to have_http_status(:ok)
      end

      it "does not fail on nested or repeated page, days, studio and franchise parameters" do
        %w[page[]=2 days[]=7 studio[]=rocket franchise[]=naruto page[x]=2].each do |parameter|
          get "/admin/products?#{parameter}"

          expect(response).to have_http_status(:ok), "?#{parameter} answered #{response.status}"
        end
      end
    end

    describe "sorting" do
      it "sorts by every offered column in both directions" do
        Admin::ProductsController::SORTS.each_key do |sort|
          %w[asc desc].each do |direction|
            get "/admin/products", params: { sort: sort, direction: direction }

            expect(response).to have_http_status(:ok), "sort=#{sort} direction=#{direction} answered #{response.status}"
            expect(listed_titles.size).to eq(5)
          end
        end
      end

      it "sorts by title" do
        get "/admin/products", params: { sort: "title", direction: "asc" }
        expect(listed_titles).to eq([ "Alpha Messmer Statue", "Bravo Naruto Figure", "Charlie Delisted Bust", "Delta Pending Import", "Echo Failed Fetch" ])

        get "/admin/products", params: { sort: "title", direction: "desc" }
        expect(listed_titles).to eq([ "Echo Failed Fetch", "Delta Pending Import", "Charlie Delisted Bust", "Bravo Naruto Figure", "Alpha Messmer Statue" ])
      end

      it "sorts by full price and keeps unknown prices last in both directions" do
        get "/admin/products", params: { sort: "price", direction: "asc" }
        expect(listed_titles).to eq([ "Bravo Naruto Figure", "Alpha Messmer Statue", "Echo Failed Fetch", "Delta Pending Import", "Charlie Delisted Bust" ])

        get "/admin/products", params: { sort: "price", direction: "desc" }
        expect(listed_titles).to eq([ "Alpha Messmer Statue", "Bravo Naruto Figure", "Echo Failed Fetch", "Delta Pending Import", "Charlie Delisted Bust" ])
      end

      it "sorts by the number of variants and images" do
        get "/admin/products", params: { sort: "variants", direction: "desc" }
        expect(listed_titles).to eq([ "Alpha Messmer Statue", "Charlie Delisted Bust", "Bravo Naruto Figure", "Echo Failed Fetch", "Delta Pending Import" ])

        get "/admin/products", params: { sort: "images", direction: "desc" }
        expect(listed_titles).to eq([ "Alpha Messmer Statue", "Charlie Delisted Bust", "Echo Failed Fetch", "Delta Pending Import", "Bravo Naruto Figure" ])
      end

      it "sorts by discovery date ascending" do
        get "/admin/products", params: { sort: "first_seen", direction: "asc" }

        expect(listed_titles).to eq([ "Charlie Delisted Bust", "Alpha Messmer Statue", "Echo Failed Fetch", "Bravo Naruto Figure", "Delta Pending Import" ])
      end

      it "keeps the filters while sorting" do
        get "/admin/products", params: { status: "complete", sort: "title", direction: "desc" }

        expect(listed_titles).to eq([ "Charlie Delisted Bust", "Bravo Naruto Figure", "Alpha Messmer Statue" ])
      end

      it "answers a period beyond any date with the list of ten years, and names one day in the singular" do
        get "/admin/products", params: { days: "99999999999999999999" }
        expect(response).to have_http_status(:ok)
        expect(page.at_css("#days-filter").text.squish).to eq("Remove filter New at the supplier: Last 3650 days")

        get "/admin/products", params: { days: "1" }
        expect(response).to have_http_status(:ok)
        expect(page.at_css("#days-filter").text.squish).to eq("Remove filter New at the supplier: Last day")
        # The select keeps a period it does not offer, so that another field's change does not drop it.
        expect(page.at_css("select[name='days'] option[selected]").to_h.slice("value")).to eq("value" => "1")
        expect(page.at_css("select[name='days'] option[selected]").text).to eq("Last day")
        expect(page.css("form[action='/admin/products'] [data-autosubmit-target='field']").map { |field| field["name"] }).to eq(%w[supplier availability studio franchise days flag status])
        expect(page.at_css("form[action='/admin/products'] summary [data-autosubmit-target='count']").text).to eq(" (1 set)")
      end

      it "ignores an unknown sort column safely" do
        get "/admin/products"
        default_order = listed_titles

        [
          "id", "password_digest", "created_at", "products.id", "original_title; DROP TABLE products; --",
          "(SELECT password_digest FROM admin_users LIMIT 1)", "first_seen desc, (select pg_sleep(1))", "1", "", "TITLE"
        ].each do |sort|
          get "/admin/products", params: { sort: sort }

          expect(response).to have_http_status(:ok), "sort=#{sort.inspect} answered #{response.status}"
          expect(listed_titles).to eq(default_order), "sort=#{sort.inspect} changed the order"
          expect(response.body).not_to include("password_digest")
        end
        expect(Product.count).to eq(5)
        expect(AdminUser.count).to eq(1)
      end

      it "ignores an unknown sort direction safely" do
        get "/admin/products", params: { sort: "title", direction: "desc" }
        descending = listed_titles

        [ "sideways", "desc; DROP TABLE products; --", "ASC", "asc nulls first, (select pg_sleep(1))" ].each do |direction|
          get "/admin/products", params: { sort: "title", direction: direction }

          expect(response).to have_http_status(:ok)
          expect(listed_titles).to eq(descending), "direction=#{direction.inspect} changed the order"
        end
        expect(Product.count).to eq(5)
      end
    end

    describe "pagination" do
      before do
        create_list(:product, 30, :published, supplier: fnc, first_seen_at: t0 - 20.days, last_seen_at: t0, published_at: t0 - 20.days)
      end

      it "shows 30 products per page" do
        get "/admin/products"
        expect(listed_titles.size).to eq(30)
        expect(listed_titles.first(5)).to eq([ "Delta Pending Import", "Bravo Naruto Figure", "Echo Failed Fetch", "Alpha Messmer Statue", "Charlie Delisted Bust" ])
        expect(page_text).to include("35 results · page 1 of 2")

        get "/admin/products", params: { page: 2 }
        expect(listed_titles.size).to eq(5)
        expect(page_text).to include("35 results · page 2 of 2")
      end

      it "clamps a page number that is out of range or not a number" do
        get "/admin/products", params: { page: 999 }
        expect(response).to have_http_status(:ok)
        expect(page_text).to include("page 2 of 2")

        [ "0", "-3", "abc", "" ].each do |value|
          get "/admin/products", params: { page: value }

          expect(response).to have_http_status(:ok)
          expect(page_text).to include("page 1 of 2")
        end
      end

      it "paginates a filtered list" do
        get "/admin/products", params: { status: "failed" }

        expect(listed_titles).to eq([ "Echo Failed Fetch" ])
        expect(page_text).to include("1 result")
        expect(page_text).not_to include("page 1 of")
      end
    end

    describe "whether a product is in the shop" do
      # Alpha: the import created it in the shop, and a push read it as
      # active (a later dry run read nothing). Charlie: the shop had it, read
      # as a draft. Bravo: prepared, not in the shop. Delta, Echo: not prepared.
      let(:read_at) { Time.utc(2026, 11, 19, 11, 10) }

      def linked(product, number, origin:)
        prepared = create(:prepared_product, supplier_product: product)
        prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{number}", origin: origin, linked_by: "owner@example.com")
        prepared
      end

      def pushed(prepared, at:, status: nil, dry_run: true)
        prepared.shop_pushes.create!(dry_run: dry_run, status: dry_run ? "planned" : "done", action: ("activate" unless dry_run), started_by: "owner@example.com",
                                     shopify_product_id: prepared.shop_product.shopify_product_id, product_status: status, finished_at: at)
      end

      def shop_cells = page.css("table tbody tr").to_h { |row| [ row.at_css("td:nth-child(2) > a").text.strip, row.at_css("td[data-cell='shop']") ] }

      before do
        created = linked(alpha, 7001, origin: "created")
        pushed(created, at: read_at - 1.day, status: "DRAFT")
        pushed(created, at: read_at, status: "ACTIVE", dry_run: false)
        pushed(created, at: read_at + 1.hour)
        pushed(linked(charlie, 7002, origin: "existing"), at: read_at - 2.hours, status: "DRAFT")
        create(:prepared_product, supplier_product: bravo)
      end

      it "shows the ring of the state and its word, with what it means as tooltip and for screen readers, linked to the section Shop" do
        get "/admin/products"

        expect(page.at_css("table thead th[data-cell='shop']").text.strip).to eq("Shop")
        {
          "Alpha Messmer Statue" => [ "text-success-ink", "In the shop: active, read 19 Nov 2026 11:10 UTC, created by the app", alpha, "Active" ],
          "Charlie Delisted Bust" => [ "text-success-ink", "In the shop: draft, read 19 Nov 2026 09:10 UTC, the shop had it before", charlie, "Draft" ],
          "Bravo Naruto Figure" => [ "text-info-ink", "Not in the shop: in preparation", bravo, "In preparation" ],
          "Delta Pending Import" => [ "text-line-strong", "Not in the shop: not prepared yet", nil, "Not prepared" ],
          "Echo Failed Fetch" => [ "text-line-strong", "Not in the shop: not prepared yet", nil, "Not prepared" ]
        }.each do |title, (colour, text, product, word)|
          cell = shop_cells.fetch(title)
          # The word in sight, hidden from screen readers, which read the sentence.
          expect(cell.at_css("[aria-hidden='true']:not(svg)").text).to eq(word)
          expect(cell.css("svg").size).to eq(1)
          expect(css_classes(cell.at_css("svg"))).to include(colour)
          expect(cell.at_css("svg")["aria-hidden"]).to eq("true")
          expect(cell.at_css(".sr-only").text).to eq(text)
          expect(cell.at_css("[title]")["title"]).to eq(text)
          if product
            expect(cell.css("a").map { |link| [ link["href"], link["data-turbo-frame"] ] }).to eq([ [ "/admin/products/#{product.id}/preparation#shop", "_top" ] ])
          else
            expect(cell.at_css("a")).to be_nil
          end
        end
        expect(page.css("table svg image, table svg use")).to be_empty
        expect(a_request(:any, /.*/)).not_to have_been_made
      end

      # #158: "Not in shop" said the same of a product about to be created, one in review and one that waits for a person.
      describe "of a prepared listing that is not in the shop" do
        def ready(title, seen: t0 - 1.hour, **options)
          ready_unlinked(title, listing: create(:product, :published, supplier: fnc, original_title: title, first_seen_at: seen, last_seen_at: t0), **options)
        end

        def in_words(cell) = [ cell.at_css("span[aria-hidden='true']").text, cell.at_css(".list-next")&.text, cell.css(".mark-wait").map(&:text) ]

        it "says what happens next: planned where the run goes on by itself, and marked where it waits for a person, with why under it" do
          goes = ready("Goes On Statue")
          ready("Unread Statue", dry_run: false)
          ready("Stuck Statue").tap { |prepared| read_by_run(prepared, blocked: "similar_in_shop") }
          ready("Paused Statue", hold: "paused")
          ready("Out Statue").update!(state: "excluded", exclusion_reasons: [ { "code" => "not_a_statue", "detail" => "…" } ])

          while_creating_drafts { get "/admin/products" }

          cells = shop_cells
          {
            "Goes On Statue" => [ "Planned", nil, [], "Not in the shop yet: planned. The scheduled run creates it as a draft by itself" ],
            "Unread Statue" => [ "Planned", "No dry run yet", [], "Not in the shop yet: planned. The scheduled run goes on by itself (no dry run yet)" ],
            "Stuck Statue" => [ "Ready, waits for you", "Maybe in the shop already", [ "Ready, waits for you" ], "Not in the shop: ready, and it waits for you (Maybe in the shop already)" ],
            "Paused Statue" => [ "Paused", nil, [], "Not in the shop: paused" ],
            "Out Statue" => [ "Excluded", "Not a statue", [], "Not in the shop: excluded (Not a statue)" ],
            "Alpha Messmer Statue" => [ "Active", nil, [], "In the shop: active, read 19 Nov 2026 11:10 UTC, created by the app" ]
          }.each do |title, (*words, sentence)|
            cell = cells.fetch(title)
            expect(in_words(cell)).to eq(words), title
            # The tooltip and the text for screen readers say what the word and its line say; the line itself is hidden from them.
            expect([ cell.at_css("a")["title"], cell.at_css(".sr-only").text ]).to eq([ sentence ] * 2), title
            expect(cell.css(".list-next:not([aria-hidden='true'])")).to be_empty
          end
          expect(css_classes(cells.fetch("Goes On Statue").at_css("svg"))).to include("text-info-ink")
          expect(cells.fetch("Goes On Statue").at_css("a")["href"]).to eq("/admin/products/#{goes.supplier_product.id}/preparation#shop")
        end

        it "calls nothing planned while the scheduled run creates no products, and says why" do
          ready("Goes On Statue")

          get "/admin/products"
          expect(in_words(shop_cells.fetch("Goes On Statue"))).to eq([ "Ready, waits for you", "Scheduled run: its stage creates none", [ "Ready, waits for you" ] ])

          AutomationStop.stop!(by: "owner@example.com")
          while_creating_drafts { get "/admin/products" }
          expect(in_words(shop_cells.fetch("Goes On Statue"))).to eq([ "Ready, waits for you", "Scheduled run: an administrator stopped its writes", [ "Ready, waits for you" ] ])
        end

        it "filters by what goes on by itself and what waits for a person, each on its tab with its number, and the way to Shop import" do
          ready("Goes On Statue")
          ready("Unread Statue", dry_run: false)
          ready("Stuck Statue").tap { |prepared| read_by_run(prepared, blocked: "similar_in_shop") }

          while_creating_drafts do
            { "planned" => [ [ "Goes On Statue", "Unread Statue" ], "Planned" ], "waits" => [ [ "Stuck Statue" ], "Ready, waits for you" ] }.each do |value, (titles, words)|
              get "/admin/products", params: { shop: value }

              expect(listed_titles).to match_array(titles), value
              expect(page.css("nav.tabs a[aria-current]").map { |tab| tab.text.squish }).to eq([ "#{words} #{titles.size}" ])
              expect(page.css("select[name='shop'] option").to_h { |option| [ option["value"], option.text ] }).to eq({ "" => "All" }.merge(Admin::CatalogList::SHOP_WORDS))
              expect(page.at_css("select[name='shop'] option[selected]")["value"]).to eq(value)
              expect(page.at_css("#shop-filter")).to be_nil
              expect(page.css("a[href*='/admin/imports?']").map { |link| link["href"] }).to include("/admin/imports?shop=#{value}")
            end
          end
        end

        it "reads the database only, with the same number of queries for 5 and 25 of them" do
          rows = lambda do |number|
            number.times do |index|
              ready("Goes #{index} #{Product.count}")
              ready("Unread #{index} #{Product.count}", dry_run: false)
              ready("Stuck #{index} #{Product.count}").tap { |prepared| read_by_run(prepared, blocked: "similar_in_shop") }
              ready("Early #{index} #{Product.count}", seen: t0 - 60.days)
              ready("Old #{index} #{Product.count}").supplier_product.update_columns(first_picture_at: t0 - 90.days)
            end
          end
          writes = []
          callback = ->(*, payload) { writes << payload[:sql] if payload[:sql].match?(/\A\s*(INSERT|UPDATE|DELETE)/i) }

          while_creating_drafts(IMPORT_AUTOMATION_SINCE: "2026-11-01") do
            rows.call(1)
            get "/admin/products"
            queries = count_queries { get "/admin/products" }
            rows.call(4)

            ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
              expect(count_queries { get "/admin/products" }).to eq(queries)
            end
          end
          expect(page.css("table tbody tr").size).to eq(30)
          expect(writes).to eq([])
          expect(enqueued_jobs).to be_empty
          expect(a_request(:any, /.*/)).not_to have_been_made
        end
      end

      it "says when no push has read the shop's product yet" do
        linked(create(:product, :published, supplier: fnc, original_title: "Golf Unread Statue", first_seen_at: t0, last_seen_at: t0), 7003, origin: "existing")

        get "/admin/products"

        expect(shop_cells.fetch("Golf Unread Statue").at_css(".sr-only").text).to eq("In the shop: status not read yet, the shop had it before")
        expect(css_classes(shop_cells.fetch("Golf Unread Statue").at_css("svg"))).to include("text-success-ink")
      end

      it "filters by it, together with the other filters" do
        get "/admin/products", params: { shop: "yes" }
        expect(listed_titles).to eq([ "Alpha Messmer Statue", "Charlie Delisted Bust" ])
        expect(page.at_css("select[name='shop'] option[selected]")["value"]).to eq("yes")

        get "/admin/products", params: { shop: "no" }
        expect(listed_titles).to eq([ "Delta Pending Import", "Bravo Naruto Figure", "Echo Failed Fetch" ])

        get "/admin/products", params: { shop: "no", status: "complete" }
        expect(listed_titles).to eq([ "Bravo Naruto Figure" ])

        get "/admin/products", params: { shop: "yes", flag: "delisted", sort: "title", direction: "asc" }
        expect(listed_titles).to eq([ "Charlie Delisted Bust" ])
      end

      it "counts and pages what the filter leaves" do
        create_list(:product, 30, :published, supplier: fnc, first_seen_at: t0 - 20.days, last_seen_at: t0, published_at: t0 - 20.days)

        get "/admin/products", params: { shop: "no" }
        expect(listed_titles.size).to eq(30)
        expect(page_text).to include("33 results · page 1 of 2")
        expect(page.at_css("nav[aria-label='Pagination'] a")["href"]).to include("shop=no")

        get "/admin/products", params: { shop: "no", page: 2 }
        expect(listed_titles.size).to eq(3)
        expect(page_text).to include("33 results · page 2 of 2")

        get "/admin/products", params: { shop: "yes" }
        expect(page_text).to include("2 results")
      end

      it "ignores a filter value it does not know" do
        [ "shop=maybe", "shop[]=yes", "shop[x]=no" ].each do |parameter|
          get "/admin/products?#{parameter}"

          expect(response).to have_http_status(:ok), "?#{parameter} answered #{response.status}"
          expect(listed_titles.size).to eq(5), "?#{parameter} listed #{listed_titles}"
        end
      end

      it "reads it with the same number of queries, whatever the length of the page" do
        queries = count_queries { get "/admin/products" }
        3.times do |n|
          product = create(:product, :published, supplier: fnc, first_seen_at: t0 - 1.hour, last_seen_at: t0)
          pushed(linked(product, 7100 + n, origin: "created"), at: read_at, status: "ACTIVE")
        end

        expect(count_queries { get "/admin/products" }).to eq(queries)
        expect(shop_cells.values.count { |cell| css_classes(cell.at_css("svg")).include?("text-success-ink") }).to eq(5)
      end
    end

    # The redesign of the list (#77, PR 3; owner, decisions W, X, Y and Z).
    describe "tabs, chips, order and switch" do
      def tabs = page.css("nav.tabs a").to_h { |tab| [ tab.children.first.text.strip, [ tab.at_css(".tab-count").text.to_i, tab["href"], tab["aria-current"] ] ] }
      def chips = page.css("a.chip").to_h { |chip| [ chip["id"], [ chip.text.squish, chip["href"] ] ] }
      def query(href) = Rack::Utils.parse_query(URI(href).query.to_s)

      it "heads the page Supplier catalog, with the button Import by URL and the switch to Shop import" do
        get "/admin/products", params: { q: "messmer", shop: "no", flag: "delisted", status: "complete" }

        expect(page.css("main h1").map(&:text)).to eq([ "Supplier catalog" ])
        expect(page.at_css("title").text).to start_with("Supplier catalog")
        button = page.at_css("header a.btn-primary")
        expect([ button.text.squish, button["href"] ]).to eq([ "Import by URL", "/admin/products/new" ])
        switch = page.css("header nav.segmented a").map { |link| [ link.text, link["href"], link["aria-current"] ] }
        expect(switch).to eq([ [ "Shop import", "/admin/imports?q=messmer&shop=no", nil ], [ "Supplier catalog", "/admin/products?q=messmer&shop=no", "true" ] ])
      end

      it "has a tab for each state in the shop, which counts what its address lists, within the other filters (#171)" do
        get "/admin/products"
        expect(tabs).to eq(
          "All" => [ 5, "/admin/products", "true" ], "Active" => [ 0, "/admin/products?shop=active", nil ], "Draft" => [ 0, "/admin/products?shop=draft", nil ],
          "Planned" => [ 0, "/admin/products?shop=planned", nil ], "Ready, waits for you" => [ 0, "/admin/products?shop=waits", nil ], "In review" => [ 0, "/admin/products?shop=review", nil ],
          "Failed" => [ 0, "/admin/products?shop=failed", nil ], "Excluded" => [ 0, "/admin/products?shop=excluded", nil ], "Not prepared" => [ 5, "/admin/products?shop=not_prepared", nil ]
        )
        expect(tabs.keys.drop(1)).to eq(Admin::CatalogList::SHOP_WORDS.values_at(*Admin::CatalogList::TABS))
        expect(page.at_css("nav.tabs")["aria-label"]).to eq("In the shop")
        expect(page.css("nav.tabs a").map { |tab| tab["data-turbo-frame"] }.uniq).to eq([ "_top" ])

        create(:prepared_product, supplier_product: alpha, state: "review")
        in_the_shop("DRAFT", prepared: create(:prepared_product, supplier_product: charlie))
        get "/admin/products", params: { status: "complete", shop: "draft", page: "1" }
        counted = tabs
        expect(counted.transform_values(&:first).select { |_, count| count.positive? }).to eq("All" => 3, "Draft" => 1, "In review" => 1, "Not prepared" => 1)
        expect(counted.select { |_, (_, _, current)| current }.keys).to eq([ "Draft" ])
        expect(chips.keys).to eq([ "status-filter" ])
        counted.each_value do |count, href, _|
          get href
          expect(listed_titles.size).to eq(count), href
          expect(query(href)).not_to include("page")
        end
      end

      # #171: from the database, by the push that did not find it.
      it "says of a product the shop no longer has that it is gone, instead of the status it had, with a tab of its own" do
        get "/admin/products"
        expect(tabs).not_to include("No longer in the shop")

        gone = in_the_shop("ACTIVE", prepared: create(:prepared_product, supplier_product: alpha), at: t0 - 2.hours)
        looked(gone, :missing, at: t0 - 1.hour)
        get "/admin/products"

        expect(tabs).to include("Active" => [ 0, "/admin/products?shop=active", nil ], "No longer in the shop" => [ 1, "/admin/products?shop=gone", nil ])
        cell = page.css("table tbody tr").find { |row| row.text.include?("Alpha Messmer Statue") }.at_css("td[data-cell='shop']")
        expect([ cell.at_css("span[aria-hidden='true']").text, cell.at_css("svg")["data-state"] ]).to eq([ "No longer in the shop", "gone" ])
        expect(cell.at_css("a")["title"]).to start_with("No longer in the shop: not found when last read, ").and end_with("UTC, created by the app")

        get "/admin/products", params: { shop: "gone" }
        expect(listed_titles).to eq([ "Alpha Messmer Statue" ])
        expect(a_request(:any, /.*/)).not_to have_been_made
      end

      # A bookmark and the dashboard's links from before #171.
      it "keeps an address with the extraction working, with a chip that removes it" do
        get "/admin/products", params: { status: "pending" }

        expect(listed_titles).to eq([ "Delta Pending Import" ])
        expect(chips).to eq("status-filter" => [ "Remove filter Extraction: Pending", "/admin/products" ])
        expect(page.at_css("details select[name='status'] option[selected]")["value"]).to eq("pending")
        expect(tabs.transform_values(&:first)).to include("All" => 1, "Not prepared" => 1)
        expect(tabs["Not prepared"][1]).to eq("/admin/products?shop=not_prepared&status=pending")
      end

      it "shows a rarer state as a chip, since it has no tab" do
        in_the_shop("ARCHIVED", prepared: create(:prepared_product, supplier_product: alpha))
        get "/admin/products", params: { shop: "archived" }

        expect(listed_titles).to eq([ "Alpha Messmer Statue" ])
        expect(chips).to eq("shop-filter" => [ "Remove filter Shop: Archived", "/admin/products" ])
        expect(tabs.values.map(&:last).compact).to eq([])
      end

      it "shows a chip per filter that is set, each removing its filter alone, then Clear all" do
        other = create(:supplier, slug: "other", name: "Other Supplier")
        get "/admin/products", params: { q: "statue", supplier: "fnc", availability: "preorder", studio: "singularity", franchise: "elden", days: "7",
                                         flag: "needs_review", shop: "no", status: "complete", sort: "title", direction: "asc", page: "1" }

        expect(listed_titles).to eq([ "Alpha Messmer Statue" ])
        expect(chips.transform_values(&:first)).to eq(
          "q-filter" => "Remove filter Search: statue", "supplier-filter" => "Remove filter Supplier: Fanatic Anime Store", "availability-filter" => "Remove filter Availability: Preorder",
          "studio-filter" => "Remove filter Studio: singularity", "franchise-filter" => "Remove filter Franchise: elden",
          "days-filter" => "Remove filter New at the supplier: Last 7 days", "flag-filter" => "Remove filter Attention: Needs review", "status-filter" => "Remove filter Extraction: Complete", "shop-filter" => "Remove filter Shop: Not in the shop"
        )
        all = query(request.fullpath).except("page")
        chips.each do |id, (_, href)|
          removed = id.delete_suffix("-filter")
          expect(query(href)).to eq(all.except(removed)), id
        end
        expect(page.at_css("a.chip").parent.css("a").map(&:text).last).to eq("Clear all")
        expect(page.css("a").find { |link| link.text == "Clear all" }["href"]).to eq("/admin/products")
        expect(other).to be_persisted
      end

      it "shows no chip and no Clear all without a filter, and a state in the shop alone is the tab's" do
        get "/admin/products", params: { shop: "not_prepared", sort: "title" }

        expect(chips).to eq({})
        expect(page.css("a").map(&:text)).not_to include("Clear all")
      end

      it "offers every order in Sort by, with the direction, and sorts by four headings" do
        get "/admin/products", params: { sort: "price", direction: "asc" }

        sort = page.at_css("form select[name='sort']")
        expect(sort.css("option").map { |option| option["value"] }).to eq(Admin::ProductsController::SORTS.keys)
        expect(sort.at_css("option[selected]")["value"]).to eq("price")
        expect(page.at_css("form select[name='direction'] option[selected]")["value"]).to eq("asc")
        expect(page.css("form input[name='sort'], form input[name='direction']")).to be_empty

        headings = page.css("table thead th a").to_h { |link| [ link.text, [ query(link["href"]), link["data-turbo-frame"] ] ] }
        expect(headings).to eq(
          "Product" => [ { "sort" => "title", "direction" => "desc" }, "_top" ], "Full price" => [ { "sort" => "price", "direction" => "desc" }, "_top" ],
          "At the supplier" => [ { "sort" => "availability", "direction" => "desc" }, "_top" ], "First picture" => [ { "sort" => "first_picture", "direction" => "desc" }, "_top" ]
        )
        expect(page.at_css("table thead th[data-cell='price']")["aria-sort"]).to eq("ascending")
        expect(page.css("table thead th[aria-sort]").size).to eq(1)
      end

      it "keeps the search, the state in the shop and More filters in a form outside the frame, which it reloads" do
        get "/admin/products", params: { shop: "not_prepared", q: "delta", flag: "delisted" }
        form = page.at_css("form[action='/admin/products']")

        expect(form["method"]).to eq("get")
        expect(form["data-turbo-frame"]).to eq("products")
        expect(form["data-turbo-action"]).to eq("advance")
        expect(form["data-controller"]).to eq("autosubmit")
        expect(form.ancestors("turbo-frame")).to be_empty
        # The select holds the tab, once: a search stays on it.
        expect(form.css("[name='shop']").map(&:name)).to eq([ "select" ])
        expect(form.at_css("select[name='shop'] option[selected]")["value"]).to eq("not_prepared")
        expect(form.css("input[type='hidden']")).to be_empty
        expect(form.at_css("input[name='q']")["data-action"]).to eq("input->autosubmit#later")
        more = form.at_css("details.disclosure")
        expect(more["open"]).to be_nil
        expect(more.at_css("summary").text.squish).to eq("More filters (1 set)")
        expect(more.css("select, input:not([type='submit'])").map { |field| field["name"] }).to eq(%w[supplier availability studio franchise days flag status shop])
        # The tabs and the chips show the shop: it is not among the numbers of "More filters".
        expect(more.css("[data-autosubmit-target='field']").map { |field| field["name"] }).to eq(%w[supplier availability studio franchise days flag status])
        expect(more.at_css("select[name='flag'] option[selected]")["value"]).to eq("delisted")
        expect(more.at_css("input[type='submit']")["value"]).to eq("Apply")
        expect(form.at_css("[data-controller='listview']")).to be_present
        expect(page.at_css("turbo-frame#products nav.tabs")).to be_present
      end

      it "answers a request of the frame with the list alone" do
        get "/admin/products", params: { q: "messmer" }, headers: { "Turbo-Frame" => "products" }

        expect(response).to have_http_status(:ok)
        expect(page.css("h1, form, header")).to be_empty
        expect(page.css("turbo-frame#products table tbody tr").size).to eq(1)
        expect(page.at_css("turbo-frame#products nav.tabs")).to be_present
        expect(page.at_css("[role='status']").text).to eq("1 result")
      end

      it "drops a value the list ignored from every address it writes" do
        get "/admin/products", params: { sort: "password_digest", direction: "sideways", flag: "everything", host: "evil.example", q: "statue" }

        addresses = page.css("turbo-frame a").map { |link| link["href"] }
        expect(addresses).not_to be_empty
        expect(addresses.join).not_to include("password_digest", "sideways", "everything", "evil.example")
        expect(addresses.reject { |address| address.start_with?("/admin/products") }).to eq([])
      end

      it "reads the database only: no request, no job and no write, with the same number of queries for 5 and 35 rows" do
        queries = count_queries { get "/admin/products" }
        writes = []
        callback = ->(*, payload) { writes << payload[:sql] if payload[:sql].match?(/\A\s*(INSERT|UPDATE|DELETE)/i) }
        create_list(:product, 30, :published, supplier: fnc, first_seen_at: t0 - 20.days, last_seen_at: t0, published_at: t0 - 20.days)

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          expect(count_queries { get "/admin/products" }).to eq(queries)
        end
        expect(writes).to eq([])
        expect(enqueued_jobs).to be_empty
        expect(a_request(:any, /.*/)).not_to have_been_made
        expect(page.css("[style]")).to be_empty
      end
    end

    it "escapes supplier text" do
      create(:product, :published, supplier: fnc, original_title: %(<script>alert("title")</script>), studio: "<img src=x onerror=alert(1)>",
                                   franchise: "<b>bold</b>", first_seen_at: t0, last_seen_at: t0)

      get "/admin/products"

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(%(<script>alert("title")</script>))
      expect(response.body).not_to include("<img src=x onerror=alert(1)>")
      expect(response.body).not_to include("<b>bold</b>")
      expect(listed_titles).to include(%(<script>alert("title")</script>))
    end

    it "renders an empty catalogue" do
      Product.destroy_all

      get "/admin/products"

      expect(response).to have_http_status(:ok)
      expect(page_text).to include("No products match these filters.")
    end
  end

  describe "GET /admin/products/:id" do
    it "shows a published product with its attributes, warnings, variants, images and history" do
      product = create_messmer

      get "/admin/products/#{product.id}"

      expect(response).to have_http_status(:ok)
      expect(page.at_css("h1").text).to eq("Alpha Messmer Statue")
      expect(page_text).to include("Fanatic Anime Store", "ID 21577", "complete", "preorder", "needs review")
      expect(page.at_css("a[href='#{messmer_url}']")).to be_present

      expect(page_text).to include("Extraction warnings", "full_price_unknown", "(variants.ex.full_price)", "No full price could be confirmed for variant EX", "image_unverified")
      expect(page_text).to include("Studio / manufacturer Singularity Studio Studio: Singularity Studio")
      expect(page_text).to include("Scale 1:4 Scale: 1/4")
      expect(page_text).to include("Edition size 288")
      expect(page_text).to include("Estimated release 2027-09-30 (quarter, latest day)")
      expect(page_text).to include("Dimensions H 68 · W 59 · D 42 cm")
      expect(page_text).to include("Packaging dimensions 80 × 70 × 50 cm")

      expect(page_text).to include("Standard preorder 1:4 609.00 USD 209.00 USD 400.00 USD Deposit: 209.00, Balance: 400.00 storefront option price")
      expect(page_text).to include("Deluxe — 689.50 USD 259.00 USD 430.50 USD — specification field")
      expect(page_text).to match(/EX — unknown — —/)
      expect(page_text).to include("Storefront listed price: $209.00 – with payment options this is the deposit, not the full price.")

      expect(page_text).to include("Gallery (2 images, supplier order)", "1 of 2 originals verified.")
      expect(response.body).to include("https://cdn11.bigcommerce.com/s-x/images/stencil/original/products/21577/1/front.jpg?c=2")
      expect(response.body).to include("https://cdn11.bigcommerce.com/s-x/images/stencil/original/products/21577/2/back.jpg?c=2")

      expect(page_text).to include("A statue of Messmer the Impaler.")
      expect(page_text).to include("No stored snapshot.")

      # The supplier's changes stand on History alone (#77, PR 4b; owner, decision AK): this tab keeps the time
      # the content last changed and leads there.
      expect(page_text).not_to include("Change history", "price change variants.default.full_price")
      expect(page.css("#reading a[href='/admin/products/#{product.id}/history']").map(&:text)).to eq([ "Changes: see History" ])
      get "/admin/products/#{product.id}/history"
      expect(page_text).to include("price change variants.default.full_price", "First extraction (3 variant(s), 2 image(s))")
    end

    it "shows the old and the new value of a change as readable text" do
      product = create_messmer
      create(:product_change, product: product, change_type: "availability_change", field_name: "availability",
                              previous_value: { "value" => "preorder" }, new_value: { "value" => "in_stock" }, detected_at: t0)

      get "/admin/products/#{product.id}/history"

      expect(page_text).to include(%("300.00" → "320.00"), %("preorder" → "in_stock"))
      expect(response.body).not_to include("&amp;quot;")
    end

    it "offers the actions of a product" do
      product = create_messmer

      get "/admin/products/#{product.id}"
      actions = page.css("form").to_h { |form| [ form["action"], form.at_css("button") ] }

      expect(actions.keys).to include(
        "/admin/products/#{product.id}/refetch", "/admin/products/#{product.id}/reparse",
        "/admin/products/#{product.id}/retry_images", "/admin/products/#{product.id}/review"
      )
      expect(actions["/admin/products/#{product.id}/refetch"]["disabled"]).to be_nil
      expect(actions["/admin/products/#{product.id}/reparse"]["disabled"]).to be_present
      expect(page.at_css("form[action='/admin/products/#{product.id}/review'] input[name='_method']")["value"]).to eq("patch")
    end

    it "describes the stored snapshot and enables the parser re-run" do
      product = create_messmer
      body = "<html><body>#{'x' * 2000}</body></html>"
      ProductSnapshot.store!(product, Suppliers::ProductSource.new(url: messmer_url, body: body, status: 200, auxiliary: { "option_prices" => [] }, fetched_at: t0))

      get "/admin/products/#{product.id}"

      expect(response).to have_http_status(:ok)
      expect(page_text).to include("Stored snapshot: fetched 2026-11-20 12:00 UTC, HTTP 200")
      expect(page_text).to include("SHA-256 #{Digest::SHA256.hexdigest(body).first(16)}")
      expect(page_text).to include("Auxiliary supplier responses")
      expect(page.at_css("form[action='/admin/products/#{product.id}/reparse'] button")["disabled"]).to be_nil
    end

    it "shows a pending product that has no details yet" do
      product = create_pending

      get "/admin/products/#{product.id}"

      expect(response).to have_http_status(:ok)
      expect(page.at_css("h1").text).to eq("https://www.fanaticanimestore.com/delta-pending-import/")
      expect(page_text).to include("pending", "fetching…", "Details have not been fetched yet.", "No variants extracted.", "No stored snapshot.")
      expect(page.at_css("form[action='/admin/products/#{product.id}/refetch'] button")["disabled"]).to be_present

      get "/admin/products/#{product.id}/history"
      expect(page_text).to include("No changes recorded.")
    end

    it "shows a failed product with its last error" do
      product = create_failed

      get "/admin/products/#{product.id}"

      expect(response).to have_http_status(:ok)
      expect(page_text).to include("Echo Failed Fetch", "failed", "needs review")
      expect(page_text).to include("Last fetch failed (1 consecutive failure, 2026-11-20T09:00:00Z): HTTP 503 from supplier")
      expect(page_text).not_to include("The data below is from the last successful extraction.")
    end

    it "shows a delisted, reviewed product" do
      product = create_messmer
      product.update!(delisted_at: t0, availability: "discontinued", needs_review: false, reviewed_at: t0,
                      last_error: { "class" => "Http::NotFoundError", "message" => "HTTP 404", "at" => "2026-11-20T12:00:00Z" }, consecutive_failures: 3)

      get "/admin/products/#{product.id}"

      expect(response).to have_http_status(:ok)
      expect(page_text).to include("delisted", "reviewed", "discontinued")
      expect(page_text).to include("Last fetch failed (3 consecutive failures, 2026-11-20T12:00:00Z): HTTP 404 The data below is from the last successful extraction.")
      expect(page.at_css("form[action='/admin/products/#{product.id}/review?state=reopen']")).to be_present
    end

    it "escapes supplier text" do
      product = create(
        :product, :published,
        supplier: fnc, original_title: %(<script>alert("title")</script>), description: %(<img src=x onerror=alert(1)> & more),
        extraction_warnings: [ { "code" => "<i>code</i>", "message" => "<script>alert('warning')</script>", "severity" => "review" } ],
        raw_data: { "source_values" => { "specifications" => { "<b>label</b>" => "<script>alert('spec')</script>" } }, "note" => "</pre><script>alert('raw')</script>" },
        last_error: { "message" => "<script>alert('error')</script>", "at" => "<u>now</u>" }
      )
      create(:product_variant, product: product, name: "<script>alert('variant')</script>")
      create(:product_change, product: product, change_type: "attribute_change", field_name: "<b>field</b>",
                              previous_value: { "value" => "<script>alert('old')</script>" }, new_value: { "value" => "<script>alert('new')</script>" }, detected_at: t0)
      # Two kinds of change whose summary is the supplier's text as it is, not quoted as JSON.
      create(:product_change, product: product, change_type: "variant_added", field_name: "variants.<s>key</s>",
                              previous_value: nil, new_value: { "name" => "<script>alert('added')</script>" }, detected_at: t0 + 1.minute)
      create(:product_change, product: product, change_type: "source_url_change", field_name: "source_url",
                              previous_value: "https://example.test/<em>old</em>", new_value: "https://example.test/<script>alert('url')</script>", detected_at: t0 + 2.minutes)

      get "/admin/products/#{product.id}"

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to match(/<script>alert\(/)
      expect(response.body).not_to include("<img src=x onerror=alert(1)>")
      expect(response.body).not_to include("<b>label</b>", "<b>field</b>", "<i>code</i>", "<u>now</u>")
      expect(page.css("script").map(&:text).join).not_to include("alert(")
      expect(page.at_css("h1").text).to eq(%(<script>alert("title")</script>))
      expect(page_text).to include("<b>label</b>", "<i>code</i>", "<u>now</u>")

      # The change's field and values are shown on History (#77, PR 4b; owner, decision AK), as text there too.
      get "/admin/products/#{product.id}/history"

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to match(/<script>alert\(/)
      expect(response.body).not_to include("<b>field</b>", "<s>key</s>", "<em>old</em>")
      expect(page.css("script").map(&:text).join).not_to include("alert(")
      expect(page_text).to include("<b>field</b>", "alert('old')", "alert('new')")
      expect(page_text).to include("variants.<s>key</s>", "Added <script>alert('added')</script>", "https://example.test/<em>old</em> → https://example.test/<script>alert('url')</script>")
    end

    it "answers 404 for an unknown product" do
      get "/admin/products/#{(Product.maximum(:id) || 0) + 1}"
      expect(response).to have_http_status(:not_found)

      get "/admin/products/not-a-number"
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET /admin/products/new" do
    it "renders the import form with the supported suppliers" do
      fnc
      create(:supplier, slug: "retired", name: "Retired Supplier", active: false)

      get "/admin/products/new"

      expect(response).to have_http_status(:ok)
      form = page.at_css("form[action='/admin/products']")
      expect(form["method"]).to eq("post")
      expect(form.at_css("input[name='url']")).to be_present
      expect(page_text).to include("Import a single product", "Fanatic Anime Store (www.fanaticanimestore.com)")
      expect(page_text).not_to include("Retired Supplier")
    end

    it "prefills the URL from the query string without running it as markup" do
      get "/admin/products/new", params: { url: %("><script>alert(1)</script>) }

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("<script>alert(1)</script>")
      expect(page.at_css("input[name='url']")["value"]).to eq(%("><script>alert(1)</script>))
      expect(Product.count).to eq(0)
      expect(enqueued_jobs).to be_empty
    end
  end

  describe "POST /admin/products (manual import)" do
    before { fnc }

    context "with a valid product URL of an active supplier" do
      it "registers one pending product, enqueues the fetch and redirects to it" do
        expect { post "/admin/products", params: { url: messmer_url } }.to change(Product, :count).from(0).to(1)

        product = Product.last
        expect(response).to redirect_to("/admin/products/#{product.id}")
        expect(flash[:notice]).to eq("Product registered. Fetching details from Fanatic Anime Store…")
        expect(product).to have_attributes(
          supplier_id: fnc.id, source_url: messmer_url, external_id: nil, extraction_status: "pending", published_at: nil,
          first_seen_at: now, last_seen_at: now, refetch_requested_at: now
        )
        expect(product.raw_data).to eq("manual_import" => { "requested_at" => "2026-11-20T18:00:00Z" })
        expect(ProductFetchJob).to have_been_enqueued.exactly(:once).with(product.id)
        expect(enqueued_jobs.size).to eq(1)
      end

      it "does not contact the supplier during the request" do
        post "/admin/products", params: { url: messmer_url }

        expect_no_supplier_request
        expect(ProductSnapshot.count).to eq(0)
      end

      it "shows the registered product as pending" do
        post "/admin/products", params: { url: messmer_url }
        follow_redirect!

        expect(response).to have_http_status(:ok)
        expect(notice_text).to eq("Product registered. Fetching details from Fanatic Anime Store…")
        expect(page_text).to include(messmer_url, "pending", "fetching…")
      end

      it "does not create a duplicate when the same URL is submitted again" do
        post "/admin/products", params: { url: messmer_url }
        product = Product.last

        expect { post "/admin/products", params: { url: messmer_url } }.not_to change(Product, :count)

        expect(response).to redirect_to("/admin/products/#{product.id}")
        expect(flash[:notice]).to eq("This product is already known. Fetching fresh details…")
        expect(ProductFetchJob).to have_been_enqueued.exactly(:twice).with(product.id)
      end

      it "recognises other spellings of the same URL as the same product" do
        post "/admin/products", params: { url: messmer_url }
        product = Product.last

        [
          "https://fanaticanimestore.com/pre-order-singularity-studio-messmer-with-led/",
          "https://www.fanaticanimestore.com/pre-order-singularity-studio-messmer-with-led",
          "https://WWW.FanaticAnimeStore.com/pre-order-singularity-studio-messmer-with-led/?utm_source=newsletter#reviews",
          "https://www.fanaticanimestore.com:443/pre-order-singularity-studio-messmer-with-led/",
          "  #{messmer_url}\n"
        ].each do |spelling|
          expect { post "/admin/products", params: { url: spelling } }.not_to change(Product, :count)

          expect(response).to redirect_to("/admin/products/#{product.id}"), "#{spelling.inspect} was not recognised"
        end
        expect(product.reload.source_url).to eq(messmer_url)
      end

      it "stores the canonical URL, not the submitted spelling" do
        post "/admin/products", params: { url: "https://FanaticAnimeStore.com/pre-order-singularity-studio-messmer-with-led?page=2#top" }

        expect(Product.last.source_url).to eq(messmer_url)
      end

      it "re-fetches a product that the catalogue scan already knows without changing its data" do
        product = create_messmer

        expect { post "/admin/products", params: { url: messmer_url } }.not_to change(Product, :count)

        expect(response).to redirect_to("/admin/products/#{product.id}")
        expect(flash[:notice]).to eq("This product is already known. Fetching fresh details…")
        expect(product.reload).to have_attributes(external_id: "21577", extraction_status: "complete", original_title: "Alpha Messmer Statue", refetch_requested_at: now)
        expect(ProductFetchJob).to have_been_enqueued.exactly(:once).with(product.id)
      end

      it "registers different products separately" do
        post "/admin/products", params: { url: messmer_url }
        post "/admin/products", params: { url: "https://www.fanaticanimestore.com/pre-order-cloudlslet-studio-1-6-1-4-yagami-light/" }

        expect(Product.pluck(:source_url)).to contain_exactly(messmer_url, "https://www.fanaticanimestore.com/pre-order-cloudlslet-studio-1-6-1-4-yagami-light/")
        expect(enqueued_jobs.size).to eq(2)
      end
    end

    context "with a URL that must be refused" do
      {
        "another host" => "https://evil.example.com/pre-order-singularity-studio-messmer-with-led/",
        "a look-alike host with the supplier name as a prefix" => "https://www.fanaticanimestore.com.evil.example/pre-order-x/",
        "a look-alike host with the supplier name as a suffix" => "https://evilfanaticanimestore.com/pre-order-x/",
        "another subdomain of the supplier" => "https://shop.fanaticanimestore.com/pre-order-x/",
        "the http scheme" => "http://www.fanaticanimestore.com/pre-order-singularity-studio-messmer-with-led/",
        "the ftp scheme" => "ftp://www.fanaticanimestore.com/pre-order-x/",
        "a javascript URL" => "javascript:alert(document.cookie)",
        "a file URL" => "file:///etc/passwd",
        "a data URL" => "data:text/html,<script>alert(1)</script>",
        "a scheme-relative URL" => "//www.fanaticanimestore.com/pre-order-x/",
        "a URL without a scheme" => "www.fanaticanimestore.com/pre-order-x/",
        "the cloud metadata address over http" => "http://169.254.169.254/latest/meta-data/",
        "the cloud metadata address over https" => "https://169.254.169.254/latest/meta-data/iam/security-credentials/",
        "a loopback IPv4 address" => "https://127.0.0.1/pre-order-x/",
        "a loopback IPv6 address" => "https://[::1]/pre-order-x/",
        "localhost" => "https://localhost/pre-order-x/",
        "a private network address" => "https://10.0.0.5/pre-order-x/",
        "a numeric host" => "https://2130706433/pre-order-x/",
        "the supplier host as userinfo of another host" => "https://www.fanaticanimestore.com@evil.example/pre-order-x/",
        "the supplier host as a password of another host" => "https://user:www.fanaticanimestore.com@evil.example/pre-order-x/",
        "credentials on the supplier host" => "https://user:secret@www.fanaticanimestore.com/pre-order-x/",
        "the supplier host only in the fragment" => "https://evil.example/#https://www.fanaticanimestore.com/pre-order-x/",
        "the supplier host only in the query" => "https://evil.example/pre-order-x/?next=https://www.fanaticanimestore.com/pre-order-x/",
        "the supplier host only in the path" => "https://evil.example/www.fanaticanimestore.com/",
        "a backslash trick" => "https://evil.example\\@www.fanaticanimestore.com/pre-order-x/",
        "a non-default port" => "https://www.fanaticanimestore.com:8443/pre-order-x/",
        "the supplier home page" => "https://www.fanaticanimestore.com/",
        "the supplier host without a path" => "https://www.fanaticanimestore.com",
        "the catalogue page" => "https://www.fanaticanimestore.com/shop-all/",
        "the catalogue page with a query" => "https://www.fanaticanimestore.com/shop-all/?sort=newest&page=2",
        "the cart" => "https://www.fanaticanimestore.com/cart.php",
        "the login page" => "https://www.fanaticanimestore.com/login.php?action=create_account",
        "the search page" => "https://www.fanaticanimestore.com/search.php?search_query=messmer",
        "the checkout" => "https://www.fanaticanimestore.com/checkout",
        "a brand page" => "https://www.fanaticanimestore.com/brands/singularity-studio/",
        "a path below a product" => "https://www.fanaticanimestore.com/pre-order-singularity-studio-messmer-with-led/reviews/",
        "the storefront price endpoint" => "https://www.fanaticanimestore.com/remote/v1/product-attributes/21577",
        "a reserved single segment" => "https://www.fanaticanimestore.com/remote/",
        "a path traversal" => "https://www.fanaticanimestore.com/../admin/",
        "an encoded path traversal" => "https://www.fanaticanimestore.com/%2e%2e%2fadmin/",
        "a slug with a dot" => "https://www.fanaticanimestore.com/robots.txt",
        "a URL containing a space" => "https://www.fanaticanimestore.com/pre order x/",
        "two URLs on two lines" => "https://www.fanaticanimestore.com/pre-order-x/\nhttps://evil.example/",
        "plain text" => "the messmer statue please",
        "a bare scheme" => "https://",
        "an empty value" => "",
        "only white space" => "   \t ",
        "a URL longer than 500 characters" => "https://www.fanaticanimestore.com/#{'a' * 480}/"
      }.each do |description, url|
        it "refuses #{description} with 422: no product, no job, no request" do
          expect { post "/admin/products", params: { url: url } }.not_to change(Product, :count)

          expect(response).to have_http_status(:unprocessable_content)
          expect(alert_text).to be_present
          expect(page.at_css("form[action='/admin/products'] input[name='url']")).to be_present
          expect(enqueued_jobs).to be_empty
          expect_no_supplier_request
        end
      end

      it "accepts a URL of exactly 500 characters and refuses one of 501" do
        prefix = "https://www.fanaticanimestore.com/"
        exactly = "#{prefix}#{'a' * (500 - prefix.length - 1)}/"
        too_long = "#{prefix}#{'a' * (500 - prefix.length)}/"
        expect([ exactly.length, too_long.length ]).to eq([ 500, 501 ])

        post "/admin/products", params: { url: too_long }
        expect(response).to have_http_status(:unprocessable_content)
        expect(alert_text).to eq("The URL is too long.")
        expect(Product.count).to eq(0)

        post "/admin/products", params: { url: exactly }
        expect(response).to have_http_status(:found)
        expect(Product.count).to eq(1)
      end

      it "explains why the URL was refused" do
        post "/admin/products", params: { url: "" }
        expect(alert_text).to eq("Enter the URL of a supplier product page.")

        post "/admin/products", params: { url: "https://evil.example.com/pre-order-x/" }
        expect(alert_text).to eq("The URL does not belong to a product page of a supported, active supplier.")
      end

      it "refuses a missing url parameter and a url that is not a string" do
        post "/admin/products"
        expect(response).to have_http_status(:unprocessable_content)

        post "/admin/products", params: { url: [ messmer_url ] }
        expect(response).to have_http_status(:unprocessable_content)

        post "/admin/products", params: { url: { href: messmer_url } }
        expect(response).to have_http_status(:unprocessable_content)

        expect(Product.count).to eq(0)
        expect(enqueued_jobs).to be_empty
      end

      it "shows the refused URL again without running it as markup" do
        post "/admin/products", params: { url: %(https://evil.example/"><script>alert(1)</script>) }

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).not_to include("<script>alert(1)</script>")
        expect(page.at_css("input[name='url']")["value"]).to eq(%(https://evil.example/"><script>alert(1)</script>))
      end

      it "refuses the product URL of an inactive supplier" do
        fnc.update!(active: false)

        expect { post "/admin/products", params: { url: messmer_url } }.not_to change(Product, :count)

        expect(response).to have_http_status(:unprocessable_content)
        expect(alert_text).to eq("The URL does not belong to a product page of a supported, active supplier.")
        expect(enqueued_jobs).to be_empty
        expect_no_supplier_request
      end

      it "refuses every URL when no supplier is configured" do
        Supplier.destroy_all

        post "/admin/products", params: { url: messmer_url }

        expect(response).to have_http_status(:unprocessable_content)
        expect(Product.count).to eq(0)
        expect(enqueued_jobs).to be_empty
      end

      it "does not accept the URL of one supplier for another supplier's host" do
        create(:supplier, slug: "other", name: "Other Supplier", base_url: "https://www.other-statues.example")

        post "/admin/products", params: { url: "https://www.other-statues.example/shop-all/" }
        expect(response).to have_http_status(:unprocessable_content)

        post "/admin/products", params: { url: "https://www.other-statues.example/some-statue/" }
        expect(response).to have_http_status(:found)
        expect(Product.last).to have_attributes(source_url: "https://www.other-statues.example/some-statue/")
        expect(Product.last.supplier.slug).to eq("other")
      end
    end
  end

  describe "POST /admin/products/:id/refetch" do
    it "enqueues a fetch of the product and marks the request" do
      product = create_messmer

      expect { post "/admin/products/#{product.id}/refetch" }.to have_enqueued_job(ProductFetchJob).with(product.id, recheck_images: false).exactly(:once)

      expect(response).to redirect_to("/admin/products/#{product.id}")
      expect(flash[:notice]).to eq("Re-fetching product details from the supplier…")
      expect(product.reload.refetch_requested_at).to eq(now)
      expect_no_supplier_request
    end

    it "keeps the extracted data until the job has run" do
      product = create_messmer
      before_state = [ product.attributes.except("refetch_requested_at", "updated_at"), product.variants.map(&:attributes), product.images.map(&:attributes) ]

      post "/admin/products/#{product.id}/refetch"
      product.reload

      expect([ product.attributes.except("refetch_requested_at", "updated_at"), product.variants.map(&:attributes), product.images.map(&:attributes) ]).to eq(before_state)
      follow_redirect!
      expect(page_text).to include("Re-fetching product details from the supplier…", "fetching…")
    end

    it "works for a failed product" do
      product = create_failed

      expect { post "/admin/products/#{product.id}/refetch" }.to have_enqueued_job(ProductFetchJob).with(product.id, recheck_images: false)

      expect(product.reload).to have_attributes(extraction_status: "failed", refetch_requested_at: now)
    end

    it "answers 404 for an unknown product and enqueues nothing" do
      post "/admin/products/#{(Product.maximum(:id) || 0) + 1}/refetch"

      expect(response).to have_http_status(:not_found)
      expect(enqueued_jobs).to be_empty
    end

    it "is not reachable with GET" do
      product = create_messmer

      get "/admin/products/#{product.id}/refetch"

      expect(response).to have_http_status(:not_found)
      expect(enqueued_jobs).to be_empty
    end
  end

  describe "POST /admin/products/:id/retry_images" do
    it "enqueues a fetch that verifies the gallery again" do
      product = create_messmer

      expect { post "/admin/products/#{product.id}/retry_images" }.to have_enqueued_job(ProductFetchJob).with(product.id, recheck_images: true).exactly(:once)

      expect(response).to redirect_to("/admin/products/#{product.id}")
      expect(flash[:notice]).to eq("Re-fetching the product and verifying its gallery again…")
      expect(product.reload.refetch_requested_at).to eq(now)
      expect(product.images.count).to eq(2)
      expect_no_supplier_request
    end

    it "answers 404 for an unknown product and enqueues nothing" do
      post "/admin/products/#{(Product.maximum(:id) || 0) + 1}/retry_images"

      expect(response).to have_http_status(:not_found)
      expect(enqueued_jobs).to be_empty
    end
  end

  describe "POST /admin/products/:id/reparse" do
    context "without a stored snapshot" do
      it "shows an error, enqueues nothing and leaves the extracted data untouched" do
        product = create_messmer
        ignored = %w[last_error updated_at]
        before_state = [ product.attributes.except(*ignored), product.variants.map(&:attributes), product.images.map(&:attributes), product.changes_log.map(&:attributes) ]

        post "/admin/products/#{product.id}/reparse"

        expect(response).to redirect_to("/admin/products/#{product.id}")
        expect(flash[:alert]).to eq("Parser run failed: No stored snapshot to parse")
        expect(enqueued_jobs).to be_empty
        expect_no_supplier_request
        product.reload
        expect([ product.attributes.except(*ignored), product.variants.map(&:attributes), product.images.map(&:attributes), product.changes_log.map(&:attributes) ]).to eq(before_state)
        expect(ProductSnapshot.count).to eq(0)

        follow_redirect!
        expect(response).to have_http_status(:ok)
        expect(alert_text).to eq("Parser run failed: No stored snapshot to parse")
        expect(notice_text).to be_nil
      end

      # Acceptance requirement: "reparse without a stored snapshot shows an error and changes nothing".
      it "does not modify a published product at all" do
        product = create_messmer
        before_attributes = product.reload.attributes.except("updated_at")

        post "/admin/products/#{product.id}/reparse"

        expect(flash[:alert]).to eq("Parser run failed: No stored snapshot to parse")
        expect(changed_attributes(product, before_attributes)).to eq({})
      end

      # Acceptance requirement: "reparse without a stored snapshot shows an error and changes nothing".
      it "does not modify a product that is still pending" do
        product = create_pending(refetch_requested_at: nil)
        before_attributes = product.reload.attributes.except("updated_at")

        post "/admin/products/#{product.id}/reparse"

        expect(flash[:alert]).to eq("Parser run failed: No stored snapshot to parse")
        expect(changed_attributes(product, before_attributes)).to eq({})
      end
    end

    context "with a stored snapshot" do
      let(:product) do
        create(:product, supplier: fnc, external_id: fnc_id("messmer"), source_url: fnc_url("messmer"), original_title: nil, first_seen_at: t0, last_seen_at: t0)
      end

      before { ProductSnapshot.store!(product, fnc_source("messmer")) }

      it "runs the parser on the snapshot without contacting the supplier" do
        post "/admin/products/#{product.id}/reparse"

        expect(response).to redirect_to("/admin/products/#{product.id}")
        expect(flash[:alert]).to be_nil
        expect(flash[:notice]).to match(/\AParser re-run on the stored snapshot: created \(0 change\(s\)\)\.\z/)
        expect_no_supplier_request
        expect(enqueued_jobs).to be_empty

        product.reload
        expect(product).to be_published
        expect(product.extraction_status).to be_in(%w[complete partial])
        expect(product.original_title).to be_present
        expect(product.published_at).to eq(now)
        expect(product.variants).not_to be_empty
        expect(product.images).not_to be_empty
        expect(ProductSnapshot.where(product: product).count).to eq(1)

        follow_redirect!
        expect(response).to have_http_status(:ok)
        expect(page.at_css("h1").text).to eq(product.original_title)
      end

      it "reports an unchanged result when the parser is run a second time" do
        post "/admin/products/#{product.id}/reparse"
        content_changed_at = product.reload.content_changed_at

        travel 1.hour
        post "/admin/products/#{product.id}/reparse"

        expect(flash[:notice]).to eq("Parser re-run on the stored snapshot: unchanged (0 change(s)).")
        expect(product.reload.content_changed_at).to eq(content_changed_at)
        expect_no_supplier_request
      end
    end

    # A re-parse is not a reading of the supplier: the page goes on saying
    # when the listing was last read, and that its last reading failed.
    context "after a reading that failed" do
      def last_scraped = page.at_xpath("//dt[normalize-space()='Last scraped']/following-sibling::dd/time")&.[]("datetime")

      let(:product) do
        create_messmer.tap do |product|
          product.update!(consecutive_failures: 2, last_error: { "class" => "Http::StatusError", "message" => "HTTP 503 from supplier", "at" => "2026-11-20T15:00:00Z", "status" => 503 })
        end
      end

      it "keeps the time of the last reading and the failed fetch on the page" do
        ProductSnapshot.store!(product, fnc_source("messmer"))

        post "/admin/products/#{product.id}/reparse"
        follow_redirect!

        expect(notice_text).to start_with("Parser re-run on the stored snapshot: updated")
        expect(last_scraped).to eq("2026-11-20T12:00:00Z")
        expect(page_text).to include("Last fetch failed (2 consecutive failures, 2026-11-20T15:00:00Z): HTTP 503 from supplier")
        expect(page_text).to include(%("Re-run parser" parses this snapshot again), %(It does not read the supplier: "Last scraped", a failed fetch and a delisting stay as they are.))
        expect(page.at_css("form[action='/admin/products/#{product.id}/reparse'] button")["title"]).to include("The time of the last reading stays.")
        expect_no_supplier_request
      end

      it "shows a parser that cannot read the snapshot as an error, and records nothing on the product" do
        ProductSnapshot.store!(product, Suppliers::ProductSource.new(url: messmer_url, body: "<html><body>No product here</body></html>", status: 200, auxiliary: {}, fetched_at: t0))
        before_attributes = product.reload.attributes.except("updated_at")

        post "/admin/products/#{product.id}/reparse"

        expect(flash[:alert]).to start_with("Parser run failed: ")
        expect(changed_attributes(product, before_attributes)).to eq({})
        follow_redirect!
        expect(last_scraped).to eq("2026-11-20T12:00:00Z")
        expect(page_text).to include("Last fetch failed (2 consecutive failures, 2026-11-20T15:00:00Z): HTTP 503 from supplier")
        expect_no_supplier_request
      end
    end

    it "answers 404 for an unknown product" do
      post "/admin/products/#{(Product.maximum(:id) || 0) + 1}/reparse"

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "PATCH /admin/products/:id/review" do
    it "marks the product as reviewed" do
      product = create_messmer

      patch "/admin/products/#{product.id}/review"

      expect(response).to redirect_to("/admin/products/#{product.id}")
      expect(flash[:notice]).to eq("Normalised data marked as reviewed.")
      expect(product.reload).to have_attributes(needs_review: false, reviewed_at: now)
      expect(enqueued_jobs).to be_empty
    end

    it "changes nothing else on the product" do
      product = create_messmer
      ignored = %w[needs_review reviewed_at updated_at]
      before_state = product.attributes.except(*ignored)

      patch "/admin/products/#{product.id}/review"

      expect(product.reload.attributes.except(*ignored)).to eq(before_state)
      expect(product.warnings.size).to eq(2)
    end

    it "shows the product as reviewed and removes it from the review list" do
      product = create_messmer

      patch "/admin/products/#{product.id}/review"
      follow_redirect!

      expect(page_text).to include("Normalised data marked as reviewed.", "reviewed")
      expect(page_text).not_to include("needs review")
      expect(page.at_css("form[action='/admin/products/#{product.id}/review?state=reopen']")).to be_present

      get "/admin/products", params: { flag: "needs_review" }
      expect(listed_titles).to eq([])
    end

    it "flags the product for review again with state=reopen" do
      product = create_messmer
      product.update!(needs_review: false, reviewed_at: t0)

      patch "/admin/products/#{product.id}/review", params: { state: "reopen" }

      expect(response).to redirect_to("/admin/products/#{product.id}")
      expect(flash[:notice]).to eq("Product flagged for review.")
      expect(product.reload).to have_attributes(needs_review: true, reviewed_at: nil)
    end

    it "treats any other state as a review" do
      product = create_messmer

      patch "/admin/products/#{product.id}/review", params: { state: "anything" }

      expect(product.reload).to have_attributes(needs_review: false, reviewed_at: now)
    end

    it "answers 404 for an unknown product" do
      patch "/admin/products/#{(Product.maximum(:id) || 0) + 1}/review"

      expect(response).to have_http_status(:not_found)
    end

    it "is not reachable with GET or POST" do
      product = create_messmer

      get "/admin/products/#{product.id}/review"
      expect(response).to have_http_status(:not_found)
      post "/admin/products/#{product.id}/review"
      expect(response).to have_http_status(:not_found)

      expect(product.reload).to have_attributes(needs_review: true, reviewed_at: nil)
    end
  end

  describe "routes that do not exist" do
    it "offers no way to edit or delete a product" do
      product = create_messmer

      delete "/admin/products/#{product.id}"
      expect(response).to have_http_status(:not_found)
      patch "/admin/products/#{product.id}", params: { product: { original_title: "changed" } }
      expect(response).to have_http_status(:not_found)
      put "/admin/products/#{product.id}", params: { product: { original_title: "changed" } }
      expect(response).to have_http_status(:not_found)
      get "/admin/products/#{product.id}/edit"
      expect(response).to have_http_status(:not_found)

      expect(product.reload.original_title).to eq("Alpha Messmer Statue")
    end
  end
end
