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

  let!(:lost) { prepared("Lost", reasons: []) }
  let!(:kept) { prepared("Kept") }
  let!(:unasked) { prepared("Unasked", reasons: [ concern, { "code" => "studio_missing", "step" => "identity" } ]) }

  before do
    answered(lost, "2", { "concerns" => [ "The first answer." ] })
    answered(lost, "2", { "concerns" => [ "The photos do not clarify which variant is shown.", " " ] })
    answered(lost, "3", concerns("The answer before the last."))
    answered(lost, "3", concerns(versions_seen: seen))
    answered(kept, "2", { "concerns" => [ "Another character is shown." ] })
    answered(kept, "3", concerns("The photos show another character."), status: "cached")
    answered(unasked, "2", { "concerns" => [ "Which one is Ex?" ] })
    answered(unasked, "3", nil, status: "refused")

    # Neither waiting nor compared.
    never = prepared("Never a concern", reasons: [])
    answered(never, "2", { "concerns" => [] })
    answered(never, "3", concerns("A new concern."))
    answered(never, "2", { "concerns" => [ "Another question's." ] }, purpose: "content_review")
    prepared("Accepted", reasons: [ concern.merge("acknowledged" => true) ])
    prepared("Another step's", reasons: [ concern.merge("step" => "identity") ])
    prepared("Held", hold: "paused")
    prepared("Excluded", state: "excluded")
    prepared("In the shop").create_shop_product!(shopify_product_id: "gid://shopify/Product/7101", origin: "created", linked_by: "owner@example.com")
  end

  it "counts who waits because of a concern, and how those answered twice came out" do
    expect(described_class.new.counts).to have_attributes(waiting: 2, alone: 1, unasked: 1, compared: 2, lost: 1, kept: 1)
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
          not answered by version 3 of the question yet: 1
        Listings with a concern of version 2 that version 3 answered too: 2.
          without a concern now: 1
          with a concern now: 1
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
