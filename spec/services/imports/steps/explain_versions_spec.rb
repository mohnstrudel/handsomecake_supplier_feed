require "rails_helper"

# The step "version_lines" (docs/IMPORT.md, "What the letters stand for";
# owner, 2026-12-23, #117): what the letters of the variants stand for, by
# code from the supplier's words, in a table of its own beside the
# description.
RSpec.describe Imports::Steps::ExplainVersions do
  include ShopifyHelpers

  let(:supplier) { create(:fnc_supplier) }
  let(:shop_editions) { [ "A", "B", "C", "Combo", "Regular", "Deluxe", "Exclusive", "Regular A", "Regular B" ] }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    store_shop_values(editions: shop_editions, colours: %w[Red Blue Black])
    stub_openai_pipeline
  end

  # values: the values of the option "Version", in the supplier's order.
  def listing(values, description: nil, external_id: "lines", **changes)
    supplier_listing(
      supplier: supplier, original_title: "【PRE-ORDER】Some Studio 1:6 Pair #{external_id}", franchise: "Elden Ring", character: "Pair #{external_id}", studio: "Some Studio",
      scale: "1:6", release_date: Date.new(2027, 6, 30), release_date_precision: "day", images: 2, description: description, external_id: external_id,
      variants: values.each_with_index.map { |value, index| { variant_key: "v#{index}", name: value, options: { "Version" => value }, full_price: BigDecimal("300") } }, **changes
    )
  end

  def run(product, **options) = prepare(product, **options).prepared.reload
  def record(prepared) = prepared.steps.reload.find_by(name: "version_lines")
  def rows(prepared) = prepared.version_lines.reload.to_h { |row| [ row.label, [ row.text, row.source, row.origin_of("text") ] ] }
  def note(prepared) = prepared.reload.notes.detect { |entry| entry["code"] == "version_lines_missing" }
  def due(prepared) = Imports::Pipeline.new(PreparedProduct.find(prepared.id), ai_blocker: nil).due_step
  def decisions(prepared) = Imports::Decisions.new(prepared, by: "owner@example.com")
  def editions(prepared) = prepared.variants.reload.map(&:edition)

  let(:named) { listing([ "A: Tokomaki", "B: Sufolaki" ]) }

  it "writes a line per letter from the option's own words, with their source and origin, and the product is ready" do
    prepared = run(named)

    expect(editions(prepared)).to eq(%w[A B])
    expect(rows(prepared)).to eq("A" => %w[Tokomaki option supplier], "B" => %w[Sufolaki option supplier])
    expect(prepared.version_lines.first.details).to eq("option" => "Version", "value" => "A: Tokomaki")
    expect(prepared.version_lines_for).to eq([ %w[A Tokomaki], %w[B Sufolaki] ])
    expect(record(prepared)).to have_attributes(status: "succeeded")
    expect(record(prepared).details).to eq("letters" => %w[A B], "option" => "Version", "lines" => { "A" => "option", "B" => "option" }, "missing" => [])
    expect(note(prepared)).to be_nil
    expect(prepared).to have_attributes(state: "ready", eligibility: "eligible")
  end

  it "comes after variant_values and asks no model" do
    prepared = run(named)
    requests = openai_requests.size

    expect(Imports::Pipeline::STEP_NAMES.each_cons(2)).to include(%w[variant_values version_lines])
    expect(described_class.required).to eq(%w[variant_values])
    expect(described_class).not_to be_optional
    expect(prepare(prepared, force: %w[version_lines]).ran).to eq(%w[version_lines])
    expect(openai_requests.size).to eq(requests)
    expect(prepare(prepared, model: false, force: %w[version_lines]).ran).to eq(%w[version_lines])
    expect(record(prepared).status).to eq("succeeded")
  end

  it "gives the lines to the description of a new product, after the features, in every language the shop publishes" do
    prepared = run(named)
    read_shop_references
    plan = Shopify::ProductPlan.call(prepared)

    expect(plan.product["descriptionHtml"]).to end_with("<h4>Versions</h4>\n<ul>\n  <li>A: Tokomaki</li>\n  <li>B: Sufolaki</li>\n</ul>")
    expect(plan.translations.to_h { |translation| [ translation["locale"], translation["descriptionHtml"][%r{<h4>[^<]*</h4>\n<ul>\n  <li>A: .*\z}m] ] }).to eq(
      "de" => "<h4>Versionen</h4>\n<ul>\n  <li>A: Tokomaki</li>\n  <li>B: Sufolaki</li>\n</ul>",
      "fr" => "<h4>Versions</h4>\n<ul>\n  <li>A: Tokomaki</li>\n  <li>B: Sufolaki</li>\n</ul>"
    )
  end

  it "changes the plan's digest with a line: a dry run older than a changed line is no basis for a write" do
    prepared = run(named)
    read_shop_references
    before = Shopify::ProductPlan.call(prepared).digest

    decisions(prepared).correct_version_lines("A" => "Tokomaki the First")

    expect(Shopify::ProductPlan.call(prepared.reload).digest).not_to eq(before)
  end

  it "takes a labelled line of the description for a bare letter" do
    prepared = run(listing(%w[A B], description: "A: Girl in the red kimono\nB: Boy with the wooden sword\nDeposit: 50 USD"))

    expect(editions(prepared)).to eq(%w[A B])
    expect(rows(prepared)).to eq("A" => [ "Girl in the red kimono", "description", "supplier" ], "B" => [ "Boy with the wooden sword", "description", "supplier" ])
    expect(prepared.version_lines.last.details).to eq("option" => "Version", "value" => "B", "lines" => [ 2 ])
  end

  it "writes no line for a bare letter nothing explains: a note, and nothing waits" do
    prepared = run(listing(%w[A B]))

    expect(editions(prepared)).to eq(%w[A B])
    expect(prepared.version_lines).to be_empty
    expect(note(prepared)).to eq(
      "code" => "version_lines_missing", "step" => "version_lines",
      "detail" => "The description does not say what A and B stand for: neither the supplier's option values nor a labelled line of its description names them. " \
                  "Write the lines under \"What the letters stand for\"."
    )
    expect(record(prepared).details).to eq("letters" => %w[A B], "option" => "Version", "lines" => {}, "missing" => %w[A B])
    expect(prepared.review_reasons).to be_empty
    expect(prepared).to have_attributes(state: "ready", eligibility: "eligible")
    read_shop_references
    expect(Shopify::ProductPlan.call(prepared).product["descriptionHtml"]).not_to include("Versions")
  end

  it "names the one letter that is missing" do
    prepared = run(listing([ "A", "B: Sufolaki" ]))

    expect(rows(prepared)).to eq("B" => %w[Sufolaki option supplier])
    expect(note(prepared)["detail"]).to start_with("The description does not say what A stands for: neither the supplier's option values nor a labelled line of its description names it. Write the line ")
  end

  it "writes the line of a set from its letters, in each language's word" do
    stub_openai_pipeline("variant_options" => ->(body) { openai_variant_options(body, "A+B set" => { "combines" => [ 1, 2 ] }) })
    prepared = run(listing([ "A: Tokomaki", "B: Sufolaki", "A+B set" ]))

    expect(editions(prepared)).to eq(%w[A B Combo])
    expect(rows(prepared)["Combo"]).to eq([ "A and B", "letters", "derived" ])
    expect(prepared.version_lines_for("de")).to eq([ %w[A Tokomaki], %w[B Sufolaki], [ "Combo", "A und B" ] ])

    read_shop_references
    plan = Shopify::ProductPlan.call(prepared)
    expect(plan.product["descriptionHtml"]).to include("<li>Combo: A and B</li>")
    expect(plan.translations.map { |translation| translation.values_at("locale", "descriptionHtml") }).to match([
      [ "de", include("<h4>Versionen</h4>", "<li>Combo: A und B</li>") ], [ "fr", include("<h4>Versions</h4>", "<li>Combo: A et B</li>") ]
    ])
  end

  it "writes nothing and notes nothing for a product without a lettered variant" do
    prepared = run(listing(%w[Regular Deluxe]))

    expect(editions(prepared)).to eq(%w[Regular Deluxe])
    expect(prepared.version_lines).to be_empty
    expect(note(prepared)).to be_nil
    expect(record(prepared)).to have_attributes(status: "succeeded", details: { "letters" => [], "lines" => {}, "missing" => [] })
  end

  it "does nothing on a second run" do
    prepared = run(named)

    expect(due(prepared)).to be_nil
    expect(prepare(prepared).ran).to be_empty
  end

  describe "a person's line" do
    it "is kept by every later run, locked alone, and the other line stays the preparation's" do
      prepared = run(named)
      decisions(prepared).correct_version_lines("A" => "Tokomaki, the elder sister")

      expect(due(prepared)).to eq("version_lines")
      expect(prepare(prepared).ran).to eq(%w[version_lines])
      prepare(prepared, force: %w[version_lines])

      expect(rows(prepared)).to eq("A" => [ "Tokomaki, the elder sister", "option", "manual" ], "B" => %w[Sufolaki option supplier])
      expect(prepared.version_lines.reload.map { |row| row.locked?("text") }).to eq([ true, false ])
      expect(prepared.reload.locked_fields).to be_empty
      expect(record(prepared).details["lines"]).to eq("A" => "person", "B" => "option")
    end

    it "fills a letter nothing explains, and ends the note" do
      prepared = run(listing(%w[A B]))
      decisions(prepared).correct_version_lines("A" => "Girl", "B" => "Boy")
      prepare(prepared)

      expect(rows(prepared)).to eq("A" => [ "Girl", nil, "manual" ], "B" => [ "Boy", nil, "manual" ])
      expect(note(prepared)).to be_nil
      expect(prepared.version_lines_for).to eq([ %w[A Girl], %w[B Boy] ])
    end

    it "is left alone, row and all, when the supplier's words change" do
      prepared = run(named)
      decisions(prepared).correct_version_lines("A" => "Mine")
      prepared.supplier_product.variants.find_by!(variant_key: "v0").update!(options: { "Version" => "A: Tokomaki the Elder" }, name: "A: Tokomaki the Elder")

      expect(prepare(prepared).ran).to include("version_lines")

      expect(prepared.version_lines.find_by!(label: "A")).to have_attributes(text: "Mine", source: "option", details: { "option" => "Version", "value" => "A: Tokomaki" })
      expect(prepared.version_lines.find_by!(label: "A")).to be_locked("text")
    end

    it "that is emptied stays empty: no line, and no note for it" do
      prepared = run(named)
      decisions(prepared).correct_version_lines("A" => "")
      prepare(prepared)

      expect(rows(prepared)["A"]).to eq([ nil, "option", nil ])
      expect(prepared.version_lines_for).to eq([ %w[B Sufolaki] ])
      expect(note(prepared)).to be_nil
    end

    it "is written by the preparation again once it is handed back" do
      prepared = run(named)
      decisions(prepared).correct_version_lines("A" => "Tokomaki, the elder sister")
      prepare(prepared)
      decisions(prepared).unlock_version_line("A")

      expect(rows(prepared)["A"]).to eq([ "Tokomaki, the elder sister", "option", "manual" ])
      expect(due(prepared)).to eq("version_lines")
      prepare(prepared)

      expect(rows(prepared)["A"]).to eq(%w[Tokomaki option supplier])
    end

    it "does not lock the description, and the description's lock does not keep the lines" do
      prepared = run(named)
      decisions(prepared).correct("copy" => { "heading" => "Mine", "paragraph" => "My own text.", "features" => [] })
      prepared.supplier_product.variants.find_by!(variant_key: "v1").update!(options: { "Version" => "B: Sufolaki the Younger" }, name: "B: Sufolaki the Younger")
      prepare(prepared)

      expect(prepared.reload.copy["paragraph"]).to eq("My own text.")
      expect(rows(prepared)["B"]).to eq([ "Sufolaki the Younger", "option", "supplier" ])
    end
  end

  describe "the lines follow the letters" do
    it "when a person changes an edition: the new letter gets its line, the row of the old one is kept and not shown" do
      prepared = run(named)
      decisions(prepared).correct_version_lines("B" => "Sufolaki, as I call her")
      decisions(prepared).correct_variant(prepared.variants.find_by!(variant_key: "v1"), "edition" => "C")

      expect(due(prepared)).to be_present
      prepare(prepared)

      expect(editions(prepared)).to eq(%w[A C])
      expect(rows(prepared)).to eq("A" => %w[Tokomaki option supplier], "B" => [ "Sufolaki, as I call her", "option", "manual" ])
      expect(prepared.version_lines_for).to eq([ %w[A Tokomaki] ])
      expect(note(prepared)["detail"]).to start_with("The description does not say what C stands for")

      decisions(prepared).correct_variant(prepared.variants.find_by!(variant_key: "v1"), "edition" => "B")
      prepare(prepared)

      expect(prepared.version_lines_for).to eq([ %w[A Tokomaki], [ "B", "Sufolaki, as I call her" ] ])
      expect(note(prepared)).to be_nil
    end

    it "when the supplier adds a version" do
      prepared = run(named)
      create(:product_variant, product: prepared.supplier_product, position: 2, variant_key: "v2", name: "C: Mirokami", options: { "Version" => "C: Mirokami" }, full_price: BigDecimal("300"))
      prepare(prepared)

      expect(editions(prepared)).to eq(%w[A B C])
      expect(prepared.version_lines_for).to eq([ %w[A Tokomaki], %w[B Sufolaki], %w[C Mirokami] ])
    end

    it "when the supplier's words go: the line goes with them, and the note says so" do
      prepared = run(listing(%w[A B], description: "A: Girl in the red kimono\nB: Boy with the wooden sword"))
      prepared.supplier_product.update!(description: "The girl in the red kimono\nB: Boy with the wooden sword")
      prepare(prepared)

      expect(editions(prepared)).to eq(%w[A B])
      expect(rows(prepared)).to eq("A" => [ nil, nil, nil ], "B" => [ "Boy with the wooden sword", "description", "supplier" ])
      expect(prepared.version_lines.reload.first.details).to eq({})
      expect(note(prepared)["detail"]).to start_with("The description does not say what A stands for")
    end

    it "when a line of the description changes, and not when another line does" do
      prepared = run(listing(%w[A B], description: "A: Girl in the red kimono\nB: Boy with the wooden sword\nHeight: 30cm"))
      prepared.supplier_product.update!(description: "A: Girl in the red kimono\nB: Boy with the wooden sword\nHeight: 32cm\nDeposit: 60 USD")

      expect(due(prepared)).not_to eq("version_lines")
      prepare(prepared)
      prepared.supplier_product.update!(description: "A: Girl in the blue kimono\nB: Boy with the wooden sword")
      prepare(prepared)

      expect(rows(prepared)["A"]).to eq([ "Girl in the blue kimono", "description", "supplier" ])
    end
  end

  it "is due again with a new version of the rule only for a product that holds a letter" do
    lettered = run(named)
    plain = run(listing(%w[Regular Deluxe], external_id: "plain"))
    expect([ due(lettered), due(plain) ]).to eq([ nil, nil ])

    stub_const("Imports::VersionLines::VERSION", "2099-01-01.1")

    expect([ due(lettered), due(plain) ]).to eq([ "version_lines", nil ])
  end

  it "does not move with the variants of a product without a letter" do
    plain = run(listing(%w[Regular Deluxe], external_id: "plain"))
    before = record(plain).input_fingerprint
    plain.supplier_product.update!(description: "A: Girl in the red kimono")
    decisions(plain).correct_variant(plain.variants.find_by!(variant_key: "v1"), "edition" => "Exclusive")
    prepare(plain)

    expect(record(plain).input_fingerprint).to eq(before)
  end

  describe "a record from before the step existed" do
    def marked(prepared)
      record(prepared).update!(input_fingerprint: described_class::BEFORE, result: { "details" => { "letters" => [], "before" => true } })
      prepared
    end

    it "holds for a product without a lettered variant: not due, nothing run" do
      prepared = marked(run(listing(%w[Regular Deluxe])))

      expect(due(prepared)).to be_nil
      expect(prepare(prepared).ran).to be_empty
      expect(record(prepared).input_fingerprint).to eq(described_class::BEFORE)
    end

    it "holds no longer once a variant holds a letter" do
      prepared = marked(run(listing(%w[Regular Deluxe])))
      decisions(prepared).correct_variant(prepared.variants.find_by!(variant_key: "v1"), "edition" => "A")

      expect(due(prepared)).to be_present
      expect(prepare(prepared).ran).to include("version_lines")
      # The supplier's word for the variant a person lettered.
      expect(prepared.version_lines_for).to eq([ %w[A Deluxe] ])
    end

    it "does not hold for a product with a lettered variant: its lines are written once, by code" do
      prepared = run(named)
      PreparedVersionLine.where(prepared_product: prepared).delete_all
      marked(prepared)
      requests = openai_requests.size

      expect(due(prepared)).to eq("version_lines")
      expect(prepare(prepared).ran).to eq(%w[version_lines])
      expect(openai_requests.size).to eq(requests)
      expect(prepared.version_lines_for).to eq([ %w[A Tokomaki], %w[B Sufolaki] ])
      expect(due(prepared)).to be_nil
    end
  end

  describe "a product the shop has" do
    it "gets its lines in the import's table, and nothing else of it changes" do
      prepared = run(named)
      prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7001", origin: "created", title: prepared.title, linked_by: "owner@example.com")
      # The image order reads whether the shop has the product: settled first.
      prepare(prepared)
      PreparedVersionLine.where(prepared_product: prepared).delete_all
      record(prepared).destroy!
      before = prepared.reload.attributes.except("updated_at")
      variants = prepared.variants.map(&:attributes)
      requests = openai_requests.size

      expect(prepare(prepared).ran).to eq(%w[version_lines])

      expect(openai_requests.size).to eq(requests)
      expect(prepared.reload.attributes.except("updated_at")).to eq(before)
      expect(prepared.variants.reload.map(&:attributes)).to eq(variants)
      expect(rows(prepared)).to eq("A" => %w[Tokomaki option supplier], "B" => %w[Sufolaki option supplier])
    end
  end

  it "waits while variant_values waits, and runs once that is done" do
    waiting = listing([ "A: Tokomaki", "B: Sufolaki" ], external_id: "waits")
    prepared = prepare(waiting, model: false).prepared

    expect(record(prepared)).to have_attributes(status: "blocked", blocked_reason: "waiting_for_variant_values")
    expect(prepared.version_lines).to be_empty

    expect(prepare(prepared).ran).to include("variant_values", "version_lines")
    expect(prepared.version_lines_for).to eq([ %w[A Tokomaki], %w[B Sufolaki] ])
  end

  it "leaves the supplier's data as it is" do
    prepared = run(named)
    listing = prepared.supplier_product

    expect { prepare(prepared, force: %w[version_lines]) }.not_to(change { [ listing.reload.attributes, listing.variants.map(&:attributes) ] })
  end
end
