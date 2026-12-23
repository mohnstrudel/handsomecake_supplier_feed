require "rails_helper"

# The step "analysis" (docs/IMPORT.md, "The steps"; #98): what it reads,
# which record holds, who is asked again once, what becomes a review reason
# and what a note.
RSpec.describe Imports::Steps::Analyze do
  let(:supplier) { create(:fnc_supplier) }
  let(:admin) { "owner@example.com" }
  let(:concern) { "The listing offers Regular and Ex variants, but the photos do not clarify which variant is shown." }
  let(:seen) { "Two versions: the character on a plain base, and on a ship's deck." }
  let(:payment_plan) do
    [
      "FNC Select – Artistry in every detail.", "EX: extra ship parts and a second head", "Region | Scale/Version | Shipping cost range",
      "United States | / | $40/40-65USD", "Payment Plan", "Deposit:79USD/129USD(paid now)", "Price:239USD/349USD",
      *Array.new(70) { |index| "First month:80USD/110USD, invoice number #{index + 1}" }
    ].join("\n")
  end
  let(:versions) do
    [ %w[1/6 Regular], %w[1/6 EX], %w[1/4 Regular], %w[1/4 EX] ].each_with_index.map do |(scale, version), index|
      { variant_key: "v#{index}", name: "#{scale} / #{version}", options: { "Version" => version, "Scale" => scale } }
    end
  end

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    store_shop_values(editions: %w[Regular Exclusive Deluxe], colours: %w[Pink], scales: %w[1:4 1:6])
    answer
  end

  def answer(**changes) = stub_openai_pipeline("product_analysis" => openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge(changes.stringify_keys))))

  def listing(variants: versions, description: payment_plan, **attributes)
    supplier_listing(
      supplier: supplier, original_title: "【PRE-ORDER】Singularity Studio Messmer with LED", franchise: "Elden Ring", character: "Messmer", studio: "Singularity Studio",
      scale: "1:4, 1:6", material: "PU+Resin", features: [ "LED flame" ], images: 6, release_date: Date.new(2027, 6, 30), release_date_precision: "day",
      variants: variants, description: description, **attributes
    )
  end

  # The files of the gallery the same in every run, so that a digest of the input can be written down.
  def run(product, **options)
    images = (product.is_a?(PreparedProduct) ? product.supplier_product : product).images.reload
    prepare(product, workspaces: workspaces_with(files: images.each_with_index.to_h { |image, index| [ image.id, "pinned file #{index}" ] }), **options).prepared.reload
  end

  def step(prepared)
    product = prepared.reload.supplier_product.reload
    described_class.new(Imports::Context.new(prepared: prepared, product: product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil))
  end

  def record(prepared) = prepared.steps.reload.find_by!(name: "analysis")
  def due(prepared) = Imports::Pipeline.new(PreparedProduct.find(prepared.id), ai_blocker: nil).due_step
  def analyses = asked.count("product_analysis")
  def review_codes(prepared) = codes(prepared.reload.review_reasons)

  describe "what it makes of an answer" do
    it "writes what the model saw of the versions as a note, and the product is ready" do
      answer(versions_seen: seen)

      prepared = run(listing)

      expect(prepared).to have_attributes(state: "ready", review_reasons: [])
      expect(prepared.notes).to include("code" => "versions_in_photos", "detail" => seen, "step" => "analysis")
      expect(record(prepared).reasons("exclusion")).to be_empty
    end

    it "writes no note where the model said nothing of versions, and cuts a long one" do
      expect(codes(run(listing).notes)).not_to include("versions_in_photos")

      answer(versions_seen: "Two versions. #{'x' * 400}")
      note = run(listing(external_id: "long", studio: "Other Studio")).notes.find { |entry| entry["code"] == "versions_in_photos" }
      expect(note["detail"].size).to eq(300)
    end

    it "keeps names, title and description from what was seen of the versions: the steps after it read the same" do
      prepared = run(listing)
      inputs = lambda do
        context = step(prepared).context
        [ Imports::Steps::FindFranchise, Imports::Steps::BuildIdentity, Imports::Steps::WriteDescription ].map { |klass| klass.new(context).input }
      end
      before = inputs.call

      prepared.update!(analysis: prepared.analysis.merge("versions_seen" => seen, "concerns" => [ concern ]))

      expect(inputs.call).to eq(before)
      expect(due(prepared)).to be_nil
    end
  end

  describe "its input" do
    it "is the listing as the model reads it, both blocks, and the photos it is shown" do
      prepared = run(listing(product_type: "Statue"))

      expect(step(prepared).input).to eq(
        "listing" => <<~TEXT.chomp, "images" => Array.new(5) { |index| Digest::SHA256.hexdigest("pinned file #{index}") }
          <supplier_listing>
          Title: 【PRE-ORDER】Singularity Studio Messmer with LED
          Studio: Singularity Studio
          Franchise as listed: Elden Ring
          Character as listed: Messmer
          Product type as listed: Statue
          Material as listed: PU+Resin
          Scale as listed: 1:4, 1:6
          Option 1: Scale
          Value 1.1: 1/6
          Value 1.2: 1/4
          Option 2: Version
          Value 2.1: Regular
          Value 2.2: EX
          Features as listed: LED flame
          </supplier_listing>

          <supplier_description>
          Line 1: EX: extra ship parts and a second head
          </supplier_description>
        TEXT
      )
      expect(openai_requests.map { |body| openai_text(body) }.join).to include(step(prepared).input["listing"])
      expect(record(prepared).input_fingerprint).to eq(step(prepared).fingerprint)
      # Written down: another digest here, from the cut of the description or the shape of the listing, makes the
      # analyses of version 3 due again, products of the shop included (AGENTS.md, "Changing the model work").
      expect(step(prepared).fingerprint).to eq("865cf546fa9b36206359e6a6d57f38d380ce6c591bb071125c7df163415cd83f")
    end

    it "names nothing the step writes: a concern, its acceptance and the note move no digest" do
      answer(versions_seen: seen, concerns: [ concern ])
      product = listing
      prepared = Imports::Intake.call(product)
      run(product)
      after = step(prepared).fingerprint

      expect(prepared.reload.open_review_reasons).not_to be_empty
      prepared.update_columns(review_reasons: [], notes: [], analysis: nil)
      expect(step(prepared).fingerprint).to eq(after)
    end

    it "moves with a line about the product, an option value or a photo, not with a price in the payment plan" do
      product = listing
      prepared = run(product)

      product.update!(description: payment_plan.sub("239USD", "259USD").sub("$40/40-65USD", "$45/45-70USD"))
      expect(step(prepared).fingerprint).to eq(record(prepared).input_fingerprint)
      expect(step(prepared).alternate_fingerprints).not_to include(record(prepared).input_fingerprint)

      product.update!(description: payment_plan.sub("a second head", "a third head"))
      expect(due(prepared)).to eq("analysis")

      product.update!(description: payment_plan)
      expect(due(prepared)).to be_nil
      prepared.images.first.update!(status: "excluded")
      expect(step(prepared).fingerprint).not_to eq(record(prepared).input_fingerprint)

      prepared.images.first.update!(status: "approved")
      product.variants.last.update!(options: { "Version" => "DX", "Scale" => "1/4" })
      expect(step(prepared).fingerprint).not_to eq(record(prepared).input_fingerprint)
    end

    it "leaves the supplier's description as it was" do
      product = listing
      expect { run(product) }.not_to change { product.reload.attributes.slice("description", "features", "original_title") }
    end
  end

  # The digests of the step's input as main at aaaaa39 recorded them for
  # these listings, before anything of #98 was changed: a record of that code
  # holds, so the deploy asks no model by itself, except as said below.
  describe "a deploy over the records of version 2" do
    let(:recorded) do
      {
        "no options" => "2b1f8f5ecabdd4a089235786bf063801dd66f935e5a922f9ac12636cbdbc9802",
        "two options and a payment plan of more than 2,500 characters" => "43eb2e0b8416f63fe45f9b65330c0465ac57b3a6965b99208eb076ccd026ac76",
        "every field version 2 could name" => "dc5bf0a8e7e159844dc88db6aeeb9d06c3925863b22c5b14a0cb5e57649cc1f6",
        "no variant" => "75a0c858d81ce1d025e7da08dd504586011b534cf6168a872a9decec47f3fb0f"
      }
    end
    let(:old) { recorded.fetch("two options and a payment plan of more than 2,500 characters") }

    # The product as version 2 left it: the record with that code's digest, the answer without the new field, and no
    # answer of version 3 in the cache.
    def as_version_2_left_it(prepared, digest = old)
      record(prepared).update_columns(input_fingerprint: digest)
      prepared.update_columns(analysis: prepared.analysis.except("versions_seen"))
      AiResult.where(purpose: "product_analysis").delete_all
      openai_requests.clear
      prepared.reload
    end

    def waiting(**changes)
      answer(concerns: [ concern ], **changes)
      as_version_2_left_it(run(listing))
    end

    {
      "no options" => { variants: [ { variant_key: "v0", name: "Deluxe" } ], description: "Messmer the Impaler <b>with</b> LED flame." },
      "two options and a payment plan of more than 2,500 characters" => {},
      # The one pin that has each line of version 2's block: without a product type, dropping its line would go unseen.
      "every field version 2 could name" => { product_type: "Statue" },
      "no variant" => { variants: [], description: nil }
    }.each do |name, attributes|
      it "makes nothing due for a listing with #{name}" do
        prepared = as_version_2_left_it(run(listing(**attributes)), recorded.fetch(name))

        expect(step(prepared).alternate_fingerprints).to eq([ recorded.fetch(name) ])
        expect(due(prepared)).to be_nil
        expect(run(prepared)).to have_attributes(state: prepared.state)
        expect(openai_requests).to be_empty
        expect(record(prepared).input_fingerprint).to eq(recorded.fetch(name))
      end
    end

    # The two shapes are two digests wherever the listing has an option or a description: only then has version 3
    # something else to read. A listing with neither offers no version, so its concern is none of #98's: its record is
    # the present one, and it is not asked again by itself.
    it "is over another shape, except for a listing with neither an option nor a description" do
      expect(step(run(listing)).fingerprint).not_to eq(old)

      answer(concerns: [ "The photos show another character." ])
      bare = as_version_2_left_it(run(listing(variants: [], description: nil, external_id: "bare", studio: "Singularity Studio")), recorded.fetch("no variant"))
      expect(step(bare).fingerprint).to eq(recorded.fetch("no variant"))
      expect(due(bare)).to be_nil
    end

    it "pins every line of version 2's listing" do
      labels = Ai::Prompts::ProductAnalysis.listing_v2(listing(product_type: "Statue")).lines[1..-2].map { |line| line[/\A[^:]+/] }

      expect(labels).to eq([
        "Title", "Studio", "Franchise as listed", "Character as listed", "Product type as listed", "Material as listed", "Scale as listed", "Variants", "Features as listed",
        "Description"
      ])
    end

    it "asks a product once more that waits for a person because of a concern and is not in the shop" do
      prepared = waiting
      expect(prepared.state).to eq("review")
      expect(step(prepared).alternate_fingerprints).to eq([])
      expect(due(prepared)).to eq("analysis")

      answer(versions_seen: seen)
      openai_requests.clear
      run(prepared)

      expect(analyses).to eq(1)
      expect(prepared.reload).to have_attributes(state: "ready", review_reasons: [])
      expect(codes(prepared.notes)).to include("versions_in_photos")
      expect(due(prepared)).to be_nil
    end

    it "does not ask a third time where the concern stays" do
      prepared = waiting
      run(prepared)

      expect(analyses).to eq(1)
      expect(prepared.reload.state).to eq("review")
      expect(review_codes(prepared)).to eq(%w[model_concerns])
      expect(due(prepared)).to be_nil
      openai_requests.clear
      run(prepared)
      expect(openai_requests).to be_empty
    end

    it "asks whatever the concern says: the step reads no concern's text" do
      answer(concerns: [ "The photos show another character." ])
      prepared = as_version_2_left_it(run(listing))

      expect(due(prepared)).to eq("analysis")
    end

    it "leaves a product of the shop alone, with an open concern too" do
      prepared = waiting
      prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7101", origin: "created", linked_by: admin)

      expect(step(prepared).alternate_fingerprints).to eq([ old ])
      # The link itself moves the input of image_order alone, which asks nothing about a product the shop has.
      expect(run(prepared).open_review_reasons).not_to be_empty
      expect(due(prepared)).to be_nil
      expect(openai_requests).to be_empty
      expect(record(prepared).input_fingerprint).to eq(old)
    end

    it "leaves a product alone whose concern a person accepted" do
      prepared = waiting
      Imports::Decisions.new(prepared, by: admin).finish_review

      expect(prepared.reload.state).to eq("ready")
      expect(due(prepared)).to be_nil
    end

    it "leaves an excluded product alone, and one a person holds" do
      excluded = waiting(product_type: "plush")
      expect(excluded).to have_attributes(state: "excluded")
      expect(codes(excluded.open_review_reasons)).to eq(%w[model_concerns])
      expect(due(excluded)).to be_nil

      answer(concerns: [ concern ])
      held = as_version_2_left_it(run(listing(external_id: "held", studio: "Other Studio")), "0" * 64)
      Imports::Decisions.new(held, by: admin).pause
      expect(due(held)).to be_nil
    end

    # Whatever keeps the product back besides: the concern is what a person would have to read.
    { "failed" => { status: "failed", attempts: 99 }, "waiting" => { status: "blocked", blocked_reason: "ai_budget" } }.each do |state, stopped|
      it "asks a product once more that is #{state} and has an open concern" do
        prepared = waiting
        prepared.steps.find_by!(name: "translation").update!(stopped)
        Imports::State.refresh!(prepared)

        expect(prepared).to have_attributes(state: state)
        expect(codes(prepared.open_review_reasons)).to eq(%w[model_concerns])
        expect(due(prepared)).to eq("analysis")
      end
    end

    it "asks a paused product with an open concern once a person released it" do
      prepared = waiting
      decisions = Imports::Decisions.new(prepared, by: admin)
      decisions.pause
      expect(due(prepared)).to be_nil

      decisions.release
      expect(due(prepared)).to eq("analysis")
      run(prepared)
      expect(analyses).to eq(1)
      expect(due(prepared)).to be_nil
    end

    it "asks nothing again about a product whose analysis the model refused" do
      stub_openai_pipeline("product_analysis" => openai_http(openai_refusal))
      prepared = run(listing)
      record(prepared).update_columns(input_fingerprint: old)
      openai_requests.clear

      expect(codes(prepared.open_review_reasons)).to include("analysis_refused")
      expect(described_class.waits_for_concern?(prepared)).to be(false)
      expect(due(prepared)).to be_nil
    end

    it "asks a product of the shop with the present question once its listing changed, as it was asked before" do
      product = listing
      prepared = as_version_2_left_it(run(product))
      prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7101", origin: "created", linked_by: admin)
      run(prepared)
      expect(openai_requests).to be_empty

      product.update!(description: payment_plan.sub("a second head", "a third head"))
      run(prepared.reload)
      expect(analyses).to eq(1)
      expect(AiRequest.where(purpose: "product_analysis").order(:id).last.prompt_version).to eq("3")
    end

    it "leaves a product alone that waits for another reason than a concern of the analysis" do
      answer(product_type: "bust")
      prepared = as_version_2_left_it(run(listing))
      expect(review_codes(prepared)).to eq(%w[product_type_unclear])
      expect(due(prepared)).to be_nil

      prepared.update_columns(review_reasons: [ { "code" => "model_concerns", "step" => "identity", "detail" => concern } ])
      expect(due(prepared)).to be_nil
    end

    it "waits while model work is off, without a request, and is asked once it is on" do
      prepared = waiting
      run(prepared, model: false)

      expect(record(prepared)).to have_attributes(status: "blocked", blocked_reason: "ai_disabled")
      expect(openai_requests).to be_empty
      expect(Imports::Pipeline.new(prepared.reload, ai_blocker: "ai_disabled").due_step).to be_nil
      expect(due(prepared)).to eq("analysis")
    end

    # #120: a run in which a step the analysis requires could not run made its record wait. The record of
    # version 2 holds across that: before, the next run asked with the present question and paid for it.
    it "holds across a wait for the content review: nothing is asked once the review is done" do
      prepared = as_version_2_left_it(run(listing))
      prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7102", origin: "created", linked_by: admin)
      before = record(prepared).attributes.except("updated_at")
      run(prepared, model: false, force: %w[image_review])
      expect(record(prepared)).to have_attributes(status: "blocked", blocked_reason: "waiting_for_image_review", input_fingerprint: old)
      AiResult.where.not(purpose: "content_review").delete_all
      openai_requests.clear

      run(prepared.reload)

      expect(openai_requests).to be_empty
      expect(record(prepared).attributes.except("updated_at")).to eq(before)
      expect(prepared.reload.analysis).not_to have_key("versions_seen")
      expect(due(prepared)).to be_nil
    end

    it "asks again where what a record read changed, with the present question" do
      product = listing
      prepared = as_version_2_left_it(run(product))
      product.update!(description: payment_plan.sub("a second head", "a third head"))

      expect(due(prepared)).to eq("analysis")
      run(prepared)
      expect(record(prepared).input_fingerprint).to eq(step(prepared).fingerprint)
    end
  end

  it "writes neither the answer nor the supplier's text into the log" do
    lines = []
    allow(EventLog).to receive(:write) { |_level, event, context| lines << { event: event, **context }.to_json }
    answer(versions_seen: seen, concerns: [ concern ])

    run(listing)

    expect(lines.join("\n")).to include("ai.request", "import.prepared")
    expect(lines.join("\n")).not_to include("ship", "Regular and Ex", "Messmer")
  end

  # What the model saw of the versions decides nothing: only the question, its task, the step that writes the note and
  # the free comparison of the answers (bin/rails imports:concerns) name the field.
  it "is the only reader of versions_seen beside the question, its task and the comparison" do
    named = Dir[Rails.root.join("{app,lib}/**/*.{rb,erb,js,rake}")].select { |file| File.read(file).include?("versions_seen") }

    expect(named.map { |file| Pathname(file).relative_path_from(Rails.root).to_s }).to match_array(%w[
      app/services/ai/prompts/product_analysis.rb app/services/ai/tasks/analyze_product.rb app/services/imports/steps/analyze.rb
      app/services/imports/concern_evidence.rb lib/tasks/imports.rake
    ])
  end
end
