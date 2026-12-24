require "rails_helper"

# What a preparation does when a photo it is to show a model is not the file
# the content review approved (#120; docs/IMPORT.md, "A picture that
# changed"). The supplier's CDN compresses a file again after it was first
# asked for: the same picture, other bytes, the origin's hash unchanged.
RSpec.describe "A picture that changed at the supplier" do
  let(:supplier) { create(:fnc_supplier) }
  let(:product) do
    supplier_listing(
      supplier: supplier, images: 3, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6", description: "Messmer stands on a rocky base."
    )
  end
  let(:origins) { product.images.to_h { |image| [ image.id, %("origin-#{image.id}") ] } }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  # Workspaces that hand out the stand-in and remember it.
  def workspaces(**options)
    opened = []
    factory = Object.new
    factory.define_singleton_method(:open) do |_supplier, &block|
      workspace = FakeWorkspace.new(**options)
      opened << workspace
      block.call(workspace)
    end
    factory.define_singleton_method(:opened) { opened }
    factory
  end

  def compressed(images = product.images, weak: true)
    {
      files: images.to_h { |image| [ image.id, "picture #{image.id}, compressed again" ] },
      origins: product.images.to_h { |image| [ image.id, weak ? %(W/"origin-#{image.id}") : %("origin-#{image.id}") ] }
    }
  end

  def step(prepared, name) = prepared.steps.find_by!(name: name)
  def due(prepared) = Imports::Pipeline.new(prepared.reload, ai_blocker: nil).due_step
  def hashes(prepared) = prepared.images.reload.map(&:sha256)

  # The analysis is due: a line about the product changed.
  def change_listing = product.update!(features: [ "A second head" ])

  describe "a file the CDN compressed again" do
    it "is shown as the picture that was reviewed: one question, the analysis', and nothing keyed by the file moves" do
      prepared = prepare(product, workspaces: workspaces(**origins.then { |stated| { origins: stated } })).prepared
      before = prepared.images.reload.map { |row| row.attributes.slice("sha256", "origin_hash", "status", "visual_hash", "image_review_id") }
      places = prepared.reload.slice("first_image_sha256", "second_image_sha256")
      change_listing
      factory = workspaces(**compressed)
      openai_requests.clear

      result = prepare(prepared, workspaces: factory)

      expect(result.ran).to include("analysis")
      expect(asked).to eq(%w[product_analysis])
      expect(step_states(prepared).values).to all(eq("succeeded"))
      expect(prepared.reload.state).to eq("ready")
      expect(prepared.images.reload.map { |row| row.attributes.slice("sha256", "origin_hash", "status", "visual_hash", "image_review_id") }).to eq(before)
      expect(prepared.slice("first_image_sha256", "second_image_sha256")).to eq(places)
      expect(ImageReview.count).to eq(3)
      expect(due(prepared)).to be_nil
    end

    it "is shown under the hash that was reviewed: the answer of a question asked before is served again, and nothing is fetched" do
      prepared = prepare(product, workspaces: workspaces(origins: origins)).prepared
      factory = workspaces(**compressed)
      openai_requests.clear

      prepare(prepared, workspaces: factory, force: %w[analysis image_order])

      expect(openai_requests).to be_empty
      expect(factory.opened.flat_map(&:downloads)).to be_empty
      expect(AiRequest.where(status: "cached").pluck(:purpose)).to match_array(%w[product_analysis image_framing])
    end
  end

  describe "a file that is not the reviewed one, by its bytes and by what the origin says" do
    # The verdicts were taken without the origin's hash, as before #120.
    let(:prepared) { prepare(product).prepared }

    before do
      prepared
      change_listing
      openai_requests.clear
    end

    it "is not shown: the step waits, nothing is asked, and the content review is due again by itself" do
      result = prepare(prepared, workspaces: workspaces(**compressed))

      expect(result.ran).to eq(%w[analysis])
      expect(openai_requests).to be_empty
      expect(step(prepared, "analysis")).to have_attributes(status: "blocked", blocked_reason: "picture_changed", attempts: 0, error: nil)
      expect(step(prepared, "image_review")).to have_attributes(status: "succeeded", input_fingerprint: nil)
      expect(prepared.reload.state).to eq("waiting")
      expect(due(prepared)).to eq("image_review")
      expect(AiRequest.where(purpose: "product_analysis").where.not(status: "succeeded").count).to eq(0)
    end

    it "is reviewed by the next run as the file the supplier has now, and the preparation goes on in that run" do
      prepare(prepared, workspaces: workspaces(**compressed))
      factory = workspaces(**compressed)
      openai_requests.clear

      result = prepare(prepared.reload, workspaces: factory)

      expect(result.ran.first(2)).to eq(%w[image_review analysis])
      expect(asked.first(2)).to eq(%w[content_review product_analysis])
      expect(asked.count("content_review")).to eq(1)
      expect(hashes(prepared)).to eq(product.images.map { |image| Digest::SHA256.hexdigest("picture #{image.id}, compressed again") })
      expect(prepared.images.map(&:origin_hash)).to eq(product.images.map { |image| "origin-#{image.id}" })
      expect(step_states(prepared).slice("image_review", "analysis").values).to eq(%w[succeeded succeeded])
      expect(prepared.reload.state).to eq("ready")
      expect(factory.opened.sole.downloads).to match_array(product.images.map(&:id))
      expect(due(prepared)).to be_nil
    end

    it "is told from then on by the origin's hash: other bytes of the same file ask nobody" do
      2.times { prepare(prepared.reload, workspaces: workspaces(**compressed)) }
      before = hashes(prepared)
      product.update!(features: [ "A third head" ])
      again = workspaces(files: product.images.to_h { |image| [ image.id, "picture #{image.id}, compressed once more" ] }, origins: origins)
      openai_requests.clear

      prepare(prepared.reload, workspaces: again)

      expect(asked).to eq(%w[product_analysis])
      expect(hashes(prepared)).to eq(before)
      expect(prepared.reload.state).to eq("ready")
    end

    it "is never shown where the picture was replaced and the review excludes the new one" do
      first = product.images.first
      replaced = { files: { first.id => "another picture" }, origins: origins.merge(first.id => '"another-origin"') }
      prepare(prepared, workspaces: workspaces(**replaced))
      stub_openai_pipeline("content_review" => openai_review(1 => [ "excluded", "exposed_genitals" ]))
      openai_requests.clear

      prepare(prepared.reload, workspaces: workspaces(**replaced))

      row = prepared.images.reload.first
      expect(row).to have_attributes(status: "excluded", sha256: Digest::SHA256.hexdigest("another picture"), origin_hash: "another-origin")
      analysis = openai_requests.find { |body| openai_schema(body) == "product_analysis" }
      expect(openai_images(analysis).size).to eq(2)
      expect(step(prepared, "analysis")).to be_succeeded
    end

    it "waits on while the review cannot run, and counts no attempt" do
      prepare(prepared, workspaces: workspaces(**compressed))

      3.times { prepare(prepared.reload, model: false, workspaces: workspaces(**compressed)) }

      expect(step(prepared, "image_review")).to have_attributes(status: "blocked", blocked_reason: "ai_disabled", attempts: 0)
      expect(step(prepared, "analysis")).to have_attributes(status: "blocked", attempts: 0)
      expect(Imports::Pipeline.new(prepared.reload, ai_blocker: "ai_disabled").due_step).to be_nil
      expect(due(prepared)).to eq("image_review")
    end
  end

  describe "the other steps that show photos" do
    # The state counts the steps as they ended; that the review is due is
    # what a push asks before it writes (Shopify::Push, preparation_due).
    it "wait the same way: the image order, which keeps no product from ready by itself, makes the review due too" do
      prepared = prepare(product).prepared
      # A new question about the framing: the answer to the old one would come from the cache, without a download.
      AiResult.where(purpose: "image_framing").delete_all
      openai_requests.clear

      result = prepare(prepared, workspaces: workspaces(**compressed), force: %w[image_order])

      expect(result.ran).to eq(%w[image_order])
      expect(openai_requests).to be_empty
      expect(step(prepared, "image_order")).to have_attributes(status: "blocked", blocked_reason: "picture_changed")
      expect(step(prepared, "image_review")).to have_attributes(status: "succeeded", input_fingerprint: nil)
      expect(Imports::Pipeline.new(prepared.reload, ai_blocker: nil).due_step(required_only: true)).to eq("image_review")
    end
  end

  describe "what the pipeline leaves as a failure" do
    def failing_with(error)
      allow_any_instance_of(Imports::Steps::Analyze).to receive(:call).and_raise(error) # rubocop:disable RSpec/AnyInstance
    end

    it "is a changed photo of another product: its review is not this run's to open" do
      prepared = prepare(product).prepared
      other = prepare(supplier_listing(supplier: supplier, images: 1, original_title: "Another Statue", studio: "Other Studio", character: "Somebody")).prepared
      failing_with(Images::ChangedError.new(other.supplier_product.images.sole))

      prepare(prepared, force: %w[analysis])

      expect(step(prepared, "analysis")).to have_attributes(status: "failed", attempts: 1, error: include("class" => "Images::ChangedError"))
      expect(step(prepared, "image_review").input_fingerprint).to be_present
      expect(step(other, "image_review").input_fingerprint).to be_present
    end

    it "is any other trouble with an image, as before" do
      prepared = prepare(product).prepared
      failing_with(Images::ProcessingError.new("libvips could not read the file"))

      prepare(prepared, force: %w[analysis])

      expect(step(prepared, "analysis")).to have_attributes(status: "failed", attempts: 1, error: include("class" => "Images::ProcessingError"))
      expect(step(prepared, "image_review").input_fingerprint).to be_present
    end
  end
end
