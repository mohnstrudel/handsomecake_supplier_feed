require "rails_helper"

# Where a step reads the record of a step (#151): a survey hands it the
# records the walk goes by, a run asks the database at every use.
RSpec.describe "The records a step reads" do
  let(:prepared) { create(:prepared_product, supplier_product: create(:product, :published)) }
  let(:reader) { Class.new(Imports::Steps::Base) { def read(name) = record_of(name) } }

  def context(**more)
    Imports::Context.new(prepared: prepared, product: prepared.supplier_product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil, **more)
  end

  def write(name, status) = ImportStep.find_or_create_by!(prepared_product_id: prepared.id, name: name).update!(status: status)

  it "are those of the database in a run, whatever the product has loaded: the pipeline writes them through other objects" do
    write("image_review", "blocked")
    prepared.steps.load
    write("image_review", "succeeded")
    write("variant_values", "succeeded")
    step = reader.new(context)

    expect(step.read("image_review")).to be_succeeded
    expect(step.read("variant_values")).to be_succeeded
    write("image_review", "failed")
    expect(step.read("image_review")).to be_failed
  end

  it "are those of the walk in a survey, without a statement, and none where the product has none" do
    write("image_review", "succeeded")
    step = reader.new(context(records: prepared.steps.index_by(&:name)))
    found = nil

    expect(statements { found = [ step.read("image_review"), step.read("variant_values") ] }).to eq([])
    expect(found).to eq([ prepared.steps.sole, nil ])
  end

  it "are handed over by the pipeline in a survey alone" do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
    handed = []
    allow(Imports::Context).to receive(:new).and_wrap_original { |original, **parts| original.call(**parts).tap { |made| handed << [ made.client.nil?, made.records.nil? ] } }

    prepared = prepare(supplier_listing(franchise: "Elden Ring")).prepared
    expect(handed.uniq).to eq([ [ false, true ] ])
    handed.clear
    Imports::Pipeline.new(prepared).due_step
    expect(handed).to eq([ [ true, false ] ])
  end
end
