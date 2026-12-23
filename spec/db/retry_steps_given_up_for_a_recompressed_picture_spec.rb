require "rails_helper"
require Rails.root.join("db/migrate/20261223100200_retry_steps_given_up_for_a_recompressed_picture")

# The steps given up because the supplier's CDN had compressed a picture
# again (#120) are taken up by the scheduled run by itself.
RSpec.describe RetryStepsGivenUpForARecompressedPicture do
  let(:migration) { described_class.new.tap { |instance| instance.verbose = false } }
  let(:supplier) { create(:fnc_supplier) }
  let(:changed) { { "class" => "Images::Error", "message" => "Image 4711 changed at the supplier after its content review; it has to be reviewed again." } }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  def given_up(error, name: "analysis", attempts: 3, title: "Elden Ring Messmer the Impaler 1/6 Scale Statue")
    product = supplier_listing(supplier: supplier, original_title: title, franchise: "Elden Ring", character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6")
    prepared = prepare(product).prepared
    prepared.steps.find_by!(name: name).update!(status: "failed", attempts: attempts, error: error, result: {})
    Imports::State.refresh!(prepared)
    prepared
  end

  def step(prepared, name = "analysis") = prepared.steps.find_by!(name: name)
  def due(prepared) = Imports::Pipeline.new(prepared.reload, ai_blocker: nil).due_step

  it "starts their attempts again and changes nothing else of the record" do
    prepared = given_up(changed)
    before = step(prepared).attributes.except("attempts")
    expect(due(prepared)).to be_nil

    migration.up

    expect(step(prepared)).to have_attributes(status: "failed", attempts: 0, error: changed)
    expect(step(prepared).attributes.except("attempts")).to eq(before)
    expect(prepared.reload.state).to eq("failed")
    expect(due(prepared)).to eq("analysis")
  end

  it "takes whatever step it was, with attempts left or none" do
    copy = given_up(changed, name: "copy", attempts: 3)
    once = given_up(changed, attempts: 1, title: "Elden Ring Malenia 1/6 Scale Statue")

    migration.up

    expect([ step(copy, "copy").attempts, step(once).attempts ]).to eq([ 0, 0 ])
  end

  it "leaves every other failure as it is" do
    others = [
      { "class" => "Images::ProcessingError", "message" => "libvips could not read the file" },
      { "class" => "Images::Error", "message" => "Image 4711 is not approved; only an approved image is shown to a model." },
      { "class" => "Ai::ProviderError", "message" => "Image 4711 changed at the supplier after its content review; it has to be reviewed again." },
      { "class" => "Http::BlockedError", "message" => "cdn answered HTTP 403" }
    ].each_with_index.map { |error, index| given_up(error, title: "Elden Ring Statue #{index} 1/6 Scale Statue") }
    succeeded = prepare(supplier_listing(supplier: supplier, original_title: "Elden Ring Radahn 1/6 Scale Statue", studio: "Dragon Studio", scale: "1:6")).prepared
    before = ImportStep.order(:id).map(&:attributes)

    migration.up

    expect(ImportStep.order(:id).map(&:attributes)).to eq(before)
    expect(others.map { |prepared| due(prepared) }).to all(be_nil)
    expect(step(succeeded)).to be_succeeded
  end

  it "is what the scheduled run takes a product up again for, which then asks the one question that was open" do
    prepared = given_up(changed)
    migration.up
    openai_requests.clear

    batch = Imports::Automation::Selection.new(since: nil, limit: 10).call
    result = prepare(prepared.reload)

    expect(batch.prepared).to eq([ prepared ])
    expect(result.ran.first).to eq("analysis")
    expect(step(prepared)).to have_attributes(status: "succeeded", attempts: 1)
    expect(prepared.reload.state).to eq("ready")
  end
end
