require "rails_helper"

# Edition, colour and scale of a variant are the shop's entries, proposed in
# a fixed order (owner, 2026-12-14; #73): code first, one question per
# listing to a model where code does not settle the options, then code's
# checks. The option values are the supplier's, word for word.
RSpec.describe "Proposing edition and colour of variants" do
  let(:supplier) { create(:fnc_supplier) }

  # The traps of the shop's real lists (the reading of 2026-12-10): lettered
  # editions beside plain ones, "Ex" beside "Exclusive", "Combo (both)" as
  # an edition and as a colour, "Gray" and "Grey", scales that are not 1:N.
  let(:shop_editions) do
    [
      "A", "B", "C", "D", "E", "A+B", "Combo", "Combo (both)", "Regular", "Regular A", "Regular B", "Deluxe", "Exclusive", "Exclusive A", "Ex",
      "Naughty", "Bikini", "Limited", "With LED"
    ]
  end
  let(:shop_colours) { [ "Red", "White", "Blue", "Black", "Beige", "Pink", "Multicolor", "Combo (both)", "Dark red", "Light red", "Gray", "Grey", "Purple" ] }
  let(:shop_scales) { [ "1:4", "1:6", "1:7", "POP", "S", "S plus", "S minus" ] }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    store_shop_values(editions: shop_editions, colours: shop_colours, scales: shop_scales)
  end

  # The model reads each value as readings say ({ text => answer }), every
  # other value as no edition and no colour, sure of it.
  def stub_model(character, readings = {}, &block)
    stub_openai_pipeline(
      "product_analysis" => openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge("characters" => [ { "name" => character, "confidence" => "high" } ]))),
      "variant_options" => block || ->(body) { openai_variant_options(body, readings) }
    )
  end

  # variants: [ [ key, { option => value } ] ], in the supplier's order.
  def listing(studio:, character:, variants:, scale: "1:6", title: nil, images: 2, **changes)
    supplier_listing(
      supplier: supplier, original_title: title || "【PRE-ORDER】#{studio} #{scale} #{character}", franchise: "Elden Ring", character: character,
      studio: studio, scale: scale, release_date: Date.new(2027, 6, 30), release_date_precision: "day", images: images,
      variants: variants.map { |key, options| { variant_key: key, name: options.values.join(" | ").presence || "Default", options: options, full_price: BigDecimal("300") } }, **changes
    )
  end

  def run(product, **options) = prepare(product, **options).prepared
  def rows(prepared) = prepared.variants.reload.map { |variant| [ variant.edition, variant.color, variant.scale, variant.sku ] }
  def origins(prepared) = prepared.variants.reload.map { |variant| variant.field_origins.slice("edition", "color") }
  def review_codes(prepared) = codes(prepared.reload.review_reasons)
  def note_codes(prepared) = codes(prepared.reload.notes)
  def reason(prepared, code) = (prepared.reload.review_reasons + prepared.notes).detect { |entry| entry["code"] == code }
  def variant_requests = openai_requests.select { |body| openai_schema(body) == "variant_options" }
  def step(prepared) = prepared.steps.reload.find_by(name: "variant_values")

  let(:rossi) { listing(studio: "VN Studio", character: "Rossi", variants: [ [ "a", { "Version" => "A: Red apple" } ], [ "b", { "Version" => "B: Blue apple" } ] ]) }
  let(:yor) do
    listing(studio: "Night Wings Studio", character: "Yor", scale: "1:6/1:4", variants: [
      [ "pantyhose-6", { "Version" => "Black pantyhose", "figure scale" => "1:6" } ], [ "pantyhose-4", { "Version" => "Black pantyhose", "figure scale" => "1:4" } ],
      [ "bareleg-6", { "Version" => "Bareleg", "figure scale" => "1:6" } ], [ "bareleg-4", { "Version" => "Bareleg", "figure scale" => "1:4" } ]
    ])
  end
  let(:phrolova) do
    listing(studio: "BanXiao Studio", character: "Phrolova", variants: [
      [ "reg-a", { "Version" => "Regular A (red)" } ], [ "reg-b", { "Version" => "Regular B (white)" } ],
      [ "ex-a", { "Version" => "EX A" } ], [ "dx", { "Version" => "DX: EX A+Reg B" } ]
    ])
  end
  let(:ruri) { listing(studio: "WeArtDoing Studio", character: "Ruri & Hiyoko", variants: [ [ "regular", { "Version" => "Regular" } ], [ "pink", { "Version" => "Pink" } ] ]) }
  let(:phrolova_readings) do
    {
      "Regular A (red)" => { "edition" => "Regular", "colour" => "Red" }, "Regular B (white)" => { "edition" => "Regular", "colour" => "White" },
      "EX A" => { "edition" => "Exclusive", "colour" => "Red" }, "DX: EX A+Reg B" => { "edition" => "Combo", "combines" => [ 3, 2 ] }
    }
  end

  describe "the owner's three examples" do
    it "gives VN Studio's Rossi the colours: the difference is clearly a colour" do
      stub_model("Rossi", "A: Red apple" => { "colour" => "Red" }, "B: Blue apple" => { "colour" => "Blue" })
      prepared = run(rossi)

      expect(rows(prepared)).to eq([ [ "Regular", "Red", "1:6", "vn-studio-rossi-red" ], [ "Regular", "Blue", "1:6", "vn-studio-rossi-blue" ] ])
      expect(origins(prepared)).to eq([ { "edition" => "derived", "color" => "model" } ] * 2)
      expect(prepared.variants.map(&:name)).to eq([ "Regular / Red / 1:6", "Regular / Blue / 1:6" ])
      expect(reason(prepared, "variant_values_proposed")["detail"]).to eq("Version: \"A: Red apple\" → colour Red, \"B: Blue apple\" → colour Blue.")
      expect(prepared.state).to eq("ready")
    end

    it "letters Night Wings Studio's Yor A and B in the supplier's order: no edition of the shop fits, and the pantyhose is no colour" do
      stub_model("Yor", "Black pantyhose" => { "colour" => "Black" })
      prepared = run(yor)

      expect(rows(prepared)).to eq([
        [ "A", nil, "1:6", "night-wings-studio-yor-a-1-to-6" ], [ "A", nil, "1:4", "night-wings-studio-yor-a-1-to-4" ],
        [ "B", nil, "1:6", "night-wings-studio-yor-b-1-to-6" ], [ "B", nil, "1:4", "night-wings-studio-yor-b-1-to-4" ]
      ])
      expect(origins(prepared).uniq).to eq([ { "edition" => "derived" } ])
      expect(reason(prepared, "variant_values_proposed")["detail"]).to eq(
        "Version: \"Black pantyhose\" → edition A, \"Bareleg\" → edition B; no edition of the shop fits, lettered in the supplier's order; " \
        "the colours were not used: Black (\"Black pantyhose\")."
      )
      expect(prepared.title).to eq("Elden Ring - Yor | 1:4/1:6 Resin Statues | by Night Wings Studio")
      expect(prepared.state).to eq("ready")
    end

    it "gives BanXiao Studio's Phrolova editions and colours, A the red one, and the combo Combo (both)" do
      stub_model("Phrolova", phrolova_readings)
      prepared = run(phrolova)

      expect(rows(prepared)).to eq([
        [ "Regular", "Red", "1:6", "banxiao-studio-phrolova-red-regular" ], [ "Regular", "White", "1:6", "banxiao-studio-phrolova-white-regular" ],
        [ "Exclusive", "Red", "1:6", "banxiao-studio-phrolova-red-exclusive" ], [ "Combo", "Combo (both)", "1:6", "banxiao-studio-phrolova-combo" ]
      ])
      expect(origins(prepared)).to eq([
        { "edition" => "model", "color" => "model" }, { "edition" => "model", "color" => "model" }, { "edition" => "model", "color" => "model" },
        { "edition" => "model", "color" => "derived" }
      ])
      expect(prepared.state).to eq("ready")
    end

    it "asks once per listing, text only: the title, every value of the option, the shop's editions and colours, nothing else" do
      stub_model("Phrolova", phrolova_readings)
      run(phrolova)

      expect(variant_requests.size).to eq(1)
      body = variant_requests.sole
      text = openai_text(body)
      expect(openai_images(body)).to be_empty
      expect(text).to include("Title: 【PRE-ORDER】BanXiao Studio 1:6 Phrolova", "Option 1: Version", "Value 1.1: Regular A (red)", "Value 1.4: DX: EX A+Reg B")
      editions = text[%r{<shop_editions>\n(.*?)\n</shop_editions>}m, 1].split("\n")
      expect(editions).to eq(shop_editions.without("Ex").sort)
      expect(text[%r{<shop_colours>\n(.*?)\n</shop_colours>}m, 1].split("\n")).to eq(shop_colours.sort)
      expect(text).not_to include("300", "USD", "1:6\n", "\nEx\n", "Payment")
      expect(body["model"]).to eq("gpt-6.1-terra")
    end
  end

  describe "a value that names an edition beside one that does not (owner, 2026-12-14)" do
    it "gives the edition's value a colour from the approved photos, so that both are colours of the regular edition" do
      stub_model("Ruri & Hiyoko", "Regular" => { "colour" => "White" })
      prepared = run(ruri)

      expect(rows(prepared)).to eq([ [ "Regular", "White", "1:6", "weartdoing-studio-ruri-hiyoko-white" ], [ "Regular", "Pink", "1:6", "weartdoing-studio-ruri-hiyoko-pink" ] ])
      expect(origins(prepared)).to eq([ { "edition" => "supplier", "color" => "model" }, { "edition" => "derived", "color" => "supplier" } ])
      expect(openai_images(variant_requests.sole).size).to eq(2)
      expect(step(prepared).details).to include("photos" => 2)
      expect(prepared.state).to eq("ready")
    end

    it "else maps the other value onto a written-out edition of the shop" do
      stub_model("Ruri & Hiyoko", "Pink" => { "edition" => "Deluxe" })
      prepared = run(ruri)

      expect(rows(prepared)).to eq([ [ "Regular", nil, "1:6", "weartdoing-studio-ruri-hiyoko-regular" ], [ "Deluxe", nil, "1:6", "weartdoing-studio-ruri-hiyoko-deluxe" ] ])
      expect(prepared.state).to eq("ready")
    end

    it "else waits for a person" do
      stub_model("Ruri & Hiyoko")
      prepared = run(ruri)

      expect(review_codes(prepared)).to include("variant_values_missing")
      expect(reason(prepared, "variant_values_missing")["detail"]).to include("Version: \"Regular\" names an edition of the shop, \"Pink\" does not")
      expect(prepared.variants.map(&:unresolved_options)).to eq([ [], [ { "name" => "Version", "value" => "Pink" } ] ])
      expect(prepared.state).to eq("review")

      # A value that is missing cannot be accepted.
      Imports::Decisions.new(prepared, by: "owner@example.com").finish_review
      expect(prepared.reload.state).to eq("review")
    end

    it "is not joined without a sure answer" do
      stub_model("Ruri & Hiyoko", "Regular" => { "colour" => "White", "certainty" => "medium" })
      prepared = run(ruri)

      expect(review_codes(prepared)).to eq(%w[variant_values_unconfirmed])
      expect(rows(prepared).map { |row| row.first(2) }).to eq([ %w[Regular White], %w[Regular Pink] ])
      expect(prepared.state).to eq("review")
    end

    it "waits for a person without a reading of the shop, and asks nobody" do
      ShopReference.delete_all
      stub_model("Ruri & Hiyoko")
      prepared = run(ruri)

      expect(variant_requests).to be_empty
      expect(reason(prepared, "variant_values_missing")["detail"]).to start_with("The shop's editions and colours have not been read: read the shop's entries again.")
    end

    it "takes the colour from the words where no photo was shown" do
      stub_model("Ruri & Hiyoko", "Regular" => { "colour" => "White" })
      ruri.images.destroy_all
      prepared = run(ruri.reload)

      expect(openai_images(variant_requests.sole)).to be_empty
      expect(review_codes(prepared)).to include("variant_values_unconfirmed")
      expect(reason(prepared, "variant_values_unconfirmed")["detail"]).to include("The colour White of \"Regular\" (Version) is not written in the listing.")
    end

    it "takes no colour from a title that names more than one of the shop's colours" do
      stub_model("Ruri & Hiyoko", "Regular" => { "colour" => "White" })
      options = [ [ "regular", { "Version" => "Regular" } ], [ "pink", { "Version" => "Pink" } ] ]
      one_colour = run(listing(studio: "WeArtDoing Studio", character: "Ruri & Hiyoko", images: 0, external_id: "white", variants: options,
                               title: "【PRE-ORDER】WeArtDoing Studio White Ruri & Hiyoko"))
      two_colours = run(listing(studio: "WeArtDoing Studio", character: "Ruri & Hiyoko", images: 0, external_id: "both", variants: options,
                                title: "【PRE-ORDER】WeArtDoing Studio White and Pink Ruri & Hiyoko"))

      expect(review_codes(one_colour)).not_to include("variant_values_unconfirmed")
      expect(rows(one_colour).map { |row| row[1] }).to eq(%w[White Pink])
      expect(reason(two_colours, "variant_values_unconfirmed")["detail"]).to include("The colour White of \"Regular\" (Version) is not written in the listing.")
    end

    # The owner, 2026-12-15 (#79): the versions of an option of letters or
    # of values code does not read are compared in the photos as well.
    it "shows the photos for such an option and for an option of versions only" do
      stub_model("Rossi", "A: Red apple" => { "colour" => "Red" }, "B: Blue apple" => { "colour" => "Blue" })
      run(rossi)

      expect(openai_images(variant_requests.sole).size).to eq(2)
      expect(variant_options_compared(variant_requests.sole)).to eq([ 1 ])

      stub_model("Phrolova", phrolova_readings)
      run(phrolova)

      expect(openai_images(variant_requests.last)).to be_empty
      expect(variant_options_compared(variant_requests.last)).to be_empty
    end
  end

  describe "what code reads by itself" do
    it "asks nobody where every value is an entry of the shop by its name, or a spelling of one" do
      stub_model("Messmer")
      prepared = run(listing(studio: "Dragon Studio", character: "Messmer", variants: [
        [ "regular", { "Edition" => "Standard ver." } ], [ "ex", { "Edition" => "EX" } ], [ "led", { "Edition" => "With LED" } ]
      ]))

      expect(variant_requests).to be_empty
      expect(rows(prepared).map(&:first)).to eq(%w[Regular Exclusive With\ LED])
      expect(origins(prepared).map { |origin| origin["edition"] }).to eq(%w[supplier supplier supplier])
      expect(prepared.state).to eq("ready")
    end

    it "takes a scale inside a value, and reads the rest" do
      stub_model("Messmer")
      prepared = run(listing(studio: "Dragon Studio", character: "Messmer", scale: nil, variants: [
        [ "deluxe", { "Version" => "1:4 Deluxe" } ], [ "regular", { "Version" => "1:6 Regular" } ]
      ]))

      expect(variant_requests).to be_empty
      expect(rows(prepared)).to eq([ [ "Deluxe", nil, "1:4", "dragon-studio-messmer-deluxe-1-to-4" ], [ "Regular", nil, "1:6", "dragon-studio-messmer-regular-1-to-6" ] ])
    end

    it "asks nobody about a listing with a scale option only" do
      stub_model("Messmer")
      scales = run(listing(studio: "Other Studio", character: "Messmer", scale: "1:6/1:4", external_id: "scales", variants: [
        [ "small", { "Scale" => "1/6" } ], [ "large", { "Scale" => "1/4 Scale" } ]
      ]))

      expect(variant_requests).to be_empty
      expect(rows(scales)).to eq([ [ "Regular", nil, "1:6", "other-studio-messmer-1-to-6" ], [ "Regular", nil, "1:4", "other-studio-messmer-1-to-4" ] ])
    end

    # The owner, 2026-12-14: POP, S, S plus and S minus are offered; the SKU writes their slug, the title names none.
    it "takes a scale of the shop that is not 1:N by its exact name, into the SKU and not the title" do
      stub_model("Messmer")
      prepared = run(listing(studio: "Dragon Studio", character: "Messmer", scale: nil, variants: [ [ "pop", { "Size" => "POP" } ], [ "plus", { "Size" => "S Plus" } ] ]))

      expect(variant_requests).to be_empty
      expect(rows(prepared)).to eq([ [ "Regular", nil, "POP", "dragon-studio-messmer-pop" ], [ "Regular", nil, "S plus", "dragon-studio-messmer-s-plus" ] ])
      expect(prepared.title).to eq("Elden Ring - Messmer | Resin Statue | by Dragon Studio")
      expect(prepared.state).to eq("ready")
    end

    it "is the regular edition without options, also without a reading of the shop" do
      ShopReference.delete_all
      stub_model("Messmer")
      prepared = run(listing(studio: "Dragon Studio", character: "Messmer", variants: [ [ "only", {} ] ]))

      expect(rows(prepared)).to eq([ [ "Regular", nil, "1:6", "dragon-studio-messmer" ] ])
      expect(step(prepared).details).not_to have_key("read_at")
    end
  end

  describe "an answer the checks of code refuse" do
    def yor_with(readings = {}, &block)
      stub_model("Yor", readings, &block)
      run(yor)
    end

    def missing(prepared) = reason(prepared, "variant_values_missing")&.dig("detail")

    it "uses nothing of a refusal" do
      prepared = yor_with { openai_http(openai_refusal) }

      expect(missing(prepared)).to include("The model gave no reading of the option values (it refused).")
      expect(rows(prepared).map(&:first)).to eq([ nil ] * 4)
      expect(prepared.variants.first.unresolved_options).to eq([ { "name" => "Version", "value" => "Black pantyhose" } ])
      expect(prepared.state).to eq("review")
    end

    # Each answer is a new question: the answer before it is not in the cache.
    def again(prepared, &block)
      AiResult.delete_all
      stub_model("Yor", &block)
      prepare(prepared, force: %w[variant_values]).prepared
    end

    def answering(*pairs)
      ->(_body) { openai_http(openai_answer({ "values" => pairs.map { |option, value| { "option" => option, "value" => value, "edition" => nil, "colour" => nil, "combines" => [], "certainty" => "high" } } })) }
    end

    it "uses nothing of an answer that leaves a value out, answers one twice, or names another" do
      prepared = yor_with(&answering([ 1, 1 ]))
      expect(missing(prepared)).to include("The model's reading leaves out \"Bareleg\" (Version).")

      expect(missing(again(prepared, &answering([ 1, 1 ], [ 1, 2 ], [ 1, 2 ])))).to include("The model's reading answers \"Bareleg\" (Version) more than once.")
      expect(missing(again(prepared, &answering([ 1, 1 ], [ 1, 2 ], [ 1, 3 ])))).to include("The model's reading names values that were not asked about (1.3).")
      expect(rows(prepared).map(&:first)).to eq([ nil ] * 4)
    end

    it "uses nothing of an answer with an edition or a colour the shop lacks" do
      prepared = yor_with("Black pantyhose" => { "edition" => "Maid" })
      expect(missing(prepared)).to include("The shop has no edition \"Maid\" for \"Black pantyhose\" (Version)")

      expect(missing(again(prepared) { |body| openai_variant_options(body, "Bareleg" => { "colour" => "Skin" }) })).to include("The shop has no colour \"Skin\" for \"Bareleg\" (Version)")
      expect(rows(prepared).map(&:first)).to eq([ nil ] * 4)
    end

    it "uses nothing of an answer whose combination names one other value" do
      stub_model("Phrolova", phrolova_readings.merge("DX: EX A+Reg B" => { "edition" => "Combo", "combines" => [ 3 ] }))
      prepared = run(phrolova)

      expect(reason(prepared, "variant_values_missing")["detail"]).to include("combines 3, which is no set of other values of the option")
      expect(rows(prepared).map(&:first)).to eq([ nil ] * 4)
    end

    it "never takes a letter from the model: code letters the values itself" do
      prepared = yor_with("Black pantyhose" => { "edition" => "B" }, "Bareleg" => { "edition" => "A" })

      expect(rows(prepared).map(&:first)).to eq(%w[A A B B])
      expect(origins(prepared).map { |origin| origin["edition"] }.uniq).to eq(%w[derived])
    end

    it "lets a person confirm what the model was not sure of" do
      prepared = yor_with("Black pantyhose" => { "certainty" => "medium" })

      expect(review_codes(prepared)).to eq(%w[variant_values_unconfirmed])
      expect(reason(prepared, "variant_values_unconfirmed")["detail"]).to start_with("The model was not sure of \"Black pantyhose\" (Version) (medium).")
      expect(rows(prepared).map(&:first)).to eq(%w[A A B B])
      expect(prepared.state).to eq("review")

      Imports::Decisions.new(prepared, by: "owner@example.com").finish_review
      expect(prepared.reload.state).to eq("ready")
    end

    it "doubts a colour that is not written in the listing" do
      prepared = yor_with("Black pantyhose" => { "colour" => "Black" }, "Bareleg" => { "colour" => "Beige" })

      expect(review_codes(prepared)).to eq(%w[variant_values_unconfirmed])
      expect(reason(prepared, "variant_values_unconfirmed")["detail"]).to include("The colour Beige of \"Bareleg\" (Version) is not written in the listing.")
      expect(reason(prepared, "variant_values_unconfirmed")["detail"]).not_to include("The colour Black")
      expect(rows(prepared).map { |row| row[1] }).to eq(%w[Black Black Beige Beige])
    end

    it "uses no colour where a value of the option has none, or where they are all the same" do
      same = listing(studio: "Some Studio", character: "Apple", external_id: "apples", variants: [ [ "big", { "Version" => "Red apple big" } ], [ "small", { "Version" => "Red apple small" } ] ])
      stub_model("Apple", "Red apple big" => { "colour" => "Red" }, "Red apple small" => { "colour" => "Red" })
      prepared = run(same)

      expect(rows(prepared)).to eq([ [ "A", nil, "1:6", "some-studio-apple-a" ], [ "B", nil, "1:6", "some-studio-apple-b" ] ])
      expect(reason(prepared, "variant_values_proposed")["detail"]).to include("the colours were not used: Red (\"Red apple big\"), Red (\"Red apple small\")")
    end

    it "takes Combo (both) for a combination only where the shop has it" do
      ShopReference.where(reference_type: "shopify--color-pattern", name: "Combo (both)").delete_all
      stub_model("Phrolova", phrolova_readings)
      prepared = run(phrolova)

      expect(reason(prepared, "variant_values_missing")["detail"]).to include("The shop has no colour \"Combo (both)\" for \"DX: EX A+Reg B\" (Version)")
      expect(rows(prepared).last.first(2)).to eq([ "Combo", nil ])
    end

    it "gives a combination no colour where the option's colours are not used" do
      combos = listing(studio: "Some Studio", character: "Pair", external_id: "pair", variants: [
        [ "a", { "Version" => "Version A" } ], [ "b", { "Version" => "Version B" } ], [ "ab", { "Version" => "A+B Set" } ]
      ])
      stub_model("Pair", "A+B Set" => { "edition" => "A+B", "combines" => [ 1, 2 ] })
      prepared = run(combos)

      expect(rows(prepared)).to eq([ [ "A", nil, "1:6", "some-studio-pair-a" ], [ "B", nil, "1:6", "some-studio-pair-b" ], [ "A+B", nil, "1:6", "some-studio-pair-a-b" ] ])
    end

    it "waits for a person where some values name editions and others do not" do
      odd = listing(studio: "Some Studio", character: "Maid", external_id: "maid", variants: [ [ "dx", { "Version" => "Deluxe Plus" } ], [ "maid", { "Version" => "Maid outfit" } ] ])
      stub_model("Maid", "Deluxe Plus" => { "edition" => "Deluxe" })
      prepared = run(odd)

      expect(reason(prepared, "variant_values_missing")["detail"]).to include("Version: \"Deluxe Plus\" names an edition of the shop, \"Maid outfit\" does not")
      expect(rows(prepared).map(&:first)).to eq([ "Deluxe", nil ])
    end

    it "takes the supplier's own letters where every value has one, also listed out of order" do
      stub_model("Rossi", "B: Blue apple" => { "colour" => "Blue" })
      prepared = run(listing(studio: "VN Studio", character: "Rossi", variants: [ [ "b", { "Version" => "B: Blue apple" } ], [ "a", { "Version" => "A: Red apple" } ] ]))

      expect(rows(prepared).map(&:first)).to eq(%w[B A])
      expect(origins(prepared).map { |origin| origin["edition"] }).to eq(%w[supplier supplier])
      expect(reason(prepared, "variant_values_proposed")["detail"]).to include("lettered as the supplier wrote them")
    end

    it "waits for a person where the shop's letters end" do
      many = listing(studio: "Some Studio", character: "Six", external_id: "six", variants: %w[one two three four five six].map { |word| [ word, { "Pose" => "Pose #{word}" } ] })
      stub_model("Six")
      prepared = run(many)

      expect(rows(prepared).map(&:first)).to eq([ "A", "B", "C", "D", "E", nil ])
      expect(reason(prepared, "variant_values_missing")["detail"]).to include("the shop has no edition \"F\" to letter it with")
    end

    it "waits for a person where two options give a variant an edition each" do
      stub_model("Messmer")
      prepared = run(listing(studio: "Dragon Studio", character: "Messmer", variants: [
        [ "one", { "Version" => "Deluxe", "Type" => "Naughty" } ], [ "two", { "Version" => "Regular", "Type" => "Bikini" } ]
      ]))

      expect(variant_requests).to be_empty
      expect(reason(prepared, "variant_values_missing")["detail"]).to include("Type and Version each give an edition; a variant has one.")
      expect(rows(prepared).map(&:first)).to eq([ nil, nil ])
    end

    it "cannot be accepted where a value is missing, also where nothing else is open" do
      stub_model("Messmer")
      prepared = run(listing(studio: "Dragon Studio", character: "Messmer", variants: [ [ "plain", { "Size" => "Large" } ], [ "pink", { "Color" => "Pink" } ] ]))

      expect(review_codes(prepared)).to eq(%w[variant_values_missing])
      Imports::Decisions.new(prepared, by: "owner@example.com").finish_review

      expect(prepared.reload.state).to eq("review")
      expect(prepared.review_reasons.sole).not_to include("acknowledged" => true)
    end

    it "waits for a person where two variants would be alike" do
      stub_model("Messmer")
      prepared = run(listing(studio: "Dragon Studio", character: "Messmer", variants: [ [ "one", { "Edition" => "Regular" } ], [ "two", { "Edition" => "Standard" } ] ]))

      expect(reason(prepared, "variant_values_missing")["detail"]).to eq("\"Regular\" and \"Standard\" would be alike: Regular / 1:6.")
    end

    it "asks nobody about more values than a person can be spared, and leaves them to a person" do
      many = listing(studio: "Some Studio", character: "Many", external_id: "many", variants: (1..25).map { |number| [ "v#{number}", { "Pose" => "Pose #{number}" } ] })
      stub_model("Many")
      prepared = run(many)

      expect(variant_requests).to be_empty
      expect(reason(prepared, "variant_values_missing")["detail"]).to include("25 values to read, more than 24")
    end
  end

  # The review of 2026-12-14 (AGENTS.md, rule 2): a value every variant has
  # is not taken for the regular edition unless code reads it, or a model is
  # sure it names no edition.
  describe "a value every variant has" do
    def one(value, **changes) = listing(studio: "Dragon Studio", character: "Messmer", variants: [ [ "only", { "Version" => value } ] ], **changes)

    it "is taken where code reads it, and nobody is asked" do
      stub_model("Messmer")
      prepared = run(one("EX"))

      expect(variant_requests).to be_empty
      expect(rows(prepared)).to eq([ [ "Exclusive", nil, "1:6", "dragon-studio-messmer" ] ])
      expect(prepared.state).to eq("ready")
    end

    it "is asked about where code does not read it, and a sure edition is taken" do
      stub_model("Messmer", "Exclusive Pre-order Edition" => { "edition" => "Exclusive" })
      prepared = run(one("Exclusive Pre-order Edition"))

      expect(variant_requests.size).to eq(1)
      expect(openai_text(variant_requests.sole)).to include("Value 1.1: Exclusive Pre-order Edition")
      expect(rows(prepared)).to eq([ [ "Exclusive", nil, "1:6", "dragon-studio-messmer" ] ])
      expect(origins(prepared)).to eq([ { "edition" => "model" } ])
      expect(prepared.state).to eq("ready")
    end

    it "leaves the regular edition where the model is sure it names none" do
      stub_model("Messmer")
      prepared = run(one("Battle Damaged"))

      expect(variant_requests.size).to eq(1)
      expect(rows(prepared)).to eq([ [ "Regular", nil, "1:6", "dragon-studio-messmer" ] ])
      expect(prepared.state).to eq("ready")
    end

    it "waits for a person where the model is not sure, and no edition is written" do
      stub_model("Messmer", "Deluxe Pre-order" => { "edition" => "Deluxe", "certainty" => "medium" })
      prepared = run(one("Deluxe Pre-order"))

      expect(review_codes(prepared)).to eq(%w[variant_values_missing])
      expect(reason(prepared, "variant_values_missing")["detail"]).to eq(
        "The model was not sure of \"Deluxe Pre-order\" (Version) (medium). Every variant has this value: a person sets the edition."
      )
      Imports::Decisions.new(prepared, by: "owner@example.com").finish_review
      expect(prepared.reload.state).to eq("review")
    end

    it "waits while model work is off, and is not taken for the regular edition" do
      stub_model("Messmer")
      prepared = run(one("Exclusive Pre-order Edition", images: 0), model: false)

      expect(step(prepared)).to have_attributes(status: "blocked", blocked_reason: "ai_disabled")
      expect(prepared.variants.sole.edition).to be_nil
      expect(prepared.state).not_to eq("ready")
      expect(openai_requests).to be_empty
    end

    it "waits for the shop's entries where they have not been read" do
      ShopReference.delete_all
      stub_model("Messmer")
      prepared = run(one("Battle Damaged"))

      expect(variant_requests).to be_empty
      expect(review_codes(prepared)).to include("variant_values_missing")
      expect(prepared.variants.sole.edition).to be_nil
    end
  end

  describe "the shop's lists' traps" do
    it "takes the plainest edition where the colour says what the letter is" do
      stub_model("Phrolova", phrolova_readings.merge(
        "Regular A (red)" => { "edition" => "Regular A", "colour" => "Red" }, "Regular B (white)" => { "edition" => "Regular B", "colour" => "White" },
        "EX A" => { "edition" => "Exclusive A", "colour" => "Red" }
      ))
      prepared = run(phrolova)

      expect(rows(prepared).map(&:first)).to eq(%w[Regular Regular Exclusive Combo])
    end

    it "keeps a lettered edition where the colours do not tell the values apart" do
      twins = listing(studio: "Some Studio", character: "Twins", external_id: "twins", variants: [ [ "a", { "Version" => "Regular A" } ], [ "b", { "Version" => "Regular B" } ] ])
      stub_model("Twins")
      prepared = run(twins)

      expect(variant_requests).to be_empty
      expect(rows(prepared).map(&:first)).to eq([ "Regular A", "Regular B" ])
    end

    # The owner, 2026-12-14: every "ex" is Exclusive; the shop's "Ex" is never proposed.
    it "reads an answer Ex as Exclusive" do
      fans = listing(studio: "Some Studio", character: "Fan", external_id: "fan", variants: [ [ "collector", { "Version" => "Collector" } ], [ "fan", { "Version" => "Fan" } ] ])
      stub_model("Fan", "Collector" => { "edition" => "Ex" }, "Fan" => { "edition" => "Regular" })
      prepared = run(fans)

      expect(rows(prepared).map(&:first)).to eq(%w[Exclusive Regular])
      expect(openai_text(variant_requests.sole)).not_to match(/^Ex$/)
    end

    it "takes Combo for a combination the model called Combo (both)" do
      stub_model("Phrolova", phrolova_readings.merge("DX: EX A+Reg B" => { "edition" => "Combo (both)", "combines" => [ 3, 2 ] }))
      prepared = run(phrolova)

      expect(rows(prepared).last).to eq([ "Combo", "Combo (both)", "1:6", "banxiao-studio-phrolova-combo" ])
    end
  end

  describe "what is kept" do
    # Without photos: with them the first question compares the versions,
    # and one with a person's edition is not compared again (#79), so the
    # second would be another question.
    it "keeps a person's edition and colour, and asks the cache for the same question" do
      stub_model("Rossi", "A: Red apple" => { "colour" => "Red" }, "B: Blue apple" => { "colour" => "Blue" })
      prepared = run(listing(studio: "VN Studio", character: "Rossi", images: 0, variants: [ [ "a", { "Version" => "A: Red apple" } ], [ "b", { "Version" => "B: Blue apple" } ] ]))
      variant = prepared.variants.first
      Imports::Decisions.new(prepared, by: "owner@example.com").correct_variant(variant, "color" => "Dark red", "edition" => "Limited")

      prepare(prepared, force: %w[variant_values])

      expect(rows(prepared).first.first(2)).to eq([ "Limited", "Dark red" ])
      expect(origins(prepared).first).to eq("edition" => "manual", "color" => "manual")
      expect(AiRequest.where(purpose: "variant_options").pluck(:status)).to eq(%w[succeeded cached])
    end

    it "leaves a variant the shop has alone" do
      stub_model("Rossi", "A: Red apple" => { "colour" => "Red" }, "B: Blue apple" => { "colour" => "Blue" })
      prepared = Imports::Intake.call(rossi)
      run(prepared)
      variant = prepared.variants.first
      variant.update_columns(edition: nil, color: nil)
      link = prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7001", origin: "created", linked_by: "owner@example.com")
      link.shop_variants.create!(
        prepared_variant: variant, shopify_variant_id: "gid://shopify/ProductVariant/7101", inventory_item_id: "gid://shopify/InventoryItem/7201", basis: "created", sku: variant.sku
      )

      prepare(prepared.reload, force: %w[variant_values])

      expect(prepared.variants.reload.first).to have_attributes(edition: nil, color: nil)
      expect(prepared.variants.second).to have_attributes(edition: "Regular", color: "Blue")
    end

    it "keeps a letter once given when the supplier withdraws the first value" do
      stub_model("Yor")
      prepared = Imports::Intake.call(yor)
      run(prepared)
      yor.variants.where(variant_key: %w[pantyhose-6 pantyhose-4]).destroy_all
      yor.variants.where(variant_key: "bareleg-6").update_all(position: 0)
      yor.variants.where(variant_key: "bareleg-4").update_all(position: 1)

      run(prepared.reload)

      listed = prepared.variants.reload.select(&:active?)
      expect(listed.map { |variant| [ variant.variant_key, variant.edition, variant.sku ] }).to eq([
        [ "bareleg-6", "B", "night-wings-studio-yor-b-1-to-6" ], [ "bareleg-4", "B", "night-wings-studio-yor-b-1-to-4" ]
      ])
    end

    it "keeps what was proposed when the supplier's price changes, and asks nobody again" do
      stub_model("Yor")
      prepared = Imports::Intake.call(yor)
      run(prepared)
      requests = variant_requests.size
      yor.variants.find_by!(variant_key: "bareleg-6").update!(full_price: BigDecimal("320"))

      result = prepare(prepared.reload)

      expect(result.ran).to include("variants", "pricing")
      expect(result.ran).not_to include("variant_values")
      expect(rows(prepared).map(&:first)).to eq(%w[A A B B])
      expect(variant_requests.size).to eq(requests)
    end

    it "gives a new value no letter a withdrawn variant holds" do
      stub_model("Yor")
      prepared = Imports::Intake.call(yor)
      run(prepared)
      yor.variants.where(variant_key: %w[pantyhose-6 pantyhose-4]).destroy_all
      create(:product_variant, product: yor, position: 4, variant_key: "swimsuit-6", name: "Swimsuit", options: { "Version" => "Swimsuit", "figure scale" => "1:6" }, full_price: BigDecimal("300"))

      run(prepared.reload)

      listed = prepared.variants.reload.select(&:active?).map { |variant| [ variant.variant_key, variant.edition ] }
      expect(listed).to eq([ [ "bareleg-6", "B" ], [ "bareleg-4", "B" ], [ "swimsuit-6", "C" ] ])
    end

    # A letter a person set on one variant does not move the letter code gave another of the same value.
    it "keeps only letters code gave, not a person's" do
      stub_model("Yor")
      prepared = Imports::Intake.call(yor)
      run(prepared)
      Imports::Decisions.new(prepared, by: "owner@example.com").correct_variant(prepared.variants.find_by!(variant_key: "pantyhose-6"), "edition" => "C")

      prepare(prepared.reload, force: %w[variant_values])

      expect(prepared.variants.reload.map { |variant| [ variant.variant_key, variant.edition ] }).to eq([
        [ "pantyhose-6", "C" ], [ "pantyhose-4", "A" ], [ "bareleg-6", "B" ], [ "bareleg-4", "B" ]
      ])
    end

    it "gives a new value the next letter nobody holds" do
      stub_model("Yor")
      prepared = Imports::Intake.call(yor)
      run(prepared)
      create(:product_variant, product: yor, position: 4, variant_key: "nude-6", name: "Nude", options: { "Version" => "Swimsuit", "figure scale" => "1:6" }, full_price: BigDecimal("300"))

      run(prepared.reload)

      expect(prepared.variants.reload.map(&:edition)).to eq(%w[A A B B C])
    end
  end

  describe "model work" do
    it "is not asked for while it is off: the step waits, prices are made" do
      stub_model("Yor")
      prepared = run(listing(studio: "Night Wings Studio", character: "Yor", images: 0, variants: [ [ "a", { "Version" => "Black pantyhose" } ], [ "b", { "Version" => "Bareleg" } ] ]), model: false)

      expect(step(prepared)).to have_attributes(status: "blocked", blocked_reason: "ai_disabled")
      expect(prepared.variants.map(&:price_status)).to eq(%w[calculated calculated])
      expect(openai_requests).to be_empty
    end

    it "is asked outside a database transaction" do
      levels = []
      stub_model("Yor") { |body| levels << ActiveRecord::Base.connection.open_transactions; openai_variant_options(body) }
      outside = ActiveRecord::Base.connection.open_transactions

      run(yor)

      expect(levels).to eq([ outside ])
    end
  end

  # The review of 2026-12-14: a step that waits for the content review is
  # not taken up again until the review succeeded.
  describe "waiting for the content review" do
    def due(prepared) = Imports::Pipeline.new(prepared.reload, ai_blocker: nil).due_step
    let(:refusing) { workspaces_with(failures: ProductImage.pluck(:id).index_with { Http::BlockedError.new("cdn answered HTTP 403", status: 403) }) }

    it "is not due while the review is given up, and runs once it succeeded" do
      stub_model("Yor")
      product = yor
      prepare(product, workspaces: refusing)
      prepared = prepare(product, workspaces: refusing).prepared

      expect(prepared.steps.find_by(name: "image_review")).to have_attributes(status: "failed", attempts: 3)
      expect(step(prepared)).to have_attributes(status: "blocked", blocked_reason: "waiting_for_image_review")
      expect(due(prepared)).to be_nil
      expect(variant_requests).to be_empty

      result = prepare(prepared, force: %w[image_review])
      expect(result.ran).to include("image_review", "variant_values")
      expect(step(prepared)).to be_succeeded
      expect(rows(prepared).map(&:first)).to eq(%w[A A B B])
      expect(due(prepared)).to be_nil
    end

    it "is not due while the review waits for the product's own budget" do
      stub_model("Yor")
      prepared = with_env("AI_MAX_COST_PER_PRODUCT_USD" => "0.000001") { run(yor) }

      expect(prepared.steps.find_by(name: "image_review")).to have_attributes(status: "blocked", blocked_reason: "ai_product_budget")
      expect(step(prepared)).to have_attributes(status: "blocked", blocked_reason: "waiting_for_image_review")
      expect(due(prepared)).to be_nil
    end
  end

  describe "the step's input" do
    def due(prepared) = Imports::Pipeline.new(prepared.reload, ai_blocker: nil).due_step

    it "makes nothing due when the shop is read again with the same entries" do
      stub_model("Yor")
      prepared = run(yor)
      ShopReference.update_all(read_at: 1.hour.from_now)

      expect(due(prepared)).to be_nil
    end

    it "makes a listing with option values due for a new entry, and a listing without none" do
      stub_model("Yor")
      with_values = run(yor)
      without = run(listing(studio: "Dragon Studio", character: "Messmer", external_id: "plain", variants: [ [ "only", {} ] ]))
      store_shop_values(editions: [ "Maid" ], colours: [], scales: [])

      expect(due(with_values)).to eq("variant_values")
      expect(due(without)).to be_nil
    end

    it "does not move with the order the options are stored in" do
      stub_model("Yor")
      prepared = run(yor)
      yor.variants.each { |variant| variant.update_columns(options: variant.options.to_a.reverse.to_h) }

      expect(due(prepared)).to be_nil
    end
  end

  describe "the successor rule" do
    it "never joins a pair by a letter given in the supplier's order" do
      stub_model("Yor")
      prepared = run(yor)
      lettered = prepared.variants.first
      named = create(:prepared_variant, edition: "Regular", scale: "1:6")

      expect(Imports::Successors::Rule::Pair.new(old: named, new: lettered)).not_to be_stated
      expect(Imports::Successors::Rule::Pair.new(old: named, new: named)).to be_stated
    end

    it "joins a pair by the supplier's own letters" do
      own = create(:prepared_variant, edition: "A", scale: "1:6", field_origins: { "edition" => "supplier" })
      other = create(:prepared_variant, edition: "A", scale: "1:6", field_origins: { "edition" => "supplier" })

      expect(Imports::Successors::Rule::Pair.new(old: own, new: other)).to be_stated
    end
  end
end
