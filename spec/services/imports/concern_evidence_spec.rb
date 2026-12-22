require "rails_helper"
require "rake"

# The free count of #98 and the comparison of the answers of version 2 and
# version 3 of the product analysis: the database, and nothing else.
RSpec.describe Imports::ConcernEvidence do
  let(:supplier) { create(:fnc_supplier) }
  let(:concern) { { "code" => "model_concerns", "detail" => "The photos do not clarify which variant is shown.", "step" => "analysis" } }
  let(:seen) { "Two versions: one on a plain base, one on a ship's deck." }

  def prepared(title, reasons: [ concern ], **changes)
    product = supplier_listing(supplier: supplier, original_title: title, images: 0)
    Imports::Intake.call(product).tap { |row| row.update_columns(review_reasons: reasons, state: reasons.any? ? "review" : "ready", **changes) }
  end

  # What Ai::Client leaves of an answer: the request that names the listing, and the result by the fingerprint.
  def answered(prepared, version, output, purpose: "product_analysis", status: "succeeded", fingerprint: SecureRandom.hex(32))
    asked = { provider: "openai", model: "gpt-6-luna", purpose: purpose, prompt_version: version, fingerprint: fingerprint }
    AiRequest.create!(**asked, product: prepared.supplier_product, status: status, reserved_cost: 0, started_at: Time.current)
    AiResult.find_or_create_by!(fingerprint: fingerprint) { |row| row.assign_attributes(**asked, output: output, refusal: ("No." if output.nil?)) }
  end

  def concerns(*sentences, versions_seen: nil) = { "concerns" => sentences, "versions_seen" => versions_seen }

  # Kept is the later listing and is answered first: the order below is the listings', not the answers'.
  let!(:lost) { prepared("Lost", reasons: []) }
  let!(:kept) { prepared("Kept") }
  let!(:unasked) { prepared("Unasked", reasons: [ concern, { "code" => "studio_missing", "step" => "identity" } ]) }

  before do
    answered(kept, "2", { "concerns" => [ "Another character is shown." ] })
    answered(kept, "3", concerns("The photos show another character."), status: "cached")
    answered(lost, "2", { "concerns" => [ "The first answer." ] })
    answered(lost, "2", { "concerns" => [ "The photos do not clarify which variant is shown.", " " ] })
    answered(lost, "3", concerns("The answer before the last."))
    answered(lost, "3", concerns(versions_seen: seen))
    answered(unasked, "2", { "concerns" => [ "Which one is Ex?" ] })
    answered(unasked, "3", nil, status: "refused")

    # Neither waiting nor compared.
    never = prepared("Never a concern", reasons: [])
    answered(never, "2", { "concerns" => [] })
    answered(never, "3", concerns("A new concern."))
    answered(never, "2", { "concerns" => [ "Another question's." ] }, purpose: "content_review")
    prepared("Another step's", reasons: [ concern.merge("step" => "identity") ])

    # A concern of version 2 that is not asked about again by itself.
    left = [
      prepared("No approved photo any more", reasons: [ { "code" => "no_approved_image", "step" => "image_review" } ]),
      prepared("Accepted", reasons: [ concern.merge("acknowledged" => true) ]), prepared("Held", hold: "paused"), prepared("Excluded", state: "excluded"),
      prepared("In the shop").tap { |row| row.create_shop_product!(shopify_product_id: "gid://shopify/Product/7101", origin: "created", linked_by: "owner@example.com") }
    ]
    left.each do |row|
      row.steps.create!(name: "analysis", status: "succeeded")
      answered(row, "2", { "concerns" => [ "Which one is Ex?" ] })
    end
    never_prepared = Struct.new(:supplier_product).new(create(:product, :published, supplier: supplier))
    answered(never_prepared, "2", { "concerns" => [ "Which one is Ex?" ] })
  end

  it "counts who waits because of a concern, and where each listing with a concern of version 2 stands" do
    counts = described_class.new.counts

    expect(counts).to have_attributes(waiting: 2, alone: 1, earlier: 9, lost: 1, kept: 1, unanswered: 1, left: 6)
    expect(counts.lost + counts.kept + counts.unanswered + counts.left).to eq(counts.earlier)
  end

  # The state of the step's record decides only where the import would ask: not for a held or an excluded product.
  it "counts by the record of the step where the second question got no answer" do
    record = ->(title) { PreparedProduct.joins(:supplier_product).find_by!(products: { original_title: title }).steps.find_by!(name: "analysis") }
    [ "Held", "Excluded" ].each { |title| record.call(title).update!(status: "blocked") }
    record.call("Accepted").update!(status: "skipped")
    expect(described_class.new.counts).to have_attributes(earlier: 9, unanswered: 1, left: 6)

    record.call("In the shop").update!(status: "blocked")
    expect(described_class.new.counts).to have_attributes(earlier: 9, unanswered: 2, left: 5)
  end

  it "counts a reason a person accepted among no product's other open reasons" do
    unasked.update_columns(review_reasons: [ concern, { "code" => "copy_length", "step" => "copy", "acknowledged" => true } ])

    expect(described_class.new.counts).to have_attributes(waiting: 2, alone: 2)
  end

  it "sets the latest answers of both versions side by side" do
    rows = described_class.new.comparisons

    expect(rows.map(&:product)).to eq([ lost, kept ].map(&:supplier_product))
    expect(rows.first).to have_attributes(before: [ "The photos do not clarify which variant is shown." ], after: [], versions_seen: seen, lost?: true)
    expect(rows.last).to have_attributes(before: [ "Another character is shown." ], after: [ "The photos show another character." ], versions_seen: nil, lost?: false)
  end

  describe "bin/rails imports:concerns" do
    before(:all) do
      Rake.application = Rake::Application.new
      Rails.application.load_tasks
    end

    before { Rake::Task["imports:concerns"].reenable }

    def invoke(env = {})
      output = StringIO.new
      original = $stdout
      $stdout = output
      with_env(env) { Rake::Task["imports:concerns"].invoke }
      output.string
    ensure
      $stdout = original
    end

    let(:numbers) do
      <<~TEXT
        Listings not in the shop that wait for a person because of a concern of the analysis: 2.
          with no other open reason: 1
        Listings version 2 of the question named a concern of: 9.
          answered by version 3, without a concern: 1
          answered by version 3, with a concern: 1
          not answered by version 3 yet (to be asked, waiting, failed or refused): 1
          not asked again by itself (in the shop, excluded, held, accepted, or nothing left to ask about): 6
      TEXT
    end

    it "prints the numbers alone, and with LIST=yes the sentences too" do
      expect(invoke).to eq(numbers)

      Rake::Task["imports:concerns"].reenable
      expect(invoke("LIST" => "yes")).to eq(numbers + <<~TEXT)

        Supplier product #{lost.supplier_product.id}: Lost
          before:   The photos do not clarify which variant is shown.
          now:      no concern
          versions: #{seen}

        Supplier product #{kept.supplier_product.id}: Kept
          before:   Another character is shown.
          now:      The photos show another character.
      TEXT
    end

    it "prints the sentences for LIST=yes and for nothing else" do
      %w[true 1 YES no].each do |value|
        Rake::Task["imports:concerns"].reenable
        expect(invoke("LIST" => value)).to eq(numbers), value
      end
    end

    it "asks nobody and writes no row" do
      tables = [ Product, PreparedProduct, ImportStep, AiRequest, AiResult ]
      rows = -> { tables.map { |table| table.order(:id).map(&:attributes) } }
      before = rows.call
      written = []
      collect = ->(*, payload) { written << payload[:sql] if payload[:sql].match?(/\A\s*(INSERT|UPDATE|DELETE)/i) }

      ActiveSupport::Notifications.subscribed(collect, "sql.active_record") { invoke("LIST" => "yes") }

      expect(written).to be_empty
      expect(rows.call).to eq(before)
      expect(a_request(:any, /.*/)).not_to have_been_made
    end
  end
end

# The second question can end without an answer. The step's record then has no reasons, and the concern of version 2 is
# none of the product's any more: the listing must not vanish from the count with it.
RSpec.describe Imports::ConcernEvidence, "for a listing asked again" do
  let(:supplier) { create(:fnc_supplier) }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline("product_analysis" => openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge("concerns" => [ "Which one is Ex?" ]))))
  end

  # Prepared, then set back to what version 2 left: its answer, and a step's record in its shape.
  let(:asked_before) do
    product = supplier_listing(supplier: supplier, original_title: "Elden Ring Messmer", franchise: "Elden Ring", studio: "Dragon Studio", description: "EX: extra ship parts")
    prepare(product).prepared.reload.tap do |row|
      earlier = { prompt_version: "2", fingerprint: "2" * 64 }
      [ AiRequest, AiResult ].each { |table| table.where(purpose: "product_analysis").update_all(earlier) }
      listing = { "listing" => Ai::Prompts::ProductAnalysis.listing_v2(product), "images" => Ai::Photos.chosen(row.images).map(&:sha256) }
      row.steps.find_by!(name: "analysis").update_columns(input_fingerprint: Imports::Fingerprint.digest(listing))
    end
  end

  def counts = described_class.new.counts

  it "is to be asked before the second question" do
    asked_before
    expect(counts).to have_attributes(waiting: 1, earlier: 1, unanswered: 1, lost: 0, kept: 0, left: 0)
  end

  {
    "model work is off" => [ "blocked", {}, nil, { model: false } ],
    "a budget is used up" => [ "blocked", { "AI_DAILY_BUDGET_USD" => "0" }, nil, {} ],
    "the request failed" => [ "failed", {}, ->(example) { example.openai_http(example.openai_error, status: 400) }, {} ],
    "the model refused" => [ "succeeded", {}, ->(example) { example.openai_http(example.openai_refusal) }, {} ]
  }.each do |name, (status, env, answer, options)|
    it "is still counted as not answered where #{name}" do
      asked_before
      stub_openai(answer.call(self)) if answer
      with_env(env) { prepare(asked_before, **options) }

      expect(asked_before.steps.reload.find_by!(name: "analysis").status).to eq(status)
      expect(counts).to have_attributes(waiting: 0, earlier: 1, unanswered: 1, lost: 0, kept: 0, left: 0)
      expect(described_class.new.comparisons).to be_empty
    end
  end

  it "is answered once the answer is there" do
    asked_before
    prepare(asked_before)

    expect(counts).to have_attributes(waiting: 1, earlier: 1, unanswered: 0, lost: 0, kept: 1, left: 0)
  end
end
