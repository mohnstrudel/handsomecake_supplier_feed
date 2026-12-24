require "rails_helper"
require "rake"

# The free count of #117: how many prepared products have a lettered
# variant, and for how many something says what every letter stands for. It
# reads the database and nothing else, also before the step ran.
RSpec.describe Imports::VersionLineEvidence do
  let(:supplier) { create(:fnc_supplier) }

  # values: { edition => the value of the option "Version" }.
  def prepared(values, description: nil, external_id: SecureRandom.hex(4))
    product = supplier_listing(
      supplier: supplier, external_id: external_id, description: description,
      variants: values.values.each_with_index.map { |value, index| { variant_key: "v#{index}", name: value, options: { "Version" => value }, full_price: BigDecimal("300") } }
    )
    Imports::Intake.call(product).tap do |row|
      values.keys.each_with_index { |edition, index| create(:prepared_variant, prepared_product: row, variant_key: "v#{index}", edition: edition, position: index) }
    end
  end

  def in_shop(row, id) = row.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{id}", origin: "created", linked_by: "owner@example.com")

  before do
    prepared({ "A" => "A: Tokomaki", "B" => "B: Sufolaki" })
    prepared({ "A" => "A", "B" => "B" }, description: "A: Girl in the red kimono\nB: Boy with the wooden sword")
    prepared({ "A" => "A", "B" => "B" })
    in_shop(prepared({ "Regular A" => "A: Tokomaki", "Regular B" => "B: Sufolaki" }), 7101)
    in_shop(prepared({ "A" => "A", "B" => "B: Sufolaki" }), 7102)
    # A person's line stands for the rule's; an emptied one is none.
    prepared({ "A" => "A", "B" => "B: Sufolaki" }).version_lines.create!(label: "A", text: "Girl", locked_fields: %w[text])
    prepared({ "A" => "A: Tokomaki", "B" => "B: Sufolaki" }).version_lines.create!(label: "A", text: nil, locked_fields: %w[text])
    prepared({ "A" => "A", "B" => "B" }).then do |row|
      row.version_lines.create!(label: "A", text: "Girl", locked_fields: %w[text], details: { "held_by" => %w[v0] })
      row.version_lines.create!(label: "B", text: "Boy", locked_fields: %w[text], details: { "held_by" => %w[v1] })
    end
    # A person's line whose letter moved to other variants since is not sent: it explains nothing.
    prepared({ "A" => "A: Tokomaki", "B" => "B: Sufolaki" }).version_lines.create!(label: "A", text: "Girl", locked_fields: %w[text], details: { "held_by" => %w[v1] })
    # No letter: not counted. Nor a lettered variant that is not active.
    prepared({ "Regular" => "Regular", "Deluxe" => "Deluxe" })
    prepared({ "Regular" => "Regular", "A" => "A" }).variants.last.update!(status: "withdrawn")
  end

  it "counts the lettered products, those with a line for every letter, and of both those the shop has" do
    expect(described_class.new.counts).to eq(described_class::Counts.new(lettered: 9, explained: 5, in_shop: 2, in_shop_explained: 1, translate: 0, ask: 0, ask_ready: 0, ask_translate: 0))
  end

  # The one thing that costs: the products a model is asked about again (#117, the plan's part 3).
  it "counts the products whose description is translated again for a line that is words, until its translations are there" do
    described = PreparedProduct.joins(supplier_product: :variants).where("products.description LIKE 'A: Girl%'").distinct.sole
    copy = { "heading" => "Pair", "paragraph" => "A pair.", "features" => [] }
    PreparedProduct.find_each { |row| row.update!(copy: copy, character: "Tokomaki & Sufolaki") unless row == described }
    counts = -> { described_class.new.counts.translate }

    # "Girl", four times a person's; every other line is a name, and of the one that moved nothing is sent.
    expect(counts.call).to eq(2)
    described.update!(copy: copy)
    expect(counts.call).to eq(3)

    # The shop's product gets no line, and is asked about none.
    shop = in_shop(described, 7103)
    expect(counts.call).to eq(2)
    shop.destroy!
    expect(counts.call).to eq(3)
    { "A" => "Girl in the red kimono", "B" => "Boy with the wooden sword" }.each do |label, text|
      row = described.version_lines.create!(label: label, text: text, source: "description")
      row.update!(translations: %w[de fr].index_with { |language| { "text" => "#{language} #{label}", "of" => text } })
    end
    expect(counts.call).to eq(2)
    described.version_lines.first.update!(translations: { "de" => { "text" => "Mädchen", "of" => "Girl in the red kimono" } })
    expect(counts.call).to eq(3)
    # A person's empty line in a language is theirs.
    described.version_lines.first.update!(locked_fields: %w[translation_fr])
    expect(counts.call).to eq(2)
  end

  it "reads only: no row is written, no step is recorded, no job is queued and nothing is sent" do
    tables = [ PreparedVersionLine, ImportStep, ImportDecision, PreparedVariant ]
    before = tables.map { |model| model.order(:id).map(&:attributes) }

    expect { described_class.new.counts }.not_to have_enqueued_job
    expect(tables.map { |model| model.order(:id).map(&:attributes) }).to eq(before)
    expect(a_request(:any, //)).not_to have_been_made
  end

  describe "bin/rails imports:version_lines" do
    before(:all) do
      Rake.application = Rake::Application.new
      Rails.application.load_tasks
    end

    it "prints the counts" do
      output = StringIO.new
      original = $stdout
      $stdout = output
      Rake::Task["imports:version_lines"].reenable
      Rake::Task["imports:version_lines"].invoke
      $stdout = original

      expect(output.string).to eq(<<~TEXT)
        Prepared products with a lettered variant: 9 (in the shop: 2).
          a line for every letter: 5 (in the shop: 1)
          a letter without a line: 4 (in the shop: 1)
          the photos to be asked what the letters stand for, one question to a model each: 0 (only products the shop does not have)
            of them ready now: 0; with a description that is translated once more where the photos give lines: 0
          a line to translate with the description, one question to a model each: 0 (only products the shop does not have)
      TEXT
    ensure
      $stdout = original
    end
  end
end
