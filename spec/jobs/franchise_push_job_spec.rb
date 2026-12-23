require "rails_helper"

# The write the page "Franchises" queues (#115): the fourth place a client
# that may write is built (AGENTS.md). Everything it rests on is checked
# again when it runs, it is taken up once, and it is never retried.
RSpec.describe FranchisePushJob do
  include ShopifyHelpers

  let!(:admin) { create(:admin_user, email: "anna@example.com") }
  let!(:franchise) { create(:franchise, name: "Sakamoto Days", origin: "model", status: "confirmed", category: "Anime and Manga") }
  let(:released) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN, "SHOPIFY_ADMIN_PUSH_ENABLED" => "true" } }

  attr_reader :shop

  around { |example| with_env(released) { example.run } }

  before do
    @shop = WritableShop.new(self)
    Shopify::ReferenceSync.call(client: shopify_client)
    shopify_requests.clear
  end

  # What the button of the page leaves: the request of one person for one
  # franchise in one shop.
  def request_entry(shop: ShopifyHelpers::SHOP, by: admin.email, shown: [])
    FranchisePush.create!(franchise: franchise, franchise_name: franchise.name, requested_by: by, shop_domain: shop, shown_ids: shown)
  end

  def spy_on_clients
    allow(Shopify::Client).to receive(:new).and_call_original
    allow(Seal::Client).to receive(:new).and_call_original
  end

  def expect_nothing_sent(push, detail)
    expect(push.reload).to have_attributes(status: "blocked", detail: detail, steps: [], shopify_metaobject_id: nil, started_at: be_present, finished_at: be_present)
    expect(Shopify::Client).not_to have_received(:new)
    expect(shopify_requests).to be_empty
    expect(franchise.reload.shopify_metaobject_id).to be_nil
  end

  it "creates the entry of the franchise the button named, in the confirmed shop, with one client that may write and none for Seal" do
    push = request_entry
    spy_on_clients

    described_class.perform_now(push.id)

    entry = shop.entries.sole
    expect(push.reload).to have_attributes(status: "created", shopify_metaobject_id: entry["id"], requested_by: "anna@example.com", shop_domain: ShopifyHelpers::SHOP)
    expect(push.steps.map { |step| step.values_at("name", "status") }).to eq([ %w[scopes ok], %w[definition ok], %w[entries ok], %w[create_entry ok], %w[read_back ok] ])
    expect(shop.mutations.map(&:first)).to eq(%w[CreateEntry])
    expect(franchise.reload.shopify_metaobject_id).to eq(entry["id"])
    expect(Shopify::Client).to have_received(:new).with(allow_mutations: true).once
    expect(Seal::Client).not_to have_received(:new)
    expect(a_request(:any, /sealsubscriptions/)).not_to have_been_made
  end

  # What the wish is for: a dry run of a product of the franchise finds the
  # entry without a reading by hand, and has its type and category.
  it "leaves a product of the franchise with a plan nothing of the franchise blocks, and with the person's category" do
    seed_ai_prices
    store_rate
    stub_openai_pipeline("product_analysis" => openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge("franchise" => "Sakamoto Days"))))
    prepared = prepare(supplier_listing(
      supplier: create(:fnc_supplier), original_title: "Sakamoto Days Taro Sakamoto 1/6 Scale Statue", franchise: "Sakamoto Days", character: "Taro Sakamoto",
      studio: "Dragon Studio", scale: "1:6", release_date: Date.new(2027, 6, 30), release_date_precision: "day", variants: [ { full_price: BigDecimal("609.00") } ]
    )).prepared
    before = Shopify::ProductPlan.call(prepared.reload)
    expect(before.blockers.map(&:code)).to eq(%w[franchise_not_in_shop])

    described_class.perform_now(request_entry.id)
    plan = Shopify::ProductPlan.call(prepared.reload)

    expect(plan).not_to be_blocked
    expect(plan.notes.map(&:code)).not_to include("product_type_open")
    expect(plan.product["productType"]).to eq("Collectibles > Comics > Figurines")
    expect(plan.metafields.to_h { |field| [ field["key"], field["value"] ] }).to include("franchise" => shop.entries.sole["id"], "category" => "Anime and Manga")
  end

  it "passes on the similar entries the page showed, and stops at one it had not" do
    near = shop.add_entry("franchise", "Sakamoto Day")

    unseen = request_entry
    described_class.perform_now(unseen.id)
    expect(unseen.reload).to have_attributes(status: "similar", similar_entries: [ { "id" => near["id"], "name" => "Sakamoto Day", "handle" => "sakamoto-day" } ])
    expect(shop.mutations).to be_empty

    seen = request_entry(shown: [ near["id"] ])
    described_class.perform_now(seen.id)
    expect(seen.reload.status).to eq("created")
  end

  it "is taken up once: run again, as Solid Queue does after a worker stopped, it sends nothing" do
    push = request_entry

    described_class.perform_now(push.id)
    sent = shopify_requests.size
    described_class.perform_now(push.id)
    described_class.perform_now(push.id)

    expect(shop.sent("CreateEntry").size).to eq(1)
    expect(shopify_requests.size).to eq(sent)
  end

  # Review of #115: a request the page has long shown as "never taken up"
  # creates nothing when a job gets to it after all.
  it "takes up no request older than ten minutes: it ends as the page showed it, and nothing is read or sent" do
    late = request_entry
    FranchisePush.where(id: late.id).update_all(created_at: 3.days.ago)
    spy_on_clients

    described_class.perform_now(late.id)

    expect(late.reload).to have_attributes(status: "failed", detail: FranchisePush::NEVER_TAKEN_UP, started_at: nil, finished_at: be_present, steps: [])
    expect(Shopify::Client).not_to have_received(:new)
    expect(shopify_requests).to be_empty
    expect(shop.mutations).to be_empty
    expect(franchise.reload.shopify_metaobject_id).to be_nil

    # Just inside the time it is taken up as usual.
    timely = request_entry
    FranchisePush.where(id: timely.id).update_all(created_at: (FranchisePush::WAIT - 5.seconds).ago)
    described_class.perform_now(timely.id)
    expect(timely.reload.status).to eq("created")
  end

  it "passes the name the button named on to the write, which sends nothing for a franchise called something else" do
    push = request_entry
    entry = instance_double(Franchises::ShopEntry, sent?: false)
    allow(Franchises::ShopEntry).to receive(:new).and_return(entry)
    allow(entry).to receive(:call).and_return(Franchises::ShopEntry.result("blocked", "stopped"))

    described_class.perform_now(push.id)

    expect(entry).to have_received(:call).with(franchise, name: "Sakamoto Days", shown: [])
  end

  it "leaves alone a request that was taken up and never finished, and one a person's new request ended" do
    started = request_entry
    FranchisePush.where(id: started.id).update_all(started_at: 1.minute.ago)
    described_class.perform_now(started.id)
    expect(started.reload).to have_attributes(status: nil, finished_at: nil)

    FranchisePush.where(id: started.id).update_all(created_at: 1.hour.ago, started_at: nil)
    FranchisePush.close_stale!(franchise)
    described_class.perform_now(started.id)

    expect(started.reload).to have_attributes(status: "failed", detail: FranchisePush::NEVER_TAKEN_UP)
    expect(shopify_requests).to be_empty
    expect { described_class.perform_now(-1) }.not_to raise_error
  end

  describe "checked again when it runs" do
    it "writes nothing while pushes from the admin interface are not released, and builds no client at all" do
      push = request_entry
      spy_on_clients

      with_env("SHOPIFY_ADMIN_PUSH_ENABLED" => "") { described_class.perform_now(push.id) }

      expect_nothing_sent(push, FranchisePushJob::NOT_RELEASED)
    end

    it "writes nothing where the switch was saved off on the settings page after the request" do
      push = request_entry
      spy_on_clients
      confirmed_save("SHOPIFY_ADMIN_PUSH_ENABLED", "false", owner: create_owner)

      described_class.perform_now(push.id)

      expect_nothing_sent(push, FranchisePushJob::NOT_RELEASED)
    end

    it "writes nothing for a person who is no longer an administrator" do
      push = request_entry
      spy_on_clients
      admin.destroy!

      described_class.perform_now(push.id)

      expect_nothing_sent(push, "anna@example.com is not an administrator any more. Nothing was sent.")
    end

    it "writes nothing when the shop configured now is not the one the button named" do
      push = request_entry(shop: "another-shop.myshopify.com")
      spy_on_clients

      described_class.perform_now(push.id)

      expect_nothing_sent(push, "The button named the shop another-shop.myshopify.com, and the app is connected to #{ShopifyHelpers::SHOP} now. Nothing was sent.")
    end

    it "writes nothing where no shop is configured any more" do
      push = request_entry
      spy_on_clients

      with_env("SHOPIFY_SHOP_DOMAIN" => "") { described_class.perform_now(push.id) }

      expect_nothing_sent(push, "The button named the shop #{ShopifyHelpers::SHOP}, and the app is connected to no shop now. Nothing was sent.")
    end

    it "writes nothing for a franchise that is no longer confirmed" do
      push = request_entry
      spy_on_clients
      franchise.update!(status: "proposed")

      described_class.perform_now(push.id)

      expect_nothing_sent(push, "\"Sakamoto Days\" is not confirmed. Nothing was sent.")
    end

    it "writes nothing for a franchise that has its entry by now" do
      push = request_entry
      spy_on_clients
      franchise.update!(shopify_metaobject_id: "gid://shopify/Metaobject/55")

      described_class.perform_now(push.id)

      expect(push.reload).to have_attributes(status: "blocked", detail: "\"Sakamoto Days\" has its entry in the shop already. Nothing was sent.")
      expect(Shopify::Client).not_to have_received(:new)
      expect(shopify_requests).to be_empty
    end

    it "writes nothing for a franchise that was renamed since the button named it: the person confirmed that name" do
      push = request_entry
      spy_on_clients
      Franchises::Directory.new.rename(franchise, name: "Sakamoto Days 2")

      described_class.perform_now(push.id)

      expect_nothing_sent(push, "The button named \"Sakamoto Days\", and the franchise is called \"Sakamoto Days 2\" now. Nothing was sent.")
    end

    it "writes nothing for a franchise that was merged into another: the request keeps its name" do
      push = request_entry
      spy_on_clients
      Franchises::Directory.new.merge(franchise, into: Franchise.find_by!(name: "Elden Ring"))

      described_class.perform_now(push.id)

      expect(push.reload).to have_attributes(status: "blocked", franchise_id: nil, franchise_name: "Sakamoto Days", detail: "\"Sakamoto Days\" is no longer in the list of franchises: it was merged into another one. Nothing was sent.")
      expect(Shopify::Client).not_to have_received(:new)
      expect(shopify_requests).to be_empty
    end

    it "writes nothing for a request that names no one" do
      push = request_entry
      spy_on_clients
      FranchisePush.where(id: push.id).update_all(requested_by: " ")

      described_class.perform_now(push.id)

      expect(push.reload).to have_attributes(status: "blocked", detail: "The request does not say who asked for it. Nothing was sent.")
      expect(Shopify::Client).not_to have_received(:new)
    end
  end

  # The client is built from the same three answers a second time: were a
  # refusal passed over, it would still be a client that only reads.
  describe "the client it builds" do
    before do
      allow_any_instance_of(described_class).to receive(:refusal).and_return(nil)
      spy_on_clients
    end

    def expect_a_reading_client(push, status: "failed", detail: "The shop did not carry the request out: This client only reads.")
      expect(Shopify::Client).to have_received(:new).with(allow_mutations: false).once
      expect(Shopify::Client).not_to have_received(:new).with(allow_mutations: true)
      expect(shop.mutations).to be_empty
      expect(push.reload.status).to eq(status)
      expect(push.detail).to start_with(detail)
      expect(franchise.reload.shopify_metaobject_id).to be_nil
    end

    it "only reads while the switch is off" do
      push = request_entry

      with_env(released.merge("SHOPIFY_ADMIN_PUSH_ENABLED" => "")) { described_class.perform_now(push.id) }

      expect_a_reading_client(push)
    end

    it "only reads for a person who is no administrator" do
      push = request_entry
      admin.destroy!

      described_class.perform_now(push.id)

      expect_a_reading_client(push)
    end

    it "only reads for another shop than the configured one" do
      push = request_entry(shop: "another-shop.myshopify.com")

      described_class.perform_now(push.id)

      expect_a_reading_client(push)
    end

    # Here the write has a third check of its own: it is given the name the
    # button named, and reads nothing for a franchise called something else.
    it "only reads for a franchise that is no longer the one the button named, and the write stops at the name before any request" do
      push = request_entry
      Franchises::Directory.new.rename(franchise, name: "Sakamoto Days 2")

      described_class.perform_now(push.id)

      expect_a_reading_client(push, status: "blocked", detail: "The button named \"Sakamoto Days\", and the franchise is called \"Sakamoto Days 2\" now. Nothing was sent.")
      expect(shopify_requests).to be_empty
    end
  end

  describe "never retried" do
    it "has no retry of its own, and queues nothing" do
      expect(described_class.rescue_handlers).to be_empty

      described_class.perform_now(request_entry.id)

      expect(ActiveJob::Base.queue_adapter.enqueued_jobs).to be_empty
    end

    it "ends an attempt that broke before the creation as failed: nothing was sent, and nothing is sent when it runs again" do
      push = request_entry
      allow_any_instance_of(Franchises::ShopEntry).to receive(:read_entries).and_raise(RuntimeError, "boom")

      expect { described_class.perform_now(push.id) }.to raise_error(RuntimeError, "boom")

      expect(push.reload).to have_attributes(status: "failed", detail: "The work on this request broke off (RuntimeError). Nothing was sent.", finished_at: be_present)
      expect(shop.mutations).to be_empty
      expect(ActiveJob::Base.queue_adapter.enqueued_jobs).to be_empty
      described_class.perform_now(push.id)
      expect(shop.mutations).to be_empty
    end

    it "ends an attempt that broke after the creation left the process as unknown, and sends nothing again" do
      push = request_entry
      calls = 0
      allow_any_instance_of(Franchises::ShopEntry).to receive(:take).and_wrap_original do |original, *arguments, **keywords|
        (calls += 1) == 1 ? raise(ActiveRecord::StatementInvalid, "connection lost") : original.call(*arguments, **keywords)
      end

      expect { described_class.perform_now(push.id) }.to raise_error(ActiveRecord::StatementInvalid)

      expect(push.reload.status).to eq("unknown")
      expect(push.detail).to eq("The work on this request broke off (ActiveRecord::StatementInvalid). The request to create the entry had been sent, so the app does not know whether the shop created it. " \
                              "Look in Shopify (Content, Metaobjects) whether the entry is there.")
      expect(shop.sent("CreateEntry").size).to eq(1)
      described_class.perform_now(push.id)
      expect(shop.sent("CreateEntry").size).to eq(1)

      # A person asks again: the reading finds the entry, and links it.
      again = request_entry
      described_class.perform_now(again.id)
      expect(again.reload).to have_attributes(status: "linked", shopify_metaobject_id: shop.entries.sole["id"])
      expect(shop.sent("CreateEntry").size).to eq(1)
    end

    it "records a timeout of the creation as unknown without raising, and sends it once" do
      push = request_entry
      shop.on("CreateEntry") { raise Faraday::TimeoutError, "execution expired" }

      expect { described_class.perform_now(push.id) }.not_to raise_error

      expect(push.reload.status).to eq("unknown")
      expect(shop.sent("CreateEntry").size).to eq(1)
      expect(franchise.reload.shopify_metaobject_id).to be_nil
    end
  end

  it "logs the outcome by IDs and status, without a name or an address" do
    logged = []
    allow(EventLog).to receive(:write).and_wrap_original do |original, level, event, context|
      logged << [ event, context ]
      original.call(level, event, context)
    end
    push = request_entry

    described_class.perform_now(push.id)

    expect(logged).to include([ "franchise.entry", { push: push.id, franchise: franchise.id, status: "created" } ])
    expect(logged.to_s).not_to include("anna@example.com")
    expect(logged.to_s).not_to include("Sakamoto")
  end
end
