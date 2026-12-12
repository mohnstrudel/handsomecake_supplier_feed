require "rails_helper"

# A run reads the shop's references again where they are too old for a
# plan, or were never read, and plans after it (owner, 2026-12-11;
# docs/SHOPIFY.md, "The shop's references"). The shop is the stand-in of the
# specs: WritableShop answers the queries of a reading as the shop would.
RSpec.describe Shopify::Push, "reading the shop's references again" do
  include ShopifyHelpers

  let(:supplier) { create(:fnc_supplier) }
  let(:attributes) do
    {
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6", edition_size: 199,
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", variants: [ { full_price: BigDecimal("609.00") } ]
    }
  end
  let(:by) { "owner@example.com" }
  let(:sku) { "dragon-studio-messmer" }
  let(:no_seal) { Seal::Client.new(token: nil) }
  let(:reader) { shopify_client }
  let(:writer) { shopify_client(allow_mutations: true) }
  let(:again) { "Nothing stored was changed, and nothing is retried: the next push reads them, or bin/rails shopify:references." }
  let(:refusal) { { status: 401, body: "{}", headers: ShopifyHelpers::JSON_HEADERS } }

  attr_reader :shop

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  # A ready product and the stand-in shop, whose references were read `age`
  # ago (nil: never).
  def prepared_for(age: 30.hours)
    prepared = prepare(supplier_listing(**attributes)).prepared
    @shop = WritableShop.new(self)
    if age
      Shopify::ReferenceSync.call(client: shopify_client)
      age!(age)
    end
    shopify_requests.clear
    prepared.reload
  end

  def age!(age) = ShopReference.update_all(read_at: age.ago)
  def read_at = ShopReference.minimum(:read_at).utc.iso8601
  def rows = ShopReference.order(:id).pluck(:shop_id, :name, :read_at)
  def dry_run(prepared, client: reader, **options) = described_class.new(by: by, client: client, seal: no_seal, **options).call(prepared)
  def write(prepared, **options) = described_class.new(by: by, client: writer, seal: no_seal, write: true, **options).call(prepared)
  def codes(push) = push.problems.map { |problem| problem["code"] }
  def detail(push, code) = push.problems.detect { |problem| problem["code"] == code }&.dig("detail")
  def steps(push) = push.steps.map { |entry| entry.values_at("name", "status") }
  def reading(push) = push.steps.detect { |entry| entry["name"] == Shopify::ReferenceReading::STEP }
  # A reading asks for the locations once.
  def readings = shopify_operations.count("ReferenceLocations")
  def reference_requests = shopify_requests.select { |body| Shopify::Document.name(body["query"]).start_with?("Reference") }
  def kinds_sent(requests = shopify_requests) = requests.flat_map { |body| Shopify::Document.operations(body["query"]) }.uniq

  # The shop answers every query as it would, but those of a reading of its
  # references, where the block gives an answer.
  def answer_references_with(&answer)
    allow(shop).to receive(:answer).and_wrap_original do |original, body|
      name = Shopify::Document.name(body["query"])
      (answer.call(name) if name.start_with?("Reference")) || original.call(body)
    end
  end

  # A product the shop already has, linked by a person.
  def linked(prepared)
    product = shop_product(metafields: [ { "key" => "franchise", "type" => "metaobject_reference", "value" => "gid://shopify/Metaobject/101" } ])
    shop.products[product["id"]] = product
    Imports::Decisions.new(prepared, by: by).link_shop_product(product["id"], basis: "title")
    product
  end

  it "reads references read 30 hours ago once, with queries only, and is not blocked by references_outdated" do
    prepared = prepared_for(age: 30.hours)

    push = dry_run(prepared)

    expect(codes(push)).not_to include("references_outdated")
    expect(push).to have_attributes(status: "planned", action: "create")
    expect(readings).to eq(1)
    expect(ShopReference.minimum(:read_at)).to be > 1.minute.ago
    expect(kinds_sent).to eq(%w[query])
    expect(shop.mutations).to be_empty
  end

  it "reads references that were never read, and plans with them" do
    prepared = prepared_for(age: nil)

    push = dry_run(prepared)

    expect(codes(push)).not_to include("references_missing")
    expect(push).to have_attributes(status: "planned", action: "create")
    expect(reading(push)["about"]).to include("outcome" => "read")
    expect(reading(push)["about"]).not_to have_key("before")
    expect(readings).to eq(1)
    expect(ShopReference.count).to eq(34)
    expect(kinds_sent).to eq(%w[query])
  end

  it "reads none in a second dry run right after the first" do
    prepared = prepared_for(age: 30.hours)
    dry_run(prepared)
    shopify_requests.clear

    second = dry_run(prepared)

    expect(second).to have_attributes(status: "planned", action: "create")
    expect(reading(second)).to be_nil
    expect(readings).to eq(0)
  end

  # References stored before #58 have no row of Shopify's standard category.
  # They are read again once, however young they are, and not again after.
  describe "a reading from before the standard category was looked for" do
    def from_before(prepared)
      ShopReference.where(kind: "taxonomy_category").delete_all
      prepared
    end

    it "is read again by the next push, once, and the plan has the category" do
      prepared = from_before(prepared_for(age: 1.hour))

      push = dry_run(prepared)

      expect(steps(push).first).to eq(%w[references ok])
      expect(push).to have_attributes(status: "planned", action: "create")
      expect(push.steps.detect { |entry| entry["name"] == "create_product" }.dig("variables", "input", "category")).to eq("gid://shopify/TaxonomyCategory/ae-2-2")
      expect(readings).to eq(1)
      expect(kinds_sent).to eq(%w[query])

      shopify_requests.clear
      expect(reading(dry_run(prepared))).to be_nil
      expect(readings).to eq(0)
    end

    it "blocks the run where it cannot be read again, and says what became of the reading" do
      prepared = from_before(prepared_for(age: 1.hour))
      answer_references_with { refusal }

      push = dry_run(prepared)

      expect(push.status).to eq("blocked")
      expect(detail(push, "references_outdated")).to eq(
        "The shop's references were read at #{read_at}, before a reading looked for Shopify's standard category. " \
        "Reading them just now failed: Shopify rejected the access token (HTTP 401) (Shopify::AuthenticationError). #{again}"
      )
      expect(steps(push)).to eq([ %w[references skipped] ])
      expect(ShopReference.where(kind: "taxonomy_category")).to be_empty
    end

    it "is not a reading that looked and found nothing: that one is not read again by every push" do
      prepared = prepared_for(age: 1.hour)
      ShopReference.where(kind: "taxonomy_category").update_all(
        shop_id: "taxonomy_category/#{Shopify::ProductPlan::STANDARD_CATEGORY}", data: { "search" => "Collectibles", "found" => 0, "ids" => [] }
      )

      push = dry_run(prepared)

      expect(reading(push)).to be_nil
      expect(readings).to eq(0)
      expect(codes(push)).to include("product_category_missing")
      expect(Shopify::ReferenceReading.due?(now: Time.current)).to be(false)
    end
  end

  it "reads outside a database transaction, before the plan asks the shop anything" do
    prepared = prepared_for
    levels = []
    outside = ActiveRecord::Base.connection.open_transactions # the transaction of the example itself
    allow(Shopify::ReferenceSync).to receive(:call).and_wrap_original do |original, **options|
      levels << ActiveRecord::Base.connection.open_transactions
      original.call(**options)
    end

    dry_run(prepared)

    expect(levels).to eq([ outside ])
    expect(shopify_operations.index("ExistingVariants")).to be > shopify_operations.rindex("ReferenceSellingPlanGroups")
  end

  # The reading may confirm the product's franchise and look at the product
  # again, under the lock the push holds: the push loads it afterwards, and
  # what follows (the supplier's listing, the plan) sees it ready.
  it "builds the plan from what the reading left: a franchise it confirms lets the product go on" do
    prepared = prepared_for(age: 30.hours)
    # A proposal of the model, which the shop has taken in since the last reading.
    prepared.franchise.update!(status: "proposed", shopify_metaobject_id: nil)
    Imports::State.refresh!(prepared)
    expect(prepared.reload.open_review_reasons.map { |reason| reason["code"] }).to eq(%w[franchise_unconfirmed])
    prepared.supplier_product.update_columns(last_scraped_at: 4.days.ago)
    read = []
    supplier_reader = lambda do |ids|
      read << ids
      Product.where(id: ids).update_all(last_scraped_at: Time.current, last_attempted_at: Time.current)
      []
    end

    push = dry_run(prepared, supplier_reader: supplier_reader)

    expect(push).to have_attributes(status: "planned", action: "create")
    expect(steps(push).first(2)).to eq([ %w[references ok], %w[listings ok] ])
    expect(reading(push)["about"]).to include("franchises" => { "linked" => 1, "created" => 0 }, "products_refreshed" => 1)
    expect(read).to eq([ [ prepared.supplier_product.id ] ])
    expect(prepared.reload).to have_attributes(state: "ready")
    expect(prepared.franchise).to have_attributes(status: "confirmed", shopify_metaobject_id: "gid://shopify/Metaobject/101")
  end

  it "stores the reading with the run's clock, by which the plan judges its age" do
    prepared = prepared_for(age: 30.hours)
    # The listing was read a day ago: three hours on it is still fresh, and the supplier is not asked.
    at = 3.hours.from_now.change(usec: 0)

    push = dry_run(prepared, now: -> { at })

    expect(push).to have_attributes(status: "planned")
    expect(ShopReference.minimum(:read_at)).to eq(at)
  end

  # Shopify::Preview compares the digest of the plan a write would send
  # with its dry run's: the time of a reading is not part of it.
  it "leaves the plan's digest as it was where the shop is as it was: a write is not refused for a reading's time" do
    prepared = prepared_for(age: 30.hours)
    before = Shopify::ProductPlan.call(prepared)

    expect(Shopify::ReferenceReading.new(client: reader).call).to be_read
    after = Shopify::ProductPlan.call(prepared.reload)

    expect(before.blockers.map(&:code)).to eq(%w[references_outdated])
    expect(after.blockers).to be_empty
    expect(after.references_read_at).to be > before.references_read_at
    expect(after.digest).to eq(before.digest)
  end

  # What a plan built without a push says (bin/rails shopify:plan, the
  # confirmation page's check): no task for what a push does itself.
  it "says in a plan built without a push that a push reads them, and names no task" do
    prepared = prepared_for(age: 30.hours)
    outdated_at = read_at
    outdated = Shopify::ProductPlan.call(prepared).problems.detect { |problem| problem.code == "references_outdated" }
    ShopReference.delete_all
    missing = Shopify::ProductPlan.call(prepared).problems.detect { |problem| problem.code == "references_missing" }

    expect(outdated.detail).to eq("The shop's references were read at #{outdated_at}, more than 24 hours ago: a push reads them again before it builds its plan.")
    expect(missing.detail).to eq("No reading of the shop's references is stored: a push reads them before it builds its plan.")
    expect(readings).to eq(0)
  end

  it "records the reading: a step with counts by kind and the reading's time, a line of the report and a log line, without a name of the shop's" do
    prepared = prepared_for(age: 30.hours)
    before = read_at
    allow(EventLog).to receive(:info).and_call_original

    push = dry_run(prepared)

    counts = ShopReference.all.map { |row| row.reference_type ? "#{row.kind}: #{row.reference_type}" : row.kind }.tally
    expect(counts).to include("location" => 1, "entry: franchise" => 3)
    expect(push.steps.first).to eq(
      "name" => "references", "status" => "ok", "operation" => "shop: references",
      "about" => { "outcome" => "read", "read_at" => read_at, "before" => before, "counts" => counts, "franchises" => { "linked" => 0, "created" => 0 }, "products_refreshed" => 0 }
    )
    expect(JSON.generate(push.reload.steps.first)).not_to include("Main Warehouse", "Elden Ring", "Online Store", "Dragon Studio", "gid://")
    expect(Shopify::PushReport.text(push, prepared)).to include(
      "ok       references      shop: references: read again at #{read_at}, 34 rows " \
      "(entry 15, locale 4, location 1, metafield_definition 10, publication 2, selling_plan_group 1, taxonomy_category 1); the reading before: #{before}"
    )
    expect(EventLog).to have_received(:info).with(
      "shopify.references_read", prepared_product: prepared.id, outcome: "read", rows: 34, counts: counts, franchises_linked: 0, products_refreshed: 0, error: nil
    )
  end

  # Every path of Push#run reads them first where they are due.
  describe "every kind of run" do
    it "is a write that creates the product: the reading sends queries, the push its mutations" do
      prepared = prepared_for(age: 30.hours)

      push = write(prepared)

      expect(push).to have_attributes(dry_run: false, action: "create", status: "incomplete")
      expect(steps(push).first).to eq(%w[references ok])
      expect(shop.mutations.map(&:first).first).to eq("CreateProduct")
      expect(kinds_sent(reference_requests)).to eq(%w[query])
      expect(readings).to eq(1)
    end

    it "is a push that completes a product the shop has" do
      prepared = prepared_for(age: 2.hours)
      linked(prepared)
      age!(30.hours)

      push = dry_run(prepared)

      expect(push).to have_attributes(status: "planned", action: "complete", shopify_product_id: ShopifyHelpers::SHOP_PRODUCT_ID)
      expect(steps(push).first).to eq(%w[references ok])
      expect(codes(push)).not_to include("references_outdated")
      expect(readings).to eq(1)
    end

    it "is an activation, as a dry run and as the write; one that finds the product active already is not called activated" do
      prepared = prepared_for(age: 2.hours)
      write(prepared)
      id = shop.product["id"]
      shop.join_group(id, { "id" => "gid://shopify/SellingPlanGroup/77160218953", "name" => "Partial Payments" })
      shop.mutations.clear
      age!(30.hours)

      preview = dry_run(prepared, activate: true)
      expect(preview).to have_attributes(status: "planned", action: "activate")
      expect(steps(preview)).to eq([ %w[references ok], %w[activate planned] ])

      age!(30.hours)
      push = write(prepared, activate: true)
      expect(push).to have_attributes(status: "done", action: "activate")
      expect(steps(push)).to eq([ %w[references ok], %w[activate ok] ])
      expect(shop.mutations).to eq([ [ "UpdateProduct", { "product" => { "id" => id, "status" => "ACTIVE" } } ] ])
      expect(Shopify::PushReport.verdict(push)).to eq(Shopify::PushReport::ACTIVATED)

      age!(30.hours)
      active = write(prepared, activate: true)
      expect(active).to have_attributes(status: "done", action: "activate")
      expect(steps(active)).to eq([ %w[references ok] ])
      expect(Shopify::PushReport.verdict(active)).to eq(Shopify::PushReport::WAS_ACTIVE)
      expect(shop.mutations.size).to eq(1)
    end

    it "is a maintenance run, as a dry run and as the write that confirms it" do
      prepared = prepared_for(age: 2.hours)
      write(prepared)
      shop.sell(sku, 2)
      prepared.supplier_product.update_columns(last_scraped_at: Time.current)
      shop.mutations.clear
      age!(30.hours)

      preview = dry_run(prepared, maintain: true)
      expect(preview).to have_attributes(status: "planned", action: "maintain")
      expect(steps(preview)).to eq([ %w[references ok], %w[stock planned] ])

      age!(30.hours)
      push = described_class.new(by: by, client: writer, seal: no_seal, write: true, maintain: true).call(prepared, confirms: preview)
      expect(push).to have_attributes(status: "done", action: "maintain")
      expect(steps(push)).to eq([ %w[references ok], %w[stock ok] ])
      expect(shop.mutations.map(&:first)).to eq(%w[SetStock])
      expect(shop.stock_of(sku)).to eq(2)
    end

    it "is a maintenance run that finds nothing to do: the reading is no step to take" do
      prepared = prepared_for(age: 2.hours)
      write(prepared)
      age!(30.hours)

      push = dry_run(prepared, maintain: true)

      expect(push).to have_attributes(status: "planned", action: "maintain")
      expect(steps(push)).to eq([ %w[references ok] ])
      expect(Shopify::PushReport.verdict(push)).to eq(Shopify::PushReport::NOTHING_TO_MAINTAIN)
    end

    it "is not a write whose dry run no longer holds: that one reads nothing" do
      prepared = prepared_for(age: 2.hours)
      preview = dry_run(prepared)
      ShopPush.where(id: preview.id).update_all(created_at: 31.minutes.ago)
      age!(30.hours)
      shopify_requests.clear

      push = described_class.new(by: by, client: writer, seal: no_seal, write: true).call(prepared, confirms: preview.reload)

      expect(push).to have_attributes(status: "blocked")
      expect(codes(push)).to eq(%w[preview_outdated])
      expect(shopify_requests).to be_empty
    end
  end

  describe "a reading that does not go through" do
    {
      "a refusal (HTTP 401)" => [ ->(_) { { status: 401, body: "{}", headers: ShopifyHelpers::JSON_HEADERS } }, "Shopify rejected the access token (HTTP 401) (Shopify::AuthenticationError)", 1 ],
      "a refusal (HTTP 403)" => [ ->(_) { { status: 403, body: "{}", headers: ShopifyHelpers::JSON_HEADERS } }, "Shopify rejected the access token (HTTP 403) (Shopify::AuthenticationError)", 1 ],
      "a scope the app lacks" => [
        ->(spec) { spec.shopify_denied("metafieldDefinitions", "read_products") },
        "Access denied for metafieldDefinitions field. Required access: `read_products` access scope (Shopify::AccessDeniedError)", 1
      ],
      "a throttle past what the client waits" => [ ->(spec) { spec.shopify_throttled }, "Shopify still throttles the request after 6 waits (Shopify::ThrottledError)", 7 ],
      "an error of the shop" => [
        ->(spec) { spec.shopify_failure({ "message" => "Internal error. Looks like something went wrong on our end." }) },
        "Internal error. Looks like something went wrong on our end (Shopify::GraphqlError)", 1
      ],
      "an answer that is not a JSON object" => [
        ->(_) { { status: 200, body: "[]", headers: ShopifyHelpers::JSON_HEADERS } }, "Shopify answered with something that is not a JSON object (Shopify::RequestError)", 1
      ]
    }.each do |what, (answer, why, requests)|
      it "leaves the stored rows as they were on #{what}, retries nothing, and blocks the plan with the reason" do
        prepared = prepared_for(age: 30.hours)
        stored = rows
        outdated = read_at
        answer_references_with { answer.call(self) }

        push = dry_run(prepared)

        expect(push).to have_attributes(status: "blocked", action: "create")
        expect(rows).to eq(stored)
        expect(detail(push, "references_outdated")).to eq("The shop's references were read at #{outdated}, more than 24 hours ago. Reading them just now failed: #{why}. #{again}")
        expect(reading(push)).to include("status" => "skipped", "errors" => [ { "message" => "Reading them just now failed: #{why}. #{again}" } ])
        expect(reading(push)["about"]).to include("outcome" => "failed", "before" => outdated)
        # One reading, as far as the client went, and nothing else asked of the shop.
        expect(shopify_operations).to eq([ "ReferenceMetafieldDefinitions" ] * requests)
      end
    end

    it "leaves the stored rows as they were where a list does not end" do
      stub_const("Shopify::References::PAGE_LIMIT", 2)
      prepared = prepared_for(age: 30.hours)
      stored = rows
      answer_references_with { |name| shopify_ok({ "metaobjects" => page([], more: true, cursor: "next") }) if name == "ReferenceMetaobjects" }

      push = dry_run(prepared)

      expect(push).to have_attributes(status: "blocked")
      expect(rows).to eq(stored)
      expect(detail(push, "references_outdated")).to end_with("Reading them just now failed: The shop's list metaobjects did not end after 2 pages (Shopify::Error). #{again}")
      expect(shopify_operations).to eq(%w[ReferenceMetafieldDefinitions ReferenceMetaobjectDefinitions ReferenceMetaobjects ReferenceMetaobjects])
    end

    it "says references_missing where none were ever read" do
      prepared = prepared_for(age: nil)
      answer_references_with { refusal }

      push = dry_run(prepared)

      expect(push).to have_attributes(status: "blocked")
      expect(detail(push, "references_missing")).to eq(
        "No reading of the shop's references is stored. Reading them just now failed: Shopify rejected the access token (HTTP 401) (Shopify::AuthenticationError). #{again}"
      )
      expect(ShopReference.count).to eq(0)
    end

    # A shop that answers every list empty: the reading goes through and
    # replaces the rows with none of the shop's (References.refresh!, as the
    # task does). Shopify's taxonomy is Shopify's, and answers as always:
    # its row alone is no reading of the shop.
    it "says references_missing where the reading went through and found none" do
      prepared = prepared_for(age: 30.hours)
      empty = {
        "ReferenceLocations" => { "locations" => { "nodes" => [] } }, "ReferencePublications" => { "publications" => { "nodes" => [] } },
        "ReferenceLocales" => { "shopLocales" => [] }, "ReferenceMetafieldDefinitions" => { "metafieldDefinitions" => page([]) },
        "ReferenceMetaobjectDefinitions" => { "metaobjectDefinitions" => page([]) }, "ReferenceSellingPlanGroups" => { "sellingPlanGroups" => { "nodes" => [] } }
      }
      answer_references_with { |name| shopify_ok(empty.fetch(name)) unless name == "ReferenceStandardCategory" }

      push = dry_run(prepared)

      expect(push).to have_attributes(status: "blocked")
      expect(steps(push)).to eq([ %w[references ok] ])
      expect(detail(push, "references_missing")).to eq("No reading of the shop's references is stored. #{Shopify::ReferenceReading::FOUND_NONE}")
      expect(ShopReference.pluck(:kind)).to eq(%w[taxonomy_category])
    end

    it "writes nothing in a write" do
      prepared = prepared_for(age: 30.hours)
      answer_references_with { refusal }

      push = write(prepared)

      expect(push).to have_attributes(dry_run: false, status: "blocked", action: "create")
      expect(steps(push)).to eq([ %w[references skipped] ])
      expect(shop.mutations).to be_empty
      expect(prepared.reload.shop_product).to be_nil
      expect(shopify_operations).to eq(%w[ReferenceMetafieldDefinitions])
    end

    it "lowers nothing in a maintenance run, which would lower the stock with a plan that is blocked otherwise" do
      prepared = prepared_for(age: 2.hours)
      write(prepared)
      prepared.supplier_product.update_columns(availability: "out_of_stock", last_scraped_at: Time.current)
      shop.mutations.clear
      age!(30.hours)
      answer_references_with { refusal }

      push = write(prepared, maintain: true)

      expect(push).to have_attributes(action: "maintain", status: "blocked")
      expect(steps(push)).to eq([ %w[references skipped] ])
      expect(codes(push)).to include("references_outdated")
      expect(shop.mutations).to be_empty
      expect(shop.stock_of(sku)).to eq(2)
    end

    it "says nothing secret where the shop refuses the token: the message is cleaned of the client secret" do
      prepared = prepared_for(age: 30.hours)
      stub_shopify_token({ status: 401, headers: ShopifyHelpers::JSON_HEADERS, body: JSON.generate(
        { "error" => "invalid_client", "error_description" => "Secret #{ShopifyHelpers::CLIENT_SECRET} is not valid." }
      ) })
      logged = []
      %i[info warn error].each { |level| allow(EventLog).to receive(level) { |event, **context| logged << [ event, context ] } }

      push = dry_run(prepared, client: shopify_client(token: issued_token))

      expect(push).to have_attributes(status: "blocked")
      expect(detail(push, "references_outdated")).to include("Reading them just now failed: Shopify issued no access token (HTTP 401): invalid_client: Secret [secret] is not valid")
      expect(JSON.generate([ push.steps, push.problems, logged ])).not_to include(ShopifyHelpers::CLIENT_SECRET)
      expect(logged).to include([ "shopify.references_read", a_hash_including(outcome: "failed", error: "Shopify::AuthenticationError") ])
      expect(shopify_requests).to be_empty
    end
  end

  describe "without Shopify's credentials" do
    let(:unconfigured) { Shopify::Client.new(domain: nil) }

    it "says that they cannot be read, and sends nothing" do
      prepared = prepared_for(age: 30.hours)
      outdated = read_at

      push = dry_run(prepared, client: unconfigured)

      expect(push).to have_attributes(status: "blocked", action: "create")
      expect(detail(push, "references_outdated")).to eq(
        "The shop's references were read at #{outdated}, more than 24 hours ago. They cannot be read: Shopify is not configured (SHOPIFY_SHOP_DOMAIN and the app's credentials)."
      )
      expect(reading(push)).to include("status" => "skipped", "about" => a_hash_including("outcome" => "not_configured", "error" => "Shopify::NotConfiguredError"))
      expect(shopify_requests).to be_empty
    end

    it "is as before where the references are fresh: the shop could not be asked" do
      prepared = prepared_for(age: 1.hour)

      push = dry_run(prepared, client: unconfigured)

      expect(push).to have_attributes(status: "blocked")
      expect(push.steps).to eq([ { "name" => "shop", "status" => "failed", "errors" => [ { "message" => "Shopify is not configured: set SHOPIFY_SHOP_DOMAIN and the app's credentials." } ] } ])
      expect(shopify_requests).to be_empty
    end
  end

  # Two runs that find the references too old at the same moment both read
  # them. References.refresh! replaces the rows in one transaction: the
  # second waits for the first on the rows both write, and where both insert
  # a row the second meets the unique index and is rolled back whole.
  describe "two readings at once" do
    it "never leaves half a reading: a reading that breaks off is rolled back whole" do
      prepared = prepared_for(age: 30.hours)
      stored = rows
      found = 0
      allow(ShopReference).to receive(:find_or_initialize_by).and_wrap_original do |original, *arguments, **options|
        raise ActiveRecord::RecordNotUnique, "duplicate key value violates unique constraint" if (found += 1) == 20

        original.call(*arguments, **options)
      end

      push = dry_run(prepared)

      expect(found).to eq(20)
      expect(rows).to eq(stored)
      expect(push).to have_attributes(status: "blocked")
      expect(detail(push, "references_outdated")).to end_with("Reading them just now broke off (ActiveRecord::RecordNotUnique). #{again}")
      expect(push.problems.to_s).not_to include("duplicate key")
    end

    it "goes on with the reading the other run stored where its own broke off against it" do
      prepared = prepared_for(age: 30.hours)
      # The other run's reading is stored first; this one's meets its rows.
      allow(Shopify::References).to receive(:refresh!).and_wrap_original do |original, **options|
        original.call(**options)
        raise ActiveRecord::RecordNotUnique, "duplicate key value violates unique constraint"
      end

      push = dry_run(prepared)

      expect(push).to have_attributes(status: "planned", action: "create")
      expect(reading(push)).to include(
        "status" => "skipped", "errors" => [ { "message" => "Reading them just now broke off (ActiveRecord::RecordNotUnique). The references stored now were read at #{read_at}: the plan rests on them." } ]
      )
    end
  end
end
