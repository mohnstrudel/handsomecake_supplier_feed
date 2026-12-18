require "rails_helper"

# The import dashboard, the History & AI tab and the franchise directory.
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
      expect(page_text).to include("Not prepared 1 supplier listings", "No prepared product.", "Model work is off: model work is switched off (IMPORT_AI_ENABLED). Costs and budgets")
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

      expect(page_text).to include("Not prepared 1 supplier listings", "Taken in 1", "Review 1", "Ready 1", "Franchises (1 to confirm)", "1 paused")
      expect(rows.size).to eq(3)
      expect(rows.find { |row| row.include?(ready.title) }).to include("ready", ready.variants.first.sku, ready.import_key, "Elden Ring")
      expect(rows.find { |row| row.include?("The Hunter") }).to include("review", "Bloodborne proposed", "franchise unconfirmed")
      expect(page.at_css("td:nth-child(3) > a[href='#{admin_product_preparation_path(ready.supplier_product)}']").text).to eq(ready.title)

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
      expect(rows.sole).to include(held.import_key, "review", "few images left")
      get admin_imports_path(state: "review")
      expect(rows.sole).to include(held.import_key)
    end

    it "filters by whether a product is in the shop, together with the other filters" do
      world = shop_in_every_state

      { "yes" => 7, "created" => 2, "existing" => 5, "open" => 3, "no" => 6 }.each do |shop, count|
        get admin_imports_path(shop: shop)

        expect(rows.size).to eq(count), "shop=#{shop} listed #{rows.size} rows"
        expect(page.at_css("select[name='shop'] option[selected]")["value"]).to eq(shop)
        expect(page.at_css("a", text: "Reset")).to be_present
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
        expect(css_classes(page.at_css("table thead th:nth-child(1)"))).to include("w-18")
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

      it "is read for the whole page at once, not once per row" do
        prepared_with_images("First Statue", "approved")
        get admin_imports_path
        one_row = count_queries { get admin_imports_path }

        prepared_with_images("Second Statue", "manual_review", "approved")
        prepared_with_images("Third Statue", "excluded")

        expect(count_queries { get admin_imports_path }).to eq(one_row)
        expect(page.css("table tbody tr").size).to eq(3)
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

      expect(page.at_css("#model-work").text.squish).to eq("Model work is off: model work is switched off (IMPORT_AI_ENABLED). Costs and budgets")
    end
  end

  describe "the History & AI tab" do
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
        "Changes at the supplier", "price change variants.default.full_price",
        "Decisions by a person", "image decision #{admin.email}", "decision: excluded",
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
        expect(links.map { |link| link["href"] }).to eq([ admin_product_path(product), admin_product_preparation_path(product), history_admin_product_path(product) ])
        expect(links.select { |link| link["aria-current"] == "page" }.map { |link| link["href"] }).to eq([ path ])
        expect(links[1].text.squish).to eq("Prepared data #{prepared.state}")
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
      expect(notice_text).to start_with("\"Bloodborne\" is a franchise of the shop now. 1 prepared product(s) updated")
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
