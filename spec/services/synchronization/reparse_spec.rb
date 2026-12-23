require "rails_helper"

# "Re-run parser" (ProductSync#reparse) parses the page the last reading
# stored again, and no request reaches the supplier. It is not a reading:
# it writes what the parser says about that page, and nothing that says
# when or how the supplier was last read.
RSpec.describe Synchronization::ProductSync, "#reparse" do
  let!(:supplier) { create(:fnc_supplier) }
  let(:read_at) { 3.days.ago.change(usec: 0) }

  before do
    stub_fnc_robots
    stub_fnc_product("messmer")
  end

  def reading = described_class.new(supplier: supplier)

  # As the admin action builds it: an adapter that cannot make a request.
  def reparse(product, adapter_class: nil)
    http = Http::Client.new(guard: Http::UrlGuard.new(allowed_hosts: []))
    adapter = adapter_class ? adapter_class.new(supplier, http: http) : supplier.adapter_instance(http: http)
    described_class.new(supplier: supplier, adapter: adapter).reparse(product)
  end

  # The listing, read by the synchronisation at a moment.
  def listing_read(at: read_at, name: "messmer")
    product = create(:product, supplier: supplier, external_id: fnc_id(name), source_url: fnc_url(name), original_title: nil, first_seen_at: at - 1.day)
    travel_to(at) { reading.call(product) }
    product.reload
  end

  # A prepared variant with the listing behind it, as the stock rule reads it.
  def drawing_from(product)
    prepared = create(:prepared_product, supplier_product: product)
    variant = create(:prepared_variant, prepared_product: prepared, sku: "messmer")
    variant.sources.create!(product_variant: product.variants.first, role: "base")
    variant
  end

  def reading_fields(product) = product.reload.attributes.slice(*%w[last_scraped_at refetch_requested_at consecutive_failures consecutive_not_found not_found_counted_at last_error delisted_at])
  def page_gone = stub_request(:get, fnc_url("messmer")).to_return(status: 404, body: "")

  # As many "not found" answers as make a listing gone, each far enough
  # from the one before it to count (Synchronization::NotFoundCount).
  def gone_after_answers(product)
    FeedSettings.not_found_threshold.times do |attempt|
      travel_to(read_at + (attempt * Synchronization::NotFoundCount::GAP) + 1.hour) { reading.call(product.reload) }
    end
  end

  it "leaves the time of the last reading: the stock rule still finds the listing three days old" do
    product = listing_read
    variant = drawing_from(product)
    expect(Stock::Supply.new.of(variant)).to have_attributes(kind: :unknown, read_at: read_at, detail: "The listing was last read on #{read_at.utc.iso8601}.")

    result = reparse(product)

    expect(Stock::Supply.new.of(variant)).to have_attributes(kind: :unknown, read_at: read_at, detail: "The listing was last read on #{read_at.utc.iso8601}.")
    expect(result.outcome).to eq(:unchanged)
    expect(product.reload.last_scraped_at).to eq(read_at)
  end

  it "leaves a plan without a starting stock for a listing read three days ago" do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
    product = listing_read
    prepared = prepare(product).prepared
    read_shop_references
    undecided = ->(plan) { plan.blockers.map(&:code).include?("stock_undecided") }
    expect(Shopify::ProductPlan.call(prepared.reload)).to satisfy(&undecided)

    reparse(product)

    plan = Shopify::ProductPlan.call(prepared.reload)
    expect(plan).to satisfy(&undecided)
    expect(plan.variants.map { |variant| variant["quantity"] }).to all(be_nil)
  end

  it "keeps a delisted listing delisted: no relisting, no change of its availability, nothing new for the feeds" do
    product = listing_read
    page_gone
    gone_after_answers(product)
    product.reload
    expect(product).to have_attributes(availability: "discontinued", consecutive_not_found: FeedSettings.not_found_threshold)
    expect(product.delisted_at).to be_present
    variant = drawing_from(product)
    before = [ reading_fields(product), product.content_changed_at, product.changes_log.count ]

    result = reparse(product)

    expect(result.outcome).to eq(:unchanged)
    expect([ reading_fields(product), product.content_changed_at, product.changes_log.count ]).to eq(before)
    expect(product.availability).to eq("discontinued")
    expect(product.changes_log.pluck(:change_type)).not_to include("relisted")
    expect(Product.not_delisted).not_to include(product)
    # A relisting would take the stock rule's 0 back: the listing stays gone.
    expect(Stock::Supply.new.of(variant)).to have_attributes(kind: :closed, detail: include("The listing is gone"))
  end

  it "keeps the error of a last reading that failed, and its count" do
    product = listing_read(at: 1.hour.ago.change(usec: 0))
    page_gone
    reading.call(product)
    before = reading_fields(product)
    expect(before).to include("consecutive_failures" => 1, "consecutive_not_found" => 1, "last_error" => include("status" => 404))

    reparse(product)

    expect(reading_fields(product)).to eq(before)
    expect(Stock::Supply.new.of(drawing_from(product))).to have_attributes(kind: :unknown, detail: "The last reading of the listing failed.")
  end

  it "leaves a fetch a person asked for in place" do
    product = listing_read
    product.update!(refetch_requested_at: 1.minute.ago.change(usec: 0))
    before = reading_fields(product)

    reparse(product)

    expect(reading_fields(product)).to eq(before)
  end

  it "leaves the listing where the refresh finds it: first, as the least recently read" do
    product = listing_read
    stub_fnc_product("yagami")
    listing_read(at: 1.day.ago.change(usec: 0), name: "yagami")

    reparse(product)
    Synchronization::Runner.new(supplier, mode: "refresh", trigger: "spec", options: { detail_limit: 1 }).call

    expect(a_request(:get, fnc_url("messmer"))).to have_been_made.twice
    expect(a_request(:get, fnc_url("yagami"))).to have_been_made.once
    expect(product.reload.last_scraped_at).to be_within(1.minute).of(Time.current)
  end

  it "leaves the listing due for the reading the stock rule asks for" do
    product = listing_read
    drawing_from(product)
    expect(Stock::SupplierCheck.new.due).to eq([ product ])

    reparse(product)

    expect(Stock::SupplierCheck.new.due).to eq([ product ])
  end

  # What a re-parse is for: a parser that reads the page better corrects
  # the product, and the change is recorded and delivered like any other.
  # What the parser says about the page (its warnings, the status of the
  # extraction, whether a person should look) follows it as on a reading.
  it "takes a change of the parser to the product and records it" do
    product = listing_read
    product.update!(needs_review: false, reviewed_at: 1.day.ago)
    fixed = Class.new(Suppliers::Fnc::Adapter) do
      def parse_product(source)
        super.tap do |data|
          data.title = "#{data.title} (read better)"
          data.warn("edition_unclear", "The edition is named twice.", field: "edition_size")
        end
      end
    end

    result = reparse(product, adapter_class: fixed)

    product.reload
    expect(result.outcome).to eq(:updated)
    expect(product.original_title).to end_with("(read better)")
    expect(product.changes_log.first).to have_attributes(change_type: "attribute_change", field_name: "original_title", sync_run_id: nil)
    expect(product.content_changed_at).to be_within(1.minute).of(Time.current)
    expect(product.extraction_warnings.map { |warning| warning["code"] }).to include("edition_unclear")
    expect(product).to have_attributes(needs_review: true, reviewed_at: nil)
    expect(product.last_scraped_at).to eq(read_at)
  end

  # A parser that cannot read the stored page says nothing about the
  # supplier's listing (#47): its last reading stays as it was, good or
  # failed, and nothing else changes either.
  it "changes nothing when the parser cannot read the stored page" do
    product = listing_read
    broken = Class.new(Suppliers::Fnc::Adapter) do
      def parse_product(_source) = raise(Suppliers::ParseError, "The page has no product form.")
    end
    before = [ product.reload.attributes.except("updated_at"), product.variants.map(&:attributes), product.changes_log.count ]
    logged = []
    allow(EventLog).to receive(:warn) { |event, **context| logged << [ event, context[:error] ] }

    result = reparse(product, adapter_class: broken)

    expect(result).to have_attributes(outcome: :failed, error: be_a(Suppliers::ParseError))
    expect([ product.reload.attributes.except("updated_at"), product.variants.map(&:attributes), product.changes_log.count ]).to eq(before)
    expect(logged).to eq([ [ "product.reparse_failed", "Suppliers::ParseError" ] ])
    expect(Stock::Supply.new.of(drawing_from(product))).to have_attributes(kind: :unknown, detail: "The listing was last read on #{read_at.utc.iso8601}.")
  end

  # A snapshot is stored only with a reading that published its product,
  # and nothing takes a publication back. A re-parse meets a product
  # without details where a snapshot was stored by hand, or where a fixed
  # parser first reads the product's ID on the stored page and the row is
  # folded into a pending one with that ID. Then it publishes what the
  # parser read, and still records no reading.
  it "publishes a product that never had details, without making it read" do
    product = create(:product, supplier: supplier, external_id: fnc_id("messmer"), source_url: fnc_url("messmer"), original_title: nil)
    ProductSnapshot.store!(product, fnc_source("messmer"))

    result = reparse(product)

    expect(result.outcome).to eq(:created)
    expect(product.reload).to be_published
    expect(product.changes_log.pluck(:change_type)).to eq([ "created" ])
    expect(reading_fields(product)).to include("last_scraped_at" => nil, "consecutive_failures" => 0, "last_error" => nil)
    expect(Stock::Supply.new.of(drawing_from(product)).detail).to eq("The listing was never read.")
  end

  it "leaves a reading after it to write what a reading writes" do
    product = listing_read
    page_gone
    gone_after_answers(product)
    reparse(product.reload)
    expect(product.reload.delisted_at).to be_present
    recorded = product.changes_log.pluck(:id)

    stub_fnc_product("messmer")
    reading.call(product)

    expect(reading_fields(product)).to include("delisted_at" => nil, "consecutive_not_found" => 0, "consecutive_failures" => 0, "last_error" => nil)
    expect(product.last_scraped_at).to be_within(1.minute).of(Time.current)
    expect(product.changes_log.where.not(id: recorded).map { |change| [ change.change_type, change.previous_value, change.new_value ] })
      .to contain_exactly([ "relisted", nil, nil ], [ "availability_change", "discontinued", "preorder" ])
  end
end
