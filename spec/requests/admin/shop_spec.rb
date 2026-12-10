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

  it "reads the shop in a job, and the page shows what the job recorded" do
    prepared = prepared_in

    get tab(prepared)
    expect(page_text).to include("Not linked to a product of the shop: a push would create a new draft.", "The shop has not been read for this product yet.")

    expect { post shop_path(prepared, "preview") }.to have_enqueued_job(ShopPreviewJob)
    expect(response).to redirect_to("#{tab(prepared)}#shop")
    expect(ShopPushRequest.sole).to have_attributes(dry_run: true, requested_by: "anna@example.com", started_at: nil)
    expect(shopify_requests).to be_empty

    get tab(prepared)
    expect(page_text).to include("reading the shop…")
    expect(html.at_css("[data-controller='refresh']")).to be_present

    read_shop
    get tab(prepared)

    expect(ShopPush.sole).to have_attributes(dry_run: true, status: "planned", started_by: "anna@example.com", matches: [])
    expect(ShopPushRequest.sole).to have_attributes(shop_push: ShopPush.sole, finished_at: be_present)
    expect(page_text).to include("The shop had nothing like this product", "Dry run", "create a draft", "create product: planned")
    expect(html.at_css("[data-controller='refresh']")).to be_nil
    expect(operations_sent).to eq(%w[query])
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

    expect(flash_text).to eq("The shop is being read or written for this product already. Wait for it to finish.")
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

      expect(page_text).to include("A reading asked for", "by anna@example.com was not taken up within ten minutes: are the background jobs running?")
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

    it "is linked by a person's word, from what the reading found, without asking the shop" do
      prepared = prepared_in(products: [ shop_product ])
      preview(prepared)
      shopify_requests.clear

      post shop_path(prepared, "link"), params: { shop_product: ShopifyHelpers::SHOP_PRODUCT_ID }
      follow_redirect!

      expect(flash_text).to eq("Linked to #{ShopifyHelpers::SHOP_PRODUCT_ID} \"#{title}\". Read the shop again to see what it lacks.")
      expect(prepared.reload.shop_product).to have_attributes(shopify_product_id: ShopifyHelpers::SHOP_PRODUCT_ID, origin: "existing", basis: "title", linked_by: "anna@example.com")
      expect(prepared.decisions.sole).to have_attributes(action: "link_shop_product", decided_by: "anna@example.com")
      expect(page_text).to include("the shop had it", "this product")
      expect(shopify_requests).to be_empty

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

      expect { post shop_path(prepared, "other_statue"), params: { shop_product: ShopifyHelpers::SHOP_PRODUCT_ID } }.to have_enqueued_job(ProductPreparationJob)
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

  describe "a push" do
    def confirmation_path(prepared, preview) = "#{shop_path(prepared, 'push')}?preview=#{preview.id}"
    def confirm(prepared, preview, shop: ShopifyHelpers::SHOP) = post(shop_path(prepared, "push"), params: { preview_id: preview.id, shop: shop })
    def writes = ShopPushRequest.where(dry_run: false)
    def released = with_env("SHOPIFY_ADMIN_PUSH_ENABLED" => "true") { yield }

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
        expect(flash_text).to eq("Not pushed. The confirmation named another shop than the one configured now (#{ShopifyHelpers::SHOP}). Look at it again.")
        expect { post shop_path(prepared, "push"), params: { preview_id: dry_run.id } }.not_to have_enqueued_job(ShopPushJob)

        expect { confirm(prepared, dry_run) }.to have_enqueued_job(ShopPushJob)
        expect(response).to redirect_to("#{tab(prepared)}#shop")
        expect(writes.sole).to have_attributes(confirms: dry_run, shop_domain: ShopifyHelpers::SHOP, requested_by: "anna@example.com", started_at: nil)
        expect(shop.mutations).to be_empty

        perform_enqueued_jobs(only: ShopPushJob)
        get tab(prepared)

        expect(shop.sent("CreateProduct").sole.dig("input", "status")).to eq("DRAFT")
        expect(ShopPush.recent.first).to have_attributes(dry_run: false, started_by: "anna@example.com", status: "incomplete", action: "create")
        expect(page_text).to include("created by the import", "Write", "create product: ok")
        expect(html.at_css("a[href^='#{shop_path(prepared, 'push')}']")).to be_nil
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
        expect(flash_text).to eq("\"#{title}\" is another statue. It has this product's title: the product is prepared again and gets a number.")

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
        expect(flash_text).to eq("Not pushed. This dry run was confirmed already: one dry run, one write.")

        expect(writes.count).to eq(1)
        perform_enqueued_jobs(only: ShopPushJob)

        confirm(prepared, dry_run)
        follow_redirect!
        expect(flash_text).to eq("Not pushed. The product was read or pushed again after this preview: use the latest one.")

        expect(shop.sent("CreateProduct").size).to eq(1)
        expect(ShopPush.written.count).to eq(1)
      end
    end

    it "is not offered from a dry run that found something in the way" do
      released do
        prepared = prepared_in(products: [ shop_product ])
        preview(prepared)

        expect(page_text).to include("A push, or an activation, is offered from the latest dry run. The preview found something in the way: settle it and read the shop again.")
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
          expect(page_text).to include("A push, or an activation, is offered from the latest dry run. The preview is older than 30 minutes: read the shop again.")
          confirm(prepared, dry_run)
          follow_redirect!
          expect(flash_text).to eq("Not pushed. The preview is older than 30 minutes: read the shop again.")
        end

        prepared.variants.first.update_columns(price_eur: prepared.variants.first.price_eur + 10)
        get confirmation_path(prepared, dry_run)
        expect(flash_text).to eq("Nothing can be pushed from this dry run. #{Shopify::Preview::CHANGED}")

        Imports::Decisions.new(prepared, by: "anna@example.com").flag("Look at the box first.")
        get tab(prepared)
        expect(page_text).to include("A decision about the product was made after the preview: read the shop again.")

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
        expect(flash_text).to eq("Reading the shop to see whether the draft can be activated… Nothing is written: this is a dry run.")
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
        expect(flash_text).to eq("Activating the draft in #{ShopifyHelpers::SHOP}… The page shows what came of it once the job is done.")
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
        expect(page_text).to include("draft_incomplete The draft still lacks selling_plan: push it first.", "The preview found something in the way")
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
      expect(page_text).to include("the shop had it")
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
end
