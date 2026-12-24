require "rails_helper"

# "Push & activate" (#97): one confirmation, up to four runs of
# Shopify::Push, each resting on the one before, and every way the chain
# ends. Against the stand-in shop (spec/support/writable_shop.rb).
RSpec.describe Shopify::PushAndActivate do
  include ShopifyHelpers

  let(:supplier) { create(:fnc_supplier) }
  let(:attributes) do
    {
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6", edition_size: 199,
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", variants: [ { full_price: BigDecimal("609.00") } ]
    }
  end
  let(:by) { "anna@example.com" }
  let(:scheduled) { Imports::Automation::BY }
  let(:waits) { [] }
  let(:asked) { [] }

  attr_reader :shop, :seal

  around { |example| with_env("SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN) { example.run } }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  # A ready product and the shop, its references read, and Seal with its rule.
  def prepared_in(seal: true, **shop_options)
    prepared = prepare(supplier_listing(**attributes)).prepared
    @shop = WritableShop.new(self, **shop_options)
    @seal = seal ? seal_with : Seal::Client.new(token: nil)
    Shopify::ReferenceSync.call(client: shopify_client)
    shopify_requests.clear
    prepared.reload
  end

  def reading_seal = seal.configured? ? Seal::Client.new(token: SealHelpers::SEAL_TOKEN) : seal
  def dry_run(prepared, by: self.by, **kind) = Shopify::Push.new(by: by, client: shopify_client, seal: reading_seal, **kind).call(prepared.reload)
  def offer(prepared) = described_class.offer(prepared.reload)

  # The click: the request the POST makes for what the page offers now.
  def click(prepared)
    offered = offer(prepared)
    expect(offered.refusal).to be_nil
    prepared.shop_push_requests.create!(dry_run: false, combined: true, confirms: offered.basis, plan_digest: offered.digest, shop_domain: ShopifyHelpers::SHOP,
                                        requested_by: by, created_at: Time.current)
  end

  # The chain as the job runs it, with the clients a confirmed write gets.
  def chain(request, may_write: -> { asked << :write and nil }, now: -> { Time.current })
    request.claim!
    last = described_class.new(request, client: shopify_client(allow_mutations: true), seal: seal, write: true, may_write: may_write, reader: shopify_client,
                                        seal_reader: reading_seal, now: now, sleeper: ->(seconds) { waits << seconds }).call
    request.finish!(last)
    last
  end

  # What the page says of the chain that ended, read from the rows (Shopify::Overview#chain_outcome).
  def page_says(prepared) = Shopify::Overview.new(prepared.reload).chain_outcome&.first

  READ = described_class::READ
  LOOK = described_class::LOOK
  CREATED = "The product was created as a draft".freeze

  def rows(prepared, after: 0) = prepared.shop_pushes.where("id > ?", after).order(:id).map { |push| [ push.dry_run? ? "dry run" : "write", push.action, push.status ] }
  def codes(push) = push.problems.map { |problem| problem["code"] }
  def operations = shop.mutations.map(&:first)

  describe "the chain" do
    it "makes the four runs for a product the scheduled run made ready and read: dry run, push, dry run, activation, each for the person" do
      prepared = prepared_in
      basis = dry_run(prepared, by: scheduled)
      request = click(prepared)

      last = chain(request)

      expect(rows(prepared, after: basis.id)).to eq([ %w[dry\ run create planned], %w[write create done], %w[dry\ run activate planned], %w[write activate done] ])
      expect(prepared.shop_pushes.where("id > ?", basis.id).pluck(:started_by).uniq).to eq([ by ])
      expect(last).to have_attributes(dry_run: false, action: "activate", status: "done", product_status: "ACTIVE")
      expect(shop.product["status"]).to eq("ACTIVE")
      expect(shop.sent("CreateProduct").size).to eq(1)
      expect(operations.last(1)).to eq(%w[UpdateProduct])
      expect(prepared.reload.shop_product).to have_attributes(origin: "created", linked_by: by, shopify_product_id: shop.product["id"])
      # Asked before each of the two writes, and no image was waited for.
      expect(asked.size).to eq(2)
      expect(waits).to be_empty
    end

    it "makes no dry run of its own where the push shown is the person's dry run that still holds" do
      prepared = prepared_in
      basis = dry_run(prepared)

      chain(click(prepared))

      expect(rows(prepared, after: basis.id)).to eq([ %w[write create done], %w[dry\ run activate planned], %w[write activate done] ])
      expect(shop.product["status"]).to eq("ACTIVE")
    end

    it "makes its own where the person's dry run is older than a write may rest on" do
      prepared = prepared_in
      basis = travel_to(40.minutes.ago) { dry_run(prepared) }

      chain(click(prepared))

      expect(rows(prepared, after: basis.id).first).to eq(%w[dry\ run create planned])
      expect(shop.product["status"]).to eq("ACTIVE")
    end

    it "rests every write on a dry run of the person that Shopify::Preview lets it rest on, under the lock" do
      prepared = prepared_in
      dry_run(prepared, by: scheduled)
      confirmed = []
      allow(Shopify::Preview).to receive(:refusal).and_wrap_original do |original, preview, *rest, **options|
        confirmed << [ preview.action, preview.started_by, preview.dry_run?, options[:by] ] if options.key?(:by)
        original.call(preview, *rest, **options)
      end

      chain(click(prepared))

      expect(confirmed).to eq([ [ "create", by, true, by ], [ "activate", by, true, by ] ])
    end

    it "activates a draft the scheduled run created, without creating or completing anything" do
      prepared = prepared_in
      Shopify::Push.new(by: scheduled, client: shopify_client(allow_mutations: true), seal: seal, write: true).call(prepared)
      basis = prepared.shop_pushes.order(:id).last
      expect(basis).to have_attributes(dry_run: false, action: "create", status: "done", started_by: scheduled)
      shop.mutations.clear
      expect(offer(prepared)).to have_attributes(kind: :activate, refusal: nil)

      chain(click(prepared))

      expect(rows(prepared, after: basis.id)).to eq([ %w[dry\ run complete planned], %w[dry\ run activate planned], %w[write activate done] ])
      expect(shop.mutations).to eq([ [ "UpdateProduct", { "product" => { "id" => shop.product["id"], "status" => "ACTIVE" } } ] ])
    end

    it "goes straight to the activation from a person's dry run of the activation that still holds" do
      prepared = prepared_in
      Shopify::Push.new(by: by, client: shopify_client(allow_mutations: true), seal: seal, write: true).call(prepared)
      basis = dry_run(prepared, activate: true)
      expect(basis).to have_attributes(action: "activate", status: "planned")
      shop.mutations.clear

      chain(click(prepared))

      expect(rows(prepared, after: basis.id)).to eq([ %w[write activate done] ])
      expect(operations).to eq(%w[UpdateProduct])
    end

    it "sends nothing that is not a query in its dry runs: they use the clients built to read" do
      prepared = prepared_in
      dry_run(prepared, by: scheduled)
      request = click(prepared)
      request.claim!
      reader = shopify_client
      allow(reader).to receive(:query).and_call_original

      described_class.new(request, client: shopify_client(allow_mutations: true), seal: seal, write: true, may_write: -> { }, reader: reader, seal_reader: reading_seal,
                                   sleeper: ->(_) { }).call

      expect(reader).to have_received(:query).at_least(:twice)
      expect(reader).to be_read_only
    end
  end

  describe "ends before anything is written" do
    it "where its dry run finds something in the way that the page had not shown" do
      prepared = prepared_in
      basis = dry_run(prepared, by: scheduled)
      request = click(prepared)
      shop.products["gid://shopify/Product/7001"] = shop_product(title: prepared.title)

      last = chain(request)

      expect(rows(prepared, after: basis.id)).to eq([ %w[dry\ run create blocked] ])
      expect(codes(last)).to include("title_in_shop")
      expect(shop.mutations).to be_empty
      expect(offer(prepared).refusal).to eq(described_class::IN_THE_WAY)
    end

    it "where its dry run notes something the push shown did not: the next click confirms that dry run" do
      prepared = prepared_in
      basis = dry_run(prepared, by: scheduled)
      request = click(prepared)
      shop.scopes.delete("write_publications")

      last = chain(request)

      expect(rows(prepared, after: basis.id)).to eq([ %w[dry\ run create planned] ])
      expect(codes(last) - codes(basis)).to eq(%w[scopes_missing])
      expect(shop.mutations).to be_empty
      expect(asked).to be_empty
      expect(offer(prepared)).to have_attributes(basis: last, refusal: nil, kind: :push)
    end

    it "where its dry run plans something else than the person confirmed" do
      prepared = prepared_in
      basis = dry_run(prepared, by: scheduled)
      request = click(prepared)
      ShopReference.update_all(read_at: 25.hours.ago)
      shop.define_singleton_method(:reference_locations) do |_variables|
        { "locations" => { "nodes" => [ { "id" => "gid://shopify/Location/12", "name" => "New Warehouse", "isActive" => true, "fulfillsOnlineOrders" => true, "isFulfillmentService" => false } ] } }
      end

      last = chain(request)

      expect(rows(prepared, after: basis.id)).to eq([ %w[dry\ run create planned] ])
      expect(last.plan_digest).not_to eq(request.plan_digest)
      expect(shop.mutations).to be_empty
    end

    it "where the push shown is no longer the product's latest" do
      prepared = prepared_in
      dry_run(prepared, by: scheduled)
      request = click(prepared)
      dry_run(prepared, by: scheduled)
      shopify_requests.clear

      last = chain(request)

      expect(last).to have_attributes(dry_run: false, status: "blocked", action: nil)
      expect(last.problems).to eq([ { "code" => "chain_outdated", "detail" => "Nothing was sent. #{described_class::NOT_LATEST}", "blocks" => true } ])
      expect(page_says(prepared)).to eq("Nothing was sent. #{described_class::NOT_LATEST}")
      expect(shopify_requests).to be_empty
    end

    it "where the plan is not the one the page was made of" do
      prepared = prepared_in
      basis = dry_run(prepared, by: scheduled)
      request = prepared.shop_push_requests.create!(dry_run: false, combined: true, confirms: basis, plan_digest: "another", shop_domain: ShopifyHelpers::SHOP, requested_by: by,
                                                    created_at: Time.current)
      shopify_requests.clear

      expect(chain(request).problems.sole).to include("code" => "chain_outdated", "detail" => "Nothing was sent. #{described_class::PLAN_CHANGED}")
      expect(shopify_requests).to be_empty
    end

    it "where the click was taken up later than a request waits" do
      prepared = prepared_in
      dry_run(prepared, by: scheduled)
      request = click(prepared)
      request.update_columns(created_at: 11.minutes.ago)
      shopify_requests.clear

      expect(chain(request).problems.sole).to include("code" => "chain_outdated", "detail" => "The click was not taken up within 10 minutes, and it is not carried out later. Nothing was sent. #{READ}")
      expect(shopify_requests).to be_empty
    end

    it "where its dry run plans a step the push shown did not name: the next click confirms that dry run" do
      prepared = prepared_in
      basis = dry_run(prepared, by: scheduled)
      # The page showed a push without the sales channels.
      ShopPush.where(id: basis.id).update_all(steps: basis.steps.reject { |step| step["name"] == "sales_channels" })
      request = click(prepared)

      last = chain(request)

      expect(rows(prepared, after: basis.id)).to eq([ %w[dry\ run create planned] ])
      expect(last.plan_digest).to eq(request.plan_digest)
      expect(codes(last) - codes(basis)).to be_empty
      expect(shop.mutations).to be_empty
      expect(asked).to be_empty
      expect(page_says(prepared)).to eq(
        "Nothing was written: reading the shop again planned a step the page had not shown (sales channels). The button now rests on this dry run: click it if that is right."
      )
      expect(offer(prepared)).to have_attributes(basis: last, refusal: nil, kind: :push)
    end

    it "where a decision is made while its dry run reads the shop: the write that would follow is not made" do
      prepared = prepared_in
      basis = dry_run(prepared, by: scheduled)
      request = click(prepared)
      decided = false
      shop.on("ShopCatalogue") { decided ||= prepared.decisions.create!(action: "flag", decided_by: "bert@example.com", details: {}, created_at: Time.current) }

      last = chain(request)

      expect(rows(prepared, after: basis.id)).to eq([ %w[dry\ run create planned], [ "write", nil, "blocked" ] ])
      expect(last.problems.sole).to include(
        "code" => "chain_outdated", "detail" => "A decision about the product was made after the click. \"Push & activate\" ended before its next step. Nothing was sent. #{READ}"
      )
      expect(asked).to be_empty
      expect(shop.mutations).to be_empty
    end

    it "where the shop cannot be read: the sentence says so, and not that something is in the way of the plan" do
      prepared = prepared_in
      basis = dry_run(prepared, by: scheduled)
      request = click(prepared)
      shop.respond("ExistingVariants", status: 502, body: "")

      last = chain(request)

      # It broke before it had a plan: the row names no kind, and nothing was written.
      expect(rows(prepared, after: basis.id)).to eq([ [ "dry run", nil, "blocked" ] ])
      expect(last.steps.last).to include("status" => "failed")
      expect(page_says(prepared)).to eq("Nothing was written: the shop could not be read (a request failed). #{READ}")
      expect(shop.mutations).to be_empty
    end

    it "where the job says it may not write: the dry run stays, and no mutation is sent" do
      prepared = prepared_in
      basis = dry_run(prepared, by: scheduled)

      last = chain(click(prepared), may_write: -> { [ "push_not_released", "Not released." ] })

      expect(rows(prepared, after: basis.id)).to eq([ %w[dry\ run create planned], [ "write", nil, "blocked" ] ])
      expect(codes(last)).to eq(%w[push_not_released])
      expect(page_says(prepared)).to eq("Not released. Nothing was sent. #{READ}")
      expect(shop.mutations).to be_empty
    end
  end

  describe "ends with a draft" do
    it "where the push leaves something missing: nothing is activated, and the page offers to complete and activate" do
      prepared = prepared_in(seal: false)
      basis = dry_run(prepared)

      last = chain(click(prepared))

      expect(rows(prepared, after: basis.id)).to eq([ %w[write create incomplete] ])
      expect(codes(last)).to include("still_missing")
      expect(page_says(prepared)).to eq(
        "#{CREATED}, not activated: something the plan names is still missing, and the push below names it. " \
        "Where the push says a thing has to be done by hand, do that; then click \"Complete & activate\"."
      )
      expect(shop.product["status"]).to eq("DRAFT")
      expect(waits).to be_empty
      expect(offer(prepared)).to have_attributes(basis: last, kind: :complete, refusal: nil)
      expect(offer(prepared).label("example.myshopify.com")).to eq("Complete & activate in example.myshopify.com")
    end

    it "where the creating call fails: no activation, a doubt, and the chain is offered again only after a dry run a person asked for" do
      prepared = prepared_in
      basis = dry_run(prepared)
      shop.refuse("CreateProduct", "Title is invalid")

      last = chain(click(prepared))

      expect(rows(prepared, after: basis.id)).to eq([ %w[write create failed] ])
      expect(last.status).to eq("failed")
      expect(page_says(prepared)).to eq("The request that creates the product failed, or its outcome is not known: the product may be in the shop or not. #{LOOK}")
      expect(prepared.reload.shop_product).to be_nil
      expect(offer(prepared).refusal).to eq(described_class::DOUBT)

      # A dry run of the scheduled run, or one nobody asked for, lifts nothing.
      dry_run(prepared, by: scheduled)
      expect(offer(prepared).refusal).to eq(described_class::DOUBT)
      travel(1.second) do
        asked_for = prepared.shop_push_requests.create!(dry_run: true, requested_by: by, created_at: Time.current)
        asked_for.claim!
        asked_for.finish!(dry_run(prepared))
        expect(offer(prepared)).to have_attributes(refusal: nil, kind: :push)
      end
    end

    it "where the shop is still processing images after the push: it waits no further itself, says so, and offers the activation" do
      prepared = prepared_in
      basis = dry_run(prepared)
      shop.images_arrive("PROCESSING")

      last = chain(click(prepared))

      expect(rows(prepared, after: basis.id)).to eq([ %w[write create incomplete], %w[dry\ run activate blocked] ])
      # The push gave the images its time; the chain holds the worker no longer.
      expect(waits).to eq(Shopify::Push::IMAGE_WAITS)
      expect(codes(last)).to include("images_not_ready")
      expect(page_says(prepared)).to eq("#{CREATED}. The draft was not activated: the shop is still processing its images. Click \"Activate\" in a minute.")
      expect(shop.product["status"]).to eq("DRAFT")
      expect(offer(prepared)).to have_attributes(basis: last, kind: :activate, refusal: nil)

      # Once the shop is done, the next click activates and nothing else.
      shop.product["media"].each { |image| image["status"] = "READY" }
      shop.mutations.clear
      again = chain(click(prepared))

      expect(rows(prepared, after: last.id)).to eq([ %w[dry\ run activate planned], %w[write activate done] ])
      expect(again.product_status).to eq("ACTIVE")
      expect(operations).to eq(%w[UpdateProduct])
    end

    it "and activates in the same job where the images are processed by the time the draft is read for the activation" do
      prepared = prepared_in
      basis = dry_run(prepared)
      # Still being processed at every reading of the push, done at the next.
      shop.images_arrive("PROCESSING", become: "READY", after: Shopify::Push::IMAGE_WAITS.size + 1)

      last = chain(click(prepared))

      expect(rows(prepared, after: basis.id)).to eq([ %w[write create incomplete], %w[dry\ run activate planned], %w[write activate done] ])
      expect(waits).to eq(Shopify::Push::IMAGE_WAITS)
      expect(last.product_status).to eq("ACTIVE")
    end

    it "where the shop gives up on an image: nothing is activated, the button is not offered for it again, and the page says what to do" do
      prepared = prepared_in
      basis = dry_run(prepared)
      shop.images_arrive("FAILED")

      last = chain(click(prepared))

      expect(rows(prepared, after: basis.id)).to eq([ %w[write create incomplete] ])
      expect(codes(last)).to include("image_failed")
      expect(page_says(prepared)).to eq("#{CREATED}, not activated: the shop could not process one of its images. #{described_class::IMAGE_NEXT}")
      expect(shop.product["status"]).to eq("DRAFT")
      expect(offer(prepared).refusal).to eq(described_class::IMAGE)

      # Neither from a dry run of the activation, which only the images hold back: no click that ends where it began.
      travel(1.second) do
        checked = dry_run(prepared, activate: true)
        expect(codes(checked)).to include("images_not_ready", "image_failed")
        expect(offer(prepared).refusal).to eq(described_class::IMAGE)
      end
    end

    it "where an image the shop was processing fails by the time the draft is read: the sentence says failed, not processing" do
      prepared = prepared_in
      basis = dry_run(prepared)
      shop.images_arrive("PROCESSING", become: "FAILED", after: Shopify::Push::IMAGE_WAITS.size + 1)

      last = chain(click(prepared))

      expect(rows(prepared, after: basis.id)).to eq([ %w[write create incomplete], %w[dry\ run activate blocked] ])
      expect(codes(last)).to include("images_not_ready", "image_failed")
      expect(page_says(prepared)).to eq("#{CREATED}. The draft was not activated: the shop could not process one of its images. #{described_class::IMAGE_NEXT}")
      expect(offer(prepared).refusal).to eq(described_class::IMAGE)
      expect(shop.product["status"]).to eq("DRAFT")
    end

    it "where the starting stock of the new product did not read back: it is not activated, also not by \"Complete & activate\", until a maintenance run wrote the stock" do
      prepared = prepared_in
      basis = dry_run(prepared)
      shop.lose_stock!
      sku = prepared.variants.sole.sku

      last = chain(click(prepared))

      expect(rows(prepared, after: basis.id)).to eq([ %w[write create incomplete] ])
      expect(described_class.stock_lost(prepared.reload)).to eq([ sku ])
      expect(page_says(prepared)).to eq("#{CREATED}, not activated: the starting stock of #{sku} was not in the shop when the product was read back. #{described_class::STOCK_NEXT}")
      refusal = "The starting stock of #{sku} was not in the shop when the new product was read back: activated now, it would be visible without that stock. #{described_class::STOCK_NEXT}"
      expect(offer(prepared).refusal).to eq(refusal)
      expect(described_class.next_step(refusal)).to eq(:stock)

      # Whatever is read meanwhile, a dry run of the push or of the activation: Shopify::Push would activate, the chain does not.
      travel(1.second) do
        expect(dry_run(prepared, activate: true)).to have_attributes(status: "planned")
        expect(offer(prepared).refusal).to eq(refusal)
        # A maintenance run that did not read back done settles nothing.
        prepared.shop_pushes.create!(dry_run: false, action: "maintain", status: "incomplete", started_by: by, shopify_product_id: shop.product["id"], finished_at: Time.current)
        expect(described_class.stock_lost(prepared.reload)).to eq([ sku ])
        prepared.shop_pushes.create!(dry_run: false, action: "maintain", status: "done", started_by: by, shopify_product_id: shop.product["id"], finished_at: Time.current)
        expect(described_class.stock_lost(prepared.reload)).to be_empty
        expect(offer(prepared).refusal).to eq(described_class::OTHER_KIND)
        dry_run(prepared)
        expect(offer(prepared)).to have_attributes(refusal: nil, kind: :activate)
      end
      expect(shop.product["status"]).to eq("DRAFT")
    end

    it "where the shop cannot be read for the activation: the sentence says so, and not that the draft differs" do
      prepared = prepared_in
      Shopify::Push.new(by: by, client: shopify_client(allow_mutations: true), seal: seal, write: true).call(prepared)
      basis = prepared.shop_pushes.order(:id).last
      request = click(prepared)
      runs = 0
      allow(Imports::Lock).to receive(:with_prepared_product).and_wrap_original do |original, *arguments, &block|
        shop.respond("ProductState", status: 502, body: "") if (runs += 1) == 2
        original.call(*arguments, &block)
      end

      last = chain(request)

      expect(rows(prepared, after: basis.id)).to eq([ %w[dry\ run complete planned], %w[dry\ run activate blocked] ])
      expect(last.steps.last).to include("status" => "failed")
      expect(page_says(prepared)).to eq("The draft was not activated: the shop could not be read for it (a request failed). #{READ}")
      expect(shop.product["status"]).to eq("DRAFT")
    end

    it "where the plan changes while a completing push runs: the activation is planned by the digest the person confirmed, and only a creation renames it" do
      prepared = prepared_in
      shop.forget("Publish")
      Shopify::Push.new(by: by, client: shopify_client(allow_mutations: true), seal: seal, write: true).call(prepared)
      shop.instance_variable_get(:@forgotten).clear
      basis = prepared.shop_pushes.order(:id).last
      expect(offer(prepared)).to have_attributes(kind: :complete, refusal: nil)
      request = click(prepared)
      # The location of the stock gets another name: nothing a completion compares, and another plan.
      shop.on("Publish") { ShopReference.where(kind: "location").update_all(name: "Another Warehouse") }

      last = chain(request)

      expect(rows(prepared, after: basis.id)).to eq([ %w[dry\ run complete planned], %w[write complete done], %w[dry\ run activate planned] ])
      expect(last.plan_digest).not_to eq(request.plan_digest)
      expect(shop.product["status"]).to eq("DRAFT")
      expect(page_says(prepared)).to eq(
        "The draft was completed (sales channels). The draft was not activated: reading it again gave another plan than the page showed. " \
        "\"Activate\" now rests on this dry run: click it if that is right."
      )
    end

    it "where the draft is not what the plan says: a difference is a person's to settle" do
      prepared = prepared_in
      Shopify::Push.new(by: by, client: shopify_client(allow_mutations: true), seal: seal, write: true).call(prepared)
      shop.product["variants"]["nodes"].first["price"] = "1.00"
      basis = dry_run(prepared)
      shop.mutations.clear

      last = chain(click(prepared))

      expect(last).to have_attributes(dry_run: true, action: "activate", status: "blocked")
      expect(codes(last)).to include("draft_differs")
      expect(page_says(prepared)).to eq(
        "The draft was not activated: it is not what the plan says, and the push below names what differs. " \
        "Settle that in the shop or in the prepared product, then read the shop (the button \"Read the shop (dry run)\")."
      )
      expect(shop.mutations).to be_empty
      expect(shop.product["status"]).to eq("DRAFT")
      expect(offer(prepared).refusal).to eq(described_class::IN_THE_WAY)
      expect(rows(prepared, after: basis.id).map(&:first).uniq).to eq([ "dry run" ])
    end

    it "and sends no status where a person activated the draft in the shop meanwhile: the dry run says so, and the chain ends with it" do
      prepared = prepared_in
      basis = dry_run(prepared)
      shop.on("Publish") { shop.product["status"] = "ACTIVE" }

      last = chain(click(prepared))

      expect(rows(prepared, after: basis.id)).to eq([ %w[write create done], %w[dry\ run activate planned] ])
      expect(codes(last)).to include("already_active")
      expect(page_says(prepared)).to eq("#{CREATED}. The shop's product is active already: nothing was sent, and there is nothing to do.")
      expect(shop.sent("UpdateProduct").filter_map { |variables| variables.dig("product", "status") }).to be_empty
      expect(offer(prepared).refusal).to eq(described_class::ACTIVE)
    end

    it "where the job may no longer write before the activation: the push stays, and the status is not sent" do
      prepared = prepared_in
      basis = dry_run(prepared)
      answers = [ nil, [ "push_not_released", "Not released." ] ]

      last = chain(click(prepared), may_write: -> { answers.shift })

      expect(rows(prepared, after: basis.id)).to eq([ %w[write create done], %w[dry\ run activate planned], [ "write", nil, "blocked" ] ])
      expect(codes(last)).to eq(%w[push_not_released])
      # The sentence says what the chain's push sent, not "nothing".
      expect(page_says(prepared)).to eq("Not released. #{CREATED} and is not activated. #{READ}")
      expect(offer(prepared).refusal).to eq(described_class::STOPPED)
      expect(shop.product["status"]).to eq("DRAFT")
      expect(operations).to include("CreateProduct")
      expect(shop.sent("UpdateProduct").filter_map { |variables| variables.dig("product", "status") }).to be_empty
    end

    it "where a decision about the product was made after the click" do
      prepared = prepared_in
      basis = dry_run(prepared)
      shop.on("Publish") { prepared.decisions.create!(action: "flag", decided_by: "bert@example.com", details: {}, created_at: Time.current) }

      last = chain(click(prepared))

      expect(rows(prepared, after: basis.id)).to eq([ %w[write create done], [ "write", nil, "blocked" ] ])
      expect(last.problems.sole).to include(
        "code" => "chain_outdated",
        "detail" => "A decision about the product was made after the click. \"Push & activate\" ended before its next step. #{CREATED} and is not activated. #{READ}"
      )
      expect(shop.product["status"]).to eq("DRAFT")
    end

    it "where the product was prepared again after the click" do
      prepared = prepared_in
      dry_run(prepared)
      shop.on("Publish") { prepared.steps.first.update_columns(finished_at: Time.current + 1.second) }
      expect(chain(click(prepared)).problems.sole["detail"]).to start_with("The product was prepared again after the click.")
      expect(shop.product["status"]).to eq("DRAFT")
    end

    it "where a preparation of the product waits after the click" do
      prepared = prepared_in
      dry_run(prepared)
      shop.on("Publish") { prepared.update_columns(run_requested_at: Time.current) }

      expect(chain(click(prepared)).problems.sole["detail"]).to start_with("The product is being prepared.")
      expect(shop.product["status"]).to eq("DRAFT")
    end

    it "where the chain took longer than it may: no run begins after its time" do
      prepared = prepared_in
      basis = dry_run(prepared)
      late = false
      shop.on("Publish") { late = true }

      last = chain(click(prepared), now: -> { late ? Time.current + described_class::BUDGET + 1.second : Time.current })

      expect(rows(prepared, after: basis.id)).to eq([ %w[write create done], [ "write", nil, "blocked" ] ])
      expect(codes(last)).to eq(%w[chain_out_of_time])
      expect(page_says(prepared)).to eq("\"Push & activate\" took longer than 7 minutes and ended before its next step. #{CREATED} and is not activated. #{READ}")
      expect(shop.product["status"]).to eq("DRAFT")
    end
  end

  it "creates the product once, whatever is clicked afterwards: a linked product is completed and activated, never created" do
    prepared = prepared_in(seal: false)
    dry_run(prepared)
    chain(click(prepared))
    expect(shop.sent("CreateProduct").size).to eq(1)

    # Seal's rule gets the product by hand; the next click completes nothing more and activates.
    shop.join_group(shop.product["id"], SealHelpers::SEAL_GROUP)
    last = chain(click(prepared))

    expect(last).to have_attributes(action: "activate", status: "done")
    expect(shop.sent("CreateProduct").size).to eq(1)
    expect(shop.products.size).to eq(1)
    expect(offer(prepared).refusal).to eq(described_class::ACTIVE)
  end

  describe "the product's lock" do
    it "is left to whoever holds it at the first run: nothing is sent, and the row says so" do
      prepared = prepared_in
      basis = dry_run(prepared, by: scheduled)
      request = click(prepared)
      allow(Imports::Lock).to receive(:with_prepared_product).and_yield(false)

      last = chain(request)

      expect(rows(prepared, after: basis.id)).to eq([ [ "write", nil, "blocked" ] ])
      expect(codes(last)).to eq(%w[product_busy])
      expect(page_says(prepared)).to eq(
        "Another run was working on the product when the next step of \"Push & activate\" began, so that step was not made. Nothing was sent. #{READ}"
      )
      expect(shop.mutations).to be_empty
    end

    it "is left to whoever holds it after the push: the row says that the draft was created, not that nothing was sent" do
      prepared = prepared_in
      basis = dry_run(prepared)
      request = click(prepared)
      runs = 0
      allow(Imports::Lock).to receive(:with_prepared_product).and_wrap_original do |original, *arguments, &block|
        (runs += 1) == 2 ? block.call(false) : original.call(*arguments, &block)
      end

      last = chain(request)

      expect(rows(prepared, after: basis.id)).to eq([ %w[write create done], [ "write", nil, "blocked" ] ])
      expect(codes(last)).to eq(%w[product_busy])
      expect(page_says(prepared)).to eq(
        "Another run was working on the product when the next step of \"Push & activate\" began, so that step was not made. " \
        "#{CREATED} and is not activated. #{READ}"
      )
      expect(shop.sent("CreateProduct").size).to eq(1)
      expect(shop.product["status"]).to eq("DRAFT")
    end
  end

  describe ".offer" do
    def link(prepared, origin)
      prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7001", origin: origin, linked_by: by)
      prepared.reload
    end

    it "is made on the latest push when that is a dry run of a push that found nothing in the way, a person's or the scheduled run's, of any age" do
      prepared = prepared_in
      expect(offer(prepared)).to have_attributes(basis: nil, refusal: described_class::NO_PUSH)

      old = travel_to(20.hours.ago) { dry_run(prepared, by: scheduled) }
      expect(offer(prepared)).to have_attributes(basis: old, kind: :push, refusal: nil, digest: old.plan_digest)
      expect(offer(prepared).label(ShopifyHelpers::SHOP)).to eq("Push & activate in #{ShopifyHelpers::SHOP}")

      mine = dry_run(prepared)
      expect(offer(prepared)).to have_attributes(basis: mine, refusal: nil)
    end

    it "is not made where the latest push found something in the way, is of a maintenance run, or no longer shows the product" do
      prepared = prepared_in(products: [])
      shop.products["gid://shopify/Product/7001"] = shop_product(title: prepared.title)
      dry_run(prepared)
      expect(offer(prepared).refusal).to eq(described_class::IN_THE_WAY)

      shop.products.clear
      preview = dry_run(prepared)
      expect(offer(prepared).refusal).to be_nil
      ShopPush.where(id: preview.id).update_all(plan_digest: "another")
      expect(offer(prepared).refusal).to eq(described_class::CHANGED)
      ShopPush.where(id: preview.id).update_all(plan_digest: offer(prepared).digest)

      travel(1.second) { prepared.decisions.create!(action: "flag", decided_by: by, details: {}, created_at: Time.current) }
      expect(offer(prepared).refusal).to eq(described_class::DECIDED)
    end

    it "is not made for a product that is held, not ready or being prepared" do
      prepared = prepared_in
      dry_run(prepared)
      prepared.update_columns(run_requested_at: Time.current)
      expect(offer(prepared).refusal).to eq(described_class::BEING_PREPARED)
      prepared.update_columns(run_requested_at: nil, hold: "paused")
      expect(offer(prepared).refusal).to eq(described_class::NOT_READY_PRODUCT)
      prepared.update_columns(hold: nil, state: "review")
      expect(offer(prepared).refusal).to eq(described_class::NOT_READY_PRODUCT)
    end

    it "is not made for a product the shop had before, whatever its dry run says" do
      prepared = prepared_in(products: [])
      shop.products["gid://shopify/Product/7001"] = shop_product(title: prepared.title, variants: [ shop_variant("sku" => prepared.variants.sole.sku) ])
      link(prepared, "existing")
      expect(dry_run(prepared).status).to eq("planned")

      expect(offer(prepared).refusal).to eq(described_class::NOT_OURS)
    end

    it "is not made for a product that was active, archived or anything but a draft when it was last read" do
      prepared = prepared_in
      Shopify::Push.new(by: by, client: shopify_client(allow_mutations: true), seal: seal, write: true).call(prepared)
      expect(offer(prepared)).to have_attributes(kind: :activate, refusal: nil)

      shop.product["status"] = "ARCHIVED"
      dry_run(prepared)
      expect(offer(prepared).refusal).to eq(described_class::NOT_A_DRAFT)

      shop.product["status"] = "ACTIVE"
      dry_run(prepared)
      expect(offer(prepared).refusal).to eq(described_class::ACTIVE)
    end

    it "is not made while an attempt of the scheduled run is under way, failed or has no known outcome, and is made on the draft it left" do
      prepared = prepared_in
      basis = dry_run(prepared, by: scheduled)
      run = ImportRun.create!(stage: "activate", status: "blocked", trigger: "scheduler", started_at: 1.hour.ago, finished_at: 50.minutes.ago, batch_limit: 10)
      draft = ScheduledDraft.create!(prepared_product: prepared, import_run: run, preview: basis, shop_domain: ShopifyHelpers::SHOP, started_at: Time.current)
      expect(offer(prepared).refusal).to eq(described_class::DOUBT)

      # A finished attempt is kept as it is: the examples write past the model.
      attempt = ScheduledDraft.where(id: draft.id)
      attempt.update_all(status: "unknown", finished_at: Time.current)
      expect(offer(prepared).refusal).to eq(described_class::DOUBT)
      attempt.update_all(status: "failed")
      expect(offer(prepared).refusal).to eq(described_class::DOUBT)
      attempt.update_all(status: "done")
      expect(offer(prepared).refusal).to be_nil

      activation = ScheduledActivation.create!(prepared_product: prepared, import_run: run, preview: basis, shop_domain: ShopifyHelpers::SHOP, started_at: Time.current)
      expect(offer(prepared).refusal).to eq(described_class::DOUBT)
      ScheduledActivation.where(id: activation.id).update_all(status: "blocked", finished_at: Time.current)
      expect(offer(prepared).refusal).to be_nil
    end

    it "is not made on a push older than a change of the shop's domain" do
      prepared = prepared_in
      dry_run(prepared, by: scheduled)
      expect(offer(prepared).refusal).to be_nil

      travel(1.second) { confirmed_save("SHOPIFY_SHOP_DOMAIN", ShopifyHelpers::SHOP, owner: create_owner) }

      expect(offer(prepared).refusal).to eq(Shopify::Preview::DOMAIN_CHANGED)
    end

    it "is not lifted out of a doubt by a dry run asked for before it, by one nobody asked for, nor by a request for a dry run that never finished" do
      prepared = prepared_in
      earlier = prepared.shop_push_requests.create!(dry_run: true, requested_by: by, created_at: Time.current)
      earlier.claim!
      earlier.finish!(dry_run(prepared))
      travel(1.second) { prepared.shop_pushes.create!(dry_run: false, action: "create", status: "failed", started_by: by, finished_at: Time.current) }
      travel(2.seconds) do
        dry_run(prepared)
        expect(offer(prepared).refusal).to eq(described_class::DOUBT)
        unfinished = prepared.shop_push_requests.create!(dry_run: true, requested_by: by, created_at: Time.current)
        expect(offer(prepared).refusal).to eq(described_class::DOUBT)
        unfinished.claim!
        unfinished.finish!(dry_run(prepared))
        expect(offer(prepared).refusal).to be_nil
      end
    end

    it "is not made on a run that was no push: a maintenance run, an activation that did not read back, or a write that ended before it sent anything" do
      prepared = prepared_in
      Shopify::Push.new(by: by, client: shopify_client(allow_mutations: true), seal: seal, write: true).call(prepared)
      expect(offer(prepared)).to have_attributes(kind: :activate, refusal: nil)
      row = ->(**attributes) { prepared.shop_pushes.create!(dry_run: false, started_by: by, finished_at: Time.current, **attributes) }

      expect(dry_run(prepared, maintain: true)).to have_attributes(action: "maintain", status: "planned")
      expect(offer(prepared).refusal).to eq(described_class::OTHER_KIND)
      row.call(action: "maintain", status: "done")
      expect(offer(prepared).refusal).to eq(described_class::OTHER_KIND)
      row.call(action: "activate", status: "incomplete")
      expect(offer(prepared).refusal).to eq(described_class::OTHER_KIND)
      row.call(action: "complete", status: "blocked", problems: [ { "code" => "preview_outdated", "detail" => "…", "blocks" => true } ])
      expect(offer(prepared).refusal).to eq(described_class::IN_THE_WAY)
      ShopPush.refused!(prepared, by: by, dry_run: false, code: "push_not_released", detail: "Not released.")
      expect(offer(prepared).refusal).to eq(described_class::STOPPED)

      row.call(action: "complete", status: "incomplete")
      expect(offer(prepared)).to have_attributes(kind: :activate, refusal: nil)
    end

    it "is not made on a push that says it left a draft while the product has no link: nothing would be created a second time" do
      prepared = prepared_in
      prepared.shop_pushes.create!(dry_run: false, action: "create", status: "incomplete", started_by: by, finished_at: Time.current)

      expect(offer(prepared).refusal).to eq(described_class::NOT_WRITTEN)
    end

    it "is not made while a write request of the product started and never finished, until a person asked for a dry run" do
      prepared = prepared_in
      dry_run(prepared)
      broken = prepared.shop_push_requests.create!(dry_run: false, combined: true, confirms: prepared.shop_pushes.last, plan_digest: "d", shop_domain: ShopifyHelpers::SHOP,
                                                   requested_by: by, created_at: 20.minutes.ago)
      broken.update_columns(started_at: 20.minutes.ago)
      later = dry_run(prepared, by: scheduled)
      expect(offer(prepared).refusal).to eq(described_class::DOUBT)

      asked_for = prepared.shop_push_requests.create!(dry_run: true, requested_by: by, created_at: 1.minute.ago)
      asked_for.claim!
      asked_for.finish!(later)
      expect(offer(prepared).refusal).to be_nil
    end
  end

  describe "a doubt" do
    # A request of a person for a dry run, taken up and finished with what came of it.
    def asked_for(prepared, push, **attributes)
      request = prepared.shop_push_requests.create!(dry_run: true, requested_by: by, created_at: Time.current, **attributes)
      request.claim!
      request.finish!(push)
      request
    end

    def failed_write(prepared, **attributes)
      prepared.shop_pushes.create!(dry_run: false, action: "create", status: "failed", started_by: by, finished_at: Time.current, **attributes)
    end

    it "is lifted by nothing but a dry run a person asked for with the button, afterwards, that read the shop to the end" do
      prepared = prepared_in
      dry_run(prepared)
      failed_write(prepared)
      doubt = -> { offer(prepared).refusal == described_class::DOUBT }

      travel(1.second) do
        # A dry run nobody clicked for (after "Release", say), although it read the shop.
        asked_for(prepared, dry_run(prepared), automatic: true)
        expect(doubt.call).to be(true)
        # A dry run of the stock.
        asked_for(prepared, dry_run(prepared), maintain: true)
        expect(doubt.call).to be(true)
        # One that found the product's lock held: it read nothing.
        asked_for(prepared, ShopPush.refused!(prepared, by: by, dry_run: true, code: "product_busy", detail: "Nothing was read."))
        expect(doubt.call).to be(true)
        # One the shop did not answer (a rejected token, a 502).
        shop.respond("ExistingVariants", status: 401, body: "")
        unread = dry_run(prepared)
        expect(unread).to have_attributes(status: "blocked", dry_run: true)
        asked_for(prepared, unread)
        expect(doubt.call).to be(true)
        shop.respond("ExistingVariants", nil)
        # One whose reading of the shop's products was not complete.
        shop.uncounted = 1
        incomplete = dry_run(prepared)
        expect(incomplete.shop_not_read?).to be(true)
        asked_for(prepared, incomplete)
        expect(doubt.call).to be(true)
        shop.uncounted = 0
        # A request for a write that ended, whatever it ended with.
        read = dry_run(prepared)
        over = prepared.shop_push_requests.create!(dry_run: false, confirms: read, shop_domain: ShopifyHelpers::SHOP, requested_by: by, created_at: Time.current)
        over.claim!
        over.finish!(dry_run(prepared))
        expect(doubt.call).to be(true)

        asked_for(prepared, dry_run(prepared))
        expect(doubt.call).to be(false)
        expect(offer(prepared)).to have_attributes(refusal: nil, kind: :push)
      end
    end

    it "counts a dry run as one that read the shop to the end only with a plan, a complete reading of the shop's products and no request that failed: each on its own" do
      prepared = prepared_in
      read = dry_run(prepared)
      like = ->(**changes) { prepared.shop_pushes.create!(read.attributes.except("id", "run_id", "created_at", "updated_at").merge(changes.stringify_keys)) }
      through = ->(push) { described_class.read_through?(push, prepared) }

      expect(through.call(read)).to be(true)
      expect(through.call(like.call)).to be(true)
      expect(through.call(nil)).to be(false)
      expect(through.call(like.call(dry_run: false))).to be(false)
      expect(through.call(like.call(action: nil))).to be(false)
      expect(through.call(like.call(matches: nil))).to be(false)
      expect(through.call(like.call(steps: read.steps + [ { "name" => Shopify::Catalogue::STEP, "status" => "skipped" } ]))).to be(false)
      expect(through.call(like.call(steps: read.steps + [ { "name" => "shop", "status" => "failed" } ]))).to be(false)
      expect(through.call(like.call(steps: read.steps + [ { "name" => "images", "status" => "refused" } ]))).to be(false)
    end

    it "about a product the shop has is lifted only by a dry run that read that product" do
      prepared = prepared_in
      Shopify::Push.new(by: by, client: shopify_client(allow_mutations: true), seal: seal, write: true).call(prepared)
      failed_write(prepared, action: "complete", shopify_product_id: shop.product["id"])

      travel(1.second) do
        # It read the shop's products, and not this product (its plan was blocked before that).
        read = dry_run(prepared)
        expect(read.product_status).to eq("DRAFT")
        unread = prepared.shop_pushes.create!(read.attributes.except("id", "run_id", "product_status", "created_at", "updated_at"))
        asked_for(prepared, unread)
        expect(offer(prepared).refusal).to eq(described_class::DOUBT)

        asked_for(prepared, dry_run(prepared))
        expect(offer(prepared)).to have_attributes(refusal: nil, kind: :activate)
      end
    end

    it "is a request for a write that started and ended without a row of what it did" do
      prepared = prepared_in
      basis = dry_run(prepared, by: scheduled)
      request = click(prepared)
      request.claim!
      # The job broke outside a run: it ends its request with nothing.
      request.finish!(nil)
      travel(1.second) { dry_run(prepared, by: scheduled) }

      expect(described_class.doubt(prepared)).to be_present
      expect(offer(prepared).refusal).to eq(described_class::DOUBT)
      expect(basis.reload).to be_dry_run
    end
  end

  # The page's buttons by their names: a sentence that ends in one of these says what to press.
  it "words what to do next in the names of the page's buttons, and promises the button only where the dry run finds nothing in the way" do
    expect(described_class::READ).to eq(
      "Read the shop (the button \"Read the shop (dry run)\"): where that dry run finds nothing in the way, \"Push & activate\" is offered again from it."
    )
    expect(described_class::LOOK).to eq(
      "Look at the product in the shop, then read the shop yourself with the button \"Read the shop (dry run)\": " \
      "once that dry run read the shop to the end and found nothing in the way, \"Push & activate\" is offered again."
    )
    expect(described_class::STOCK_NEXT).to eq(
      "Write the stock first (\"Check stock and prices (dry run)\", then \"Write the stock and prices…\"), then read the shop (the button \"Read the shop (dry run)\")."
    )
    expect(described_class::IMAGE_NEXT).to eq("Remove or replace the image in the shop, then read the shop (the button \"Read the shop (dry run)\").")
  end

  describe "a click that was not carried out" do
    it "leaves no dead button: the push it confirmed is not offered again, and the page sends the person to the dry run" do
      prepared = prepared_in
      dry_run(prepared, by: scheduled)
      click(prepared)

      # Never taken up, however long ago: the table takes one click for one push shown.
      travel(11.minutes) do
        refusal = offer(prepared).refusal
        expect(refusal).to eq(described_class::CONFIRMED)
        expect(described_class.next_step(refusal)).to eq(:read)

        dry_run(prepared)
        expect(offer(prepared)).to have_attributes(refusal: nil, kind: :push)
      end
    end

    it "holds for a write of one kind too, which the same index covers" do
      prepared = prepared_in
      read = dry_run(prepared)
      prepared.shop_push_requests.create!(dry_run: false, confirms: read, shop_domain: ShopifyHelpers::SHOP, requested_by: by, created_at: Time.current)

      expect(offer(prepared).refusal).to eq(described_class::CONFIRMED)
    end
  end

  # What the page says while a request is under way and once it is over: from the stored rows alone.
  describe "the step and the outcome" do
    let(:prepared) { create(:prepared_product, state: "ready", eligibility: "eligible") }

    def row(by: self.by, dry_run: true, action: "create", status: "planned", steps: [ { "name" => "create_product", "status" => "planned" } ], problems: [])
      prepared.shop_pushes.create!(dry_run: dry_run, action: action, status: status, started_by: by, steps: steps, problems: problems, finished_at: Time.current)
    end

    def note(code, detail = "…") = { "code" => code, "detail" => detail, "blocks" => false }
    def blocker(code, detail = "…") = { "code" => code, "detail" => detail, "blocks" => true }
    def asked(basis) = prepared.shop_push_requests.build(dry_run: false, combined: true, confirms: basis, plan_digest: "d", shop_domain: "x", requested_by: by)

    it "names the step under way by the last run that finished, or by the push the click confirmed" do
      scheduled_run = asked(row(by: scheduled))
      expect(described_class.step(scheduled_run, nil)).to eq(1)
      expect(described_class.step(scheduled_run, row)).to eq(2)
      expect(described_class.step(scheduled_run, row(steps: []))).to eq(3)
      expect(described_class.step(scheduled_run, row(dry_run: false, status: "done"))).to eq(3)
      expect(described_class.step(scheduled_run, row(action: "activate", steps: [ { "name" => "activate", "status" => "planned" } ]))).to eq(4)

      expect(described_class.step(asked(row), nil)).to eq(2)
      expect(described_class.step(asked(row(dry_run: false, status: "incomplete")), nil)).to eq(1)
      expect(described_class.step(asked(row(action: "activate")), nil)).to eq(4)
      expect(described_class.step(asked(row(by: scheduled, action: "activate")), nil)).to eq(3)
      expect(described_class::STEPS.size).to eq(4)
    end

    it "says what a finished chain came to from the steps of its rows: never more than they say was sent, and always what to do" do
      request = asked(row(by: scheduled, problems: [ note("seen") ]))
      says = ->(**attributes) { described_class.outcome(request, row(**attributes)) }
      ok = ->(*names) { names.map { |name| { "name" => name, "status" => "ok" } } }
      failed = ->(name) { [ { "name" => name, "status" => "failed" } ] }
      read = "the button \"Read the shop (dry run)\""
      missing = "something the plan names is still missing, and the push below names it. Where the push says a thing has to be done by hand, do that; then click \"Complete & activate\"."

      # The activation.
      expect(says.call(dry_run: false, action: "activate", status: "done", steps: ok.call("activate"))).to eq("Active in the shop.")
      expect(says.call(dry_run: false, action: "activate", status: "done", steps: [])).to eq("The shop's product was active already: nothing was sent, and there is nothing to do.")
      expect(says.call(dry_run: false, action: "activate", status: "incomplete", steps: ok.call("activate")))
        .to eq("The status was sent, and the shop's product did not read back as active. #{LOOK}")
      expect(says.call(dry_run: false, action: "activate", status: "incomplete", steps: [])).to eq("The draft was not activated: its status was not sent. #{READ}")
      expect(says.call(dry_run: false, action: "activate", status: "failed", steps: failed.call("activate")))
        .to eq("The request that activates the draft failed, or its outcome is not known. #{LOOK}")
      expect(says.call(dry_run: false, action: "activate", status: "blocked", steps: [], problems: [ blocker("preview_outdated", "The preview is older than 30 minutes: read the shop again.") ]))
        .to eq("The draft was not activated: the run was stopped before it sent the status. The preview is older than 30 minutes: read the shop again. #{READ}")

      # The push: a blocked one wrote nothing, whatever it set out to do.
      expect(says.call(dry_run: false, status: "blocked", steps: [], problems: [ blocker("preview_outdated", "The product changed after the preview: read the shop again.") ]))
        .to eq("Nothing was written: the push was stopped before it sent anything. The product changed after the preview: read the shop again. #{READ}")
      expect(says.call(dry_run: false, status: "incomplete", steps: ok.call("create_product", "images"), problems: [ note("still_missing") ])).to eq("#{CREATED}, not activated: #{missing}")
      expect(says.call(dry_run: false, action: "complete", status: "incomplete", steps: ok.call("metafields", "selling_plan"), problems: [ note("still_missing") ]))
        .to eq("The draft was completed (metafields, selling plan), not activated: #{missing}")
      expect(says.call(dry_run: false, action: "complete", status: "incomplete", steps: [ { "name" => "selling_plan", "status" => "skipped" } ], problems: [ note("still_missing") ]))
        .to eq("Nothing was written, and the draft is not activated: #{missing}")
      expect(says.call(dry_run: false, status: "incomplete", steps: ok.call("create_product"), problems: [ note("differs_after_write", "variant.stock (messmer-a): the shop has no stock at Lager, the plan says 2.") ]))
        .to eq("#{CREATED}, not activated: the starting stock of messmer-a was not in the shop when the product was read back. #{described_class::STOCK_NEXT}")
      expect(says.call(dry_run: false, status: "incomplete", steps: ok.call("create_product", "images"), problems: [ note("image_failed") ]))
        .to eq("#{CREATED}, not activated: the shop could not process one of its images. #{described_class::IMAGE_NEXT}")
      expect(says.call(dry_run: false, status: "incomplete", steps: ok.call("create_product"), problems: [ note("differs_after_write", "product.title: the shop has \"A\", the plan says \"B\".") ]))
        .to eq("#{CREATED}, not activated: the shop has other values than the plan, and the push below names them. Settle that in the shop or in the prepared product, then read the shop (#{read}).")
      expect(says.call(dry_run: false, status: "failed", steps: ok.call("create_product") + failed.call("images")))
        .to eq("#{CREATED}, and a later step of the push failed or has no known outcome. #{LOOK}")
      expect(says.call(dry_run: false, status: "failed", steps: ok.call("create_entry") + failed.call("create_product")))
        .to eq("The request that creates the product failed, or its outcome is not known: the product may be in the shop or not. #{LOOK}")
      expect(says.call(dry_run: false, action: "complete", status: "failed", steps: failed.call("metafields"))).to eq("A step that completes the draft failed, or its outcome is not known. #{LOOK}")

      # A row the chain or the job recorded instead of a run: its own sentence.
      expect(says.call(dry_run: false, action: nil, status: "blocked", steps: [], problems: [ blocker("chain_outdated", "A decision was made. Nothing was sent.") ]))
        .to eq("A decision was made. Nothing was sent.")

      # The dry run of the push: nothing was written.
      expect(says.call(status: "blocked", problems: [ blocker("title_in_shop") ]))
        .to eq("Nothing was written: reading the shop again found something in the way (title_in_shop), named in the push below. Settle it, then read the shop (#{read}).")
      expect(says.call(status: "blocked", steps: failed.call("shop"))).to eq("Nothing was written: the shop could not be read (a request failed). #{READ}")
      rests = "The button now rests on this dry run: click it if that is right."
      expect(says.call(problems: [ note("seen"), note("new_one") ])).to eq("Nothing was written: reading the shop again noted something the page had not shown (new_one). #{rests}")
      expect(says.call(problems: [ note("seen") ], steps: [ { "name" => "create_product", "status" => "planned" }, { "name" => "publications", "status" => "planned" } ]))
        .to eq("Nothing was written: reading the shop again planned a step the page had not shown (publications). #{rests}")
      expect(says.call(problems: [ note("seen") ])).to eq("Nothing was written: reading the shop again gave another plan than the page showed. #{rests}")
    end

    it "says of a dry run of the activation why no status was sent, each reason with its own next step" do
      request = asked(row(by: scheduled, problems: [ note("seen") ]))
      says = ->(**attributes) { described_class.outcome(request, row(**attributes)) }
      failed = ->(name) { [ { "name" => name, "status" => "failed" } ] }
      read = "the button \"Read the shop (dry run)\""
      activation = ->(**attributes) { says.call(action: "activate", steps: [ { "name" => "activate", "status" => "planned" } ], **attributes) }
      expect(activation.call(status: "blocked", steps: [], problems: [ blocker("images_not_ready") ]))
        .to eq("The draft was not activated: the shop is still processing its images. Click \"Activate\" in a minute.")
      expect(activation.call(status: "blocked", steps: [], problems: [ blocker("images_not_ready"), note("image_failed") ]))
        .to eq("The draft was not activated: the shop could not process one of its images. #{described_class::IMAGE_NEXT}")
      expect(activation.call(status: "blocked", steps: failed.call("shop"))).to eq("The draft was not activated: the shop could not be read for it (a request failed). #{READ}")
      expect(activation.call(status: "blocked", steps: [], problems: [ blocker("draft_differs") ]))
        .to eq("The draft was not activated: it is not what the plan says, and the push below names what differs. Settle that in the shop or in the prepared product, then read the shop (#{read}).")
      expect(activation.call(status: "blocked", steps: [], problems: [ blocker("draft_incomplete") ]))
        .to eq("The draft was not activated: it still lacks something the plan names, see the push below. #{READ}")
      expect(activation.call(status: "blocked", steps: [], problems: [ blocker("shop_not_read") ]))
        .to eq("The draft was not activated: reading it again found something in the way (shop_not_read), named in the push below. Settle it, then read the shop (#{read}).")
      expect(activation.call(steps: [], problems: [ note("seen"), note("already_active") ])).to eq("The shop's product is active already: nothing was sent, and there is nothing to do.")
      expect(activation.call(problems: [ note("seen"), note("new_one") ]))
        .to eq("The draft was not activated: reading it again noted something the page had not shown (new_one). \"Activate\" now rests on this dry run: click it if that is right.")
      expect(activation.call(problems: [ note("seen") ], steps: [ { "name" => "activate", "status" => "planned" }, { "name" => "publications", "status" => "planned" } ]))
        .to start_with("The draft was not activated: reading it again planned a step the page had not shown (publications).")
    end

    it "says what the chain's push sent before a later row, and nothing of a push that sent nothing or was another's" do
      request = asked(row(by: scheduled))
      waits = { status: "blocked", action: "activate", steps: [], problems: [ blocker("images_not_ready") ] }
      sentence = "The draft was not activated: the shop is still processing its images. Click \"Activate\" in a minute."

      row(by: "bert@example.com", dry_run: false, status: "done", steps: [ { "name" => "create_product", "status" => "ok" } ])
      row(dry_run: false, status: "blocked", steps: [ { "name" => "create_product", "status" => "planned" } ])
      expect(described_class.outcome(request, row(**waits))).to eq(sentence)

      # A dry run that broke before it had a plan names no kind: before the chain's push it was the push's.
      broke = { status: "blocked", action: nil, steps: [ { "name" => "shop", "status" => "failed" } ] }
      expect(described_class.outcome(request, row(**broke))).to eq("Nothing was written: the shop could not be read (a request failed). #{READ}")

      row(dry_run: false, status: "done", steps: [ { "name" => "create_product", "status" => "ok" } ])
      expect(described_class.outcome(request, row(**waits))).to eq("#{CREATED}. #{sentence}")
      expect(described_class.outcome(request, row(**broke))).to eq("#{CREATED}. The draft was not activated: the shop could not be read for it (a request failed). #{READ}")
    end

    it "names the steps a dry run plans that the push shown did not name; an activation's are the status and nothing else" do
      planned = ->(*names) { names.map { |name| { "name" => name, "status" => "planned" } } }
      shown = row(by: scheduled, steps: planned.call("create_product", "images") + [ { "name" => "references", "status" => "ok" } ])
      written = row(dry_run: false, status: "incomplete", steps: [ { "name" => "create_product", "status" => "ok" }, { "name" => "selling_plan", "status" => "skipped" } ])

      expect(described_class.unseen(row(steps: planned.call("create_product", "images")), shown)).to be_empty
      expect(described_class.unseen(row(steps: planned.call("create_product", "images", "publications")), shown)).to eq(%w[publications])
      # A reading the run made first is no step of the push, and a step that is not planned sends nothing.
      expect(described_class.unseen(row(steps: [ { "name" => "listings", "status" => "ok" }, { "name" => "selling_plan", "status" => "skipped" } ] + planned.call("images")), shown)).to be_empty
      expect(described_class.unseen(row(action: "complete", steps: planned.call("selling_plan")), written)).to be_empty
      expect(described_class.unseen(row(action: "complete", steps: planned.call("selling_plan", "metafields")), written)).to eq(%w[metafields])
      expect(described_class.unseen(row(action: "activate", steps: planned.call("activate")), written)).to be_empty
      expect(described_class.unseen(row(action: "activate", steps: planned.call("activate", "selling_plan")), written)).to eq(%w[selling_plan])
    end

    it "sends a person to the page's dry run a refusal names" do
      expect(described_class.next_step(nil)).to be_nil
      %w[DOUBT STOPPED CONFIRMED NOT_WRITTEN OTHER_KIND DECIDED CHANGED IMAGE NO_PUSH IN_THE_WAY NOT_A_DRAFT].each { |name| expect(described_class.next_step(described_class.const_get(name))).to eq(:read), name }
      expect(described_class.next_step(described_class.stock_sentence(%w[a b]))).to eq(:stock)
      %w[NOT_OURS ACTIVE NOT_READY_PRODUCT BEING_PREPARED NOT_LATEST PLAN_CHANGED].each { |name| expect(described_class.next_step(described_class.const_get(name))).to be_nil, name }
    end
  end
end
