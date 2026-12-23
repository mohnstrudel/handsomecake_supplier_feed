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

  it "takes back the records it wrote, and only those" do
    ran = product_with([ [ "Regular" ] ], %w[variant_values succeeded], %w[version_lines succeeded])
    plain = product_with([ [ "Regular" ] ], %w[variant_values succeeded])
    migration.up

    migration.down

    expect(lines_step(plain)).to be_nil
    expect(lines_step(ran)).to be_present
  end
end
