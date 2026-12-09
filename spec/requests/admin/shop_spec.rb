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
end
