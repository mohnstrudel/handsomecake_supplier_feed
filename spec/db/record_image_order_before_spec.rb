require "rails_helper"
require Rails.root.join("db/migrate/20261216100100_record_image_order_before")

# The deploy of the step "image_order" makes nothing due (owner, 2026-12-16):
# every product whose analysis succeeded gets a record of the step that holds.
RSpec.describe RecordImageOrderBefore do
  let(:migration) { described_class.new.tap { |instance| instance.verbose = false } }
  let(:analysed_at) { Time.utc(2026, 12, 14, 9, 30) }

  def product_with(*steps)
    create(:prepared_product).tap do |prepared|
      steps.each do |name, status|
        prepared.steps.create!(name: name, status: status, input_fingerprint: "f" * 64, started_at: analysed_at - 5, finished_at: analysed_at,
                               created_at: analysed_at - 5, updated_at: analysed_at)
      end
    end
  end

  def order_step(prepared) = ImportStep.find_by(prepared_product: prepared, name: "image_order")

  it "writes the marker the step holds, with the analysis' times, only where the analysis succeeded" do
    analysed = product_with([ "image_review", "succeeded" ], [ "analysis", "succeeded" ])
    waiting = product_with([ "image_review", "succeeded" ], [ "analysis", "blocked" ])
    fresh = product_with

    migration.up

    expect(order_step(analysed)).to have_attributes(
      status: "succeeded", input_fingerprint: Imports::Steps::OrderImages::BEFORE, attempts: 1, started_at: analysed_at - 5, finished_at: analysed_at,
      updated_at: analysed_at, result: { "details" => { "ordered" => false, "before" => true }, "review" => [], "exclusion" => [], "notes" => [] }
    )
    expect(order_step(waiting)).to be_nil
    expect(order_step(fresh)).to be_nil
    expect(Imports::Steps::OrderImages.new(nil).alternate_fingerprints).to include(described_class::MARKER)
  end

  it "adds no second record and leaves one that exists as it is" do
    ran = product_with([ "analysis", "succeeded" ], [ "image_order", "succeeded" ])
    before = order_step(ran).attributes

    migration.up
    migration.up

    expect(ImportStep.where(name: "image_order").count).to eq(1)
    expect(order_step(ran).attributes).to eq(before)
  end

  it "takes back the records it wrote, and only those" do
    ran = product_with([ "analysis", "succeeded" ], [ "image_order", "succeeded" ])
    analysed = product_with([ "analysis", "succeeded" ])
    migration.up

    migration.down

    expect(order_step(analysed)).to be_nil
    expect(order_step(ran)).to be_present
  end
end
