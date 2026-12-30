require "rails_helper"

# The "Shop" section of a prepared product: what the shop was found to have,
# read in a job, and the decisions a person makes about it. No request of the
# admin interface asks the shop anything.
RSpec.describe "Admin shop section", type: :request do
  include ShopifyHelpers

  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:supplier) { create(:fnc_supplier) }
  let(:attributes) do
    {
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6", edition_size: 199,
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", variants: [ { full_price: BigDecimal("609.00") } ]
    }
  end
  let(:admin) { create(:admin_user, email: "anna@example.com", password: AdminHelpers::ADMIN_PASSWORD) }
  let(:title) { "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio" }
  let(:configured) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN } }

  attr_reader :shop

  around { |example| with_env(configured) { example.run } }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
    sign_in_admin(admin)
  end

  # A prepared product and the shop, with the shop's references read.
  def prepared_in(products: [])
    prepared = prepare(supplier_listing(**attributes)).prepared
    @shop = WritableShop.new(self, products: products)
    Shopify::ReferenceSync.call(client: shopify_client)
    shopify_requests.clear
    prepared.reload
  end

  def tab(prepared) = admin_product_preparation_path(prepared.supplier_product)
  def shop_path(prepared, action) = "/admin/products/#{prepared.supplier_product.id}/shop/#{action}"
  def html = Nokogiri::HTML(response.body)
  def page_text = html.text.squish
  def flash_text = (html.at_css("[role='alert']") || html.at_css("[role='status']"))&.text&.strip
  def read_shop = perform_enqueued_jobs(only: ShopPreviewJob)
  def operations_sent = shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq

  def preview(prepared)
    post shop_path(prepared, "preview")
    read_shop
    get tab(prepared)
  end

  # #28: the scheduled run's one attempt, and what came of it.
  it "says when the scheduled run set out to create the product, and to look in the shop where that is not known" do
    prepared = prepared_in
    run = ImportRun.create!(stage: "drafts", status: "blocked", trigger: "scheduler", started_at: 1.hour.ago, finished_at: 50.minutes.ago, batch_limit: 10)
    dry_run = prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "create", started_by: Imports::Automation::BY, finished_at: 1.hour.ago)
    ScheduledDraft.create!(prepared_product: prepared, import_run: run, preview: dry_run, shop_domain: ShopifyHelpers::SHOP, started_at: 1.hour.ago,
                           status: "unknown", finished_at: 50.minutes.ago)

    get tab(prepared)

    expect(html.at_css("#scheduled-draft").text.squish).to include("Scheduled run tried to create it as a draft", "unknown",
                                                                   "It stopped in the middle. Look in the shop whether the product is there before you push it.")
  end

  # #168: the line is Imports::Automation::PlaceCheck#outlook, and asks the shop nothing.
  it "says why the shop's product is still \"In Production\" though the supplier has it in stock" do
    prepared = prepared_in
    prepared.supplier_product.update_columns(availability: "in_stock", last_scraped_at: Time.current)
    link = prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7301", origin: "existing", linked_by: admin.email,
                                         warehouse_location: WarehousePlaceHelpers::IN_PRODUCTION, warehouse_location_read_at: Time.current)
    get tab(prepared)

    line = html.at_css("#released-in-china")
    expect(line["data-reason"]).to eq("not_taken_over")
    expect(line.text.squish).to eq("Warehouse location In stock at the supplier, and \"In Production\" in the shop. By itself the app sets \"Released in China\" only where it keeps the stock, " \
                                   "and it does not keep the stock of this product. Take the stock over below; then one of the next scheduled runs sets it.")
    expect(shopify_requests).to eq([])

    link.update!(warehouse_location: WarehousePlaceHelpers::RELEASED)
    get tab(prepared)
    expect(html.at_css("#released-in-china")).to be_nil
  end

  # #171: from what the pushes recorded; the page asks the shop nothing.
  it "says of a product the shop no longer has that it is gone, with the time, and offers to read the shop, not to activate it" do
    prepared = prepared_in
    prepared.supplier_product.update_columns(availability: "in_stock", last_scraped_at: Time.current)
    in_the_shop("DRAFT", prepared: prepared)
    prepared.shop_product.update!(warehouse_location: WarehousePlaceHelpers::IN_PRODUCTION, warehouse_location_read_at: Time.current)
    activation = -> { html.css("#shop form button").any? { |button| button.text.squish == "Check the draft for activation (dry run)" } }
    get tab(prepared)
    expect([ html.at_css("#no-longer-in-the-shop"), html.at_css("#released-in-china").nil?, activation.call ]).to eq([ nil, false, true ])

    looked(prepared, :missing)
    with_env("SHOPIFY_ADMIN_PUSH_ENABLED" => "true") { get tab(prepared) }

    expect(html.at_css("#no-longer-in-the-shop").text.squish).to start_with("no longer in the shop not found when it was last read, ")
    expect(html.at_css("#no-longer-in-the-shop .badge")["class"].split).to include("badge-error")
    expect(html.at_css("#no-longer-in-the-shop time[datetime]")).to be_present
    expect([ html.at_css("#released-in-china"), activation.call, html.at_css("#push-and-activate-form") ]).to eq([ nil, false, nil ])
    expect(html.at_css("#push-and-activate-refusal").text.squish).to include(Shopify::PushAndActivate::GONE)
    expect(html.css("#shop form").map { |form| form["action"] }).to include(shop_path(prepared, "preview"))
    # The head says it too, beside its ring.
    expect(html.at_css("main dl.product-label svg[data-state]")["data-state"]).to eq("gone")
    expect(html.at_css("main dl.product-label").text.squish).to include("No longer in the shop")
    expect(shopify_requests).to eq([])
  end

  it "reads the shop in a job, and the page shows what the job recorded" do
    prepared = prepared_in

    get tab(prepared)
    expect(page_text).to include("Not in the shop yet, as far as the app knows. A push creates a new draft.", "The shop has not been read for this product yet.")

    expect { post shop_path(prepared, "preview") }.to have_enqueued_job(ShopPreviewJob)
    expect(response).to redirect_to("#{tab(prepared)}#shop")
    expect(ShopPushRequest.sole).to have_attributes(dry_run: true, automatic: false, requested_by: "anna@example.com", started_at: nil)
    expect(shopify_requests).to be_empty

    get tab(prepared)
    expect(page_text).to include("reading the shop…")
    expect(html.at_css("[data-controller='refresh']")).to be_present

    read_shop
    get tab(prepared)

    expect(ShopPush.sole).to have_attributes(dry_run: true, status: "planned", started_by: "anna@example.com", matches: [])
    expect(ShopPushRequest.sole).to have_attributes(shop_push: ShopPush.sole, finished_at: be_present)
    expect(page_text).to include("The shop has nothing like this product", "Dry run", "create a draft", "create product: planned")
    expect(html.at_css("[data-controller='refresh']")).to be_nil
    expect(operations_sent).to eq(%w[query])
  end

  # Owner, 2026-12-11: the dry run of a product it would create reads the
  # supplier's listing again where its reading is too old for the starting
  # stock, in the job, through the synchronisation.
  it "says that a dry run of a new product reads a stale listing again, and the job does so" do
    prepared = prepared_in
    prepared.supplier_product.update_columns(last_scraped_at: 4.days.ago)
    read = []
    allow(Shopify::Maintenance).to receive(:read_listings) do |ids|
      read << ids
      Product.where(id: ids).update_all(last_scraped_at: Time.current, last_attempted_at: Time.current)
      []
    end

    get tab(prepared)
    expect(page_text).to include("A dry run only looks: it changes nothing in the shop. It also reads the supplier's listing again if the last reading is older than 72 hours.")

    post shop_path(prepared, "preview")
    follow_redirect!
    expect(flash_text).to eq("Reading the shop, and the supplier's listing if needed… This is a dry run: nothing is written.")
    expect(read).to be_empty

    read_shop
    get tab(prepared)

    expect(read).to eq([ [ prepared.supplier_product.id ] ])
    expect(ShopPush.sole).to have_attributes(dry_run: true, status: "planned", action: "create")
    expect(page_text).to include("listings: ok", "create product: planned")
  end

  # Owner, 2026-12-11: the job reads the shop's references again where they
  # are too old for a plan, or missing; the announcement stays true, it
  # reads the shop.
  {
    "were read 30 hours ago" => [ "references_outdated", -> { ShopReference.update_all(read_at: 30.hours.ago) } ],
    "were never read" => [ "references_missing", -> { ShopReference.delete_all } ]
  }.each do |situation, (code, arrange)|
    it "reads the shop's references in the job where they #{situation}, and is not blocked by #{code}" do
      prepared = prepared_in
      arrange.call

      post shop_path(prepared, "preview")
      follow_redirect!
      expect(flash_text).to eq("Reading the shop, and the supplier's listing if needed… This is a dry run: nothing is written.")
      read_shop
      get tab(prepared)

      expect(ShopPush.sole).to have_attributes(dry_run: true, status: "planned", action: "create")
      expect(ShopPush.sole.problems.map { |problem| problem["code"] }).not_to include(code)
      expect(page_text).to include("references: ok", "create product: planned")
      expect(page_text).not_to include(code)
      expect(shopify_operations.count("ReferenceLocations")).to eq(1)
      expect(ShopReference.minimum(:read_at)).to be > 1.minute.ago
      expect(operations_sent).to eq(%w[query])
    end
  end

  it "says that a dry run whose only step read the shop's references had nothing to send" do
    prepared = prepared_in
    reading = { "name" => "references", "status" => "ok", "operation" => "shop: references", "about" => { "outcome" => "read", "read_at" => Time.current.utc.iso8601 } }
    prepared.shop_pushes.create!(action: "complete", dry_run: true, status: "planned", started_by: admin.email, steps: [ reading ], problems: [], finished_at: Time.current)

    get tab(prepared)

    expect(page_text).to include("references: ok", "Nothing to send: the shop's product lacks nothing.")
  end

  it "takes up a request once: a job that runs again reads nothing again" do
    prepared = prepared_in
    post shop_path(prepared, "preview")
    request = ShopPushRequest.sole

    ShopPreviewJob.perform_now(request.id)
    ShopPreviewJob.perform_now(request.id)

    expect(ShopPush.count).to eq(1)
  end

  it "does not read the shop twice at a time, nor without its configuration" do
    prepared = prepared_in
    post shop_path(prepared, "preview")
    post shop_path(prepared, "preview")
    follow_redirect!

    expect(flash_text).to eq("The app is already reading or writing the shop for this product. Wait until that is done.")
    expect(ShopPushRequest.count).to eq(1)

    with_env("SHOPIFY_ADMIN_TOKEN" => "") do
      ShopPushRequest.update_all(finished_at: Time.current, started_at: Time.current)
      post shop_path(prepared, "preview")
    end
    expect(ShopPushRequest.count).to eq(1)
    expect(enqueued_jobs.size).to eq(1)
  end

  it "says when a request was not taken up, or never finished, and lets a person ask again" do
    prepared = prepared_in
    post shop_path(prepared, "preview")
    started = prepared.shop_push_requests.create!(dry_run: true, requested_by: "ben@example.com", started_at: Time.current, created_at: Time.current)

    travel(ShopPushRequest::WAIT + 1.minute) do
      get tab(prepared)

      expect(page_text).to include("A reading asked for", "by anna@example.com has not started after ten minutes. The background jobs of the app may not be running.")
      expect(page_text).to include("A reading started", "and never finished. Nothing was written by it.")
      expect(html.at_css("[data-controller='refresh']")).to be_nil
      expect { post shop_path(prepared, "preview") }.to have_enqueued_job(ShopPreviewJob)
    end
    expect(started.reload).not_to be_finished
  end

  it "records that the product was being prepared, and reads nothing" do
    prepared = prepared_in
    post shop_path(prepared, "preview")
    allow(Imports::Lock).to receive(:with_prepared_product).and_yield(false)

    read_shop

    expect(ShopPush.sole).to have_attributes(dry_run: true, status: "blocked", problems: [ a_hash_including("code" => "product_busy") ])
    expect(shopify_requests).to be_empty
  end

  describe "what the shop has" do
    it "is offered for a person to decide about: the same product, or another statue" do
      prepared = prepared_in(products: [ shop_product ])
      preview(prepared)

      expect(page_text).to include("title_in_shop", "stands in the way until you decide")
      expect(html.at_css("form[action='#{shop_path(prepared, 'link')}?shop_product=#{CGI.escape(ShopifyHelpers::SHOP_PRODUCT_ID)}']")).to be_present
      expect(html.at_css("form[action='#{shop_path(prepared, 'other_statue')}?shop_product=#{CGI.escape(ShopifyHelpers::SHOP_PRODUCT_ID)}']")).to be_present
    end

    # #104: what agreed is said, so that a person can decide quickly.
    it "says what agreed of a product with a similar name, which stands in the way of a new product and is a question beside a link" do
      impaler = shop_product("id" => "gid://shopify/Product/7009", "title" => "Elden Ring - Impaler | Resin Statue | by Dragon Studio")
      agreed = "Agreed: the studio \"Dragon Studio\" (the shop's vendor); every word of the shop's name is in the supplier's name \"Messmer the Impaler\" (\"impaler\")."
      decided = -> { html.css("#shop table").first.css("tbody tr").to_h { |row| [ row.at_css("a").text[/\d+/], row.css("td")[3].text.squish ] } }
      prepared = prepared_in(products: [ impaler ])
      preview(prepared)

      expect(html.at_css("#shop table tbody td:nth-child(2)").text.squish).to eq("found by similar #{agreed}")
      expect(decided.call).to eq("7009" => "stands in the way until you decide")

      Imports::Decisions.new(prepared, by: "anna@example.com").link_shop_product(ShopifyHelpers::SHOP_PRODUCT_ID, basis: "title")
      shop.products[ShopifyHelpers::SHOP_PRODUCT_ID] = shop_product
      preview(prepared)

      expect(ShopPush.recent.first.problems).to include(a_hash_including("code" => "similar_beside_link", "blocks" => false, "detail" => a_string_including(agreed)))
      expect(decided.call).to eq("7001" => "this product", "7009" => "may be this statue too: decide")
      expect(html.at_css("form[action='#{shop_path(prepared, 'other_statue')}?shop_product=#{CGI.escape(impaler['id'])}']")).to be_present

      post shop_path(prepared, "other_statue"), params: { shop_product: impaler["id"] }
      expect(prepared.reload.other_statues.sole).to have_attributes(shopify_product_id: impaler["id"], basis: "similar")
    end

    it "is linked by a person's word, from what the reading found, without asking the shop" do
      prepared = prepared_in(products: [ shop_product ])
      preview(prepared)
      shopify_requests.clear

      # #97: the dry run that follows is queued by the POST, and no request of the interface asks the shop.
      expect { post shop_path(prepared, "link"), params: { shop_product: ShopifyHelpers::SHOP_PRODUCT_ID } }.to have_enqueued_job(ShopPreviewJob).exactly(:once)
      follow_redirect!

      expect(flash_text).to eq("Linked to #{ShopifyHelpers::SHOP_PRODUCT_ID} \"#{title}\". The app reads the shop again to see what is missing there.")
      expect(prepared.reload.shop_product).to have_attributes(shopify_product_id: ShopifyHelpers::SHOP_PRODUCT_ID, origin: "existing", basis: "title", linked_by: "anna@example.com")
      expect(prepared.decisions.sole).to have_attributes(action: "link_shop_product", decided_by: "anna@example.com")
      expect(page_text).to include("the shop had it before", "this product", "reading the shop…")
      expect(shopify_requests).to be_empty
      expect(prepared.shop_push_requests.order(:id).last).to have_attributes(dry_run: true, activate: false, requested_by: "anna@example.com", started_at: nil)

      read_shop
      expect(ShopPush.recent.first).to have_attributes(dry_run: true, action: "complete", started_by: "anna@example.com")

      delete shop_path(prepared, "link")
      expect(prepared.reload.shop_product).to be_nil
    end

    it "takes no product the reading did not find: no ID of the shop is typed in" do
      prepared = prepared_in(products: [ shop_product ])
      preview(prepared)

      post shop_path(prepared, "link"), params: { shop_product: "gid://shopify/Product/424242" }
      follow_redirect!
      expect(flash_text).to eq(Admin::ShopController::NOT_FOUND)

      post shop_path(prepared, "other_statue"), params: { shop_product: "424242" }
      expect(ShopProduct.count + OtherStatue.count + ImportDecision.count).to eq(0)
    end

    it "is said to be another statue: it no longer stands in the way, and the product gets a SKU of its own in a queued run" do
      other = shop_product(title: "Messmer, the first one", variants: [ shop_variant("sku" => "dragon-studio-messmer") ])
      prepared = prepared_in(products: [ other ])
      preview(prepared)
      expect(page_text).to include("sku_in_shop")

      # The run is told who asked: where it leaves the product ready, the shop is read for them (#97).
      expect { post shop_path(prepared, "other_statue"), params: { shop_product: ShopifyHelpers::SHOP_PRODUCT_ID } }
        .to have_enqueued_job(ProductPreparationJob).with(prepared.id, by: "anna@example.com")
      follow_redirect!

      expect(flash_text).to include("is another statue. It has the SKU dragon-studio-messmer")
      expect(prepared.reload.other_statues.sole).to have_attributes(basis: "sku", skus: %w[dragon-studio-messmer], decided_by: "anna@example.com")
      expect(prepared.run_requested_at).to be_present

      perform_enqueued_jobs(only: ProductPreparationJob)
      expect(prepared.variants.reload.sole.sku).to eq("dragon-studio-messmer-2.0")

      preview(prepared)
      expect(ShopPush.recent.first).to have_attributes(status: "planned")
      expect(ShopPush.recent.first.problems).to include(a_hash_including("code" => "other_statue_in_shop", "blocks" => false))

      expect { delete shop_path(prepared, "other_statue"), params: { shop_product: ShopifyHelpers::SHOP_PRODUCT_ID } }.to have_enqueued_job(ProductPreparationJob)
      expect(prepared.reload.other_statues).to be_empty
    end
  end

  # #97: one button for the dry run, the push and the activation. The page offers it from the product's latest push,
  # and its POST is the confirmation: it names the shop and carries what the page showed.
  describe "\"Push & activate\"" do
    let(:scheduled) { Imports::Automation::BY }
    let(:label) { "Push & activate in #{ShopifyHelpers::SHOP}" }

    around { |example| with_env("SHOPIFY_ADMIN_PUSH_ENABLED" => "true", "SEAL_API_TOKEN" => SealHelpers::SEAL_TOKEN) { example.run } }

    # A ready product the scheduled run read: nothing in the way.
    def read_by_the_schedule(seal: true, **options)
      prepared = prepared_in(**options)
      seal_with if seal
      Shopify::Push.new(by: scheduled).call(prepared)
      shopify_requests.clear
      prepared.reload
    end

    def form = html.at_css("#shop form#push-and-activate-form")
    def fields = form.css("input[type='hidden']").to_h { |input| [ input["name"], input["value"] ] }.slice("basis_id", "digest", "shop")
    def click(prepared, **other) = post(shop_path(prepared, "push_and_activate"), params: fields.merge(other.transform_keys(&:to_s)))
    def work = perform_enqueued_jobs(only: ShopPushJob)
    def main_action = html.at_css("button[form='push-and-activate-form']")
    def outcome = html.at_css("#push-and-activate-outcome")&.text&.squish

    it "is one form with one button that names the shop, in the section and as the main action, and one click creates and activates the product" do
      prepared = read_by_the_schedule
      basis = prepared.shop_pushes.sole

      get tab(prepared)

      expect(fields).to eq("basis_id" => basis.id.to_s, "digest" => basis.plan_digest, "shop" => ShopifyHelpers::SHOP)
      expect(form.css("input[type='submit'], button").map { |button| [ button.name, button.text.squish, button["type"], button["class"] ] }).to eq([ [ "button", label, "submit", "btn btn-danger" ] ])
      expect(form.text.squish).to include("Creates the product as a draft with its starting stock, adds what it lacks, and then makes it visible to customers in the live shop #{ShopifyHelpers::SHOP}.")
      expect([ main_action.text.squish, main_action["class"], main_action["type"] ]).to eq([ label, "btn btn-danger", "submit" ])
      expect(html.css("form[action$='/shop/push_and_activate']").size).to eq(1)
      expect(html.at_css("details#step-by-step")["open"]).to be_nil
      expect(html.at_css("details#step-by-step").text).to include("Read the shop (dry run)", SCHEDULED_WORDS)

      expect { click(prepared) }.to have_enqueued_job(ShopPushJob).exactly(:once)
      expect(shopify_requests).to be_empty
      request = prepared.shop_push_requests.sole
      expect(request).to have_attributes(dry_run: false, combined: true, confirms: basis, plan_digest: basis.plan_digest, shop_domain: ShopifyHelpers::SHOP, requested_by: "anna@example.com")
      follow_redirect!
      expect(flash_text).to start_with("#{label}…")

      # Under way: the step, and no button anywhere.
      expect(form).to be_nil
      expect(main_action).to be_nil
      expect(html.at_css("#shop").text.squish).to include("Push & activate: step 1 of 4", "waiting for the worker")
      # The four steps in a line, the one under way marked in words a screen reader has, too.
      steps = html.css("#shop ol.ladder > li")
      expect(steps.map { |step| step.at_css(".ladder-number").text }).to eq(%w[1 2 3 4])
      expect(steps.map { |step| step["aria-current"] }).to eq([ "step", nil, nil, nil ])
      request.claim!
      get tab(prepared)
      expect(html.at_css("#shop").text.squish).to include("Push & activate: step 1 of 4", "reading the shop…")
      expect(page_text).to include("Push & activate: step 1 of 4…")
      request.update_columns(started_at: nil)

      work

      expect(shop.product["status"]).to eq("ACTIVE")
      expect(prepared.shop_pushes.where("id > ?", basis.id).order(:id).map { |push| [ push.dry_run?, push.action, push.status, push.started_by ] }).to eq(
        [ [ true, "create", "planned" ], [ false, "create", "done" ], [ true, "activate", "planned" ], [ false, "activate", "done" ] ].map { |run| run + [ "anna@example.com" ] }
      )
      get tab(prepared)
      expect(outcome).to start_with("Active in the shop read back")
      expect(form).to be_nil
      expect(main_action).to be_nil
      expect(html.css("button[form='main-action-form']").map { |button| button.text.squish }).to eq([ "Check stock and prices" ])
    end

    SCHEDULED_WORDS = "The scheduled run made this dry run, not you. Make one yourself first.".freeze

    it "starts nothing where the switch is off, nothing was read, the page is out of date, or it named another shop" do
      prepared = prepared_in
      seal_with
      refused = lambda do |params, words|
        expect { post shop_path(prepared, "push_and_activate"), params: params }.not_to have_enqueued_job
        follow_redirect!
        expect(flash_text).to eq("Not started. #{words}")
        expect(ShopPushRequest.where(dry_run: false).count).to eq(0)
      end

      refused.call({ shop: ShopifyHelpers::SHOP }, Shopify::PushAndActivate::NO_PUSH)
      expect(form).to be_nil
      expect(html.at_css("#push-and-activate-refusal").text.squish).to end_with(Shopify::PushAndActivate::NO_PUSH)

      first = Shopify::Push.new(by: scheduled).call(prepared)
      basis = Shopify::Push.new(by: scheduled).call(prepared.reload)
      shopify_requests.clear
      good = { basis_id: basis.id, digest: basis.plan_digest, shop: ShopifyHelpers::SHOP }
      with_environment("SHOPIFY_ADMIN_PUSH_ENABLED" => "false") do
        refused.call(good, Admin::ShopController::NOT_RELEASED)
        expect(form).to be_nil
        expect(main_action).to be_nil
      end
      refused.call(good.merge(basis_id: first.id), Shopify::PushAndActivate::NOT_LATEST)
      refused.call(good.except(:basis_id), Shopify::PushAndActivate::NOT_LATEST)
      refused.call(good.merge(digest: "another"), Shopify::PushAndActivate::PLAN_CHANGED)
      refused.call(good.merge(shop: "another-shop.myshopify.com"), "The app is connected to another shop now (#{ShopifyHelpers::SHOP}). Check this page again.")
      refused.call(good.except(:shop), "The app is connected to another shop now (#{ShopifyHelpers::SHOP}). Check this page again.")

      with_environment("SHOPIFY_ADMIN_TOKEN" => nil) { refused.call(good, Admin::ShopController::NOT_CONFIGURED) }

      Imports::Decisions.new(prepared, by: "anna@example.com").pause("Wait.")
      refused.call(good, Shopify::PushAndActivate::NOT_READY_PRODUCT)
      expect(shopify_requests).to be_empty
      expect(prepared.shop_pushes.count).to eq(2)
    end

    it "is not offered for a product the shop had before, and its POST starts nothing" do
      prepared = prepared_in(products: [ shop_product ])
      seal_with
      preview(prepared)
      post shop_path(prepared, "link"), params: { shop_product: ShopifyHelpers::SHOP_PRODUCT_ID }
      read_shop
      get tab(prepared)
      latest = prepared.shop_pushes.order(:id).last
      expect(latest).to have_attributes(status: "planned", action: "complete")

      expect(form).to be_nil
      expect(html.at_css("#push-and-activate-refusal").text.squish).to end_with(Shopify::PushAndActivate::NOT_OURS)
      expect { post shop_path(prepared, "push_and_activate"), params: { basis_id: latest.id, digest: latest.plan_digest, shop: ShopifyHelpers::SHOP } }.not_to have_enqueued_job(ShopPushJob)
      expect(ShopPushRequest.where(dry_run: false).count).to eq(0)
    end

    it "takes one click for one push shown: a second click starts nothing while the first runs, and the job that is handed back sends nothing more" do
      prepared = read_by_the_schedule
      get tab(prepared)
      params = fields

      expect { post shop_path(prepared, "push_and_activate"), params: params }.to have_enqueued_job(ShopPushJob).exactly(:once)
      expect { post shop_path(prepared, "push_and_activate"), params: params }.not_to have_enqueued_job
      follow_redirect!
      expect(flash_text).to eq("Not started. #{Admin::ShopController::BUSY}")
      expect(prepared.shop_push_requests.count).to eq(1)

      work
      work
      expect(shop.sent("CreateProduct").size).to eq(1)
      expect(shop.products.size).to eq(1)
    end

    it "takes one of two clicks that arrive at once: the table refuses the second, and the page says so" do
      prepared = read_by_the_schedule
      get tab(prepared)
      params = fields
      # Another request of the same page gets in between the check and the row.
      between = true
      allow(Shopify::PushAndActivate).to receive(:offer).and_wrap_original do |original, *arguments, **options|
        original.call(*arguments, **options).tap do |offer|
          next unless between

          between = false
          prepared.shop_push_requests.create!(dry_run: false, combined: true, confirms: offer.basis, plan_digest: offer.digest, shop_domain: ShopifyHelpers::SHOP,
                                              requested_by: "anna@example.com", created_at: 11.minutes.ago)
        end
      end

      expect { post shop_path(prepared, "push_and_activate"), params: params }.not_to have_enqueued_job
      follow_redirect!

      expect(flash_text).to eq("It is running already from the first click. This page shows how far it is.")
      expect(prepared.shop_push_requests.count).to eq(1)
    end

    it "leaves no dead button where a click was never taken up: the page says so, offers the dry run, and a job that comes late sends nothing" do
      prepared = read_by_the_schedule
      get tab(prepared)
      params = fields
      post shop_path(prepared, "push_and_activate"), params: params

      travel 11.minutes do
        get tab(prepared)
        expect(form).to be_nil
        expect(main_action).to be_nil
        expect(page_text).to include("has not started after ten minutes. The background jobs of the app may not be running. If it starts later, it sends nothing. Read the shop")
        expect(page_text).not_to include("goes ahead only while its dry run still holds")
        expect(html.at_css("#push-and-activate-refusal").text.squish).to eq("“Push & activate” is not offered. #{Shopify::PushAndActivate::CONFIRMED}")
        expect(html.css("button[form='main-action-form']").map { |button| [ button.text.squish, button["disabled"] ] }).to eq([ [ "Read the shop (dry run)", nil ] ])

        # The same click again, from a page that was still open.
        expect { post shop_path(prepared, "push_and_activate"), params: params }.not_to have_enqueued_job
        follow_redirect!
        expect(flash_text).to eq("Not started. #{Shopify::PushAndActivate::CONFIRMED}")

        work
        expect(shop.mutations).to be_empty
        get tab(prepared)
        expect(outcome).to eq("The click was not taken up within 10 minutes, and it is not carried out later. Nothing was sent. #{Shopify::PushAndActivate::READ}")

        # The dry run the page offers brings the button back, on a push nobody confirmed yet.
        preview(prepared)
        expect(form.at_css("button[type='submit']").text.squish).to eq(label)
      end
      expect(prepared.shop_push_requests.where(dry_run: false).count).to eq(1)
    end

    it "stops where reading the shop again notes a scope the shop has not granted, says what the button waits for, and offers it again once the shop is read with it" do
      prepared = read_by_the_schedule
      get tab(prepared)
      shop.scopes.delete("write_publications")

      click(prepared)
      work
      get tab(prepared)

      stopped = prepared.shop_pushes.order(:id).last
      expect(stopped).to have_attributes(dry_run: true, status: "planned", started_by: "anna@example.com")
      expect(shop.mutations).to be_empty
      # A write without the scope would be refused: the button is not offered for it, and the sentence says what it waits for, once.
      expect(outcome).to eq(
        "Nothing was written: reading the shop again noted something the page had not shown (The app lacks a permission). The shop has not granted the app write_publications: " \
        "release a version of the app with these scopes and approve them in the shop. A write would be refused. Once the shop granted them, read the shop (the button \"Read the shop (dry run)\")."
      )
      expect(form).to be_nil
      expect(main_action).to be_nil
      expect(html.at_css("#push-and-activate-refusal")).to be_nil
      expect(html.css("#shop button").map { |button| button.text.squish }).to include("Read the shop (dry run)")
      expect(html.at_css("#latest-push").text).to include("scopes_missing")

      shop.scopes << "write_publications"
      preview(prepared)
      expect(fields["basis_id"]).to eq(prepared.shop_pushes.order(:id).last.id.to_s)
      expect(main_action.text.squish).to eq(label)
    end

    it "is not offered where Seal cannot be asked: the page says what is done by hand, shows the step's words, and offers the button once a reading finds the plan assigned" do
      with_environment("SEAL_API_TOKEN" => nil) do
        prepared = read_by_the_schedule(seal: false)
        by_hand = "Seal is not configured (SEAL_API_TOKEN): \"Partial Payments\" has to be assigned by hand."
        get tab(prepared)

        expect(form).to be_nil
        expect(html.at_css("#push-and-activate-refusal").text.squish).to eq(
          "“Push & activate” is not offered. The app cannot add everything the plan names, so the button would leave a draft it could not activate: #{by_hand} " \
          "That is done in the shop's Seal Subscriptions app: add the product to the subscription rule of that name. " \
          "Create the draft under \"Step by step\", settle that by hand, then read the shop (the button \"Read the shop (dry run)\")."
        )
        # The push shows what its step said, not only that it was skipped.
        expect(html.at_css("#latest-push").text.squish).to include("selling plan: #{by_hand}")
        expect(html.at_css("#latest-push .text-review-ink").text.squish).to eq("selling plan: #{by_hand}")

        # Created step by step, and the plan assigned in Seal by hand: the next reading brings "Activate".
        preview(prepared)
        post shop_path(prepared, "push"), params: { preview_id: prepared.shop_pushes.order(:id).last.id, shop: ShopifyHelpers::SHOP }
        work
        get tab(prepared)
        expect(shop.product["status"]).to eq("DRAFT")
        expect(form).to be_nil
        expect(html.at_css("#push-and-activate-refusal").text.squish).to include(
          "The draft lacks something the app does not add: #{by_hand} That is done in the shop's Seal Subscriptions app: add the product to the subscription rule of that name. " \
          "Settle that by hand, then read the shop"
        )

        shop.join_group(shop.product["id"], SealHelpers::SEAL_GROUP)
        travel(1.second) do
          preview(prepared)
          expect(form.at_css("button[type='submit']").text.squish).to eq("Activate in #{ShopifyHelpers::SHOP}")
        end
      end
    end

    it "offers to complete and activate a draft that lacks something a push adds, on the dry run that shows it" do
      prepared = read_by_the_schedule
      get tab(prepared)
      click(prepared)
      work
      expect(shop.product["status"]).to eq("ACTIVE")
      # A draft again, without its sales channels: as after a person's work in the shop.
      shop.product["status"] = "DRAFT"
      shop.product["resourcePublicationsV2"]["nodes"].clear

      travel(1.second) do
        preview(prepared)

        expect(form.at_css("button[type='submit']").text.squish).to eq("Complete & activate in #{ShopifyHelpers::SHOP}")
        expect(form.text.squish).to include("Adds what the draft lacks and then makes it visible to customers in the live shop")
        expect(main_action.text.squish).to eq("Complete & activate in #{ShopifyHelpers::SHOP}")
      end
    end

    it "offers only the dry run after a write whose answer is not known, and the button again once a person read the shop" do
      prepared = read_by_the_schedule
      get tab(prepared)
      shop.respond("CreateProduct", status: 502, body: "")

      click(prepared)
      work
      get tab(prepared)

      expect(prepared.shop_pushes.order(:id).last).to have_attributes(dry_run: false, status: "failed")
      expect(html.at_css("#push-and-activate-outcome.note-error").text.squish)
        .to eq("The request that creates the product failed, or its outcome is not known: the product may be in the shop or not. #{Shopify::PushAndActivate::LOOK}")
      expect(form).to be_nil
      expect(main_action).to be_nil
      expect(html.at_css("details#step-by-step")["open"]).not_to be_nil
      # By the name the sentence above it uses.
      expect(html.css("button[form='main-action-form']").map { |button| button.text.squish }).to eq([ "Read the shop (dry run)" ])

      # The scheduled run's dry run brings nothing back, nor does one nobody clicked for; the button's does.
      Shopify::Push.new(by: scheduled).call(prepared.reload)
      get tab(prepared)
      expect(form).to be_nil
      expect(html.at_css("#push-and-activate-refusal.note-error").text.squish).to eq(Shopify::PushAndActivate::DOUBT)

      shop.respond("CreateProduct", nil)
      travel(1.second) do
        Shopify::AutoPreview.request(prepared.reload, by: "anna@example.com")
        perform_enqueued_jobs(only: ShopPreviewJob)
        expect(prepared.shop_pushes.order(:id).last).to have_attributes(dry_run: true, status: "planned", started_by: "anna@example.com")
        get tab(prepared)
        expect(form).to be_nil
        expect(html.at_css("#push-and-activate-refusal.note-error").text.squish).to eq(Shopify::PushAndActivate::DOUBT)

        preview(prepared)
        expect(form.at_css("button[type='submit']").text.squish).to eq(label)
      end
    end

    it "names no button in its last sentence that is not there, where the product changed after the run ended" do
      prepared = read_by_the_schedule
      get tab(prepared)
      shop.images_arrive("PROCESSING")
      click(prepared)
      work
      sentence = "The product was created as a draft. The draft was not activated: the shop is still processing its images. Click \"Activate\" in a minute."

      get tab(prepared)
      expect(outcome).to eq(sentence)
      expect(form.at_css("button[type='submit']").text.squish).to eq("Activate in #{ShopifyHelpers::SHOP}")
      expect(html.at_css("#push-and-activate-refusal")).to be_nil

      # The shop's location gets another name: the plan is another, and the dry run of the activation no longer shows it.
      ShopReference.where(kind: "location").update_all(name: "Another Warehouse")
      get tab(prepared)
      # The sentence promises no button that is not there: it ends in why not, and that is said once.
      expect(outcome).to eq("The product was created as a draft. The draft was not activated: the shop is still processing its images. #{Shopify::PushAndActivate::CHANGED}")
      expect(form).to be_nil
      expect(html.at_css("#push-and-activate-refusal")).to be_nil
      expect(html.css("button[form='main-action-form']").map { |button| button.text.squish }).to eq([ "Read the shop (dry run)" ])
    end

    it "does not activate a new product whose starting stock did not read back: the page names the variant and leads to the stock" do
      prepared = read_by_the_schedule
      get tab(prepared)
      shop.lose_stock!
      sku = prepared.variants.sole.sku

      click(prepared)
      work
      get tab(prepared)

      expect(shop.product["status"]).to eq("DRAFT")
      expect(outcome).to eq(
        "The product was created as a draft, not activated: the starting stock of #{sku} was not in the shop when the product was read back. #{Shopify::PushAndActivate::STOCK_READ}"
      )
      expect(form).to be_nil
      expect(main_action).to be_nil
      expect(html.css("button[form='main-action-form']").map { |button| button.text.squish }).to eq([ "Check stock and prices" ])
      # The sentence above sends to the stock itself: it is not said twice.
      expect(html.at_css("#push-and-activate-refusal")).to be_nil
      expect(html.at_css("details#step-by-step")["open"]).not_to be_nil

      # The shop keeps no stock of it at the location: the app cannot write it, and the page says where a person sets it.
      travel(1.second) do
        post shop_path(prepared, "preview"), params: { maintain: "1" }
        read_shop
        get tab(prepared)
        refusal = html.at_css("#push-and-activate-refusal").text.squish
        expect(refusal).to include("The app writes no stock for #{sku} (the shop states no number at its location, the import put 2 there) now")
        expect(refusal).to end_with("Set the number in Shopify, in the variant's inventory at the shop's location, then read the stock again (the button \"Check stock and prices (dry run)\").")
        expect(html.text).not_to include("Write the stock and prices…")

        # Set by hand, and read again: the shop states the number, and the next reading of the shop offers "Activate".
        shop.stock!(sku, 2)
        post shop_path(prepared, "preview"), params: { maintain: "1" }
        read_shop
        preview(prepared)
        expect(form.at_css("button[type='submit']").text.squish).to eq("Activate in #{ShopifyHelpers::SHOP}")
      end
    end
  end

  # As #97 asks, the dry run needs no click: it is queued by a person's POST
  # about the product and by nothing else.
  describe "the dry run without a click" do
    it "follows \"Another statue\" where no preparation does: the blocker is lifted, and the shop is read again" do
      # Found by the studio and the name alone: it shares neither a SKU nor the title.
      other = shop_product(title: "Messmer the Impaler 1/6 by Dragon Studio", vendor: "Dragon Studio")
      prepared = prepared_in(products: [ other ])
      preview(prepared)
      expect(ShopPush.recent.first.problems).to include(a_hash_including("code" => "similar_in_shop", "blocks" => true))

      expect {
        expect { post shop_path(prepared, "other_statue"), params: { shop_product: ShopifyHelpers::SHOP_PRODUCT_ID } }.to have_enqueued_job(ShopPreviewJob).exactly(:once)
      }.not_to have_enqueued_job(ProductPreparationJob)
      follow_redirect!
      expect(flash_text).to end_with("is another statue and no longer in the way. The shop is being read again.")

      read_shop
      expect(ShopPush.recent.first).to have_attributes(dry_run: true, status: "planned", action: "create", started_by: "anna@example.com")
    end

    it "links what stands in the way to where it is settled, in the section and as the main action" do
      prepared = prepared_in(products: [ shop_product ])
      preview(prepared)

      blocker = html.at_css("#latest-push [data-problem='title_in_shop']")
      expect(blocker.at_css("a[href='#shop-has']").text.squish).to eq("Decide what the shop has")
      expect(html.at_css("#shop-has")).to be_present
      expect(html.at_css("a.btn-main[href='#shop-has']").text.squish).to eq("Decide what the shop has")
      # An earlier push is a record: only the latest is linked.
      preview(prepared)
      expect(html.css("#shop a[href='#shop-has']").size).to eq(1)
    end

    it "no longer links a blocker once a decision was made after the dry run that found it" do
      prepared = prepared_in(products: [ shop_product ])
      preview(prepared)
      Imports::Decisions.new(prepared, by: "anna@example.com").flag("Later.")
      Imports::Decisions.new(prepared.reload, by: "anna@example.com").finish_review

      get tab(prepared)

      expect(prepared.reload.state).to eq("ready")
      expect(html.at_css("a[href='#shop-has']")).to be_nil
      expect(page_text).to include("title_in_shop")
    end

    it "is not queued by any GET of the product's pages" do
      prepared = prepared_in
      product = prepared.supplier_product

      expect {
        [ tab(prepared), admin_product_path(product), history_admin_product_path(product), "#{shop_path(prepared, 'push')}?preview=0", admin_imports_path, admin_root_path ].each do |path|
          get path
          expect(response).to have_http_status(:ok), "GET #{path} answered #{response.status}"
        end
      }.not_to have_enqueued_job
      expect(ShopPushRequest.count).to eq(0)
    end
  end

  describe "a push" do
    def confirmation_path(prepared, preview) = "#{shop_path(prepared, 'push')}?preview=#{preview.id}"
    def confirm(prepared, preview, shop: ShopifyHelpers::SHOP) = post(shop_path(prepared, "push"), params: { preview_id: preview.id, shop: shop })
    def writes = ShopPushRequest.where(dry_run: false)
    def released = with_env("SHOPIFY_ADMIN_PUSH_ENABLED" => "true") { yield }

    # Owner, 2026-12-11 (#58): what a new product is filed as is seen in its dry run.
    it "shows the type and Shopify's standard category of a new product, in the section and on the page that confirms it" do
      released do
        prepared = prepared_in
        preview(prepared)
        filed_as = "type Collectibles > Video Games > Figurines, category Arts & Entertainment > Hobbies & Creative Arts > Collectibles"

        expect(page_text).to include("New product: #{filed_as}")

        get confirmation_path(prepared, ShopPush.sole)
        expect(page_text).to include("create product CreateProduct: \"#{title}\" as DRAFT", "metafields; #{filed_as}")
      end
    end

    it "is not offered while pushes from the admin interface are not released; the preview and the decisions are" do
      prepared = prepared_in
      preview(prepared)
      dry_run = ShopPush.sole

      expect(page_text).to include(Admin::ShopController::NOT_RELEASED, "Read the shop (dry run)")
      expect(html.at_css("a[href^='#{shop_path(prepared, 'push')}']")).to be_nil

      get confirmation_path(prepared, dry_run)
      expect(response).to have_http_status(:ok)
      expect(flash_text).to eq("Nothing can be pushed from this dry run. #{Admin::ShopController::NOT_RELEASED}")
      expect(html.at_css("form[action='#{shop_path(prepared, 'push')}']")).to be_nil

      expect { confirm(prepared, dry_run) }.not_to have_enqueued_job(ShopPushJob)
      follow_redirect!
      expect(flash_text).to eq("Not pushed. #{Admin::ShopController::NOT_RELEASED}")
      expect(writes).to be_empty
    end

    # The owner, 2026-12-09: the button of the page that names product and
    # shop is the confirmation; nothing is typed.
    it "is confirmed on a page of its own, with the button of the page that names the shop, and written in a job" do
      released do
        prepared = prepared_in
        preview(prepared)
        dry_run = ShopPush.sole

        expect(html.at_css("a[href='#{confirmation_path(prepared, dry_run)}']").text).to eq("Push into the shop…")

        expect { get confirmation_path(prepared, dry_run) }.not_to change(ShopPushRequest, :count)
        expect(page_text).to include("Push into the shop", title, ShopifyHelpers::SHOP, "Creates the product once, as a draft", "create product CreateProduct: \"#{title}\" as DRAFT")
        form = html.at_css("form[action='#{shop_path(prepared, 'push')}'][method='post']")
        expect(form.at_css("input[name='preview_id']")["value"]).to eq(dry_run.id.to_s)
        expect(form.css("input:not([type=hidden]):not([type=submit])")).to be_empty
        expect(form.at_css("input[type=hidden][name='shop']")["value"]).to eq(ShopifyHelpers::SHOP)
        expect(form.at_css("input[type=submit]")["value"]).to eq("Write to #{ShopifyHelpers::SHOP}")
        expect(enqueued_jobs).to be_empty

        # The page named one shop and another is configured by the time it is confirmed.
        expect { confirm(prepared, dry_run, shop: "another-shop.myshopify.com") }.not_to have_enqueued_job(ShopPushJob)
        expect(response).to redirect_to(confirmation_path(prepared, dry_run))
        follow_redirect!
        expect(flash_text).to eq("Nothing was sent. The app is connected to another shop now (#{ShopifyHelpers::SHOP}). Check this page again.")
        expect { post shop_path(prepared, "push"), params: { preview_id: dry_run.id } }.not_to have_enqueued_job(ShopPushJob)

        expect { confirm(prepared, dry_run) }.to have_enqueued_job(ShopPushJob)
        expect(response).to redirect_to("#{tab(prepared)}#shop")
        expect(writes.sole).to have_attributes(confirms: dry_run, shop_domain: ShopifyHelpers::SHOP, requested_by: "anna@example.com", started_at: nil)
        expect(shop.mutations).to be_empty

        perform_enqueued_jobs(only: ShopPushJob)
        get tab(prepared)

        expect(shop.sent("CreateProduct").sole.dig("input", "status")).to eq("DRAFT")
        expect(ShopPush.recent.first).to have_attributes(dry_run: false, started_by: "anna@example.com", status: "incomplete", action: "create")
        expect(page_text).to include("created by the app", "Write", "create product: ok")
        expect(html.at_css("a[href^='#{shop_path(prepared, 'push')}']")).to be_nil
      end
    end

    # Owner, 2026-12-11: references that went out of date after the dry run
    # do not change what it would write; the job reads them before it writes.
    it "is still offered once the shop's references went out of date after the dry run, and the job reads them first" do
      released do
        prepared = prepared_in
        preview(prepared)
        dry_run = ShopPush.sole
        ShopReference.update_all(read_at: 25.hours.ago)

        get confirmation_path(prepared, dry_run)
        expect(html.at_css("form[action='#{shop_path(prepared, 'push')}'][method='post']")).to be_present

        expect { confirm(prepared, dry_run) }.to have_enqueued_job(ShopPushJob)
        perform_enqueued_jobs(only: ShopPushJob)
        get tab(prepared)

        expect(ShopPush.recent.first).to have_attributes(dry_run: false, status: "incomplete", action: "create", plan_digest: dry_run.plan_digest)
        expect(page_text).to include("references: ok", "create product: ok")
        expect(ShopReference.minimum(:read_at)).to be > 1.minute.ago
      end
    end

    # The owner, 2026-12-09: a second statue of a character is created as
    # the "2.0", in the SKU and in the title. The shop's older products have
    # SKUs of another form, so the title is what the two share.
    it "creates a second statue beside the first as the 2.0, once a person said it is another statue" do
      released do
        first = shop_product(variants: [ shop_variant("sku" => "dragon-studio-messmer-regular-1-to-6") ])
        prepared = prepared_in(products: [ first ])
        preview(prepared)
        expect(page_text).to include("title_in_shop")
        expect(html.at_css("a[href^='#{shop_path(prepared, 'push')}']")).to be_nil

        expect { post shop_path(prepared, "other_statue"), params: { shop_product: ShopifyHelpers::SHOP_PRODUCT_ID } }.to have_enqueued_job(ProductPreparationJob)
        follow_redirect!
        expect(flash_text).to eq("\"#{title}\" is another statue. It has the same title, so this product is prepared again and gets a number.")

        perform_enqueued_jobs(only: ProductPreparationJob)
        expect(prepared.reload.title).to eq("Elden Ring - Messmer 2.0 | 1:6 Resin Statue | by Dragon Studio")
        expect(prepared.variants.sole.sku).to eq("dragon-studio-messmer-2.0")

        preview(prepared)
        dry_run = ShopPush.where(dry_run: true).order(:id).last
        expect(dry_run).to have_attributes(status: "planned", action: "create")
        expect { confirm(prepared, dry_run) }.to have_enqueued_job(ShopPushJob)
        perform_enqueued_jobs(only: ShopPushJob)

        created = shop.sent("CreateProduct").sole["input"]
        expect(created).to include("title" => "Elden Ring - Messmer 2.0 | 1:6 Resin Statue | by Dragon Studio", "status" => "DRAFT")
        expect(created["variants"].map { |variant| variant["sku"] }).to eq(%w[dragon-studio-messmer-2.0])
        expect(prepared.reload.shop_product.shopify_product_id).not_to eq(ShopifyHelpers::SHOP_PRODUCT_ID)
      end
    end

    it "is taken only with the authenticity token of the confirmation page's form" do
      released do
        prepared = prepared_in
        preview(prepared)
        dry_run = ShopPush.sole
        protection = ActionController::Base.allow_forgery_protection
        ActionController::Base.allow_forgery_protection = true

        confirm(prepared, dry_run)
        expect(response).to have_http_status(:unprocessable_content)
        post shop_path(prepared, "push"), params: { preview_id: dry_run.id, shop: ShopifyHelpers::SHOP, authenticity_token: "forged-token" }
        expect(response).to have_http_status(:unprocessable_content)
        expect(writes).to be_empty
        expect(enqueued_jobs).to be_empty

        get confirmation_path(prepared, dry_run)
        token = html.at_css("form[action='#{shop_path(prepared, 'push')}'] input[name='authenticity_token']")["value"]
        expect { post shop_path(prepared, "push"), params: { preview_id: dry_run.id, shop: ShopifyHelpers::SHOP, authenticity_token: token } }.to have_enqueued_job(ShopPushJob)
      ensure
        ActionController::Base.allow_forgery_protection = protection
      end
    end

    it "cannot create a product twice from a double click" do
      released do
        prepared = prepared_in
        preview(prepared)
        dry_run = ShopPush.sole

        confirm(prepared, dry_run)
        confirm(prepared, dry_run)
        follow_redirect!
        expect(flash_text).to eq("Not pushed. #{Admin::ShopController::BUSY}")

        # Past the check of the page, the table still takes one write per dry run.
        allow(Shopify::Overview).to receive(:new).and_wrap_original do |original, *arguments, **options|
          original.call(*arguments, **options).tap { |overview| allow(overview).to receive(:busy?).and_return(false) }
        end
        confirm(prepared, dry_run)
        follow_redirect!
        expect(flash_text).to eq("Nothing was sent again. This dry run was used already. Read the shop again for a new one.")

        expect(writes.count).to eq(1)
        perform_enqueued_jobs(only: ShopPushJob)

        confirm(prepared, dry_run)
        follow_redirect!
        expect(flash_text).to eq("Not pushed. There is a newer dry run or push of this product. Use the latest one.")

        expect(shop.sent("CreateProduct").size).to eq(1)
        expect(ShopPush.written.count).to eq(1)
      end
    end

    it "is not offered from a dry run that found something in the way" do
      released do
        prepared = prepared_in(products: [ shop_product ])
        preview(prepared)

        expect(page_text).to include("A push, or an activation, is offered from the latest dry run. The dry run found something in the way. Do what stands under \"Pushes\", then make the dry run again.")
        expect { confirm(prepared, ShopPush.sole) }.not_to have_enqueued_job(ShopPushJob)
      end
    end

    it "is not offered from a dry run that is too old, was followed by a decision, or no longer matches the product" do
      released do
        prepared = prepared_in
        preview(prepared)
        dry_run = ShopPush.sole

        travel(Shopify::Preview::MAX_AGE + 1.minute) do
          get tab(prepared)
          expect(page_text).to include("A push, or an activation, is offered from the latest dry run. The dry run is older than 30 minutes. Make the dry run again.")
          confirm(prepared, dry_run)
          follow_redirect!
          expect(flash_text).to eq("Not pushed. The dry run is older than 30 minutes. Make the dry run again.")
        end

        prepared.variants.first.update_columns(price_eur: prepared.variants.first.price_eur + 10)
        get confirmation_path(prepared, dry_run)
        expect(flash_text).to eq("Nothing can be pushed from this dry run. #{Shopify::Preview::CHANGED}")

        Imports::Decisions.new(prepared, by: "anna@example.com").flag("Look at the box first.")
        get tab(prepared)
        expect(page_text).to include("Somebody changed something on this page after the dry run. Make the dry run again.")

        expect(writes).to be_empty
      end
    end
  end

  # Owner, 2026-12-10: a draft the import created is activated from here,
  # by a dry run of its own and the confirmation every write needs.
  describe "activating a draft" do
    let(:group) { { "id" => "gid://shopify/SellingPlanGroup/77160218953", "name" => "Partial Payments" } }

    def released = with_env("SHOPIFY_ADMIN_PUSH_ENABLED" => "true") { yield }
    def confirm(prepared, preview) = post(shop_path(prepared, "push"), params: { preview_id: preview.id, shop: ShopifyHelpers::SHOP })
    def confirmation_path(prepared, preview) = "#{shop_path(prepared, 'push')}?preview=#{preview.id}"
    def activation_form = html.at_css("form[action$='/shop/preview?activate=1']")
    def latest = ShopPush.recent.first

    # A draft the import created through the admin interface. Seal is not
    # configured here: the instalment plan is what a person assigned.
    def draft_in_shop(complete: true)
      prepared = prepared_in
      released do
        preview(prepared)
        confirm(prepared, latest)
        perform_enqueued_jobs(only: ShopPushJob)
      end
      shop.join_group(shop.product["id"], group) if complete
      shop.mutations.clear
      shopify_requests.clear
      prepared.reload
    end

    def check_activation(prepared)
      post shop_path(prepared, "preview"), params: { activate: "1" }
      read_shop
      get tab(prepared)
    end

    it "is checked by a dry run of its own, confirmed on its own page, and sends the status and nothing else" do
      prepared = draft_in_shop
      released do
        get tab(prepared)
        expect(page_text).to include("draft in the shop when it was last read")
        expect(activation_form.at_css("button, input[type=submit]").text.presence || activation_form.at_css("input[type=submit]")["value"]).to eq("Check the draft for activation (dry run)")

        expect { post shop_path(prepared, "preview"), params: { activate: "1" } }.to have_enqueued_job(ShopPreviewJob)
        follow_redirect!
        expect(flash_text).to eq("Reading the shop to see whether the draft can be activated… This is a dry run: nothing is written.")
        expect(ShopPushRequest.recent.first).to have_attributes(dry_run: true, activate: true, requested_by: "anna@example.com")
        expect(shopify_requests).to be_empty

        read_shop
        dry_run = latest
        expect(dry_run).to have_attributes(action: "activate", status: "planned", dry_run: true, product_status: "DRAFT")
        expect(operations_sent).to eq(%w[query])

        get tab(prepared)
        expect(html.at_css("a[href='#{confirmation_path(prepared, dry_run)}']").text).to eq("Activate the draft…")

        expect { get confirmation_path(prepared, dry_run) }.not_to change(ShopPushRequest, :count)
        expect(page_text).to include("Activate the draft", title, ShopifyHelpers::SHOP, "customers see it in every sales channel it is selected for", "activate UpdateProduct: status ACTIVE")
        form = html.at_css("form[action='#{shop_path(prepared, 'push')}'][method='post']")
        expect(form.at_css("input[type=submit]")["value"]).to eq("Activate in #{ShopifyHelpers::SHOP}")
        expect(form.css("input:not([type=hidden]):not([type=submit])")).to be_empty
        expect(shop.mutations).to be_empty

        expect { confirm(prepared, dry_run) }.to have_enqueued_job(ShopPushJob)
        follow_redirect!
        expect(flash_text).to eq("Activating the draft in #{ShopifyHelpers::SHOP}… This page shows the result when it is done.")
        expect(shop.product["status"]).to eq("DRAFT")

        perform_enqueued_jobs(only: ShopPushJob)
        expect(shop.mutations).to eq([ [ "UpdateProduct", { "product" => { "id" => shop.product["id"], "status" => "ACTIVE" } } ] ])
        expect(shop.product["status"]).to eq("ACTIVE")
        expect(latest).to have_attributes(dry_run: false, action: "activate", status: "done", started_by: "anna@example.com", product_status: "ACTIVE")

        get tab(prepared)
        expect(page_text).to include("active in the shop when it was last read", "activate the draft", "activate: ok")
        expect(activation_form).to be_nil
      end
    end

    it "is not confirmed from a dry run that found the draft lacking something, and that dry run adds nothing" do
      prepared = draft_in_shop(complete: false)
      released do
        check_activation(prepared)

        expect(latest).to have_attributes(action: "activate", status: "blocked", steps: [])
        expect(page_text).to include("draft_incomplete The draft still lacks selling_plan: push it first.", "The dry run found something in the way")
        expect(html.at_css("a[href^='#{shop_path(prepared, 'push')}']")).to be_nil

        expect { confirm(prepared, latest) }.not_to have_enqueued_job(ShopPushJob)
        expect(shop.mutations).to be_empty
        expect(shop.product["status"]).to eq("DRAFT")
      end
    end

    it "needs the release like every write: without it the dry run is all there is" do
      prepared = draft_in_shop
      check_activation(prepared)
      dry_run = latest

      expect(dry_run).to have_attributes(action: "activate", status: "planned")
      expect(page_text).to include(Admin::ShopController::NOT_RELEASED)
      expect(html.at_css("a[href^='#{shop_path(prepared, 'push')}']")).to be_nil

      get confirmation_path(prepared, dry_run)
      expect(flash_text).to eq("Nothing can be activated from this dry run. #{Admin::ShopController::NOT_RELEASED}")
      expect { confirm(prepared, dry_run) }.not_to have_enqueued_job(ShopPushJob)
      expect(shop.product["status"]).to eq("DRAFT")
    end

    it "is not asked for a product the shop had before, or for one it does not have yet" do
      prepared = prepared_in
      get tab(prepared)
      expect(activation_form).to be_nil
      expect { post shop_path(prepared, "preview"), params: { activate: "1" } }.not_to have_enqueued_job(ShopPreviewJob)
      follow_redirect!
      expect(flash_text).to eq(Admin::ShopController::NOT_OURS)

      shop.products[ShopifyHelpers::SHOP_PRODUCT_ID] = shop_product(status: "DRAFT")
      Imports::Decisions.new(prepared, by: "anna@example.com").link_shop_product(ShopifyHelpers::SHOP_PRODUCT_ID, basis: "title")
      get tab(prepared)
      expect(page_text).to include("the shop had it before")
      expect(activation_form).to be_nil
      expect { post shop_path(prepared, "preview"), params: { activate: "1" } }.not_to have_enqueued_job(ShopPreviewJob)
      expect(ShopPushRequest.count).to eq(0)
    end

    it "is one thing and a push another: the dry run of a push activates nothing when it is confirmed" do
      prepared = draft_in_shop
      released do
        check_activation(prepared)
        activation = latest
        # A later dry run of a push replaces it: the activation can no longer be confirmed.
        preview(prepared)

        expect(latest).to have_attributes(action: "complete", status: "planned", steps: [])
        expect { confirm(prepared, activation) }.not_to have_enqueued_job(ShopPushJob)
        expect { confirm(prepared, latest) }.not_to have_enqueued_job(ShopPushJob)
        expect(shop.product["status"]).to eq("DRAFT")
      end
    end
  end

  # Owner, 2026-12-08 and 2026-12-10: the stock is kept by a run of its own,
  # checked by a dry run, confirmed on its own page and written in a job.
  describe "keeping the stock" do
    let(:sku) { "dragon-studio-messmer" }

    def released = with_env("SHOPIFY_ADMIN_PUSH_ENABLED" => "true") { yield }
    def confirm(prepared, preview) = post(shop_path(prepared, "push"), params: { preview_id: preview.id, shop: ShopifyHelpers::SHOP })
    def confirmation_path(prepared, preview) = "#{shop_path(prepared, 'push')}?preview=#{preview.id}"
    def latest = ShopPush.recent.first
    def stock_row(variant) = html.at_css("##{ActionView::RecordIdentifier.dom_id(variant)}").text.squish

    def check_stock(prepared)
      post shop_path(prepared, "preview"), params: { maintain: "1" }
      read_shop
      get tab(prepared)
    end

    # A product the import created through the admin interface, whose two
    # units were sold since; the supplier's listing was just read.
    def sold_in_shop
      prepared = prepared_in
      released do
        preview(prepared)
        confirm(prepared, latest)
        perform_enqueued_jobs(only: ShopPushJob)
      end
      shop.sell(sku, 2)
      prepared.supplier_product.update_columns(last_scraped_at: Time.current)
      shop.mutations.clear
      shopify_requests.clear
      prepared.reload
    end

    # #168.
    it "names the warehouse location alone where only the goods arrived, before and on the page that confirms it" do
      prepared = sold_in_shop
      shop.stock!(sku, 2)
      goods_arrive(prepared)
      released do
        check_stock(prepared)
        dry_run = latest
        expect(dry_run.steps.map { |step| step["name"] }).to eq([ "warehouse_location" ])
        expect(page_text).to include("Released in China")

        get confirmation_path(prepared, dry_run)
        expect(page_text).to include("\"In Production\" becomes \"Released in China\" where the supplier has the goods in stock.", "Warehouse location")
          .or include("\"In Production\" becomes \"Released in China\" where the supplier has the goods in stock.", "warehouse location")
        confirm(prepared, dry_run)
        perform_enqueued_jobs(only: ShopPushJob)
        expect(latest).to have_attributes(dry_run: false, status: "done")
        expect(shop.mutations.map(&:first)).to eq(%w[SetMetafields])
        expect(place_of(prepared)).to eq(WarehousePlaceHelpers::RELEASED)
      end
    end

    it "shows each variant's stock, is checked by a dry run, confirmed on its own page and written in a job" do
      prepared = sold_in_shop
      variant = ShopVariant.sole
      released do
        expect { post shop_path(prepared, "preview"), params: { maintain: "1" } }.to have_enqueued_job(ShopPreviewJob)
        follow_redirect!
        expect(flash_text).to eq("Reading the shop's stock and prices… This is a dry run: nothing is written.")
        expect(ShopPushRequest.recent.first).to have_attributes(dry_run: true, maintain: true, activate: false, requested_by: "anna@example.com")
        expect(shopify_requests).to be_empty

        read_shop
        dry_run = latest
        expect(dry_run).to have_attributes(action: "maintain", status: "planned", dry_run: true)
        expect(operations_sent).to eq(%w[query])

        get tab(prepared)
        expect(stock_row(variant)).to include(sku, "delivers", "0 → 2", "nothing on offer and the supplier delivers: refilled", "by the import since")
        expect(html.at_css("a[href='#{confirmation_path(prepared, dry_run)}']").text).to eq("Write the stock and prices…")

        expect { get confirmation_path(prepared, dry_run) }.not_to change(ShopPushRequest, :count)
        expect(page_text).to include("Write the stock and prices", ShopifyHelpers::SHOP, "SetStock: #{sku}: 0 -> 2 (refill)", "a sale in between stops it")
        form = html.at_css("form[action='#{shop_path(prepared, 'push')}'][method='post']")
        expect(form.at_css("input[type=submit]")["value"]).to eq("Write to #{ShopifyHelpers::SHOP}")
        expect(form.css("input:not([type=hidden]):not([type=submit])")).to be_empty

        expect { confirm(prepared, dry_run) }.to have_enqueued_job(ShopPushJob)
        follow_redirect!
        expect(flash_text).to eq("Writing the stock and prices to #{ShopifyHelpers::SHOP}… This page shows the result when it is done.")
        expect(shop.mutations).to be_empty

        perform_enqueued_jobs(only: ShopPushJob)
        expect(shop.mutations.map(&:first)).to eq(%w[SetStock])
        expect(shop.stock_of(sku)).to eq(2)
        expect(latest).to have_attributes(dry_run: false, action: "maintain", status: "done", started_by: "anna@example.com")

        get tab(prepared)
        expect(page_text).to include("keep the stock and prices", "stock: ok")
        expect(stock_row(variant)).to include("on offer, and the supplier delivers")
      end
    end

    # A variant without its counterpart: the app does not know that the shop lacks it, only that it has not found it.
    it "says of a variant that is not paired that no match was found yet" do
      prepared = sold_in_shop
      paired = prepared.variants.sole
      paired.dup.update!(name: "Another version", sku: "#{paired.sku}-b", variant_key: "another", position: 2)

      get tab(prepared)
      cells = html.css("#variants td[data-label='Stock']").map { |cell| cell.text.squish }
      expect(cells).to eq([ "not read supplier: delivers", "no match in the shop found yet" ])
      expect(html.at_css("#variants").text).not_to include("not in the shop")
    end

    it "is checked without the release, and written only with it" do
      prepared = sold_in_shop

      check_stock(prepared)

      expect(latest).to have_attributes(action: "maintain", status: "planned")
      expect(page_text).to include(Admin::ShopController::NOT_RELEASED)
      expect(html.at_css("a[href='#{confirmation_path(prepared, latest)}']")).to be_nil
      expect { confirm(prepared, latest) }.not_to have_enqueued_job(ShopPushJob)
      expect(shop.mutations).to be_empty
    end

    it "is not asked for a product the shop does not have, nor together with an activation" do
      prepared = prepared_in

      get tab(prepared)
      expect(html.at_css("form[action$='/shop/preview?maintain=1']")).to be_nil
      post shop_path(prepared, "preview"), params: { maintain: "1" }
      follow_redirect!
      expect(flash_text).to eq(Admin::ShopController::NOT_LINKED)

      post shop_path(prepared, "preview"), params: { maintain: "1", activate: "1" }
      follow_redirect!
      expect(flash_text).to eq(Admin::ShopController::ONE_KIND)
      expect(ShopPushRequest.count).to eq(0)
    end

    it "counts the purchases a person records, and keeps those a person voids" do
      prepared = sold_in_shop
      variant = ShopVariant.sole

      post shop_path(prepared, "purchases"), params: { shop_variant: variant.id, quantity: "3", purchased_on: Date.current.iso8601, reference: "PO-7" }
      follow_redirect!

      expect(flash_text).to eq("Purchase saved. The shop does not have it yet. Press \"Check stock and prices (dry run)\".")
      purchase = variant.purchases.sole
      expect(purchase).to have_attributes(quantity: 3, reference: "PO-7", source: "manual", entered_by: "anna@example.com")
      expect(page_text).to include("PO-7", "3 units")
      expect(stock_row(variant)).to include("3")

      delete "#{shop_path(prepared, 'purchases')}/#{purchase.id}"
      follow_redirect!

      expect(flash_text).to eq("The purchase no longer counts. It stays in the list. Press \"Check stock and prices (dry run)\".")
      expect(purchase.reload).to be_voided
      expect(prepared.decisions.order(:id).map(&:action)).to eq(%w[record_purchase void_purchase])
      expect(shopify_requests).to be_empty
    end

    # The owner dates a purchase in the shop's time zone, whose day begins an
    # hour (winter) or two (summer) before the UTC day.
    it "offers and takes today in the shop's time zone as the purchase's date, also in the first hour of its day" do
      prepared = sold_in_shop
      variant = ShopVariant.sole

      travel_to(Time.utc(2026, 12, 10, 23, 30)) do # 00:30 on 11 December in Berlin
        get tab(prepared)
        expect(html.at_css("input[name='purchased_on']").to_h.slice("value", "max")).to eq("value" => "2026-12-11", "max" => "2026-12-11")

        post shop_path(prepared, "purchases"), params: { shop_variant: variant.id, quantity: "1", purchased_on: "2026-12-12", reference: "PO-8" }
        follow_redirect!
        expect(flash_text).to eq("The date of a purchase cannot be in the future.")

        post shop_path(prepared, "purchases"), params: { shop_variant: variant.id, quantity: "1", purchased_on: "2026-12-11", reference: "PO-8" }
        follow_redirect!
        expect(flash_text).to eq("Purchase saved. The shop does not have it yet. Press \"Check stock and prices (dry run)\".")
      end
      expect(variant.purchases.sole).to have_attributes(purchased_on: Date.new(2026, 12, 11), reference: "PO-8")
    end

    it "takes no variant of another product, and no number that is not one" do
      prepared = sold_in_shop
      other = stocked_product(skus: [ "other-sku" ], origin: "created", managed: true).shop_variants.sole

      post shop_path(prepared, "purchases"), params: { shop_variant: other.id, quantity: "3", purchased_on: Date.current.iso8601 }
      follow_redirect!
      expect(flash_text).to eq("That variant does not belong to this product. Load the page again.")

      post shop_path(prepared, "purchases"), params: { shop_variant: ShopVariant.where(shop_product: prepared.shop_product).sole.id, quantity: "-1", purchased_on: Date.current.iso8601 }
      follow_redirect!
      expect(flash_text).to eq("Enter how many units you bought: a whole number, 1 or more.")

      delete "#{shop_path(prepared, 'purchases')}/#{create_purchase(other).id}"
      follow_redirect!
      expect(flash_text).to eq("That purchase does not belong to this product. Load the page again.")
      expect(Purchase.standing.count).to eq(1)
    end

    def create_purchase(variant) = variant.purchases.create!(quantity: 1, purchased_on: Date.current, source: "manual", entered_by: "owner@example.com")

    describe "of a product the shop had" do
      def linked
        prepared = prepared_in(products: [ shop_product(variants: [ shop_variant("sku" => sku) ]) ])
        shop.stock!(sku, 5)
        Imports::Decisions.new(prepared, by: "anna@example.com").link_shop_product(ShopifyHelpers::SHOP_PRODUCT_ID, basis: "title")
        shopify_requests.clear
        prepared.reload
      end

      def take_over_form(prepared) = html.at_css("form[action='#{shop_path(prepared, 'take_over')}']")

      it "is the shop's until a person takes it over, on a dry run's reading of the shop" do
        prepared = linked
        get tab(prepared)
        expect(page_text).to include("The app does not know the shop's variants of this product yet. Press \"Check stock and prices (dry run)\" to read them.")
        expect(take_over_form(prepared)).to be_nil

        check_stock(prepared)
        variant = ShopVariant.sole
        expect(latest).to have_attributes(action: "maintain", status: "planned", steps: [])
        expect(stock_row(variant)).to include(sku, "5", "the shop's: not taken over", "the shop's stock")
        form = take_over_form(prepared)
        seen = form.at_css("input[name='seen[#{variant.id}]']")["value"]
        expect(form.at_css("input[name='units[#{variant.id}]']")).to be_present

        post shop_path(prepared, "take_over"), params: { units: { variant.id => "1" }, seen: { variant.id => seen } }
        follow_redirect!

        expect(flash_text).to eq("The app keeps the stock from now on. Press \"Check stock and prices (dry run)\".")
        expect(variant.reload).to have_attributes(managed_by: "anna@example.com", location_id: StockHelpers::STOCK_LOCATION)
        expect([ variant.offered, variant.purchased ]).to eq([ 5, 1 ])
        expect(take_over_form(prepared)).to be_nil
        expect(stock_row(variant)).to include("5 → 1", "the owner's own units")
        expect(shop.mutations).to be_empty
      end

      # StoreMate's export in use (#107) fills the field and says where the number comes from; an upload that
      # only waits says nothing. Only the button takes over, with the number the person left or typed.
      it "proposes the free units of StoreMate's export in use, in words, and leaves the number to the person" do
        prepared = linked
        check_stock(prepared)
        variant = ShopVariant.sole
        field = -> { take_over_form(prepared).at_css("input[name='units[#{variant.id}]']")["value"] }
        words = -> { html.at_css("#export_#{variant.id}")&.text }
        day = Admin::UiHelper::DAY
        use = lambda do |rows, sales = nil|
          upload = Stock::Storemate::Intake.new(by: "anna@example.com").call(purchases: storemate_file(storemate_csv(rows)), sales: sales && storemate_file(unlinked_sales_csv(sales)))
          get tab(prepared)
          expect([ field.call, words.call ]).to eq(@shown || [ nil, nil ]) # The preview proposes nothing.
          upload.use!(by: "anna@example.com")
          get tab(prepared)
          expect(words.call).to start_with("StoreMate's export of #{upload.day.strftime(day)}: ")
          expect(words.call).to end_with(" Sales since #{upload.day.strftime(day)} are not in it.")
          @shown = [ field.call, words.call ]
          [ field.call, words.call.split(": ", 2).last.delete_suffix(" Sales since #{upload.day.strftime(day)} are not in it.") ]
        end
        decide_warehouses
        units = storemate_units(free: 2, others: { StoremateHelpers::SENT => [ 2, 4 ] })

        expect(use.call([ storemate_row_for(variant, 1, units: units) ], [])).to eq([ "2", "8 units, 2 free (4 with a sale, 2 left out), 0 sold and not linked yet: 2 proposed." ])
        expect(take_over_form(prepared).at_css(".note")).to be_nil
        expect(use.call([ storemate_row_for(variant, 1, units: units) ], [ [ 40, 60, 3 ], [ 40, nil, 1 ] ])).to eq([ "0", "8 units, 2 free (4 with a sale, 2 left out), 3 sold and not linked yet: 0 proposed, 1 owed." ])
        expect(take_over_form(prepared).at_css(".note-review").text).to eq("1 unit of this product is sold without a variant in StoreMate: it may be one of these.")
        expect(use.call([ storemate_row_for(variant, 1, units: units), storemate_row_for(variant, 2, amount: 4) ])).to eq(
          [ "2", "8 units, 2 free (4 with a sale, 2 left out), sales not linked yet are not known: 2 proposed; 1 purchase without a unit not counted." ]
        )
        expect(use.call([ storemate_row_for(variant, 2, amount: 4) ])).to eq([ nil, "1 purchase of this variant, none with a unit in StoreMate: nothing is proposed." ])
        expect(use.call([ storemate_row(9, units: units) ])).to eq([ nil, "the export names no purchase of this variant." ])
        expect(use.call([ storemate_row_for(variant, 1, units: storemate_units(free: 1, others: { "New shelf" => [ 1, 0 ] })) ])).to eq([ nil, "a warehouse of the export has no decision yet, so nothing is proposed." ])

        expect(variant.reload).not_to be_managed
        expect([ Purchase.count, StockEntry.count ]).to eq([ 0, 0 ])
        post shop_path(prepared, "take_over"), params: { units: { variant.id => "5" }, seen: { variant.id => variant.shop_read_at.utc.iso8601(6) } }
        expect(variant.reload.purchased).to eq(5)
        expect(shop.mutations).to be_empty
      end

      it "says beside the proposal what the export cannot know: a match by SKU, rows that did not read, its age" do
        prepared = linked
        check_stock(prepared)
        variant = ShopVariant.sole
        decide_warehouses
        use = lambda do |*rows|
          upload = Stock::Storemate::Intake.new(by: "anna@example.com").call(purchases: storemate_file(storemate_csv(rows)))
          upload.use!(by: "anna@example.com")
          get tab(prepared)
          upload
        end
        line = -> { html.at_css("#export_#{variant.id}") }
        broken = storemate_row(8, amount: "x")

        use.call(storemate_row(1, units: storemate_units(free: 2), variant_sku: variant.sku), broken)
        expect(line.call.text).to include("2 proposed; matched by its SKU, not by the shop's number. Sales since ", "1 row could not be read and may name this variant or its SKU.")
        expect(line.call["class"]).not_to include("note")

        upload = use.call(storemate_row(9, units: storemate_units(free: 1)), broken)
        expect(line.call.text).to include("the export names no purchase of this variant. Sales since ", "1 row could not be read and may name this variant or its SKU.")

        upload.update_columns(created_at: 25.hours.ago)
        get tab(prepared)
        expect(line.call.text).to include("Its figures are more than a day old: sales since #{upload.reload.day.strftime(Admin::UiHelper::DAY)} are not in it.")
        expect(line.call["class"]).to include("note note-review")
        expect(take_over_form(prepared).at_css("input[type='submit']")).to be_present
      end

      it "is not taken over on a reading the person did not see" do
        prepared = linked
        check_stock(prepared)
        variant = ShopVariant.sole

        post shop_path(prepared, "take_over"), params: { units: { variant.id => "1" }, seen: { variant.id => 1.minute.ago.utc.iso8601(6) } }
        follow_redirect!

        expect(flash_text).to eq("The shop's stock of #{sku} changed after you opened the page. Check the numbers again.")
        expect(variant.reload).not_to be_managed
      end
    end

    # The owner's rule changed (2026-12-11, confirmed 2026-12-13): a closed
    # listing gives the owner's own units, otherwise 0, without a person's
    # word. These two examples replace the two about that word and its button.
    it "says that a closed listing goes to the owner's own units, otherwise 0, and offers no button for it" do
      prepared = sold_in_shop
      prepared.supplier_product.update_columns(availability: "discontinued")
      # As a reading of the shop recorded it: two on offer.
      ShopVariant.sole.record_shop_quantity!(2, at: Time.current, via: "reading")

      get tab(prepared)

      expect(page_text).to include("The supplier's listing is closed or gone. Like a listing that sold out, the shop offers the owner's own units, otherwise 0: the next run of keeping the stock writes it.")
      expect(page_text).to include("Where the shop had the product, its stock stays the shop's until a person takes it over.")
      expect(page_text).not_to include("That is not sold out", "It is sold out", "Said to be sold out")
      expect(stock_row(ShopVariant.sole)).to include("listing closed or gone", "2 → 0", "the listing closed or is gone: like sold out")
      expect(html.css("form[action$='/shop/sold_out']")).to be_empty
      expect(shopify_requests).to be_empty
    end

    it "says that the stock stays while a successor listing is proposed, with a link to the proposal" do
      prepared = sold_in_shop
      prepared.supplier_product.update_columns(availability: "discontinued")
      # As a reading of the shop recorded it: two on offer.
      ShopVariant.sole.record_shop_quantity!(2, at: Time.current, via: "reading")
      candidate = SuccessorCandidate.create!(prepared_product: prepared, successor: create(:prepared_product))

      get tab(prepared)

      expect(page_text).to include("A successor listing is proposed for this product: the stock stays as it is and is not refilled until that is decided")
      expect(page_text).not_to include("Like a listing that sold out")
      expect(html.at_css("#stock a[href='#successor-#{candidate.id}']")).to be_present
      expect(stock_row(ShopVariant.sole)).to include("left as it is", "a successor listing is proposed")
    end

    it "says that a closed listing goes to the owner's own units, otherwise 0, where its only proposal holds nothing (#68)" do
      prepared = sold_in_shop
      prepared.supplier_product.update_columns(availability: "discontinued")
      ShopVariant.sole.record_shop_quantity!(2, at: Time.current, via: "reading")
      candidate = SuccessorCandidate.create!(
        prepared_product: prepared, successor: create(:prepared_product), basis: { "former_listing" => { "known_as" => "discontinued" } },
        evidence: { "identical" => [], "similar" => [], "title" => { "carries" => true } }
      )

      get tab(prepared)

      expect(page_text).to include("The supplier's listing is closed or gone. Like a listing that sold out, the shop offers the owner's own units, otherwise 0")
      expect(page_text).not_to include("A successor listing is proposed for this product: the stock stays")
      expect(html.at_css("#stock a[href='#successor-#{candidate.id}']")).to be_nil
      expect(stock_row(ShopVariant.sole)).to include("2 → 0")
    end

    # A fixed amount off a variant's price (owner, 2026-12-10; #14).
    describe "discounts" do
      def discount_row(variant) = html.at_css("##{ActionView::RecordIdentifier.dom_id(variant, :discount)}").text.squish
      def discount_form(prepared, variant) = html.css("form[action='#{shop_path(prepared, 'discount')}'][method='post']").detect { |form| form.at_css("input[name='shop_variant'][value='#{variant.id}']") }
      def end_button(prepared, variant) = html.css("form[action='#{shop_path(prepared, 'discount')}']").detect { |form| form.at_css("input[name='_method'][value='delete']") && form.at_css("input[name='shop_variant'][value='#{variant.id}']") }
      def money(value) = ActiveSupport::NumberHelper.number_to_delimited(Shopify::ProductPlan.amount(value))

      it "are entered, changed and ended per variant, show what they are, and send nothing" do
        prepared = sold_in_shop
        variant = ShopVariant.sole
        regular = prepared.variants.sole.price_eur

        get tab(prepared)
        expect(discount_row(variant)).to include(sku, "regular price #{money(regular)} EUR", "no discount")
        expect(discount_form(prepared, variant).css("input[name='amount'], input[name='ends_on']").size).to eq(2)
        expect(end_button(prepared, variant)).to be_nil

        last_day = FeedSettings.business_day + 10
        expect { post shop_path(prepared, "discount"), params: { shop_variant: variant.id, amount: "49,90", ends_on: last_day.iso8601 } }.not_to have_enqueued_job
        follow_redirect!
        expect(flash_text).to eq("Discount saved. It is not in the shop yet. Press \"Check stock and prices (dry run)\".")
        expect(variant.discounts.sole).to have_attributes(amount_eur: BigDecimal("49.90"), ends_on: last_day, entered_by: "anna@example.com")
        expect(discount_row(variant)).to include("49.90 EUR off, #{money(regular - BigDecimal('49.90'))} EUR, last day #{last_day.iso8601}", "waiting for a run", "a run is due", "entered by anna@example.com")
        expect(discount_form(prepared, variant).at_css("input[name='amount']")["value"]).to eq("49.90")

        post shop_path(prepared, "discount"), params: { shop_variant: variant.id, amount: "49.90", ends_on: last_day.iso8601 }
        follow_redirect!
        expect(flash_text).to eq("Nothing was changed.")

        expect { delete shop_path(prepared, "discount"), params: { shop_variant: variant.id } }.not_to have_enqueued_job
        follow_redirect!
        expect(flash_text).to eq("Discount ended. It was never in the shop.")
        expect(variant.discounts.sole).to be_closed
        expect(discount_row(variant)).to include("no discount")
        expect(page_text).to include("Closed", "49.90 EUR off, entered by anna@example.com, taken back by anna@example.com", "no run wrote it")
        expect(prepared.decisions.order(:id).map(&:action)).to eq(%w[set_discount end_discount])
        expect(shopify_requests).to be_empty
        expect(shop.mutations).to be_empty
      end

      it "says of a discount the shop has whether a change is still to be written" do
        prepared = sold_in_shop
        variant = ShopVariant.sole
        discount = variant.discounts.create!(amount_eur: BigDecimal("50"), entered_by: "owner@example.com", regular_price_eur: BigDecimal("500"), sale_price_eur: BigDecimal("450"), written_at: 1.day.ago, written_run_id: SecureRandom.uuid)
        saved = lambda do |**values|
          post shop_path(prepared, "discount"), params: { shop_variant: variant.id, amount: "50" }.merge(values)
          follow_redirect!
          flash_text
        end

        expect(saved.call(ends_on: (FeedSettings.business_day + 5).iso8601)).to eq("Discount saved. Nothing changes in the shop now.")
        expect(saved.call(amount: "60")).to eq("Discount saved. The shop still has the discount from before. Press \"Check stock and prices (dry run)\".")
        expect(discount.reload.amount_eur).to eq(60)
      end

      # #30, part 2; owner, 2026-12-16: "an entered discount goes live at the next run and ends by itself".
      it "says that a scheduled run writes it where the owner released the prices, and only then, and names a price in doubt" do
        prepared = sold_in_shop
        variant = ShopVariant.sole
        released = { "IMPORT_AUTOMATION" => "dry_run", "IMPORT_AUTOMATION_STOCK" => "true", "IMPORT_AUTOMATION_PRICES" => "true", "IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP, "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP }
        saved = lambda do |amount, **env|
          with_env(released.merge(env.transform_keys(&:to_s))) { post shop_path(prepared, "discount"), params: { shop_variant: variant.id, amount: amount } }
          follow_redirect!
          flash_text
        end

        # The person's push of a moment ago holds the run back first.
        expect(saved.call("49")).to eq("Discount saved. It is not in the shop yet. A scheduled run writes it by itself, usually within the hour after the last push or check a person made of this product.")
        prepared.shop_pushes.update_all(created_at: 1.hour.ago)
        expect(saved.call("50")).to eq("Discount saved. It is not in the shop yet. A scheduled run writes it by itself, usually within the hour.")
        expect(page_text).to include("Only a confirmed run of keeping the stock and prices writes it")
        with_env(released) { get tab(prepared) }
        expect(page_text).to include("A scheduled run or a confirmed run of keeping the stock and prices writes it, and puts the regular price back once it is over.", "A scheduled run writes it by itself, usually within the hour.")
        by_hand = "Discount saved. It is not in the shop yet. Press \"Check stock and prices (dry run)\"."
        expect(saved.call("51", IMPORT_AUTOMATION_PRICES: "false")).to eq(by_hand)
        expect(saved.call("52", IMPORT_AUTOMATION_STOCK: "false")).to eq(by_hand)
        AutomationStop.stop!(by: "owner@example.com")
        expect(saved.call("53")).to eq(by_hand)

        expect(response.body).not_to include("prices-in-doubt")
        run = ImportRun.create!(stage: "dry_run", status: "blocked", trigger: "cli", started_at: Time.current, finished_at: Time.current, batch_limit: 1)
        push = lambda do |dry_run, **attributes|
          prepared.shop_pushes.create!(dry_run: dry_run, action: "maintain", started_by: Imports::Automation::BY, finished_at: Time.current, **attributes)
        end
        ScheduledMaintenance.create!(prepared_product: prepared, import_run: run, preview: push.call(true, status: "planned"), shop_domain: ShopifyHelpers::SHOP, lowers: false, prices_only: true,
                                     shop_push: push.call(false, status: "incomplete", problems: [ { "code" => "differs_after_write", "detail" => "x", "blocks" => false } ]),
                                     started_at: Time.current, status: "incomplete", finished_at: Time.current)
        get tab(prepared)
        expect(Nokogiri::HTML5(response.body).at_css("#prices-in-doubt").text.squish).to start_with("A price in the shop may be wrong")
        expect(response.body).not_to include("stock-in-doubt")
      end

      it "says what holds the scheduled run back, after a discount was saved or ended and beside it, and keeps one without an answer open" do
        prepared = sold_in_shop
        prepared.shop_pushes.update_all(created_at: 1.hour.ago)
        variant = ShopVariant.sole
        released = { "IMPORT_AUTOMATION" => "dry_run", "IMPORT_AUTOMATION_STOCK" => "true", "IMPORT_AUTOMATION_PRICES" => "true", "IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP, "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP }
        save_discount = lambda do |amount|
          post shop_path(prepared, "discount"), params: { shop_variant: variant.id, amount: amount }
          follow_redirect!
          flash_text
        end
        with_env(released) do
          # Something in the way that only the whole plan says.
          prepared.update_columns(title: nil)
          expect(save_discount.call("50")).to include("It is not in the shop yet. The scheduled run does not write it now.")
          expect(discount_row(variant)).to include("The scheduled run does not write it now.")
          prepared.update_columns(title: "Elden Ring - Messmer")

          Imports::Decisions.new(prepared.reload, by: "owner@example.com").pause("Waiting.")
          waits = "The scheduled run does not write it now. The product is not ready, or it is held: no discount starts or changes until it is."
          expect(save_discount.call("51")).to eq("Discount saved. It is not in the shop yet. #{waits}")
          expect(discount_row(variant)).to include(waits)

          # One a run sent, without an answer: its end is written whatever holds the product.
          variant.discounts.sole.update_columns(sent_at: 2.minutes.ago, sent: { "change" => "start", "run_id" => SecureRandom.uuid, "regular" => "100.0", "price" => "49.0", "compare_at" => "100.0", "from_price" => "100.0", "from_compare_at" => nil })
          get tab(prepared)
          expect(discount_row(variant)).to include("The shop did not answer the last write of this discount.")
          expect(end_button(prepared, variant)["data-turbo-confirm"]).to include("puts the regular price back")
          delete shop_path(prepared, "discount"), params: { shop_variant: variant.id }
          follow_redirect!
          expect(flash_text).to eq("Discount ended. The shop did not answer its last write and may show it. A scheduled run writes it by itself, usually within the hour.")
          expect(variant.discounts.sole).not_to be_closed
          expect(discount_row(variant)).to include("over, may still be in the shop")
        end
      end

      it "is written by a confirmed run of keeping the stock and prices, and put back by another" do
        prepared = sold_in_shop
        variant = ShopVariant.sole
        regular = prepared.variants.sole.price_eur
        post shop_path(prepared, "discount"), params: { shop_variant: variant.id, amount: "50" }

        released do
          check_stock(prepared)
          dry_run = latest
          get confirmation_path(prepared, dry_run)
          expect(page_text).to include(
            "A price is lowered only by a discount a person entered",
            "UpdateVariants: #{sku} price #{Shopify::ProductPlan.amount(regular - 50)} compare-at price #{Shopify::ProductPlan.amount(regular)} " \
            "(the discount of 50.00 off #{Shopify::ProductPlan.amount(regular)} starts)",
            "This writes the stock and prices of the product"
          )
          confirm(prepared, dry_run)
          perform_enqueued_jobs(only: ShopPushJob)
        end

        expect(latest).to have_attributes(dry_run: false, action: "maintain", status: "done")
        expect(shop.product["variants"]["nodes"].sole).to include("price" => Shopify::ProductPlan.amount(regular - 50), "compareAtPrice" => Shopify::ProductPlan.amount(regular))
        get tab(prepared)
        expect(discount_row(variant)).to include("in the shop since", "50.00 EUR off")
        expect(discount_row(variant)).not_to include("a run is due")

        delete shop_path(prepared, "discount"), params: { shop_variant: variant.id }
        follow_redirect!
        expect(flash_text).to eq("Discount ended. The shop still shows it. Press \"Check stock and prices (dry run)\".")
        expect(discount_row(variant)).to include("over, still in the shop", "a run is due", "taken back by anna@example.com")

        released do
          check_stock(prepared)
          confirm(prepared, latest)
          perform_enqueued_jobs(only: ShopPushJob)
        end

        expect(shop.product["variants"]["nodes"].sole).to include("price" => Shopify::ProductPlan.amount(regular), "compareAtPrice" => nil)
        get tab(prepared)
        expect(page_text).to include("the regular price was put back")
        expect(discount_row(variant)).to include("no discount")
      end

      it "is offered for a product the shop had once its variants are paired, with the shop's price as the regular one" do
        prepared = prepared_in(products: [ shop_product(variants: [ shop_variant("sku" => sku) ]) ])
        Imports::Decisions.new(prepared, by: "anna@example.com").link_shop_product(ShopifyHelpers::SHOP_PRODUCT_ID, basis: "title")
        get tab(prepared)
        expect(html.at_css("#discounts")).to be_nil

        check_stock(prepared)
        variant = ShopVariant.sole
        expect(discount_row(variant)).to include("regular price the shop's price when the discount starts", "no discount")

        post shop_path(prepared, "discount"), params: { shop_variant: variant.id, amount: "55" }
        follow_redirect!
        expect(discount_row(variant)).to include("55.00 EUR off, no last day", "waiting for a run")
      end

      it "takes no variant of another product, and no amount that is not one" do
        prepared = sold_in_shop
        variant = ShopVariant.sole
        other = stocked_product(skus: [ "other-sku" ], origin: "created", managed: true).shop_variants.sole

        post shop_path(prepared, "discount"), params: { shop_variant: other.id, amount: "10" }
        follow_redirect!
        expect(flash_text).to eq("That variant does not belong to this product. Load the page again.")

        delete shop_path(prepared, "discount"), params: { shop_variant: other.id }
        follow_redirect!
        expect(flash_text).to eq("That variant does not belong to this product. Load the page again.")

        { "0" => "The discount must be more than 0 EUR.", "ten" => "Enter the discount in EUR, for example 50 or 49,90.", "" => "Enter the discount in EUR, for example 50 or 49,90." }.each do |amount, message|
          post shop_path(prepared, "discount"), params: { shop_variant: variant.id, amount: amount }
          follow_redirect!
          expect(flash_text).to eq(message)
        end

        post shop_path(prepared, "discount"), params: { shop_variant: variant.id, amount: "10", ends_on: (FeedSettings.business_day - 1).iso8601 }
        follow_redirect!
        expect(flash_text).to eq("The last day of a discount must be today or later.")

        delete shop_path(prepared, "discount"), params: { shop_variant: variant.id }
        follow_redirect!
        expect(flash_text).to eq("There is no discount to end.")
        expect(Discount.count).to eq(0)
      end
    end
  end
end
