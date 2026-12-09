require "rails_helper"

# The write the confirmed admin action queues: one of the two places a
# client that may write is built (AGENTS.md). Everything it rests on is
# checked again when it runs, and it is taken up once.
RSpec.describe ShopPushJob do
  include ShopifyHelpers

  let(:supplier) { create(:fnc_supplier) }
  let(:attributes) do
    {
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6", edition_size: 199,
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", variants: [ { full_price: BigDecimal("609.00") } ]
    }
  end
  let!(:admin) { create(:admin_user, email: "anna@example.com") }
  let(:released) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN, "SHOPIFY_ADMIN_PUSH_ENABLED" => "true" } }

  attr_reader :shop

  around { |example| with_env(released) { example.run } }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  # A prepared product, the shop, and a dry run of the product a person
  # confirmed: the request the admin action makes.
  def confirmed_request(shop: ShopifyHelpers::SHOP, by: admin.email)
    prepared = prepare(supplier_listing(**attributes)).prepared
    @shop = WritableShop.new(self)
    Shopify::ReferenceSync.call(client: shopify_client)
    preview = Shopify::Push.new(by: by).call(prepared.reload)
    expect(preview).to have_attributes(dry_run: true, status: "planned")
    shopify_requests.clear
    prepared.shop_push_requests.create!(dry_run: false, confirms: preview, shop_domain: shop, requested_by: by, created_at: Time.current)
  end

  def write_of(request) = request.prepared_product.shop_pushes.written.sole
  def spy_on_clients
    allow(Shopify::Client).to receive(:new).and_call_original
    allow(Seal::Client).to receive(:new).and_call_original
  end

  it "writes the product the dry run was of, into the confirmed shop, for the person who confirmed it" do
    request = confirmed_request
    spy_on_clients

    described_class.perform_now(request.id)

    push = write_of(request)
    expect(push).to have_attributes(dry_run: false, action: "create", started_by: "anna@example.com", status: "incomplete")
    expect(shop.sent("CreateProduct").sole.dig("input", "status")).to eq("DRAFT")
    expect(request.prepared_product.shop_product).to have_attributes(origin: "created", shopify_product_id: shop.product["id"])
    expect(request.reload).to have_attributes(shop_push: push, started_at: be_present, finished_at: be_present)
    expect(Shopify::Client).to have_received(:new).with(allow_mutations: true).once
    expect(Seal::Client).to have_received(:new).with(allow_writes: true).once
  end

  it "is taken up once: run again, as Solid Queue does after a worker stopped, it sends nothing" do
    request = confirmed_request

    described_class.perform_now(request.id)
    sent = shopify_requests.size
    described_class.perform_now(request.id)
    described_class.perform_now(request.id)

    expect(shop.sent("CreateProduct").size).to eq(1)
    expect(shopify_requests.size).to eq(sent)
    expect(ShopPush.written.count).to eq(1)
  end

  it "rests on its dry run once: the table takes no second write confirming the same dry run" do
    request = confirmed_request

    expect {
      request.prepared_product.shop_push_requests.create!(dry_run: false, confirms: request.confirms, shop_domain: ShopifyHelpers::SHOP, requested_by: admin.email, created_at: Time.current)
    }.to raise_error(ActiveRecord::RecordNotUnique)
  end

  describe "checked again when it runs" do
    it "writes nothing while pushes from the admin interface are not released, and builds no client at all" do
      request = confirmed_request
      spy_on_clients

      with_env("SHOPIFY_ADMIN_PUSH_ENABLED" => "") { described_class.perform_now(request.id) }

      expect(write_of(request)).to have_attributes(status: "blocked", problems: [ { "code" => "push_not_released", "detail" => ShopPushJob::NOT_RELEASED, "blocks" => true } ])
      expect(Shopify::Client).not_to have_received(:new)
      expect(Seal::Client).not_to have_received(:new)
      expect(shopify_requests).to be_empty
      expect(request.reload.shop_push).to eq(write_of(request))
    end

    it "writes nothing when the shop configured now is not the one that was confirmed" do
      request = confirmed_request(shop: "another-shop.myshopify.com")
      spy_on_clients

      described_class.perform_now(request.id)

      expect(write_of(request).problems.sole).to include("code" => "push_not_confirmed", "detail" => "The write was confirmed for another-shop.myshopify.com, and the shop configured now is #{ShopifyHelpers::SHOP}. Nothing was sent.")
      expect(Shopify::Client).not_to have_received(:new)
      expect(shopify_requests).to be_empty
    end

    it "writes nothing for a person who is no longer an administrator" do
      request = confirmed_request
      admin.destroy!

      described_class.perform_now(request.id)

      expect(write_of(request).problems.sole).to include("code" => "push_not_confirmed", "detail" => "anna@example.com is not an administrator (any more). Nothing was sent.")
      expect(shopify_requests).to be_empty
    end

    it "writes nothing when the dry run is of another product" do
      request = confirmed_request
      other = prepare(supplier_listing(**attributes, character: "Malenia", original_title: "Elden Ring Malenia 1/6 Scale Statue")).prepared
      ShopPushRequest.where(id: request.id).update_all(prepared_product_id: other.id)

      described_class.perform_now(request.id)

      expect(other.shop_pushes.written.sole.problems.sole).to include("code" => "push_not_confirmed", "detail" => "The confirmed dry run is of another product. Nothing was sent.")
      expect(shop.mutations).to be_empty
    end

    it "writes nothing when a decision was made after the dry run" do
      request = confirmed_request
      Imports::Decisions.new(request.prepared_product, by: "anna@example.com").flag("Look at the box first.")

      described_class.perform_now(request.id)

      expect(write_of(request)).to have_attributes(status: "blocked", problems: [ a_hash_including("code" => "preview_outdated") ])
      expect(shopify_requests).to be_empty
    end

    it "records that the product was being prepared, and sends nothing" do
      request = confirmed_request
      allow(Imports::Lock).to receive(:with_prepared_product).and_yield(false)

      described_class.perform_now(request.id)

      expect(write_of(request).problems.sole).to include("code" => "product_busy")
      expect(shopify_requests).to be_empty
    end
  end

  it "is never retried: a write that broke ends the request, records how far it got, and is not queued again" do
    request = confirmed_request
    allow(Shopify::Completion).to receive(:call).and_raise(RuntimeError, "boom")

    expect { described_class.perform_now(request.id) }.to raise_error(RuntimeError, "boom")
    expect(request.reload).to have_attributes(started_at: be_present, finished_at: be_present)
    expect(write_of(request)).to have_attributes(status: "failed")
    expect(write_of(request).steps.map { |step| [ step["name"], step["status"] ] }).to eq([ %w[create_product ok], %w[push failed] ])
    expect(ActiveJob::Base.queue_adapter.enqueued_jobs).to be_empty

    described_class.perform_now(request.id)
    expect(shop.sent("CreateProduct").size).to eq(1)
  end

  it "does nothing for a dry run, or a request that is gone" do
    request = confirmed_request
    ShopPushRequest.where(id: request.id).update_all(dry_run: true, confirms_id: nil, shop_domain: nil)

    expect { described_class.perform_now(request.id) }.not_to change(ShopPush, :count)
    expect { described_class.perform_now(-1) }.not_to raise_error
    expect(shopify_requests).to be_empty
  end
end
