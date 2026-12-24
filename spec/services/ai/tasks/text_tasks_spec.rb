require "rails_helper"

# The text-only tasks: description, translations, franchise names.
RSpec.describe Ai::Tasks do
  let(:product) do
    create(:product, :published, original_title: "【PRE-ORDER】Singularity Studio Messmer with LED", studio: "Singularity Studio",
                                 description: "Messmer with LED flame.\nPrice 609 USD.")
  end
  # The lines of the supplier's description code kept (Imports::ListingDescription), as the step gives them.
  let(:lines) { Imports::ListingDescription.new(product.description).lines }
  let(:client) { Ai::Client.new(provider: Ai::Providers::OpenAi.new(api_key: AiHelpers::TEST_API_KEY)) }
  let(:analysis) do
    {
      "franchise" => "Elden Ring", "franchise_confidence" => "high",
      "characters" => [ { "name" => "Messmer", "confidence" => "high" }, { "name" => "Gaius", "confidence" => "low" } ],
      "visual_summary" => "A tall figure with a spear stands on a rocky base.", "features" => [ "LED flame" ]
    }
  end
  let(:paragraph) { Array.new(60, "word").join(" ") }
  let(:copy) { { "heading" => "Messmer the Impaler", "paragraph" => paragraph, "features" => [ "LED flame", "Rocky base" ] } }

  before { seed_ai_prices }

  describe Ai::Tasks::WriteCopy do
    def write(analysis = self.analysis) = described_class.new(client: client, model: "gpt-6-luna").call(product, analysis: analysis, description: lines)

    it "returns heading, paragraph and features, and counts the words itself" do
      stub_openai(openai_http(openai_answer(copy.merge("paragraph" => "  #{paragraph}  ", "features" => [ "LED flame", " ", "Rocky base" ]))))

      result = write

      expect(result.copy).to eq(copy)
      expect(result).to have_attributes(word_count: 60, within_length?: true, cached: false)
      expect(AiRequest.sole).to have_attributes(purpose: "product_copy", product: product)
    end

    it "notices a paragraph that is too short or too long, whatever the model was told" do
      stub_openai(
        openai_http(openai_answer(copy.merge("paragraph" => "Far too short."))),
        openai_http(openai_answer(copy.merge("paragraph" => Array.new(86, "word").join(" "))))
      )

      expect(write).to have_attributes(word_count: 3, within_length?: false)
      expect(write(analysis.merge("visual_summary" => "Another view."))).to have_attributes(word_count: 86, within_length?: false)
    end

    it "writes only about names the analysis was sure of" do
      stub_openai(openai_http(openai_answer(copy)))

      write

      text = openai_text(openai_requests.sole)
      expect(text).to include("Franchise: Elden Ring", "Characters: Messmer", "Studio: Singularity Studio", "What the photos show: A tall figure")
      expect(text).not_to include("Gaius")
      expect(openai_images(openai_requests.sole)).to be_empty
    end

    it "leaves out a franchise the analysis only guessed" do
      stub_openai(openai_http(openai_answer(copy)))

      write(analysis.merge("franchise_confidence" => "low"))

      expect(openai_text(openai_requests.sole)).not_to include("Franchise:")
    end

    # The block of version 2 (#100). A change of it needs another VERSION: the cache key below was computed with it.
    it "sends the built-in request with the lines of the description code kept, and no price" do
      allow(FeedSettings).to receive(:ai_reasoning_effort).and_return("low")
      stub_openai(openai_http(openai_answer(copy)))

      described_class.new(client: client, model: "gpt-6-luna", wording: Ai::Prompts::ProductCopy::BUILT_IN).call(product, analysis: analysis, description: lines, material: "Resin")

      expect(openai_text(openai_requests.sole)).to eq(
        "<product>\nFranchise: Elden Ring\nCharacters: Messmer\nStudio: Singularity Studio\n" \
        "What the photos show: A tall figure with a spear stands on a rocky base.\nFeatures: LED flame\n" \
        "Supplier's title: 【PRE-ORDER】Singularity Studio Messmer with LED\nSupplier's description, line 1: Messmer with LED flame.\n</product>"
      )
      expect(AiRequest.sole).to have_attributes(fingerprint: "efd38e05d23c585c11b818e0ad1414513fec6c58fe7ed609837fcff45e7e7710", prompt_version: "2", model: "gpt-6-luna")
    end

    it "sends the material after the studio where the wording says so, and only there" do
      stub_openai(openai_http(openai_answer(copy)))
      with_material = Ai::Prompts::ProductCopy::BUILT_IN.with(material_in_data: true)

      described_class.new(client: client, model: "gpt-6-luna", wording: with_material).call(product, analysis: analysis, description: lines, material: "Resin")
      described_class.new(client: client, model: "gpt-6-luna", wording: Ai::Prompts::ProductCopy::BUILT_IN).call(product, analysis: analysis, description: lines, material: "PVC")

      sent, unsent = openai_requests.map { |body| openai_text(body) }
      expect(sent).to include("Studio: Singularity Studio\nMaterial: Resin\nWhat the photos show:")
      expect(unsent).not_to include("Material")
      labels = ->(text) { text.lines.drop(1).filter_map { |line| line[/\A([^:]+?)(?:, line \d+)?:/, 1] } }
      expect(labels.call(sent)).to eq(Ai::Prompts::ProductCopy.data_labels(with_material))
      expect(labels.call(unsent)).to eq(Ai::Prompts::ProductCopy.data_labels(Ai::Prompts::ProductCopy::BUILT_IN))
      expect(openai_requests.map { |body| body["instructions"] }.uniq.size).to eq(1)
    end

    # Owner, 2026-12-10 (#42).
    it "is written by the model in use: the one chosen with the text, or AI_CONTENT_MODEL as configured" do
      stub_openai(openai_http(openai_answer(copy)))
      choose = ->(model) { DescriptionInstruction.create!(Ai::Prompts::ProductCopy::BUILT_IN.to_h.merge(model: model, action: "saved", saved_by: "owner@example.com")) }

      described_class.new(client: client).call(product, analysis: analysis, description: lines)
      choose.call("gpt-6.1-terra")
      described_class.new(client: client).call(product, analysis: analysis, description: lines)
      choose.call(nil)
      with_env("AI_CONTENT_MODEL" => "gpt-6.2-sol") { described_class.new(client: client).call(product, analysis: analysis, description: lines) }

      expect(openai_requests.map { |body| body["model"] }).to eq(%w[gpt-6-luna gpt-6.1-terra gpt-6.2-sol])
      expect(openai_requests.map { |body| body["instructions"] }.uniq).to eq([ Ai::Prompts::ProductCopy::BUILT_IN.instructions ])
    end

    it "tells the model to keep prices, dates and stock out of the text" do
      stub_openai(openai_http(openai_answer(copy)))

      write

      expect(openai_requests.sole["instructions"]).to include("No prices, discounts, dates, delivery or stock statements", "55 to 85 words")
    end

    it "reports a refusal without a text" do
      stub_openai(openai_http(openai_refusal))

      expect(write).to have_attributes(refused?: true, copy: nil, word_count: nil, within_length?: false, money_amounts: [])
    end

    it "looks for money amounts in what the model wrote, whatever it was told" do
      stub_openai(
        openai_http(openai_answer(copy.merge("heading" => "Messmer for $609", "features" => [ "LED flame", "Only 609 USD" ]))),
        openai_http(openai_answer(copy.merge("heading" => "Messmer 2.0", "features" => [ "1/6 scale", "Limited to 500 pieces" ])))
      )

      expect(write.money_amounts).to eq([ [ "the heading", "$609" ], [ "feature 2", "609 USD" ] ])
      expect(write(analysis.merge("visual_summary" => "Another view.")).money_amounts).to eq([])
    end

    # Owner, 2026-12-11 (#44): the model that writes the description may see the product's photos.
    describe "with the photos" do
      let(:showing) { Ai::Prompts::ProductCopy::BUILT_IN.with(photos_in_data: true) }
      let(:workspace) { FakeWorkspace.new }

      # The gallery as the content review left it. FakeWorkspace serves "bytes of image <id>" for each image.
      def gallery(statuses)
        statuses.each_with_index.map do |status, index|
          image = create(:product_image, product: product, position: index)
          Ai::Tasks::ReviewGallery::Verdict.new(
            image: image, sha256: Digest::SHA256.hexdigest("bytes of image #{image.id}"), status: status, reasons: [], note: nil,
            basis: "contact_sheet", decided_by: "gpt-6-luna", source: :cache
          )
        end
      end

      def write_showing(verdicts, wording: showing, workspace: self.workspace)
        described_class.new(client: client, model: "gpt-6-luna", wording: wording, workspace: workspace).call(product, analysis: analysis, description: lines, verdicts: verdicts)
      end

      # What each image of a request is: FakeWorkspace writes "rendition <side> of <sha256>" into a rendition's file.
      def photos_in(body) = openai_images(body).map { |part| Base64.decode64(part["image_url"].delete_prefix("data:image/jpeg;base64,")) }

      it "shows the approved images after the product block, the first five in gallery order, and never another" do
        stub_openai(openai_http(openai_answer(copy)))
        verdicts = gallery(%w[excluded approved manual_review approved approved excluded approved approved approved])
        shown = verdicts.select(&:approved?).first(5)

        result = write_showing(verdicts)
        write_showing([], wording: Ai::Prompts::ProductCopy::BUILT_IN)

        body, text_alone = openai_requests
        expect(body.dig("input", 0, "content").map { |part| part["type"] }).to eq([ "input_text" ] + [ "input_image" ] * 5)
        expect(photos_in(body)).to eq(shown.map { |verdict| "rendition 768 of #{verdict.sha256}" })
        expect(openai_images(body).map { |part| part["detail"] }).to all(eq("high"))
        expect(workspace.downloads).to eq(shown.map { |verdict| verdict.image.id })
        expect(workspace.renditions).to eq(shown.map { |verdict| [ verdict.image.id, 768 ] })
        expect(openai_text(body)).to eq(openai_text(text_alone))
        expect(body["instructions"]).to eq(showing.instructions).and include(Ai::Prompts::ProductCopy::PHOTOS)
        expect(result).to have_attributes(photos: 5, wording: showing, word_count: 60)
        expect(AiRequest.order(:id).first).to have_attributes(purpose: "product_copy", prompt_version: showing.version)
      end

      # The cache key is the pin above: a text that does not show photos asks what it asked.
      it "shows none with a text that does not send them, whatever the gallery: the request of the block alone" do
        allow(FeedSettings).to receive(:ai_reasoning_effort).and_return("low")
        stub_openai(openai_http(openai_answer(copy)))

        result = write_showing(gallery(%w[approved approved]), wording: Ai::Prompts::ProductCopy::BUILT_IN)

        expect(openai_images(openai_requests.sole)).to be_empty
        expect(workspace.downloads).to be_empty
        expect(result.photos).to eq(0)
        expect(AiRequest.sole).to have_attributes(fingerprint: "efd38e05d23c585c11b818e0ad1414513fec6c58fe7ed609837fcff45e7e7710", prompt_version: "2")
      end

      it "sends the text alone without an approved image: the request of the text without photos, with its cache key" do
        stub_openai(openai_http(openai_answer(copy)))

        result = write_showing(gallery(%w[excluded manual_review]))
        again = write_showing([], wording: Ai::Prompts::ProductCopy::BUILT_IN)

        body = openai_requests.sole
        expect(openai_images(body)).to be_empty
        expect(body["instructions"]).to eq(Ai::Prompts::ProductCopy::BUILT_IN.instructions)
        expect(result).to have_attributes(photos: 0, wording: Ai::Prompts::ProductCopy::BUILT_IN)
        expect(again.cached).to be(true)
        expect(AiRequest.order(:id).pluck(:status, :prompt_version)).to eq([ %w[succeeded 2], %w[cached 2] ])
        expect(workspace.downloads).to be_empty
      end

      it "fetches no file for a question answered before" do
        stub_openai(openai_http(openai_answer(copy)))
        verdicts = gallery(%w[approved approved])
        write_showing(verdicts)

        again = FakeWorkspace.new
        result = write_showing(verdicts, workspace: again)

        expect(result).to have_attributes(cached: true, photos: 2)
        expect(again.downloads).to be_empty
        expect(openai_requests.size).to eq(1)
      end

      it "asks again when the approved photos are other files" do
        stub_openai(openai_http(openai_answer(copy)))
        write_showing(gallery(%w[approved]))
        product.images.destroy_all

        write_showing(gallery(%w[approved]))

        expect(openai_requests.size).to eq(2)
      end

      it "does not show a file that changed at the supplier after its review, and asks nothing" do
        stub_openai(openai_http(openai_answer(copy)))
        verdicts = gallery(%w[approved])
        changed = FakeWorkspace.new(files: { verdicts.first.image.id => "other bytes" })

        expect { write_showing(verdicts, workspace: changed) }.to raise_error(Images::ChangedError, /changed at the supplier after its content review/)
        expect(a_request(:post, AiHelpers::OPENAI_URL)).not_to have_been_made
        expect(AiRequest.count).to eq(0)
      end

      it "lets a refusal of the image host through, and asks nothing" do
        stub_openai(openai_http(openai_answer(copy)))
        verdicts = gallery(%w[approved approved])
        refusing = FakeWorkspace.new(failures: { verdicts.first.image.id => Http::BlockedError.new("cdn answered HTTP 403", status: 403) })

        expect { write_showing(verdicts, workspace: refusing) }.to raise_error(Http::BlockedError, "cdn answered HTTP 403")
        expect(a_request(:post, AiHelpers::OPENAI_URL)).not_to have_been_made
        expect(AiRequest.count).to eq(0)
      end

      it "reserves for every photo as for the analysis' photos, and records what the provider counted" do
        stub_openai(openai_http(openai_answer(copy, usage: openai_usage(input: 4_321, output: 456))))
        sent = nil
        allow(client).to receive(:call).and_wrap_original { |call, request, **options| call.call(sent = request, **options) }

        write_showing(gallery(%w[approved approved approved]))

        price = Ai::PriceList.price_for!("openai", "gpt-6-luna")
        tokens = Ai::Estimate.input_tokens(sent)
        expect(tokens - Ai::Estimate.input_tokens(sent.with(parts: sent.texts))).to eq(3 * Ai::Estimate.image_tokens(width: 768, height: 768))
        expect(AiRequest.sole).to have_attributes(
          reserved_cost: Ai::Cost.worst_case(price, input_tokens: tokens, max_output_tokens: 2_500), input_tokens: 4_321, output_tokens: 456,
          estimated_cost: Ai::Cost.for_usage(price, Ai::Usage.from_counts(input: 4_321, output: 456)), cost_basis: "usage"
        )
      end
    end

    describe "with another wording" do
      let(:wording) do
        Ai::Prompts::ProductCopy::BUILT_IN.with(paragraph_guidance: "in 5 to 7 sentences. Tell what the scene shows.", paragraph_min_words: 100, paragraph_max_words: 140, max_features: 2)
      end

      def write_with(wording, analysis = self.analysis) = described_class.new(client: client, model: "gpt-6-luna", wording: wording).call(product, analysis: analysis, description: lines)

      it "sends that wording, records its version, and checks the answer against its numbers" do
        stub_openai(openai_http(openai_answer(copy.merge("paragraph" => Array.new(120, "word").join(" "), "features" => [ "LED flame", "Rocky base", "Two heads" ]))))

        result = write_with(wording)

        expect(result).to have_attributes(word_count: 120, within_length?: true, wording: wording)
        expect(result.copy["features"]).to eq([ "LED flame", "Rocky base" ])
        expect(openai_requests.sole["instructions"]).to include("one paragraph of 100 to 140 words in 5 to 7 sentences. Tell what the scene shows.", "up to 2 short bullet points")
        expect(AiRequest.sole).to have_attributes(purpose: "product_copy", prompt_version: wording.version)
      end

      it "finds a paragraph the built-in text would take too short for it" do
        stub_openai(openai_http(openai_answer(copy)))

        expect(write_with(wording)).to have_attributes(word_count: 60, within_length?: false)
        expect(write).to have_attributes(word_count: 60, within_length?: true)
      end

      it "is the text in use when none is given: the latest a person saved, else the built-in one" do
        stub_openai(openai_http(openai_answer(copy)))
        write
        DescriptionInstruction.create!(wording.to_h.merge(action: "saved", saved_by: "owner@example.com"))

        expect(write).to have_attributes(wording: wording, within_length?: false)
        expect(openai_requests.map { |body| body["instructions"] }).to eq([ Ai::Prompts::ProductCopy::BUILT_IN.instructions, wording.instructions ])
      end

      it "asks again for a changed wording, and answers the same wording from the cache" do
        stub_openai(openai_http(openai_answer(copy)))

        write
        write_with(wording)
        again = write_with(Ai::Prompts::ProductCopy::Wording.new(**wording.to_h))

        expect(openai_requests.size).to eq(2)
        expect(again.cached).to be(true)
        expect(AiRequest.order(:id).pluck(:status, :prompt_version)).to eq([ [ "succeeded", "2" ], [ "succeeded", wording.version ], [ "cached", wording.version ] ])
      end
    end
  end

  describe Ai::Tasks::Translate do
    let(:german) { { "heading" => "Messmer der Pfähler", "paragraph" => "Eine hohe Figur.", "features" => [ "LED-Flamme", "Felsensockel" ] } }
    let(:french) { { "heading" => "Messmer l'Empaleur", "paragraph" => "Une haute figure.", "features" => [ "Flamme LED", "Socle rocheux" ] } }

    def translate = described_class.new(client: client, model: "gpt-6-luna").call(product, copy: copy)

    it "returns German and French from one call" do
      stub_openai(openai_http(openai_answer({ "de" => german, "fr" => french })))

      result = translate

      expect(result.translations).to eq("de" => german, "fr" => french)
      expect(result).to be_complete
      expect(openai_requests.size).to eq(1)
      expect(openai_text(openai_requests.sole)).to include("<english>", "Heading: Messmer the Impaler", "Feature 2: Rocky base")
      expect(AiRequest.sole.purpose).to eq("translation")
    end

    it "notices a translation that lost a part" do
      stub_openai(openai_http(openai_answer({ "de" => german.merge("features" => [ "LED-Flamme" ]), "fr" => french.merge("paragraph" => " ") })))

      result = translate

      expect(result).not_to be_complete
      expect(result.incomplete).to eq(%w[de fr])
    end

    it "reports a refusal" do
      stub_openai(openai_http(openai_refusal))

      expect(translate).to have_attributes(refused?: true, translations: nil, complete?: false)
    end

    # What a version is or adds, where the line is words and no name (#117, the plan's part 3).
    describe "with lines of the versions" do
      let(:names) { Imports::LineNames.new(title: nil, characters: "Kim Dokja", franchises: [], values: Imports::ShopValues.new) }
      let(:lines) { [ [ "A", "with 2 swords" ], [ "Exclusive", "Extra Kim Dokja Bust" ] ] }
      let(:german_lines) { [ "mit 2 Schwertern", "Zusätzliche Kim-Dokja-Büste" ] }
      let(:french_lines) { [ "avec 2 épées", "Buste supplémentaire de Kim Dokja" ] }

      # texts: in the order of the lines, under their labels; anything else is the answer's own.
      def labelled(texts, lines) = texts.is_a?(Array) && texts.all?(String) ? texts.each_with_index.map { |text, index| { "label" => lines.dig(index, 0) || "B", "text" => text } } : texts

      def translate(german_lines: self.german_lines, french_lines: self.french_lines, lines: self.lines)
        stub_openai(openai_http(openai_answer({ "de" => german.merge("lines" => labelled(german_lines, lines)), "fr" => french.merge("lines" => labelled(french_lines, lines)) })))
        described_class.new(client: client, model: "gpt-6-luna").call(product, copy: copy, lines: lines, names: names)
      end

      it "asks for them in the same call, as data behind the features, with a version, a rule and a schema of their own" do
        result = translate

        expect(openai_requests.size).to eq(1)
        body = openai_requests.sole
        expect(openai_text(body)).to end_with("Feature 2: Rocky base\nLine A: with 2 swords\nLine Exclusive: Extra Kim Dokja Bust\n</english>")
        expect(body["instructions"]).to start_with(Ai::Prompts::Translation::INSTRUCTIONS).and include("Return each one's translation in \"lines\"", "with its label as written", "at most 80 characters", "every number as the same digits")
        expect(body["instructions"]).not_to include("Kim Dokja")
        german_schema = body.dig("text", "format", "schema", "properties", "de")
        expect(german_schema["required"]).to eq(%w[heading paragraph features lines])
        expect(german_schema["additionalProperties"]).to be(false)
        expect(german_schema.dig("properties", "lines", "items")).to include("required" => %w[label text], "additionalProperties" => false)
        expect(AiRequest.sole.prompt_version).to eq("1+lines.2")

        expect(result.translations).to eq("de" => german, "fr" => french)
        expect(result.lines).to eq("de" => %w[A Exclusive].zip(german_lines).to_h, "fr" => %w[A Exclusive].zip(french_lines).to_h)
        expect(result).to be_complete
      end

      it "asks what it asked before where there is no line: the same instructions, schema and version" do
        without = Ai::Prompts::Translation.request(copy, model: "gpt-6-luna", lines: [])

        expect(without).to eq(Ai::Prompts::Translation.request(copy, model: "gpt-6-luna"))
        expect(without).to have_attributes(prompt_version: "1", instructions: Ai::Prompts::Translation::INSTRUCTIONS, schema: Ai::Prompts::Translation::SCHEMA)
        expect(JSON.generate(without.schema)).not_to include("lines")
        expect(without.fingerprint).not_to eq(Ai::Prompts::Translation.request(copy, model: "gpt-6-luna", lines: lines).fingerprint)
      end

      {
        "one is missing" => [ "mit 2 Schwertern" ], "one is empty" => [ " ", "Kim-Dokja-Büste" ], "one is no word" => [ "2 -", "Kim-Dokja-Büste" ], "one is too many" => [ "mit 2 Schwertern", "Zusätzliche Kim-Dokja-Büste", "Mehr" ],
        "one is too long" => [ "mit 2 Schwertern", "Kim Dokja #{'x' * 71}" ], "one names a money amount" => [ "mit Schwertern, 2 €", "Kim-Dokja-Büste" ],
        "one names a currency beside a number" => [ "mit Schwertern, 2 Euro", "Kim-Dokja-Büste" ], "one has a number the line has not" => [ "mit 2 Schwertern, 3 Schilden", "Kim-Dokja-Büste" ],
        "one lacks a number of the line" => [ "mit zwei Schwertern", "Kim-Dokja-Büste" ], "one has a number twice" => [ "mit 2 von 2 Schwertern", "Kim-Dokja-Büste" ],
        "one is the English line itself, which has an English word" => [ "With 2 swords", "Zusätzliche Kim-Dokja-Büste" ],
        "a label is another" => [ { "label" => "B", "text" => "mit 2 Schwertern" }, { "label" => "Exclusive", "text" => "Kim-Dokja-Büste" } ],
        "a label is there twice" => [ { "label" => "A", "text" => "mit 2 Schwertern" }, { "label" => "A", "text" => "Kim-Dokja-Büste" } ],
        "an entry is no line" => [ [ "A", "mit 2 Schwertern" ] ],
        "one lost its name" => [ "mit 2 Schwertern", "Zusätzliche Büste" ], "two are the same" => [ "Kim Dokja", "kim dokja" ], "there are none" => nil, "it is no list" => { "a" => 1 }
      }.each do |what, answer|
        it "takes no line in a language in which #{what}, and keeps the other language and the description" do
          result = translate(german_lines: answer)

          expect(result.lines.keys).to eq(%w[fr])
          expect(result.translations["de"]).to eq(german)
          expect(result).to be_complete
        end
      end

      it "takes a line of exactly 80 characters, and one that is as it was where that may be the word of the language" do
        expect(translate(german_lines: [ "mit 2 Schwertern", "Kim Dokja #{'x' * 70}" ]).lines.keys).to eq(%w[de fr])

        own = [ %w[A Diorama], [ "B", "Extra Poster" ] ]
        expect(translate(lines: own, german_lines: [ "Diorama", "Extra Poster" ], french_lines: [ "Diorama", "Affiche supplémentaire" ]).lines).to eq(
          "de" => { "A" => "Diorama", "B" => "Extra Poster" }, "fr" => { "A" => "Diorama", "B" => "Affiche supplémentaire" }
        )
      end

      # Any English function word of the list tells it.
      it "takes no line that is the English one where that has a word only English has" do
        [ "with cape", "without cape", "cape and hood" ].each do |line|
          expect(translate(lines: [ [ "A", line ] ], german_lines: [ line ], french_lines: [ "avec cape" ]).lines.keys).to eq(%w[fr]), line
        end
      end

      # The answer is taken by its labels, never by its order.
      it "takes the lines by their labels, in whatever order they come" do
        german = [ { "label" => "Exclusive", "text" => "Zusätzliche Kim-Dokja-Büste" }, { "label" => " A ", "text" => "mit 2  Schwertern" } ]

        expect(translate(german_lines: german).lines["de"]).to eq("A" => "mit 2 Schwertern", "Exclusive" => "Zusätzliche Kim-Dokja-Büste")
      end

      it "asks for two labels with the same words each, and takes the same translation for them" do
        same = [ [ "A", "with 2 swords" ], [ "Exclusive", "With 2 swords" ] ]

        expect(translate(lines: same, german_lines: [ "mit 2 Schwertern", "Mit 2 Schwertern" ], french_lines: [ "avec 2 épées", "avec 2 épées" ]).lines.keys).to eq(%w[de fr])
        expect(translate(german_lines: [ "Kim Dokja 2", "kim dokja 2" ], lines: [ [ "A", "Kim 2" ], [ "Exclusive", "Dokja 2" ] ], french_lines: [ "Kim 2", "Dokja 2" ]).lines.keys).to eq(%w[fr])
      end

      it "has no line where the answer is a refusal or lacks a language" do
        stub_openai(openai_http(openai_refusal))
        refused = described_class.new(client: client, model: "gpt-6-luna").call(product, copy: copy, lines: lines, names: names)

        expect(refused).to have_attributes(refused?: true, lines: {})
      end
    end

    # Owner, 2026-12-10 (#42): the model chosen for the descriptions writes their translations too.
    describe "the model" do
      def translate_in_use(copy = self.copy) = described_class.new(client: client).call(product, copy: copy)
      def choose(model) = DescriptionInstruction.create!(Ai::Prompts::ProductCopy::BUILT_IN.to_h.merge(model: model, action: "saved", saved_by: "owner@example.com"))

      before { stub_openai(openai_http(openai_answer({ "de" => german, "fr" => french }))) }

      # Computed with the code on main (97be05b): as configured, the translation asks what it asked before, with the same cache key.
      it "is AI_CONTENT_MODEL as configured, with the request of before" do
        allow(FeedSettings).to receive(:ai_reasoning_effort).and_return("low")

        translate_in_use({ "heading" => "Messmer the Impaler", "paragraph" => "A tall figure.", "features" => [ "LED flame", "Rocky base" ] })

        expect(openai_requests.sole["model"]).to eq("gpt-6-luna")
        expect(AiRequest.sole).to have_attributes(model: "gpt-6-luna", prompt_version: "1", fingerprint: "a60ccdc35c36e8d5829d3359824848ff549dca93ce3f699c3cc84a6a8c6f6722")
      end

      # Owner, 2026-12-11 (#44): the photos are the English description's; the translation is asked what it was asked.
      it "is shown no photo where the text in use shows them to the description" do
        allow(FeedSettings).to receive(:ai_reasoning_effort).and_return("low")
        DescriptionInstruction.create!(Ai::Prompts::ProductCopy::BUILT_IN.to_h.merge(photos_in_data: true, action: "saved", saved_by: "owner@example.com"))

        translate_in_use({ "heading" => "Messmer the Impaler", "paragraph" => "A tall figure.", "features" => [ "LED flame", "Rocky base" ] })

        expect(openai_images(openai_requests.sole)).to be_empty
        expect(AiRequest.sole).to have_attributes(model: "gpt-6-luna", prompt_version: "1", fingerprint: "a60ccdc35c36e8d5829d3359824848ff549dca93ce3f699c3cc84a6a8c6f6722")
      end

      it "is the model chosen with the text in use, and AI_CONTENT_MODEL again as configured or after the way back" do
        with_env("AI_CONTENT_MODEL" => "gpt-6.2-sol") do
          translate_in_use
          choose("gpt-6.1-terra")
          translate_in_use(copy.merge("heading" => "Messmer"))
          choose(nil)
          translate_in_use(copy.merge("heading" => "The Impaler"))
          choose("gpt-6.2-astra")
          DescriptionInstruction.create!(action: "built_in", saved_by: "owner@example.com")
          translate_in_use(copy.merge("heading" => "Messmer, again"))
        end

        expect(openai_requests.map { |body| body["model"] }).to eq(%w[gpt-6.2-sol gpt-6.1-terra gpt-6.2-sol gpt-6.2-sol])
        expect(AiRequest.order(:id).pluck(:purpose, :model)).to eq([ %w[translation gpt-6.2-sol], %w[translation gpt-6.1-terra], %w[translation gpt-6.2-sol], %w[translation gpt-6.2-sol] ])
      end
    end
  end

  describe Ai::Tasks::ResolveFranchise do
    let(:known) { [ "One Piece", "Jujutsu Kaisen", "Elden Ring" ] }

    def resolve(candidate, known: self.known)
      described_class.new(client: client, model: "gpt-6-luna").call(product, candidate: candidate, known: known, characters: [ "Gojo" ])
    end

    it "needs no model for a name the shop already uses" do
      expect(resolve(" elden ring ")).to have_attributes(name: "Elden Ring", source: :exact, known?: true)
      expect(a_request(:post, AiHelpers::OPENAI_URL)).not_to have_been_made
    end

    it "needs no model when the shop has no franchises yet, or nothing was recognised" do
      expect(resolve("Bleach", known: [])).to have_attributes(name: "Bleach", source: :proposed, known?: false)
      expect(resolve(nil)).to have_attributes(name: nil, source: :none)
      expect(a_request(:post, AiHelpers::OPENAI_URL)).not_to have_been_made
    end

    it "asks for the established short form of a long title, even when the shop has no franchises yet" do
      stub_openai(openai_http(openai_answer({ "match" => nil, "short_name" => "Tensura", "confidence" => "high" })))

      result = resolve("That Time I Got Reincarnated as a Slime", known: [])

      expect(result).to have_attributes(name: "Tensura", source: :proposed, confidence: "high", known?: false)
      expect(openai_text(openai_requests.sole)).to include("Recognised franchise: That Time I Got Reincarnated as a Slime", "<known_franchises>\n\n</known_franchises>")
    end

    it "asks which known franchise is meant" do
      stub_openai(openai_http(openai_answer({ "match" => "Jujutsu Kaisen", "short_name" => nil, "confidence" => "high" })))

      result = resolve("JJK 0")

      expect(result).to have_attributes(name: "Jujutsu Kaisen", source: :matched, confidence: "high", known?: true)
      expect(openai_text(openai_requests.sole)).to include("Recognised franchise: JJK 0", "Characters: Gojo", "<known_franchises>\nOne Piece\nJujutsu Kaisen\nElden Ring\n</known_franchises>")
      expect(AiRequest.sole.purpose).to eq("franchise_resolution")
    end

    it "does not accept a match that is not in the list" do
      stub_openai(openai_http(openai_answer({ "match" => "Jujutsu Kaisen 0", "short_name" => nil, "confidence" => "high" })))

      expect(resolve("JJK 0")).to have_attributes(name: "JJK 0", source: :proposed, known?: false)
    end

    it "takes the proposed short name for a franchise that is new to the shop" do
      stub_openai(openai_http(openai_answer({ "match" => nil, "short_name" => "Bleach", "confidence" => "medium" })))

      expect(resolve("BLEACH: Thousand-Year Blood War")).to have_attributes(name: "Bleach", source: :proposed, confidence: "medium")
    end

    it "keeps the recognised name when the model refuses" do
      stub_openai(openai_http(openai_refusal))

      expect(resolve("Bleach")).to have_attributes(name: "Bleach", source: :proposed, confidence: "low")
    end
  end
end
