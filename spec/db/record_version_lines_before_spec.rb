require "rails_helper"
require Rails.root.join("db/migrate/20261223170100_record_version_lines_before")

# The deploy of the step "version_lines" (#117) makes no product due that
# has no lettered variant: it gets a record of the step that holds. A
# product with a lettered variant gets none, and writes its lines once.
RSpec.describe RecordVersionLinesBefore do
  let(:migration) { described_class.new.tap { |instance| instance.verbose = false } }
  let(:read_at) { Time.utc(2026, 12, 20, 9, 30) }

  # editions: of its variants, [edition, status]; steps: [name, status].
  def product_with(editions, *steps)
    create(:prepared_product).tap do |prepared|
      editions.each { |edition, status| create(:prepared_variant, prepared_product: prepared, edition: edition, status: status || "active") }
      steps.each do |name, status|
        prepared.steps.create!(name: name, status: status, input_fingerprint: "f" * 64, started_at: read_at - 5, finished_at: read_at, created_at: read_at - 5, updated_at: read_at)
      end
    end
  end

  def lines_step(prepared) = ImportStep.find_by(prepared_product: prepared, name: "version_lines")

  it "writes the marker the step holds, with the times of variant_values, only where that succeeded" do
    plain = product_with([ [ "Regular" ], [ "Deluxe" ] ], %w[variant_values succeeded])
    waiting = product_with([ [ "Regular" ] ], %w[variant_values blocked])
    fresh = product_with([])

    migration.up

    expect(lines_step(plain)).to have_attributes(
      status: "succeeded", input_fingerprint: Imports::Steps::ExplainVersions::BEFORE, attempts: 1, started_at: read_at - 5, finished_at: read_at, updated_at: read_at,
      result: { "details" => { "letters" => [], "before" => true }, "review" => [], "exclusion" => [], "notes" => [] }
    )
    expect(lines_step(waiting)).to be_nil
    expect(lines_step(fresh)).to be_nil
    expect(described_class::MARKER).to eq(Imports::Steps::ExplainVersions::BEFORE)
    expect(described_class::LETTERED).to eq(Imports::VersionLineEvidence::LETTERED)
  end

  # The same editions the rule reads a letter in (Imports::VersionLines.letter_of).
  {
    "A" => false, "Z" => false, "Regular A" => false, "Exclusive  B" => false, "Combo" => true, "Combo (Exclusive)" => true, "Regular" => true, "a" => true,
    "AB" => true, "A+B" => true, "RegularA" => true, nil => true
  }.each do |edition, marked|
    it "#{marked ? 'writes it for' : 'writes none for'} a product with the edition #{edition.inspect}, as the rule reads it" do
      prepared = product_with([ [ "Regular" ], [ edition ] ], %w[variant_values succeeded])

      migration.up

      expect(lines_step(prepared).present?).to be(marked)
      expect(Imports::VersionLines.letter_of(edition).nil?).to be(marked)
    end
  end

  it "does not count a lettered variant that is not active" do
    prepared = product_with([ [ "Regular" ], %w[A withdrawn], %w[B excluded] ], %w[variant_values succeeded])

    migration.up

    expect(lines_step(prepared)).to be_present
  end

  it "adds no second record and leaves one that exists as it is" do
    ran = product_with([ [ "Regular" ] ], %w[variant_values succeeded], %w[version_lines succeeded])
    before = lines_step(ran).attributes

    migration.up
    migration.up

    expect(ImportStep.where(name: "version_lines").count).to eq(1)
    expect(lines_step(ran).attributes).to eq(before)
  end

  # The code before the step counts a step it does not know as required
  # (Imports::State): a record of it that waits or failed would keep its
  # product from ready after a rollback.
  it "takes back every record of the step, the marker's and a run's, and no other step's" do
    ran = product_with([ [ "Regular" ] ], %w[variant_values succeeded], %w[version_lines succeeded])
    waiting = product_with([ [ "A" ] ], %w[variant_values blocked], %w[version_lines blocked])
    plain = product_with([ [ "Regular" ] ], %w[variant_values succeeded])
    migration.up

    migration.down

    expect([ plain, ran, waiting ].map { |prepared| lines_step(prepared) }).to eq([ nil, nil, nil ])
    expect(ImportStep.pluck(:name).uniq).to eq(%w[variant_values])
    expect(ImportStep.count).to eq(3)
  end

  # End to end: products as the code before the step left them (every other
  # step's record as it is, none of this step, no line), then the deploy.
  describe "products prepared before the deploy" do
    include ShopifyHelpers

    let(:supplier) { create(:fnc_supplier) }

    before do
      seed_ai_prices
      store_rate
      create(:franchise, name: "Elden Ring")
      store_shop_values(editions: %w[A B Regular Deluxe])
      stub_openai_pipeline
    end

    def left_before(values, external_id:, in_shop: false)
      listing = supplier_listing(
        supplier: supplier, original_title: "【PRE-ORDER】Some Studio 1:6 Pair #{external_id}", franchise: "Elden Ring", character: "Pair #{external_id}", studio: "Some Studio",
        scale: "1:6", release_date: Date.new(2027, 6, 30), release_date_precision: "day", external_id: external_id,
        variants: values.each_with_index.map { |value, index| { variant_key: "v#{index}", name: value, options: { "Version" => value }, full_price: BigDecimal("300") } }
      )
      prepared = prepare(listing).prepared
      if in_shop
        prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{prepared.id}", origin: "created", linked_by: "owner@example.com")
        prepare(prepared)
      end
      PreparedVersionLine.where(prepared_product: prepared).delete_all
      prepared.steps.where(name: "version_lines").delete_all
      Imports::State.refresh!(prepared.reload)
    end

    def due(prepared) = Imports::Pipeline.new(PreparedProduct.find(prepared.id), ai_blocker: nil).due_step
    def standing(prepared) = prepared.reload.attributes.slice("state", "eligibility", "review_reasons", "notes", "prepared_at", "title", "copy", "translations")

    it "makes nothing due where no variant holds a letter, in the shop or not" do
      plain = left_before(%w[Regular Deluxe], external_id: "plain")
      sold = left_before(%w[Regular Deluxe], external_id: "sold", in_shop: true)
      before = [ plain, sold ].map { |prepared| standing(prepared) }

      migration.up

      expect([ due(plain), due(sold) ]).to eq([ nil, nil ])
      expect([ prepare(plain).ran, prepare(sold).ran ]).to eq([ [], [] ])
      expect([ plain, sold ].map { |prepared| standing(prepared) }).to eq(before)
      expect(Imports::Automation::Selection.new(since: nil).call.prepared).to be_empty
    end

    it "leaves a lettered product due for this step alone: its lines are written once, without a model, and its state stays" do
      lettered = left_before([ "A: Tokomaki", "B: Sufolaki" ], external_id: "lettered")
      sold = left_before([ "A: Tokomaki", "B: Sufolaki" ], external_id: "lettered-sold", in_shop: true)
      before = [ lettered, sold ].map { |prepared| standing(prepared) }
      requests = openai_requests.size

      migration.up

      expect(ImportStep.where(name: "version_lines")).to be_empty
      expect([ due(lettered), due(sold) ]).to eq(%w[version_lines version_lines])
      expect(Imports::Automation::Selection.new(since: nil).call.prepared).to contain_exactly(lettered, sold)
      expect([ prepare(lettered).ran, prepare(sold).ran ]).to eq([ %w[version_lines], %w[version_lines] ])
      expect(openai_requests.size).to eq(requests)
      expect([ lettered, sold ].map { |prepared| standing(prepared) }).to eq(before)
      expect([ lettered, sold ].map { |prepared| prepared.reload.version_lines_for }).to eq([ [ %w[A Tokomaki], %w[B Sufolaki] ] ] * 2)
      expect([ due(lettered), due(sold) ]).to eq([ nil, nil ])
    end
  end
end
