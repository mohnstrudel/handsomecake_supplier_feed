require "rails_helper"

# What a person reads for a code (#118; docs/IMPORT.md and docs/SHOPIFY.md,
# "What a person reads"): in plain words what is missing and for which
# variant, and one thing to do. That what a sentence sends to is on the page:
# spec/requests/admin/plain_sentences_spec.rb.
RSpec.describe PlainWords do
  # Words of the code, which no sentence and no label may use.
  CODE_WORDS = /\b(?:digest|fingerprint|metafields?|metaobjects?|references?|maintenance|prepared product|handle|gid|holds?|carr(?:y|ies)|check 1\d|blocker|the plan|due|model|verdicts?|the step)\b|gid:|_/i

  def prepared(**attributes) = build(:prepared_product, state: "review", **attributes)
  def reasons(*entries, product: prepared) = PlainWords::Reasons.call(entries, prepared: product)
  def entry(code, detail, **extra) = { "code" => code, "detail" => detail, "step" => "variants" }.merge(extra.transform_keys(&:to_s))
  def said(finding) = finding.sentences.map(&:to_s).join(" ")
  def variant_texts(*texts) = said(reasons(*texts.map { |text| entry("variant_values_missing", text) }).first)

  examples = PlainWordsExamples::REASONS.map { |code, texts| [ PlainWords::Reasons, code, texts ] } + PlainWordsExamples::PUSHES.map { |code, texts| [ PlainWords::Pushes, code, texts ] }

  # Every finding of the examples, with the stored text and without one.
  define_method(:findings) do
    examples.flat_map do |reader, code, texts|
      problems = [ texts, texts.map { "Something nobody wrote before." }, [ nil ] ].map { |own| own.map { |text| { "code" => code, "detail" => text } } }
      problems.map { |own| reader.call(own, prepared: prepared).first }
    end
  end

  it "has a label, a sentence and an example for every code" do
    expect(PlainWordsExamples::REASONS.keys).to eq(PlainWords::Reasons::LABELS.keys)
    expect(PlainWordsExamples::PUSHES.keys).to eq(PlainWords::Pushes::LABELS.keys)
  end

  it "is written down in the docs as the page says it" do
    { PlainWords::Reasons => "IMPORT.md", PlainWords::Pushes => "SHOPIFY.md" }.each do |reader, file|
      written = Rails.root.join("docs", file).read[/^### What a person reads$.*?(?=^##)/m].lines(chomp: true).select { |line| line.start_with?("| `") }
      expect(written).to eq(PlainWordsExamples.rows(reader)), "docs/#{file}: write the rows of PlainWordsExamples.rows(#{reader}) anew"
    end
  end

  it "knows every code the steps, the plan and the pushes report" do
    known = PlainWords::Reasons::LABELS.keys | PlainWords::Pushes::LABELS.keys
    files = %w[steps/*.rb sku_assignment.rb variant_reading.rb].flat_map { |glob| Rails.root.glob("app/services/imports/#{glob}") } +
            %w[product_plan existing_products completion push maintenance].map { |name| Rails.root.join("app/services/shopify/#{name}.rb") }
    written = files.flat_map { |file| file.read.scan(/(?:\breason\(|\bnote\(|\bblocker\(|Reason\.new\(code:|Problem\.new\(code:)\s*"([a-z_]+)"/) }.flatten.uniq

    expect(written.size).to be > 80
    expect(written - known).to eq([])
  end

  it "says it in short sentences without a word of the code, whatever the stored text is" do
    findings.each do |finding|
      expect(finding.sentences).to be_present, finding.code
      expect(finding.label).not_to match(CODE_WORDS)
      finding.sentences.each do |sentence|
        # What stands in quotation marks is a name: a variant's, a button's, a title's.
        plain = sentence.to_s.gsub(/"[^"]*"/, "…").gsub("products like", "")
        expect(plain).not_to match(CODE_WORDS), "#{finding.code}: #{sentence}"
        expect(sentence.to_s).to end_with(".").or(end_with(".\"")), "#{finding.code}: #{sentence}"
        expect(sentence.to_s).not_to match(/\.\.| \.|  /), "#{finding.code}: #{sentence}"
        # "…" stands for one word; an address or a number is one too.
        plain.split(/(?<=[.:])\s/).each { |part| expect(part.split.size).to be <= 30, "#{finding.code}: #{part}" }
      end
    end
  end

  it "keeps the stored text, the code and the step beside the sentence" do
    finding = reasons(entry("model_concerns", "Base looks cropped | Two figures", step: "analysis")).first

    expect(finding).to have_attributes(code: "model_concerns", details: [ "Base looks cropped | Two figures" ], steps: [ "analysis" ])
  end

  it "names the variants, and what to do about them" do
    {
      "sku_missing" => "\"Regular / 1:6\" has no SKU. Enter it under \"Variants & pricing\".",
      "option_value_missing" => "\"B: Sufolaki\" has no edition, but other variants have one. Choose it under \"Variants & pricing\".",
      "edition_not_in_shop" => "The shop has no editions \"Regular A\" and \"Regular B\". Create them in Shopify with exactly these names, then press \"Read the shop's entries again\". " \
                               "Or choose another edition under \"Variants & pricing\"."
    }.each do |code, sentence|
      problems = PlainWordsExamples::PUSHES.fetch(code).map { |text| { "code" => code, "detail" => text } }
      expect(said(PlainWords::Pushes.call(problems, prepared: prepared).first)).to eq(sentence)
    end
    expect(said(reasons(entry("shipping_cost_required", PlainWordsExamples::REASONS["shipping_cost_required"].first)).first)).to eq(
      "The shipping cost of \"Regular\" is missing, so the app does not know what it costs you. Enter \"Shipping EUR\" of the variant under \"Variants & pricing\"."
    )
  end

  it "gives the general sentence of a code whose stored text it does not know, and a label to a code it does not know" do
    expect(variant_texts("Something nobody wrote before.")).to eq("Edition, colour or scale of the variants is not clear. Choose them under \"Variants & pricing\".")
    expect(reasons(entry("brand_new_code", "…")).first).to have_attributes(label: "Brand new code", says: "Brand new code.")
  end

  describe "the variants" do
    it "says the issue's example as the issue words it" do
      expect(variant_texts("Variant \"Both / No\": DLC and Version each give an edition; a variant has one.")).to eq(
        "\"Both / No\" has no clear edition: both \"DLC\" and \"Version\" could name it. Choose its edition under \"Variants & pricing\"."
      )
    end

    it "says one problem of several variants once, and what only follows from it not at all" do
      text = "Variant \"No | Both\": DLC and Version each give an edition; a variant has one. " \
             "Variant \"Extra Bust | Both\": DLC and Version each give an edition; a variant has one. " \
             "\"No | Both\", \"Extra Bust | Both\" have no edition, which other variants have. \"No | Both\" and \"Extra Bust | Both\" would be alike: 1:6."

      expect(variant_texts(text)).to eq(
        "\"No | Both\" and \"Extra Bust | Both\" have no clear edition: both \"DLC\" and \"Version\" could name it. Choose their editions under \"Variants & pricing\"."
      )
    end

    it "names the exact entry to create, with the variant that needs it" do
      text = "The shop has no edition \"Exclusive B\", which the variant \"Extra Bust | Tokomaki\" would get (\"Tokomaki\" with \"Extra Bust\"). Create the edition \"Exclusive B\" in Shopify and " \
             "read the shop's entries again, or set the edition of this variant yourself. The variants of this listing get these editions together: until then none has one."

      expect(variant_texts(text)).to eq(
        "The shop has no edition \"Exclusive B\", which \"Extra Bust | Tokomaki\" needs. Create the edition \"Exclusive B\" in Shopify, then press \"Read the shop's entries again\". " \
        "Or choose another one under \"Variants & pricing\"."
      )
    end

    it "asks once for the table where several problems are settled in it" do
      text = "\"C\" has no edition, which other variants have. \"A\" and \"B\" would be alike: Regular / 1:6."

      finding = reasons(entry("variant_values_missing", text)).first
      expect(PlainWords.by_todo(finding.sentences)).to eq(
        [ [ [ "\"C\" has no edition, but other variants have one.", "\"A\" and \"B\" would look the same in the shop: both are \"Regular / 1:6\"." ],
            "Choose edition, colour and scale under \"Variants & pricing\", so that no two variants look the same." ] ]
      )
    end

    it "counts the names of a long list" do
      names = ("A".."J").map { |name| "\"#{name}\"" }.join(", ")
      expect(variant_texts("#{names} have no scale, which other variants have.")).to start_with("\"A\", \"B\", \"C\", \"D\", \"E\", and 5 more have no scale")
    end

    it "reads a supplier's words that look like a sentence as a name" do
      expect(variant_texts("Variant \"Big; a variant has one\": DLC and Version each give an edition; a variant has one.")).to start_with("\"Big; a variant has one\" has no clear edition")
    end
  end

  describe "a finding a person may accept" do
    let(:doubt) { entry("few_images_left", PlainWordsExamples::REASONS["few_images_left"].first) }

    it "is sent to \"Finish review\" where that button is on the page, and only there" do
      todo = ->(product) { reasons(doubt, product: product).first.sentences.sole.todo }

      expect(todo.call(prepared)).to eq("Look at the \"Gallery\". If the images that are left are enough, press \"Finish review\".")
      expect(todo.call(prepared(state: "waiting"))).to end_with("you can press \"Finish review\" once the preparation is complete.")
      expect(todo.call(prepared(hold: "paused"))).to eq("Look at the \"Gallery\".")
    end

    it "is offered for what a person may accept, and never for what is missing" do
      # A franchise that is not certain but there: without one it has to be chosen.
      prepared = build(:prepared_product, state: "review", franchise: build(:franchise))
      offered = PlainWordsExamples::REASONS.select { |code, texts| said(reasons(*texts.map { |text| entry(code, text) }, product: prepared).first).include?("Finish review") }.keys

      expect(offered - [ "manual_review" ]).to match_array(Imports::State::ACKNOWLEDGEABLE - [ "manual_review" ])
    end
  end

  it "reads the button of the kind of push it stands at" do
    todo = lambda do |action|
      push = ShopPush.new(prepared_product: prepared, action: action)
      PlainWords::Pushes.call([ { "code" => "preview_outdated", "detail" => "" } ], push: push).first.sentences.sole.todo
    end

    expect(todo.call("create")).to eq("Press \"Read the shop (dry run)\".")
    expect(todo.call(Shopify::Push::ACTIVATE)).to eq("Press \"Check the draft for activation (dry run)\".")
    expect(todo.call(Shopify::Maintenance::MAINTAIN)).to eq("Press \"Check stock and prices (dry run)\".")
  end
end
