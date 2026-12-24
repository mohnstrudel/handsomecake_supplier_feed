require "rails_helper"

# The lines that say what the versions are, in the shop's other languages
# (#117, the plan's part 3; docs/IMPORT.md, "The languages of a line"): a
# name stays, other words are translated in the call of the description,
# checked by code, and a person's are kept.
RSpec.describe Imports::Steps::TranslateDescription, "with the lines of the versions" do
  include ShopifyHelpers

  let(:supplier) { create(:fnc_supplier) }
  let(:words) { { "with cape" => { "de" => "mit Umhang", "fr" => "avec cape" }, "with broken mask" => { "de" => "mit zerbrochener Maske", "fr" => "avec masque brisé" } } }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    store_shop_values(editions: [ "A", "B", "C", "Combo", "Regular", "Deluxe", "Exclusive", "Exclusive Combo" ] + %w[Regular Exclusive].product(%w[A B]).map { |name| name.join(" ") }, colours: %w[Red Blue])
    pipeline
  end

  def pipeline(translation = ->(body) { openai_translation(body, words) }) = stub_openai_pipeline("translation" => translation)

  def listing(options, external_id: "lines", character: "Tokomaki & Sufolaki", **changes)
    supplier_listing(
      supplier: supplier, original_title: "【PRE-ORDER】Some Studio 1:6 #{character}", franchise: "Elden Ring", character: character, studio: "Some Studio",
      scale: "1:6", release_date: Date.new(2027, 6, 30), release_date_precision: "day", images: 2, external_id: external_id,
      variants: options.each_with_index.map { |values, index| { variant_key: "v#{index}", name: values.values.join(" | "), options: values, full_price: BigDecimal("300") } }, **changes
    )
  end

  def worded(**options) = listing([ { "Version" => "A: with cape" }, { "Version" => "B: with broken mask" } ], **options)
  def named(**options) = listing([ { "Version" => "A: Tokomaki" }, { "Version" => "B: Sufolaki" } ], **options)
  def run(product, **options) = prepare(product, **options).prepared.reload
  def record(prepared) = prepared.steps.reload.find_by(name: "translation")
  def reason(prepared) = prepared.reload.review_reasons.detect { |entry| entry["code"] == "translation_incomplete" }
  def asked = openai_requests.select { |body| openai_schema(body) == "translation" }
  def decisions(prepared) = Imports::Decisions.new(prepared.reload, by: "owner@example.com")
  def due(prepared) = Imports::Pipeline.new(PreparedProduct.find(prepared.id), ai_blocker: nil).due_step
  def input(prepared) = described_class.new(Imports::Context.new(prepared: PreparedProduct.find(prepared.id), product: prepared.supplier_product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil)).input

  it "translates the lines with the description, in one call, and stores them with their lines" do
    prepared = run(worded)

    expect(asked.size).to eq(1)
    expect(translation_lines(asked.sole)).to eq([ "with cape", "with broken mask" ])
    expect(prepared.version_lines_for).to eq([ [ "A", "with cape" ], [ "B", "with broken mask" ] ])
    expect(prepared.version_lines_for("de")).to eq([ [ "A", "mit Umhang" ], [ "B", "mit zerbrochener Maske" ] ])
    expect(prepared.version_lines_for("fr")).to eq([ [ "A", "avec cape" ], [ "B", "avec masque brisé" ] ])
    row = prepared.version_lines.first
    expect(row.translations).to eq("de" => { "text" => "mit Umhang", "of" => "with cape" }, "fr" => { "text" => "avec cape", "of" => "with cape" })
    expect(%w[text translation_de translation_fr].map { |field| row.origin_of(field) }).to eq(%w[supplier model model])
    expect(record(prepared).details).to eq("translated" => %w[de fr], "lines" => %w[A B])
    expect(prepared.translations).to eq(AiHelpers::SAMPLE_TRANSLATION)
    expect(prepared.state).to eq("ready")
    expect(due(prepared)).to be_nil
  end

  it "gives each language of the shop its lines, the labels as they are" do
    prepared = run(worded)
    read_shop_references
    plan = Shopify::ProductPlan.call(prepared)

    expect(plan.product["descriptionHtml"]).to end_with("<h4>Versions</h4>\n<ul>\n  <li>A: with cape</li>\n  <li>B: with broken mask</li>\n</ul>")
    expect(plan.translations.to_h { |translation| [ translation["locale"], translation["descriptionHtml"][%r{<h4>[^<]*</h4>\n<ul>\n  <li>A: .*\z}m] ] }).to eq(
      "de" => "<h4>Versionen</h4>\n<ul>\n  <li>A: mit Umhang</li>\n  <li>B: mit zerbrochener Maske</li>\n</ul>",
      "fr" => "<h4>Versions</h4>\n<ul>\n  <li>A: avec cape</li>\n  <li>B: avec masque brisé</li>\n</ul>"
    )
  end

  it "asks of a product with an extra about the Exclusive alone: the names stay, code joins the set" do
    pipeline(->(body) { openai_translation(body, "Extra Tokomaki Bust" => { "de" => "Zusätzliche Tokomaki-Büste", "fr" => "Buste supplémentaire de Tokomaki" }) })
    prepared = run(listing([ "No", "Extra Tokomaki Bust" ].product(%w[Tokomaki Sufolaki Both]).map { |tier, one| { "DLC" => tier, "Figure" => one } }))

    expect(translation_lines(asked.sole)).to eq([ "Extra Tokomaki Bust" ])
    expect(prepared.version_lines_for("de")).to eq([ %w[A Tokomaki], %w[B Sufolaki], [ "Combo", "A und B" ], [ "Exclusive", "Zusätzliche Tokomaki-Büste" ] ])
    expect(prepared.version_lines_for("fr")).to eq([ %w[A Tokomaki], %w[B Sufolaki], [ "Combo", "A et B" ], [ "Exclusive", "Buste supplémentaire de Tokomaki" ] ])
    expect(record(prepared).details["lines"]).to eq(%w[Exclusive])
  end

  # The deploy: which records hold.
  describe "what asks a model again" do
    it "is the input of before where every line is a name, or no variant has a letter: a record of before holds" do
      plain = listing([ { "Version" => "Regular" }, { "Version" => "Deluxe" } ], external_id: "plain", character: "Plain")
      [ named, plain ].each do |product|
        prepared = run(product)

        expect(input(prepared)).to eq("copy" => prepared.copy, "locked" => false)
        expect(translation_lines(asked.last)).to be_empty
        expect(AiRequest.where(purpose: "translation").last.prompt_version).to eq("1")
        record(prepared).update!(input_fingerprint: Imports::Fingerprint.digest({ "copy" => prepared.copy, "locked" => false }))
        expect(due(prepared)).to be_nil
      end
    end

    it "is a lettered product with a line that is words: one question, once" do
      prepared = run(worded)
      # As it was prepared before the lines were translated.
      record(prepared).update!(input_fingerprint: Imports::Fingerprint.digest({ "copy" => prepared.copy, "locked" => false }), result: { "details" => { "translated" => %w[de fr] }, "review" => [], "exclusion" => [], "notes" => [] })
      prepared.version_lines.each { |row| row.update!(translations: nil, field_origins: { "text" => "supplier" }) }
      AiResult.where(purpose: "translation").delete_all
      expect(due(prepared)).to eq("translation")

      expect { expect(prepare(prepared.reload).ran).to eq(%w[translation]) }.to change { asked.size }.by(1)
      expect(prepared.reload.version_lines_for("de").to_h).to include("A" => "mit Umhang")
      expect(prepare(prepared).ran).to be_empty
    end

    it "is nothing without a description: the shop gets no line then" do
      stub_openai_pipeline("product_copy" => openai_http(openai_refusal))
      prepared = run(worded)

      expect(prepared.copy).to be_nil
      expect(asked).to be_empty
      expect(input(prepared)).not_to have_key("lines")
    end

    it "names the label with the words: two that change places are asked for again, from the cache where they can be" do
      prepared = run(worded)
      before = input(prepared)["lines"]
      prepared.version_lines.find_by!(label: "A").update_columns(text: "with broken mask")
      prepared.version_lines.find_by!(label: "B").update_columns(text: "with cape")

      expect(before).to eq([ [ "A", "with cape" ], [ "B", "with broken mask" ] ])
      expect(input(prepared)["lines"]).to eq([ [ "A", "with broken mask" ], [ "B", "with cape" ] ])
      expect(prepared.reload.version_lines_for("de")).to eq([ [ "A", "with broken mask" ], [ "B", "with cape" ] ])
      prepare(prepared.reload)
      expect(due(prepared)).to be_nil
    end

    it "waits for the lines: a translation is not made of lines the step has not written" do
      expect(described_class.required).to eq(%w[copy version_lines])
      expect(Imports::Pipeline::STEP_NAMES.index("version_lines")).to be < Imports::Pipeline::STEP_NAMES.index("translation")
    end
  end

  it "follows the supplier's words: what was translated of the old ones is shown for no other line, also where the step fails" do
    product = worded
    prepared = run(product)
    product.variants.find_by!(variant_key: "v0").update!(options: { "Version" => "A: with wings" })
    words["with wings"] = { "de" => "mit Flügeln", "fr" => "avec ailes" }

    pipeline(->(_body) { openai_http(openai_error, status: 400) })
    prepare(prepared.reload)
    expect(record(prepared)).to have_attributes(status: "failed")
    expect(prepared.reload.version_lines_for("de")).to eq([ [ "A", "with wings" ], [ "B", "mit zerbrochener Maske" ] ])
    pipeline
    prepare(prepared)
    expect(prepared.reload.version_lines_for("de").to_h["A"]).to eq("mit Flügeln")
  end

  describe "an answer whose lines are not usable" do
    it "keeps the English lines in that language and says so, with the description translated; a person can accept it" do
      pipeline(->(body) { openai_translation(body, words.deep_merge("with cape" => { "de" => "mit Umhang für 99 €" })) })
      prepared = run(worded)

      expect(prepared.translations).to eq(AiHelpers::SAMPLE_TRANSLATION)
      expect(prepared.version_lines_for("de")).to eq([ [ "A", "with cape" ], [ "B", "with broken mask" ] ])
      expect(prepared.version_lines_for("fr").to_h["A"]).to eq("avec cape")
      expect(reason(prepared)).to include(
        "step" => "translation",
        "detail" => "What A and B stand for has no usable German translation: the English words stand there. Write them under \"What the letters stand for\", or accept the finding."
      )
      expect(prepared.state).to eq("review")
      expect(asked.size).to eq(1)

      decisions(prepared).finish_review
      expect(prepared.reload.state).to eq("ready")
    end

    it "ends that wait once a person wrote the lines, without another question" do
      pipeline(->(body) { openai_translation(body, words.deep_merge("with cape" => { "de" => "mit Umhang für 99 €" })) })
      prepared = run(worded)

      decisions(prepared).correct_version_lines({}, "de" => { "A" => "mit Umhang" })
      prepare(prepared.reload)
      expect(reason(prepared)["detail"]).to include("German")
      decisions(prepared).correct_version_lines({}, "de" => { "B" => "mit zerbrochener Maske" })

      expect { prepare(prepared.reload) }.not_to change { asked.size }
      expect(reason(prepared)).to be_nil
      expect(prepared.reload).to have_attributes(state: "ready")
      expect(prepared.version_lines_for("de")).to eq([ [ "A", "mit Umhang" ], [ "B", "mit zerbrochener Maske" ] ])
    end

    it "asks for the description without the lines where the answer with them is refused: the lines cost it nothing" do
      pipeline(->(body) { translation_lines(body).any? ? openai_http(openai_refusal) : openai_translation(body) })
      prepared = run(worded)

      expect(asked.map { |body| translation_lines(body).size }).to eq([ 2, 0 ])
      expect(prepared.translations).to eq(AiHelpers::SAMPLE_TRANSLATION)
      expect(prepared.version_lines_for("de").to_h["A"]).to eq("with cape")
      expect(reason(prepared)["detail"]).to start_with("What A and B stand for has no usable German and French translation")
      expect(prepared.review_reasons.map { |entry| entry["code"] }).to eq(%w[translation_incomplete])
    end

    it "does the same where the answer with them lacks a part of the description, and keeps its lines" do
      pipeline(lambda do |body|
        next openai_translation(body) if translation_lines(body).empty?

        answer = AiHelpers::SAMPLE_TRANSLATION.to_h { |language, text| [ language, text.merge("features" => [], "lines" => translation_lines(body).map { |line| words.dig(line, language) }) ] }
        openai_http(openai_answer(answer))
      end)
      prepared = run(worded)

      expect(prepared.translations).to eq(AiHelpers::SAMPLE_TRANSLATION)
      expect(prepared.version_lines_for("de").to_h["A"]).to eq("mit Umhang")
      expect(prepared.review_reasons).to be_empty
    end

    it "reports a refusal of both as before" do
      pipeline(->(_body) { openai_http(openai_refusal) })
      prepared = run(worded)

      expect(prepared.translations).to be_nil
      expect(prepared.review_reasons.map { |entry| entry["code"] }).to eq(%w[translation_refused])
      expect(asked.size).to eq(2)
    end

    it "asks no second time where there was no line in the question" do
      pipeline(->(_body) { openai_http(openai_refusal) })
      prepared = run(named)

      expect(prepared.review_reasons.map { |entry| entry["code"] }).to eq(%w[translation_refused])
      expect(asked.size).to eq(1)
      expect(AiRequest.where(purpose: "translation").count).to eq(1)
    end
  end

  describe "a person's words" do
    it "are kept in the language they are for, locked alone; the other language goes on" do
      prepared = run(worded)
      decisions(prepared).correct_version_lines({}, "de" => { "A" => "mit rotem Umhang" })
      words["with cape"]["fr"] = "avec une cape"
      AiResult.where(purpose: "translation").delete_all
      prepare(prepared.reload, force: %w[translation])

      expect(prepared.reload.version_lines_for("de").to_h["A"]).to eq("mit rotem Umhang")
      expect(prepared.version_lines_for("fr").to_h["A"]).to eq("avec une cape")
      expect(prepared.version_lines.first.locked_fields).to eq(%w[translation_de])
    end

    it "keep a translation of the description a person wrote: the lines are asked for all the same" do
      prepared = run(worded)
      mine = prepared.translations.deep_merge("de" => { "paragraph" => "Von Hand." })
      decisions(prepared).correct("translations" => mine)
      prepared.version_lines.each { |row| row.update!(translations: nil) }
      prepare(prepared.reload)

      expect(prepared.reload.translations).to eq(mine)
      expect(prepared.version_lines_for("de").to_h["A"]).to eq("mit Umhang")
      expect(record(prepared).details).to eq("locked" => true, "lines" => %w[A B])
      expect(prepared.review_reasons).to be_empty
    end

    it "leave a locked translation without a line to translate as before: nobody is asked" do
      prepared = run(named)
      decisions(prepared).correct("translations" => prepared.translations.deep_merge("de" => { "paragraph" => "Von Hand." }))

      expect { prepare(prepared.reload) }.not_to change { asked.size }
      expect(record(prepared).details).to eq("locked" => true)
    end

    it "for an English line are translated too, and one in another language stays with the English line it is of" do
      prepared = run(worded)
      decisions(prepared).correct_version_lines({}, "de" => { "A" => "mit rotem Umhang" })
      words["with a red cape and hood"] = { "de" => "mit rotem Umhang und Kapuze", "fr" => "avec cape rouge et capuche" }
      decisions(prepared).correct_version_lines("A" => "with a red cape and hood")
      prepare(prepared.reload)

      # The German is of the line before: kept, noted, not sent, until the person says it still fits.
      expect(prepared.reload.version_lines_for("de").to_h["A"]).to eq("with a red cape and hood")
      expect(prepared.version_lines_for("fr").to_h["A"]).to eq("avec cape rouge et capuche")
      expect(prepared.notes.detect { |entry| entry["code"] == "version_lines_outdated" }["detail"]).to eq(
        "A person wrote the line of A (German) for another English line than there is now: it is kept and not sent. Under \"What the letters stand for\", confirm it, change it or unlock it."
      )
      expect(prepared.review_reasons).to be_empty

      decisions(prepared).correct_version_lines({}, "de" => { "A" => "mit rotem Umhang" })
      prepare(prepared.reload)
      expect(prepared.reload.version_lines_for("de").to_h["A"]).to eq("mit rotem Umhang")
      expect(prepared.notes.map { |entry| entry["code"] }).not_to include("version_lines_outdated")
    end

    it "go with the lock, and the model's come back from the cache" do
      prepared = run(worded)
      decisions(prepared).correct_version_lines({}, "de" => { "A" => "mit rotem Umhang" })
      decisions(prepared).unlock_version_line("A", language: "de")

      expect(prepared.reload.version_lines_for("de").to_h["A"]).to eq("with cape")
      expect { prepare(prepared) }.not_to change { asked.size }
      expect(prepared.reload.version_lines_for("de").to_h["A"]).to eq("mit Umhang")
    end
  end

  it "asks nothing of a line a person moved away from: its letter is on other variants, and it is not sent" do
    prepared = run(worded)
    decisions(prepared).correct_version_lines("A" => "with a red cape and hood")
    prepared.variants.find_by!(variant_key: "v0").update!(edition: "C")

    expect(input(prepared)["lines"].map(&:first)).not_to include("A")
  end
end
