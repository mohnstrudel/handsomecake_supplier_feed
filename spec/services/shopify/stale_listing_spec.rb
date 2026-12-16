require "rails_helper"

# A run that would create a product reads the supplier's listing again when
# its reading is too old to decide the starting stock (owner, 2026-12-11;
# docs/SHOPIFY.md, "The starting stock"). The listing is the recorded page
# of the Messmer, answered by WebMock through the synchronisation.
RSpec.describe Shopify::Push, "reading a stale listing again" do
  include ShopifyHelpers

  let(:supplier) { create(:fnc_supplier) }
  let(:by) { "owner@example.com" }
  let(:no_seal) { Seal::Client.new(token: nil) }
  let(:reader) { shopify_client }
  let(:writer) { shopify_client(allow_mutations: true) }
  let(:button) { "\"Re-fetch details\" on the listing's page (tab \"Supplier data\")" }

  attr_reader :shop

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
    stub_fnc_robots
    stub_fnc_catalog_pages([ %w[messmer] ])
    stub_fnc_product("messmer")
  end

  # The Messmer as the synchronisation read it and the import prepared it,
  # with the shop's references read; then its reading is made `age` old.
  def prepared_messmer(age: 5.days)
    Synchronization::Runner.new(supplier, mode: "incremental", trigger: "spec").call
    prepared = prepare(listing).prepared
    @shop = WritableShop.new(self)
    Shopify::ReferenceSync.call(client: shopify_client)
    listing.update_columns(last_scraped_at: age.ago)
    WebMock::RequestRegistry.instance.reset!
    shopify_requests.clear
    prepared.reload
  end

  def listing = supplier.products.find_by!(external_id: fnc_id("messmer"))
  def dry_run(prepared, **options) = described_class.new(by: by, client: reader, seal: no_seal, **options).call(prepared)
  def write(prepared, confirms:) = described_class.new(by: by, client: writer, seal: no_seal, write: true).call(prepared, confirms: confirms)
  def page_reads = a_request(:get, fnc_url("messmer"))
  def codes(push) = push.problems.map { |problem| problem["code"] }
  def detail(push, code) = push.problems.detect { |problem| problem["code"] == code }&.dig("detail")
  def reading(push) = push.steps.detect { |entry| entry["name"] == "listings" }
  def starting_stock(push) = push.steps.detect { |entry| entry["name"] == "create_product" }&.dig("variables", "input", "variants")&.map { |variant| variant.dig("inventoryQuantities", 0, "quantity") }

  # The recorded page, as it would be with the supplier stating a number of units.
  def page_stating(units) = fnc_fixture("messmer.html").sub('"stock":null', "\"stock\":#{units}")

  # The recorded page with another edition size: something the preparation reads.
  def page_with_edition_size(size)
    mutated_fnc_html("messmer") { |doc| doc.css("dt").each { |term| term.next_element.content = size.to_s if term.text.strip == "ES:" } }
  end

  it "reads a listing last read five days ago once, through the synchronisation, and is not blocked by stock_undecided" do
    prepared = prepared_messmer
    expect(prepared.state).to eq("ready")

    push = dry_run(prepared)

    expect(codes(push)).not_to include("stock_undecided")
    expect(push).to have_attributes(status: "planned", action: "create")
    expect(starting_stock(push)).to eq([ 2 ])
    expect(page_reads).to have_been_made.once
    expect(listing.last_scraped_at).to be > 1.minute.ago
    expect(SyncRun.where(trigger: "shop_push").sole).to have_attributes(mode: "refresh", status: "succeeded", options: { "product_ids" => [ listing.id ], "detail_limit" => 1 })
  end

  it "decides the starting stock on the new reading: the stock follows the listing" do
    prepared = prepared_messmer
    stub_fnc_product("messmer", body: page_stating(1))

    push = dry_run(prepared)

    expect(starting_stock(push)).to eq([ 1 ])
    expect(listing.stock_quantity).to eq(1)
  end

  it "records which listing it read, by its ID, and logs counts without the page" do
    prepared = prepared_messmer
    allow(EventLog).to receive(:info).and_call_original

    push = dry_run(prepared)

    run = SyncRun.where(trigger: "shop_push").sole
    expect(reading(push)).to eq(
      "name" => "listings", "status" => "ok", "operation" => "supplier: refresh", "variables" => { "listings" => [ listing.id ] },
      "about" => { "listings" => [ { "id" => listing.id, "outcome" => "read", "asked" => true } ], "sync_runs" => [ run.id ] }
    )
    expect(Shopify::PushReport.summary(reading(push))).to eq("1 of 1 read again (listing #{listing.id})")
    expect(EventLog).to have_received(:info).with(
      "shopify.listings_read", prepared_product: prepared.id, listings: 1, asked: 1, read: 1, outcomes: { "read" => 1 }, sync_runs: [ run.id ]
    )
  end

  it "reads it once: a second dry run right after it sends no request" do
    prepared = prepared_messmer
    dry_run(prepared)

    push = dry_run(prepared.reload)

    expect(push).to have_attributes(status: "planned")
    expect(reading(push)).to be_nil
    expect(page_reads).to have_been_made.once
    expect(SyncRun.where(trigger: "shop_push").count).to eq(1)
  end

  it "reads outside a database transaction, before the plan is built" do
    prepared = prepared_messmer
    levels = []
    outside = ActiveRecord::Base.connection.open_transactions # the transaction of the example itself
    supplier_reader = ->(ids) { levels << ActiveRecord::Base.connection.open_transactions && Shopify::Maintenance.read_listings(ids) }

    dry_run(prepared, supplier_reader: supplier_reader)

    expect(levels).to eq([ outside ])
  end

  describe "what it does not read" do
    it "is a listing read within the last 72 hours" do
      prepared = prepared_messmer(age: 71.hours)

      push = dry_run(prepared)

      expect(push).to have_attributes(status: "planned")
      expect(starting_stock(push)).to eq([ 2 ])
      expect(reading(push)).to be_nil
      expect(page_reads).not_to have_been_made
    end

    it "is a closed listing: no stock, and nothing for a reading to decide" do
      prepared = prepared_messmer
      listing.update_columns(availability: "discontinued")

      push = dry_run(prepared)

      expect(detail(push, "stock_undecided")).to eq("Variant \"Regular / 1:6\" gets no starting stock: The listing is closed.")
      expect(page_reads).not_to have_been_made
    end

    it "is one whose last reading failed: that is not repeated by itself, and a person has the button" do
      prepared = prepared_messmer
      listing.update_columns(last_error: { "class" => "Http::StatusError", "message" => "boom" })

      push = dry_run(prepared)

      expect(detail(push, "stock_undecided")).to eq("Variant \"Regular / 1:6\" gets no starting stock: The last reading of the listing failed. #{button} reads it again.")
      expect(page_reads).not_to have_been_made
    end

    it "is the listing of a product the shop has: only a maintenance run writes its stock" do
      prepared = prepared_messmer
      prepared.create_shop_product!(shopify_product_id: ShopifyHelpers::SHOP_PRODUCT_ID, origin: "existing", basis: "title", linked_by: by)

      push = dry_run(prepared.reload)

      expect(push.action).to eq("complete")
      expect(codes(push)).not_to include("stock_undecided")
      expect(page_reads).not_to have_been_made
    end

    it "is the listing of a product that cannot be planned at all: held, or not ready" do
      prepared = prepared_messmer
      Imports::Decisions.new(prepared, by: by).pause("Waiting for the owner.")

      expect(codes(dry_run(prepared.reload))).to include("on_hold")

      Imports::Decisions.new(prepared, by: by).release
      Imports::Decisions.new(prepared.reload, by: by).flag("A second look at the photos.")

      expect(codes(dry_run(prepared.reload))).to include("not_ready")
      expect(page_reads).not_to have_been_made
      expect(detail(ShopPush.order(:id).last, "stock_undecided")).to end_with("A push reads it again before it creates the product.")
    end

    it "is a listing whose supplier is switched off" do
      prepared = prepared_messmer
      supplier.update!(active: false)

      push = dry_run(prepared)

      expect(detail(push, "stock_undecided")).to end_with("It is not read again: its supplier is switched off.")
      expect(reading(push)).to include("status" => "skipped", "about" => include("listings" => [ { "id" => listing.id, "outcome" => "supplier_inactive", "asked" => false } ]))
      expect(page_reads).not_to have_been_made
      expect(SyncRun.where(trigger: "shop_push")).to be_empty
    end
  end

  it "still reads where something else stands in the way: a person sees every problem at once" do
    prepared = prepared_messmer
    prepared.variants.sole.update_columns(sku: nil)

    push = dry_run(prepared)

    expect(codes(push)).to include("sku_missing")
    expect(codes(push)).not_to include("stock_undecided")
    expect(page_reads).to have_been_made.once
  end

  describe "a listing it could not read" do
    it "is one another synchronisation of the supplier holds the lock of: no waiting, no retry" do
      prepared = prepared_messmer
      allow(Synchronization::Lock).to receive(:with_supplier_lock).and_yield(false)

      push = dry_run(prepared)

      expect(push).to have_attributes(status: "blocked")
      expect(detail(push, "stock_undecided")).to eq(
        "Variant \"Regular / 1:6\" gets no starting stock: The listing was last read on #{listing.last_scraped_at.utc.iso8601}. It could not be read again just now: " \
        "another synchronisation of the supplier is running. Read the shop again in a few minutes, or use #{button}."
      )
      expect(page_reads).not_to have_been_made
      expect(SyncRun.where(trigger: "shop_push").pluck(:status)).to eq(%w[skipped])
      expect(Synchronization::Lock).to have_received(:with_supplier_lock).once
    end

    it "is one the supplier refused: reported, not worked around, and not asked for again by the next dry run" do
      prepared = prepared_messmer
      stub_request(:get, fnc_url("messmer")).to_return(status: 403, body: "Forbidden")

      push = dry_run(prepared)

      expect(detail(push, "stock_undecided")).to end_with(
        "The supplier refused the reading just now (HTTP 403). A refusal is not worked around: no push asks the supplier again until a synchronisation goes through; " \
        "then #{button} reads it."
      )
      expect(SyncRun.where(trigger: "shop_push").sole).to have_attributes(status: "blocked")
      expect(page_reads).to have_been_made.once

      again = dry_run(prepared.reload)

      expect(detail(again, "stock_undecided")).to match(/It is not read again now: the supplier refused the last synchronisation \(HTTP 403, .+\)\. No push asks it again until a synchronisation goes through/)
      expect(page_reads).to have_been_made.once
      expect(SyncRun.where(trigger: "shop_push").count).to eq(1)
    end

    it "is read again once a synchronisation of the supplier went through after the refusal" do
      prepared = prepared_messmer
      supplier.sync_runs.create!(mode: "incremental", trigger: "scheduler", status: "blocked", started_at: Time.current, finished_at: Time.current,
                                 error_summary: [ { "scope" => "catalog", "type" => "Http::BlockedError", "status" => 403, "message" => "refused" } ])

      expect(codes(dry_run(prepared))).to include("stock_undecided")
      expect(page_reads).not_to have_been_made

      supplier.sync_runs.create!(mode: "incremental", trigger: "scheduler", status: "succeeded", started_at: Time.current, finished_at: Time.current)

      expect(codes(dry_run(prepared.reload))).not_to include("stock_undecided")
      expect(page_reads).to have_been_made.once
    end

    it "is one the supplier answered \"not found\": one answer is no proof, the listing stays, and it is not asked for again" do
      prepared = prepared_messmer
      stub_request(:get, fnc_url("messmer")).to_return(status: 404, body: "Not found")

      push = dry_run(prepared)

      expect(detail(push, "stock_undecided")).to eq(
        "Variant \"Regular / 1:6\" gets no starting stock: The last reading of the listing failed. Read again just now, the supplier answered \"not found\": " \
        "1 of the 3 such answers in a row after which a listing counts as gone. #{button} reads it again."
      )
      expect(listing).to have_attributes(delisted_at: nil, consecutive_not_found: 1)

      dry_run(prepared.reload)

      expect(page_reads).to have_been_made.once
    end

    it "is one whose reading failed" do
      prepared = prepared_messmer
      stub_request(:get, fnc_url("messmer")).to_return(status: 200, body: "<html><body><p>Down for maintenance.</p></body></html>", headers: { "Content-Type" => "text/html" })

      push = dry_run(prepared)

      expect(detail(push, "stock_undecided")).to match(/The last reading of the listing failed\. Reading it again just now failed \(Suppliers::\S+\)\. #{Regexp.escape(button)} reads it again\.\z/)
      expect(page_reads).to have_been_made.once
    end

    it "is one whose reading broke off" do
      prepared = prepared_messmer

      push = dry_run(prepared, supplier_reader: ->(_ids) { raise ActiveRecord::ConnectionTimeoutError, "no connection" })

      expect(detail(push, "stock_undecided")).to end_with("Reading it again broke off (ActiveRecord::ConnectionTimeoutError). #{button} reads it again.")
      expect(push).to have_attributes(status: "blocked")
    end
  end

  describe "a listing that changed" do
    it "stops the run where the preparation is due again: it prepares nothing, asks no model and creates nothing" do
      prepared = prepared_messmer
      steps = prepared.steps.pluck(:name, :status, :input_fingerprint, :updated_at)
      asked = openai_requests.size
      stub_fnc_product("messmer", body: page_with_edition_size(50))

      push = dry_run(prepared)

      expect(push).to have_attributes(status: "blocked", action: "create")
      expect(detail(push, "preparation_due")).to match(
        /\AThe supplier's listing was read again for the starting stock, and the preparation is due again \(step "\w+"\): what would be created may no longer be what the listing says\. Prepare the product again \("Prepare again"\), then read the shop again\.\z/
      )
      expect(starting_stock(push)).to be_nil
      expect(listing.edition_size).to eq(50)
      expect(prepared.steps.reload.pluck(:name, :status, :input_fingerprint, :updated_at)).to eq(steps)
      expect(openai_requests.size).to eq(asked)
    end

    it "does not stop a run whose reading changed nothing the preparation reads" do
      prepared = prepared_messmer
      stub_fnc_product("messmer", body: page_stating(1))

      expect(codes(dry_run(prepared))).not_to include("preparation_due")
    end

    # The image order is optional (owner, 2026-12-16, decision 4 of #80): without it the shop gets the supplier's order.
    it "does not stop a run for the image order, which may be due again: the product is ready without it" do
      prepared = prepared_messmer
      prepared.steps.find_by!(name: "image_order").update!(status: "blocked", blocked_reason: "ai_budget", input_fingerprint: nil)
      Imports::State.refresh!(prepared)
      expect(prepared.reload.state).to eq("ready")
      expect(Imports::Pipeline.new(prepared).due_step).to eq("image_order")
      stub_fnc_product("messmer", body: page_stating(1))

      push = dry_run(prepared)

      expect(codes(push)).not_to include("preparation_due")
      expect(push).to have_attributes(status: "planned", action: "create")
      expect(page_reads).to have_been_made.once
    end
  end

  describe "a write" do
    it "rests on the reading of the dry run it confirms: it reads nothing again" do
      prepared = prepared_messmer
      preview = dry_run(prepared)

      push = write(prepared.reload, confirms: preview)

      expect(push).to have_attributes(dry_run: false, action: "create")
      expect(reading(push)).to be_nil
      expect(shop.sent("CreateProduct").sole.dig("input", "variants", 0, "inventoryQuantities", 0, "quantity")).to eq(2)
      expect(page_reads).to have_been_made.once
    end

    it "reads a listing that went stale after the dry run, and writes while the plan is the dry run's" do
      prepared = prepared_messmer(age: 71.hours)
      preview = dry_run(prepared)
      listing.update_columns(last_scraped_at: 73.hours.ago)

      push = write(prepared.reload, confirms: preview)

      expect(reading(push)).to include("status" => "ok")
      expect(shop.sent("CreateProduct").sole.dig("input", "variants", 0, "inventoryQuantities", 0, "quantity")).to eq(2)
      expect(page_reads).to have_been_made.once
    end

    it "is not offered once the listing went stale after the dry run: the plan from the database is no longer the dry run's" do
      prepared = prepared_messmer(age: 71.hours)
      preview = dry_run(prepared)
      expect(reading(preview)).to be_nil
      expect(Shopify::Preview.refusal_with_plan(preview, prepared.reload)).to be_nil

      listing.update_columns(last_scraped_at: 73.hours.ago)

      expect(Shopify::Preview.refusal_with_plan(preview, prepared.reload)).to eq(Shopify::Preview::CHANGED)
      expect(page_reads).not_to have_been_made
    end

    it "is refused with preview_outdated, and writes nothing, where the new reading changes the plan" do
      prepared = prepared_messmer(age: 71.hours)
      preview = dry_run(prepared)
      listing.update_columns(last_scraped_at: 73.hours.ago)
      stub_fnc_product("messmer", body: page_stating(1))

      push = write(prepared.reload, confirms: preview)

      expect(push).to have_attributes(dry_run: false, status: "blocked")
      expect(detail(push, "preview_outdated")).to eq(Shopify::Preview::CHANGED)
      expect(page_reads).to have_been_made.once
      expect(shop.mutations).to be_empty
      expect(prepared.reload.shop_product).to be_nil
    end
  end
end
