require "rails_helper"

# The plain sentences are made when a page is drawn (#118): what the steps
# and the pushes store stays as it is, so that nothing becomes due, nothing a
# person accepted comes back, and no decision of the code rests on a wording.
RSpec.describe PlainWords, "and what is stored" do
  let(:supplier) { create(:fnc_supplier) }
  let(:listing) do
    supplier_listing(
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring", character: "Messmer the Impaler",
      studio: "Dragon Studio", scale: "1:6", release_date: Date.new(2027, 6, 30), release_date_precision: "day"
    )
  end

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
  end

  # What writes a row, reads a stored text or decides something may not know of the sentences. The checks of the
  # scheduled run and "Push & activate" put a code into words in what they say; neither compares it or stores it as a reason.
  # The reader of the page "Discounts" (#16) words what its rows show.
  it "is called where a person reads, and by no step, rule or push" do
    callers = Rails.root.glob("{app,lib}/**/*.{rb,erb,rake}").select { |file| file.read.match?(/\bPlainWords(?:::|\.)/) }.map { |file| file.relative_path_from(Rails.root).to_s }
    allowed = %r{\Aapp/(?:services/plain_words|helpers/admin/|views/admin/|controllers/admin/)}

    expect(callers.reject { |file| file.match?(allowed) }).to match_array(
      %w[app/services/admin/discount_list.rb app/services/imports/automation.rb app/services/imports/automation/activation_check.rb app/services/imports/automation/draft_check.rb app/services/imports/automation/maintenance_check.rb app/services/reports/daily/format.rb app/services/shopify/push_and_activate.rb]
    )
  end

  it "keeps what a person accepted, and makes no step due, whatever was read in between" do
    stub_openai_pipeline("product_analysis" => openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge("concerns" => [ "The base looks unfinished." ]))))
    prepared = prepare(listing).prepared
    expect(prepared.state).to eq("review")
    Imports::Decisions.new(prepared, by: "anna@example.com").finish_review
    expect(prepared.reload.state).to eq("ready")
    before = [ prepared.review_reasons, prepared.acknowledged_reasons, prepared.notes, prepared.steps.order(:id).pluck(:name, :input_fingerprint, :result, :finished_at) ]

    PlainWords::Reasons.call(prepared.review_reasons + prepared.notes, prepared: prepared).each(&:says)
    again = prepare(listing.reload)

    expect(again.ran).to eq([])
    expect(prepared.reload.state).to eq("ready")
    expect([ prepared.review_reasons, prepared.acknowledged_reasons, prepared.notes, prepared.steps.order(:id).pluck(:name, :input_fingerprint, :result, :finished_at) ]).to eq(before)
  end

  # The texts an acceptance is compared with (Imports::State.same?), and those code reads, as they were stored before #118.
  it "leaves the stored texts of the reasons a person accepts, and those code reads, as they were" do
    expect(Imports::State.same?({ "code" => "few_images_left", "step" => "image_review", "detail" => "a" }, { "code" => "few_images_left", "step" => "image_review", "detail" => "b" })).to be(false)
    {
      "app/services/imports/steps/analyze.rb" => [ "The model sees: " ],
      "app/services/imports/steps/find_franchise.rb" => [ "The listing says ", "Possibly " ],
      "app/services/imports/state.rb" => [ "The content review excluded " ],
      "app/services/imports/sku_assignment.rb" => [ "The SKU is already in use: ", "If this is another statue of the character, finish the review" ],
      "app/services/shopify/product_plan.rb" => [ "The shop has no \#{word} ", "gets no starting stock: " ],
      "app/services/shopify/maintenance.rb" => [ "a refill is due, and " ]
    }.each { |file, texts| expect(Rails.root.join(file).read).to include(*texts) }
  end

  it "takes no text of its own into the entries it reads" do
    entry = { "code" => "sku_not_unique", "detail" => "Several variants would share a-b.", "step" => "identity" }.freeze

    expect(PlainWords::Reasons.call([ entry ]).sole.entries.sole).to equal(entry)
  end
end
