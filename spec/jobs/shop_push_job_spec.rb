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

  # What an example queued is not the next example's: nothing clears the test adapter here.
  after { ActiveJob::Base.queue_adapter.enqueued_jobs.clear }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  # A prepared product, the shop, and a dry run of the product a person
  # confirmed: the request the admin action makes. listing_read: when the
  # supplier's listing was last read before the dry run; references_read:
  # when the shop's references it rests on were read (default: just before).
  def confirmed_request(shop: ShopifyHelpers::SHOP, by: admin.email, listing_read: nil, references_read: nil)
    prepared = prepare(supplier_listing(**attributes)).prepared
    prepared.supplier_product.update_columns(last_scraped_at: listing_read) if listing_read
    @shop = WritableShop.new(self)
    Shopify::ReferenceSync.call(client: shopify_client)
    ShopReference.update_all(read_at: references_read) if references_read
    preview = Shopify::Push.new(by: by).call(prepared.reload)
    expect(preview).to have_attributes(dry_run: true, status: "planned")
    shopify_requests.clear
    prepared.shop_push_requests.create!(dry_run: false, confirms: preview, shop_domain: shop, requested_by: by, created_at: Time.current)
  end

  # A further dry run of the product a person confirmed, in the shop the example has.
  def confirmed_request_of(prepared, by: admin.email)
    preview = Shopify::Push.new(by: by).call(prepared.reload)
    prepared.shop_push_requests.create!(dry_run: false, confirms: preview, shop_domain: ShopifyHelpers::SHOP, requested_by: by, created_at: Time.current)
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

  # Owner, 2026-12-11: a write runs the code of its dry run, which reads a
  # listing again whose reading is too old for the starting stock.
  describe "the supplier's listing" do
    # The synchronisation, as a reader sees it: the listings read, with what the supplier states.
    def supplier_reads(**listing)
      read = []
      allow(Shopify::Maintenance).to receive(:read_listings) do |ids|
        read << ids
        Product.where(id: ids).update_all(last_scraped_at: Time.current, last_attempted_at: Time.current, **listing)
        []
      end
      read
    end

    it "is not read again by a write whose dry run read it" do
      read = supplier_reads
      request = confirmed_request(listing_read: 4.days.ago)
      expect(read.size).to eq(1)

      described_class.perform_now(request.id)

      expect(read.size).to eq(1)
      expect(write_of(request).steps.map { |step| step["name"] }).not_to include("listings")
      expect(shop.sent("CreateProduct").sole.dig("input", "variants", 0, "inventoryQuantities", 0, "quantity")).to eq(2)
    end

    it "is read by a write when it went stale after the dry run, and nothing is sent where the plan is no longer the dry run's" do
      request = confirmed_request
      listing = request.prepared_product.supplier_product
      listing.update_columns(last_scraped_at: 73.hours.ago)
      read = supplier_reads(stock_quantity: 1)

      described_class.perform_now(request.id)

      push = write_of(request)
      expect(read).to eq([ [ listing.id ] ])
      expect(push).to have_attributes(dry_run: false, status: "blocked")
      expect(push.problems.map { |problem| problem["code"] }).to include("preview_outdated")
      expect(shop.mutations).to be_empty
      expect(request.prepared_product.reload.shop_product).to be_nil
    end
  end

  # Owner, 2026-12-11: a write reads the shop's references again where they
  # went out of date after its dry run, with the client it was built with,
  # and goes on only with the dry run's plan.
  describe "the shop's references" do
    def reference_requests = shopify_requests.select { |body| Shopify::Document.name(body["query"]).start_with?("Reference") }

    it "are read by a write when they went out of date after the dry run, and the unchanged plan goes through" do
      request = confirmed_request(references_read: 23.hours.ago)
      ShopReference.update_all(read_at: 25.hours.ago)
      spy_on_clients

      described_class.perform_now(request.id)

      push = write_of(request)
      expect(push).to have_attributes(dry_run: false, action: "create", status: "incomplete")
      expect(push.steps.first).to include("name" => "references", "status" => "ok")
      # The reading's time is not part of the plan's digest: the plan is the dry run's.
      expect(push.plan_digest).to eq(request.confirms.plan_digest)
      expect(shop.sent("CreateProduct").size).to eq(1)
      expect(ShopReference.minimum(:read_at)).to be > 1.minute.ago
      expect(reference_requests.flat_map { |body| Shopify::Document.operations(body["query"]) }.uniq).to eq(%w[query])
      expect(Shopify::Client).to have_received(:new).once
    end

    it "refuse a write whose plan the reading changed: preview_outdated, and nothing is written" do
      request = confirmed_request
      ShopReference.update_all(read_at: 25.hours.ago)
      # The shop keeps its stock at another location since the dry run.
      shop.define_singleton_method(:reference_locations) do |_variables|
        { "locations" => { "nodes" => [
          { "id" => "gid://shopify/Location/12", "name" => "New Warehouse", "isActive" => true, "fulfillsOnlineOrders" => true, "isFulfillmentService" => false }
        ] } }
      end

      described_class.perform_now(request.id)

      push = write_of(request)
      expect(push).to have_attributes(dry_run: false, status: "blocked")
      expect(push.problems.map { |problem| problem["code"] }).to include("preview_outdated")
      expect(push.steps.map { |step| step.values_at("name", "status") }).to eq([ %w[references ok] ])
      expect(shop.mutations).to be_empty
      expect(request.prepared_product.reload.shop_product).to be_nil
      expect(ShopReference.where(kind: "location").pluck(:shop_id)).to eq([ "gid://shopify/Location/12" ])
    end
  end

  # #97: the dry run of the activation follows a push that left a complete draft, without a click.
  describe "the dry run of the activation" do
    include ActiveJob::TestHelper

    it "is queued for the person after a push that created the draft and read back done, and it sends nothing itself" do
      request = confirmed_request
      seal_with
      sent = nil

      with_env("SEAL_API_TOKEN" => SealHelpers::SEAL_TOKEN) do
        expect { described_class.perform_now(request.id) }.to have_enqueued_job(ShopPreviewJob).exactly(:once)
        sent = shopify_requests.size
      end

      expect(write_of(request)).to have_attributes(status: "done", action: "create", product_status: "DRAFT")
      asked = request.prepared_product.shop_push_requests.where(dry_run: true).sole
      expect(asked).to have_attributes(activate: true, maintain: false, requested_by: admin.email, started_at: nil)
      expect(request.reload.finished_at).to be <= asked.created_at
      expect(shopify_requests.size).to eq(sent)
      expect(shop.product["status"]).to eq("DRAFT")
    end

    it "is not queued after a push that left something missing, was blocked or failed" do
      request = confirmed_request
      expect { described_class.perform_now(request.id) }.not_to have_enqueued_job(ShopPreviewJob)
      expect(write_of(request).status).to eq("incomplete")

      blocked = confirmed_request_of(request.prepared_product)
      Imports::Decisions.new(request.prepared_product, by: admin.email).flag("Wait.")
      expect { described_class.perform_now(blocked.id) }.not_to have_enqueued_job(ShopPreviewJob)
      expect(ShopPush.written.order(:id).last.status).to eq("blocked")
      expect(ShopPushRequest.where(dry_run: true).count).to eq(0)
    end

    it "is not queued after a push that completed a product a person had activated in the shop: there is no draft to read" do
      request = confirmed_request
      described_class.perform_now(request.id)
      prepared = request.prepared_product
      expect(write_of(request)).to have_attributes(status: "incomplete", product_status: "DRAFT")
      shop.product["status"] = "ACTIVE"
      seal_with

      with_env("SEAL_API_TOKEN" => SealHelpers::SEAL_TOKEN) do
        completing = confirmed_request_of(prepared)
        expect { described_class.perform_now(completing.id) }.not_to have_enqueued_job(ShopPreviewJob)
      end

      expect(prepared.shop_pushes.written.order(:id).last).to have_attributes(status: "done", action: "complete", product_status: "ACTIVE")
      expect(ShopPushRequest.where(dry_run: true).count).to eq(0)
    end

    it "is not queued after an activation or a maintenance run" do
      request = confirmed_request
      seal_with
      with_env("SEAL_API_TOKEN" => SealHelpers::SEAL_TOKEN) { described_class.perform_now(request.id) }
      prepared = request.prepared_product
      ShopPushRequest.where(dry_run: true).delete_all

      activation = Shopify::Push.new(by: admin.email, activate: true).call(prepared.reload)
      expect(activation).to have_attributes(status: "planned", action: "activate")
      activate = prepared.shop_push_requests.create!(dry_run: false, confirms: activation, shop_domain: ShopifyHelpers::SHOP, requested_by: admin.email, created_at: Time.current)
      expect { described_class.perform_now(activate.id) }.not_to have_enqueued_job(ShopPreviewJob)

      expect(ShopPush.written.order(:id).last).to have_attributes(status: "done", action: "activate", product_status: "ACTIVE")
      expect(ShopPushRequest.where(dry_run: true).count).to eq(0)
    end
  end

  # #97: one request, up to four runs, and everything said again before each write.
  describe "\"Push & activate\"" do
    around { |example| with_env("SEAL_API_TOKEN" => SealHelpers::SEAL_TOKEN) { example.run } }

    # The click on the product's page: a ready product the scheduled run read, and the request for what the page offered.
    def clicked(by: admin.email, shop_domain: ShopifyHelpers::SHOP)
      prepared = prepare(supplier_listing(**attributes)).prepared
      @shop = WritableShop.new(self)
      seal_with
      Shopify::ReferenceSync.call(client: shopify_client)
      Shopify::Push.new(by: Imports::Automation::BY).call(prepared.reload)
      offer = Shopify::PushAndActivate.offer(prepared.reload)
      expect(offer).to have_attributes(refusal: nil, kind: :push)
      shopify_requests.clear
      prepared.shop_push_requests.create!(dry_run: false, combined: true, confirms: offer.basis, plan_digest: offer.digest, shop_domain: shop_domain, requested_by: by,
                                          created_at: Time.current)
    end

    # A further click for the product of the example, on the push the page shows by then.
    def clicked_again(**attributes)
      prepared = PreparedProduct.sole
      Shopify::Push.new(by: Imports::Automation::BY).call(prepared.reload)
      offer = Shopify::PushAndActivate.offer(prepared.reload)
      shopify_requests.clear
      prepared.shop_push_requests.create!(dry_run: false, combined: true, confirms: offer.basis, plan_digest: offer.digest, requested_by: admin.email, created_at: Time.current,
                                          **attributes)
    end

    def runs(request) = request.prepared_product.shop_pushes.where("id > ?", request.confirms_id).order(:id).map { |push| [ push.dry_run?, push.action, push.status ] }

    it "creates the product and activates it in one job, with one pair of clients that may write, and queues nothing" do
      request = clicked
      spy_on_clients

      expect { described_class.perform_now(request.id) }.not_to have_enqueued_job

      expect(runs(request)).to eq([ [ true, "create", "planned" ], [ false, "create", "done" ], [ true, "activate", "planned" ], [ false, "activate", "done" ] ])
      expect(request.prepared_product.shop_pushes.where("id > ?", request.confirms_id).pluck(:started_by).uniq).to eq([ admin.email ])
      expect(shop.product["status"]).to eq("ACTIVE")
      expect(request.reload).to have_attributes(finished_at: be_present, shop_push: have_attributes(action: "activate", status: "done", dry_run: false))
      expect(Shopify::Client).to have_received(:new).with(allow_mutations: true).once
      expect(Seal::Client).to have_received(:new).with(allow_writes: true).once
      expect(Shopify::Client).not_to have_received(:new).with(allow_mutations: false)
    end

    it "is taken up once: run again it sends nothing, and the product is created once" do
      request = clicked
      described_class.perform_now(request.id)
      sent = shopify_requests.size

      described_class.perform_now(request.id)

      expect(shopify_requests.size).to eq(sent)
      expect(shop.sent("CreateProduct").size).to eq(1)
      expect(shop.products.size).to eq(1)
    end

    it "sends nothing, not even a query, where the switch is off when it runs" do
      request = clicked
      with_env("SHOPIFY_ADMIN_PUSH_ENABLED" => "false") { described_class.perform_now(request.id) }

      expect(write_of(request).problems.sole).to include("code" => "push_not_released")
      expect(shopify_requests).to be_empty
    end

    it "sends nothing, not even a query, for a person who is no administrator, or for another shop than the configured one" do
      [ -> { clicked(by: "nobody@example.com") }, -> { clicked_again(shop_domain: "another-shop.myshopify.com") } ].each do |click|
        request = click.call
        described_class.perform_now(request.id)
        expect(request.reload.shop_push.problems.sole).to include("code" => "push_not_confirmed")
        expect(shopify_requests).to be_empty
      end
    end

    it "asks again before the activation: a switch taken back after the push leaves the draft, and its status is not sent" do
      request = clicked
      shop.on("Publish") { ENV["SHOPIFY_ADMIN_PUSH_ENABLED"] = "false" }

      described_class.perform_now(request.id)

      expect(runs(request)).to eq([ [ true, "create", "planned" ], [ false, "create", "done" ], [ true, "activate", "planned" ], [ false, nil, "blocked" ] ])
      expect(request.reload.shop_push.problems.sole).to include("code" => "push_not_released")
      expect(shop.product["status"]).to eq("DRAFT")
    end

    it "asks again before the activation: a person who is no administrator any more activates nothing" do
      request = clicked
      shop.on("Publish") { admin.destroy! }

      described_class.perform_now(request.id)

      # The row says what the chain's push sent before it, not "nothing".
      expect(request.reload.shop_push.problems.sole).to include(
        "code" => "push_not_confirmed",
        "detail" => "anna@example.com is not an administrator (any more). The product was created as a draft and is not activated. #{Shopify::PushAndActivate::READ}"
      )
      expect(shop.product["status"]).to eq("DRAFT")
    end

    it "leaves a draft and a doubt when its process stops between two runs: nothing is half-claimed, a second run sends nothing, and a person's dry runs bring the button back" do
      request = clicked
      shop.on("Publish") { raise Interrupt }

      expect { described_class.perform_now(request.id) }.to raise_error(Interrupt)

      prepared = request.prepared_product.reload
      expect(request.reload).to have_attributes(started_at: be_present, finished_at: nil, shop_push_id: nil)
      expect(prepared.shop_product).to have_attributes(origin: "created", shopify_product_id: shop.product["id"])
      expect(shop.product["status"]).to eq("DRAFT")
      sent = shopify_requests.size
      described_class.perform_now(request.id)
      expect(shopify_requests.size).to eq(sent)
      expect(Shopify::PushAndActivate.offer(prepared).refusal).to eq(Shopify::PushAndActivate::DOUBT)

      # The scheduled run's dry run lifts nothing; a dry run a person asked for does.
      Shopify::Push.new(by: Imports::Automation::BY).call(prepared)
      expect(Shopify::PushAndActivate.offer(prepared.reload).refusal).to eq(Shopify::PushAndActivate::DOUBT)
      asked = prepared.shop_push_requests.create!(dry_run: true, requested_by: admin.email, created_at: Time.current)
      ShopPreviewJob.perform_now(asked.id)
      # The doubt is gone. The run never read the new product back, so its starting stock is not known to be there:
      # the page sends to the stock first.
      unverified = Shopify::PushAndActivate.offer(prepared.reload).refusal
      expect(unverified).to eq("#{Shopify::PushAndActivate::UNVERIFIED}: activated now, it could be visible without that stock. #{Shopify::PushAndActivate::STOCK_READ}")
      expect(Shopify::PushAndActivate.next_step(unverified)).to eq(:stock)

      # A reading of the stock finds the number the import put there, and the next reading of the shop offers the button.
      prepared.supplier_product.update_columns(last_scraped_at: Time.current, availability: "preorder", last_error: nil)
      expect(Shopify::Push.new(by: admin.email, maintain: true).call(prepared.reload)).to have_attributes(dry_run: true, action: "maintain")
      again = prepared.shop_push_requests.create!(dry_run: true, requested_by: admin.email, created_at: Time.current)
      ShopPreviewJob.perform_now(again.id)
      offer = Shopify::PushAndActivate.offer(prepared.reload)
      expect(offer).to have_attributes(refusal: nil, basis: again.reload.shop_push, kind: :complete)
      expect(shop.sent("CreateProduct").size).to eq(1)
    end

    it "records an error of a run and ends: the request is over, and nothing is tried again" do
      request = clicked
      allow(Shopify::Preview).to receive(:sends?).and_wrap_original do |original, push|
        raise "broken" if push.activation?

        original.call(push)
      end

      expect { described_class.perform_now(request.id) }.to raise_error(RuntimeError, "broken")

      expect(request.reload).to have_attributes(finished_at: be_present, shop_push_id: nil)
      expect(shop.product["status"]).to eq("DRAFT")
      expect(Shopify::PushAndActivate.offer(request.prepared_product.reload).refusal).to eq(Shopify::PushAndActivate::DOUBT)
    end

    it "leaves the product to whoever holds its lock" do
      request = clicked
      allow(Imports::Lock).to receive(:with_prepared_product).and_yield(false)

      described_class.perform_now(request.id)

      expect(write_of(request).problems.sole).to include("code" => "product_busy")
      expect(shop.mutations).to be_empty
    end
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

    # #76: the switch saved off on the settings page after the request, while Heroku still says on.
    it "writes nothing where the switch was saved off on the settings page after the request" do
      request = confirmed_request
      spy_on_clients
      confirmed_save("SHOPIFY_ADMIN_PUSH_ENABLED", "false", owner: create_owner)

      described_class.perform_now(request.id)

      expect(write_of(request)).to have_attributes(status: "blocked", problems: [ { "code" => "push_not_released", "detail" => ShopPushJob::NOT_RELEASED, "blocks" => true } ])
      expect(Shopify::Client).not_to have_received(:new)
      expect(shopify_requests).to be_empty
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

  # Owner, 2026-12-10: the job activates a draft when that is what the
  # confirmed dry run was of, and does nothing else then.
  describe "an activation" do
    let(:group) { { "id" => "gid://shopify/SellingPlanGroup/77160218953", "name" => "Partial Payments" } }

    # A complete draft the import created, and a confirmed dry run of its activation.
    def confirmed_activation
      request = confirmed_request
      described_class.perform_now(request.id)
      prepared = request.prepared_product
      shop.join_group(shop.product["id"], group)
      preview = Shopify::Push.new(by: admin.email, activate: true).call(prepared.reload)
      expect(preview).to have_attributes(dry_run: true, status: "planned", action: "activate")
      shop.mutations.clear
      prepared.shop_push_requests.create!(dry_run: false, confirms: preview, shop_domain: ShopifyHelpers::SHOP, requested_by: admin.email, created_at: Time.current)
    end

    it "sends the status of the draft and nothing else, for the person who confirmed it" do
      request = confirmed_activation

      described_class.perform_now(request.id)

      expect(shop.mutations).to eq([ [ "UpdateProduct", { "product" => { "id" => shop.product["id"], "status" => "ACTIVE" } } ] ])
      expect(request.reload.shop_push).to have_attributes(dry_run: false, action: "activate", status: "done", started_by: "anna@example.com", product_status: "ACTIVE")
      expect(request).to be_activation
    end

    it "takes its kind from the dry run it confirms: the dry run of a push activates nothing" do
      request = confirmed_request

      described_class.perform_now(request.id)

      expect(request).not_to be_activation
      expect(shop.product["status"]).to eq("DRAFT")
      # The product is updated with its images, and never with a status.
      expect(shop.sent("UpdateProduct").map { |variables| variables["product"].keys }).to eq([ %w[id] ])
    end

    it "needs the release like every write, checked when it runs" do
      request = confirmed_activation

      with_env("SHOPIFY_ADMIN_PUSH_ENABLED" => "false") { described_class.perform_now(request.id) }

      expect(shop.mutations).to be_empty
      expect(shop.product["status"]).to eq("DRAFT")
      expect(request.reload.shop_push.problems.sole).to include("code" => "push_not_released")
    end

    it "is stopped by what changed since the dry run: a draft a person archived stays archived" do
      request = confirmed_activation
      shop.product["status"] = "ARCHIVED"

      described_class.perform_now(request.id)

      expect(shop.mutations).to be_empty
      expect(request.reload.shop_push).to have_attributes(status: "blocked", action: "activate")
      expect(request.shop_push.problems).to include(a_hash_including("code" => "not_a_draft"))
    end

    it "cannot be said of a write: the database takes the kind of a write from its dry run" do
      request = confirmed_activation

      expect { ShopPushRequest.where(id: request.id).update_all(activate: true) }.to raise_error(ActiveRecord::StatementInvalid, /shop_push_requests_a_write_takes_its_kind_from_the_preview/)
    end
  end

  # Owner, 2026-12-08 and 2026-12-10: the stock is kept by a maintenance run,
  # written only where a write is written, with the same conditions.
  describe "a maintenance run" do
    let(:sku) { "dragon-studio-messmer" }

    # A product the import created whose two units were sold, the supplier's
    # listing just read, and a confirmed dry run of the maintenance run.
    def confirmed_maintenance
      request = confirmed_request
      described_class.perform_now(request.id)
      prepared = request.prepared_product
      shop.sell(sku, 2)
      prepared.supplier_product.update_columns(last_scraped_at: Time.current)
      preview = Shopify::Push.new(by: admin.email, maintain: true).call(prepared.reload)
      expect(preview).to have_attributes(dry_run: true, status: "planned", action: "maintain")
      shop.mutations.clear
      prepared.shop_push_requests.create!(dry_run: false, confirms: preview, shop_domain: ShopifyHelpers::SHOP, requested_by: admin.email, created_at: Time.current)
    end

    it "writes the stock the dry run showed and nothing else, for the person who confirmed it" do
      request = confirmed_maintenance

      described_class.perform_now(request.id)

      expect(shop.mutations.map(&:first)).to eq(%w[SetStock])
      expect(shop.stock_of(sku)).to eq(2)
      expect(request.reload.shop_push).to have_attributes(dry_run: false, action: "maintain", status: "done", started_by: "anna@example.com")
      expect(request).to be_maintenance
      expect(StockEntry.order(:id).last).to have_attributes(reason: "refill", recorded_by: "anna@example.com", run_id: request.shop_push.run_id)
    end

    it "needs the release like every write, checked when it runs" do
      request = confirmed_maintenance

      with_env("SHOPIFY_ADMIN_PUSH_ENABLED" => "false") { described_class.perform_now(request.id) }

      expect(shop.mutations).to be_empty
      expect(request.reload.shop_push.problems.sole).to include("code" => "push_not_released")
    end

    it "is stopped by a sale since the dry run" do
      request = confirmed_maintenance
      shop.stock!(sku, 1)

      described_class.perform_now(request.id)

      expect(shop.mutations).to be_empty
      expect(request.reload.shop_push).to have_attributes(status: "blocked", action: "maintain")
      expect(request.shop_push.problems.sole).to include("code" => "preview_outdated")
    end

    it "cannot be said of a write: the database takes the kind of a write from its dry run" do
      request = confirmed_maintenance

      expect { ShopPushRequest.transaction(requires_new: true) { ShopPushRequest.where(id: request.id).update_all(maintain: true) } }
        .to raise_error(ActiveRecord::StatementInvalid, /shop_push_requests_maintenance_takes_its_kind_from_preview/)
      # And a dry run is of one kind.
      expect { ShopPushRequest.transaction(requires_new: true) { request.prepared_product.shop_push_requests.create!(dry_run: true, maintain: true, activate: true, requested_by: admin.email, created_at: Time.current) } }
        .to raise_error(ActiveRecord::StatementInvalid, /shop_push_requests_one_kind_of_run/)
    end
  end
end
