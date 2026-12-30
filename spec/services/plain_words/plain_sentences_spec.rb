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

  it "tells what to set where a discount got no answer, and that a run after a stock write in doubt only ended discounts" do
    said = ->(code, detail) { PlainWords::Pushes.call([ { "code" => code, "detail" => detail } ], prepared: nil).first.sentences.map(&:to_s).join(" ") }
    lost = "sku-1: the run sent the price 1470.00 and %s, got no answer, and the shop has 1.00 and no compare-at price, which is neither that nor what it had before (1520.00 and no compare-at price): nothing is overwritten."

    expect(said.call("discount_changed_in_shop", format(lost, "the compare-at price 1520.00"))).to include("The shop did not answer when the app wrote the discount of sku-1", "Set them in Shopify to 1470.00 and 1520.00 (crossed out), or, without the discount, to 1520.00 and no crossed-out price.")
    expect(said.call("discount_changed_in_shop", format(lost, "no compare-at price"))).to include("Set the price in Shopify to 1470.00 and take the crossed-out one out.")
    expect(said.call("prices_wait", Shopify::Maintenance::ENDS_ALONE_DETAIL)).to include("it only ended the discounts that are over").and(satisfy { |text| text.exclude?("in the way") })
  end

  it "is written down in the docs as the page says it where pushes are switched on" do
    { PlainWords::Reasons => "IMPORT.md", PlainWords::Pushes => "SHOPIFY.md" }.each do |reader, file|
      written = Rails.root.join("docs", file).read[/^### What a person reads$.*?(?=^##)/m].lines(chomp: true).select { |line| line.start_with?("| `") }
      expect(written).to eq(with_env("SHOPIFY_ADMIN_PUSH_ENABLED" => "true") { PlainWordsExamples.rows(reader) }), "docs/#{file}: write the rows of PlainWordsExamples.rows(#{reader}) anew"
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
    [ *findings, *with_env("SHOPIFY_ADMIN_PUSH_ENABLED" => "true") { findings } ].each do |finding|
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

  # One code, a sentence per reason (#117; Shopify::ReleasedLines).
  it "says for each reason why the lines of the letters are not added, and what to do" do
    {
      "The lines of the letters are not added: the shop has the description in \"nl\" too, and the app has no lines in it. That text would be outdated." =>
        "The lines of the letters are not added, because the shop also has this description in \"nl\", and the app has no lines in that language. Write the lines in Shopify yourself, in every language.",
      "The lines of the letters cannot be added to the German description: it belongs to an earlier English one. Bring it up to date in Shopify, with these lines: A: Tokomaki; B: Sufolaki" =>
        "The German description in the shop belongs to an earlier English one, so the lines of the letters are not added to it. Bring it up to date in Shopify, with these lines: A: Tokomaki; B: Sufolaki.",
      "The lines of the letters are not added: the app sent the lines to the shop's German text before, and it does not have them. Take the release back and release them anew." =>
        "The app added the lines to the German description before, and they are not there now, so nothing is added. If you want them there, take the release back under \"What the letters stand for\" and release them again.",
      "The lines of the letters are not added: the shop's English description is not empty, but no word of it can be read (\"<p>&nbsp;</p>\")." =>
        "The lines of the letters are not added, because the shop's description has only empty code and no words. Write a description in Shopify. Or empty it there completely, its HTML too: the next push then adds the one of this page.",
      "The lines of the letters are not added: the shop's French text lists versions or names a letter already, and its English one does not." =>
        "The lines of the letters are not added, because the shop's French description names a letter already and the English one does not. Write the lines in Shopify yourself, in every language.",
      "The lines of the letters are not added: the end of the shop's English text is not closed, so nothing can be added behind it." =>
        "The lines of the letters are not added: the end of the shop's English text is not closed, so nothing can be added behind it. Write them in Shopify yourself, in every language."
    }.each do |detail, sentence|
      expect(said(PlainWords::Pushes.call([ { "code" => "version_lines_not_added", "detail" => detail } ], prepared: prepared).first)).to eq(sentence)
    end
  end

  it "says that another product was linked, where the released lines themselves did not change" do
    entry = { "code" => "version_lines_release_outdated", "detail" => "The released lines of the letters are not added: The product was linked to another product of the shop after they were released." }

    expect(said(PlainWords::Pushes.call([ entry ], prepared: prepared).first)).to start_with("This product was linked to another product of the shop after").and end_with("release them again.")
  end

  it "sends nobody to a push for lines no push can add" do
    lines = { "code" => "draft_incomplete", "detail" => "The draft still lacks version_lines, and no push can add them now: a note says why." }
    others = { "code" => "draft_incomplete", "detail" => "The draft still lacks media: push it first. A draft is activated once nothing is missing." }
    by_hand = "The draft in the shop lacks the lines of the letters you released, and a push cannot add them now. The other sentence about the lines says why. Do that, or take the release back under \"What the letters stand for\"."

    expect(said(PlainWords::Pushes.call([ lines ], prepared: prepared).first)).to eq(by_hand)
    expect(said(PlainWords::Pushes.call([ lines, others ], prepared: prepared).first)).to start_with(by_hand).and include("still lacks the images")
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

  # A dry run only looks (#118, review): what it finds gets into the shop by the write it offers.
  describe "a wait that ends with a write" do
    around { |example| with_env("SHOPIFY_ADMIN_PUSH_ENABLED" => "true") { example.run } }

    # What the reading itself settles: what was in the way of a dry run, and
    # the variants it pairs again (Stock::Mapping).
    READING_ENDS = %w[not_ready review_open stock_undecided shop_not_read skus_not_read scopes_missing not_a_draft draft_differs images_not_ready images_processing stock_not_recorded].freeze

    it "names that write, and never the dry run alone" do
      reading = findings.select { |finding| finding.sentences.any? { |sentence| sentence.todo.to_s.match?(/\(dry run\)"\.\z/) } }.map(&:code).uniq

      expect(reading - READING_ENDS).to eq([])
    end

    it "names the write of the kind of push it stands at" do
      said = lambda do |action|
        PlainWords::Pushes.call([ { "code" => "preview_outdated", "detail" => "" } ], push: ShopPush.new(prepared_product: prepared, action: action)).first.sentences.sole.todo
      end

      expect(said.call("create")).to eq("Press \"Read the shop (dry run)\". If it finds something to write, press \"Push into the shop…\" and confirm.")
      expect(said.call(Shopify::Push::ACTIVATE)).to eq("Press \"Check the draft for activation (dry run)\". If it finds something to write, press \"Activate the draft…\" and confirm.")
      expect(said.call(Shopify::Maintenance::MAINTAIN)).to eq(PlainWords.write_stock)
      expect(PlainWords.write_stock).to eq("Press \"Check stock and prices (dry run)\". If it finds something to write, press \"Write the stock and prices…\" and confirm.")
    end
  end

  describe "a text that would say more than is known" do
    def push_said(code, detail, product: prepared) = said(PlainWords::Pushes.call([ { "code" => code, "detail" => detail } ], prepared: product).first)

    it "names no thing where the AI only said that it is another" do
      %w[statue other unclear].each do |type|
        expect(said(reasons(entry("product_type_unclear", "The model sees: #{type} (confidence low).")).first)).to start_with("The AI is not sure that this is a statue. "), type
        expect(said(reasons(entry("not_a_statue", "The model sees: #{type}.")).first)).to eq("In the photos this is not a statue. There is nothing to do."), type
      end
      expect(said(reasons(entry("product_type_unclear", "The model sees: bust (confidence low).")).first)).to include("it may be \"bust\"")
    end

    it "says of each case of a translation what is missing" do
      whole = said(reasons(entry("translation_incomplete", "Incomplete: de, fr.")).first)
      line = said(reasons(entry("translation_incomplete", PlainWordsExamples::REASONS["translation_incomplete"].last)).first)

      expect(whole).to start_with("There is no German and no French text: the AI's translation was not complete.")
      expect(line).to start_with("In German there are no words yet for what A (\"with wings\") stands for, so customers read the English ones.")
      expect(line).not_to include("There is no German text")
    end

    it "names nobody where the stored text does not say which variant is meant" do
      text = "Version: \"Regular\", \"Deluxe\" name editions of the shop, \"C\" does not: a person sets the editions."

      expect(variant_texts(text)).to eq("The edition of the option \"Version\" is not clear. Choose the edition of each variant under \"Variants & pricing\".")
      expect(variant_texts("#{text} \"C\" has no edition, which other variants have.")).to eq("\"C\" has no edition, but other variants have one. Choose its edition under \"Variants & pricing\".")
    end

    it "counts a SKU as a person's only at the variant whose SKU the other statue has" do
      product = build(:prepared_product, state: "review")
      product.variants.build(variant_key: "a", sku: "studio-a")
      product.variants.build(variant_key: "b", sku: "studio-b", locked_fields: [ "sku" ])
      taken = ->(sku) { push_said("sku_of_other_statue", "\"Some Statue\" (ACTIVE, gid://shopify/Product/1) has the SKU #{sku}, and a@example.com said it is another statue: this product needs a SKU of its own.", product: product) }

      expect(taken.call("studio-a")).to end_with("Press \"Prepare again\": it then gets a SKU of its own.")
      expect(taken.call("studio-b")).to end_with("You set the SKU yourself: change it under \"Variants & pricing\".")
    end

    it "asks for a title of one's own where the title is taken, and for a SKU where the SKU is" do
      title = "The title is that of another statue, and so is every numbered one up to 9.0."
      sku = "The SKU is already in use: studio-messmer (prepared product 0), and so is every numbered one up to 9.0."

      expect(said(reasons(entry("sku_incomplete", title)).first)).to end_with("Enter a title of your own in the field \"Title\" and save.")
      expect(said(reasons(entry("sku_incomplete", sku)).first)).to end_with("Enter a SKU of your own under \"Variants & pricing\".")
    end

    it "quotes a person's words with their own quotation marks inside" do
      expect(said(reasons(entry("manual_review", "The \"second\" photo.")).first)).to include("\"The 'second' photo\".")
    end

    it "says who or what stopped a push, and whether something was sent" do
      expect(push_said("push_not_confirmed", "owner@example.com is not an administrator any more. Nothing was sent.")).to start_with("The person who confirmed this is no longer an administrator, so nothing was sent.")
      expect(push_said("product_busy", "Another run is at this product. Nothing was read.")).to eq("Something else was working on this product, so nothing was read. Wait a minute, then press \"Read the shop (dry run)\".")
    end
  end
end
