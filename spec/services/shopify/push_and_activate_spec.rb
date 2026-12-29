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
  # A draft a push of its own left (the task, or the scheduled run): that write is the product's latest push.
  def draft(prepared, by: self.by) = Shopify::Push.new(by: by, client: shopify_client(allow_mutations: true), seal: seal, write: true).call(prepared.reload)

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

  # A write one of whose requests the shop did not answer: what it did is not known.
  def in_doubt(prepared, operation = "CreateProduct")
    shop.respond(operation, status: 502, body: "")
    draft(prepared)
  ensure
    shop.respond(operation, nil)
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

    it "lets the dry run of an activation plan the status and nothing else, whatever the push shown had planned" do
      like = ->(action, *names) { ShopPush.new(dry_run: true, action: action, steps: names.map { |name| { "name" => name, "status" => "planned" } }) }

      expect(described_class.unseen(like.call("activate", "activate"), like.call("create", "images"))).to be_empty
      expect(described_class.unseen(like.call("activate", "activate", "images"), like.call("create", "images"))).to eq(%w[images])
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

    it "where its dry run notes something the push shown did not" do
      prepared = prepared_in
      basis = dry_run(prepared, by: scheduled)
      request = click(prepared)
      shop.scopes.delete("write_publications")

      last = chain(request)

      expect(rows(prepared, after: basis.id)).to eq([ %w[dry\ run create planned] ])
      expect(codes(last) - codes(basis)).to eq(%w[scopes_missing])
      expect(shop.mutations).to be_empty
      expect(asked).to be_empty
      # A scope the shop has not granted stops a write: the button waits for it, and the page says so once.
      waits = "The shop has not granted the app write_publications: release a version of the app with these scopes and approve them in the shop. A write would be refused. " \
              "Once the shop granted them, read the shop (the button \"Read the shop (dry run)\")."
      expect(offer(prepared)).to have_attributes(basis: last, refusal: waits, kind: :push)
      expect(page_says(prepared)).to eq("Nothing was written: reading the shop again noted something the page had not shown (The app lacks a permission). #{waits}")
      expect(Shopify::Overview.new(prepared.reload).chain_refusal_said?(page_says(prepared))).to be(false)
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
      expect(page_says(prepared)).to eq(
        "Nothing was written: reading the shop again gave another plan than the page showed. " \
        "The button now rests on this dry run, which shows what it would send: click it if that is right."
      )
      expect(offer(prepared)).to have_attributes(basis: last, refusal: nil, kind: :push)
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

    it "where its dry run plans a step the push shown did not show as planned: the next click confirms that dry run" do
      prepared = prepared_in
      draft(prepared)
      shop.product["resourcePublicationsV2"]["nodes"].clear
      basis = dry_run(prepared, by: scheduled)
      expect(described_class.planned(basis)).to eq(%w[sales_channels])
      request = click(prepared)
      # After the page was shown, the draft loses its images too.
      shop.product.merge!("media" => [], "mediaCount" => { "count" => 0 })
      shop.mutations.clear

      last = chain(request)

      expect(rows(prepared, after: basis.id)).to eq([ %w[dry\ run complete planned] ])
      expect(last.plan_digest).to eq(request.plan_digest)
      expect(codes(last) - codes(basis)).to be_empty
      expect(described_class.unseen(last, basis)).to eq(%w[images])
      expect(shop.mutations).to be_empty
      expect(asked).to be_empty
      expect(page_says(prepared)).to eq(
        "Nothing was written: reading the shop again planned a step the page had not shown (images). " \
        "The button now rests on this dry run, which shows what it would send: click it if that is right."
      )
      expect(offer(prepared)).to have_attributes(basis: last, refusal: nil, kind: :complete)

      expect(chain(click(prepared))).to have_attributes(action: "activate", status: "done")
      expect(operations).to eq(%w[UpdateProduct Publish UpdateProduct])
    end

    # "Activate" adds nothing: a write shows no step, so the push's dry run must plan none.
    it "where the push shown is a write and the draft lacks something by now: \"Activate\" completes nothing" do
      prepared = prepared_in
      basis = draft(prepared, by: scheduled)
      expect(offer(prepared)).to have_attributes(kind: :activate, refusal: nil)
      request = click(prepared)
      shop.product["resourcePublicationsV2"]["nodes"].clear
      shop.product.merge!("media" => [], "mediaCount" => { "count" => 0 })
      shop.mutations.clear

      last = chain(request)

      expect(rows(prepared, after: basis.id)).to eq([ %w[dry\ run complete planned] ])
      expect(described_class.unseen(last, basis)).to eq(%w[images sales_channels])
      expect(shop.mutations).to be_empty
      expect(shop.product["status"]).to eq("DRAFT")
      expect(page_says(prepared)).to start_with("Nothing was written: reading the shop again planned a step the page had not shown (images, sales channels).")
      expect(offer(prepared)).to have_attributes(basis: last, refusal: nil, kind: :complete)
      expect(offer(prepared).label("example.myshopify.com")).to eq("Complete & activate in example.myshopify.com")
    end

    it "where its dry run names something no push adds: Seal can no longer be asked" do
      prepared = prepared_in
      basis = dry_run(prepared, by: scheduled)
      request = click(prepared)
      unasked = Seal::Client.new(token: nil)

      request.claim!
      last = described_class.new(request, client: shopify_client(allow_mutations: true), seal: unasked, write: true, may_write: -> { }, reader: shopify_client, seal_reader: unasked).call
      request.finish!(last)

      expect(rows(prepared, after: basis.id)).to eq([ %w[dry\ run create planned] ])
      expect(described_class.by_hand(last)).to eq([ "Seal is not configured (SEAL_API_TOKEN): \"Partial Payments\" has to be assigned by hand." ])
      expect(shop.mutations).to be_empty
      said = "The app cannot add everything the plan names, so the button would leave a draft it could not activate: Seal is not configured (SEAL_API_TOKEN): " \
             "\"Partial Payments\" has to be assigned by hand. That is done in the shop's Seal Subscriptions app: add the product to the subscription rule of that name. Create the draft under \"Step by step\", settle that by hand, then read the shop (the button \"Read the shop (dry run)\")."
      expect(page_says(prepared)).to eq("Nothing was written. #{said}")
      expect(offer(prepared).refusal).to eq(said)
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
      expect(page_says(prepared)).to eq("Not released. Nothing was sent. #{described_class::RELEASE}")
      expect(shop.mutations).to be_empty
    end
  end

  describe "ends with a draft" do
    it "where the shop does not show what the push sent: nothing is activated, and the same is not sent a second time" do
      prepared = prepared_in
      basis = dry_run(prepared)
      shop.forget("Publish")

      last = chain(click(prepared))

      expect(rows(prepared, after: basis.id)).to eq([ %w[write create incomplete] ])
      expect(codes(last)).to include("still_missing")
      missing = "The shop did not show publication when the draft was read back, although the push sent it. Read the shop (the button \"Read the shop (dry run)\"): that dry run says " \
                "whether the shop shows it by now, what a push would still send, or what is added in the shop by hand."
      expect(page_says(prepared)).to eq("#{CREATED}, not activated. #{missing}")
      expect(shop.product["status"]).to eq("DRAFT")
      expect(waits).to be_empty
      expect(offer(prepared)).to have_attributes(basis: last, refusal: missing)

      # The dry run would send the very request again that the shop did not keep.
      travel(1.second) do
        again = dry_run(prepared)
        expect(described_class.planned(again)).to eq(%w[sales_channels])
        expect(offer(prepared).refusal).to eq(
          "The last write sent sales channels, and the shop did not show it when the draft was read back; this dry run would send the same again. " \
          "Add it in the shop by hand, then read the shop (the button \"Read the shop (dry run)\"): once that dry run no longer plans it, the button is offered again."
        )
        # What the shop showed then and lost since is no such request: the images are sent again, and only the channels are named.
        shop.product.merge!("media" => [], "mediaCount" => { "count" => 0 })
        expect(described_class.planned(dry_run(prepared))).to eq(%w[images sales_channels])
        expect(offer(prepared).refusal).to start_with("The last write sent sales channels, and")
        # Once the shop has the channels, by a person's hand, only what it lacks is sent.
        shop.product["resourcePublicationsV2"]["nodes"] = Shopify::ProductPlan.call(prepared.reload).publications.map { |channel| { "isPublished" => false, "publication" => { "id" => channel["id"] } } }
        dry_run(prepared)
        expect(offer(prepared)).to have_attributes(kind: :complete, refusal: nil)
      end
    end

    it "sends what is left of a request the shop kept in part: another request than the one it did not keep" do
      prepared = prepared_in
      draft(prepared)
      lacking = %w[scale edition_size]
      shop.product["metafields"]["nodes"].reject! { |field| lacking.include?(field["key"]) }
      shop.forget("SetMetafields")
      expect(draft(prepared)).to have_attributes(action: "complete", status: "incomplete")

      dry_run(prepared)
      expect(offer(prepared).refusal).to start_with("The last write sent metafields, and")
      # A person adds one of the two in the shop: what a push sends now was not sent before.
      field = Shopify::ProductPlan.call(prepared.reload).metafields.detect { |entry| entry["key"] == "scale" }
      shop.product["metafields"]["nodes"] << { "key" => "scale", "type" => field["type"], "value" => Shopify::Mutations.metafield_value(field) }
      expect(described_class.planned(dry_run(prepared))).to eq(%w[metafields])
      expect(offer(prepared)).to have_attributes(kind: :complete, refusal: nil)
    end

    it "does not send a request again the shop did not keep where another one of that write was refused" do
      prepared = prepared_in
      shop.forget("Publish")
      shop.refuse("RegisterTranslations", "No")
      failed = draft(prepared)
      shop.accept("RegisterTranslations")

      expect(failed).to have_attributes(action: "create", status: "failed")
      expect(described_class.planned(dry_run(prepared))).to eq(%w[translations sales_channels])
      expect(offer(prepared).refusal).to start_with("The last write sent sales channels, and the shop did not show it")
    end

    it "is not offered where the push shown names something no push adds, until a reading finds it in place" do
      prepared = prepared_in(seal: false)
      basis = dry_run(prepared)
      by_hand = "Seal is not configured (SEAL_API_TOKEN): \"Partial Payments\" has to be assigned by hand."
      in_seal = "That is done in the shop's Seal Subscriptions app: add the product to the subscription rule of that name."

      expect(described_class.by_hand(basis)).to eq([ by_hand ])
      expect(offer(prepared)).to have_attributes(kind: :push, refusal: a_string_starting_with("The app cannot add everything the plan names, so the button would leave a draft it could not activate: #{by_hand}"))

      # Pushed on its own, the draft lacks the plan: a write says so as its dry run does.
      last = draft(prepared)
      expect(last).to have_attributes(status: "incomplete")
      lacking = "The draft lacks something the app does not add: #{by_hand} #{in_seal} Settle that by hand, then read the shop (the button \"Read the shop (dry run)\"): " \
                "once that dry run no longer names it, the button is offered again."
      expect(offer(prepared).refusal).to eq(lacking)
      expect(described_class.next_step(lacking)).to eq(:read)
      travel(1.second) do
        dry_run(prepared)
        expect(offer(prepared).refusal).to eq(lacking)

        shop.join_group(shop.product["id"], SealHelpers::SEAL_GROUP)
        dry_run(prepared)
        expect(offer(prepared)).to have_attributes(kind: :activate, refusal: nil)
        expect(chain(click(prepared))).to have_attributes(action: "activate", status: "done")
      end
      expect(shop.sent("CreateProduct").size).to eq(1)
    end

    it "where the creating call has no known answer: no activation, a doubt, and the chain is offered again only after a dry run a person asked for" do
      prepared = prepared_in
      basis = dry_run(prepared)
      shop.respond("CreateProduct", status: 502, body: "")

      last = chain(click(prepared))
      shop.respond("CreateProduct", nil)

      expect(rows(prepared, after: basis.id)).to eq([ %w[write create failed] ])
      expect(described_class.unknown(last).map { |step| step["name"] }).to eq(%w[create_product])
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

    it "where the starting stock of the new product did not read back: it is not activated until the shop states the number the stock rule wants" do
      prepared = prepared_in
      prepared.supplier_product.update_columns(last_scraped_at: Time.current, availability: "preorder", last_error: nil)
      basis = dry_run(prepared)
      shop.lose_stock!
      sku = prepared.variants.sole.sku

      last = chain(click(prepared))

      expect(rows(prepared, after: basis.id)).to eq([ %w[write create incomplete] ])
      expect(described_class.stock_notes(last)).to eq([ sku ])
      expect(page_says(prepared)).to eq("#{CREATED}, not activated: the starting stock of #{sku} was not in the shop when the product was read back. #{described_class::STOCK_READ}")
      lost = "The starting stock of #{sku} was not in the shop when the new product was read back: activated now, it could be visible without that stock."
      expect(offer(prepared).refusal).to eq("#{lost} #{described_class::STOCK_READ}")
      expect(described_class.next_step(offer(prepared).refusal)).to eq(:stock)

      travel(1.second) do
        # Whatever is read meanwhile, a dry run of the push or of the activation: Shopify::Push would activate, the chain does not.
        expect(dry_run(prepared, activate: true)).to have_attributes(status: "planned")
        expect(offer(prepared).refusal).to eq("#{lost} #{described_class::STOCK_READ}")

        # The shop keeps no stock of it at the location: the stock dry run plans nothing, and a person sets the number.
        expect(codes(dry_run(prepared, maintain: true))).to include("stock_not_at_location")
        by_hand = "The app writes no stock for #{sku} (the shop states no number at its location, the import put 2 there) now, and the stock dry run below notes why. " \
                  "Set the number in Shopify, in the variant's inventory at the shop's location, then read the stock again (the button \"Check stock and prices (dry run)\")."
        expect(offer(prepared).refusal).to eq("#{lost} #{by_hand}")
        expect(described_class.next_step(by_hand)).to eq(:stock)

        # It is there with nothing: the stock rule refills it, and the stock dry run plans that.
        shop.stock!(sku, 0)
        planned = dry_run(prepared, maintain: true)
        expect(described_class.planned(planned)).to eq(%w[stock])
        expect(offer(prepared).refusal).to eq("#{lost} #{described_class::STOCK_WRITE}")
        expect(described_class.next_step(described_class::STOCK_WRITE)).to be_nil
        # A write may not rest on a dry run of the scheduled run: a person reads the stock first.
        dry_run(prepared, by: scheduled, maintain: true)
        expect(offer(prepared).refusal).to eq("#{lost} #{described_class::STOCK_READ}")
      end
      travel(2.seconds) do
        # Nor on a number the shop stated and the rule would change: 0 where the supplier delivers.
        expect(prepared.shop_variants.sole.reload).to have_attributes(shop_available: 0)
        expect(dry_run(prepared).status).to eq("planned")
        expect(offer(prepared).refusal).to eq("#{lost} #{described_class::STOCK_READ}")

        # The maintenance run writes it and reads it back: the shop states what the rule wants.
        written = Shopify::Push.new(by: by, client: shopify_client(allow_mutations: true), seal: reading_seal, write: true, maintain: true).call(prepared.reload)
        expect(written).to have_attributes(action: "maintain", status: "done")
        expect(prepared.shop_variants.sole.reload).to have_attributes(shop_available: 2)
        expect(offer(prepared).refusal).to eq(described_class::OTHER_KIND)
        dry_run(prepared)
        expect(offer(prepared)).to have_attributes(refusal: nil, kind: :activate)
      end
      expect(shop.product["status"]).to eq("DRAFT")
    end

    it "takes the starting stock of a draft for unverified where no row says the product was read back: the process was killed right after the creating call" do
      prepared = prepared_in
      prepared.supplier_product.update_columns(last_scraped_at: Time.current, availability: "preorder", last_error: nil)
      written = draft(prepared)
      expect(offer(prepared)).to have_attributes(kind: :activate, refusal: nil)
      # What a killed process leaves: the link, written right after the creating call, and no row of the run.
      ShopPush.where(id: written.id).delete_all
      link = prepared.reload.shop_product
      expect(link).to be_created
      expect(link.shop_variants.sole.shop_read_at).to be_nil

      travel(1.second) do
        dry_run(prepared)
        unverified = "#{described_class::UNVERIFIED}: activated now, it could be visible without that stock. #{described_class::STOCK_READ}"
        expect(offer(prepared).refusal).to eq(unverified)

        # The stock dry run reads the variants' numbers: stated after the link was made, as the rule wants them.
        expect(dry_run(prepared, maintain: true)).to have_attributes(action: "maintain")
        expect(prepared.shop_variants.reload.sole.shop_read_at).to be > link.created_at
        dry_run(prepared)
        expect(offer(prepared).refusal).to be_nil
      end
    end

    it "takes the stock for in place by what the shop states of every variant, whoever read it" do
      prepared = prepared_in
      prepared.supplier_product.update_columns(last_scraped_at: Time.current, availability: "preorder", last_error: nil)
      dry_run(prepared)
      shop.lose_stock!
      created = chain(click(prepared))
      variant = prepared.shop_variants.sole
      row = -> { Stock::Status.rows(prepared.shop_variants.reload).sole }
      in_place = -> { described_class.in_place?(row.call, created.read_at) }
      stated = ->(number, at: created.read_at) { variant.update_columns(shop_available: number, shop_available_at: at, shop_read_at: at, shop_read_via: "reading") }

      # No number yet.
      expect(in_place.call).to be(false)
      # The number the import put there, stated when the product had been created or later.
      stated.call(2)
      expect(in_place.call).to be(true)
      expect(offer(prepared).refusal).to be_nil
      # A number nobody knows the reading of, or a statement older than the product's creation, says nothing of it.
      variant.update_columns(shop_read_at: nil, shop_read_via: nil)
      expect(in_place.call).to be(false)
      stated.call(2, at: created.read_at - 1.second)
      expect(in_place.call).to be(false)
      # A number the stock rule would change: more than it offers, or nothing where the supplier delivers.
      stated.call(5)
      expect(in_place.call).to be(false)
      stated.call(0)
      expect(in_place.call).to be(false)
      # A reading without a number states none.
      stated.call(nil)
      expect(in_place.call).to be(false)
      # One unit left: the rule leaves what is on offer.
      stated.call(1)
      expect(in_place.call).to be(true)

      # Where the supplier's state is not known the rule leaves every number; in place is what the import put there, or more.
      prepared.supplier_product.update_columns(last_error: "timeout", last_scraped_at: 3.days.ago)
      expect(row.call.decision).to be_leaves
      expect(in_place.call).to be(false)
      stated.call(2)
      expect(in_place.call).to be(true)
      stated.call(3)
      expect(in_place.call).to be(true)
      stated.call(nil)
      expect(in_place.call).to be(false)
    end

    it "takes no 0 for in place of a variant whose starting stock the import does not know: the rule says nothing of it" do
      prepared = prepared_in
      prepared.supplier_product.update_columns(last_scraped_at: Time.current, availability: "preorder", last_error: nil)
      written = draft(prepared)
      # The process was killed between the creating call and the variants' rows: a reading pairs the variant, and it is not managed.
      StockEntry.where(shop_variant_id: prepared.shop_variants.select(:id)).delete_all
      ShopVariant.where(id: prepared.shop_variants.select(:id)).delete_all
      ShopPush.where(id: written.id).delete_all
      sku = prepared.variants.sole.sku
      shop.stock!(sku, 0)

      travel(1.second) do
        dry_run(prepared, maintain: true)
        expect(prepared.shop_variants.reload.sole).to have_attributes(managed_since: nil, shop_available: 0)
        expect(offer(prepared).refusal).to include("The app writes no stock for #{sku} (the shop states 0 at its location) now")
        shop.stock!(sku, 1)
        dry_run(prepared, maintain: true)
        dry_run(prepared)
        expect(offer(prepared)).to have_attributes(kind: :activate, refusal: nil)
      end
    end

    context "of two variants" do
      before do
        attributes[:variants] = [
          { variant_key: "regular", name: "Regular", options: { "Edition" => "Regular" }, full_price: BigDecimal("300") },
          { variant_key: "naughty", name: "Naughty", options: { "Edition" => "Naughty" }, full_price: BigDecimal("520") }
        ]
      end

      it "asks for the stock of every variant of the plan, also of one the import cannot tell in the shop's product" do
        # The shop's editions are read before the product is prepared: the variants get theirs from it.
        @shop = WritableShop.new(self)
        @seal = seal_with
        Shopify::ReferenceSync.call(client: shopify_client)
        prepared = prepare(supplier_listing(**attributes)).prepared.reload
        expect(prepared).to be_ready
        prepared.supplier_product.update_columns(last_scraped_at: Time.current, availability: "preorder", last_error: nil)
        written = draft(prepared)
        expect(prepared.shop_variants.count).to eq(2)
        ShopPush.where(id: written.id).delete_all
        gone = prepared.shop_variants.order(:id).last
        node = shop.product["variants"]["nodes"].detect { |variant| variant["id"] == gone.shopify_variant_id }
        StockEntry.where(shop_variant_id: gone.id).delete_all
        ShopVariant.where(id: gone.id).delete_all
        shop.product["variants"]["nodes"].delete(node)

        travel(1.second) do
          dry_run(prepared, maintain: true)
          # The other variant's number is in place, and that is not enough.
          expect(prepared.shop_variants.reload.sole).to have_attributes(shop_available: 2)
          expect(offer(prepared).refusal).to eq(
            "#{described_class::UNVERIFIED}: activated now, it could be visible without that stock. " \
            "The app cannot tell which variant of the shop's product is #{gone.sku}, so it does not know its stock. " \
            "See that the shop's product has that variant, with that SKU, then read the stock again (the button \"Check stock and prices (dry run)\")."
          )
          shop.product["variants"]["nodes"] << node
          dry_run(prepared, maintain: true)
          dry_run(prepared)
          expect(offer(prepared)).to have_attributes(kind: :activate, refusal: nil)
        end
      end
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
      draft(prepared)
      shop.product["resourcePublicationsV2"]["nodes"].clear
      basis = dry_run(prepared)
      expect(offer(prepared)).to have_attributes(kind: :complete, refusal: nil)
      request = click(prepared)
      # The location of the stock gets another name: nothing a completion compares, and another plan.
      shop.on("Publish") { ShopReference.where(kind: "location").update_all(name: "Another Warehouse") }

      last = chain(request)

      expect(rows(prepared, after: basis.id)).to eq([ %w[write complete done], %w[dry\ run activate planned] ])
      expect(last.plan_digest).not_to eq(request.plan_digest)
      expect(shop.product["status"]).to eq("DRAFT")
      expect(page_says(prepared)).to eq(
        "The draft was completed (sales channels). The draft was not activated: reading it again gave another plan than the page showed. " \
        "\"Activate\" now rests on this dry run: click it if that is right."
      )
      expect(offer(prepared)).to have_attributes(basis: last, kind: :activate, refusal: nil)
    end

    it "where the draft is not what the plan says: a difference is a person's to settle, and only a check of the draft says that it is gone" do
      prepared = prepared_in
      draft(prepared)
      shop.product["variants"]["nodes"].first["price"] = "1.00"
      basis = dry_run(prepared)
      shop.mutations.clear

      last = chain(click(prepared))

      expect(last).to have_attributes(dry_run: true, action: "activate", status: "blocked")
      expect(codes(last)).to include("draft_differs")
      expect(page_says(prepared)).to eq(
        "The draft was not activated: it is not what the plan says, and the push below names what differs. " \
        "Settle that in the shop or in the prepared product, then #{described_class::CHECK}"
      )
      expect(shop.mutations).to be_empty
      expect(shop.product["status"]).to eq("DRAFT")
      expect(rows(prepared, after: basis.id).map(&:first).uniq).to eq([ "dry run" ])
      differs = "The draft is not what the plan says in variant.price (the shop: 1.00; the plan: #{format('%.2f', prepared.variants.sole.price_eur)}). A person settles that, in the shop or in the " \
                "prepared product, or activates the draft in the shop. Once that is settled, check the draft again (the button \"Check the draft for activation (dry run)\"): " \
                "where that dry run finds nothing in the way, \"Activate\" is offered from it."
      expect(offer(prepared).refusal).to eq(differs)
      expect(described_class.next_step(differs)).to eq(:check)

      travel(1.second) do
        # A dry run of a push compares nothing, and a check that could not read the draft says nothing of it.
        expect(dry_run(prepared).status).to eq("planned")
        expect(offer(prepared).refusal).to eq(differs)
        shop.respond("ProductState", status: 502, body: "")
        expect(dry_run(prepared, activate: true)).to have_attributes(action: "activate", status: "blocked")
        shop.respond("ProductState", nil)
        expect(offer(prepared).refusal).to eq(differs)

        # A check that finds the draft incomplete compared it, and found no difference.
        shop.product["variants"]["nodes"].first["price"] = format("%.2f", prepared.variants.sole.price_eur)
        shop.product["resourcePublicationsV2"]["nodes"].clear
        checked = dry_run(prepared, activate: true)
        expect(codes(checked)).to include("draft_incomplete")
        expect(codes(checked)).not_to include("draft_differs")
        expect(offer(prepared).refusal).to eq(described_class::INCOMPLETE)
        expect(dry_run(prepared).status).to eq("planned")
        expect(offer(prepared)).to have_attributes(kind: :complete, refusal: nil)
      end
    end

    it "does not offer \"Activate\" on a new draft the shop gave another value than the plan, until a check of the draft finds none" do
      prepared = prepared_in
      basis = dry_run(prepared)
      shop.lose_category!

      last = chain(click(prepared))

      expect(rows(prepared, after: basis.id)).to eq([ %w[write create incomplete] ])
      expect(page_says(prepared)).to eq(
        "#{CREATED}, not activated: the shop has other values than the plan, and the push below names them. Settle that in the shop or in the prepared product, then #{described_class::CHECK}"
      )
      differs = "The draft is not what the plan says: #{last.notes.detect { |note| note['code'] == 'differs_after_write' }['detail']} " \
                "Settle that in the shop or in the prepared product, then #{described_class::CHECK}"
      expect(differs).to include("product.category: the shop has \"(none)\"")
      expect(offer(prepared).refusal).to eq(differs)
      travel(1.second) do
        dry_run(prepared)
        expect(offer(prepared).refusal).to eq(differs)
        expect(codes(dry_run(prepared, activate: true))).to include("draft_differs")
        expect(offer(prepared).refusal).to start_with("The draft is not what the plan says in product.category (the shop: (none);")
      end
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
      expect(page_says(prepared)).to eq("Not released. #{CREATED} and is not activated. #{described_class::RELEASE}")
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

  it "creates the product once, whatever is clicked afterwards: a linked product is activated, never created" do
    prepared = prepared_in
    dry_run(prepared)
    shop.images_arrive("PROCESSING")
    chain(click(prepared))
    expect(shop.sent("CreateProduct").size).to eq(1)
    expect(shop.product["status"]).to eq("DRAFT")

    # The images are ready; the next click, "Activate", sends the status and nothing else.
    shop.product["media"].each { |image| image["status"] = "READY" }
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

    # #171: from what the pushes recorded; only reading the shop again is left.
    it "is not made for a product the shop no longer had, whoever created it, until a push finds it again" do
      prepared = prepared_in
      draft(prepared)
      offered = offer(prepared)
      expect(offered.refusal).not_to eq(described_class::GONE)

      looked(prepared, :missing)
      expect(offer(prepared).refusal).to eq(described_class::GONE)
      prepared.shop_product.update_columns(origin: "existing")
      expect(offer(prepared).refusal).to eq(described_class::GONE)

      prepared.shop_product.update_columns(origin: "created")
      looked(prepared, "DRAFT")
      expect(offer(prepared).refusal).not_to eq(described_class::GONE)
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
      travel(1.second) { in_doubt(prepared) }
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
      draft(prepared)
      expect(offer(prepared)).to have_attributes(kind: :activate, refusal: nil)
      writing = ->(**kind) { Shopify::Push.new(by: by, client: shopify_client(allow_mutations: true), seal: seal, write: true, **kind) }

      expect(dry_run(prepared, maintain: true)).to have_attributes(action: "maintain", status: "planned")
      expect(offer(prepared).refusal).to eq(described_class::OTHER_KIND)
      expect(writing.call(maintain: true).call(prepared.reload)).to have_attributes(action: "maintain", status: "done")
      expect(offer(prepared).refusal).to eq(described_class::OTHER_KIND)

      # A write of a push that was stopped: after its plan, by another plan than its preview's; and before it, by a later push.
      travel(1.second) do
        shop.product["resourcePublicationsV2"]["nodes"].clear
        preview = dry_run(prepared)
        ShopReference.where(kind: "location").update_all(name: "Another Warehouse")
        expect(writing.call.call(prepared.reload, confirms: preview)).to have_attributes(action: "complete", status: "blocked")
        expect(offer(prepared).refusal).to eq(described_class::IN_THE_WAY)
        expect(writing.call.call(prepared.reload, confirms: preview)).to have_attributes(action: nil, status: "blocked")
        expect(offer(prepared).refusal).to eq(described_class::STOPPED)
        # What the chain records itself where it ends without a run.
        ShopPush.refused!(prepared, by: by, dry_run: false, code: "push_not_released", detail: "Not released.")
        expect(offer(prepared).refusal).to eq(described_class::STOPPED)
      end

      # A completing push that left nothing open but images the shop is still processing.
      travel(2.seconds) do
        shop.product.merge!("media" => [], "mediaCount" => { "count" => 0 })
        shop.images_arrive("PROCESSING")
        expect(writing.call.call(prepared.reload)).to have_attributes(action: "complete", status: "incomplete")
        expect(offer(prepared)).to have_attributes(kind: :activate, refusal: nil)
      end

      # An activation whose status the shop did not keep.
      travel(3.seconds) do
        shop.product["media"].each { |image| image["status"] = "READY" }
        shop.forget("UpdateProduct")
        expect(writing.call(activate: true).call(prepared.reload)).to have_attributes(action: "activate", status: "incomplete")
        expect(offer(prepared).refusal).to eq(described_class::OTHER_KIND)
      end
    end

    it "is not made on a write that failed and left no draft, and is no doubt where its steps say that nothing went out" do
      prepared = prepared_in
      dry_run(prepared)
      shop.respond("PushScopes", status: 502, body: "")
      failed = draft(prepared)
      shop.respond("PushScopes", nil)

      expect(failed).to have_attributes(action: "create", status: "failed")
      expect(failed.steps.map { |step| step.slice("name", "status") }).to eq([ { "name" => "shop", "status" => "failed" } ])
      expect(described_class.unknown(failed)).to be_empty
      expect(described_class.doubt(prepared)).to be_nil
      expect(offer(prepared).refusal).to eq(described_class::NOT_WRITTEN)
    end

    it "takes for a request without a known answer what went out and failed, and what was under way when the run broke: nothing else" do
      prepared = prepared_in
      unknown = ->(push) { described_class.unknown(push).map { |step| step["name"] } }
      like = ->(steps) { prepared.shop_pushes.build(dry_run: false, action: "create", status: "failed", started_by: by, steps: steps) }

      # A request that changes the shop and failed, as Shopify::Push#mutate records it.
      shop.respond("Publish", status: 502, body: "")
      sent = draft(prepared)
      shop.respond("Publish", nil)
      expect(sent.status).to eq("failed")
      expect(unknown.call(sent)).to eq(%w[sales_channels])
      expect(described_class.doubt(prepared)).to eq(sent.created_at)
      # The shop's refusal is an answer; a step that failed without a request sent nothing; a reading changes nothing.
      expect(unknown.call(like.call([ { "name" => "create_product", "status" => "refused", "operation" => "CreateProduct" } ]))).to be_empty
      expect(unknown.call(like.call([ { "name" => "create_entry", "status" => "failed" }, { "name" => "shop", "status" => "failed" } ]))).to be_empty
      expect(unknown.call(like.call([ { "name" => "images", "status" => "ok", "operation" => "UpdateProduct" } ]))).to be_empty
      # Seal's append is sent once too, and a run that broke does not know what its request did.
      expect(unknown.call(like.call([ { "name" => "selling_plan", "status" => "failed", "operation" => "seal" }, { "name" => "push", "status" => "failed" } ]))).to eq(%w[selling_plan push])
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


    it "is lifted by nothing but a dry run a person asked for with the button, afterwards, that read the shop to the end" do
      prepared = prepared_in
      dry_run(prepared)
      in_doubt(prepared)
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
      draft(prepared)
      shop.product["resourcePublicationsV2"]["nodes"].clear
      expect(in_doubt(prepared, "Publish")).to have_attributes(action: "complete", status: "failed")

      travel(1.second) do
        # It read the shop's products, and not this product (its plan was blocked before that).
        read = dry_run(prepared)
        expect(read.product_status).to eq("DRAFT")
        unread = prepared.shop_pushes.create!(read.attributes.except("id", "run_id", "product_status", "created_at", "updated_at"))
        asked_for(prepared, unread)
        expect(offer(prepared).refusal).to eq(described_class::DOUBT)

        asked_for(prepared, dry_run(prepared))
        expect(offer(prepared)).to have_attributes(refusal: nil, kind: :complete)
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
    expect(described_class::STOCK_READ).to eq(
      "Read the shop's stock (the button \"Check stock and prices (dry run)\"): it reads each variant's number at the shop's location and says what the app would write."
    )
    expect(described_class::STOCK_WRITE).to eq("The stock dry run below would write it: confirm it with \"Write the stock and prices…\" under \"Step by step\".")
    expect(described_class::CHECK).to eq(
      "check the draft again (the button \"Check the draft for activation (dry run)\"): where that dry run finds nothing in the way, \"Activate\" is offered from it."
    )
    expect(described_class::ENTRY_NEXT).to eq(
      "Once the entry is in the shop, read the shop's entries (the button \"Read the shop's entries again\" above the variants), then read the shop (the button \"Read the shop (dry run)\")."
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

  # What the page says while a request is under way: from the stored rows alone.
  # (What it says once it is over: spec/requests/admin/push_and_activate_states_spec.rb, on the rows the runs leave.)
  describe "the step under way" do
    def asked(basis) = basis.prepared_product.shop_push_requests.build(dry_run: false, combined: true, confirms: basis, plan_digest: "d", shop_domain: "x", requested_by: by)

    it "is named by the last run that finished, or by the push the click confirmed" do
      prepared = prepared_in
      read = dry_run(prepared, by: scheduled)
      scheduled_run = asked(read)
      own = dry_run(prepared)
      expect(described_class.step(scheduled_run, nil)).to eq(1)
      expect(described_class.step(scheduled_run, own)).to eq(2)
      expect(described_class.step(asked(own), nil)).to eq(2)

      written = draft(prepared)
      nothing_to_send = dry_run(prepared)
      checked = dry_run(prepared, activate: true)
      expect(described_class.step(scheduled_run, written)).to eq(3)
      expect(described_class.step(scheduled_run, nothing_to_send)).to eq(3)
      expect(described_class.step(scheduled_run, checked)).to eq(4)
      expect(described_class.step(asked(written), nil)).to eq(1)
      expect(described_class.step(asked(nothing_to_send), nil)).to eq(3)
      expect(described_class.step(asked(checked), nil)).to eq(4)
      expect(described_class.step(asked(dry_run(prepared, by: scheduled, activate: true)), nil)).to eq(3)
      expect(described_class::STEPS.size).to eq(4)
    end
  end

  describe "what a dry run plans that the push shown did not show" do
    it "is every planned step where the push shown is a write or the dry run of an activation, and of an activation's dry run all but the status" do
      prepared = prepared_in
      written = draft(prepared)
      shop.product["resourcePublicationsV2"]["nodes"].clear
      shown = dry_run(prepared)
      shop.product.merge!("media" => [], "mediaCount" => { "count" => 0 })
      made = dry_run(prepared)
      checked = dry_run(prepared, activate: true)

      expect(described_class.planned(shown)).to eq(%w[sales_channels])
      expect(described_class.planned(made)).to eq(%w[images sales_channels])
      expect(described_class.unseen(made, shown)).to eq(%w[images])
      expect(described_class.unseen(shown, shown)).to be_empty
      expect(described_class.unseen(made, written)).to eq(%w[images sales_channels])
      expect(described_class.unseen(made, checked)).to eq(%w[images sales_channels])
      # The write's own steps were sent, not shown: a step of the same name is unseen all the same.
      expect(described_class.sent(written)).to include("sales_channels")
      # A reading the run made first is a step of the row and none of the push.
      ShopReference.update_all(read_at: 25.hours.ago)
      reads = dry_run(prepared)
      expect(reads.steps.map { |step| step.values_at("name", "status") }).to include(%w[references ok])
      expect(described_class.planned(reads)).to eq(%w[images sales_channels])
    end

    it "is nothing for the dry run of an activation that plans the status alone" do
      prepared = prepared_in
      written = draft(prepared)
      checked = dry_run(prepared, activate: true)

      expect(described_class.planned(checked)).to eq(%w[activate])
      expect(described_class.unseen(checked, written)).to be_empty
      expect(described_class.unseen(checked, checked)).to be_empty
    end
  end

  it "knows which step of a push sends each part a completion adds, as Shopify::Push#apply does" do
    source = Rails.root.join("app/services/shopify/push.rb").read
    apply = source[/def apply\(completion\).*?\n    end\n/m]

    # The lines of the letters are no part of a completion: their two steps have constants (#117).
    lines = [ Shopify::ReleasedLines::STEP, Shopify::ReleasedLines::TRANSLATIONS_STEP ]
    expect(apply).to include("write_released_lines(id)")
    expect(described_class::SENT_BY[Shopify::ReleasedLines::FIELD]).to eq(lines)
    expect(apply.scan(/parts\["(\w+)"\]/).flatten.sort).to eq((described_class::SENT_BY.keys - [ Shopify::ReleasedLines::FIELD ]).sort)
    expect(described_class::SENT_BY.values.flatten.uniq - lines - source.scan(/(?:mutate|step)\((?:media\.any\? \? )?"(\w+)"(?: : "(\w+)")?/).flatten.compact).to be_empty
  end

  it "sends a person to the page's dry run a refusal names" do
    expect(described_class.next_step(nil)).to be_nil
    %w[DOUBT STOPPED CONFIRMED NOT_WRITTEN OTHER_KIND DECIDED CHANGED IMAGE NO_PUSH IN_THE_WAY NOT_A_DRAFT GONE INCOMPLETE READ LOOK IMAGE_NEXT ENTRY_NEXT].each do |name|
      expect(described_class.next_step(described_class.const_get(name))).to eq(:read), name
    end
    expect(described_class.next_step(described_class::STOCK_READ)).to eq(:stock)
    expect(described_class.next_step("Once that is settled, #{described_class::CHECK}")).to eq(:check)
    %w[NOT_OURS ACTIVE NOT_READY_PRODUCT BEING_PREPARED NOT_LATEST PLAN_CHANGED STOCK_WRITE].each { |name| expect(described_class.next_step(described_class.const_get(name))).to be_nil, name }
  end
end
