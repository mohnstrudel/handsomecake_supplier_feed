require "rails_helper"

# The import dashboard, the History tab of a product and the franchise directory.
RSpec.describe "Admin shop import", type: :request do
  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:supplier) { create(:fnc_supplier) }
  let(:attributes) do
    {
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6",
      release_date: Date.new(2027, 6, 30), release_date_precision: "day"
    }
  end
  let(:admin) { create(:admin_user, password: AdminHelpers::ADMIN_PASSWORD) }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
    sign_in_admin(admin)
  end

  def listing(**changes) = supplier_listing(**attributes, **changes)
  def other_listing(number, **changes) = listing(external_id: number.to_s, source_url: "https://www.fanaticanimestore.com/p#{number}/", **changes)
  def page = Nokogiri::HTML(response.body)
  def page_text = page.text.squish
  def alert_text = page.at_css("[role='alert']")&.text&.strip
  def notice_text = page.at_css("[role='status']")&.text&.strip
  def rows = page.css("table tbody tr").map { |row| row.text.squish }
  def bloodborne = { "product_analysis" => openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge("franchise" => "Bloodborne", "characters" => [ { "name" => "The Hunter", "confidence" => "high" } ]))),
                     "franchise_resolution" => openai_http(openai_answer({ "match" => nil, "short_name" => "Bloodborne", "confidence" => "high" })) }

  describe "the dashboard" do
    it "needs a signed-in administrator" do
      delete admin_logout_path

      [ admin_imports_path, admin_franchises_path, history_admin_product_path(listing) ].each do |path|
        get path
        expect(response).to redirect_to(admin_login_path)
      end
    end

    it "is empty before anything was prepared, and counts the listings that wait" do
      listing
      other_listing(2, original_title: "Not extracted", extraction_status: "pending", published_at: nil)

      get admin_imports_path

      expect(response).to have_http_status(:ok)
      expect(page_text).to include("1 supplier listing not prepared", "No prepared product.", "No AI at the moment: the AI is switched off in the settings (IMPORT_AI_ENABLED). Costs and budgets")
      expect(page.at_css("#model-work a[href='/admin#ai']").text).to eq("Costs and budgets")
      expect(a_request(:any, //)).not_to have_been_made
    end

    # docs/SHOPIFY.md, "Stock": what the database knows; reading the shop again is a job.
    it "counts the variants not at the stock rule's number and the closed listings, and reads the shop's stock in a job" do
      kept = stocked_product(skus: %w[messmer-regular messmer-deluxe], origin: "created", managed: true)
      kept.shop_variants.each { |variant| started_with(variant) }
      shop_stated(kept.shop_variants.first, 0)
      closed = stocked_product(skus: [ "light-yagami" ], origin: "created", managed: true, listing: { availability: "discontinued" })
      started_with(closed.shop_variants.sole)

      get admin_imports_path

      expect(page.at_css("#stock").text.squish).to include(
        "1 variants not at the rule's number", "1 products with a closed or gone listing", "3 of 3 variants kept by the import, 2 of them not read"
      )

      post reconcile_stock_admin_imports_path
      expect(response).to redirect_to(admin_imports_path)
      expect(enqueued_jobs.map { |job| job["job_class"] }).to eq([])

      with_env("SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN) do
        expect { post reconcile_stock_admin_imports_path }.to have_enqueued_job(StockReconciliationJob)
        follow_redirect!
        expect(notice_text).to eq("Reading the shop's stock of every variant… Nothing is written. The numbers here follow once the job is done.")
      end
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "lists prepared products with state, SKUs, price and what is open, and filters them" do
      ready = prepare(listing).prepared
      stub_openai_pipeline(bloodborne)
      review = prepare(other_listing(2, franchise: nil, character: "The Hunter", original_title: "Bloodborne The Hunter 1/6")).prepared
      paused = Imports::Intake.call(other_listing(3, character: "Malenia", original_title: "Elden Ring Malenia 1/6"))
      Imports::Decisions.new(paused, by: admin.email).pause
      other_listing(4, character: "Radahn")

      get admin_imports_path

      expect(page_text).to include("1 supplier listing not prepared", "Taken in 1", "Review 1", "Ready 1", "Franchises (1 to confirm)")
      expect(page.css("select[name='hold'] option").map(&:text)).to include("Paused (1)")
      expect(rows.size).to eq(3)
      expect(rows.find { |row| row.include?(ready.title) }).to include("ready", ready.variants.first.sku, ready.import_key, "Elden Ring")
      expect(rows.find { |row| row.include?("The Hunter") }).to include("review", "Bloodborne proposed", "Franchise not confirmed")
      expect(page.at_css("td[data-cell='product'] > a[href='#{admin_product_preparation_path(ready.supplier_product)}']").text).to eq(ready.title)

      get admin_imports_path(state: "review")
      expect(rows.sole).to include(review.import_key)
      get admin_imports_path(hold: "paused")
      expect(rows.sole).to include(paused.import_key, "paused")
      get admin_imports_path(q: ready.variants.first.sku.downcase)
      expect(rows.sole).to include(ready.import_key)
      get admin_imports_path(q: "100%_nothing", state: "nonsense", hold: [ "x" ], page: "-3")
      expect(response).to have_http_status(:ok)
      expect(page_text).to include("No prepared product matches.")
    end

    # Owner, 2026-12-11 (#57): a product the review left few images of waits for a person.
    it "counts a product the review left few images of under review, with what is open" do
      stub_openai_pipeline("content_review" => openai_review(1 => "approved", 2 => [ "excluded", "exposed_genitals" ]))
      held = prepare(listing).prepared

      get admin_imports_path

      expect(page_text).to include("Review 1", "Ready 0")
      expect(rows.sole).to include(held.import_key, "review", "Few images left")
      get admin_imports_path(state: "review")
      expect(rows.sole).to include(held.import_key)
    end

    it "filters by whether a product is in the shop, together with the other filters" do
      world = shop_in_every_state

      { "yes" => 7, "created" => 2, "existing" => 5, "open" => 3, "no" => 6 }.each do |shop, count|
        get admin_imports_path(shop: shop)

        expect(rows.size).to eq(count), "shop=#{shop} listed #{rows.size} rows"
        expect(page.at_css("select[name='shop'] option[selected]")["value"]).to eq(shop)
        expect(page.css("a").map(&:text)).to include("Clear all")
      end
      get admin_imports_path(shop: "open", state: "ready")
      expect(rows.sole).to include(world[:blocked_now].import_key)
      get admin_imports_path(shop: "no", state: "excluded")
      expect(rows.sole).to include(world[:excluded_alone].import_key)
      get admin_imports_path(shop: "created", q: world[:fresh].import_key)
      expect(page_text).to include("No prepared product matches.")
      [ "maybe", [ "yes" ] ].each do |value|
        get admin_imports_path(shop: value)

        expect(response).to have_http_status(:ok)
        expect(rows.size).to eq(13)
      end
      expect(a_request(:any, //)).not_to have_been_made
    end

    describe "the small image of each product" do
      # A prepared product whose gallery has one image per status, in this order.
      def prepared_with_images(title, *statuses, thumbnails: true)
        product = create(:product, :published, supplier: supplier, original_title: title)
        prepared = create(:prepared_product, supplier_product: product, title: title, state: "review")
        statuses.each_with_index do |status, index|
          image = create(:product_image, product: product, position: index,
                                         thumbnail_url: ("https://cdn11.bigcommerce.com/s-x/images/stencil/320w/products/#{product.id}/#{index}/#{status}.jpg?c=2" if thumbnails))
          create(:prepared_image, prepared_product: prepared, product_image: image, position: index, status: status, reviewed_status: status)
        end
        prepared
      end

      def image_cell(prepared) = page.css("table tbody tr").find { |row| row.text.include?(prepared.title) }.at_css("td:nth-child(1)")
      def urls(prepared) = prepared.images.flat_map { |image| [ image.product_image.thumbnail_url, image.product_image.original_url ] }.compact

      it "is the first approved image, linked to the product's page" do
        pictured = prepared_with_images("Pictured Statue", "excluded", "approved", "approved")
        unsized = prepared_with_images("Statue Without A Thumbnail", "approved", thumbnails: false)

        get admin_imports_path

        expect(response).to have_http_status(:ok)
        first_approved = pictured.images.second.product_image
        expect_thumbnail(image_cell(pictured), first_approved.thumbnail_url)
        expect(image_cell(pictured).at_css("a[tabindex='-1']")["href"]).to eq(admin_product_preparation_path(pictured.supplier_product))
        expect(response.body).not_to include(*(urls(pictured) - [ first_approved.thumbnail_url ]))
        # Without a thumbnail the "Prepared data" tab shows the original file; so does the list.
        expect_thumbnail(image_cell(unsized), unsized.images.sole.product_image.original_url)
        expect(page.at_css("table thead th:nth-child(1)")["data-cell"]).to eq("picture")
        expect(a_request(:any, //)).not_to have_been_made
      end

      it "is the placeholder for a product without an approved image, whose images appear nowhere in the page" do
        undecided = prepared_with_images("Undecided Statue", "manual_review")
        # The listing's own thumbnail is the same file: the list does not fall back to it.
        undecided.supplier_product.update!(thumbnail_url: undecided.images.sole.product_image.thumbnail_url)
        left_out = prepared_with_images("Left Out Statue", "excluded")
        none = prepared_with_images("Statue Without Images")

        get admin_imports_path

        [ undecided, left_out, none ].each { |prepared| expect_placeholder(image_cell(prepared)) }
        expect(response.body).not_to include(*urls(undecided), *urls(left_out))
        expect(page.css("[data-controller='preview']")).to be_empty
      end

      # The grid enlarges a picture to the card's width (#77, PR 3). Of an excluded product the list keeps the small
      # picture it had on main, and the grid shows the placeholder: nothing shows a product excluded for its content
      # large (AGENTS.md). One markup serves both layouts, so the picture stands only inside what the grid hides.
      it "stays small for an excluded product: the grid shows the placeholder, and nothing the grid displays names the picture" do
        excluded = prepared_with_images("Excluded Statue", "approved")
        excluded.update!(state: "excluded")
        ruled_out = prepared_with_images("Ruled Out Statue", "approved")
        ruled_out.update!(hold: "excluded")
        shown = prepared_with_images("Shown Statue", "approved")

        get admin_imports_path

        [ excluded, ruled_out ].each do |prepared|
          cell = image_cell(prepared)
          url = prepared.images.sole.product_image.thumbnail_url
          holder = cell.at_css("[data-controller='preview']")
          expect(css_classes(holder)).to eq(%w[thumb cards:hidden])
          expect(holder.css("img").map { |image| image["src"] }).to eq([ url, url ])
          expect(css_classes(cell.at_css("span.thumb-empty"))).to eq(%w[thumb thumb-empty hidden cards:block])
          # What the grid displays: the cell without what `cards:hidden` takes out of it.
          in_grid = cell.dup
          in_grid.css("[class~='cards:hidden']").each(&:remove)
          expect(in_grid.css("img")).to be_empty
          expect(in_grid.to_html).not_to include(url)
          expect(in_grid.at_css("[data-controller='preview']")).to be_nil
        end
        # Any other product keeps its picture in both layouts.
        expect_thumbnail(image_cell(shown), shown.images.sole.product_image.thumbnail_url)
        expect(image_cell(shown).at_css(".thumb-empty, [class~='cards:hidden']")).to be_nil
      end

      it "is read for the whole page at once, not once per row" do
        prepared_with_images("First Statue", "approved")
        get admin_imports_path
        one_row = count_queries { get admin_imports_path }

        prepared_with_images("Second Statue", "manual_review", "approved")
        prepared_with_images("Third Statue", "excluded")

        expect(count_queries { get admin_imports_path }).to eq(one_row)
        expect(page.css("table tbody tr").size).to eq(3)
      end

      # The sentence of a reason (PlainWords) asks for nothing else in a list (#118).
      it "asks nothing more for a row whose reason names variants, another product or a photo" do
        reasons = {
          "variant_values_missing" => "\"C\" has no edition, which other variants have.", "no_approved_image" => "None of the 1 images is approved.",
          "possible_duplicate" => PlainWordsExamples::REASONS["possible_duplicate"].first, "successor_undecided" => PlainWordsExamples::REASONS["successor_undecided"].first
        }
        rows = lambda do |code|
          prepared = prepared_with_images("Statue #{code} #{PreparedProduct.count}", "approved")
          listed = create(:product_variant, product: prepared.supplier_product, name: "C #{prepared.id}")
          variant = prepared.variants.create!(variant_key: "c", name: "C", position: 0)
          variant.sources.create!(product_variant: listed, role: "base")
          prepared.update_columns(state: "review", review_reasons: [ { "code" => code, "detail" => reasons.fetch(code), "step" => "variants" } ])
        end
        reasons.each_key { |code| rows.call(code) }
        get admin_imports_path
        once = count_queries { get admin_imports_path }

        reasons.each_key { |code| rows.call(code) }

        expect(count_queries { get admin_imports_path }).to eq(once)
        expect(page.css("table tbody tr").size).to eq(8)
      end
    end

    # What the model work cost is on the dashboard (#77, PR 2;
    # spec/requests/admin/dashboard_spec.rb, "AI usage & cost").
    it "says nothing about the model work while it is on and both budgets have room" do
      prepare(listing)

      with_env("IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY, "AI_DAILY_BUDGET_USD" => "2", "AI_MONTHLY_BUDGET_USD" => "30") do
        get admin_imports_path
      end

      expect(response).to have_http_status(:ok)
      expect(AiRequest.paid.sum(:estimated_cost)).to be_positive
      expect(page.at_css("#model-work")).to be_nil
      expect(page_text).not_to include("Model cost", "Model work", "budget is used up", "Costs and budgets")
    end

    it "says in one line that a model budget is used up, and where the costs are" do
      on = { "IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY }
      create(:ai_request, estimated_cost: "3")

      with_env(on.merge("AI_DAILY_BUDGET_USD" => "3", "AI_MONTHLY_BUDGET_USD" => "30")) { get admin_imports_path }

      expect(page.at_css("#model-work").text.squish).to eq("The daily model budget is used up (3.00 USD). Costs and budgets")
      expect(page.at_css("#model-work a")["href"]).to eq("/admin#ai")

      with_env(on.merge("AI_DAILY_BUDGET_USD" => "3.01", "AI_MONTHLY_BUDGET_USD" => "3")) { get admin_imports_path }

      expect(page.at_css("#model-work").text.squish).to eq("The monthly model budget is used up (3.00 USD). Costs and budgets")

      with_env(on.merge("AI_DAILY_BUDGET_USD" => "3.01", "AI_MONTHLY_BUDGET_USD" => "30")) { get admin_imports_path }

      expect(page.at_css("#model-work")).to be_nil
      expect(a_request(:any, //)).not_to have_been_made
    end

    # The dashboard says "no budget" of a limit of 0 (spec/requests/admin/dashboard_spec.rb). So does this line: a
    # budget of 0.00 USD is not one that is used up. One helper words both (Admin::DashboardHelper#budget_stop).
    it "says of a limit of 0 that model work has no budget, as the dashboard does, and never that 0.00 USD are used up" do
      on = { "IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY }

      with_env(on.merge("AI_DAILY_BUDGET_USD" => "0", "AI_MONTHLY_BUDGET_USD" => "30")) { get admin_imports_path }

      expect(page.at_css("#model-work").text.squish).to eq("Model work has no budget: the daily model budget is 0. Costs and budgets")
      expect(page.at_css("#model-work a")["href"]).to eq("/admin#ai")

      with_env(on.merge("AI_DAILY_BUDGET_USD" => "3", "AI_MONTHLY_BUDGET_USD" => "0")) { get admin_imports_path }

      expect(page.at_css("#model-work").text.squish).to eq("Model work has no budget: the monthly model budget is 0. Costs and budgets")
      expect(page_text).not_to include("used up", "0.00 USD")

      with_env(on.merge("AI_DAILY_BUDGET_USD" => "0", "AI_MONTHLY_BUDGET_USD" => "30")) { get admin_root_path }

      expect(Nokogiri::HTML(response.body).at_css("#ai-today").text.squish).to eq("Today 0.0000 USD no budget")
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "names why model work is off before a budget that is used up" do
      create(:ai_request, estimated_cost: "3")

      with_env("AI_DAILY_BUDGET_USD" => "3", "AI_MONTHLY_BUDGET_USD" => "30") { get admin_imports_path }

      expect(page.at_css("#model-work").text.squish).to eq("No AI at the moment: the AI is switched off in the settings (IMPORT_AI_ENABLED). Costs and budgets")
    end
  end

  # The redesign of the list (#77, PR 3; owner, decisions S to Z).
  describe "the status bar, the filters and the list" do
    let(:now) { Time.utc(2026, 12, 18, 10, 0) }

    around { |example| travel_to(now) { example.run } }

    def tabs = page.css("nav.tabs a").to_h { |tab| [ tab.children.first.text.strip, [ tab.at_css(".tab-count").text.to_i, tab["href"], tab["aria-current"] ] ] }
    def chips = page.css("a.chip").to_h { |chip| [ chip["id"], [ chip.text.squish, chip["href"] ] ] }
    def query(href) = Rack::Utils.parse_query(URI(href).query.to_s)
    def row(text) = page.css("table tbody tr").find { |tr| tr.text.include?(text) }
    def cells(text) = row(text).css("td").to_h { |cell| [ cell["data-cell"], cell ] }

    def prepared(title, state: "review", reviews: [], exclusions: [], **attributes)
      create(:prepared_product, supplier_product: create(:product, :published, supplier: supplier), title: title, state: state,
                                review_reasons: reviews, exclusion_reasons: exclusions, **attributes)
    end

    it "counts on each tab what its address lists, also within a search" do
      world = shop_in_every_state(now: now)
      world[:fresh].update!(title: "Chainsaw Man - Reze")
      world[:ready_new].update!(title: "Reze again")

      get admin_imports_path
      expect(tabs.transform_values(&:first)).to eq("All" => 13, "Taken in" => 1, "Waiting" => 1, "Failed" => 1, "Review" => 3, "Ready" => 5, "Excluded" => 2)
      expect(tabs["All"].last).to eq("true")
      expect(tabs.values.map { |_, href, _| href }.first(2)).to eq([ "/admin/imports", "/admin/imports?state=new" ])

      get admin_imports_path(q: "reze", state: "ready")
      counted = tabs
      expect(counted.transform_values(&:first)).to eq("All" => 2, "Taken in" => 1, "Waiting" => 0, "Failed" => 0, "Review" => 0, "Ready" => 1, "Excluded" => 0)
      expect(counted["Ready"].last).to eq("true")
      counted.each_value do |count, href, _|
        get href
        expect(rows.size).to eq(count), href
        expect(query(href)["q"]).to eq("reze")
      end
      expect(page.css("nav.tabs a").map { |tab| tab["data-turbo-frame"] }.uniq).to eq([ "_top" ])
    end

    it "shows a chip for every filter, also the scheduled run's three with their words, each removing its filter alone" do
      prepared("Paused Statue", hold: "paused")
      params = { q: "statue", hold: "paused", successor: "proposed", shop: "no", draft: "would_create", stock: "lowers", activation: "would_activate", letters: "unexplained", state: "review" }

      get admin_imports_path(params)

      expect(chips.transform_values(&:first)).to eq(
        "q-filter" => "Remove filter Search: statue", "hold-filter" => "Remove filter Hold: Paused", "successor-filter" => "Remove filter Successor: proposed",
        "shop-filter" => "Remove filter Shop: Not in the shop", "draft-filter" => "Remove filter Scheduled draft: would be created",
        "stock-filter" => "Remove filter Stock: would be lowered", "activation-filter" => "Remove filter Scheduled activation: would be activated",
        "letters-filter" => "Remove filter Letters: Letters not explained in the shop"
      )
      all = params.transform_keys(&:to_s)
      chips.each { |id, (_, href)| expect(query(href)).to eq(all.except(id.delete_suffix("-filter"))), id }
      expect(page.at_css("a.chip").parent.css("a").map(&:text).last).to eq("Clear all")
      expect(page.css("a").find { |link| link.text == "Clear all" }["href"]).to eq("/admin/imports")
      expect(chips.values.map { |_, href| href }.join).not_to include("page=")
    end

    it "keeps the search, the state and the scheduled run's filters in a form outside the frame, with More filters" do
      prepared("Paused Statue", hold: "paused")
      prepared("Another Paused", hold: "paused")

      get admin_imports_path(state: "ready", draft: "would_create", hold: "paused", q: "statue")
      form = page.at_css("form[action='/admin/imports']")

      expect([ form["method"], form["data-turbo-frame"], form["data-turbo-action"], form["data-controller"] ]).to eq(%w[get prepared advance autosubmit])
      expect(form.ancestors("turbo-frame")).to be_empty
      expect(form.css("input[type='hidden']").to_h { |field| [ field["name"], field["value"] ] }).to eq("state" => "ready", "draft" => "would_create")
      expect(form.at_css("input[name='q']").to_h).to include("value" => "statue", "data-action" => "input->autosubmit#later", "placeholder" => "Title, character, SKU or key")
      more = form.at_css("details.disclosure")
      expect(more["open"]).to be_nil
      expect(more.at_css("summary").text.squish).to eq("More filters (1 set)")
      # The form stays when the frame loads: its controller counts these fields again before it submits.
      expect(more.at_css("summary [data-autosubmit-target='count']").text).to eq(" (1 set)")
      expect(form.css("[data-autosubmit-target='field']").map { |field| field["name"] }).to eq(%w[hold successor shop letters])
      expect(more.css("select").map { |select| select["name"] }).to eq(%w[hold successor shop letters])
      expect(more.css("select[name='hold'] option").map(&:text)).to eq([ "With or without hold", "Paused (2)", "Excluded by a person (0)", "Joined into a product of the shop (0)", "Taken in for the stock only (0)" ])
      expect(more.at_css("select[name='hold'] option[selected]")["value"]).to eq("paused")
      expect(more.css("select[name='shop'] option").map { |option| option["value"] }).to eq([ "", *Admin::ImportList::SHOP_WORDS.keys ])
      expect(more.at_css("input[type='submit']")["value"]).to eq("Apply")
      expect(form.at_css("[data-controller='listview']")).to be_present

      # Each of the four filters the form does not show is kept as a hidden field, so that a search stays on it.
      get admin_imports_path(state: "review", draft: "would_create", stock: "lowers", activation: "would_activate")
      hidden = page.at_css("form[action='/admin/imports']").css("input[type='hidden']")
      expect(hidden.to_h { |field| [ field["name"], field["value"] ] }).to eq("state" => "review", "draft" => "would_create", "stock" => "lowers", "activation" => "would_activate")
      expect(hidden.map { |field| field["id"] }.compact).to be_empty
    end

    it "answers a request of the frame with the list alone, without the bar and its readers" do
      prepared("Framed Statue")
      allow(Stock::Status).to receive(:counts).and_call_original
      allow(Admin::ShopNumbers).to receive(:new).and_call_original

      get admin_imports_path(q: "framed"), headers: { "Turbo-Frame" => "prepared" }

      expect(response).to have_http_status(:ok)
      expect(page.css("h1, form, #model-work, #automation, #stock, #mode")).to be_empty
      expect(page.css("turbo-frame#prepared table tbody tr").size).to eq(1)
      expect(page.at_css("turbo-frame#prepared nav.tabs")).to be_present
      expect(page.at_css("[role='status']").text).to eq("1 result")
      expect(Stock::Status).not_to have_received(:counts)
      expect(Admin::ShopNumbers).not_to have_received(:new)
    end

    describe "the bar" do
      it "says what the scheduled run may write, in two stages, and its last run" do
        get admin_imports_path
        expect(page.at_css("#mode").text.squish).to eq("Scheduled run off")
        expect(page.at_css("#status-run").text.squish).to eq("No run recorded")

        ImportRun.create!(status: "done", stage: "dry_run", trigger: "scheduler", started_at: now - 30.minutes, finished_at: now - 25.minutes, batch_limit: 10,
                          since: Date.new(2026, 12, 10))
        with_env("IMPORT_AUTOMATION" => "dry_run") { get admin_imports_path }
        expect(page.at_css("#mode").text.squish).to eq("Preview only · No Shopify writes")
        expect(page.at_css("#mode a")["href"]).to eq(admin_import_runs_path)
        expect(page.at_css("#status-run").text.squish).to start_with("Last run")
        expect(page.at_css("#status-run time")["datetime"]).to eq((now - 30.minutes).iso8601)
      end

      it "gives the time the shop's stock was last read, the reader's, and says never where it was not read" do
        shop = { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN }
        with_env(shop) { get admin_imports_path }
        expect(page.at_css("#status-shop").text.squish).to eq("Shop stock: never read")
        expect(page.at_css("#stock").text.squish).to include("The shop's stock has not been read yet")

        kept = stocked_product(skus: %w[messmer-regular], origin: "created", managed: true, now: now)
        shop_stated(kept.shop_variants.sole, 2, at: now - 2.hours)
        with_env(shop) { get admin_imports_path }

        expect(page.at_css("#status-shop time")["datetime"]).to eq(Admin::ShopNumbers.new.stock_read_at.utc.iso8601)
        expect(page.at_css("#status-shop time")["datetime"]).to eq((now - 2.hours).iso8601)
        expect(page.at_css("#stock time")["datetime"]).to eq((now - 2.hours).iso8601)
      end

      it "warns of each number of the stock above 0, and of none at 0, each leading into Stock in the shop" do
        get admin_imports_path
        expect(page.css(".list-status a[href='#stock'], .list-status a[href='#stock-levels']")).to be_empty

        kept = stocked_product(skus: %w[messmer-regular messmer-deluxe], origin: "created", managed: true)
        kept.shop_variants.each { |variant| started_with(variant) }
        shop_stated(kept.shop_variants.first, 0)
        closed = stocked_product(skus: [ "light-yagami" ], origin: "created", managed: true, listing: { availability: "discontinued" })
        started_with(closed.shop_variants.sole)

        get admin_imports_path

        warnings = page.css(".list-status a[href^='#']")
        expect(warnings.map { |link| link.text.squish }).to eq([ "1 variant not at the rule's number", "1 product with a closed or gone listing still on offer", "stock unknown for 2 variants" ])
        # To the folded part itself, whose summary every browser shows: an anchor inside closed details is opened on
        # the way by Chromium only.
        expect(warnings.map { |link| link["href"] }.uniq).to eq([ "#stock" ])
        expect(page.at_css("details#stock > summary")).to be_present
        expect(page.at_css("#stock #stock-levels")).to be_present
      end

      it "counts the listings not prepared and links the successors proposed" do
        create(:product, :published, supplier: supplier)
        create_list(:product, 2, :published, supplier: supplier)
        old = prepared("Old Statue", state: "ready")
        fresh = prepared("New Listing", state: "review")
        SuccessorCandidate.create!(prepared_product: old, successor: fresh)

        get admin_imports_path

        expect(page.at_css("#not-prepared").text.squish).to eq("3 supplier listings not prepared")
        link = page.css(".list-status a").find { |anchor| anchor.text == "2 with a successor proposed" }
        expect(link["href"]).to eq(admin_imports_path(successor: "proposed"))
      end
    end

    # Owner, decision T: grey for the owner's switch and a budget of 0, amber for a missing key and a used-up budget.
    it "tones the line on the model work by why it stops" do
      on = { "IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY }
      tone = -> { css_classes(page.at_css("#model-work")) & %w[bg-subtle text-ink bg-review-soft text-review-ink] }

      get admin_imports_path
      expect(tone.call).to eq(%w[bg-subtle text-ink])
      with_env(on.merge("AI_DAILY_BUDGET_USD" => "0")) { get admin_imports_path }
      expect(tone.call).to eq(%w[bg-subtle text-ink])
      with_env("IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => nil) { get admin_imports_path }
      expect(page.at_css("#model-work").text.squish).to eq("No AI at the moment: the AI has no key yet (OPENAI_API_KEY). Costs and budgets")
      expect(tone.call).to eq(%w[bg-review-soft text-review-ink])
      create(:ai_request, estimated_cost: "3")
      with_env(on.merge("AI_DAILY_BUDGET_USD" => "3", "AI_MONTHLY_BUDGET_USD" => "30")) { get admin_imports_path }
      expect(tone.call).to eq(%w[bg-review-soft text-review-ink])
    end

    describe "the folded parts" do
      it "are closed, the scheduled run open while a stop is in force, with the forms they had" do
        with_env("IMPORT_AUTOMATION" => "drafts") { get admin_imports_path }

        expect(page.css("details#automation, details#stock").map { |part| [ part["id"], part["open"], part.at_css("summary").text.squish ] })
          .to eq([ [ "automation", nil, "Scheduled run" ], [ "stock", nil, "Stock in the shop" ] ])
        expect(page.css("#automation form").map { |form| [ form["action"], form["method"], form.at_css("input[name='_method']")&.[]("value") ] })
          .to eq([ [ admin_automation_stop_path, "post", nil ] ])
        expect(page.at_css("#automation button.btn-danger").text).to eq("Stop the scheduled run's writes")
        expect(page.css("#dry-runs a").map { |link| link["href"] }).to eq(%w[would_create would_complete dry_run_blocked nothing_to_send].map { |filter| admin_imports_path(state: "ready", shop: filter) })
        expect(page.css("#stock form").map { |form| [ form["action"], form["method"], form.at_css("button").text ] })
          .to eq([ [ reconcile_stock_admin_imports_path, "post", "Read the shop's stock" ] ])

        AutomationStop.create!(stopped_by: admin.email, created_at: now - 1.hour)
        get admin_imports_path

        expect(page.at_css("details#automation")["open"]).not_to be_nil
        expect(page.at_css("details#stock")["open"]).to be_nil
        expect(page.css("#automation form").map { |form| [ form["action"], form.at_css("input[name='_method']")&.[]("value") ] }).to eq([ [ admin_automation_stop_path, "delete" ] ])
        expect(page.at_css("#automation-stop").text.squish).to include("the scheduled run's writes are stopped")
      end

      it "marks the dry runs' link of the filter that is set" do
        get admin_imports_path(state: "ready", shop: "would_create")

        expect(page.css("#dry-runs a[aria-current='true']").map { |link| link["href"] }).to eq([ admin_imports_path(state: "ready", shop: "would_create") ])
      end
    end

    it "heads the page with its note, its four links and the switch to the supplier catalog" do
      create(:franchise, name: "Proposed", status: "proposed", origin: "model")

      get admin_imports_path(q: "reze", shop: "open", state: "ready")

      expect(page.css("main h1").map(&:text)).to eq([ "Products" ])
      expect(page.at_css("header p").text).to eq("Products as the shop will offer them. Nothing on this list writes to the shop: a push is confirmed on a product's own page.")
      expect(page.css("header a.btn").map { |link| [ link.text, link["href"] ] }).to eq([
        [ "Instructions for descriptions", admin_description_instructions_path ], [ "Franchises (1 to confirm)", admin_franchises_path ],
        [ "Option words", admin_option_words_path ], [ "Discounts", admin_discounts_path ]
      ])
      expect(page.css("header nav.segmented a").map { |link| [ link.text, link["href"], link["aria-current"] ] }).to eq([
        [ "Products", "/admin/imports?q=reze", "true" ], [ "Supplier catalog", "/admin/products?q=reze", nil ]
      ])
    end

    describe "a row" do
      it "names the first reason that is missing, leads to its section, and counts the rest (the brief's example)" do
        product = prepared("Gap Statue", reviews: [ { "code" => "model_concerns", "detail" => "Base looks cropped | b" },
                                                    { "code" => "variant_values_missing", "detail" => "Edition of A" }, { "code" => "sku_incomplete", "detail" => "No edition" } ])

        get admin_imports_path

        page_path = admin_product_preparation_path(product.supplier_product)
        reason = cells("Gap Statue").fetch("reason")
        expect(reason.css("a").map { |link| [ link.text, link["href"], link["title"] ] }).to eq([
          # "+N more" leads to the open points, where the others are listed (#77, PR 4).
          [ "Edition, colour or scale missing", "#{page_path}#shop-entries", "Edition, colour or scale of the variants is not clear." ], [ "+2 more open for Gap Statue", "#{page_path}#open-points", nil ]
        ])
        expect(css_classes(reason.at_css("a"))).to include("text-review-ink")
        action = cells("Gap Statue").fetch("action").at_css("a")
        expect([ action.text.squish, action["href"] ]).to eq([ "Set variant values Gap Statue", "#{page_path}#shop-entries" ])
        expect(row("Gap Statue").css("td").map { |cell| cell["data-cell"] }).to eq(%w[picture product shop state reason price time action])
        # The name's link is kept with the list for back, previous and next on the product's page (owner, decision AB).
        expect(cells("Gap Statue").fetch("product").at_css("a")["data-context-target"]).to eq("link")
        frame = page.at_css("turbo-frame#prepared")
        expect([ frame["data-controller"], frame["data-action"] ]).to eq([ "context", "click->context#follow" ])
      end

      # The review of step 3 of #111: a search for the third SKU listed a product whose row did not show it.
      it "names first the SKU a search found, one of a variant that is not offered too, and leaves the order where the name or the key has it" do
        product = prepared("Facts Statue")
        5.times { |index| create(:prepared_variant, prepared_product: product, sku: "SKU-#{index}-regular") }
        create(:prepared_variant, prepared_product: product, sku: "OLD-9", status: "excluded")
        keys = -> { cells("Facts Statue").fetch("product").at_css(".list-keys") }

        get admin_imports_path(q: "sku-4")
        expect(keys.call.text.squish).to eq("#{product.import_key} · SKU-4-regular · SKU-0-regular · SKU-1-regular +2 more")
        expect(keys.call.css("mark").map(&:text)).to eq([ "SKU-4" ])

        get admin_imports_path(q: "old-9")
        expect([ keys.call.at_css("mark").text, keys.call.text.squish ]).to eq([ "OLD-9", "#{product.import_key} · OLD-9 · SKU-0-regular · SKU-1-regular +3 more" ])

        get admin_imports_path(q: "facts")
        expect([ keys.call.css("mark").size, keys.call.text.squish ]).to eq([ 0, "#{product.import_key} · SKU-0-regular · SKU-1-regular · SKU-2-regular +2 more" ])
      end

      it "closes the panel of the rarer fields when the focus leaves it" do
        get admin_imports_path
        more = page.at_css("form details.list-more")

        expect(more["data-action"].split).to include("focusout->menu#left", "keydown.esc->menu#close")
        expect(more.at_css("[data-menu-target='panel'] select[name='hold']")).to be_present
      end

      # Step 3 of #111: the marker says that a person is asked for something, so it lies on nothing else.
      it "marks a reason a person is asked for, and no exclusion, no wait for the next run and no product that is held" do
        gap = [ { "code" => "variant_values_missing", "detail" => "Edition of A" } ]
        prepared("Gap Statue", reviews: gap)
        prepared("Paused Statue", reviews: gap).update!(hold: "paused")
        prepared("Gone Statue", state: "excluded", exclusions: [ { "code" => "not_a_statue", "detail" => "A poster" } ])
        waits = prepared("Waiting Statue", state: "waiting")
        waits.steps.create!(name: "analysis", status: "blocked", blocked_reason: "waiting_for_content_review")
        failed = prepared("Failed Statue", state: "failed")
        failed.steps.create!(name: "analysis", status: "failed")

        get admin_imports_path

        marks = [ "Gap Statue", "Paused Statue", "Gone Statue", "Waiting Statue", "Failed Statue" ].index_with { |name| cells(name).fetch("reason").css(".mark-wait").size }
        expect(marks).to eq("Gap Statue" => 1, "Paused Statue" => 0, "Gone Statue" => 0, "Waiting Statue" => 0, "Failed Statue" => 1)
        expect([ "Gap Statue", "Paused Statue", "Gone Statue", "Waiting Statue", "Failed Statue" ].map { |name| cells(name).fetch("reason").text.squish }).not_to include("—")
        # A failure says it by a sign and its word, not by its colour.
        expect(cells("Failed Statue").fetch("state").at_css(".badge svg[aria-hidden='true']")).to be_present
      end

      # The screenshots of PR 3 at 1024 and 768 px: a row of blocks said "ready — 390 EUR", the dash of an empty reason
      # between the state and the price. The table keeps the dash in its column; a block and a card leave the cell out.
      it "leaves an empty reason out of a block and a card, and keeps its dash in the table" do
        prepared("Gap Statue", reviews: [ { "code" => "variant_values_missing", "detail" => "Edition of A" } ])
        prepared("Quiet Statue", state: "ready")

        get admin_imports_path

        empty = cells("Quiet Statue").fetch("reason")
        expect(empty.text.squish).to eq("—")
        expect(css_classes(empty)).to include("cards:hidden", "@max-[61rem]/product-list:hidden")
        expect(css_classes(cells("Gap Statue").fetch("reason"))).not_to include("cards:hidden", "@max-[61rem]/product-list:hidden")
      end

      it "shows the product's facts: name, studio and franchise, key, three SKUs and how many more, all of them in the title, the price in EUR" do
        product = prepared("Facts Statue", studio: "Dragon Studio", franchise: Franchise.find_by!(name: "Elden Ring"))
        5.times { |index| create(:prepared_variant, prepared_product: product, sku: "SKU-#{index}", price_eur: BigDecimal(229 + (index * 5))) }

        get admin_imports_path
        product_cell = cells("Facts Statue").fetch("product")

        expect(product_cell.text.squish).to eq("Facts Statue Dragon Studio · Elden Ring #{product.import_key} · SKU-0 · SKU-1 · SKU-2 +2 more")
        expect(product_cell.at_css(".list-keys")["title"]).to eq([ product.import_key, *(0..4).map { |index| "SKU-#{index}" } ].join(" · "))
        expect(cells("Facts Statue").fetch("price").text.squish).to eq("229 – 249 EUR")
        expect(cells("Facts Statue").fetch("state").text.squish).to eq("review")
      end

      # #121: until a franchise is main the rule does not hold, and a row says nothing of it (the example above).
      it "names main or side on a row once a franchise is main: as its franchise, as the product's own word, and side where nobody said" do
        elden = Franchise.find_by!(name: "Elden Ring")
        Franchises::Directory.new.set_standing(elden, "main", by: admin.email)
        prepared("Main Statue", studio: "Dragon Studio", franchise: elden)
        prepared("Apart Statue", franchise: elden, standing: "side")
        prepared("Unsorted Statue", franchise: create(:franchise, name: "New Arrival"))
        prepared("Bare Statue", studio: nil)
        facts = ->(name) { cells(name).fetch("product").text.squish }

        get admin_imports_path

        expect(facts.call("Main Statue")).to start_with("Main Statue Dragon Studio · Elden Ring · main product ")
        expect(facts.call("Apart Statue")).to include("Elden Ring · side product")
        expect(facts.call("Unsorted Statue")).to include("New Arrival · side product")
        expect(facts.call("Bare Statue")).to include("side product")
        expect(shopify_requests).to be_empty
      end

      it "leads a joined product to the product it went into" do
        old = prepared("Old Statue", state: "ready")
        fresh = create(:prepared_product, title: "Joined Listing", state: "excluded", hold: "joined",
                                          exclusion_reasons: [ { "code" => "joined", "detail" => "The listing went into another product of the shop." } ])
        SuccessorCandidate.create!(prepared_product: old, successor: fresh, status: "joined", decided_by: admin.email, decided_at: now, carried_by: "person")

        get admin_imports_path

        joined = cells("Joined Listing")
        expect(joined.fetch("product").at_css("a")["href"]).to eq(admin_product_preparation_path(old.supplier_product))
        expect(joined.fetch("product").text.squish).to include("Joined into Old Statue")
        expect(joined.fetch("state").text.squish).to eq("excluded joined")
        expect(joined.fetch("reason").text.squish).to eq("Joined into another product")
        expect(css_classes(joined.fetch("reason").at_css("a"))).to include("text-error-ink")
      end

      it "says where a product stands in the shop: its status, something open, what its latest dry run would do" do
        world = shop_in_every_state(now: now)
        world[:fresh].shop_pushes.create!(dry_run: true, status: "planned", action: "create", started_by: admin.email,
                                          steps: [ { "name" => "create_product", "status" => "planned" } ], finished_at: now)

        get admin_imports_path
        shop = ->(name) { page.css("table tbody tr").find { |tr| tr.text.include?(world[name].import_key) }.at_css("td[data-cell='shop']") }

        expect(shop.call(:created).text.squish).to eq("Active")
        expect(shop.call(:created).at_css("a")["href"]).to eq("#{admin_product_preparation_path(world[:created].supplier_product)}#shop")
        expect(shop.call(:created).at_css("a")["title"]).to start_with("In the shop: active, read")
        expect(shop.call(:reviewed).text.squish).to eq("Draft Something open")
        expect(shop.call(:relinked).text.squish).to eq("In shop, status not read")
        expect(shop.call(:fresh).text.squish).to eq("In preparation Dry run: would create")
        expect(shop.call(:waiting).text.squish).to eq("In preparation")
        expect(shop.call(:waiting).at_css("a")["title"]).to eq("Not in the shop: in preparation")
        # The scheduled run creates nothing here: no ready product is planned.
        expect(shop.call(:ready_new).text.squish).to eq("Ready, waits for you Scheduled run: its stage creates none")
        expect(css_classes(shop.call(:created).at_css("svg"))).to include("text-success-ink")
        expect(css_classes(shop.call(:waiting).at_css("svg"))).to include("text-info-ink")
      end
    end

    # #158: the words of the supplier catalog, so that the two lists do not say different things about one product.
    it "says of a product that is not in the shop what happens next, as the supplier catalog does, then what its dry run says" do
      planned = ready_unlinked("Planned Statue")
      stuck = ready_unlinked("Stuck Statue").tap { |statue| read_by_run(statue, blocked: "similar_in_shop") }
      lacking = ready_unlinked("Lacking Statue").tap { |statue| read_by_run(statue, noted: "translation_missing") }

      while_creating_drafts do
        get admin_imports_path
        said = [ planned, stuck, lacking ].to_h { |statue| [ statue.id, cells(statue.title).fetch("shop") ] }

        expect(said.transform_values { |cell| [ cell.at_css("a").text.squish, *cell.css(".list-next").map(&:text) ] }).to eq(
          planned.id => [ "Planned", "Dry run: would create" ],
          # What stands in the way is named once, not a second time as the dry run's word.
          stuck.id => [ "Ready, waits for you", "Maybe in the shop already" ],
          lacking.id => [ "Ready, waits for you", "Translation missing", "Dry run: would create" ]
        )
        expect(said.transform_values { |cell| cell.css(".mark-wait").size }).to eq(planned.id => 0, stuck.id => 1, lacking.id => 1)
        # One marker a row: a ready product has no marked reason.
        expect(page.css("table tbody tr").map { |tr| tr.css(".mark-wait").size }.max).to eq(1)

        titles = said.transform_values { |cell| cell.at_css("a")["title"] }
        get admin_products_path
        [ planned, stuck, lacking ].each do |statue|
          expect(page.at_css("a[href='#{admin_product_preparation_path(statue.supplier_product)}#shop']")["title"]).to eq(titles.fetch(statue.id))
        end

        get admin_imports_path(shop: "waits")
        expect(rows.size).to eq(2)
        expect(tabs.transform_values(&:first)).to include("All" => 2, "Ready" => 2, "Review" => 0)
        expect(chips.fetch("shop-filter").first).to eq("Remove filter Shop: Not in the shop: ready, waits for you")
        expect(page.css("a[href*='/admin/products?']").map { |link| link["href"] }).to include("/admin/products?shop=waits")
      end
    end

    it "shows the empty state with Clear all where a filter is set" do
      get admin_imports_path(q: "nothing")

      expect(page.css("table")).to be_empty
      expect(page.at_css("turbo-frame#prepared").text.squish).to include("No prepared product matches.", "Clear all")
      expect(page.at_css("turbo-frame#prepared [role='status']").text).to eq("0 results")
    end

    it "reads the database only: no request, no job, no write and no style attribute, with the same number of queries for 3 and 30 rows" do
      3.times { |index| prepared("Statue #{index}", reviews: [ { "code" => "studio_missing" } ]) }
      get admin_imports_path
      queries = count_queries { get admin_imports_path }
      writes = []
      callback = ->(*, payload) { writes << payload[:sql] if payload[:sql].match?(/\A\s*(INSERT|UPDATE|DELETE)/i) }
      27.times { |index| prepared("More #{index}", state: "failed") }

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        expect(count_queries { get admin_imports_path }).to eq(queries)
      end
      expect(rows.size).to eq(30)
      expect(writes).to eq([])
      expect(enqueued_jobs).to be_empty
      expect(a_request(:any, //)).not_to have_been_made
      expect(page.css("[style]")).to be_empty
      expect(page.css("main h1").size).to eq(1)
    end
  end

  describe "the History tab" do
    it "shows steps, decisions, model calls with their cost, and the review of each image" do
      stub_openai_pipeline("content_review" => openai_review(1 => "approved", 2 => [ "uncertain", "possible_minor", "Hard to say." ]))
      product = listing
      prepared = prepare(product).prepared
      Imports::Decisions.new(prepared, by: admin.email).decide_image(prepared.images.second, "excluded")
      create(:product_change, product: product, change_type: "price_change", field_name: "variants.default.full_price", previous_value: { "value" => "500.0" }, new_value: { "value" => "550.0" })

      get history_admin_product_path(product)

      expect(response).to have_http_status(:ok)
      requests = AiRequest.where(product_id: product.id)
      expect(page_text).to include(
        "Timeline", "price change variants.default.full_price",
        "image decision #{admin.email}", "decision: excluded",
        "Preparation steps", "image review succeeded", "translation succeeded",
        "Model work (#{requests.paid.count} paid calls, 0 from the cache,", "#{Ai::Cost.format(requests.paid.sum(:estimated_cost))} USD estimated)",
        "content review", "product analysis", "gpt-6-luna",
        "Content review of the images", "possible minor – Hard to say.", "excluded by #{admin.email}"
      )
      expect(response.body).not_to include(AiHelpers::TEST_API_KEY)
    end

    it "works for a product nobody prepared" do
      product = listing

      get history_admin_product_path(product)

      expect(page_text).to include("The product has not been prepared yet.", "No model has been asked about this product.", "Nobody has decided anything about this product.")
    end

    it "is one of three tabs on every page of the product" do
      product = listing
      prepared = prepare(product).prepared

      [ admin_product_path(product), admin_product_preparation_path(product), history_admin_product_path(product) ].each do |path|
        get path
        links = page.css("nav[aria-label='Product'] a")
        # Prepared data first, and the state beside the name, no longer in the tab (#77, PR 4).
        expect(links.map { |link| link["href"] }).to eq([ admin_product_preparation_path(product), admin_product_path(product), history_admin_product_path(product) ])
        expect(links.map { |link| link.text.squish }).to eq([ "Prepared data", "Supplier data", "History" ])
        expect(links.select { |link| link["aria-current"] == "page" }.map { |link| link["href"] }).to eq([ path ])
        expect(page.at_css("main h1").parent.at_css(".badge").text).to eq(prepared.state)
      end
    end
  end

  describe "franchises" do
    let(:directory) { Franchises::Directory.new }

    it "lists proposed franchises first, with their spellings and products" do
      stub_openai_pipeline(bloodborne)
      prepare(other_listing(2, franchise: nil, character: "The Hunter", original_title: "Bloodborne The Hunter 1/6"))

      get admin_franchises_path

      expect(rows.map { |row| row[/\A(proposed|confirmed)/] }).to eq(%w[proposed confirmed])
      expect(rows.first).to include("model", "Bloodborne", "Characters: The Hunter")
      expect(page.at_css("form[action='#{confirm_admin_franchise_path(Franchise.find_by!(name: 'Bloodborne'))}']")).to be_present
    end

    it "confirms a proposed franchise, and its products are ready without any step running" do
      stub_openai_pipeline(bloodborne)
      prepared = prepare(other_listing(2, franchise: nil, character: "The Hunter", original_title: "Bloodborne The Hunter 1/6")).prepared
      franchise = prepared.franchise
      expect(prepared.state).to eq("review")
      openai_requests.clear

      expect { patch confirm_admin_franchise_path(franchise) }.not_to have_enqueued_job

      follow_redirect!
      # #115: the message claims nothing of the shop it does not know.
      expect(notice_text).to start_with(
        "\"Bloodborne\" is confirmed in the app. The app has not read the shop's entries yet, so it does not know whether the shop has one for it. " \
        "The app creates none now: the owner's switch for writing to the shop from these pages is off (Settings, SHOPIFY_ADMIN_PUSH_ENABLED). 1 prepared product(s) updated"
      )
      expect(franchise.reload.status).to eq("confirmed")
      expect(prepared.reload.state).to eq("ready")
      expect(openai_requests).to be_empty
    end

    it "renames a franchise and still finds it under its old name; the title follows with the next preparation" do
      prepared = prepare(listing).prepared
      franchise = prepared.franchise

      patch admin_franchise_path(franchise), params: { franchise: { name: " Elden Ring: Nightreign ", official_name: "ELDEN RING NIGHTREIGN Deluxe" } }

      expect(franchise.reload).to have_attributes(name: "Elden Ring: Nightreign", official_name: "ELDEN RING NIGHTREIGN Deluxe")
      expect(directory.find("elden ring")).to eq(franchise)
      expect(directory.find("Elden Ring Nightreign")).to eq(franchise)
      expect(directory.find("elden ring nightreign deluxe")).to eq(franchise)
      expect(prepared.reload.title).to start_with("Elden Ring - ")
      prepare(prepared)
      expect(prepared.reload.title).to start_with("Elden Ring: Nightreign - ")
    end

    it "refuses a name another franchise has, or no name" do
      franchise = Franchise.find_by!(name: "Elden Ring")
      directory.register(name: "Bloodborne", origin: "manual", status: "confirmed")

      patch admin_franchise_path(franchise), params: { franchise: { name: "bloodborne" } }
      follow_redirect!
      expect(alert_text).to include("already")

      patch admin_franchise_path(franchise), params: { franchise: { name: " " } }
      follow_redirect!
      expect(alert_text).to eq("Name can't be blank")
      expect(franchise.reload.name).to eq("Elden Ring")
    end

    it "merges a proposal into the franchise it really is: spellings, characters and products go over" do
      stub_openai_pipeline(bloodborne)
      prepared = prepare(other_listing(2, franchise: nil, character: "The Hunter", original_title: "Bloodborne The Hunter 1/6")).prepared
      proposal = prepared.franchise
      target = directory.register(name: "Bloodborne: The Old Hunters", origin: "manual", status: "confirmed")

      post merge_admin_franchise_path(proposal), params: { target_id: target.id }

      follow_redirect!
      expect(notice_text).to start_with("\"Bloodborne\" is now a spelling of \"Bloodborne: The Old Hunters\". 1 prepared product(s) updated")
      expect(Franchise.exists?(proposal.id)).to be(false)
      expect(directory.find("bloodborne")).to eq(target)
      expect(target.characters.pluck(:name)).to eq([ "The Hunter" ])
      expect(prepared.reload).to have_attributes(franchise_id: target.id, state: "ready")
    end

    it "does not merge a franchise into itself or into nothing" do
      franchise = Franchise.find_by!(name: "Elden Ring")

      post merge_admin_franchise_path(franchise), params: { target_id: franchise.id }
      follow_redirect!
      expect(alert_text).to eq("Choose the franchise it belongs to.")
      post merge_admin_franchise_path(franchise), params: { target_id: "" }
      expect(Franchise.exists?(franchise.id)).to be(true)
    end
  end
end
