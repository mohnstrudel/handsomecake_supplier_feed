require "rails_helper"

# A step that waited for a step it requires (#120; docs/IMPORT.md, "Step
# status"): once that step is done and the input is the same, its record
# stands again as it was. Nothing is executed and nobody is asked: a wait is
# no reason to pay for an answer twice, to write a description again or to
# order the images of a product prepared before the image order.
RSpec.describe "A step that waited for another" do
  let(:supplier) { create(:fnc_supplier) }
  let(:product) do
    supplier_listing(
      supplier: supplier, images: 3, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6", description: "Messmer stands on a rocky base."
    )
  end
  let(:after_review) { %w[successor analysis franchise identity copy translation image_order] }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  def steps(prepared) = prepared.steps.reload.index_by(&:name)
  def due(prepared, **options) = Imports::Pipeline.new(PreparedProduct.find(prepared.id), ai_blocker: nil).due_step(**options)
  def kept(prepared) = steps(prepared).slice(*after_review).transform_values { |record| record.attributes.except("updated_at", "status", "blocked_reason") }
  def written(prepared) = PreparedProduct.find(prepared.id).attributes.except("updated_at", "prepared_at", "state", "review_reasons", "lock_version")

  # The content review cannot run in this run: every step after it waits.
  def let_wait(prepared)
    prepare(prepared.reload, model: false, force: %w[image_review])
    expect(steps(prepared).slice(*after_review).values.map(&:status).uniq).to eq(%w[blocked])
    expect(steps(prepared)["analysis"].blocked_reason).to eq("waiting_for_image_review")
    # Whatever is executed from here on would have to ask: no answer is in the cache.
    AiResult.where.not(purpose: "content_review").delete_all
    openai_requests.clear
  end

  it "stands again as it was once that step is done: nothing is executed, nobody is asked, nothing is written" do
    prepared = prepare(product).prepared
    expect(prepared.reload.state).to eq("ready")
    records = kept(prepared)
    fields = written(prepared)
    variants = prepared.variants.order(:id).map(&:attributes)
    let_wait(prepared)
    expect(prepared.reload.state).to eq("waiting")

    result = prepare(prepared.reload)

    expect(result.ran).to eq(%w[image_review])
    expect(openai_requests).to be_empty
    expect(kept(prepared)).to eq(records)
    expect(steps(prepared).values.map(&:status).uniq).to eq(%w[succeeded])
    expect(steps(prepared).values.map(&:blocked_reason).uniq).to eq([ nil ])
    expect(written(prepared)).to eq(fields)
    expect(prepared.variants.order(:id).map(&:attributes)).to eq(variants)
    expect(prepared.reload.state).to eq("ready")
    expect(due(prepared)).to be_nil
  end

  it "is what a run is due for, also where only the wait is left" do
    prepared = prepare(product).prepared
    let_wait(prepared)
    # The review is done, and the run ended there.
    steps(prepared)["image_review"].update!(status: "succeeded", blocked_reason: nil)

    expect(due(prepared)).to eq("successor")
    expect(Imports::Automation::Selection.new(since: nil, limit: 10).call.prepared).to eq([ prepared ])

    steps(prepared).slice("successor", "analysis", "franchise", "identity", "copy", "translation").each_value { |record| record.update!(status: "succeeded", blocked_reason: nil) }
    expect(due(prepared)).to eq("image_order")
    expect(due(prepared, required_only: true)).to be_nil
  end

  it "keeps the record of a product prepared before the image order: its images are not ordered after a wait" do
    prepared = prepare(product).prepared
    prepared.update_columns(first_image_sha256: nil, second_image_sha256: nil)
    marker = { "details" => { "ordered" => false, "before" => true }, "review" => [], "exclusion" => [], "notes" => [] }
    steps(prepared)["image_order"].update!(input_fingerprint: Imports::Steps::OrderImages::BEFORE, result: marker)
    let_wait(prepared)

    result = prepare(prepared.reload)

    expect(result.ran).to eq(%w[image_review])
    expect(asked).not_to include("image_framing")
    expect(steps(prepared)["image_order"]).to have_attributes(status: "succeeded", input_fingerprint: Imports::Steps::OrderImages::BEFORE, result: marker)
    expect(prepared.reload).to have_attributes(first_image_sha256: nil, second_image_sha256: nil)
  end

  describe "what does not stand again" do
    it "is a step whose input changed during the wait: it runs, and the steps that read no change stand" do
      prepared = prepare(product).prepared
      let_wait(prepared)
      product.update!(features: [ "A second head" ])

      result = prepare(prepared.reload)

      expect(result.ran).to include("image_review", "analysis")
      expect(result.ran).not_to include("successor")
      expect(asked).to include("product_analysis")
      expect(steps(prepared).values.map(&:status).uniq).to eq(%w[succeeded])
    end

    it "is a step a person asks to run again" do
      prepared = prepare(product).prepared
      let_wait(prepared)

      result = prepare(prepared.reload, force: %w[analysis])

      expect(result.ran).to include("image_review", "analysis")
      expect(asked).to include("product_analysis")
    end

    # A person's wish holds until it is met (docs/IMPORT.md, "A wait keeps the record"): the run that forced the step could not run it.
    it "is a step a person asked to run again while the one it requires could not run: it runs once that one is done, whoever starts the run" do
      prepared = prepare(product).prepared
      records = kept(prepared)
      steps(prepared)["image_review"].update!(input_fingerprint: nil)

      waiting = prepare(prepared.reload, model: false, force: %w[analysis identity])

      expect(waiting.ran).to eq(%w[image_review])
      expect(steps(prepared).slice("analysis", "identity").values.map(&:input_fingerprint)).to eq([ nil, nil ])
      expect(kept(prepared).except("analysis", "identity")).to eq(records.except("analysis", "identity"))
      expect(due(prepared)).to eq("image_review")
      AiResult.where.not(purpose: "content_review").delete_all
      openai_requests.clear

      result = prepare(prepared.reload)

      expect(result.ran).to include("image_review", "analysis", "identity")
      expect(result.ran).not_to include("successor", "franchise")
      expect(asked).to include("product_analysis")
      expect(steps(prepared).values.map(&:status).uniq).to eq(%w[succeeded])
    end

    # #120, the review's finding 3: a decision that empties what a step wrote makes its record due.
    it "is the image order after a person left out the image it had placed, also where the decision is taken back before a run" do
      prepared = prepare(product).prepared
      first = PreparedProduct.find(prepared.id).first_image_sha256
      placed = prepared.images.reload.detect { |image| image.sha256 == first }
      decisions = -> { Imports::Decisions.new(PreparedProduct.find(prepared.id), by: "anna@example.com") }

      decisions.call.decide_image(PreparedImage.find(placed.id), "excluded")

      expect(PreparedProduct.find(prepared.id).first_image_sha256).to be_blank
      expect(steps(prepared)["image_order"].input_fingerprint).to be_nil
      # The analysis has to ask again and cannot: the image order waits for it.
      AiResult.where(purpose: "product_analysis").delete_all
      prepare(PreparedProduct.find(prepared.id), model: false)
      expect(steps(prepared)["image_order"]).to have_attributes(status: "blocked", blocked_reason: "waiting_for_analysis")

      decisions.call.decide_image(PreparedImage.find(placed.id), nil)
      result = prepare(PreparedProduct.find(prepared.id))

      expect(result.ran).to include("image_order")
      expect(PreparedProduct.find(prepared.id).first_image_sha256).to eq(first)
      expect(due(prepared)).to be_nil
    end

    it "is a step that had failed, was blocked for a reason of its own, was skipped or never ran before it waited" do
      prepared = prepare(product).prepared
      whole = steps(prepared)["analysis"].result
      {
        "failed" => { status: "failed", result: {}, error: { "class" => "Ai::ProviderError", "message" => "HTTP 500" } },
        "blocked" => { status: "blocked", blocked_reason: "ai_budget", result: { "details" => { "kept" => true } } },
        "skipped" => { status: "skipped", result: { "details" => {} } },
        "pending" => { status: "pending", input_fingerprint: nil, result: {} },
        "never finished" => { status: "running", finished_at: nil },
        "without a part of an outcome" => { result: whole.except("notes") }
      }.each do |name, before|
        steps(prepared).each_value { |record| record.update!(status: "succeeded", blocked_reason: nil) unless record.name == "analysis" }
        steps(prepared)["analysis"].update!(result: whole, error: nil, blocked_reason: nil, finished_at: Time.current, **before)
        let_wait(prepared)

        result = prepare(prepared.reload)

        expect(result.ran).to include("analysis"), name
        expect(asked).to include("product_analysis"), name
      end
    end

    it "is a step that waits for a reason no step it requires gives" do
      prepared = prepare(product).prepared
      let_wait(prepared)
      steps(prepared)["analysis"].update!(blocked_reason: "waiting_for_copy")

      expect(prepare(prepared.reload).ran).to include("analysis")
    end

    it "is any step while the one it waits for is still not done" do
      prepared = prepare(product).prepared
      records = kept(prepared)
      let_wait(prepared)

      result = prepare(prepared.reload, model: false)

      expect(result.ran).to eq(%w[image_review])
      expect(kept(prepared)).to eq(records)
      expect(steps(prepared).slice(*after_review).values.map(&:status).uniq).to eq(%w[blocked])
      expect(Imports::Pipeline.new(prepared.reload, ai_blocker: "ai_disabled").due_step).to be_nil
    end
  end
end
