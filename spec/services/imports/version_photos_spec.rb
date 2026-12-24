require "rails_helper"

# The photos as the third source of what a letter stands for (owner,
# 2026-12-23, #117; docs/IMPORT.md, "The photos as a source"): when the step
# "version_lines" asks a model, what it makes of the answer, and when it
# does not ask. The checks of an answer: spec/services/ai/tasks/describe_versions_spec.rb.
RSpec.describe "What the photos say a letter stands for" do
  include ShopifyHelpers

  let(:supplier) { create(:fnc_supplier) }
  let(:said) { { "A" => "red dress", "B" => "blue dress" } }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    store_shop_values(editions: %w[A B C Combo Regular Deluxe], colours: %w[Red Blue])
    stub_openai_pipeline("version_lines" => ->(body) { openai_version_lines(body, said) })
  end

  def listing(values, external_id: "photos", **changes)
    supplier_listing(
      supplier: supplier, original_title: "【PRE-ORDER】Some Studio 1:6 Pair #{external_id}", franchise: "Elden Ring", character: "Pair #{external_id}", studio: "Some Studio",
      scale: "1:6", release_date: Date.new(2027, 6, 30), release_date_precision: "day", images: 3, external_id: external_id,
      variants: values.each_with_index.map { |value, index| { variant_key: "v#{index}", name: value, options: { "Version" => value }, full_price: BigDecimal("300") } }, **changes
    )
  end

  def run(product, **options) = prepare(product, **options).prepared.reload
  def record(prepared) = prepared.steps.reload.find_by(name: "version_lines")
  def rows(prepared) = prepared.version_lines.reload.to_h { |row| [ row.label, [ row.text, row.source, row.origin_of("text") ] ] }
  def note(prepared) = prepared.reload.notes.detect { |entry| entry["code"] == "version_lines_missing" }
  def due(prepared, ai_blocker: nil) = Imports::Pipeline.new(PreparedProduct.find(prepared.id), ai_blocker: ai_blocker).due_step
  def decisions(prepared) = Imports::Decisions.new(prepared.reload, by: "owner@example.com")
  def questions = asked.count("version_lines")
  def in_shop(prepared) = prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7001", origin: "created", title: prepared.title, linked_by: "owner@example.com")

  let(:bare) { listing(%w[A B]) }
  let(:from_photos) { { "A" => [ "red dress", "photos", "model" ], "B" => [ "blue dress", "photos", "model" ] } }

  it "writes a line per letter, marked as the model's, with its photos, and the product is ready without a note" do
    prepared = run(bare)

    expect(rows(prepared)).to eq(from_photos)
    expect(prepared.version_lines.first.details).to eq("option" => "Version", "value" => "A", "photos" => [ prepared.images.first.sha256 ], "identified_by" => "label")
    expect(record(prepared).details["lines"]).to eq("A" => "photos", "B" => "photos")
    expect(note(prepared)).to be_nil
    expect(prepared).to have_attributes(state: "ready", review_reasons: [])
    expect(questions).to eq(1)
    expect(due(prepared)).to be_nil
  end

  it "gives the lines to the description of a new product, translated with it" do
    prepared = run(bare)
    read_shop_references
    plan = Shopify::ProductPlan.call(prepared)

    expect(plan.product["descriptionHtml"]).to end_with("<ul>\n  <li>A: red dress</li>\n  <li>B: blue dress</li>\n</ul>")
    translation = openai_requests.detect { |body| openai_schema(body) == "translation" }
    expect(translation_labels(translation)).to eq([ [ "A", "red dress" ], [ "B", "blue dress" ] ])
    expect(prepared.version_lines.first.translation("de")).to eq("red dress")
  end

  it "shows approved photos only" do
    product = listing(%w[A B])
    stub_openai_pipeline(
      "content_review" => ->(body) { openai_review(review_numbers(body).index_with { |number| number == 2 ? [ "excluded", "exposed_genitals" ] : "approved" }) },
      "version_lines" => ->(body) { openai_version_lines(body, { "A" => { "sets_apart" => "red dress", "photos" => [ 1 ] }, "B" => { "sets_apart" => "blue dress", "photos" => [ 2 ] } }) }
    )
    prepared = run(product)

    expect(openai_images(openai_requests.detect { |body| openai_schema(body) == "version_lines" }).size).to eq(2)
    # The second photo shown is the third of the gallery.
    expect(prepared.version_lines.map { |row| row.details["photos"] }).to eq([ [ prepared.images.first.sha256 ], [ prepared.images.third.sha256 ] ])
  end

  describe "the supplier's words come first" do
    it "asks nothing where they name every letter" do
      prepared = run(listing([ "A: Tokomaki", "B: Sufolaki" ]))

      expect(questions).to eq(0)
      expect(record(prepared).details).not_to have_key("photos")
    end

    it "fills only the letter they leave open" do
      said["A: Tokomaki"] = "red dress"
      prepared = run(listing([ "A: Tokomaki", "B" ]))

      expect(rows(prepared)).to eq("A" => %w[Tokomaki option supplier], "B" => [ "blue dress", "photos", "model" ])
    end

    it "gives way once they name the letters, and is not asked again" do
      prepared = run(bare)
      bare.update!(description: "A: Girl in the red kimono\nB: Boy with the wooden sword")
      prepare(prepared)

      expect(rows(prepared)).to eq("A" => [ "Girl in the red kimono", "description", "supplier" ], "B" => [ "Boy with the wooden sword", "description", "supplier" ])
      expect(questions).to eq(1)
    end

    it "asks nothing where a value states another letter than its variant holds" do
      prepared = run(listing([ "A: Tokomaki", "B: Sufolaki" ]))
      decisions(prepared).correct_variant(prepared.variants.find_by!(variant_key: "v0"), "edition" => "B")
      decisions(prepared).correct_variant(prepared.variants.find_by!(variant_key: "v1"), "edition" => "A")
      prepare(prepared)

      expect(prepared.reload.version_lines_for).to be_empty
      expect(questions).to eq(0)
    end
  end

  it "has no name of the franchise's characters in a line, though the listing does not have it" do
    franchise = Franchise.find_by!(name: "Elden Ring")
    said["A"] = "Malenia outfit"
    expect(rows(run(listing(%w[A B], external_id: "before")))["A"].first).to eq("malenia outfit")
    franchise.characters.create!(name: "Malenia", name_key: Imports::Names.person_key("Malenia"), origin: "manual")

    expect(run(listing(%w[A B], external_id: "after")).version_lines).to be_empty
  end

  describe "a description that speaks of the letter without one clear text" do
    let(:two_texts) { "A: Girl in the red kimono\nA: Girl in the green kimono" }

    it "is not weighed against the photos: they are not asked, and the note says why" do
      prepared = run(listing(%w[A B], description: two_texts))

      expect(questions).to eq(0)
      expect(prepared.version_lines_for).to be_empty
      expect(note(prepared)["detail"]).to include("the photos are not asked, because its lines labelled A give no one clear text. Write the lines")
      expect(prepared.state).to eq("ready")
      expect(Imports::VersionLineEvidence.new.counts.ask).to eq(0)
    end

    it "takes back what the photos said before" do
      prepared = run(bare)
      bare.update!(description: two_texts)
      prepare(prepared)

      expect(prepared.reload.version_lines_for).to be_empty
      expect(questions).to eq(1)
    end

    it "is no obstacle where the labelled lines list parts, or a person wrote the letter's line" do
      run(listing(%w[A B], description: "A) Figure body\nB) Base\nC) Effect parts", external_id: "parts"))
      expect(questions).to eq(1)

      prepared = run(listing(%w[A B], description: two_texts, external_id: "person"))
      decisions(prepared).correct_version_lines("A" => "Girl in red")
      prepare(prepared)
      expect(questions).to eq(2)
      expect(prepared.reload.version_lines_for).to eq([ [ "A", "Girl in red" ], [ "B", "blue dress" ] ])
    end
  end

  describe "an answer that does not hold" do
    let(:said) { { "A" => "red dress", "B" => { "sets_apart" => "blue dress", "certainty" => "medium" } } }

    it "is no line for any letter: a note with the reason, nothing waits, and it is not asked again" do
      prepared = run(bare)

      expect(prepared.version_lines).to be_empty
      expect(note(prepared)["detail"]).to include("and the photos do not settle it (the model was not sure of what the photos show). Write the lines")
      expect(prepared).to have_attributes(state: "ready", review_reasons: [])
      expect(due(prepared)).to be_nil
      expect(prepare(prepared).ran).to be_empty
      prepare(prepared, force: %w[version_lines])
      expect(questions).to eq(1)
    end

    it "takes the lines of an earlier answer back once the photos are others" do
      said["B"] = "blue dress"
      prepared = run(bare)
      expect(rows(prepared)).to eq(from_photos)

      said["B"] = { "sets_apart" => "blue dress", "certainty" => "low" }
      create(:product_image, product: bare, position: 3)
      prepare(prepared)

      expect(questions).to eq(2)
      expect(rows(prepared).values.map(&:first)).to eq([ nil, nil ])
      expect(prepared.reload.version_lines_for).to be_empty
    end
  end

  it "makes no line of a failure: the step fails, is tried again, and writes the lines then" do
    answers = [ openai_http(openai_error, status: 400) ]
    stub_openai_pipeline("version_lines" => ->(body) { answers.shift || openai_version_lines(body, said) })
    prepared = run(bare)

    expect(record(prepared).status).to eq("failed")
    expect(prepared.version_lines).to be_empty
    prepare(prepared)
    expect(rows(prepared)).to eq(from_photos)
    expect(prepared.reload.state).to eq("ready")
  end

  describe "a person's line" do
    it "is kept beside the other letter's, and nobody is asked again, also with model work off" do
      prepared = run(bare)
      decisions(prepared).correct_version_lines("A" => "crimson gown")
      expect(due(prepared)).to eq("version_lines")
      prepare(prepared, model: false)

      expect(record(prepared).status).to eq("succeeded")
      expect(rows(prepared)).to eq("A" => [ "crimson gown", "photos", "manual" ], "B" => [ "blue dress", "photos", "model" ])
      expect(questions).to eq(1)

      decisions(prepared).unlock_version_line("A")
      prepare(prepared, model: false)
      expect(rows(prepared)).to eq(from_photos)
      expect(questions).to eq(1)
    end

    it "takes the other letter's line with it where it has the same words: the two would not be told apart" do
      prepared = run(bare)
      decisions(prepared).correct_version_lines("A" => "Blue dress")
      prepare(prepared)

      expect(prepared.reload.version_lines_for).to eq([ [ "A", "Blue dress" ] ])
      expect(note(prepared)["detail"]).to include("what B stands for", "a version would have the words of another letter")
    end

    it "for every letter leaves nothing to ask" do
      prepared = run(bare, model: false)
      %w[A B].each { |label| prepared.version_lines.create!(label: label, text: "Mine #{label}", locked_fields: %w[text], field_origins: { "text" => "manual" }) }
      prepare(prepared)

      expect(questions).to eq(0)
    end
  end

  describe "when it is not asked yet" do
    it "waits for model work with a new product, which is not ready meanwhile, and asks once it may" do
      prepared = run(bare)
      record(prepared).destroy!
      PreparedVersionLine.delete_all
      AiResult.delete_all
      prepare(prepared, model: false)

      expect(record(prepared)).to have_attributes(status: "blocked", blocked_reason: "ai_disabled")
      expect(prepared.reload.state).to eq("waiting")
      expect(due(prepared, ai_blocker: "ai_disabled")).to be_nil
      expect(due(prepared)).to eq("version_lines")
      prepare(prepared)
      expect(rows(prepared)).to eq(from_photos)
      expect(prepared.reload.state).to eq("ready")
    end

    # A ready product with the step still to run, as a deploy finds it.
    def found_ready
      prepared = run(bare)
      record(prepared).destroy!
      PreparedVersionLine.delete_all
      AiResult.delete_all
      prepared
    end

    it "does not wait for the product's own budget: a note, nothing is due, and a later run asks" do
      prepared = found_ready
      with_env("AI_MAX_COST_PER_PRODUCT_USD" => "0.000001") { prepare(prepared) }

      expect(record(prepared).status).to eq("succeeded")
      expect(note(prepared)["detail"]).to include("the photos do not settle it (this product's budget for model work is used up)")
      expect(prepared.reload.state).to eq("ready")
      expect(due(prepared)).to be_nil
      expect(Imports::VersionLineEvidence.new.counts.ask).to eq(0)

      prepare(prepared, force: %w[version_lines])
      expect(rows(prepared)).to eq(from_photos)
    end

    it "waits for the day's budget, which is the next day's again" do
      prepared = found_ready
      with_env("AI_DAILY_BUDGET_USD" => "0.000001") { prepare(prepared) }

      expect(record(prepared)).to have_attributes(status: "blocked", blocked_reason: "ai_budget")
      expect(prepared.reload.state).to eq("waiting")
      prepare(prepared)
      expect(prepared.reload.state).to eq("ready")
    end

    it "is not asked while a photo waits for a person, says so, and is asked once that is decided" do
      stub_openai_pipeline(
        "content_review" => ->(body) { openai_review(review_numbers(body).index_with { |number| number == 2 ? [ "uncertain", "censored_genitals", "a bar" ] : "approved" }) },
        "version_lines" => ->(body) { openai_version_lines(body, said) }
      )
      prepared = run(listing(%w[A B]))
      expect(prepared.images.count(&:manual_review?)).to eq(1)

      expect(questions).to eq(0)
      expect(record(prepared).status).to eq("succeeded")
      expect(note(prepared)["detail"]).to include("a photo waits for a person's decision")

      decisions(prepared).decide_image(prepared.images.detect(&:manual_review?), "excluded")
      expect(prepare(prepared).ran).to include("version_lines")
      expect(rows(prepared)).to eq(from_photos)
    end
  end

  describe "a product the shop has" do
    it "keeps the lines and the record it came with: nothing is due, whether a model may be asked or not" do
      prepared = run(bare)
      in_shop(prepared)
      expect([ nil, "ai_disabled" ].map { |blocker| Imports::Pipeline.new(PreparedProduct.find(prepared.id), ai_blocker: blocker).due?("version_lines") }).to eq([ false, false ])
      prepare(prepared.reload, force: %w[image_order])

      expect([ due(prepared), due(prepared, ai_blocker: "ai_disabled") ]).to eq([ nil, nil ])
      expect(rows(prepared)).to eq(from_photos)
      expect(questions).to eq(1)
    end

    it "keeps them when other photos come and when another line of the listing changes, without a question" do
      prepared = run(bare)
      in_shop(prepared)
      create(:product_image, product: bare, position: 3)
      bare.update!(description: "C: Effect parts")
      prepare(prepared.reload, force: %w[version_lines])

      expect(rows(prepared)).to eq(from_photos)
      expect(questions).to eq(1)
    end

    it "drops them when the letters are on other versions" do
      prepared = run(bare)
      in_shop(prepared)
      prepared.variants.find_by!(variant_key: "v0").update_columns(edition: "B")
      prepared.variants.find_by!(variant_key: "v1").update_columns(edition: "A")
      prepare(prepared.reload)

      expect(prepared.reload.version_lines_for).to be_empty
      expect(questions).to eq(1)
    end

    it "keeps the other letter's line when a version goes, and drops them when one comes that was not compared" do
      prepared = run(bare)
      in_shop(prepared)
      prepared.variants.find_by!(variant_key: "v1").update_columns(status: "withdrawn")
      prepare(prepared.reload, force: %w[version_lines])
      expect(prepared.reload.version_lines_for).to eq([ [ "A", "red dress" ] ])

      prepared.variants.find_by!(variant_key: "v1").update_columns(status: "active")
      create(:product_variant, product: bare, position: 2, variant_key: "v2", name: "C", options: { "Version" => "C" }, full_price: BigDecimal("300"))
      create(:prepared_variant, prepared_product: prepared, variant_key: "v2", edition: "C", position: 2)
      prepare(prepared.reload, force: %w[version_lines])
      expect(prepared.reload.version_lines_for).to be_empty
      expect(questions).to eq(1)
    end

    it "is asked nothing and waits for nothing where its letters have no line, with model work on or off" do
      prepared = run(bare)
      record(prepared).destroy!
      PreparedVersionLine.delete_all
      in_shop(prepared)
      openai_requests.clear

      [ false, true ].each do |model|
        prepare(prepared.reload, model: model, force: %w[version_lines])
        expect(record(prepared).status).to eq("succeeded")
        expect(prepared.reload.state).to eq("ready")
      end
      expect(questions).to eq(0)
      expect(note(prepared)["detail"]).not_to include("photos")
    end

    # As built: a product of the shop is asked about only by a person's
    # button, once, and nothing waits for the answer.
    describe "whose photos a person wants asked" do
      def askable?(prepared) = Imports::Steps::ExplainVersions.askable?(PreparedProduct.find(prepared.id))

      let(:lettered) do
        prepared = run(bare)
        in_shop(prepared)
        PreparedVersionLine.where(prepared_product: prepared).delete_all
        record(prepared).update!(result: record(prepared).result.merge("details" => {}), input_fingerprint: "a" * 64)
        AiResult.where(purpose: "version_lines").delete_all
        prepare(prepared.reload, force: %w[version_lines])
        openai_requests.clear
        prepared.reload
      end

      it "is asked once, on the next run, and its lines are the photos'" do
        expect(prepare(lettered).ran).not_to include("version_lines")
        expect(questions).to eq(0)
        expect(askable?(lettered)).to be(true)

        expect(decisions(lettered).ask_version_photos).to be(true)
        expect(due(lettered)).to eq("version_lines")
        prepare(lettered.reload)

        expect(questions).to eq(1)
        expect(rows(lettered)).to eq(from_photos)
        expect(lettered.reload).to have_attributes(state: "ready", version_photos_asked_at: nil)
        expect([ due(lettered), askable?(lettered) ]).to eq([ nil, false ])
        prepare(lettered.reload, force: %w[version_lines])
        expect(rows(lettered)).to eq(from_photos)
        expect(questions).to eq(1)
        expect { decisions(lettered).ask_version_photos }.to raise_error(Imports::Error, /open letter/)
      end

      it "waits for nothing where the model cannot be asked: noted, and the button may be pressed again" do
        decisions(lettered).ask_version_photos
        prepare(lettered.reload, model: false)

        expect(record(lettered).status).to eq("succeeded")
        expect(lettered.reload).to have_attributes(state: "ready", version_photos_asked_at: nil)
        expect(note(lettered)["detail"]).to include("model work is switched off")
        expect([ due(lettered), askable?(lettered), questions ]).to eq([ nil, true, 0 ])

        decisions(lettered).ask_version_photos
        prepare(lettered.reload)
        expect(questions).to eq(1)
        expect(rows(lettered)).to eq(from_photos)
      end

      it "waits for nothing where the question fails or a budget is used up" do
        budget = "the budget for model work is used up"
        { Ai::ProviderError.new("no") => "the question failed", Ai::BudgetExceededError.allocate.tap { |error| allow(error).to receive_messages(message: "no", limit: :day) } => budget, Http::RequestFailedError.new("no") => "the question failed" }.each do |error, why|
          allow_any_instance_of(Ai::Tasks::DescribeVersions).to receive(:call).and_raise(error)
          decisions(lettered).ask_version_photos
          prepare(lettered.reload)

          expect(record(lettered).status).to eq("succeeded")
          expect(lettered.reload.state).to eq("ready")
          expect(note(lettered)["detail"]).to include("(#{why})")
          expect([ due(lettered), askable?(lettered) ]).to eq([ nil, true ])
        end
      end

      it "stays as it was whatever error the question meets; a supplier that refuses ends the run all the same" do
        { ActiveRecord::StatementInvalid.new("no") => false, RuntimeError.new("no") => false, Http::BlockedError.new("no") => true }.each do |error, refused|
          allow_any_instance_of(Ai::Tasks::DescribeVersions).to receive(:call).and_raise(error)
          decisions(lettered).ask_version_photos
          result = prepare(lettered.reload)

          expect(result.supplier_refused).to be(refused)
          expect(record(lettered).status).to eq("succeeded")
          expect(lettered.reload).to have_attributes(state: "ready", version_photos_asked_at: nil)
          expect(note(lettered)["detail"]).to include("(the question failed)")
          expect([ due(lettered), askable?(lettered) ]).to eq([ nil, true ])
        end
      end

      it "is not offered where the product is held, taken in for its stock, not in the shop, or a photo is undecided" do
        expect(askable?(lettered)).to be(true)
        %w[paused stock_only].each do |hold|
          lettered.update_columns(hold: hold)
          expect(askable?(lettered)).to be(false)
          expect { decisions(lettered).ask_version_photos }.to raise_error(Imports::Error)
        end
        lettered.update_columns(hold: nil)
        image = lettered.images.first
        image.update_columns(status: "manual_review")
        expect(askable?(lettered)).to be(false)
        image.update_columns(status: "approved")
        lettered.shop_product.destroy!
        expect(askable?(lettered)).to be(false)
      end
    end

    it "runs by code alone where its record still waited for a model" do
      prepared = run(bare)
      record(prepared).update!(status: "blocked", blocked_reason: "ai_disabled")
      in_shop(prepared)
      expect(due(prepared, ai_blocker: "ai_disabled")).to eq("version_lines")
      prepare(prepared.reload, model: false)

      expect(record(prepared).status).to eq("succeeded")
      expect(rows(prepared)).to eq(from_photos)
    end
  end

  it "lets the content review look again where a photo is another than the approved one, and then asks" do
    prepared = run(bare)
    record(prepared).destroy!
    AiResult.where(purpose: "version_lines").delete_all
    changed = workspaces_with(files: { bare.images.first.id => "another picture" })
    prepare(prepared, workspaces: changed)

    expect(record(prepared)).to have_attributes(status: "blocked", blocked_reason: "picture_changed")
    prepare(prepared, workspaces: changed)
    expect(record(prepared).status).to eq("succeeded")
    expect(rows(prepared)).to eq(from_photos)
  end

  it "counts what a run would ask, by the step's own word" do
    count = -> { Imports::VersionLineEvidence.new.counts }
    prepared = run(bare)
    run(listing([ "A: Tokomaki", "B: Sufolaki" ], external_id: "named"))
    expect(count.call).to have_attributes(lettered: 2, explained: 2, ask: 0)

    record(prepared).destroy!
    PreparedVersionLine.where(prepared_product: prepared).delete_all
    # Ready now, and its description is translated already: once more with the lines, unless it is among translate.
    expect(count.call).to have_attributes(explained: 1, ask: 1, ask_ready: 1, ask_translate: 1)
    prepared.update_columns(state: "review", copy: nil)
    expect(count.call).to have_attributes(ask: 1, ask_ready: 0, ask_translate: 0)
    prepared.update!(hold: "paused")
    expect(count.call.ask).to eq(0)
    prepared.update!(hold: nil)
    in_shop(prepared)
    expect(count.call).to have_attributes(in_shop: 1, ask: 0)
    expect(questions).to eq(1)
  end
end
