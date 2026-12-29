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
      "Naughty", "Bikini", "Limited", "With LED", "No LED"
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
  # other value as no edition and no colour, sure of it; and describes each
  # version of a compared option as versions say ({ text => facts }), every
  # other one as a plain base and nothing more.
  def stub_model(character, readings = {}, versions = {}, &block)
    stub_openai_pipeline(
      "product_analysis" => openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge("characters" => [ { "name" => character, "confidence" => "high" } ]))),
      "variant_options" => block || ->(body) { openai_variant_options(body, readings, versions) }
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

    it "lets a person confirm what the model was not sure of, where a value took it from the model" do
      prepared = yor_with("Black pantyhose" => { "edition" => "Limited", "certainty" => "medium" }, "Bareleg" => { "edition" => "Naughty" })

      expect(review_codes(prepared)).to eq(%w[variant_values_unconfirmed])
      expect(reason(prepared, "variant_values_unconfirmed")["detail"]).to start_with("The model was not sure of \"Black pantyhose\" (Version) (medium).")
      expect(rows(prepared).map(&:first)).to eq(%w[Limited Limited Naughty Naughty])
      expect(prepared.state).to eq("review")

      Imports::Decisions.new(prepared, by: "owner@example.com").finish_review
      expect(prepared.reload.state).to eq("ready")
    end

    # The owner, 2026-12-21 (#101): letters of code hold without a person.
    it "has no doubt of a value code letters, however sure the model was" do
      prepared = yor_with("Black pantyhose" => { "certainty" => "medium" })

      expect(rows(prepared).map(&:first)).to eq(%w[A A B B])
      expect(review_codes(prepared)).to be_empty
      expect(prepared.state).to eq("ready")
    end

    # Without photos: nothing is compared, and the doubt is a person's.
    it "doubts a colour that is not written in the listing" do
      yor.images.destroy_all
      yor.reload
      prepared = yor_with("Black pantyhose" => { "colour" => "Black" }, "Bareleg" => { "colour" => "Beige" })

      expect(review_codes(prepared)).to include("variant_values_unconfirmed")
      expect(reason(prepared, "variant_values_unconfirmed")["detail"]).to include("The colour Beige of \"Bareleg\" (Version) is not written in the listing.")
      expect(reason(prepared, "variant_values_unconfirmed")["detail"]).not_to include("The colour Black")
      expect(rows(prepared).map { |row| row[1] }).to eq(%w[Black Black Beige Beige])
    end

    # The owner, 2026-12-21 (#101): of a compared option a colour is
    # written, or the photos bear it out (check 21), or it is not used.
    it "does not use such a colour where the versions were compared, and says so" do
      prepared = yor_with("Black pantyhose" => { "colour" => "Black" }, "Bareleg" => { "colour" => "Beige" })

      expect(review_codes(prepared)).to be_empty
      expect(rows(prepared).map { |row| row.first(2) }).to eq([ [ "A", nil ], [ "A", nil ], [ "B", nil ], [ "B", nil ] ])
      expect(reason(prepared, "variant_values_proposed")["detail"]).to include("the colours were not used: Black (\"Black pantyhose\"), Beige (\"Bareleg\")")
      expect(prepared.state).to eq("ready")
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
    # Without photos: with them "Collector" / "Fan" are versions compared in
    # the photos, and a model's Exclusive holds only where they bear it out (#79).
    it "reads an answer Ex as Exclusive" do
      fans = listing(studio: "Some Studio", character: "Fan", external_id: "fan", images: 0, variants: [ [ "collector", { "Version" => "Collector" } ], [ "fan", { "Version" => "Fan" } ] ])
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
      expect(AiRequest.where(purpose: "variant_options").order(:id).pluck(:status)).to eq(%w[succeeded cached])
    end

    # The same with photos (review of #79, F6): the first question compares
    # the versions; once a person set an edition the option is not compared
    # again, and the second question, text only, is a new one.
    it "keeps a person's edition and colour where the first question compared the versions, and asks the second by the words alone" do
      stub_model("Rossi", "A: Red apple" => { "colour" => "Red" }, "B: Blue apple" => { "colour" => "Blue" })
      prepared = run(rossi)
      expect(variant_options_compared(variant_requests.sole)).to eq([ 1 ])
      variant = prepared.variants.first
      Imports::Decisions.new(prepared, by: "owner@example.com").correct_variant(variant, "color" => "Dark red", "edition" => "Limited")

      prepare(prepared, force: %w[variant_values])

      expect(rows(prepared).map { |row| row.first(2) }).to eq([ [ "Limited", "Dark red" ], %w[Regular Blue] ])
      expect(origins(prepared).first).to eq("edition" => "manual", "color" => "manual")
      expect(AiRequest.where(purpose: "variant_options").order(:id).pluck(:status)).to eq(%w[succeeded succeeded])
      expect(variant_options_compared(variant_requests.last)).to be_empty
      expect(openai_images(variant_requests.last)).to be_empty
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

  # The owner, 2026-12-15 (#79): where one version is the character on a
  # simple base and the other the character on a large, elaborate base with
  # a background, that is Regular and Deluxe, whatever the option values
  # call them. The model describes what each version contains; code reads
  # the editions from that (Imports::VariantScope).
  describe "a simpler and a richer version (owner, 2026-12-15)" do
    let(:richer) { { "base" => "scenic", "backdrop" => "yes", "lighting" => "yes", "exceeds" => [ 1 ] } }
    let(:with_led) { { "B (with LED)" => { "edition" => "With LED" } } }

    def caleb(values = [ "A", "B (with LED)" ], **changes)
      listing(studio: "Yunyu Studio", character: "Caleb", variants: values.each_with_index.map { |value, index| [ "v#{index}", { "Version" => value } ] }, **changes)
    end

    def editions(prepared) = rows(prepared).map(&:first)
    def missing(prepared) = reason(prepared, "variant_values_missing")&.dig("detail")
    def compared(body = variant_requests.last) = variant_options_compared(body)

    # The example of the issue, with its option values word for word.
    it "makes Yunyu Studio's Caleb, \"A\" / \"B (with LED)\", Regular and Deluxe where B has a scenic base and a backdrop" do
      stub_model("Caleb", with_led, "B (with LED)" => richer)
      prepared = run(caleb)

      expect(rows(prepared)).to eq([ [ "Regular", nil, "1:6", "yunyu-studio-caleb-regular" ], [ "Deluxe", nil, "1:6", "yunyu-studio-caleb-deluxe" ] ])
      expect(origins(prepared)).to eq([ { "edition" => "model" } ] * 2)
      expect(reason(prepared, "variant_values_proposed")["detail"]).to eq(
        "Version: \"A\" → edition Regular, \"B (with LED)\" → edition Deluxe; " \
        "the photos show \"A\" with a plain base, \"B (with LED)\" with a scenic base, a backdrop, and lighting; versions of increasing scope; With LED was not used."
      )
      expect(prepared.variants.map(&:name)).to eq([ "Regular / 1:6", "Deluxe / 1:6" ])
      expect(prepared.state).to eq("ready")
      expect(step(prepared).details).to include("compared" => [ "Version" ], "photos" => 2)
      expect(step(prepared).details["versions"]["1"].map { |version| version["base"] }).to eq(%w[plain scenic])
    end

    it "gives the same values No LED and With LED where the photos show the same statue, once lit" do
      stub_model("Caleb", with_led, "B (with LED)" => { "lighting" => "yes" })
      prepared = run(caleb)

      expect(rows(prepared)).to eq([ [ "No LED", nil, "1:6", "yunyu-studio-caleb-no-led" ], [ "With LED", nil, "1:6", "yunyu-studio-caleb-with-led" ] ])
      expect(origins(prepared)).to eq([ { "edition" => "model" }, { "edition" => "model" } ])
      expect(reason(prepared, "variant_values_proposed")["detail"]).to include("\"A\" → edition No LED", "versions of the same scope")
      expect(prepared.state).to eq("ready")
    end

    it "gives no counterpart where the lighting the photos show says otherwise" do
      stub_model("Caleb", with_led, "A" => { "lighting" => "yes" }, "B (with LED)" => { "lighting" => "yes" })
      prepared = run(caleb)

      expect(editions(prepared)).not_to include("No LED")
    end

    it "takes Regular and Deluxe for \"A\" / \"B\" in tiers, and letters them as before where they are level" do
      stub_model("Pair", {}, "B" => richer)
      tiers = run(listing(studio: "Some Studio", character: "Pair", external_id: "tiers", variants: [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ] ]))
      expect(editions(tiers)).to eq(%w[Regular Deluxe])
      expect(compared).to eq([ 1 ])

      stub_model("Pair")
      level = run(listing(studio: "Some Studio", character: "Pair", external_id: "level", variants: [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ] ]))
      expect(editions(level)).to eq(%w[A B])
      expect(origins(level).map { |origin| origin["edition"] }).to eq(%w[supplier supplier])
      expect(level.state).to eq("ready")
    end

    # The owner, 2026-12-21 (#101): an option that ends with letters holds
    # without a person, also where the photos did not tell. Until then these
    # listings waited.
    it "letters \"A\" / \"B\" without a person where the photos do not tell them apart, and says so" do
      stub_model("Pair", {}, "B" => richer.merge("identified_by" => "unclear"))
      prepared = run(listing(studio: "Some Studio", character: "Pair", variants: [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ] ]))

      expect(editions(prepared)).to eq(%w[A B])
      expect(origins(prepared).map { |origin| origin["edition"] }).to eq(%w[supplier supplier])
      expect(reason(prepared, "variant_values_proposed")["detail"]).to include(
        "the photos did not tell the versions apart (the photos do not say which version is which), so they follow the words"
      )
      expect(review_codes(prepared)).to be_empty
      expect(prepared.state).to eq("ready")
    end

    it "letters them where a version is in no photo, or the model was not sure of what the photos show" do
      [ { "photos" => [] }, { "certainty" => "medium" } ].each_with_index do |doubt, index|
        stub_model("Pair", {}, "B" => richer.merge(doubt))
        prepared = run(listing(studio: "Some Studio", character: "Pair", external_id: "doubt-#{index}", variants: [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ] ]))

        expect(editions(prepared)).to eq(%w[A B]), doubt.inspect
        expect(reason(prepared, "variant_values_proposed")["detail"]).to include("the photos did not tell the versions apart"), doubt.inspect
      end
    end

    it "makes no Deluxe where the facts say tiers and the model said nothing contains the other, or the reverse" do
      stub_model("Pair", {}, "B" => richer.merge("exceeds" => []))
      facts_only = run(listing(studio: "Some Studio", character: "Pair", external_id: "facts", variants: [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ] ]))
      stub_model("Pair", {}, "B" => { "exceeds" => [ 1 ] })
      exceeds_only = run(listing(studio: "Some Studio", character: "Pair", external_id: "exceeds", variants: [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ] ]))

      expect(editions(facts_only)).to eq(%w[A B])
      expect(editions(exceeds_only)).to eq(%w[A B])
      expect(reason(exceeds_only, "variant_values_proposed")["detail"]).to include("the versions are not of strictly increasing scope")
    end

    # What still waits (owner, 2026-12-14): a letter beside a version the
    # words name.
    it "lets \"A\" / \"B (with LED)\" wait for a person where the photos do not tell them apart, and writes no edition" do
      stub_model("Caleb", with_led, "B (with LED)" => richer.merge("identified_by" => "unclear"))
      prepared = run(caleb)

      expect(editions(prepared)).to all(be_blank)
      expect(missing(prepared)).to start_with(
        "Version: the photos do not tell what the versions \"A\" and \"B (with LED)\" contain or which is which (the photos do not say which version is which): a person sets the editions."
      )
      expect(prepared.variants.map(&:unresolved_options)).to eq([ [ { "name" => "Version", "value" => "A" } ], [ { "name" => "Version", "value" => "B (with LED)" } ] ])
      expect(prepared.state).to eq("review")
      Imports::Decisions.new(prepared, by: "owner@example.com").finish_review
      expect(prepared.reload.state).to eq("review")
    end

    # Check 13: like an answer that leaves a value out, nothing of it is used.
    it "uses nothing of a description that leaves a version out, describes one twice or another, or names a photo not shown or a value of no option" do
      cases = {
        "leaves out \"A\" (Version)" => ->(versions) { versions.shift },
        "describes \"A\" (Version) more than once" => ->(versions) { versions << versions.first.dup },
        "names values that were not to be compared (1.3)" => ->(versions) { versions << versions.first.merge("value" => 3) },
        "names photos that were not shown" => ->(versions) { versions.first["photos"] = [ 3 ] },
        "says it contains values that are not other values of the option" => ->(versions) { versions.last["exceeds"] = [ 2 ] }
      }
      cases.each_with_index do |(fault, change), index|
        AiResult.delete_all
        stub_model("Pair") do |body|
          answer = JSON.parse(JSON.parse(JSON.parse(openai_variant_options(body, {}, "B" => richer)[:body])["output"].last["content"].first["text"]).to_json)
          change.call(answer["versions"])
          openai_http(openai_answer(answer))
        end
        prepared = run(listing(studio: "Some Studio", character: "Pair", external_id: "fault-#{index}", variants: [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ] ]))

        expect(missing(prepared)).to include(fault)
        expect(editions(prepared)).to all(be_blank), fault
      end

      stub_model("Pair") { openai_http(openai_refusal) }
      refused = run(listing(studio: "Some Studio", character: "Pair", external_id: "refused", variants: [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ] ]))
      expect(missing(refused)).to include("it refused")
      expect(editions(refused)).to eq([ nil, nil ])
    end

    # Review of #79 (F12): a description nobody asked for is not read, and is no fault.
    it "reads no description of versions where no option was to be compared" do
      readings = { "Collector" => { "edition" => "Exclusive" }, "Fan" => { "edition" => "Regular" } }
      stub_model("Fan") do |body|
        answer = JSON.parse(JSON.parse(openai_variant_options(body, readings)[:body])["output"].last["content"].first["text"])
        answer["versions"] = [ { "option" => 1, "value" => 1 }.merge(AiHelpers::PLAIN_VERSION) ]
        openai_http(openai_answer(answer))
      end
      prepared = run(listing(studio: "Some Studio", character: "Fan", images: 0, variants: [ [ "collector", { "Version" => "Collector" } ], [ "fan", { "Version" => "Fan" } ] ]))

      expect(compared(variant_requests.sole)).to be_empty
      expect(missing(prepared)).to be_nil
      expect(editions(prepared)).to eq(%w[Exclusive Regular])
    end

    it "gives Regular to the plainer version where the richer one is listed first" do
      stub_model("Pair", {}, "A" => richer.merge("exceeds" => [ 2 ]))
      prepared = run(listing(studio: "Some Studio", character: "Pair", variants: [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ] ]))

      expect(editions(prepared)).to eq(%w[Deluxe Regular])
    end

    it "makes three versions of strictly increasing scope Regular, Deluxe and Exclusive" do
      stub_model("Trio", {}, "B" => { "base" => "scenic", "exceeds" => [ 1 ] }, "C" => { "base" => "scenic", "backdrop" => "yes", "extra_figures" => "yes", "exceeds" => [ 1, 2 ] })
      prepared = run(listing(studio: "Some Studio", character: "Trio", variants: %w[A B C].map { |letter| [ letter.downcase, { "Version" => letter } ] }))

      expect(editions(prepared)).to eq(%w[Regular Deluxe Exclusive])
      expect(rows(prepared).map(&:last)).to eq(%w[some-studio-trio-regular some-studio-trio-deluxe some-studio-trio-exclusive])
    end

    it "letters three versions where the third adds only lighting: no Exclusive, and no letter beside a named edition" do
      stub_model("Trio", {}, "B" => { "base" => "scenic", "exceeds" => [ 1 ] }, "C" => { "base" => "scenic", "lighting" => "yes", "exceeds" => [ 1, 2 ] })
      prepared = run(listing(studio: "Some Studio", character: "Trio", variants: %w[A B C].map { |letter| [ letter.downcase, { "Version" => letter } ] }))

      expect(editions(prepared)).to eq(%w[A B C])
      expect(reason(prepared, "variant_values_proposed")["detail"]).to include("the versions are not of strictly increasing scope")
    end

    it "follows the words with a note where every value is worded and the photos do not tell" do
      stub_model("Caleb", { "Without LED" => { "edition" => "No LED" } }, "With LED" => { "identified_by" => "unclear" })
      prepared = run(caleb([ "Without LED", "With LED" ]))

      expect(editions(prepared)).to eq([ "No LED", "With LED" ])
      expect(compared).to eq([ 1 ])
      expect(reason(prepared, "variant_values_proposed")["detail"]).to include(
        "the photos did not tell the versions apart (the photos do not say which version is which), so they follow the words"
      )
      expect(prepared.state).to eq("ready")
    end

    it "makes worded values Regular and Deluxe where the photos show tiers: With LED is not used" do
      stub_model("Caleb", { "Without LED" => { "edition" => "No LED" } }, "With LED" => richer)
      prepared = run(caleb([ "Without LED", "With LED" ]))

      expect(editions(prepared)).to eq(%w[Regular Deluxe])
      expect(reason(prepared, "variant_values_proposed")["detail"]).to include("No LED, With LED were not used")
    end

    # The owner's decision 1: where the supplier words the shop's entries exactly, or the scope itself, the words win.
    it "compares nothing where the supplier writes the shop's entries exactly, or words the scope itself" do
      stub_model("Caleb", {}, "With LED" => richer)
      exact = run(caleb([ "No LED", "With LED" ], external_id: "exact"))
      expect(variant_requests).to be_empty
      expect(editions(exact)).to eq([ "No LED", "With LED" ])

      stub_model("Caleb", { "Scene version" => { "edition" => "Deluxe" } }, "Scene version" => richer)
      worded = run(caleb([ "Regular version", "Scene version" ], external_id: "worded"))
      expect(compared(variant_requests.sole)).to be_empty
      expect(openai_text(variant_requests.sole)).not_to include("Compare the versions")
      expect(editions(worded)).to eq(%w[Regular Deluxe])
    end

    # Review of #79 (F1): a model's Regular, Deluxe or Exclusive is a claim
    # about the scope, not the supplier's word; the photos must bear it out.
    describe "a model's Regular, Deluxe or Exclusive" do
      def pair(values, external_id) = listing(studio: "Some Studio", character: "Pair", external_id: external_id, variants: values.each_with_index.map { |value, index| [ "v#{index}", { "Version" => value } ] })

      it "lets the option wait where the photos show the versions of increasing scope in another order" do
        stub_model("Fan", { "Collector" => { "edition" => "Exclusive" }, "Fan" => { "edition" => "Regular" } }, "Fan" => richer.merge("exceeds" => [ 1 ]))
        prepared = run(listing(studio: "Some Studio", character: "Fan", variants: [ [ "collector", { "Version" => "Collector" } ], [ "fan", { "Version" => "Fan" } ] ]))

        expect(compared).to eq([ 1 ])
        expect(editions(prepared)).to all(be_blank)
        expect(missing(prepared)).to start_with(
          "Version: the model reads \"Collector\" as Exclusive and \"Fan\" as Regular, and the photos show the versions of increasing scope in another order: a person sets the editions."
        )
        expect(prepared.state).to eq("review")
      end

      it "lets \"A\" / \"B (with LED)\" wait where the model reads B as Deluxe and the photos show the same scope: no No LED, nothing written" do
        stub_model("Caleb", { "B (with LED)" => { "edition" => "Deluxe" } }, "B (with LED)" => { "lighting" => "yes" })
        prepared = run(caleb)

        expect(editions(prepared)).to all(be_blank)
        expect(origins(prepared)).to eq([ {}, {} ])
        expect(missing(prepared)).to start_with("Version: the model reads \"B (with LED)\" as Deluxe, and the photos show versions of the same scope: a person sets the editions.")
      end

      it "lets them wait where the model reads B as Exclusive and the photos do not tell" do
        stub_model("Caleb", { "B (with LED)" => { "edition" => "Exclusive" } }, "B (with LED)" => richer.merge("identified_by" => "unclear"))
        prepared = run(caleb)

        expect(editions(prepared)).to all(be_blank)
        expect(missing(prepared)).to start_with(
          "Version: the model reads \"B (with LED)\" as Exclusive, and the photos do not tell the versions apart (the photos do not say which version is which): a person sets the editions."
        )
      end

      it "takes Regular and Deluxe where the photos show tiers in the order the model read" do
        stub_model("Caleb", { "B (with LED)" => { "edition" => "Deluxe" } }, "B (with LED)" => richer)
        prepared = run(caleb)

        expect(editions(prepared)).to eq(%w[Regular Deluxe])
        expect(origins(prepared)).to eq([ { "edition" => "model" } ] * 2)
        expect(prepared.state).to eq("ready")
      end

      it "takes Regular for a value the model read so where it is the plainest of the tiers" do
        stub_model("Pair", { "Basic" => { "edition" => "Regular" } }, "Scene" => richer)
        prepared = run(pair(%w[Basic Scene], "regular"))

        expect(editions(prepared)).to eq(%w[Regular Deluxe])
      end

      # The supplier's own abbreviations (SCOPE_ABBREVIATIONS): the words stand, nothing is compared.
      it "compares nothing where the supplier abbreviates the scope itself: Reg, DX, EX" do
        {
          [ "Reg", "Scene" ] => %w[Regular Deluxe], [ "Basic", "DX" ] => %w[Regular Deluxe], [ "Basic", "EX" ] => %w[Regular Exclusive]
        }.each_with_index do |(values, wanted), index|
          readings = values.zip(wanted).to_h { |value, edition| [ value, { "edition" => edition } ] }
          stub_model("Pair", readings, values.last => richer)
          prepared = run(pair(values, "abbreviated-#{index}"))

          expect(compared(variant_requests.last)).to be_empty, values.inspect
          expect(editions(prepared)).to eq(wanted), values.inspect
        end
      end
    end

    # Review of #79 (F2): two or three versions and at most one set beside them.
    it "compares three versions with a set beside them, and gives the set Combo" do
      stub_model(
        "Trio", { "A+B+C set" => { "edition" => "Combo", "combines" => [ 1, 2, 3 ] } },
        "B" => { "base" => "scenic", "exceeds" => [ 1 ] }, "C" => { "base" => "scenic", "backdrop" => "yes", "extra_figures" => "yes", "exceeds" => [ 1, 2 ] }
      )
      prepared = run(listing(studio: "Some Studio", character: "Trio", variants: [ "A", "B", "C", "A+B+C set" ].each_with_index.map { |value, index| [ "v#{index}", { "Version" => value } ] }))

      expect(compared).to eq([ 1 ])
      expect(editions(prepared)).to eq(%w[Regular Deluxe Exclusive Combo])
    end

    it "compares no option of four versions: \"A\" / \"B\" / \"C\" / \"D\" are read as before, and nobody is asked" do
      stub_model("Quad", {}, "D" => richer)
      prepared = run(listing(studio: "Some Studio", character: "Quad", variants: %w[A B C D].map { |letter| [ letter.downcase, { "Version" => letter } ] }))

      expect(variant_requests).to be_empty
      expect(editions(prepared)).to eq(%w[A B C D])
    end

    it "compares no option with two sets beside the versions" do
      stub_model("Quad", { "A+B" => { "edition" => "Combo", "combines" => [ 1, 2 ] }, "Both, boxed" => { "edition" => "Combo", "combines" => [ 1, 2 ] } }, "B" => richer)
      prepared = run(listing(studio: "Some Studio", character: "Quad", variants: [ "A", "B", "A+B", "Both, boxed" ].each_with_index.map { |value, index| [ "v#{index}", { "Version" => value } ] }))

      expect(variant_requests.map { |body| compared(body) }.flatten).to be_empty
    end

    it "lets the colours carry where they tell the values apart" do
      stub_model("Rossi", { "A: Red apple" => { "colour" => "Red" }, "B: Blue apple" => { "colour" => "Blue" } }, "B: Blue apple" => richer)
      prepared = run(rossi)

      expect(rows(prepared).map { |row| row.first(2) }).to eq([ %w[Regular Red], %w[Regular Blue] ])
    end

    it "waits for a person where the shop lacks Deluxe, and names it" do
      ShopReference.where(reference_type: "edition", name: "Deluxe").delete_all
      stub_model("Caleb", with_led, "B (with LED)" => richer)
      prepared = run(caleb)

      expect(editions(prepared)).to all(be_blank)
      expect(missing(prepared)).to include("the shop has no edition \"Deluxe\": create it in Shopify and read the shop's entries again, or set the variants.")
    end

    it "is read as before where the content review left no approved photo, and asks nobody about \"A\" / \"B\"" do
      stub_model("Pair", {}, "B" => richer)
      prepared = run(listing(studio: "Some Studio", character: "Pair", images: 0, variants: [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ] ]))

      expect(variant_requests).to be_empty
      expect(editions(prepared)).to eq(%w[A B])
    end

    it "waits while model work is off, and gives no letter meanwhile" do
      stub_model("Pair")
      prepared = run(listing(studio: "Some Studio", character: "Pair", variants: [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ] ]), model: false)

      expect(step(prepared)).to have_attributes(status: "blocked", blocked_reason: "ai_disabled")
      expect(editions(prepared)).to all(be_blank)
      expect(openai_requests).to be_empty
    end

    it "shows at most ten photos, spread over the gallery, approved ones only, and no price or stock" do
      product = listing(studio: "Some Studio", character: "Pair", images: 14, variants: [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ] ])
      stub_openai_pipeline(
        "content_review" => ->(body) { openai_review(review_numbers(body).index_with { |number| number == 14 ? [ "excluded", "exposed_genitals" ] : "approved" }) },
        "variant_options" => ->(body) { openai_variant_options(body, {}, "B" => richer) }
      )
      prepared = run(product)

      body = variant_requests.sole
      approved = prepared.images.select(&:approved?)
      shown = openai_images(body).map { |part| Base64.decode64(part["image_url"].split(",", 2).last)[/rendition \d+ of (\h+)/, 1] }
      expect(approved.size).to eq(13)
      expect(shown.size).to eq(10)
      expect(shown).to all(be_in(approved.map(&:sha256)))
      expect(shown.first).to eq(approved.first.sha256)
      expect(shown.last).to eq(approved.last.sha256)
      expect(openai_text(body)).to include("Compare the versions of option 1.\nThe 10 photos that follow are numbered 1 to 10.")
      expect(openai_text(body)).not_to include("300", "USD", "stock")
      expect(editions(prepared)).to eq(%w[Regular Deluxe])
    end

    it "keeps the editions an option of versions holds on later runs, like a letter, and compares nothing again" do
      stub_model("Caleb", with_led, "B (with LED)" => richer)
      prepared = run(caleb)
      requests = variant_requests.size

      AiResult.delete_all
      stub_model("Caleb", with_led, "B (with LED)" => { "lighting" => "yes" })
      prepare(prepared, force: %w[variant_values])

      expect(editions(prepared)).to eq(%w[Regular Deluxe])
      expect(variant_requests.size).to eq(requests + 1)
      expect(compared).to be_empty
      expect(openai_text(variant_requests.last)).not_to include("Compare the versions")
    end

    # Review of #79 (F4): the regular edition a variant got because no option
    # gave one (say, before the supplier added the option) is no edition of
    # the option's.
    it "compares an option whose variants hold only the regular edition code gave by default" do
      stub_model("Pair") { openai_http(openai_refusal) }
      prepared = run(listing(studio: "Some Studio", character: "Pair", variants: [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ] ]))
      expect(editions(prepared)).to all(be_blank)
      prepared.variants.each { |variant| variant.prepare("derived", edition: "Regular") && variant.save! }
      expect(origins(prepared)).to eq([ { "edition" => "derived" } ] * 2)

      AiResult.delete_all
      stub_model("Pair", {}, "B" => richer)
      prepare(prepared.reload, force: %w[variant_values])

      expect(compared).to eq([ 1 ])
      expect(editions(prepared)).to eq(%w[Regular Deluxe])
    end

    it "compares nothing for an option one of whose variants holds a letter, a person's edition, or is the shop's" do
      ab = [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ] ]
      stub_model("Pair")
      lettered = run(listing(studio: "Some Studio", character: "Pair", external_id: "lettered", variants: ab))
      expect(editions(lettered)).to eq(%w[A B])

      # A new question, were it asked: the comparison before it is not in the cache.
      AiResult.delete_all
      stub_model("Pair", {}, "B" => richer)
      requests = variant_requests.size
      prepare(lettered, force: %w[variant_values])
      expect(variant_requests.size).to eq(requests)
      expect(editions(lettered)).to eq(%w[A B])

      stub_model("Pair") { openai_http(openai_refusal) }
      by_person = run(listing(studio: "Some Studio", character: "Pair", external_id: "person", variants: ab))
      Imports::Decisions.new(by_person, by: "owner@example.com").correct_variant(by_person.variants.first, "edition" => "Limited")
      stub_model("Pair", {}, "B" => richer)
      requests = variant_requests.size
      prepare(by_person.reload, force: %w[variant_values])
      expect(variant_requests.size).to eq(requests)
      expect(editions(by_person)).to eq(%w[Limited B])

      stub_model("Pair") { openai_http(openai_refusal) }
      in_shop = Imports::Intake.call(listing(studio: "Some Studio", character: "Pair", external_id: "shop", variants: ab))
      run(in_shop)
      variant = in_shop.variants.first
      link = in_shop.create_shop_product!(shopify_product_id: "gid://shopify/Product/7002", origin: "created", linked_by: "owner@example.com")
      link.shop_variants.create!(
        prepared_variant: variant, shopify_variant_id: "gid://shopify/ProductVariant/7102", inventory_item_id: "gid://shopify/InventoryItem/7202", basis: "created", sku: variant.sku
      )
      stub_model("Pair", {}, "B" => richer)
      requests = variant_requests.size
      prepare(in_shop.reload, force: %w[variant_values])
      expect(variant_requests.size).to eq(requests)
      expect(editions(in_shop)).to eq([ nil, "B" ])
    end

    describe "the deploy" do
      def due(prepared) = Imports::Pipeline.new(prepared.reload, ai_blocker: nil).due_step

      def step_of(prepared)
        context = Imports::Context.new(prepared: prepared.reload, product: prepared.supplier_product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil)
        Imports::Steps::ProposeVariantValues.new(context)
      end

      # What the step recorded before the photos were compared: its input in
      # the shape of 2026-12-14, the first of the earlier shapes (the second
      # is that of 2026-12-15, before the description was evidence, #96).
      def recorded_before(prepared)
        before = step_of(prepared).alternate_fingerprints.first
        step(prepared).update_columns(input_fingerprint: before)
        before
      end

      it "makes nothing due for a record taken in the shape of 2026-12-14" do
        stub_model("Pair")
        prepared = run(listing(studio: "Some Studio", character: "Pair", variants: [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ] ]))
        before = recorded_before(prepared)

        expect(step_of(prepared).fingerprint).not_to eq(before)
        expect(due(prepared)).to be_nil
      end

      it "makes the step due where what it read changed" do
        stub_model("Pair")
        prepared = run(listing(studio: "Some Studio", character: "Pair", variants: [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ] ]))
        recorded_before(prepared)
        store_shop_values(editions: [ "Maid" ], colours: [], scales: [])

        expect(due(prepared)).to eq("variant_values")
      end

      # Until #101 only a forced run compared it: now a listing whose
      # versions hold nothing is asked once more by itself.
      it "compares a product with a gap, whose record is of 2026-12-14, once" do
        stub_model("Caleb", with_led, "B (with LED)" => richer.merge("identified_by" => "unclear"))
        prepared = run(caleb)
        expect(editions(prepared)).to all(be_blank)
        proposer = step_of(prepared)
        before = proposer.send(:shape, Imports::VariantProposal::VERSION_BEFORE_SCOPE, scope: false, description: false, read: proposer.send(:earlier))
        step(prepared).update_columns(input_fingerprint: Imports::Fingerprint.digest(before))
        expect(due(prepared)).to eq("variant_values")

        # The answer of 2026-12-14 was to another question (version 1), so none is in the cache.
        AiResult.delete_all
        stub_model("Caleb", with_led, "B (with LED)" => richer)
        prepare(prepared)

        expect(editions(prepared)).to eq(%w[Regular Deluxe])
        expect(due(prepared)).to be_nil
      end
    end

    it "keeps a product with editions from the photos from the scheduled run's drafts while a model's variants wait for a person" do
      stub_model("Caleb", with_led, "B (with LED)" => richer)
      prepared = run(caleb)

      check = Imports::Automation::DraftCheck.new(since: Date.new(2026, 12, 1))
      expect(check.refusal(prepared.reload, nil)&.code).to eq("variant_values_from_model")
    end
  end

  # The owner's basis of 2026-12-21 (#96, BD): a colour written in a line
  # of the description that names the value counts as written, and where
  # the colours tell lettered versions apart, the bare letter is no edition.
  describe "a colour written in the description (owner, 2026-12-21)" do
    let(:colours) { { "A" => { "colour" => "Red" }, "B" => { "colour" => "Blue" } } }

    def pair(description, external_id: "colours", character: "Pair", **changes)
      listing(studio: "Some Studio", character: character, external_id: external_id, description: description,
              variants: [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ] ], **changes)
    end

    it "makes \"A\" / \"B\" with \"A: Red dress\", \"B: Blue dress\" Regular / Red and Regular / Blue, as Rossi, without a doubt" do
      stub_model("Pair", colours)
      prepared = run(pair("A: Red dress\nB: Blue dress"))

      expect(rows(prepared)).to eq([ [ "Regular", "Red", "1:6", "some-studio-pair-red" ], [ "Regular", "Blue", "1:6", "some-studio-pair-blue" ] ])
      expect(origins(prepared)).to eq([ { "edition" => "derived", "color" => "model" } ] * 2)
      expect(review_codes(prepared)).to be_empty
      expect(prepared.state).to eq("ready")
    end

    it "counts \"Dark red\" as one colour, not also Red" do
      stub_model("Pair", "A" => { "colour" => "Dark red" }, "B" => { "colour" => "Blue" })
      prepared = run(pair("A: dark red dress\nB: blue dress", external_id: "dark"))

      expect(rows(prepared).map { |row| row.first(2) }).to eq([ [ "Regular", "Dark red" ], %w[Regular Blue] ])
      expect(review_codes(prepared)).to be_empty
    end

    it "counts the colour right after the label, also behind filler words: \"A: Red\", \"B - Blue version\", \"Version A: Colour red\"" do
      [ "A: Red\nB - Blue version", "Version A: Colour red\nB) blue" ].each_with_index do |description, index|
        stub_model("Label #{index}", colours)
        prepared = run(pair(description, external_id: "label-#{index}", character: "Label #{index}"))

        expect(rows(prepared).map { |row| row.first(2) }).to eq([ %w[Regular Red], %w[Regular Blue] ]), description
        expect(review_codes(prepared)).to be_empty, description
      end
    end

    # Not written, and not borne out by the photos: not used (#101).
    it "uses no colour from a line with two colours, from a line that names no value, or from a colour later in the line" do
      [
        "A: Red or blue dress\nB: Blue dress", "The dress is red\nB: Blue dress", "A: Regular statue on a red base\nB: Blue dress"
      ].each_with_index do |description, index|
        stub_model("Pair #{index}", colours)
        prepared = run(pair(description, external_id: "doubt-#{index}", character: "Pair #{index}"))

        expect(rows(prepared).map { |row| row.first(2) }).to eq([ [ "A", nil ], [ "B", nil ] ]), description
        expect(reason(prepared, "variant_values_proposed")["detail"]).to include("the colours were not used: Red (\"A\"), Blue (\"B\")"), description
        expect(review_codes(prepared)).to be_empty, description
      end
    end

    # Colours read into the words alone, which neither the listing writes
    # nor the description of the versions bears out (#101, check 21).
    it "keeps the letters, without a colour and without a doubt, where the colours are not written and the photos do not bear them out" do
      { nil => "photos", "A: Regular statue on a red base\nB: Deluxe statue on a blue base" => "base" }.each do |description, name|
        stub_model("Photos #{name}", colours)
        prepared = run(pair(description, external_id: "photos-#{name}", character: "Photos #{name}"))

        expect(rows(prepared).map { |row| row.first(2) }).to eq([ [ "A", nil ], [ "B", nil ] ]), name
        expect(review_codes(prepared)).to be_empty, name
      end
    end

    # Four values are no option of versions (review of #96, M18): the
    # letters of such an option stay, whatever the colours.
    it "keeps the letters of an option of four values with written colours" do
      stub_model("Four", "A" => { "colour" => "Red" }, "B" => { "colour" => "Blue" }, "C" => { "colour" => "Black" }, "D: White Tokomaki" => { "colour" => "White" })
      values = [ "A", "B", "C", "D: White Tokomaki" ]
      prepared = run(listing(studio: "Some Studio", character: "Four", description: "A: Red\nB: Blue\nC: Black\nD: White",
                             variants: values.each_with_index.map { |value, index| [ "v#{index}", { "Version" => value } ] }))

      expect(variant_options_compared(variant_requests.sole)).to be_empty
      expect(rows(prepared).first(3).map { |row| row.first(2) }).to eq([ %w[A Red], %w[B Blue], %w[C Black] ])
    end

    it "keeps the letters an option holds, and asks nobody about them again" do
      stub_model("Pair")
      prepared = run(pair(nil, external_id: "held"))
      expect(editions = rows(prepared).map(&:first)).to eq(%w[A B])

      prepared.supplier_product.update_columns(description: "A: Red dress\nB: Blue dress")
      AiResult.delete_all
      stub_model("Pair", colours)
      requests = variant_requests.size
      prepare(prepared.reload, force: %w[variant_values])

      expect(variant_requests.size).to eq(requests)
      expect(rows(prepared).map(&:first)).to eq(editions)
    end
  end

  # The owner, 2026-12-21 (#96): the supplier states versions and details
  # in the description, under "Products Details", as plain text. The
  # question carries its lines, cut by code; the model still describes,
  # code still decides.
  describe "the supplier's description (owner, 2026-12-21)" do
    let(:richer) { { "base" => "scenic", "backdrop" => "yes", "exceeds" => [ 1 ] } }
    let(:payment_plan) { "Payment Plan\nDeposit:79USD/129USD(paid now)\nPrice:239USD/349USD\nFirst month:80USD/110USD" }
    let(:standing_line) { "FNC Select – Artistry in every detail. Redefine collection with excellence." }
    let(:contents) { [ standing_line, "A: the statue on a simple stand", "B: with a scenic base and a backdrop", payment_plan ].join("\n") }

    def pair(description: contents, external_id: "pair", values: %w[A B], **changes)
      listing(studio: "Some Studio", character: "Pair", external_id: external_id, description: description,
              variants: values.each_with_index.map { |value, index| [ "v#{index}", { "Version" => value } ] }, **changes)
    end

    def editions(prepared) = rows(prepared).map(&:first)
    def missing(prepared) = reason(prepared, "variant_values_missing")&.dig("detail")
    def in_no_photo(lines) = richer.merge("photos" => [], "identified_by" => "unclear", "lines" => lines)
    def due(prepared) = Imports::Pipeline.new(prepared.reload, ai_blocker: nil).due_step

    it "makes \"A\" / \"B\" Regular and Deluxe where the photos show A and a line that names B says what B contains" do
      stub_model("Pair", {}, "A" => { "lines" => [ 1 ] }, "B" => in_no_photo([ 2 ]))
      prepared = run(pair)

      expect(rows(prepared)).to eq([ [ "Regular", nil, "1:6", "some-studio-pair-regular" ], [ "Deluxe", nil, "1:6", "some-studio-pair-deluxe" ] ])
      expect(origins(prepared)).to eq([ { "edition" => "model" } ] * 2)
      expect(reason(prepared, "variant_values_proposed")["detail"]).to eq(
        "Version: \"A\" → edition Regular, \"B\" → edition Deluxe; the photos and the description show \"A\" with a plain base (line 1 of the description), " \
        "\"B\" with a scenic base and a backdrop (line 2 of the description); versions of increasing scope."
      )
      expect(step(prepared).details).to include("description" => 2, "compared" => [ "Version" ])
      expect(step(prepared).details["versions"]["1"].map { |version| version.slice("lines", "stated") }).to eq([ { "lines" => [ 1 ], "stated" => true }, { "lines" => [ 2 ], "stated" => true } ])
      expect(prepared.state).to eq("ready")
    end

    # Letters without a person since 2026-12-21 (#101); nothing of the
    # description is used.
    it "letters them where the lines the model names do not name the version: its word alone states nothing" do
      description = [ contents, "Weapon accessories" ].join("\n")
      stub_model("Pair", {}, "B" => in_no_photo([ 3 ]))
      prepared = run(pair(description: description))

      expect(editions(prepared)).to eq(%w[A B])
      expect(reason(prepared, "variant_values_proposed")["detail"]).to include(
        "neither the photos nor the description told the versions apart (a version is in no photo, and no line of the description that names it says what it contains), " \
        "so they follow the words"
      )
      expect(step(prepared).details["versions"]["1"].last).to include("lines" => [ 3 ], "stated" => false)
      expect(prepared.state).to eq("ready")
    end

    it "tells which photo shows which version by the description's words where a line names it" do
      stub_model("Pair", {}, "A" => { "lines" => [ 1 ], "identified_by" => "description" }, "B" => richer.merge("photos" => [ 2 ], "identified_by" => "description", "lines" => [ 2 ]))
      prepared = run(pair)

      expect(editions(prepared)).to eq(%w[Regular Deluxe])
      expect(step(prepared).details["versions"]["1"].map { |version| version["identified_by"] }).to eq(%w[description description])
    end

    it "takes identified_by description for unclear where no description was sent, or the version names no line that names it" do
      stub_model("Pair", {}, "B" => richer.merge("photos" => [ 2 ], "identified_by" => "description", "lines" => []))
      without = run(pair(description: nil, external_id: "without"))
      with_other = run(pair(external_id: "with"))

      [ without, with_other ].each do |prepared|
        expect(editions(prepared)).to eq(%w[A B])
        expect(step(prepared).details["versions"]["1"].last["identified_by"]).to eq("unclear")
      end
      expect(reason(without, "variant_values_proposed")["detail"]).to include("the photos did not tell the versions apart (the photos do not say which version is which)")
      expect(reason(with_other, "variant_values_proposed")["detail"]).to include("(neither the photos nor the description say which version is which)")
    end

    # Check 13: like a photo that was not shown.
    it "uses nothing of a description of the versions that names a line that was not shown, or one twice" do
      [ [ 3 ], [ 0 ], [ 2, 2 ], [ "2" ] ].each_with_index do |lines, index|
        AiResult.delete_all
        stub_model("Pair", {}, "B" => in_no_photo(lines))
        prepared = run(pair(external_id: "lines-#{index}"))

        expect(missing(prepared)).to include("The model's description of \"B\" (Version) names lines of the description that were not shown."), lines.inspect
        expect(editions(prepared)).to all(be_blank), lines.inspect
      end
    end

    it "makes three versions told by the description Regular, Deluxe and Exclusive, and letters them all where the third adds only lighting" do
      description = "A: statue only\nB: with a scenic base\nC: with a scenic base, a backdrop and a second figure"
      trio = { "A" => { "lines" => [ 1 ] }, "B" => in_no_photo([ 2 ]).merge("backdrop" => "no"),
               "C" => in_no_photo([ 3 ]).merge("extra_figures" => "yes", "exceeds" => [ 1, 2 ]) }
      stub_model("Trio", {}, trio)
      told = run(listing(studio: "Some Studio", character: "Trio", external_id: "told", description: description, variants: %w[A B C].map { |letter| [ letter.downcase, { "Version" => letter } ] }))
      expect(editions(told)).to eq(%w[Regular Deluxe Exclusive])

      stub_model("Trio", {}, trio.merge("C" => in_no_photo([ 3 ]).merge("backdrop" => "no", "lighting" => "yes", "exceeds" => [ 1, 2 ])))
      lit = run(listing(studio: "Some Studio", character: "Trio", external_id: "lit", description: "A: statue only\nB: with a scenic base\nC: with a scenic base, lit",
                        variants: %w[A B C].map { |letter| [ letter.downcase, { "Version" => letter } ] }))
      expect(editions(lit)).to eq(%w[A B C])
      expect(reason(lit, "variant_values_proposed")["detail"]).to include("the versions are not of strictly increasing scope")
    end

    it "uses nothing the description states of a version where the model was not sure, or a fact is unclear: letters" do
      [ { "certainty" => "medium" }, { "backdrop" => "unclear" } ].each_with_index do |doubt, index|
        stub_model("Pair", {}, "B" => in_no_photo([ 2 ]).merge(doubt))
        prepared = run(pair(external_id: "doubt-#{index}"))

        expect(editions(prepared)).to eq(%w[A B]), doubt.inspect
        expect(reason(prepared, "variant_values_proposed")["detail"]).to include("neither the photos nor the description told the versions apart"), doubt.inspect
      end
    end

    it "gives no Deluxe where the description says only that B lights up" do
      stub_model("Pair", {}, "B" => in_no_photo([ 2 ]).merge("base" => "plain", "backdrop" => "no", "lighting" => "yes", "exceeds" => []))
      prepared = run(pair(description: "A: statue only\nB: with LED"))

      expect(editions(prepared)).to eq(%w[A B])
      expect(editions(prepared)).not_to include("Deluxe")
    end

    it "takes a value the model is sure of with the description, where it was not sure without" do
      unsure = lambda do |body|
        certainty = variant_description_lines(body).any? ? "high" : "medium"
        openai_variant_options(body, "Collector" => { "edition" => "Limited", "certainty" => certainty }, "Fan" => { "edition" => "Naughty" })
      end
      stub_model("Fan", &unsure)
      fan = [ [ "collector", { "Version" => "Collector" } ], [ "fan", { "Version" => "Fan" } ] ]
      without = run(listing(studio: "Some Studio", character: "Fan", external_id: "without", variants: fan))
      with = run(listing(studio: "Some Studio", character: "Fan", external_id: "with", description: "Collector: limited to 300 copies worldwide", variants: fan))

      expect(review_codes(without)).to eq(%w[variant_values_unconfirmed])
      expect(review_codes(with)).not_to include("variant_values_unconfirmed", "variant_values_missing")
      expect(note_codes(with)).to include("variant_values_proposed")
      expect(editions(with)).to eq(%w[Limited Naughty])
    end

    # AGENTS.md: "Do not show it prices or stock".
    it "carries Naruto's lines and nothing of Yagami's payment plan, shipping table or standing line" do
      stored = [ parse_fnc_product("yagami").description, *parse_fnc_product("naruto_in_stock").description.split("\n")[1, 23] ].join("\n")
      stub_model("Yor", "Black pantyhose" => { "colour" => "Black" })
      prepared = run(listing(studio: "Night Wings Studio", character: "Yor", external_id: "naruto", description: stored, images: 0,
                             variants: [ [ "p", { "Version" => "Black pantyhose" } ], [ "b", { "Version" => "Bareleg" } ] ]))

      body = variant_requests.sole
      text = openai_text(body)
      expect(variant_description_lines(body).size).to eq(23)
      expect(variant_description_lines(body)[19]).to eq("EX: extra DLC")
      expect(text).not_to include("USD", "Deposit", "Paypal", "Shipping", " | ", "FNC Select", "239", "$")
      expect(body["instructions"]).to include(Ai::Prompts::VariantOptions::DESCRIPTION.strip)
      expect(body["instructions"]).not_to include("EX: extra DLC", "Rasengan")
      expect(openai_images(body)).to be_empty
      expect(step(prepared).details).to include("description" => 23)
    end

    it "sends no description block where the cut leaves no line, and asks as before" do
      stub_model("Yor", "Black pantyhose" => { "colour" => "Black" })
      run(listing(studio: "Night Wings Studio", character: "Yor", external_id: "boiler", description: parse_fnc_product("messmer").description, images: 0,
                  variants: [ [ "p", { "Version" => "Black pantyhose" } ], [ "b", { "Version" => "Bareleg" } ] ]))

      body = variant_requests.sole
      expect(openai_text(body)).not_to include("<description>")
      expect(body["instructions"]).to eq(Ai::Prompts::VariantOptions::INSTRUCTIONS)
    end

    it "shows no photo with a description where the option is neither mixed nor one of versions" do
      stub_model("Messmer", "Exclusive Pre-order Edition" => { "edition" => "Exclusive" })
      prepared = run(listing(studio: "Dragon Studio", character: "Messmer", external_id: "single", description: "Exclusive Pre-order Edition: with a numbered plate",
                             variants: [ [ "only", { "Version" => "Exclusive Pre-order Edition" } ] ]))

      body = variant_requests.sole
      expect(variant_description_lines(body)).to eq(1 => "Exclusive Pre-order Edition: with a numbered plate")
      expect(openai_images(body)).to be_empty
      expect(prepared.images.select(&:approved?).size).to eq(2)
      expect(editions(prepared)).to eq(%w[Exclusive])
    end

    it "keeps a product whose editions a version told by the description gives from the scheduled run's drafts while a model's variants wait" do
      stub_model("Pair", {}, "A" => { "lines" => [ 1 ] }, "B" => in_no_photo([ 2 ]))
      prepared = run(pair)

      check = Imports::Automation::DraftCheck.new(since: Date.new(2026, 12, 1))
      expect(check.refusal(prepared.reload, nil)&.code).to eq("variant_values_from_model")
    end

    it "asks nobody where code settles the listing, whatever the description says" do
      stub_model("Pair")
      prepared = run(pair(values: %w[Regular Deluxe], description: "Regular: statue only\nDeluxe: with a backdrop"))

      expect(variant_requests).to be_empty
      expect(editions(prepared)).to eq(%w[Regular Deluxe])
    end

    it "compares nothing where the supplier words the scope in the option values, also with a description of the contents" do
      stub_model("Pair", { "Reg" => { "edition" => "Regular" }, "DX" => { "edition" => "Deluxe" } }, "DX" => richer)
      prepared = run(pair(values: %w[Reg DX], description: "Reg: statue only\nDX: with a scenic base and a backdrop"))

      expect(variant_options_compared(variant_requests.sole)).to be_empty
      expect(openai_images(variant_requests.sole)).to be_empty
      expect(editions(prepared)).to eq(%w[Regular Deluxe])
    end

    it "lets a model's Deluxe read in the description wait where the versions are level" do
      stub_model("Fan", { "Fan" => { "edition" => "Deluxe" } }, "Fan" => { "lines" => [ 2 ] })
      prepared = run(listing(studio: "Some Studio", character: "Fan", description: "Collector: statue only\nFan: the deluxe version",
                             variants: [ [ "collector", { "Version" => "Collector" } ], [ "fan", { "Version" => "Fan" } ] ]))

      expect(editions(prepared)).to all(be_blank)
      expect(missing(prepared)).to start_with("Version: the model reads \"Fan\" as Deluxe, and the photos and the description show versions of the same scope: a person sets the editions.")
    end

    it "keeps code's reading of a value whatever the model reads in the description" do
      stub_model("Pair", { "A" => { "edition" => "Deluxe" } })
      prepared = run(pair(description: "A: the deluxe statue with LED\nB: the regular statue", images: 0))

      expect(editions(prepared)).to eq(%w[A B])
      expect(origins(prepared).map { |origin| origin["edition"] }).to eq(%w[supplier supplier])
    end

    it "changes no scale, and writes nothing into the supplier's description" do
      stub_model("Pair", {}, "A" => { "lines" => [ 1 ] }, "B" => in_no_photo([ 2 ]))
      product = pair(description: [ contents, "A 1/4 scale version is planned" ].join("\n"))
      before = product.reload.attributes.slice("description", "scale", "content_changed_at")
      prepared = run(product)

      expect(rows(prepared).map { |row| row[2] }).to eq(%w[1:6 1:6])
      expect(product.reload.attributes.slice("description", "scale", "content_changed_at")).to eq(before)
    end

    it "writes no line of the description into a log" do
      logged = []
      allow(EventLog).to receive(:write).and_wrap_original do |original, level, event, context|
        logged << [ event, context ]
        original.call(level, event, context)
      end
      stub_model("Pair", {}, "A" => { "lines" => [ 1 ] }, "B" => in_no_photo([ 2 ]))
      run(pair)

      expect(logged.map(&:first)).to include("ai.request")
      expect(logged.to_s).not_to include("simple stand", "scenic base and a backdrop")
    end

    it "asks nobody about a product in the shop, whatever its description says of versions" do
      stub_model("Pair") { openai_http(openai_refusal) }
      in_shop = Imports::Intake.call(pair(external_id: "shop"))
      run(in_shop)
      link = in_shop.create_shop_product!(shopify_product_id: "gid://shopify/Product/7003", origin: "created", linked_by: "owner@example.com")
      in_shop.variants.each_with_index do |variant, index|
        link.shop_variants.create!(
          prepared_variant: variant, shopify_variant_id: "gid://shopify/ProductVariant/72#{index}", inventory_item_id: "gid://shopify/InventoryItem/73#{index}", basis: "created",
          sku: variant.sku
        )
      end
      requests = variant_requests.size
      AiResult.delete_all
      stub_model("Pair", {}, "B" => in_no_photo([ 2 ]))
      prepare(in_shop.reload, force: %w[variant_values])

      expect(variant_requests.size).to eq(requests)
      expect(editions(in_shop)).to eq([ nil, nil ])
    end

    describe "the step's input and the deploy" do
      def step_of(prepared)
        context = Imports::Context.new(prepared: prepared.reload, product: prepared.supplier_product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil)
        Imports::Steps::ProposeVariantValues.new(context)
      end

      def record_shape(prepared, index) = step(prepared).update_columns(input_fingerprint: step_of(prepared).alternate_fingerprints.fetch(index))

      # The step's input in the shape of the rule before #116.
      def before_pair(prepared)
        Imports::Fingerprint.digest(step_of(prepared).send(:shape, Imports::VariantProposal::VERSION_BEFORE_PAIR, scope: true, description: true, unseen: true))
      end

      it "is not due for a new price in the payment plan, and due for a changed line about the product" do
        stub_model("Pair", {}, "A" => { "lines" => [ 1 ] }, "B" => in_no_photo([ 2 ]))
        prepared = run(pair)
        product = prepared.supplier_product

        recorded = step(prepared).input_fingerprint
        product.update_columns(description: [ contents.sub("Price:239USD/349USD", "Price:259USD/369USD"), "United States | / | $40/40-65USD" ].join("\n"))
        expect(step_of(prepared).fingerprint).to eq(recorded)

        product.update_columns(description: contents.sub("simple stand", "plain disc"))
        expect(step_of(prepared).fingerprint).not_to eq(recorded)
      end

      it "names the lines, not the stored text, and no description where nothing is read" do
        stub_model("Pair", {}, "A" => { "lines" => [ 1 ] }, "B" => in_no_photo([ 2 ]))
        prepared = run(pair)
        input = step_of(prepared).input

        expect(input["description"]).to eq([ "A: the statue on a simple stand", "B: with a scenic base and a backdrop" ])
        expect(input.to_s).not_to include("USD", "FNC Select")

        stub_model("Pair")
        settled = run(pair(values: %w[Regular Deluxe], external_id: "settled"))
        expect(step_of(settled).input).not_to have_key("description")
      end

      it "asks a listing again that waits for a person because of its variants and whose description leaves a line, once" do
        stub_model("Pair") { openai_http(openai_refusal) }
        prepared = run(pair)
        expect(review_codes(prepared)).to include("variant_values_missing")
        # No shape older than that before #116 holds, which this run's is.
        expect(step_of(prepared).alternate_fingerprints).to eq([ before_pair(prepared) ])

        # What the step recorded before #96: in the shape of 2026-12-15.
        stub_model("Pair", {}, "A" => { "lines" => [ 1 ] }, "B" => in_no_photo([ 2 ]))
        before = Imports::Steps::ProposeVariantValues.new(Imports::Context.new(
          prepared: prepared, product: prepared.supplier_product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil
        )).send(:shape, Imports::VariantProposal::VERSION_BEFORE_DESCRIPTION, scope: true, description: false)
        step(prepared).update_columns(input_fingerprint: Imports::Fingerprint.digest(before))
        expect(due(prepared)).to eq("variant_values")

        AiResult.delete_all
        prepare(prepared.reload)
        expect(editions(prepared)).to eq(%w[Regular Deluxe])
        expect(due(prepared)).to be_nil
      end

      def link(prepared, variants)
        shop = prepared.shop_product || prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{prepared.id}", origin: "created", linked_by: "owner@example.com")
        variants.each do |variant|
          shop.shop_variants.create!(
            prepared_variant: variant, shopify_variant_id: "gid://shopify/ProductVariant/#{variant.id}", inventory_item_id: "gid://shopify/InventoryItem/#{variant.id}",
            basis: "created", sku: variant.sku || "sku-#{variant.id}"
          )
        end
      end

      it "keeps a letter code read where the model, shown the photos and the description, names an edition for it" do
        stub_model("Pair", { "A" => { "edition" => "Deluxe" } })
        prepared = run(pair(description: "A: the deluxe statue with LED\nB: the regular statue"))

        expect(variant_requests.size).to eq(1)
        expect(editions(prepared)).to eq(%w[A B])
        expect(origins(prepared).map { |origin| origin["edition"] }).to eq(%w[supplier supplier])
      end

      it "names no description in the input of a product whose variants are all the shop's" do
        stub_model("Pair", {}, "B" => richer.merge("identified_by" => "unclear"))
        prepared = run(pair)
        link(prepared, prepared.variants)

        expect(Imports::ListingDescription.for(prepared.supplier_product)).to be_any
        expect(step_of(prepared).input).not_to have_key("description")
        expect(step_of(prepared).alternate_fingerprints.size).to eq(4)
      end

      it "does not ask a product in the shop again, also where a variant of it waits" do
        stub_model("Pair") { openai_http(openai_refusal) }
        prepared = run(pair)
        expect(review_codes(prepared)).to include("variant_values_missing")
        link(prepared, [ prepared.variants.first ])

        expect(step_of(prepared).input).to have_key("description")
        expect(step_of(prepared).alternate_fingerprints.size).to eq(4)
      end

      # A named version beside an unnamed one, in an option that is not
      # compared: since #101 a listing with versions that hold nothing is
      # asked once more whatever its description says.
      it "does not ask a waiting listing again whose description leaves no line" do
        stub_model("Pair")
        prepared = run(pair(description: parse_fnc_product("ruri").description, values: %w[Regular Tokomaki]))
        expect(review_codes(prepared)).to include("variant_values_missing")

        record_shape(prepared, 1)
        expect(due(prepared)).to be_nil
      end

      it "does not ask a listing again whose doubt a person accepted" do
        stub_model("Pair", { "Collector" => { "edition" => "Limited", "certainty" => "medium" }, "Fan" => { "edition" => "Naughty" } })
        prepared = run(listing(studio: "Some Studio", character: "Fan", description: "Collector: limited to 300 copies",
                               variants: [ [ "collector", { "Version" => "Collector" } ], [ "fan", { "Version" => "Fan" } ] ]))
        # Only the shapes of the rules before #101 and before #116 hold: the two older ones do not.
        expect(step_of(prepared).alternate_fingerprints.size).to eq(2)
        Imports::Decisions.new(prepared, by: "owner@example.com").finish_review
        expect(prepared.reload.open_review_reasons).to be_empty

        expect(step_of(prepared).alternate_fingerprints.size).to eq(4)
      end
    end
  end

  # A deploy over what the code of 08de326 recorded (review of #96): the
  # step's input in the shape of 2026-12-15, written out here as that code
  # built it, not rebuilt with the step's own method. Nothing becomes due
  # but the listings BF asks again.
  describe "a deploy over the records of 08de326" do
    let(:recorded_shop) do
      {
        "edition" => [ "A", "A+B", "B", "Bikini", "C", "Combo", "Combo (both)", "D", "Deluxe", "E", "Exclusive", "Exclusive A", "Limited", "Naughty", "No LED", "Regular", "Regular A", "Regular B", "With LED" ],
        "color" => [ "Beige", "Black", "Blue", "Combo (both)", "Dark red", "Gray", "Grey", "Light red", "Multicolor", "Pink", "Purple", "Red", "White" ],
        "scale" => [ "1:4", "1:6", "1:7", "POP", "S", "S minus", "S plus" ]
      }
    end

    # The description has lines the cut keeps: 08de326 read none, and the
    # earlier shapes name none (review of #96, M34).
    def pair(values, name, images: 2, description: "A: the statue on a simple stand\nB: with a scenic base and a backdrop")
      listing(studio: "Some Studio", character: "Pair", external_id: "old-#{name}", description: description, images: images,
              variants: values.each_with_index.map { |value, index| [ "v#{index}", { "Version" => value } ] })
    end

    # The input as 08de326 recorded it for a listing of two variants of one
    # option "Version", 1:6, both active and not in the shop, nothing
    # locked: the photos and "reviewed" only where that code read them.
    def recorded_08de326(prepared, values, photos:, reviewed:, shop: recorded_shop)
      {
        "variants" => values.each_with_index.map { |value, index| [ "v#{index}", [ [ "Version", value ] ] ] },
        "prepared" => values.each_index.map { |index| [ "v#{index}", "active", "1:6", false ] },
        "locked" => [],
        "rule" => "2026-12-15.1",
        "title" => "【PRE-ORDER】Some Studio 1:6 Pair",
        "shop" => shop,
        **(photos ? { "photos" => prepared.images.order(:position).map(&:sha256) } : {}),
        **(reviewed ? { "reviewed" => true } : {})
      }
    end

    def context_of(prepared) = Imports::Context.new(prepared: prepared.reload, product: prepared.supplier_product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil)

    # The product as 08de326 left it: its variants with these editions, the
    # step's record in the old shape, every other step's record taken on
    # that state.
    def as_08de326_left_it(prepared, values, editions, photos:, reviewed:, shop: recorded_shop)
      prepared.variants.order(:id).zip(editions).each do |variant, edition|
        origins = variant.field_origins.except("color", "edition").merge(edition ? { "edition" => "supplier" } : {})
        variant.update_columns(edition: edition, color: nil, field_origins: origins)
      end
      context = context_of(prepared)
      Imports::Pipeline::STEPS.each do |klass|
        record = prepared.steps.find_by(name: klass.step_name) or next
        fingerprint = klass.step_name == "variant_values" ? Imports::Fingerprint.digest(recorded_08de326(prepared, values, photos: photos, reviewed: reviewed, shop: shop)) : klass.new(context).fingerprint
        record.update_columns(input_fingerprint: fingerprint)
      end
      prepared.reload
    end

    def due(prepared) = Imports::Pipeline.new(prepared.reload, ai_blocker: nil).due_step

    # The digests the code of 08de326 recorded for these listings where no
    # photo enters the input: proof that the hash above is that code's.
    let(:digests_08de326) do
      {
        "a plain listing" => "f3f2f283bc9c9fe78685d1afdd1a7e2343cafa8192fac5c6a6cb6aa6d716f1c1",
        "an \"A: Regular\" / \"B: Deluxe\" listing" => "3f0a3e97d47f76d510ba2462b8cb58cfe61ebeb464b9aac3cf090ed86af1a303"
      }
    end

    # name => [ values, the editions 08de326 left, whether its input had
    # the photos and "reviewed", the editions after the step ran for
    # another reason ]
    {
      "a plain listing" => [ %w[Regular Deluxe], %w[Regular Deluxe], false, false, %w[Regular Deluxe] ],
      # 08de326 gave these the supplier's letters; a supplier's letter is
      # filler since (#96, BB), and what the variants hold stays.
      "an \"A: Regular\" / \"B: Deluxe\" listing" => [ [ "A: Regular", "B: Deluxe" ], %w[A B], false, true, %w[A B] ],
      "an \"A: Pink\" / \"B: Blue\" listing" => [ [ "A: Pink", "B: Blue" ], %w[A B], true, true, %w[A B] ],
      # Holding nothing, it gets the labels once the step runs; the deploy
      # does not make it due (the earlier shapes read as 08de326 read).
      "an \"A: Regular\" / \"B: Deluxe\" listing that holds no edition" => [ [ "A: Regular", "B: Deluxe" ], [ nil, nil ], false, true, %w[Regular Deluxe] ]
    }.each do |name, (values, editions, photos, reviewed, after)|
      it "makes nothing due for #{name}, and keeps what it holds when the step runs for another reason" do
        stub_model("Pair")
        prepared = as_08de326_left_it(run(pair(values, name)), values, editions, photos: photos, reviewed: reviewed)
        step = Imports::Steps::ProposeVariantValues.new(context_of(prepared))

        expect(step(prepared).input_fingerprint).to eq(digests_08de326.fetch(name)) if digests_08de326.key?(name)
        expect(step.fingerprint).not_to eq(step(prepared).input_fingerprint)
        expect(due(prepared)).to be_nil

        prepare(prepared.reload, force: %w[variant_values])
        expect(prepared.variants.reload.order(:id).map(&:edition)).to eq(after)
      end
    end

    # The real shop's colour "S-Black" reads like a supplier's letter: 08de326
    # compared "S-Black" / "Naughty" in all eight photos, and its record
    # holds (the earlier shapes keep that code's rule of options of versions).
    # It waits for a person; without a line of the description, BF does not
    # ask it again.
    it "makes nothing due for an option 08de326 took for versions by a value like a letter" do
      store_shop_values(editions: shop_editions, colours: [ *shop_colours, "S-Black" ], scales: shop_scales)
      shop = recorded_shop.merge("color" => [ "Beige", "Black", "Blue", "Combo (both)", "Dark red", "Gray", "Grey", "Light red", "Multicolor", "Pink", "Purple", "Red", "S-Black", "White" ])
      stub_model("Pair")
      values = %w[S-Black Naughty]
      prepared = as_08de326_left_it(run(pair(values, "sblack8", images: 8, description: nil)), values, [ nil, "Naughty" ], photos: true, reviewed: true, shop: shop)

      expect(prepared.images.count).to eq(8)
      expect(Imports::Steps::ProposeVariantValues.new(context_of(prepared)).fingerprint).not_to eq(step(prepared).input_fingerprint)
      expect(due(prepared)).to be_nil
    end
  end

  # The owner, 2026-12-21 (#101): the supplier's words first; where they
  # name no entry of the shop, the photos, in which the model may name any
  # entry of the shop's list or the versions' colours; letters last. Tables
  # A to D of the plan. A version a row says nothing of is
  # AiHelpers::PLAIN_VERSION, so the versions are of the same scope.
  describe "the order of a proposal (owner, 2026-12-21, #101)" do
    let(:richer) { { "base" => "scenic", "backdrop" => "yes", "exceeds" => [ 1 ] } }

    # A listing of its own character for each external_id, so that no SKU is
    # another listing's.
    def versions(values, readings: {}, shown: {}, description: nil, external_id: nil, **changes)
      character = [ "Pair", external_id ].compact.join(" ")
      stub_model(character, readings, shown)
      run(listing(studio: "Some Studio", character: character, external_id: external_id || "order", description: description,
                  variants: values.each_with_index.map { |value, index| [ "v#{index}", { "Version" => value } ] }, **changes))
    end

    def editions(prepared) = rows(prepared).map(&:first)
    def colours(prepared) = rows(prepared).map(&:second)
    def edition_origins(prepared) = origins(prepared).map { |origin| origin["edition"] }
    def proposed(prepared) = reason(prepared, "variant_values_proposed")&.dig("detail")
    def missing(prepared) = reason(prepared, "variant_values_missing")&.dig("detail")
    def draft_refusal(prepared) = Imports::Automation::DraftCheck.new(since: Date.new(2026, 12, 1)).refusal(prepared.reload, nil)&.code
    def due(prepared) = Imports::Pipeline.new(prepared.reload, ai_blocker: nil).due_step
    def names(edition, **facts) = { "edition" => edition }.merge(facts.transform_keys(&:to_s))
    def in_colour(colour, **facts) = { "colour_only" => "yes", "colour" => colour }.merge(facts.transform_keys(&:to_s))

    # No variant holds an edition, the step's gap is open, the product waits.
    def expect_nothing_written(prepared, message = nil)
      expect(editions(prepared).compact).to be_empty, message
      expect(prepared.state).not_to eq("ready"), message
    end

    describe "an entry of the shop's editions from the photos (table A)" do
      it "gives \"A\" / \"B\" the entries the photos name, the model's, and leaves the draft to a person while a model's variants wait" do
        prepared = versions(%w[A B], shown: { "A" => names("Naughty"), "B" => names("Bikini", photos: [ 1, 2 ]) })

        expect(rows(prepared)).to eq([ [ "Naughty", nil, "1:6", "some-studio-pair-naughty" ], [ "Bikini", nil, "1:6", "some-studio-pair-bikini" ] ])
        expect(origins(prepared)).to eq([ { "edition" => "model" } ] * 2)
        expect(proposed(prepared)).to eq("Version: \"A\" → edition Naughty, \"B\" → edition Bikini; the photos show the same contents (photos 1 / 1, 2).")
        expect(prepared.state).to eq("ready")
        expect(draft_refusal(prepared)).to eq("variant_values_from_model")
        with_env("IMPORT_AUTOMATION_MODEL_VARIANTS" => "true") { expect(draft_refusal(prepared)).not_to eq("variant_values_from_model") }
      end

      it "keeps them on a later run and asks nobody again" do
        prepared = versions(%w[A B], shown: { "A" => names("Naughty"), "B" => names("Bikini") })
        AiResult.delete_all
        requests = variant_requests.size
        prepare(prepared.reload, force: %w[variant_values])

        expect(variant_requests.size).to eq(requests)
        expect(editions(prepared)).to eq(%w[Naughty Bikini])
        expect(edition_origins(prepared)).to eq(%w[model model])
      end

      # [ the values, the model's reading of the words, what it says of the
      # versions, the editions, their origins, the reason ]
      {
        "names of the supplier's own" => [ %w[Tokomaki Sufolaki], {}, { "Tokomaki" => { edition: "Naughty" }, "Sufolaki" => { edition: "Bikini" } }, %w[Naughty Bikini], %w[model model] ],
        "No LED beside With LED, as the photos light them" => [
          %w[A B], {}, { "A" => { edition: "No LED" }, "B" => { edition: "With LED", lighting: "yes" } }, [ "No LED", "With LED" ], %w[model model]
        ],
        "an entry beside the supplier's own" => [ [ "Tokomaki", "Naughty ver." ], {}, { "Tokomaki" => { edition: "Bikini" } }, %w[Bikini Naughty], %w[model supplier] ],
        "the words before the photos" => [
          %w[Collector Fan], { "Collector" => { "edition" => "Limited" } }, { "Collector" => { edition: "Naughty" }, "Fan" => { edition: "Bikini" } }, %w[Limited Bikini], %w[model model]
        ],
        "three versions" => [ %w[A B C], {}, { "A" => { edition: "Naughty" }, "B" => { edition: "Bikini" }, "C" => { edition: "Limited" } }, %w[Naughty Bikini Limited], %w[model] * 3 ],
        "a set beside them" => [
          [ "A", "B", "A+B set" ], { "A+B set" => { "combines" => [ 1, 2 ] } }, { "A" => { edition: "Naughty" }, "B" => { edition: "Bikini" } }, %w[Naughty Bikini Combo], %w[model model derived]
        ]
      }.each do |name, (values, readings, shown, wanted, wanted_origins)|
        it "is used: #{name}" do
          prepared = versions(values, readings: readings, shown: shown.transform_values(&:stringify_keys))

          expect(editions(prepared)).to eq(wanted)
          expect(edition_origins(prepared)).to eq(wanted_origins)
          expect(review_codes(prepared)).to be_empty
          expect(prepared.state).to eq("ready")
        end
      end

      # Each of these ends with the supplier's letters, and the note says
      # what was not used.
      {
        "one version has no name" => [ { "A" => { edition: "Naughty" } }, "the photos name Naughty for \"A\" and nothing for \"B\": not used" ],
        "both have the same" => [ { "A" => { edition: "Naughty" }, "B" => { edition: "Naughty" } }, "not used (two versions would have the same)" ],
        "the names say a scope" => [ { "A" => { edition: "Regular" }, "B" => { edition: "Deluxe" } }, "the photos name Regular for \"A\" and Deluxe for \"B\": not used" ],
        "the name is the shop's Ex" => [ { "A" => { edition: "Ex" }, "B" => { edition: "Bikini" } }, "the photos name Ex for \"A\" and Bikini for \"B\": not used" ],
        "the names are a letter and an entry that joins others" => [ { "A" => { edition: "C" }, "B" => { edition: "A+B" } }, "not used" ],
        "a name is no entry" => [ { "A" => { edition: "Sparkly" }, "B" => { edition: "Bikini" } }, "the photos name Sparkly for \"A\" and Bikini for \"B\": not used" ],
        "With LED is not lit" => [ { "A" => { edition: "No LED" }, "B" => { edition: "With LED" } }, "not used (the lighting the photos show says otherwise)" ],
        "the model contradicts itself" => [
          { "A" => { edition: "Naughty", colour_only: "yes", colour: "Red" }, "B" => { edition: "Bikini", colour_only: "yes", colour: "Blue" } },
          "the colours Red (\"A\"), Blue (\"B\") were not used: the model also names editions"
        ]
      }.each do |name, (shown, note)|
        it "is not used where #{name}: the versions keep the supplier's letters" do
          prepared = versions(%w[A B], shown: shown.transform_values(&:stringify_keys))

          expect(rows(prepared).map { |row| row.first(2) }).to eq([ [ "A", nil ], [ "B", nil ] ])
          expect(edition_origins(prepared)).to eq(%w[supplier supplier])
          expect(proposed(prepared)).to include(note)
          expect(proposed(prepared)).not_to include("create it in Shopify")
          expect(review_codes(prepared)).to be_empty
        end
      end

      it "is not used for a version told by the description alone: no photo shows it" do
        prepared = versions(%w[A B], description: "A: the statue\nB: the statue in a swimsuit",
                            shown: { "A" => names("Naughty"), "B" => names("Bikini", photos: [], identified_by: "unclear", lines: [ 2 ]) })

        expect(editions(prepared)).to eq(%w[A B])
        expect(proposed(prepared)).to include("not used (a version is in no photo, or not known there)")
        expect(review_codes(prepared)).to be_empty
      end

      it "gives way to Regular and Deluxe where the versions are of increasing scope" do
        prepared = versions(%w[A B], shown: { "A" => names("Naughty"), "B" => names("Bikini").merge(richer) })

        expect(editions(prepared)).to eq(%w[Regular Deluxe])
        expect(proposed(prepared)).to end_with("versions of increasing scope; Naughty, Bikini were not used.")
      end

      # GB: an entry of the supplier's beside a value nothing names.
      it "is not the entry the supplier's words gave another version: the unnamed one waits for a person" do
        prepared = versions([ "Tokomaki", "Naughty ver." ], shown: { "Tokomaki" => names("Naughty") })

        expect(editions(prepared)).to eq([ nil, "Naughty" ])
        expect(missing(prepared)).to include("\"Naughty ver.\" names an edition of the shop, \"Tokomaki\" does not")
        expect(prepared.state).to eq("review")
      end
    end

    describe "colours from the photos (table B)" do
      it "makes \"A\" / \"B\" the regular edition in two colours, the model's, without a doubt" do
        prepared = versions(%w[A B], shown: { "A" => in_colour("Red"), "B" => in_colour("Blue", photos: [ 2 ]) })

        expect(rows(prepared)).to eq([ [ "Regular", "Red", "1:6", "some-studio-pair-red" ], [ "Regular", "Blue", "1:6", "some-studio-pair-blue" ] ])
        expect(origins(prepared)).to eq([ { "edition" => "derived", "color" => "model" } ] * 2)
        expect(proposed(prepared)).to eq("Version: \"A\" → colour Red, \"B\" → colour Blue; the photos show the same contents in different colours (photos 1 / 2).")
        expect(prepared.state).to eq("ready")
        expect(draft_refusal(prepared)).to eq("variant_values_from_model")
      end

      it "does so for the supplier's own names, and where the words were read with the same colours" do
        prepared = versions(%w[Tokomaki Sufolaki], readings: { "Tokomaki" => { "colour" => "Red" }, "Sufolaki" => { "colour" => "Blue" } },
                                                   shown: { "Tokomaki" => in_colour("Red"), "Sufolaki" => in_colour("Blue") })

        expect(rows(prepared).map { |row| row.first(2) }).to eq([ %w[Regular Red], %w[Regular Blue] ])
        expect(edition_origins(prepared)).to eq(%w[derived derived])
        expect(review_codes(prepared)).to be_empty
      end

      it "gives a set beside them Combo and Combo (both)" do
        prepared = versions([ "A", "B", "A+B set" ], readings: { "A+B set" => { "combines" => [ 1, 2 ] } }, shown: { "A" => in_colour("Red"), "B" => in_colour("Blue") })

        expect(rows(prepared).map { |row| row.first(2) }).to eq([ %w[Regular Red], %w[Regular Blue], [ "Combo", "Combo (both)" ] ])
        expect(review_codes(prepared)).to be_empty
      end

      {
        "one version differs in more than a colour" => { "A" => { colour_only: "yes", colour: "Red" }, "B" => { colour_only: "no", colour: "Blue" } },
        "both have the same" => { "A" => { colour_only: "yes", colour: "Red" }, "B" => { colour_only: "yes", colour: "Red" } },
        "one is no colour of the shop" => { "A" => { colour_only: "yes", colour: "Teal" }, "B" => { colour_only: "yes", colour: "Blue" } },
        "one version is lit" => { "A" => { colour_only: "yes", colour: "Red" }, "B" => { colour_only: "yes", colour: "Blue", lighting: "yes" } }
      }.each do |name, shown|
        it "are not used where #{name}: the versions keep the supplier's letters, without a colour" do
          prepared = versions(%w[A B], shown: shown.transform_values(&:stringify_keys))

          expect(rows(prepared).map { |row| row.first(2) }).to eq([ [ "A", nil ], [ "B", nil ] ])
          expect(edition_origins(prepared)).to eq(%w[supplier supplier])
          expect(proposed(prepared)).to match(/the colours \w+ \("A"\), \w+ \("B"\) were not used: /)
          expect(review_codes(prepared)).to be_empty
        end
      end

      it "are not used where the words were read with other colours" do
        prepared = versions(%w[A B], readings: { "A" => { "colour" => "Red" }, "B" => { "colour" => "Blue" } }, shown: { "A" => in_colour("Blue"), "B" => in_colour("Red") })

        expect(rows(prepared).map { |row| row.first(2) }).to eq([ [ "A", nil ], [ "B", nil ] ])
        expect(review_codes(prepared)).to be_empty
      end

      it "are not asked for where the listing writes them: the description's colours stand as before" do
        prepared = versions(%w[A B], description: "A: Red dress\nB: Blue dress", readings: { "A" => { "colour" => "Red" }, "B" => { "colour" => "Blue" } })

        expect(rows(prepared).map { |row| row.first(2) }).to eq([ %w[Regular Red], %w[Regular Blue] ])
        expect(review_codes(prepared)).to be_empty
      end

      it "take the bare letter away also where one value writes its colour itself and the description the other's" do
        prepared = versions([ "A", "Blue dress" ], description: "A: Red dress", readings: { "A" => { "colour" => "Red" }, "Blue dress" => { "colour" => "Blue" } })

        expect(rows(prepared).map { |row| row.first(2) }).to eq([ %w[Regular Red], %w[Regular Blue] ])
        expect(review_codes(prepared)).to be_empty
      end

      # A set's Combo, and a person's edition for one version, keep the
      # option from being compared again: what the versions hold stays.
      it "stay on a later run, also beside a set or a version a person named, and no bare letter comes back" do
        red_and_blue = { "A" => in_colour("Red"), "B" => in_colour("Blue") }
        with_set = versions([ "A", "B", "A+B set" ], readings: { "A+B set" => { "combines" => [ 1, 2 ] } }, shown: red_and_blue, external_id: "set")
        held = rows(with_set)
        # A run the model refused in between changes nothing of it.
        AiResult.delete_all
        stub_model("Pair set") { openai_http(openai_refusal) }
        prepare(with_set.reload, force: %w[variant_values])
        expect(rows(with_set).first(2)).to eq(held.first(2))
        AiResult.delete_all
        stub_model("Pair set", { "A+B set" => { "combines" => [ 1, 2 ] } })
        prepare(with_set.reload, force: %w[variant_values])
        expect(rows(with_set)).to eq(held)
        expect(with_set.reload.state).to eq("ready")

        by_person = versions(%w[A B], shown: red_and_blue, external_id: "person")
        Imports::Decisions.new(by_person, by: "owner@example.com").correct_variant(by_person.variants.order(:id).first, "edition" => "Limited")
        prepare(by_person.reload, force: %w[variant_values])
        expect(rows(by_person).map { |row| row.first(2) }).to eq([ %w[Limited Red], %w[Regular Blue] ])
      end

      # What is held stays, with its origin and its doubt (#101): silence
      # confirms nothing, and nothing turns into letters.
      def with_doubt(prepared, text = "The colour Red is not written.")
        step(prepared).update_columns(result: { "review" => [ { "code" => "variant_values_unconfirmed", "detail" => text } ] })
        Imports::State.refresh!(prepared.reload)
      end

      def later(prepared, readings = {}, shown = {}, **options, &block)
        AiResult.delete_all
        stub_model(prepared.supplier_product.character, readings, shown, &block)
        prepare(prepared.reload, force: %w[variant_values], **options)
        prepared.reload
      end

      def add_version(prepared, value, position: 5)
        create(:product_variant, product: prepared.supplier_product, variant_key: "added", name: value, options: { "Version" => value }, full_price: BigDecimal("300"), position: position)
        Imports::Intake.call(prepared.supplier_product.reload)
      end

      def held(prepared) = rows(prepared).map { |row| row.first(2) }
      def unconfirmed(prepared) = reason(prepared, "variant_values_unconfirmed")&.dig("detail")
      def person(prepared) = Imports::Decisions.new(prepared.reload, by: "owner@example.com")

      let(:red_and_blue) { { "A" => in_colour("Red"), "B" => in_colour("Blue") } }

      it "stay with their doubt where a later run asks nobody or gets no colour, beside a set as well" do
        prepared = with_doubt(versions([ "A", "B", "A+B set" ], readings: { "A+B set" => { "combines" => [ 1, 2 ] } }, shown: red_and_blue))
        later(prepared, { "A+B set" => { "combines" => [ 1, 2 ] } })

        expect(held(prepared)).to eq([ %w[Regular Red], %w[Regular Blue], [ "Combo", "Combo (both)" ] ])
        expect(origins(prepared).first(2)).to eq([ { "edition" => "derived", "color" => "model" } ] * 2)
        expect(unconfirmed(prepared)).to include("The colour Red of \"A\" was in doubt, and this run did not confirm it.", "\"A\" → edition Regular, colour Red")
        expect(prepared.state).to eq("review")
      end

      # The first of the two defects older than #101: A / Red, B / Blue with
      # the doubt became A / B and ready.
      it "stay beside letters a variant holds, which stay too, asked again or not" do
        { "asked" => %w[Tokomaki Sufolaki], "not asked" => %w[A B] }.each do |name, values|
          prepared = versions(values, external_id: name)
          prepared.variants.order(:id).zip(%w[Red Blue]).each { |variant, colour| variant.tap { |row| row.prepare("model", color: colour) }.save! }
          with_doubt(prepared)
          requests = variant_requests.size
          later(prepared)

          expect(variant_requests.size - requests).to eq(name == "asked" ? 1 : 0), name
          expect(held(prepared)).to eq([ %w[A Red], %w[B Blue] ]), name
          expect(unconfirmed(prepared)).to include("The colour Blue of", "Proposed: Version: \"#{values.first}\" → edition A, colour Red"), name
          expect(prepared.state).to eq("review"), name
        end
      end

      it "stay without a doubt once a person accepted it, and are held back from the scheduled run as the model's" do
        prepared = with_doubt(versions(%w[Tokomaki Sufolaki], shown: { "Tokomaki" => in_colour("Red"), "Sufolaki" => in_colour("Blue") }))
        person(prepared).finish_review
        later(prepared)

        expect(held(prepared)).to eq([ %w[Regular Red], %w[Regular Blue] ])
        expect(origins(prepared)).to eq([ { "edition" => "derived", "color" => "model" } ] * 2)
        expect(review_codes(prepared)).to be_empty
        expect(prepared.state).to eq("ready")
        expect(draft_refusal(prepared)).to eq("variant_values_from_model")

        # The same colours again, not written in the listing: nothing new.
        later(prepared, { "Tokomaki" => { "colour" => "Red", "certainty" => "medium" }, "Sufolaki" => { "colour" => "Blue" } })
        expect(review_codes(prepared)).to be_empty
      end

      it "are confirmed by a run that finds them written, and give way only to colours that are written" do
        confirmed = with_doubt(versions(%w[Tokomaki Sufolaki], shown: { "Tokomaki" => in_colour("Red"), "Sufolaki" => in_colour("Blue") }, external_id: "confirmed"))
        confirmed.supplier_product.variants.order(:position).zip([ "Tokomaki red", "Sufolaki blue" ]).each { |variant, text| variant.update!(options: { "Version" => text }) }
        later(confirmed, { "Tokomaki red" => { "colour" => "Red" }, "Sufolaki blue" => { "colour" => "Blue" } })
        expect(held(confirmed)).to eq([ %w[Regular Red], %w[Regular Blue] ])
        expect(review_codes(confirmed)).to be_empty

        unwritten = versions(%w[Tokomaki Sufolaki], shown: { "Tokomaki" => in_colour("Red"), "Sufolaki" => in_colour("Blue") }, external_id: "unwritten")
        later(unwritten, { "Tokomaki" => { "colour" => "Black" }, "Sufolaki" => { "colour" => "White" } })
        expect(held(unwritten)).to eq([ %w[Regular Red], %w[Regular Blue] ])
        expect(review_codes(unwritten)).to be_empty

        unwritten.supplier_product.variants.order(:position).zip([ "Black dress", "White dress" ]).each { |variant, text| variant.update!(options: { "Version" => text }) }
        later(unwritten, { "Black dress" => { "colour" => "Black" }, "White dress" => { "colour" => "White" } })
        expect(held(unwritten)).to eq([ %w[Regular Black], %w[Regular White] ])
      end

      it "stay where the option is not one of versions, and an edition the model named there too" do
        values = %w[One Two Three Four]
        coloured = versions(values, readings: values.zip(%w[Red Blue Black White]).to_h { |value, colour| [ value, { "colour" => colour } ] }, external_id: "coloured")
        expect(review_codes(coloured)).to eq(%w[variant_values_unconfirmed])
        later(coloured)
        expect(held(coloured)).to eq([ %w[Regular Red], %w[Regular Blue], %w[Regular Black], %w[Regular White] ])
        expect(coloured.state).to eq("review")

        named = versions(values, readings: values.zip(%w[Naughty Bikini Limited Deluxe]).to_h { |value, edition| [ value, { "edition" => edition } ] }, external_id: "named")
        expect(named.state).to eq("ready")
        later(named)
        expect(editions(named)).to eq(%w[Naughty Bikini Limited Deluxe])
        expect(edition_origins(named)).to eq(%w[model] * 4)
        expect(named.state).to eq("ready")
      end

      it "keep the doubt through a run that is blocked, fails or ends with a gap" do
        { "blocked" => { model: false }, "failed" => {} }.each do |name, options|
          prepared = with_doubt(versions(%w[Tokomaki Sufolaki], shown: { "Tokomaki" => in_colour("Red"), "Sufolaki" => in_colour("Blue") }, external_id: name))
          later(prepared, **options) { openai_http(openai_error, status: 500) }
          expect(step(prepared).status).to eq(name)
          expect(prepared.state).not_to eq("ready"), name

          later(prepared)
          expect(held(prepared)).to eq([ %w[Regular Red], %w[Regular Blue] ]), name
          expect(unconfirmed(prepared)).to include("The colour Red of \"Tokomaki\" was in doubt"), name
        end

        prepared = with_doubt(versions(%w[Tokomaki Sufolaki], shown: { "Tokomaki" => in_colour("Red"), "Sufolaki" => in_colour("Blue") }, external_id: "gap"))
        later(prepared) { openai_http(openai_refusal) }
        expect(review_codes(prepared)).to include("variant_values_missing")
        expect(held(prepared)).to eq([ %w[Regular Red], %w[Regular Blue] ])
        later(prepared)
        expect(review_codes(prepared)).to eq(%w[variant_values_unconfirmed])
      end

      it "leave a doubt about a value a person corrected behind" do
        prepared = with_doubt(versions(%w[Tokomaki Sufolaki], shown: { "Tokomaki" => in_colour("Red"), "Sufolaki" => in_colour("Blue") }))
        person(prepared).correct_variant(prepared.variants.order(:id).first, "color" => "Dark red")
        prepare(prepared.reload)

        expect(held(prepared)).to eq([ [ "Regular", "Dark red" ], %w[Regular Blue] ])
        expect(unconfirmed(prepared)).to include("The colour Blue of \"Sufolaki\"")
        expect(unconfirmed(prepared)).not_to include("of \"Tokomaki\" was in doubt")
      end

      # S1 of the review: nothing in doubt, held back as the model's; then
      # the shop gets another entry, and the photos are read less surely.
      it "stay where the shop's entries change and the next answer is unsure" do
        prepared = versions(%w[A B], shown: red_and_blue)
        store_shop_values(editions: [ *shop_editions, "Hooded" ], colours: shop_colours, scales: shop_scales)
        AiResult.delete_all
        stub_model("Pair", {}, "A" => in_colour("Red"), "B" => in_colour("Blue", certainty: "medium"))

        expect(prepare(prepared.reload).ran).to include("variant_values")
        expect(held(prepared)).to eq([ %w[Regular Red], %w[Regular Blue] ])
        expect(draft_refusal(prepared)).to eq("variant_values_from_model")
      end

      # The second of the two older defects: A, B, Combo and C, ready.
      it "stay where the supplier adds a version, and only the new one waits, until a person settles it" do
        prepared = versions([ "A", "B", "A+B set" ], description: "A: Red dress\nB: Blue dress",
                            readings: { "A" => { "colour" => "Red" }, "B" => { "colour" => "Blue" }, "A+B set" => { "combines" => [ 1, 2 ] } })
        kept = [ %w[Regular Red], %w[Regular Blue], [ "Combo", "Combo (both)" ] ]
        expect(held(prepared)).to eq(kept)

        add_version(prepared, "C")
        [ { "A+B set" => { "combines" => [ 1, 2 ] } }, {} ].each do |readings|
          later(prepared, readings)
          expect(held(prepared)).to eq([ *kept, [ nil, nil ] ])
          expect(missing(prepared)).to include("the other versions are told apart by their colours, and \"C\" has none of its own: a person sets the edition and the colour")
          expect(prepared.state).to eq("review")
        end

        # What a person set is asked for no more: the colour is what is left.
        person(prepared).correct_variant(prepared.variants.find_by(variant_key: "added"), "edition" => "Limited")
        prepare(prepared.reload)
        expect(missing(prepared)).to eq("\"C\" has no colour, which other variants have.")

        person(prepared).correct_variant(prepared.variants.find_by(variant_key: "added"), "color" => "Black")
        prepare(prepared.reload)
        expect(held(prepared)).to eq([ *kept, %w[Limited Black] ])
        expect(prepared.reload.state).to eq("ready")
      end

      it "are joined by an added version's own colour, and not by one another version has" do
        own = versions(%w[A B], shown: red_and_blue, external_id: "own")
        add_version(own, "Black dress")
        later(own, { "Black dress" => { "colour" => "Black" } })
        expect(held(own)).to eq([ %w[Regular Red], %w[Regular Blue], %w[Regular Black] ])
        expect(own.state).to eq("ready")

        same = versions(%w[A B], shown: red_and_blue, external_id: "same")
        add_version(same, "Red dress")
        later(same, { "Red dress" => { "colour" => "Red" } })
        expect(held(same).first(2)).to eq([ %w[Regular Red], %w[Regular Blue] ])
        expect(editions(same).last).to be_nil
        expect(same.state).to eq("review")
      end

      it "stay with held letters beside an added version that has no colour" do
        prepared = versions(%w[Tokomaki Sufolaki])
        prepared.variants.order(:id).zip(%w[Red Blue]).each { |variant, colour| variant.tap { |row| row.prepare("model", color: colour) }.save! }
        add_version(prepared, "Nanami")
        later(prepared)

        expect(held(prepared)).to eq([ %w[A Red], %w[B Blue], [ nil, nil ] ])
        expect(prepared.state).to eq("review")
      end

      it "stay beside the editions the supplier words in the description later: the words come first" do
        prepared = versions(%w[A B], shown: red_and_blue)
        prepared.supplier_product.update!(description: "A: Regular version\nB: Deluxe version")
        later(prepared)

        expect(held(prepared)).to eq([ %w[Regular Red], %w[Deluxe Blue] ])
        expect(edition_origins(prepared)).to eq(%w[supplier supplier])
      end

      # Two options: the colours are those of the option that divides the
      # variants by colour, and the other is compared as ever.
      it "count as an option's own only where they are" do
        {
          "every pair" => [ %w[A red], %w[A blue], %w[B red], %w[B blue] ], "three of them" => [ %w[A red], %w[A blue], %w[B blue] ], "one dress a version" => [ %w[A red], %w[B blue] ]
        }.each do |name, pairs|
          character = "Cross #{name}"
          stub_model(character, { "red silk" => { "colour" => "Red" }, "blue silk" => { "colour" => "Blue" } })
          variants = pairs.map { |version, dress| [ "#{version}-#{dress}", { "Version" => version, "Dress" => "#{dress} silk" } ] }
          prepared = run(listing(studio: "Some Studio", character: character, external_id: name, variants: variants))
          expect(colours(prepared)).to eq(pairs.map { |_version, dress| dress.capitalize }), name
          prepared.variants.each { |variant| variant.tap { |row| row.prepare("derived", edition: nil) }.save! }
          proposal = Imports::VariantProposal.new(values: Imports::ShopValues.new, listed: prepared.supplier_product.variants.to_a, prepared: prepared.variants.reload.to_a)

          # Where both divide the variants alike, the colour is neither's.
          expect(proposal.pending_options.map(&:name)).to eq(name == "one dress a version" ? %w[Dress Version] : %w[Version]), name
        end
      end

      it "stay also where two options divide the variants alike: the listing waits" do
        silk = { "red silk" => { "colour" => "Red" }, "blue silk" => { "colour" => "Blue" } }
        stub_model("Pair", silk)
        variants = [ [ "a", { "Version" => "A", "Dress" => "red silk" } ], [ "b", { "Version" => "B", "Dress" => "blue silk" } ] ]
        prepared = run(listing(studio: "Some Studio", character: "Pair", variants: variants))
        expect(held(prepared)).to eq([ %w[A Red], %w[B Blue] ])
        later(prepared)

        expect(colours(prepared)).to eq(%w[Red Blue])
        expect(missing(prepared)).to include("Version and Dress each give an edition").or include("Dress and Version each give an edition")
      end

      # The second review of #101: a doubt is about variants, and the step's
      # own record says which, whatever happened to the step meanwhile.
      describe "an open doubt" do
        let(:red_and_blue) { { "Tokomaki" => in_colour("Red"), "Sufolaki" => in_colour("Blue") } }

        def pair(id) = versions(%w[Tokomaki Sufolaki], shown: red_and_blue, external_id: id)
        def again(prepared, **options) = later(prepared, **options, force: [])
        def supplied(prepared, key) = prepared.supplier_product.variants.find_by(variant_key: key)

        def expect_doubt(prepared, *names)
          expect(held(prepared)).to eq([ %w[Regular Red], %w[Regular Blue] ])
          expect(prepared.state).to eq("review")
          expect(unconfirmed(prepared).scan(/of "(\w+)" was in doubt/).flatten).to match_array(names)
        end

        it "outlives an exclusion that is lifted, by the listing or by its prices" do
          {
            "delisted" => [ ->(product) { product.update!(delisted_at: Time.current) }, ->(product) { product.update!(delisted_at: nil) } ],
            "below the minimum" => [ 40, 300 ].map { |price| ->(product) { product.variants.each { |variant| variant.update!(full_price: BigDecimal(price)) } } }
          }.each do |name, (out, back)|
            prepared = with_doubt(pair(name))
            out.call(prepared.supplier_product)
            again(prepared)
            expect([ prepared.state, step(prepared).status ]).to eq(%w[excluded skipped]), name

            back.call(prepared.supplier_product.reload)
            again(prepared)
            expect_doubt(prepared, "Tokomaki", "Sufolaki")
          end
        end

        it "outlives a failure of the step before, which keeps this one waiting" do
          prepared = with_doubt(pair("waits"))
          allow_any_instance_of(Imports::Steps::ReadVariants).to receive(:call).and_raise(ActiveRecord::QueryCanceled, "statement timeout")
          later(prepared, force: %w[variants])
          expect(step(prepared).blocked_reason).to eq("waiting_for_variants")
          expect(prepared.review_reasons).to be_empty

          allow_any_instance_of(Imports::Steps::ReadVariants).to receive(:call).and_call_original
          later(prepared)
          expect_doubt(prepared, "Tokomaki", "Sufolaki")
        end

        it "stays accepted through all of that" do
          prepared = with_doubt(pair("accepted"))
          person(prepared).finish_review
          prepared.supplier_product.update!(delisted_at: Time.current)
          again(prepared)
          expect(step(prepared).result).to eq({})
          prepared.supplier_product.update!(delisted_at: nil)
          again(prepared)
          expect(prepared.state).to eq("ready")

          later(prepared, model: false)
          expect(step(prepared).status).to eq("blocked")
          later(prepared)
          expect(review_codes(prepared)).to be_empty
          expect(prepared.state).to eq("ready")
        end

        it "about a variant that is left out for its price is not named, and is raised when it returns, that of the others being accepted" do
          prepared = with_doubt(pair("left out"))
          supplied(prepared, "v0").update!(full_price: BigDecimal("40"))
          again(prepared)
          expect_doubt(prepared, "Sufolaki")

          person(prepared).finish_review
          later(prepared)
          expect(prepared.state).to eq("ready")

          supplied(prepared, "v0").update!(full_price: BigDecimal("300"))
          again(prepared)
          expect_doubt(prepared, "Tokomaki")
          person(prepared).finish_review
          later(prepared)
          expect(prepared.state).to eq("ready")
        end

        it "about a variant the supplier withdrew is raised when it returns, unless a person set the value meanwhile" do
          { "returns" => "review", "set by a person" => "ready" }.each do |name, state|
            prepared = with_doubt(pair(name))
            supplied(prepared, "v0").destroy!
            Imports::Intake.call(prepared.supplier_product.reload)
            again(prepared)
            expect(unconfirmed(prepared)).to include("The colour Blue of \"Sufolaki\""), name
            expect(unconfirmed(prepared)).not_to include("Tokomaki"), name
            person(prepared).finish_review
            person(prepared).correct_variant(prepared.variants.find_by(variant_key: "v0"), "color" => "Dark red") if state == "ready"
            later(prepared)

            create(:product_variant, product: prepared.supplier_product, variant_key: "v0", name: "Tokomaki", options: { "Version" => "Tokomaki" }, full_price: BigDecimal("300"), position: 0)
            Imports::Intake.call(prepared.supplier_product.reload)
            again(prepared)
            expect(prepared.state).to eq(state), name
            expect_doubt(prepared, "Tokomaki") if state == "review"
          end
        end

        it "about one version leaves another alone that was never in doubt" do
          prepared = versions(%w[Tokomaki Sufolaki], readings: { "Tokomaki" => { "edition" => "Naughty", "certainty" => "medium" }, "Sufolaki" => { "edition" => "Bikini" } }, external_id: "one")
          expect(prepared.state).to eq("review")
          later(prepared)

          expect(held(prepared)).to eq([ [ "Naughty", nil ], [ "Bikini", nil ] ])
          expect(unconfirmed(prepared)).to include("The edition Naughty of \"Tokomaki\" was in doubt")
          expect(unconfirmed(prepared)).not_to include("The edition Bikini")
        end

        it "stays open where the answer says the same again, no surer than before, and is settled by a sure one" do
          unsure = { "Tokomaki" => { "edition" => "Naughty", "certainty" => "medium" }, "Sufolaki" => { "edition" => "Bikini" } }
          prepared = versions(%w[Tokomaki Sufolaki], readings: unsure, external_id: "unsure")
          later(prepared, unsure)
          expect(unconfirmed(prepared)).to include("The model was not sure of \"Tokomaki\" (Version) (medium).")
          expect(prepared.state).to eq("review")
          later(prepared, unsure.transform_values { |reading| reading.except("certainty") })
          expect(prepared.state).to eq("ready")

          richer_one = { "Sufolaki" => { "base" => "scenic", "backdrop" => "yes", "exceeds" => [ 1 ] } }
          tiers = with_doubt(versions(%w[Tokomaki Sufolaki], shown: richer_one, external_id: "tiers"))
          later(tiers, { "Tokomaki" => { "edition" => "Regular" }, "Sufolaki" => { "edition" => "Deluxe" } })
          expect(editions(tiers)).to eq(%w[Regular Deluxe])
          expect(tiers.state).to eq("ready")

          values = %w[One Two Three Four]
          colours = values.zip(%w[Red Blue Black White]).to_h { |value, colour| [ value, { "colour" => colour } ] }
          unwritten = versions(values, readings: colours, external_id: "unwritten")
          first = unconfirmed(unwritten)&.split(" Proposed: ")&.first
          later(unwritten, colours)
          expect(first).to be_present
          expect(unconfirmed(unwritten)).to start_with(first)
        end
      end

      # What a person set is theirs, and never shown as the model's.
      describe "a person's colour" do
        let(:tokomaki_and_sufolaki) { { "Tokomaki" => in_colour("Red"), "Sufolaki" => in_colour("Blue") } }

        def set(prepared, key, colour) = person(prepared).correct_variant(prepared.variants.find_by(variant_key: key), "color" => colour)
        def release(prepared, key) = person(prepared).unlock("color", variant: prepared.variants.find_by(variant_key: key))
        def in_scales(id)
          stub_model("Pair #{id}", {}, tokomaki_and_sufolaki)
          variants = %w[Tokomaki Sufolaki].product(%w[1:6 1:4]).map { |value, scale| [ "#{value} #{scale}", { "Version" => value, "figure scale" => scale } ] }
          run(listing(studio: "Some Studio", character: "Pair #{id}", external_id: id, scale: "1:6/1:4", variants: variants))
        end

        it "goes back to the automatic preparation once unlocked: the version waits beside one that holds its colour" do
          prepared = versions(%w[Tokomaki Sufolaki], shown: tokomaki_and_sufolaki)
          set(prepared, "v0", "Dark red")
          later(prepared, force: [])
          expect(prepared.state).to eq("ready")
          release(prepared, "v0")
          later(prepared, {}, tokomaki_and_sufolaki, force: [])

          expect(held(prepared)).to eq([ [ "Regular", nil ], %w[Regular Blue] ])
          expect(missing(prepared)).to eq("\"Tokomaki\" has no colour, which other variants have.")
        end

        it "set for both versions leaves no room for letters, and unlocked for both has the photos compared again" do
          prepared = versions(%w[Tokomaki Sufolaki], shown: tokomaki_and_sufolaki)
          set(prepared, "v0", "Dark red")
          set(prepared, "v1", "Purple")
          later(prepared, force: [])
          expect(held(prepared)).to eq([ [ "Regular", "Dark red" ], %w[Regular Purple] ])
          expect(origins(prepared)).to eq([ { "edition" => "derived", "color" => "manual" } ] * 2)

          release(prepared, "v0")
          release(prepared, "v1")
          later(prepared, {}, tokomaki_and_sufolaki, force: [])
          expect(held(prepared)).to eq([ %w[Regular Red], %w[Regular Blue] ])
          expect(origins(prepared).map { |origin| origin["color"] }).to eq(%w[model model])
        end

        it "set for both versions of a listing that waits makes them the regular edition, not letters" do
          stub_model("Pair refused") { openai_http(openai_refusal) }
          prepared = run(listing(studio: "Some Studio", character: "Pair refused", external_id: "refused", variants: %w[A B].map { |value| [ value, { "Version" => value } ] }))
          expect(prepared.state).to eq("review")
          set(prepared, "A", "Red")
          set(prepared, "B", "Blue")
          later(prepared, force: [])

          expect(held(prepared)).to eq([ %w[Regular Red], %w[Regular Blue] ])
          expect(prepared.state).to eq("ready")
        end

        it "is not given to a scale added later, which waits, as it does for a person's edition" do
          { "color" => [ "Dark red", tokomaki_and_sufolaki ], "edition" => [ "Limited", { "Tokomaki" => names("Naughty"), "Sufolaki" => names("Bikini") } ] }.each do |field, (value, shown)|
            prepared = versions(%w[Tokomaki Sufolaki], shown: shown, external_id: field)
            person(prepared).correct_variant(prepared.variants.first, field => value)
            create(:product_variant, product: prepared.supplier_product, variant_key: "added", name: "Tokomaki 1:4", options: { "Version" => "Tokomaki", "figure scale" => "1:4" },
                                     full_price: BigDecimal("300"), position: 5)
            Imports::Intake.call(prepared.supplier_product.reload)
            later(prepared, force: [])

            added = prepared.variants.find_by(variant_key: "added")
            expect([ added[field], added.origin_of(field) ]).to eq([ nil, nil ]), field
            expect(prepared.variants.first.origin_of(field)).to eq("manual"), field
            expect(prepared.state).to eq("review"), field
          end
        end

        it "set for one scale of a version contradicts nothing: the others keep theirs, and no letter comes" do
          prepared = in_scales("one scale")
          set(prepared, "Tokomaki 1:6", "Dark red")
          requests = variant_requests.size
          later(prepared, {}, {}, force: [])

          expect(held(prepared)).to eq([ [ "Regular", "Dark red" ], %w[Regular Red], %w[Regular Blue], %w[Regular Blue] ])
          expect(variant_options_compared(variant_requests.last)).to be_empty if variant_requests.size > requests
          expect(prepared.state).to eq("ready")
        end

        it "is what ends a doubt about two colours the variants of one version hold, or accepting them" do
          %w[corrected accepted].each do |name|
            prepared = in_scales(name)
            prepared.variants.find_by(variant_key: "Tokomaki 1:4").tap { |variant| variant.prepare("model", color: "Black") }.save!
            later(prepared)
            expect(colours(prepared)).to eq(%w[Red Black Blue Blue]), name
            expect(editions(prepared).uniq).to eq(%w[Regular]), name
            expect(unconfirmed(prepared)).to include("The variants with \"Tokomaki\" (Version) hold different colours: Red and Black."), name
            expect(prepared.state).to eq("review"), name

            name == "accepted" ? person(prepared).finish_review : set(prepared, "Tokomaki 1:4", "Dark red")
            later(prepared)
            expect(prepared.state).to eq("ready"), name
          end
        end

        it "is not asked for variants the shop has, whatever colours they hold" do
          prepared = in_scales("in the shop")
          prepared.variants.find_by(variant_key: "Tokomaki 1:4").tap { |variant| variant.prepare("model", color: "Black") }.save!
          shop = prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7003", origin: "created", linked_by: "owner@example.com")
          prepared.variants.reload.each do |variant|
            shop.shop_variants.create!(prepared_variant: variant, shopify_variant_id: "gid://shopify/ProductVariant/#{variant.id}", inventory_item_id: "gid://shopify/InventoryItem/#{variant.id}",
                                       basis: "created", sku: "sku-#{variant.id}")
          end
          later(prepared)

          expect(colours(prepared)).to eq(%w[Red Black Blue Blue])
          expect(review_codes(prepared)).to be_empty
        end
      end

      it "stay where the supplier removes or replaces one of the versions: no letter comes for what is left" do
        gone = versions(%w[A B], shown: red_and_blue, external_id: "gone")
        gone.supplier_product.variants.find_by(variant_key: "v1").destroy!
        Imports::Intake.call(gone.supplier_product.reload)
        later(gone)
        expect(held(gone).first).to eq(%w[Regular Red])

        replaced = versions(%w[A B], shown: red_and_blue, external_id: "replaced")
        replaced.supplier_product.variants.find_by(variant_key: "v1").update!(variant_key: "v9", name: "C", options: { "Version" => "C" })
        Imports::Intake.call(replaced.supplier_product.reload)
        later(replaced, {}, { "C" => names("Naughty") })
        expect(replaced.variants.active.map { |variant| [ variant.edition, variant.color ] }).to eq([ %w[Regular Red], [ nil, nil ] ])
        expect(missing(replaced)).to include("\"C\" has none of its own")

        # Beside another option, that every variant has.
        stub_model("Pair two", {}, red_and_blue)
        variants = %w[A B].map { |value| [ value, { "Type" => "Pre-order", "Version" => value } ] }
        two = run(listing(studio: "Some Studio", character: "Pair two", external_id: "two", variants: variants))
        expect(held(two)).to eq([ %w[Regular Red], %w[Regular Blue] ])
        two.supplier_product.variants.find_by(variant_key: "B").destroy!
        Imports::Intake.call(two.supplier_product.reload)
        later(two)
        expect(held(two).first).to eq(%w[Regular Red])
      end

      it "keep the origin they have: the supplier's stay the supplier's" do
        prepared = versions(%w[Red Blue Black White])
        later(prepared)

        expect(origins(prepared)).to eq([ { "edition" => "derived", "color" => "supplier" } ] * 4)
      end

      it "are no single option's where there are several and all have the same" do
        stub_model("Pair")
        variants = [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ], [ "c", { "Extra" => "Base" } ] ]
        prepared = run(listing(studio: "Some Studio", character: "Pair", variants: variants))
        prepared.variants.each { |variant| variant.tap { |row| [ row.prepare("derived", edition: nil), row.prepare("model", color: ("Red" unless row.variant_key == "c")) ] }.save! }
        proposal = Imports::VariantProposal.new(values: Imports::ShopValues.new, listed: prepared.supplier_product.variants.to_a, prepared: prepared.variants.reload.to_a)

        expect(proposal.pending_options.map(&:name)).to eq(%w[Version])
      end

      it "are no reason for letters where both versions of the only option hold the same: the listing waits" do
        prepared = versions(%w[Tokomaki Sufolaki], shown: { "Tokomaki" => in_colour("Red"), "Sufolaki" => in_colour("Blue") })
        prepared.variants.last.tap { |variant| variant.prepare("model", color: "Red") }.save!
        later(prepared)

        expect(held(prepared)).to eq([ %w[Regular Red] ] * 2)
        expect(missing(prepared)).to include("would be alike: Regular / Red")
      end

      it "of an option that is not one of versions give way where a later run names another entry, like the editions there" do
        values = %w[One Two Three Four]
        named = values.zip(%w[Naughty Bikini Limited Deluxe]).to_h { |value, edition| [ value, { "edition" => edition } ] }
        prepared = versions(values, readings: named)
        later(prepared, named.merge("Two" => { "edition" => "Exclusive" }))

        expect(editions(prepared)).to eq(%w[Naughty Exclusive Limited Deluxe])
      end

      # Written in the value itself: the supplier's, not the photos'.
      it "written in the listing come before those the photos show" do
        prepared = versions([ "A: Red", "B: Blue dress" ], readings: { "B: Blue dress" => { "colour" => "Blue" } }, shown: { "A: Red" => in_colour("Red"), "B: Blue dress" => in_colour("Blue") })

        expect(held(prepared)).to eq([ %w[Regular Red], %w[Regular Blue] ])
        expect(origins(prepared).map { |origin| origin["color"] }).to eq(%w[supplier model])
        expect(proposed(prepared)).not_to include("the photos show")
      end

      it "take the bare letters away where the model reads the same colours, not written, in the words" do
        prepared = versions(%w[A B], readings: { "A" => { "colour" => "Red" }, "B" => { "colour" => "Blue" } }, shown: red_and_blue)

        expect(held(prepared)).to eq([ %w[Regular Red], %w[Regular Blue] ])
        expect(review_codes(prepared)).to be_empty
      end

      it "are no evidence for a bare letter of a compared option on the words' reading alone" do
        prepared = versions([ "A", "B", "Blue dress" ], readings: { "A" => { "colour" => "White" }, "B" => { "colour" => "Red" }, "Blue dress" => { "colour" => "Blue" } })

        expect(colours(prepared)).to eq([ nil, nil, nil ])
      end

      it "stay a person's to confirm where the option is not compared: four values" do
        prepared = versions(%w[A B C Tokomaki], readings: { "A" => { "colour" => "Red" }, "B" => { "colour" => "Blue" }, "C" => { "colour" => "Black" }, "Tokomaki" => { "colour" => "White" } })

        expect(variant_options_compared(variant_requests.sole)).to be_empty
        expect(colours(prepared)).to eq(%w[Red Blue Black White])
        expect(prepared.state).to eq("review")
      end
    end

    describe "letters without a person (table C)" do
      let(:lit) { { "base" => "scenic", "lighting" => "yes", "exceeds" => [ 1, 2 ] } }

      # The product is ready, the letters are the supplier's or code's, and
      # the scheduled run has nothing against them.
      def expect_letters(prepared, letters, by, note = nil)
        expect(editions(prepared)).to eq(letters)
        expect(edition_origins(prepared).uniq).to eq(Array(by))
        expect(colours(prepared).compact).to be_empty
        expect(review_codes(prepared)).to be_empty
        expect(prepared.state).to eq("ready")
        expect(draft_refusal(prepared)).not_to eq("variant_values_from_model")
        expect(proposed(prepared)).to include(note) if note
      end

      it "gives them where the photos do not tell the versions apart" do
        {
          "not known in a photo" => { "B" => { "identified_by" => "unclear" } }, "in no photo" => { "A" => { "photos" => [] } }, "not sure" => { "A" => { "certainty" => "medium" } },
          "a fact unclear" => { "A" => { "backdrop" => "unclear" } }, "facts without the order" => { "B" => { "base" => "scenic" } },
          "the order without facts" => { "B" => { "exceeds" => [ 1 ] } }
        }.each do |name, shown|
          expect_letters(versions(%w[A B], shown: shown, external_id: name), %w[A B], "supplier", "the photos did not tell the versions apart")
        end
      end

      it "gives A, B and C where the third version adds only lighting" do
        prepared = versions(%w[A B C], shown: { "B" => { "base" => "scenic", "exceeds" => [ 1 ] }, "C" => lit })

        expect_letters(prepared, %w[A B C], "supplier", "the versions are not of strictly increasing scope")
      end

      it "gives A / B / Combo where a set stands beside them" do
        prepared = versions([ "A", "B", "A+B set" ], readings: { "A+B set" => { "combines" => [ 1, 2 ] } }, shown: { "B" => { "identified_by" => "unclear" } })

        expect_letters(prepared, %w[A B Combo], %w[supplier derived], "did not tell the versions apart")
      end

      it "gives them to the supplier's own names where neither the words nor the photos were sure" do
        prepared = versions([ "Black pantyhose", "Bareleg" ], readings: { "Bareleg" => { "certainty" => "medium" } }, shown: { "Bareleg" => { "identified_by" => "unclear" } })

        expect_letters(prepared, %w[A B], "derived")
      end

      it "gives them to four values nothing reads, one of which the model was not sure of" do
        prepared = versions(%w[One Two Three Four], readings: { "Two" => { "certainty" => "low" } })

        expect(variant_options_compared(variant_requests.sole)).to be_empty
        expect_letters(prepared, %w[A B C D], "derived")
      end

      it "gives the supplier's own letters where the photos do not tell \"A: Tokomaki\" / \"B: Sufolaki\" apart" do
        prepared = versions([ "A: Tokomaki", "B: Sufolaki" ], shown: { "B: Sufolaki" => { "identified_by" => "unclear" } })

        expect_letters(prepared, %w[A B], "supplier", "as the supplier wrote them")
      end

      # Until now a bare letter counted as the shop's entry of that name, and
      # the other value waited.
      it "letters a bare letter beside a value nothing names as a whole" do
        expect_letters(versions(%w[A Tokomaki], external_id: "two"), %w[A B], %w[supplier derived])
        expect_letters(versions([ "A", "B (with LED)" ], external_id: "led"), %w[A B], %w[supplier derived])
        expect_letters(versions(%w[A B C Tokomaki], external_id: "four"), %w[A B C D], %w[supplier derived])
      end

      it "keeps them on a later run, and gives a new value the next letter" do
        prepared = versions(%w[A Tokomaki])
        create(:product_variant, product: prepared.supplier_product, variant_key: "v2", name: "Sufolaki", options: { "Version" => "Sufolaki" }, full_price: BigDecimal("300"), position: 2)
        requests = variant_requests.size
        AiResult.delete_all
        Imports::Intake.call(prepared.supplier_product.reload)
        prepare(prepared.reload, force: %w[variant_values])

        expect(editions(prepared)).to eq(%w[A B C])
        expect(variant_requests.size).to eq(requests + 1)
        expect(variant_options_compared(variant_requests.last)).to be_empty
      end

      it "does not cross a letter the supplier wrote: the option waits, and the sentence names it" do
        [
          [ %w[Tokomaki A], "\"A\" would be lettered B" ], [ [ "B (with LED)", "A: Foo" ], "\"B (with LED)\" would be lettered A and \"A: Foo\" would be lettered B" ],
          [ [ "Type B", "Type A" ], "\"Type B\" would be lettered A and \"Type A\" would be lettered B" ], [ [ "B with LED", "C with base" ], "\"B with LED\" would be lettered A" ]
        ].each do |values, sentence|
          prepared = versions(values, external_id: values.first)

          expect_nothing_written(prepared, values.inspect)
          expect(missing(prepared)).to include(sentence, "against the letter the supplier wrote: a person sets the editions")
        end
        expect(editions(versions([ "Type A", "Type B" ], external_id: "in order"))).to eq(%w[A B])
      end

      # The forms a value may state a letter in are those the lines of the
      # letters read, and a capital that stands alone anywhere in it (second
      # review of #116, 1): for a new letter only.
      it "does not cross a letter in brackets, after an underscore or a wide colon, or one that stands alone in the value" do
        {
          [ "(B) Sufolaki", "(A) Tokomaki" ] => "\"(B) Sufolaki\" would be lettered A and \"(A) Tokomaki\" would be lettered B",
          [ "Sufolaki (B)", "Tokomaki (A)" ] => "\"Sufolaki (B)\" would be lettered A and \"Tokomaki (A)\" would be lettered B",
          [ "[B] Sufolaki", "[A] Tokomaki" ] => "\"[B] Sufolaki\" would be lettered A and \"[A] Tokomaki\" would be lettered B",
          [ "B_Sufolaki", "A_Tokomaki" ] => "\"B_Sufolaki\" would be lettered A and \"A_Tokomaki\" would be lettered B",
          [ "B：Sufolaki", "A：Tokomaki" ] => "\"B：Sufolaki\" would be lettered A and \"A：Tokomaki\" would be lettered B",
          [ "Type-B", "Type-A" ] => "\"Type-B\" would be lettered A and \"Type-A\" would be lettered B",
          [ "Type B: Sufolaki", "Type A: Tokomaki" ] => "\"Type B: Sufolaki\" would be lettered A and \"Type A: Tokomaki\" would be lettered B",
          [ "Sufolaki (Ver. B)", "Tokomaki (Ver. A)" ] => "\"Sufolaki (Ver. B)\" would be lettered A and \"Tokomaki (Ver. A)\" would be lettered B",
          [ "Tokomaki", "Sufolaki J. Third" ] => "\"Sufolaki J. Third\" would be lettered B"
        }.each do |values, sentence|
          prepared = versions(values, external_id: values.first)

          expect_nothing_written(prepared, values.inspect)
          expect(missing(prepared)).to include(sentence, "against the letter the supplier wrote: a person sets the editions"), values.inspect
        end
      end

      it "letters such values in the supplier's order where the letters agree, and a name with an initial the title has" do
        [ [ "(A) Tokomaki", "(B) Sufolaki" ], [ "Tokomaki (A)", "Sufolaki (B)" ], [ "A_Tokomaki", "B_Sufolaki" ], %w[Type-A Type-B], [ "D'Tokomaki", "Sufolaki" ] ].each do |values|
          expect(editions(versions(values, external_id: values.first))).to eq(%w[A B]), values.inspect
        end
        titled = versions([ "Tokomaki", "Sufolaki J. Third" ], external_id: "titled", title: "【PRE-ORDER】Some Studio 1:6 Tokomaki & Sufolaki J. Third")
        expect(editions(titled)).to eq(%w[A B])
      end

      # What a variant holds stays: a letter given before the forms were
      # read is not taken back, and its listing waits for nothing.
      it "keeps a letter a variant holds where its value would cross it today" do
        prepared = versions(%w[Tokomaki Sufolaki])
        expect(editions(prepared)).to eq(%w[A B])
        product = prepared.supplier_product
        product.variants.find_by!(variant_key: "v0").update!(name: "(B) Tokomaki", options: { "Version" => "(B) Tokomaki" })
        product.variants.find_by!(variant_key: "v1").update!(name: "(A) Sufolaki", options: { "Version" => "(A) Sufolaki" })
        Imports::Intake.call(product.reload)
        prepare(prepared.reload, force: %w[variant_values])

        expect(editions(prepared)).to eq(%w[A B])
        expect(missing(prepared)).to be_nil
        expect(prepared.reload.state).to eq("ready")
      end

      it "keeps the letters given before where an added value would cross: only the new one waits" do
        prepared = versions(%w[Tokomaki Sufolaki])
        create(:product_variant, product: prepared.supplier_product, variant_key: "v2", name: "A", options: { "Version" => "A" }, full_price: BigDecimal("300"), position: 2)
        Imports::Intake.call(prepared.supplier_product.reload)
        prepare(prepared.reload)

        expect(editions(prepared)).to eq([ "A", "B", nil ])
        expect(missing(prepared)).to include("\"A\" would be lettered C")
        expect(prepared.variants.reload.map(&:unresolved_options)).to eq([ [], [], [ { "name" => "Version", "value" => "A" } ] ])
        expect(prepared.reload.state).to eq("review")
      end

      it "gives a version that is left out for its price its letter all the same: the others do not move when it returns" do
        stub_model("Pair price")
        product = listing(studio: "Some Studio", character: "Pair price", external_id: "price", variants: %w[One Two Three Four].map { |value| [ value, { "Version" => value } ] })
        product.variants.find_by(variant_key: "One").update!(full_price: BigDecimal("40"))
        prepared = run(product.reload)
        expect(prepared.variants.find_by(variant_key: "One")).to be_excluded
        expect(editions(prepared)).to eq(%w[A B C D])

        product.variants.find_by(variant_key: "One").update!(full_price: BigDecimal("300"))
        prepare(prepared.reload)
        expect(editions(prepared)).to eq(%w[A B C D])
        expect(prepared.reload.state).to eq("ready")
      end

      it "asks for no letter the shop lacks once a person set the edition" do
        prepared = versions([ "F: Tokomaki", "G: Sufolaki" ])
        expect(missing(prepared)).to include("the shop has no edition \"F\"", "the shop has no edition \"G\"")

        person = Imports::Decisions.new(prepared, by: "owner@example.com")
        person.correct_variant(prepared.variants.first, "edition" => "Naughty")
        prepare(prepared.reload)
        expect(missing(prepared)).to include("the shop has no edition \"G\"")
        expect(missing(prepared)).not_to include("the shop has no edition \"F\"")
        Imports::Decisions.new(prepared.reload, by: "owner@example.com").correct_variant(prepared.variants.last, "edition" => "Bikini")
        prepare(prepared.reload)
        expect(editions(prepared)).to eq(%w[Naughty Bikini])
        expect(prepared.reload.state).to eq("ready")

        # For one of two scales only, the other still has none.
        stub_model("Pair scales")
        variants = [ "F: Tokomaki", "G: Sufolaki" ].product([ "1/6", "1/4" ]).map { |value, scale| [ "#{value}-#{scale}", { "Version" => value, "Scale" => scale } ] }
        scales = run(listing(studio: "Some Studio", character: "Pair scales", external_id: "F scales", scale: "1:6/1:4", variants: variants))
        Imports::Decisions.new(scales, by: "owner@example.com").correct_variant(scales.variants.first, "edition" => "Limited")
        prepare(scales.reload, force: %w[variant_values])
        expect(editions(scales)).to eq([ "Limited", nil, nil, nil ])
        expect(missing(scales)).to include("the shop has no edition \"F\"")
      end

      it "keeps a letter a person set for the value that is that letter: the others go round it" do
        prepared = versions(%w[Tokomaki A])
        Imports::Decisions.new(prepared, by: "owner@example.com").correct_variant(prepared.variants.order(:id).last, "edition" => "A")
        prepare(prepared.reload)

        expect(editions(prepared)).to eq(%w[B A])
        expect(edition_origins(prepared)).to eq(%w[derived manual])
        expect(prepared.reload.state).to eq("ready")

        # Set for one of the two scales, it holds for the value.
        stub_model("Pair scales")
        variants = [ "Tokomaki", "A" ].product([ "1/6", "1/4" ]).map { |value, scale| [ "#{value}-#{scale}", { "Version" => value, "Scale" => scale } ] }
        scales = run(listing(studio: "Some Studio", character: "Pair scales", external_id: "scales", scale: "1:6/1:4", variants: variants))
        Imports::Decisions.new(scales, by: "owner@example.com").correct_variant(scales.variants.find_by(variant_key: "A-1/6"), "edition" => "A")
        prepare(scales.reload)
        expect(editions(scales)).to eq(%w[B B A A])
      end
    end

    # Letters for all only beside a value nothing names (#101): a colour of
    # the shop in the supplier's words is a name.
    describe "a bare letter beside a value the words name" do
      it "waits where that is a colour of the shop, and the letter stays" do
        [ [ "A", "Pink" ], [ "A", "Black ver." ], [ "A", "B: Red dress" ], [ "A", "Grey cape" ] ].each_with_index do |values, index|
          prepared = versions(values, external_id: "colour-#{index}")

          expect(editions(prepared)).to eq([ "A", nil ]), values.inspect
          expect(missing(prepared)).to include("\"A\" names an edition of the shop, \"#{values.last}\" does not: a person sets the editions"), values.inspect
          expect(prepared.state).to eq("review"), values.inspect
        end
        expect(editions(versions([ "A: Red", "B" ], external_id: "first"))).to eq([ nil, "B" ])
        described = versions([ "A", "B: Tokomaki" ], description: "B: Red dress", external_id: "described")
        expect(editions(described)).to eq([ "A", nil ])
      end

      it "is settled by the photos where they show the colours or a richer version" do
        coloured = versions(%w[A Pink], shown: { "A" => in_colour("White"), "Pink" => in_colour("Pink") }, external_id: "coloured")
        expect(rows(coloured).map { |row| row.first(2) }).to eq([ %w[Regular White], %w[Regular Pink] ])
        expect(editions(versions(%w[A Pink], shown: { "Pink" => richer }, external_id: "richer"))).to eq(%w[Regular Deluxe])
      end

      it "waits where that is worded as a set and the model names no set" do
        prepared = versions([ "A", "B", "A+B set" ], shown: { "B" => { "identified_by" => "unclear" } })

        expect(editions(prepared)).to eq([ "A", "B", nil ])
        expect(prepared.state).to eq("review")
      end

      # "C" beside "Regular" / "Deluxe": until the second review of #101 the
      # shop's entry of that name, and ready.
      it "waits beside editions written out, the supplier's or the photos', until a person sets it" do
        said = versions(%w[Regular Deluxe C], external_id: "said")
        shown = versions(%w[A B], shown: { "B" => richer }, external_id: "shown")
        create(:product_variant, product: shown.supplier_product, variant_key: "added", name: "C", options: { "Version" => "C" }, full_price: BigDecimal("300"), position: 5)
        Imports::Intake.call(shown.supplier_product.reload)
        prepare(shown.reload)

        [ said, shown ].each do |prepared|
          expect(editions(prepared)).to eq([ "Regular", "Deluxe", nil ])
          expect(missing(prepared)).to include("have editions written out, and \"C\" is a letter only: a person sets the edition")
          expect(prepared.reload.state).to eq("review")
          edition = prepared == said ? "C" : "Limited"
          Imports::Decisions.new(prepared, by: "owner@example.com").correct_variant(prepared.variants.last, "edition" => edition)
          prepare(prepared.reload)
          expect(editions(prepared)).to eq([ "Regular", "Deluxe", edition ])
          expect(prepared.reload.state).to eq("ready")
        end
      end

      it "keeps the letter a variant holds beside editions written out, and is not named as an edition beside a value nothing names" do
        prepared = versions(%w[Regular Deluxe C], external_id: "holds")
        prepared.variants.last.tap { |variant| variant.prepare("supplier", edition: "C") }.save!
        prepare(prepared.reload, force: %w[variant_values])
        expect(editions(prepared)).to eq(%w[Regular Deluxe C])
        expect(prepared.reload.state).to eq("ready")

        mixed = versions(%w[Regular C Tokomaki], external_id: "mixed")
        expect(editions(mixed)).to eq([ "Regular", nil, nil ])
        expect(missing(mixed)).to include("\"Regular\" names an edition of the shop, \"Tokomaki\" does not")
      end

      it "does not wait for a version that is left out for its price" do
        stub_model("Pair out")
        product = listing(studio: "Some Studio", character: "Pair out", external_id: "out", variants: %w[Naughty Bikini Pink].map { |value| [ value, { "Version" => value } ] })
        product.variants.find_by(variant_key: "Pink").update!(full_price: BigDecimal("40"))
        prepared = run(product.reload)

        expect(review_codes(prepared)).to be_empty
        expect(prepared.state).to eq("ready")
      end

      it "waits no longer once a person set the edition asked for" do
        { %w[A Pink] => 1, %w[Tokomaki A] => 1, %w[B Tokomaki] => 0 }.each do |values, at|
          prepared = versions(values, external_id: values.join)
          expect(prepared.state).to eq("review"), values.inspect
          Imports::Decisions.new(prepared, by: "owner@example.com").correct_variant(prepared.variants.order(:id).to_a[at], "edition" => "Limited")
          prepare(prepared.reload)

          expect(editions(prepared)[at]).to eq("Limited"), values.inspect
          expect(editions(prepared)[1 - at]).to eq("A"), values.inspect
          expect(prepared.reload.state).to eq("ready"), values.inspect
        end

        single = versions([ "Deluxe Pre-order" ], readings: { "Deluxe Pre-order" => { "certainty" => "medium" } }, external_id: "single")
        Imports::Decisions.new(single, by: "owner@example.com").correct_variant(single.variants.first, "edition" => "Deluxe")
        prepare(single.reload)
        expect(single.reload.state).to eq("ready")
      end
    end

    # A failed exchange or an answer that is not sound never becomes a
    # letter: nothing is written, and the product is not ready.
    describe "a failure is never a letter (table D)" do
      def failing(reply, values: %w[A B], external_id: "failing", **options)
        stub_model("Pair") { reply }
        run(listing(studio: "Some Studio", character: "Pair", external_id: external_id,
                    variants: values.each_with_index.map { |value, index| [ "v#{index}", { "Version" => value } ] }), **options)
      end

      def answer_with(values: %w[A B], external_id: "fault", readings: {}, shown: {})
        stub_model("Pair") do |body|
          answer = JSON.parse(JSON.parse(openai_variant_options(body, readings, shown)[:body])["output"].last["content"].first["text"])
          yield answer
          openai_http(openai_answer(answer))
        end
        run(listing(studio: "Some Studio", character: "Pair", external_id: external_id, variants: values.each_with_index.map { |value, index| [ "v#{index}", { "Version" => value } ] }))
      end

      it "holds for a refusal" do
        [ %w[A B], %w[Tokomaki Sufolaki], [ "A: Tokomaki", "B: Sufolaki" ], %w[A Tokomaki] ].each_with_index do |values, index|
          prepared = failing(openai_http(openai_refusal), values: values, external_id: "refused-#{index}")

          expect_nothing_written(prepared, values.inspect)
          expect(missing(prepared)).to include("it refused")
        end
      end

      it "holds for a server error, a timeout and an answer cut off at the token limit: the step fails and is tried again" do
        cut_off = openai_answer({ "values" => [], "versions" => [] }).merge("status" => "incomplete", "incomplete_details" => { "reason" => "max_output_tokens" })
        {
          "HTTP 500" => [ openai_http(openai_error, status: 500), "Ai::" ], "timeout" => [ openai_timeout, "Ai::" ], "cut off" => [ openai_http(cut_off), "Ai::UnusableAnswerError" ]
        }.each do |name, (reply, error)|
          prepared = failing(reply, external_id: name)

          expect(step(prepared).status).to eq("failed"), name
          expect(step(prepared).error["class"]).to start_with(error), name
          expect_nothing_written(prepared, name)
          expect(prepared.state).to eq("failed"), name
        end
      end

      it "is lettered or named by the next sound answer, not by the failure before it" do
        prepared = failing(openai_timeout)
        expect_nothing_written(prepared)

        stub_model("Pair", {}, "A" => names("Naughty"), "B" => names("Bikini"))
        prepare(prepared.reload)
        expect(editions(prepared)).to eq(%w[Naughty Bikini])
      end

      # The review passed; then the supplier's photo is gone, or is another
      # file than the one approved: the step fails, or it waits for the
      # content review, which is due again by itself (#120).
      it "holds for a photo that cannot be fetched for the question, or is not the file the review approved: no model is asked" do
        {
          "gone" => [ ->(image) { { failures: { image.product_image_id => Images::Error.new("The image could not be fetched.") } } },
                      { status: "failed", error: include("class" => "Images::Error") } ],
          "changed" => [ ->(image) { { files: { image.product_image_id => "another file" } } },
                         { status: "blocked", blocked_reason: "picture_changed", error: nil } ]
        }.each do |name, (trouble, ended)|
          prepared = failing(openai_http(openai_refusal), external_id: name)
          AiResult.delete_all
          stub_model("Pair")
          requests = variant_requests.size
          prepare(prepared.reload, force: %w[variant_values], workspaces: workspaces_with(**trouble.call(prepared.images.first)))

          expect(step(prepared)).to have_attributes(**ended), name
          expect(prepared.steps.find_by!(name: "image_review").input_fingerprint.nil?).to be(name == "changed"), name
          expect(variant_requests.size).to eq(requests), name
          expect_nothing_written(prepared, name)
        end
      end

      # The content review could not fetch one photo and passed the others:
      # the version nobody could tell may be in that one.
      it "holds for a photo the content review could not have, where the others do not tell the versions apart" do
        product = listing(studio: "Some Studio", character: "Pair", variants: [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ] ])
        gone = workspaces_with(failures: { product.images.last.id => Images::Error.new("The image could not be fetched.") })
        stub_model("Pair", {}, "B" => { "photos" => [] })
        prepared = run(product, workspaces: gone)

        expect(prepared.images.map(&:status)).to eq(%w[approved manual_review])
        expect_nothing_written(prepared)
        expect(missing(prepared)).to include("a photo of the listing waits for a person's decision")
        expect(proposed(prepared).to_s).not_to include("follow the words", "lettered")
      end

      # S2 of the review: whatever the doubt about the photo is.
      it "holds for a photo the content review left to a person, until they approve it or leave it out" do
        { "possible_minor" => "excluded", "censored_genitals" => "approved", "unclear_image" => "excluded" }.each do |doubt, decision|
          product = listing(studio: "Some Studio", character: "Pair #{doubt}", external_id: doubt, images: 3, variants: [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ] ])
          answers = ->(shown) do
            stub_openai_pipeline(
              "content_review" => ->(body) { openai_review(review_numbers(body).index_with { |number| number == 3 ? [ "uncertain", doubt ] : "approved" }) },
              "product_analysis" => openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge("characters" => [ { "name" => product.character, "confidence" => "high" } ]))),
              "variant_options" => ->(body) { openai_variant_options(body, {}, shown) }
            )
          end
          answers.call("B" => { "photos" => [] })
          prepared = run(product)
          expect(prepared.images.map(&:status)).to eq(%w[approved approved manual_review]), doubt
          expect_nothing_written(prepared, doubt)
          expect(missing(prepared)).to include("a photo of the listing waits for a person's decision"), doubt
          expect(due(prepared)).to be_nil, doubt

          answers.call("B" => decision == "approved" ? richer.merge("photos" => [ 3 ]) : { "photos" => [] })
          Imports::Decisions.new(prepared.reload, by: "owner@example.com").decide_image(prepared.images.order(:position).last, decision)
          expect(due(prepared)).to eq("variant_values"), doubt
          prepare(prepared.reload)
          expect(editions(prepared)).to eq(decision == "approved" ? %w[Regular Deluxe] : %w[A B]), doubt
          expect(due(prepared)).to be_nil, doubt
        end
      end

      it "does not hold for letters where the other photos show the same scope, nor for those a variant holds" do
        product = listing(studio: "Some Studio", character: "Pair", variants: [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ] ])
        gone = workspaces_with(failures: { product.images.last.id => Images::Error.new("The image could not be fetched.") })
        stub_model("Pair")
        prepared = run(product, workspaces: gone)
        expect(editions(prepared)).to eq(%w[A B])

        prepare(prepared.reload, force: %w[variant_values], workspaces: gone)
        expect(editions(prepared)).to eq(%w[A B])
        expect(review_codes(prepared)).to eq(%w[images_need_review])
        asked = Imports::Steps::ProposeVariantValues.new(Imports::Context.new(prepared: prepared, product: product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil))
        expect(asked.input).to include("undecided" => true)
        expect(asked.send(:shape, "2026-12-21.1", scope: true, description: true)).not_to have_key("undecided")
      end

      it "does not hold for the letters of an option that is not compared" do
        product = listing(studio: "Some Studio", character: "Pair",
                          variants: { "One" => "A", "Two" => "A", "Three" => "B", "Four" => "B" }.map { |pose, version| [ pose, { "Pose" => pose, "Version" => version } ] })
        gone = workspaces_with(failures: { product.images.last.id => Images::Error.new("The image could not be fetched.") })
        stub_model("Pair", {}, "A" => in_colour("Red"), "B" => in_colour("Blue"))

        expect(rows(run(product, workspaces: gone)).map { |row| row.first(2) }).to eq([ %w[A Red], %w[B Red], %w[C Blue], %w[D Blue] ])
      end

      it "holds where the content review could have none of the photos" do
        product = listing(studio: "Some Studio", character: "Pair", variants: [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ] ])
        gone = workspaces_with(failures: product.images.to_h { |image| [ image.id, Images::Error.new("The image could not be fetched.") ] })
        stub_model("Pair")

        expect_nothing_written(run(product, workspaces: gone))
      end

      it "gives what the other photos do tell, although one could not be had" do
        product = listing(studio: "Some Studio", character: "Pair", variants: [ [ "a", { "Version" => "A" } ], [ "b", { "Version" => "B" } ] ])
        gone = workspaces_with(failures: { product.images.last.id => Images::Error.new("The image could not be fetched.") })
        stub_model("Pair", {}, "B" => richer)

        expect(editions(run(product, workspaces: gone))).to eq(%w[Regular Deluxe])
      end

      it "holds while model work is off, and while the budget is used up: the step is blocked" do
        off = failing(openai_http(openai_refusal), external_id: "off", model: false)
        expect(step(off)).to have_attributes(status: "blocked", blocked_reason: "ai_disabled")
        expect_nothing_written(off)

        prepared = failing(openai_http(openai_refusal), external_id: "budget")
        AiResult.delete_all
        with_env("AI_DAILY_BUDGET_USD" => "0") { prepare(prepared.reload, force: %w[variant_values]) }
        expect(step(prepared)).to have_attributes(status: "blocked", blocked_reason: "ai_budget")
        expect_nothing_written(prepared)
      end

      # Checks 1, 3 and 13, and since #101 the form of a description: an
      # answer the schema rules out is no "the photos do not tell".
      it "holds for an answer that fails a structural check" do
        {
          "leaves a version out" => ->(answer) { answer["versions"].shift },
          "describes no version" => ->(answer) { answer["versions"] = [] },
          "describes one twice" => ->(answer) { answer["versions"] << answer["versions"].first.dup },
          "names a photo not shown" => ->(answer) { answer["versions"].first["photos"] = [ 99 ] },
          "lacks a fact" => ->(answer) { answer["versions"].first.delete("backdrop") },
          "answers a fact in its own words" => ->(answer) { answer["versions"].first["identified_by"] = "I think so" },
          "lacks the certainty" => ->(answer) { answer["versions"].first["certainty"] = nil },
          "gives no list of photos" => ->(answer) { answer["versions"].first["photos"] = nil },
          "leaves a value out" => ->(answer) { answer["values"].shift },
          "names a set that is none" => ->(answer) { answer["values"].first["combines"] = [ 9 ] }
        }.each do |name, change|
          prepared = answer_with(external_id: name, &change)

          expect_nothing_written(prepared, name)
          expect(missing(prepared)).to be_present, name
        end
      end

      it "holds for more values than one question takes, among them versions that would be compared" do
        many = (1..25).map { |index| "Colour #{index}" }
        variants = many.each_with_index.map { |text, index| [ "v#{index}", { "Finish" => text, "Version" => index.even? ? "A" : "B" } ] }
        stub_model("Pair")
        prepared = run(listing(studio: "Some Studio", character: "Pair", variants: variants))

        expect(variant_requests).to be_empty
        expect(editions(prepared)).not_to include("A", "B")
        expect(prepared.state).not_to eq("ready")
      end

      it "does not hold for editions the words name: nothing would be lettered" do
        product = listing(studio: "Some Studio", character: "Pair", variants: [ [ "a", { "Version" => "Tokomaki" } ], [ "b", { "Version" => "Sufolaki" } ] ])
        gone = workspaces_with(failures: { product.images.last.id => Images::Error.new("The image could not be fetched.") })
        stub_model("Pair", { "Tokomaki" => { "edition" => "Naughty" }, "Sufolaki" => { "edition" => "Bikini" } }, "Sufolaki" => { "identified_by" => "unclear" })
        prepared = run(product, workspaces: gone)

        expect(editions(prepared)).to eq(%w[Naughty Bikini])
        expect(review_codes(prepared)).to eq(%w[images_need_review])
      end

      # Sound answers that still wait: the words name more than a letter.
      it "is no matter of letters where the model reads Deluxe in the words and the photos show the same scope" do
        prepared = versions([ "A", "B (with LED)" ], readings: { "B (with LED)" => { "edition" => "Deluxe" } })

        expect_nothing_written(prepared)
        expect(missing(prepared)).to include("the model reads \"B (with LED)\" as Deluxe")
      end

      # The second review of #101: what a person sets for one version proves
      # no claim about another.
      it "keeps waiting for a Regular the photos did not bear out until a person sets that very value" do
        claim = { "Tokomaki" => { "edition" => "Regular" } }
        prepared = versions(%w[Tokomaki Sufolaki], readings: claim)
        [ [ "Sufolaki", "Deluxe", [ nil, "Deluxe" ], "review" ], [ "Tokomaki", "Limited", %w[Limited Deluxe], "ready" ] ].each do |name, edition, held, state|
          Imports::Decisions.new(prepared.reload, by: "owner@example.com").correct_variant(prepared.variants.to_a[%w[Tokomaki Sufolaki].index(name)], "edition" => edition)
          prepare(prepared.reload)

          expect(editions(prepared)).to eq(held)
          expect(prepared.reload.state).to eq(state)
          expect(missing(prepared)).to include("the model reads \"Tokomaki\" as Regular, and no photo bears it out: a person sets the edition") if state == "review"
        end

        # Handed back, the value is the model's claim again, and no letter.
        Imports::Decisions.new(prepared.reload, by: "owner@example.com").unlock("edition", variant: prepared.variants.first)
        prepare(prepared.reload)
        expect(editions(prepared)).to eq([ nil, "Deluxe" ])
        expect(prepared.reload.state).to eq("review")
      end

      it "gives a version added later no such edition either, and leaves what the others hold" do
        claim = { "Nanami" => { "edition" => "Exclusive" } }
        { "tiers" => [ %w[A B], { "B" => richer }, %w[Regular Deluxe] ], "letters" => [ %w[Tokomaki Sufolaki], {}, %w[A B] ] }.each do |name, (values, shown, held)|
          prepared = versions(values, shown: shown, external_id: name)
          create(:product_variant, product: prepared.supplier_product, variant_key: "added", name: "Nanami", options: { "Version" => "Nanami" }, full_price: BigDecimal("300"), position: 5)
          Imports::Intake.call(prepared.supplier_product.reload)
          stub_model("Pair #{name}", claim)
          prepare(prepared.reload)

          expect(editions(prepared)).to eq([ *held, nil ]), name
          expect(prepared.reload.state).to eq("review"), name
        end
      end

      it "does not take the place of letters or of the regular edition beside colours, and confirms what the photos bore out" do
        claims = { "Tokomaki" => { "edition" => "Regular" }, "Sufolaki" => { "edition" => "Deluxe" } }
        {
          "letters" => [ {}, [ [ "A", nil ], [ "B", nil ] ] ], "colours" => [ { "Tokomaki" => in_colour("Red"), "Sufolaki" => in_colour("Blue") }, [ %w[Regular Red], %w[Regular Blue] ] ],
          "borne out" => [ { "Sufolaki" => richer }, [ [ "Regular", nil ], [ "Deluxe", nil ] ] ]
        }.each do |name, (shown, held)|
          prepared = versions(%w[Tokomaki Sufolaki], shown: shown, external_id: name)
          before = origins(prepared)
          AiResult.delete_all
          stub_model("Pair #{name}", claims)
          prepare(prepared.reload, force: %w[variant_values])

          expect(rows(prepared).map { |row| row.first(2) }).to eq(held), name
          expect(origins(prepared)).to eq(before), name
          expect(prepared.reload.state).to eq("ready"), name
        end
      end

      it "leaves a letter beside a named version to a person, whether or not the photos tell them apart" do
        with_led = { "B (with LED)" => { "edition" => "With LED" } }
        not_told = versions([ "A", "B (with LED)" ], readings: with_led, shown: { "B (with LED)" => { "identified_by" => "unclear" } }, external_id: "not told")
        level = versions([ "A", "Naughty ver." ], external_id: "level")

        [ not_told, level ].each { |prepared| expect_nothing_written(prepared) }
        expect(missing(level)).to include("\"Naughty ver.\" names an edition of the shop, and \"A\" is a letter only: a person sets the editions")
      end

      it "leaves a value every variant has, and one that took its edition from the model, to a person where it was not sure" do
        single = versions([ "Deluxe Pre-order" ], readings: { "Deluxe Pre-order" => { "certainty" => "medium" } }, external_id: "single")
        expect(missing(single)).to include("Every variant has this value: a person sets the edition.")
        expect(single.state).to eq("review")

        given = versions(%w[Collector Fan], readings: { "Collector" => { "edition" => "Limited", "certainty" => "medium" }, "Fan" => { "edition" => "Naughty" } }, external_id: "given")
        expect(review_codes(given)).to eq(%w[variant_values_unconfirmed])
      end
    end
  end

  # A deploy over what the code of 3d52fd6 recorded (#101): the digests of
  # the step's input as that code took them (rule 2026-12-21.1), written
  # down before the order of the proposal changed. The photos have fixed
  # bytes, so that their hashes, and the digests, are the same in every run.
  describe "a deploy over the records of 3d52fd6" do
    let(:digests_3d52fd6) do
      {
        "worded by the supplier" => "bbb276fb23f041cae3eec106d56be27de8e8d7068c18e22ee88de0d0aaa8b79a",
        "lettered and ready" => "fec6e9a85a4e8a5e3b7422670e343cbdb6913836d2e37ac89caeded3f89676aa",
        "with Regular and Deluxe from the photos" => "efdecb363f87d60ffdbe5f8cdb60ab33047127822895851ceb85fb0795541914",
        "with colours the description writes" => "520fc84173b2da789cd3af38f03f94b6cc966dfad052206eeb765582b55c1ffd",
        "in the shop, a variant of which waits" => "05e2180ea3c675b3c659c761934f54bcb083e8677b31311cdb7276ca3d017329",
        "with a person's edition" => "af10a0a670a8492718ccca719eacbd9bc3782b31aa43cc9d5c22b765ecea4906",
        "that waits with a model's colours in doubt" => "fec6e9a85a4e8a5e3b7422670e343cbdb6913836d2e37ac89caeded3f89676aa",
        "that waits with letters and a doubt" => "1e1b1f7f924e9d405150235e5575b88d12f180062e8ddd35106082fa8551f805",
        "older than #96" => "c74e67a2d71241b608485e5377c6912820ed408f81eb37e104b705cf71f518fa"
      }
    end

    let(:description) { "A: the statue on a simple stand\nB: with a scenic base and a backdrop" }
    let(:missing) { { "code" => "variant_values_missing", "detail" => "Version: the photos do not tell: a person sets the editions." } }
    let(:unconfirmed) { { "code" => "variant_values_unconfirmed", "detail" => "The model was not sure of \"Bareleg\" (Version) (medium)." } }

    def pair(values, description: nil, external_id: "record")
      listing(studio: "Some Studio", character: "Pair", external_id: external_id, description: description,
              variants: values.each_with_index.map { |value, index| [ "v#{index}", { "Version" => value } ] })
    end

    def context_of(prepared) = Imports::Context.new(prepared: prepared.reload, product: prepared.supplier_product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil)
    def step_of(prepared) = Imports::Steps::ProposeVariantValues.new(context_of(prepared))
    def due(prepared) = Imports::Pipeline.new(prepared.reload, ai_blocker: nil).due_step

    # The input in the shape of a rule: that of 3d52fd6 unless another is named.
    def digest(prepared, rule = "2026-12-21.1", **shape) = Imports::Fingerprint.digest(step_of(prepared).send(:shape, rule, scope: true, description: true, **shape))

    # The product as 3d52fd6 left it: what its variants hold, as [ edition,
    # its origin, colour, its origin ], the reason the step reported, the
    # step's record with this digest, every other step's taken on that state.
    # The block changes the product before the records are taken.
    def left_by_3d52fd6(product, held, digest:, review: nil)
      photos = product.images.order(:position).each_with_index.to_h { |image, index| [ image.id, "photo #{index + 1} of the listing" ] }
      stub_model("Pair")
      prepared = prepare(product, workspaces: workspaces_with(files: photos)).prepared
      prepared.variants.order(:id).zip(held).each do |variant, (edition, edition_origin, color, color_origin)|
        origins = variant.field_origins.except("edition", "color").merge({ "edition" => edition_origin, "color" => color_origin }.compact)
        variant.update_columns(edition: edition, color: color, field_origins: origins)
      end
      yield prepared if block_given?
      context = context_of(prepared)
      Imports::Pipeline::STEPS.each do |klass|
        record = prepared.steps.find_by(name: klass.step_name) or next
        record.update_columns(input_fingerprint: klass.step_name == "variant_values" ? digest : klass.new(context).fingerprint)
      end
      step(prepared).update_columns(result: { "review" => [ review ].compact })
      Imports::State.refresh!(prepared.reload)
    end

    def link(prepared, variant)
      shop = prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{prepared.id}", origin: "created", linked_by: "owner@example.com")
      shop.shop_variants.create!(
        prepared_variant: variant, shopify_variant_id: "gid://shopify/ProductVariant/#{variant.id}", inventory_item_id: "gid://shopify/InventoryItem/#{variant.id}",
        basis: "created", sku: "sku-#{variant.id}"
      )
    end

    # name => [ the option values, the description, what the variants held,
    # the reason the step had reported, what else was done to the product ]
    records = {
      "worded by the supplier" => [ %w[Regular Deluxe], nil, [ %w[Regular supplier], %w[Deluxe supplier] ] ],
      "lettered and ready" => [ %w[A B], nil, [ %w[A supplier], %w[B supplier] ] ],
      "with Regular and Deluxe from the photos" => [ [ "A", "B (with LED)" ], nil, [ %w[Regular model], %w[Deluxe model] ] ],
      "with colours the description writes" => [ %w[A B], "A: Red dress\nB: Blue dress", [ %w[Regular derived Red model], %w[Regular derived Blue model] ] ],
      "in the shop, a variant of which waits" => [ %w[A B], :lines, [ [], [] ], :missing, ->(spec, prepared) { spec.link(prepared, prepared.variants.order(:id).first) } ],
      "with a person's edition" => [
        %w[A B], :lines, [ [], %w[B supplier] ], nil,
        ->(_spec, prepared) { prepared.variants.order(:id).first.tap { |variant| variant.correct("edition" => "Limited") }.save! }
      ],
      "that waits with a model's colours in doubt" => [ %w[A B], nil, [ %w[Regular derived Red model], %w[Regular derived Blue model] ], :unconfirmed ],
      "that waits with letters and a doubt" => [ [ "Black pantyhose", "Bareleg" ], :lines, [ %w[A derived], %w[B derived] ], :unconfirmed ]
    }.freeze

    def left(name, record)
      values, text, held, review, change = record
      left_by_3d52fd6(pair(values, description: text == :lines ? description : text), held, digest: digests_3d52fd6.fetch(name), review: review && public_send(review)) do |prepared|
        change&.call(self, prepared)
      end
    end

    records.each do |name, record|
      it "makes nothing due for a listing #{name}, and asks nobody" do
        prepared = left(name, record)
        requests = openai_requests.size
        held = rows(prepared)

        expect(digest(prepared)).to eq(digests_3d52fd6.fetch(name))
        expect(due(prepared)).to be_nil
        expect(prepare(prepared.reload).ran).to be_empty
        expect(openai_requests.size).to eq(requests)
        expect(rows(prepared)).to eq(held)
      end
    end

    # M1 of the review: its colours are held, so it is not asked for the
    # order; a run that comes for another cause drops none of them.
    it "leaves a listing that waits with a model's colours in doubt as it is, also on a later run without a colour" do
      name = "that waits with a model's colours in doubt"
      prepared = left(name, records.fetch(name))
      expect(Imports::VariantEvidence.new.counts).to have_attributes(waiting: 1, pending: 0)

      AiResult.delete_all
      stub_model("Pair")
      prepare(prepared.reload, force: %w[variant_values])
      expect(rows(prepared).map { |row| row.first(2) }).to eq([ %w[Regular Red], %w[Regular Blue] ])
      expect(prepared.reload.state).to eq("review")
      expect(review_codes(prepared)).to eq(%w[variant_values_unconfirmed])
    end

    it "works on no listing that was joined into a product of the shop" do
      prepared = left("lettered and ready", records.fetch("lettered and ready"))
      prepared.update_columns(hold: "joined")
      step(prepared).update_columns(input_fingerprint: "another input")

      expect(due(prepared)).to be_nil
    end

    # What this change asks again, once: a listing not in the shop that
    # waits because of its variants and has an option of versions that holds
    # nothing. Its record is the lettered listing's: what a variant holds is
    # no part of the input.
    it "asks a waiting listing whose versions hold nothing once, with the present question, and then nobody" do
      prepared = left_by_3d52fd6(pair(%w[A B]), [ [], [] ], digest: digests_3d52fd6.fetch("lettered and ready"), review: missing)
      expect(digest(prepared)).to eq(digests_3d52fd6.fetch("lettered and ready"))
      expect(prepared.state).to eq("review")
      expect(due(prepared)).to eq("variant_values")

      AiResult.delete_all
      stub_model("Pair", {}, "A" => { "edition" => "Naughty" }, "B" => { "edition" => "Bikini" })
      requests = variant_requests.size
      files = prepared.images.order(:position).each_with_index.to_h { |image, index| [ image.product_image_id, "photo #{index + 1} of the listing" ] }
      prepare(prepared.reload, workspaces: workspaces_with(files: files))

      expect(variant_requests.size).to eq(requests + 1)
      expect(rows(prepared).map(&:first)).to eq(%w[Naughty Bikini])
      expect(prepared.reload.state).to eq("ready")
      expect(due(prepared)).to be_nil
      expect(prepare(prepared.reload).ran).to be_empty
      expect(variant_requests.size).to eq(requests + 1)
    end

    it "asks a listing again no second time where the present question left it waiting" do
      stub_model("Pair") { openai_http(openai_refusal) }
      prepared = run(pair(%w[A B]))

      expect(review_codes(prepared)).to include("variant_values_missing")
      # Only the shape before #116 holds, which is this run's: no older one.
      expect(step_of(prepared).alternate_fingerprints).to eq([ digest(prepared, "2026-12-23.1", unseen: true) ])
      expect(due(prepared)).to be_nil
    end

    # Older than #96: BF asks it once, whatever came after.
    it "still asks a waiting listing whose record is older than #96 and whose description leaves a line" do
      prepared = left_by_3d52fd6(pair(%w[A B], description: description), [ [], [] ], digest: digests_3d52fd6.fetch("older than #96"), review: missing)

      expect(digest(prepared, "2026-12-15.1", description: false)).to eq(digests_3d52fd6.fetch("older than #96"))
      expect(due(prepared)).to eq("variant_values")
    end
  end

  # The owner, 2026-12-21 (#96, BB, and on it: "bei 'A: regular' und 'B:
  # deluxe' will ich bei uns schon regular/deluxe sehen. Aber wenn da jetzt
  # A:Tokomaki, B:Sufolaki ist, dann soll er stattdessen nur A/B
  # verwenden"): the supplier's own wording stands, read by code, in the
  # option values after a letter and in the description's labelled lines.
  describe "the supplier's own wording after a letter (owner, 2026-12-21)" do
    let(:richer) { { "base" => "scenic", "backdrop" => "yes", "exceeds" => [ 1 ] } }

    def pair(values, description: nil, external_id: values.join("-").parameterize, **changes)
      listing(studio: "Some Studio", character: "Pair", external_id: external_id, description: description,
              variants: values.each_with_index.map { |value, index| [ "v#{index}", { "Version" => value } ] }, **changes)
    end

    def editions(prepared) = rows(prepared).map(&:first)
    def edition_origins(prepared) = origins(prepared).map { |origin| origin["edition"] }
    def draft_refusal(prepared) = Imports::Automation::DraftCheck.new(since: Date.new(2026, 12, 1)).refusal(prepared.reload, nil)&.code

    describe "in the option values" do
      it "reads \"A: Regular\" / \"B: Deluxe\" as Regular and Deluxe, the supplier's, and asks nobody" do
        stub_model("Pair", {}, "B: Deluxe" => richer)
        prepared = run(pair([ "A: Regular", "B. Deluxe ver." ]))

        expect(variant_requests).to be_empty
        expect(editions(prepared)).to eq(%w[Regular Deluxe])
        expect(edition_origins(prepared)).to eq(%w[supplier supplier])
        expect(prepared.state).to eq("ready")
        expect(draft_refusal(prepared)).not_to eq("variant_values_from_model")
      end

      it "reads \"A: Regular\" beside \"B: Pink\" as a mixed option, as \"Regular\" beside \"Pink\"" do
        stub_model("Ruri & Hiyoko", "A: Regular" => { "colour" => "White" })
        prepared = run(listing(studio: "WeArtDoing Studio", character: "Ruri & Hiyoko", variants: [ [ "regular", { "Version" => "A: Regular" } ], [ "pink", { "Version" => "B: Pink" } ] ]))

        expect(rows(prepared).map { |row| row.first(2) }).to eq([ %w[Regular White], %w[Regular Pink] ])
        expect(origins(prepared)).to eq([ { "edition" => "supplier", "color" => "model" }, { "edition" => "derived", "color" => "supplier" } ])
        expect(openai_images(variant_requests.sole).size).to eq(2)
        expect(variant_options_compared(variant_requests.sole)).to be_empty
      end

      it "reads \"A: With LED\" / \"B: No LED\" as the shop's With LED and No LED: no option of versions, asked about nothing" do
        stub_model("Pair")
        prepared = run(pair([ "A: With LED", "B: No LED" ]))

        expect(variant_requests).to be_empty
        expect(editions(prepared)).to eq([ "With LED", "No LED" ])
        expect(edition_origins(prepared)).to eq(%w[supplier supplier])
      end

      # A first proposal only (review of #96, BB): what a variant holds
      # stays, whenever the step runs.
      it "reads again what it read, asking nobody, where the variants hold what the labels read" do
        stub_model("Pair")
        prepared = run(pair([ "A: Regular", "B: Deluxe" ]))
        requests = variant_requests.size
        prepare(prepared.reload, force: %w[variant_values])

        expect(variant_requests.size).to eq(requests)
        expect(editions(prepared)).to eq(%w[Regular Deluxe])
        expect(edition_origins(prepared)).to eq(%w[supplier supplier])
      end

      it "keeps the letters the variants hold, as before the labels were filler" do
        stub_model("Pair")
        prepared = run(pair([ "A: Regular", "B: Deluxe" ], external_id: "held-letters"))
        prepared.variants.order(:id).zip(%w[A B]).each { |variant, letter| variant.update_columns(edition: letter) }
        prepare(prepared.reload, force: %w[variant_values])

        expect(editions(prepared)).to eq(%w[A B])
        expect(edition_origins(prepared)).to eq(%w[supplier supplier])
      end

      it "keeps a colour a variant holds where the label reads another" do
        stub_model("Pair", "A: Pink" => { "colour" => "Red" }, "B: Blue" => { "colour" => "Blue" })
        prepared = run(pair([ "A: Pink", "B: Blue" ], external_id: "held-colour"))
        expect(rows(prepared).map { |row| row[1] }).to eq(%w[Pink Blue])

        prepared.variants.order(:id).first.update_columns(color: "Red")
        AiResult.delete_all
        prepare(prepared.reload, force: %w[variant_values])
        expect(rows(prepared).map { |row| row[1] }).to eq(%w[Red Blue])
      end

      it "keeps the other variant's edition where a person set one, and leaves the shop's variant alone" do
        stub_model("Pair")
        prepared = run(pair([ "A: Regular", "B: Deluxe" ], external_id: "person"))
        Imports::Decisions.new(prepared, by: "owner@example.com").correct_variant(prepared.variants.order(:id).first, "edition" => "Limited")
        prepare(prepared.reload, force: %w[variant_values])
        expect(editions(prepared)).to eq(%w[Limited Deluxe])

        in_shop = run(pair([ "A: Regular", "B: Deluxe" ], external_id: "in-shop"))
        first = in_shop.variants.order(:id).first
        first.update_columns(edition: "A")
        shop = in_shop.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{in_shop.id}", origin: "created", linked_by: "owner@example.com")
        shop.shop_variants.create!(prepared_variant: first, shopify_variant_id: "gid://shopify/ProductVariant/1", inventory_item_id: "gid://shopify/InventoryItem/1", basis: "created", sku: "x-1")
        prepare(in_shop.reload, force: %w[variant_values])
        expect(editions(in_shop)).to eq(%w[A Deluxe])
      end

      it "keeps \"A: Tokomaki\" / \"B: Sufolaki\" as before: not read, compared, and lettered as the supplier wrote them where the photos show the same scope" do
        stub_model("Pair")
        prepared = run(pair([ "A: Tokomaki", "B: Sufolaki" ]))

        expect(variant_options_compared(variant_requests.sole)).to eq([ 1 ])
        expect(editions(prepared)).to eq(%w[A B])
        expect(edition_origins(prepared)).to eq(%w[supplier supplier])
      end
    end

    describe "in the description" do
      let(:worded) { "FNC Select – Artistry in every detail.\nA: Regular version\nB: Deluxe version\nPrice:239USD/349USD" }

      it "makes \"A\" / \"B\" Regular and Deluxe where every version is worded so, the supplier's, with no question and no comparison" do
        stub_model("Pair", {}, "A" => richer)
        prepared = run(pair(%w[A B], description: worded))

        expect(variant_requests).to be_empty
        expect(editions(prepared)).to eq(%w[Regular Deluxe])
        expect(edition_origins(prepared)).to eq(%w[supplier supplier])
        expect(reason(prepared, "variant_values_proposed")["detail"]).to eq("Version: \"A\" → edition Regular, \"B\" → edition Deluxe; as the description words them (lines 1, 2).")
        expect(prepared.state).to eq("ready")
        expect(draft_refusal(prepared)).not_to eq("variant_values_from_model")
      end

      it "reads each label form, and a value with a letter before a parenthesis" do
        {
          "Version A: Regular\nVersion B: Exclusive" => %w[Regular Exclusive], "A ver.: Regular\nB ver.: Deluxe edition" => %w[Regular Deluxe],
          "- A) Regular\n- B) EX" => %w[Regular Exclusive]
        }.each_with_index do |(description, wanted), index|
          stub_model("Pair")
          prepared = run(pair([ "A", "B (with LED)" ], description: description, external_id: "form-#{index}"))

          expect(variant_requests).to be_empty, description
          expect(editions(prepared)).to eq(wanted), description
        end
      end

      it "reads nothing where a line has more words, a version is not worded, two are the same, a letter is worded twice apart, or the words are no entry" do
        [
          "A: Regular version\nB: Deluxe version with LED base", "A: Regular version", "A: Regular\nB: Regular",
          "A: Regular\nA: Deluxe\nB: Exclusive", "A: Tokomaki version\nB: Sufolaki version", "A: Regular\nB: B", "A: Regular\nB: Combo"
        ].each_with_index do |description, index|
          AiResult.delete_all
          stub_model("Pair", {}, "B" => richer)
          prepared = run(pair(%w[A B], description: description, external_id: "refused-#{index}"))

          expect(variant_options_compared(variant_requests.last)).to eq([ 1 ]), description
          expect(editions(prepared)).to eq(%w[Regular Deluxe]), description
          expect(edition_origins(prepared)).to eq(%w[model model]), description
        end
      end

      it "leaves an option alone one of whose variants holds a letter, a person's edition, or is the shop's" do
        stub_model("Pair")
        lettered = run(pair(%w[A B], external_id: "lettered"))
        expect(editions(lettered)).to eq(%w[A B])

        lettered.supplier_product.update_columns(description: worded)
        prepare(lettered.reload, force: %w[variant_values])
        expect(editions(lettered)).to eq(%w[A B])

        stub_model("Pair", {}, "B" => richer.merge("identified_by" => "unclear"))
        by_person = run(pair(%w[A B], external_id: "person"))
        Imports::Decisions.new(by_person, by: "owner@example.com").correct_variant(by_person.variants.first, "edition" => "Limited")
        by_person.supplier_product.update_columns(description: worded)
        prepare(by_person.reload, force: %w[variant_values])
        expect(editions(by_person)).to eq(%w[Limited B])
      end

      it "gives a set beside worded versions the edition Combo from the model, and the versions the supplier's words" do
        stub_model("Trio", "A+B set" => { "edition" => "Combo", "combines" => [ 1, 2 ] })
        prepared = run(pair([ "A", "B", "A+B set" ], description: worded))

        expect(variant_options_compared(variant_requests.sole)).to be_empty
        expect(editions(prepared)).to eq(%w[Regular Deluxe Combo])
        expect(edition_origins(prepared)).to eq(%w[supplier supplier model])
      end
    end
  end

  # A deploy over what the code of 72f0eb9 recorded (#116): the digests of
  # the step's input as that code took them (rule 2026-12-23.1), computed
  # with that code and written down here before two options were put
  # together. Nothing becomes due but the waiting listings the rule serves,
  # once, and nobody is asked.
  describe "a deploy over the records of 72f0eb9" do
    let(:digests_72f0eb9) do
      {
        "the issue's, waiting" => "2174d83dfa77ce061a501b3f3aa83897d0e71b23b27b17d240991849d8a1d0fb",
        "the issue's, waiting with a doubt nobody accepted" => "2174d83dfa77ce061a501b3f3aa83897d0e71b23b27b17d240991849d8a1d0fb",
        "the issue's, waiting, one variant with an edition of the model's" => "2174d83dfa77ce061a501b3f3aa83897d0e71b23b27b17d240991849d8a1d0fb",
        "the issue's, every edition a person's, waiting" => "9f02fcd1eea7f3c19bfabf9534fc475142643a6b6eaaccfdcdf46044cf83deec",
        "the issue's, every edition a person's, ready" => "9f02fcd1eea7f3c19bfabf9534fc475142643a6b6eaaccfdcdf46044cf83deec",
        "the issue's, in the shop" => "2c7c690c8796ecf89029b4d0bae3f731ef5f891acac911dc8b5d0561439ea886",
        "with two tiers, waiting" => "b3b86b84966c409c8a9b503dd4eff60f3dcb8a70ca61e585267696d5ecd5aa00",
        "with the lighting beside two figures, waiting" => "6c94d0856d6ec0056b46998cb03d0f5d3d9df24dce209ee9566173ad58b3d303",
        "with three options, waiting" => "8c4d0095e8c7fe821004cd9aee2e958104c4f473c4c08ed3c1ffa6934c7d40e4",
        "with an extra in three choices, waiting" => "e5d71796bed2b88b134cef2c8697ac7488df4b755ac5a329596e584571135796",
        "with one option of letters, waiting" => "a0e24a8bd7340929153b76afdc12a07fb52f02edbc2bbdcbcee40d83204e5de0",
        "with one option of letters, ready" => "a0e24a8bd7340929153b76afdc12a07fb52f02edbc2bbdcbcee40d83204e5de0",
        "the issue's, waiting, bare letters on all six" => "2174d83dfa77ce061a501b3f3aa83897d0e71b23b27b17d240991849d8a1d0fb"
      }
    end

    let(:missing) { { "code" => "variant_values_missing", "detail" => "Variant \"No | Kim Dokja\": DLC and Version each give an edition; a variant has one." } }
    let(:unconfirmed) { { "code" => "variant_values_unconfirmed", "detail" => "The model was not sure of \"Extra Kim Dokja Bust\" (DLC) (medium)." } }
    let(:owner) { "owner@example.com" }

    before { store_shop_values(editions: [ "Exclusive B", "Exclusive Combo" ], colours: [], scales: []) }

    def context_of(prepared) = Imports::Context.new(prepared: prepared.reload, product: prepared.supplier_product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil)
    def step_of(prepared) = Imports::Steps::ProposeVariantValues.new(context_of(prepared))
    def due(prepared) = Imports::Pipeline.new(prepared.reload, ai_blocker: nil).due_step
    def editions(prepared) = prepared.variants.reload.order(:id).map(&:edition)

    # The rows of a listing with several options: every combination, the
    # first option's values outermost.
    def combined(options, external_id: "record")
      names = options.keys
      rows = options.values.reduce([ [] ]) { |all, texts| all.product(texts).map(&:flatten) }
      listing(studio: "Utopia Studio", character: "Kim Dokja & Yoo Joonghyuk", external_id: external_id,
              variants: rows.each_with_index.map { |texts, index| [ "v#{index}", names.zip(texts).to_h ] })
    end

    def link_all(prepared)
      shop = prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{prepared.id}", origin: "created", linked_by: owner)
      prepared.variants.order(:id).each do |variant|
        shop.shop_variants.create!(
          prepared_variant: variant, shopify_variant_id: "gid://shopify/ProductVariant/#{variant.id}", inventory_item_id: "gid://shopify/InventoryItem/#{variant.id}",
          basis: "created", sku: "sku-#{variant.id}"
        )
      end
    end

    def set_all(prepared, names)
      prepared.variants.order(:id).zip(names).each { |variant, name| variant.tap { |row| row.correct("edition" => name) }.save! }
    end

    issue = { "DLC" => [ "No", "Extra Kim Dokja Bust" ], "Version" => [ "Kim Dokja", "Yoo Joonghyuk", "Both" ] }.freeze
    chosen = [ "Regular A", "Regular B", "Combo", "Exclusive A", "Exclusive B", "Exclusive Combo" ].freeze
    let(:chosen) { chosen }

    # name => [ the options, what each variant held ([ edition, its origin ];
    # nothing where one is given for none), the reason the step had
    # reported, what else was done to the product ]
    records = {
      "the issue's, waiting" => [ issue, [], :missing ],
      "the issue's, waiting with a doubt nobody accepted" => [ issue, [], :unconfirmed ],
      "the issue's, waiting, one variant with an edition of the model's" => [ issue, [ %w[Limited model] ], :missing ],
      "the issue's, every edition a person's, waiting" => [ issue, [], :missing, ->(spec, prepared) { spec.set_all(prepared, chosen) } ],
      "the issue's, every edition a person's, ready" => [ issue, [], nil, ->(spec, prepared) { spec.set_all(prepared, chosen) } ],
      "the issue's, in the shop" => [ issue, [], :missing, ->(spec, prepared) { spec.link_all(prepared) } ],
      "with two tiers, waiting" => [ { "DLC" => [ "No", "Extra Bust" ], "Edition" => %w[Regular EX] }, [], :missing ],
      "with the lighting beside two figures, waiting" => [ { "LED" => [ "No LED", "With LED" ], "Version" => [ "Kim Dokja", "Yoo Joonghyuk" ] }, [], :missing ],
      "with three options, waiting" => [ issue.merge("Base" => %w[Round Square]), [], :missing ],
      "with an extra in three choices, waiting" => [ { "DLC" => [ "None", "Bust head", "Bust torso" ], "Version" => [ "Kim Dokja", "Yoo Joonghyuk" ] }, [], :missing ],
      "with one option of letters, waiting" => [ { "Version" => %w[A B] }, [], :missing ],
      "with one option of letters, ready" => [ { "Version" => %w[A B] }, [ %w[A supplier], %w[B supplier] ], nil ],
      # What a variant holds is no part of the input: the digest is that of the listing that waits.
      "the issue's, waiting, bare letters on all six" => [ issue, %w[A A A B B B].map { |letter| [ letter, "derived" ] }, :missing ]
    }.freeze

    # The product as 72f0eb9 left it: what its variants hold, the reason the
    # step reported, the step's record with this digest, every other
    # step's taken on that state. A variant without an edition has no SKU.
    def left(record, digest:)
      options, held, review, change = record
      product = combined(options)
      photos = product.images.order(:position).each_with_index.to_h { |image, index| [ image.id, "photo #{index + 1} of the listing" ] }
      stub_model("Kim Dokja & Yoo Joonghyuk")
      prepared = prepare(product, workspaces: workspaces_with(files: photos)).prepared
      prepared.variants.order(:id).each_with_index do |variant, index|
        edition, origin = held[index]
        variant.update_columns(edition: edition, color: nil, sku: (variant.sku if edition), unresolved_options: [],
                               field_origins: variant.field_origins.except("edition", "color", *("sku" unless edition)).merge({ "edition" => origin }.compact))
      end
      change&.call(self, prepared)
      context = context_of(prepared)
      Imports::Pipeline::STEPS.each do |klass|
        record = prepared.steps.find_by(name: klass.step_name) or next
        record.update_columns(input_fingerprint: klass.step_name == "variant_values" ? (digest || klass.new(context).fingerprint) : klass.new(context).fingerprint)
      end
      step(prepared).update_columns(result: { "review" => [ review && public_send(review) ].compact })
      Imports::State.refresh!(prepared.reload)
      prepared
    end

    let(:records) { records }

    def left_by_72f0eb9(name) = left(records.fetch(name), digest: digests_72f0eb9.fetch(name))

    # The input in the shape of the rule before #116, each option read by itself.
    def digest_before(prepared)
      step = step_of(prepared)
      Imports::Fingerprint.digest(step.send(:shape, "2026-12-23.1", scope: true, description: true, read: step.send(:unpaired), unseen: true))
    end

    it "has a digest of 72f0eb9 for every record" do
      expect(digests_72f0eb9.keys).to eq(records.keys)
    end

    it "names the rule's version in the step's input, another than the one before the two options were put together" do
      prepared = left_by_72f0eb9("the issue's, waiting")

      expect(Imports::VariantProposal::VERSION).to eq("2026-12-23.2")
      expect(Imports::VariantProposal::VERSION_BEFORE_PAIR).to eq("2026-12-23.1")
      expect(step_of(prepared).input.fetch("rule")).to eq("2026-12-23.2")
    end

    # Review of #116, 7. The code before lettered one option where the other
    # gave nothing: bare letters on every variant. The rule gives a first
    # proposal only: it leaves them and the listing is counted. Where the
    # step runs again, the listing is read option by option as before, and
    # the sentence says why the two were not put together and what a
    # person does.
    it "leaves bare letters the code before gave all six variants, counts the listing, and says what a person does" do
      prepared = left_by_72f0eb9("the issue's, waiting, bare letters on all six")

      expect(Imports::VariantEvidence.new.counts).to have_attributes(waiting: 1, pairs: 0, set: 0, held: 1)
      expect(step_of(prepared).read_again).to be_nil
      expect(editions(prepared)).to eq(%w[A A A B B B])

      # Read again without an answer: the sentence is there too.
      stub_model("Kim Dokja & Yoo Joonghyuk") { openai_http(openai_refusal) }
      AiResult.delete_all
      prepare(prepared.reload, force: %w[variant_values])
      expect(reason(prepared, "variant_values_missing")["detail"]).to include(
        "the variant \"No | Kim Dokja\" already has the edition \"A\" from an earlier run, which this rule does not replace. Set the edition of each variant yourself."
      )
      expect(editions(prepared) & chosen).to be_empty

      prepared.variants.order(:id).zip(%w[A A A B B B]).each { |variant, letter| variant.update_columns(edition: letter, field_origins: variant.field_origins.merge("edition" => "derived")) }
      AiResult.delete_all
      stub_model("Kim Dokja & Yoo Joonghyuk")
      prepare(prepared.reload, force: %w[variant_values])

      expect(step(prepared).details).not_to have_key("paired")
      expect(editions(prepared) & chosen).to be_empty
      expect(reason(prepared, "variant_values_missing")["detail"]).to include(
        "The options \"DLC\" and \"Version\" were not combined into editions such as \"Regular A\": the variant \"No | Kim Dokja\" already has the edition \"A\" " \
        "from an earlier run, which this rule does not replace. Set the edition of each variant yourself."
      )
      expect(prepared.reload.state).to eq("review")
    end

    # The listings the two options would be put together for, but for what
    # a variant holds from an earlier run: counted, never due.
    held_back = [ "the issue's, waiting, one variant with an edition of the model's", "the issue's, waiting, bare letters on all six" ].freeze

    (records.keys - [ "the issue's, waiting", "the issue's, every edition a person's, waiting" ]).each do |name|
      it "makes nothing due for a listing #{name}, and asks nobody" do
        prepared = left_by_72f0eb9(name)
        requests = openai_requests.size
        held = rows(prepared)
        state = prepared.state

        expect(digest_before(prepared)).to eq(digests_72f0eb9.fetch(name))
        expect(due(prepared)).to be_nil
        expect(prepare(prepared.reload).ran).to be_empty
        expect(openai_requests.size).to eq(requests)
        expect(rows(prepared)).to eq(held)
        expect(prepared.reload.state).to eq(state)
        expect(Imports::VariantEvidence.new.counts).to have_attributes(pairs: 0, set: 0, held: held_back.include?(name) ? 1 : 0)
      end
    end

    it "reads the issue's listing that waits once more, by code: every variant gets its edition, nobody is asked, and it is not due again" do
      prepared = left_by_72f0eb9("the issue's, waiting")
      requests = openai_requests.size
      expect(prepared.state).to eq("review")
      expect(digest_before(prepared)).to eq(digests_72f0eb9.fetch("the issue's, waiting"))
      expect(Imports::VariantEvidence.new.counts).to have_attributes(waiting: 1, pending: 0, pairs: 1, set: 0, held: 0)
      expect(due(prepared)).to eq("variant_values")

      expect(prepare(prepared.reload).ran).to include("variant_values")

      expect(openai_requests.size).to eq(requests)
      expect(editions(prepared)).to eq(chosen)
      expect(prepared.variants.map { |variant| variant.origin_of("edition") }.uniq).to eq(%w[derived])
      expect(prepared.reload.state).to eq("ready")
      expect(due(prepared)).to be_nil
      expect(prepare(prepared.reload).ran).to be_empty
      expect(step(prepared).input_fingerprint).to eq(step_of(prepared).fingerprint)
    end

    # The record was taken with the person's editions and reports the gap
    # of the two options all the same, as the code before #116 did. The
    # state leaves the gap out (Imports::State), and the step is read once
    # more whatever the state shows meanwhile.
    it "reads a listing once more whose every edition a person set and whose record still reports the gap, by code, and the state does not come and go" do
      prepared = left_by_72f0eb9("the issue's, every edition a person's, waiting")
      requests = openai_requests.size
      expect(digest_before(prepared)).to eq(digests_72f0eb9.fetch("the issue's, every edition a person's, waiting"))

      3.times do
        Imports::State.refresh!(prepared.reload)
        expect(prepared.state).to eq("ready")
        expect(due(prepared)).to eq("variant_values")
      end
      expect(step(prepared).reasons("review").map { |entry| entry["code"] }).to eq(%w[variant_values_missing])
      expect(Imports::VariantEvidence.new.counts).to have_attributes(pairs: 0, set: 0)

      expect(prepare(prepared.reload).ran).to include("variant_values")

      expect(openai_requests.size).to eq(requests)
      expect(editions(prepared)).to eq(chosen)
      expect(prepared.variants.map { |variant| variant.origin_of("edition") }.uniq).to eq(%w[manual])
      expect(step(prepared).reasons("review")).to be_empty
      expect(prepared.reload.state).to eq("ready")
      expect(due(prepared)).to be_nil
    end

    it "leaves the record of a product in the shop alone, also where a person set every edition and it reports the gap" do
      prepared = left_by_72f0eb9("the issue's, in the shop")
      set_all(prepared, chosen)
      held = rows(prepared).map { |row| row.first(3) }

      expect(step_of(prepared).read_again).to be_nil
      prepare(prepared.reload, force: %w[variant_values])
      expect(rows(prepared).map { |row| row.first(3) }).to eq(held)
      expect(prepared.variants.map { |variant| variant.origin_of("edition") }.uniq).to eq(%w[manual])
      expect(step(prepared).details).not_to have_key("paired")
    end
  end

  # #116, the plan's second part: what the options read is no reason to
  # wait where a person set the variants, and the wait ends with their
  # decision, before the run it queues.
  describe "a person's editions end the wait (#116)" do
    let(:owner) { "owner@example.com" }
    let(:named) do
      listing(studio: "Dragon Studio", character: "Messmer", variants: [
        [ "one", { "Version" => "Deluxe", "Type" => "Naughty" } ], [ "two", { "Version" => "Regular", "Type" => "Bikini" } ]
      ])
    end
    # Nothing here is read by code: the model is asked, and both options
    # end as letters.
    let(:unnamed) do
      listing(studio: "Dragon Studio", character: "Messmer", variants: [
        [ "one", { "Pose" => "Standing", "Outfit" => "Tokomaki" } ], [ "two", { "Pose" => "Sitting", "Outfit" => "Sufolaki" } ]
      ])
    end

    let(:scaled) do
      listing(studio: "Dragon Studio", character: "Messmer", scale: "1:6/1:4", variants: [
        [ "one", { "Version" => "Deluxe", "Type" => "Naughty", "Scale" => "1:4" } ], [ "two", { "Version" => "Regular", "Type" => "Bikini", "Scale" => "1:6" } ]
      ])
    end

    def set(prepared, editions)
      prepared.variants.order(:id).zip(editions).each do |variant, edition|
        Imports::Decisions.new(prepared.reload, by: owner).correct_variant(variant, "edition" => edition) if edition
      end
      prepared.reload
    end

    def editions(prepared) = prepared.variants.reload.order(:id).map(&:edition)

    # The likely defect of the plan: the gap came from the options' readings
    # whatever the variants held, so a person could not end it.
    it "ends where code reads both options by name: a person's editions stand, and the run says so" do
      stub_model("Messmer")
      prepared = run(named)
      expect(review_codes(prepared)).to eq(%w[variant_values_missing sku_not_unique])

      set(prepared, %w[Limited Naughty])
      prepare(prepared)

      expect(prepared.reload.state).to eq("ready")
      expect(step(prepared).reasons("review")).to be_empty
      expect(editions(prepared)).to eq(%w[Limited Naughty])
      expect(origins(prepared)).to eq([ { "edition" => "manual" } ] * 2)
      expect(prepared.variants.order(:id).map(&:sku)).to eq(%w[dragon-studio-messmer-limited dragon-studio-messmer-naughty])
      expect(variant_requests).to be_empty
    end

    # An extra that is there or not beside the names of two figures and
    # both: "Both" is read by code as the set, so its two variants kept the
    # gap when the run had read the person's edition of every variant. A
    # record taken before this rule holds, and its step is a person's to run.
    it "ends for an extra beside two figures and both, also for a record that was taken with the editions" do
      extra = [ "Extra Bust", "No" ]
      stub_model("Messmer", "Extra Bust" => { "edition" => "Bonus" }, "No" => {}, "Messmer" => {}, "Rossi" => {})
      product = listing(studio: "Dragon Studio", character: "Messmer", variants: [ "Messmer", "Rossi", "Both" ].product(extra).each_with_index.map { |(figure, dlc), index|
        [ "v#{index}", { "DLC" => dlc, "Version" => figure } ]
      })
      prepared = run(product)
      expect(review_codes(prepared)).to include("variant_values_missing")

      chosen = [ "Exclusive A", "Regular A", "Exclusive B", "Regular B", "Exclusive Combo", "Combo" ]
      set(prepared, chosen)
      prepare(prepared)
      expect(prepared.reload.state).to eq("ready")
      expect(review_codes(prepared)).to be_empty

      gap = [ { "code" => "variant_values_missing", "detail" => "Variant \"Both / No\": DLC and Version each give an edition; a variant has one." } ]
      step(prepared).then { |record| record.update_columns(result: record.result.merge("review" => gap)) }
      Imports::State.refresh!(prepared.reload)
      expect(prepared.state).to eq("review")

      expect(prepare(prepared, force: [ "variant_values" ]).ran).to include("variant_values")
      expect(prepared.reload.state).to eq("ready")
      expect(editions(prepared)).to eq(chosen)
    end

    it "does not end for editions a person emptied, neither with the decision nor after the run" do
      stub_model("Messmer")
      prepared = run(scaled)
      set(prepared, %w[Limited Naughty])
      prepare(prepared)
      expect(prepared.reload.state).to eq("ready")

      set(prepared, [ "", "" ])
      expect(prepare(prepared).ran).to include("variant_values")
      expect(editions(prepared)).to all(be_blank)
      expect(prepared.reload.state).to eq("review")
      expect(review_codes(prepared)).to include("variant_values_missing")
    end

    it "keeps waiting with the decision where a person emptied the editions before the run read any" do
      stub_model("Messmer")
      prepared = run(scaled)
      set(prepared, %w[Limited Naughty])
      set(prepared, [ "", "" ])

      expect(review_codes(prepared)).to include("variant_values_missing")
      expect(prepared.state).to eq("review")
    end

    # The variants' gap goes with the decision. The SKUs the variants could
    # not get without an edition are the step identity's, which the queued
    # run writes: its reason stands until then, and so the product is not
    # ready before it has them.
    it "takes the variants' gap away with the decision, and leaves the SKUs' reason to the run that writes them" do
      stub_model("Messmer")
      prepared = run(named)

      set(prepared, [ "Limited", nil ])
      expect(review_codes(prepared)).to eq(%w[variant_values_missing sku_not_unique])
      set(prepared, [ nil, "Naughty" ])
      expect(review_codes(prepared)).to eq(%w[sku_not_unique])
      expect(prepared.state).to eq("review")
      expect(step(prepared).reasons("review").map { |entry| entry["code"] }).to eq(%w[variant_values_missing])

      # Handed back before the run: the gap is the record's again.
      Imports::Decisions.new(prepared.reload, by: owner).unlock("edition", variant: prepared.variants.order(:id).first)
      expect(review_codes(prepared)).to eq(%w[variant_values_missing sku_not_unique])
      set(prepared, [ "Bikini", nil ])
      expect(review_codes(prepared)).to eq(%w[sku_not_unique])

      expect(prepare(prepared).ran).to include("variant_values", "identity")
      expect(prepared.reload.state).to eq("ready")
      expect(editions(prepared)).to eq(%w[Bikini Naughty])
    end

    it "is ready with the decision where nothing else waits: the scales tell the SKUs apart" do
      stub_model("Messmer")
      prepared = run(scaled)
      expect(review_codes(prepared)).to eq(%w[variant_values_missing])
      expect(prepared.variants.order(:id).map(&:sku)).to eq(%w[dragon-studio-messmer-1-to-4 dragon-studio-messmer-1-to-6])

      set(prepared, %w[Limited Naughty])
      expect(prepared.state).to eq("ready")
      expect(review_codes(prepared)).to be_empty

      expect(prepare(prepared).ran).to include("variant_values", "identity")
      expect(prepared.reload.state).to eq("ready")
      expect(step(prepared).reasons("review")).to be_empty
      expect(prepared.variants.order(:id).map(&:sku)).to eq(%w[dragon-studio-messmer-limited-1-to-4 dragon-studio-messmer-naughty-1-to-6])
      expect(variant_requests).to be_empty
    end

    it "ends with the decision where the model was asked and both options ended as letters, and asks nobody for it" do
      stub_model("Messmer")
      prepared = run(unnamed)
      expect(reason(prepared, "variant_values_missing")["detail"]).to include("Outfit and Pose each give an edition; a variant has one.")
      requests = openai_requests.size

      set(prepared, %w[Limited Naughty])
      expect(review_codes(prepared)).not_to include("variant_values_missing")
      expect(openai_requests.size).to eq(requests)

      prepare(prepared)
      expect(prepared.reload.state).to eq("ready")
      expect(editions(prepared)).to eq(%w[Limited Naughty])
    end

    # The record stands once the step read what the person set: the state
    # follows it, whatever it says.
    it "follows the step's record once the run read the person's editions" do
      stub_model("Messmer")
      prepared = run(scaled)
      set(prepared, %w[Limited Naughty])
      prepare(prepared)
      record = step(prepared)
      record.update_columns(result: record.result.merge("review" => [ { "code" => "variant_values_missing", "detail" => "The model refused." } ]))

      Imports::State.refresh!(prepared.reload)

      expect(review_codes(prepared)).to eq(%w[variant_values_missing])
      expect(prepared.state).to eq("review")
    end

    it "keeps waiting while one variant is left without a person's edition, and names that variant alone after the run" do
      stub_model("Messmer")
      prepared = run(named)

      set(prepared, [ "Limited", nil ])
      expect(prepared.state).to eq("review")
      expect(review_codes(prepared)).to include("variant_values_missing")

      prepare(prepared)
      expect(prepared.reload.state).to eq("review")
      expect(reason(prepared, "variant_values_missing")["detail"]).to eq(
        "Variant \"Regular | Bikini\": Type and Version each give an edition; a variant has one. " \
        "The options \"Type\" and \"Version\" were not combined into editions such as \"Regular A\": \"Naughty\" (Type) is itself an edition of the shop. " \
        "Set the edition of each variant yourself. " \
        "\"Regular | Bikini\" has no edition, which other variants have."
      )
      expect(editions(prepared)).to eq([ "Limited", nil ])
    end

    it "keeps waiting where a person gave two variants the same edition, and says so after the run" do
      stub_model("Messmer")
      prepared = run(named)

      set(prepared, %w[Limited Limited])
      expect(prepared.state).to eq("review")

      prepare(prepared)
      expect(reason(prepared, "variant_values_missing")["detail"]).to eq("\"Deluxe | Naughty\" and \"Regular | Bikini\" would be alike: Limited / 1:6.")
      expect(editions(prepared)).to eq(%w[Limited Limited])
    end

    it "ends for two options that each give a colour, once a person set the colours and the run read them" do
      stub_model("Messmer")
      prepared = run(listing(studio: "Dragon Studio", character: "Messmer", variants: [
        [ "one", { "Hair" => "Red", "Dress" => "Black" } ], [ "two", { "Hair" => "White", "Dress" => "Blue" } ]
      ]))
      expect(reason(prepared, "variant_values_missing")["detail"]).to include("Dress and Hair each give a colour; a variant has one.")

      prepared.variants.order(:id).zip(%w[Red White]).each { |variant, colour| Imports::Decisions.new(prepared.reload, by: owner).correct_variant(variant, "color" => colour) }
      # The editions are not a person's: the record decides, after the run.
      expect(prepared.reload.state).to eq("review")

      prepare(prepared)
      expect(prepared.reload.state).to eq("ready")
      expect(rows(prepared).map { |row| row.first(2) }).to eq([ %w[Regular Red], %w[Regular White] ])
    end

    it "counts a variant the shop has as it is, and no variant that is left out for its price" do
      stub_model("Messmer")
      product = listing(studio: "Dragon Studio", character: "Messmer", variants: [
        [ "one", { "Version" => "Deluxe", "Type" => "Naughty" } ], [ "two", { "Version" => "Regular", "Type" => "Bikini" } ],
        [ "three", { "Version" => "Exclusive", "Type" => "Limited" } ]
      ])
      product.variants.find_by!(variant_key: "three").update!(full_price: BigDecimal("30"))
      prepared = run(product)
      first, second, third = prepared.variants.order(:id).to_a
      expect(third).to be_excluded
      first.update_columns(edition: "Naughty")
      link = prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7001", origin: "created", linked_by: owner)
      link.shop_variants.create!(prepared_variant: first, shopify_variant_id: "gid://shopify/ProductVariant/7101", inventory_item_id: "gid://shopify/InventoryItem/7201", basis: "created", sku: "sku-7101")

      Imports::Decisions.new(prepared.reload, by: owner).correct_variant(second, "edition" => "Limited")
      expect(review_codes(prepared)).not_to include("variant_values_missing")

      prepare(prepared.reload)
      expect(review_codes(prepared)).not_to include("variant_values_missing")
      expect(editions(prepared)).to eq([ "Naughty", "Limited", nil ])
    end

    it "leaves a doubt that is open behind the gap to the run" do
      stub_model("Messmer")
      prepared = run(named)
      record = step(prepared)
      record.update_columns(result: record.result.merge("details" => record.details.merge("doubted" => { "variants" => %w[one], "unseen" => [] })))

      set(prepared, %w[Limited Naughty])

      expect(prepared.state).to eq("review")
      expect(review_codes(prepared)).to include("variant_values_missing")
    end

    it "leaves every other reason, and the gap of a listing no person set, as they are" do
      stub_model("Messmer")
      prepared = run(scaled)
      prepared.update!(review_note: "Look at the base.")
      Imports::State.refresh!(prepared)
      expect(review_codes(prepared)).to eq(%w[variant_values_missing manual_review])

      set(prepared, %w[Limited Naughty])

      expect(review_codes(prepared)).to eq(%w[manual_review])
      expect(prepared.state).to eq("review")
    end

    it "ends for more values than one question takes, which a person was asked to set" do
      store_shop_values(editions: (1..25).map { |number| "Outfit #{number}" }, colours: shop_colours, scales: shop_scales)
      stub_model("Many")
      prepared = run(listing(studio: "Some Studio", character: "Many", variants: (1..25).map { |number| [ "v#{number}", { "Pose" => "Pose #{number}" } ] }))
      expect(reason(prepared, "variant_values_missing")["detail"]).to include("25 values to read, more than 24: a person sets the variants.")

      set(prepared, [ nil ] + (2..25).map { |number| "Outfit #{number}" })
      prepare(prepared)
      expect(reason(prepared, "variant_values_missing")["detail"]).to include("25 values to read, more than 24")

      set(prepared, [ "Outfit 1" ])
      expect(review_codes(prepared)).not_to include("variant_values_missing")
      prepare(prepared)

      expect(prepared.reload.state).to eq("ready")
      expect(variant_requests).to be_empty
      expect(editions(prepared)).to eq((1..25).map { |number| "Outfit #{number}" })
    end

    it "waits again for a variant the supplier adds later, and for an edition a person hands back" do
      stub_model("Messmer")
      prepared = run(named)
      set(prepared, %w[Limited Naughty])
      prepare(prepared)
      create(:product_variant, product: named, position: 2, variant_key: "three", name: "Exclusive | Limited", options: { "Version" => "Exclusive", "Type" => "Limited" }, full_price: BigDecimal("300"))

      prepare(prepared.reload)
      expect(reason(prepared, "variant_values_missing")["detail"]).to include("Variant \"Exclusive | Limited\": Type and Version each give an edition")
      expect(editions(prepared)).to eq([ "Limited", "Naughty", nil ])

      Imports::Decisions.new(prepared.reload, by: owner).correct_variant(prepared.variants.order(:id).last, "edition" => "Bikini")
      expect(review_codes(prepared)).not_to include("variant_values_missing")
      prepare(prepared)
      expect(prepared.reload.state).to eq("ready")

      Imports::Decisions.new(prepared.reload, by: owner).unlock("edition", variant: prepared.variants.order(:id).first)
      prepare(prepared.reload)
      expect(prepared.reload.state).to eq("review")
      expect(reason(prepared, "variant_values_missing")["detail"]).to include("Variant \"Deluxe | Naughty\": Type and Version each give an edition")
      expect(editions(prepared)).to eq([ nil, "Naughty", "Bikini" ])
    end
  end

  # Owner, 2026-12-23 (#116): "Kim Dokja ohne DLC -> Regular A, Yoo Joon ohne
  # DLC -> Regular B, Kim mit dem BüstenDLC -> exclusive A, Yoo mit
  # BüstenDLC -> exclusive B, combo ohne DLC -> combo, combo mit DLC -> combo
  # (exclusive)". Two options that both give an edition are read by code as
  # a tier and a which-one and put together (Imports::VariantPair, whose
  # words have their examples in variant_pair_spec.rb).
  describe "two options that both give an edition (owner, 2026-12-23, #116)" do
    let(:owner) { "owner@example.com" }
    let(:extra) { [ "No", "Extra Kim Dokja Bust" ] }
    let(:figures) { [ "Kim Dokja", "Yoo Joonghyuk", "Both" ] }
    let(:names) { [ "Regular A", "Regular B", "Combo", "Exclusive A", "Exclusive B", "Exclusive Combo" ] }
    let(:prefix) { "utopia-studio-kim-dokja-yoo-joonghyuk" }

    before { store_shop_values(editions: [ "Exclusive B", "Exclusive Combo", "With DLC", "No DLC" ], colours: [], scales: []) }

    # The tier option's values by the which-one's, in that order: all
    # variants without the extra first.
    def two(tier, which, studio: "Utopia Studio", character: "Kim Dokja & Yoo Joonghyuk", **changes)
      (tier_name, tiers), (which_name, ones) = tier.first, which.first
      variants = tiers.product(ones).each_with_index.map { |(level, one), index| [ "v#{index}", { tier_name => level, which_name => one } ] }
      listing(studio: studio, character: character, variants: variants, **changes)
    end

    def reader(**changes) = two({ "DLC" => extra }, { "Version" => figures }, **changes)
    def editions(prepared) = prepared.variants.reload.order(:id).map(&:edition)
    def edition_origins(prepared) = prepared.variants.reload.order(:id).map { |variant| variant.origin_of("edition") }
    def gap(prepared) = reason(prepared, "variant_values_missing")&.fetch("detail")
    def due(prepared) = Imports::Pipeline.new(prepared.reload, ai_blocker: nil).due_step
    def without_entry(*names) = ShopReference.where(kind: "entry", name: names).delete_all
    def set(prepared, key, edition) = Imports::Decisions.new(prepared.reload, by: owner).correct_variant(prepared.variants.find_by!(variant_key: key), "edition" => edition)

    def add(product, key, options, position:)
      create(:product_variant, product: product, position: position, variant_key: key, name: options.values.join(" | "), options: options, full_price: BigDecimal("300"))
    end

    # A first run while the shop lacks an entry: every variant is there and
    # none has an edition. The entry is back afterwards, for the next run.
    def first_run_without_entry(product = reader)
      without_entry("Exclusive B")
      prepared = run(product)
      expect(editions(prepared).uniq).to eq([ nil ])
      store_shop_values(editions: [ "Exclusive B" ], colours: [], scales: [])
      prepared
    end

    it "makes the issue's listing Regular A, Regular B, Combo, Exclusive A, Exclusive B and the set with the extra, by code alone" do
      stub_model("Kim Dokja & Yoo Joonghyuk")
      prepared = run(reader)

      expect(editions(prepared)).to eq(names)
      expect(edition_origins(prepared).uniq).to eq(%w[derived])
      expect(prepared.variants.order(:id).map(&:color).uniq).to eq([ nil ])
      expect(prepared.variants.order(:id).map(&:name)).to eq(names.map { |name| "#{name} / 1:6" })
      expect(prepared.variants.order(:id).map(&:sku)).to eq(%w[regular-a regular-b combo exclusive-a exclusive-b exclusive-combo].map { |slug| "#{prefix}-#{slug}" })
      expect(prepared.variants.flat_map(&:unresolved_options)).to be_empty
      expect(variant_requests).to be_empty
      expect(prepared.state).to eq("ready")
      expect(review_codes(prepared)).to be_empty
      expect(reason(prepared, "variant_values_proposed")["detail"]).to eq(
        "DLC: \"No\" → Regular, \"Extra Kim Dokja Bust\" → Exclusive; Version: \"Kim Dokja\" → A, \"Yoo Joonghyuk\" → B, \"Both\" → the set, " \
        "lettered in the supplier's order; put together as Regular A, Regular B, Combo, Exclusive A, Exclusive B, Exclusive Combo."
      )
      expect(step(prepared).details).to include("asked" => false, "paired" => %w[DLC Version])
    end

    it "waits neither for the content review nor for model work: nothing is asked and no photo is compared" do
      stub_model("Kim Dokja & Yoo Joonghyuk")
      prepared = run(reader, model: false)

      expect(step_states(prepared)).to include("image_review" => "blocked", "variant_values" => "succeeded")
      expect(editions(prepared)).to eq(names)
      expect(openai_requests).to be_empty
      input = Imports::Steps::ProposeVariantValues.new(
        Imports::Context.new(prepared: prepared.reload, product: prepared.supplier_product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil)
      ).input
      expect(input.keys).to contain_exactly("variants", "prepared", "locked", "rule", "title", "shop")
    end

    it "keeps the prices the supplier states per variant: nothing is added for the extra" do
      stub_model("Kim Dokja & Yoo Joonghyuk")
      product = reader
      product.variants.order(:position).zip([ 300, 310, 580, 340, 350, 650 ]).each { |variant, price| variant.update!(full_price: BigDecimal(price)) }
      prepared = run(product)

      expect(prepared.variants.order(:id).map(&:supplier_price_usd)).to eq([ 300, 310, 580, 340, 350, 650 ].map { |price| BigDecimal(price) })
    end

    describe "the set of a richer tier, as the shop has it" do
      it "is Combo (Exclusive) where the shop has that and no Exclusive Combo, and Exclusive Combo where it has both" do
        store_shop_values(editions: [ "Combo (Exclusive)" ], colours: [], scales: [])
        stub_model("Kim Dokja & Yoo Joonghyuk")
        expect(editions(run(reader)).last).to eq("Exclusive Combo")

        without_entry("Exclusive Combo")
        prepared = run(reader(external_id: "second"))
        expect(editions(prepared).last).to eq("Combo (Exclusive)")
        expect(prepared.variants.order(:id).last.sku).to eq("#{prefix}-2.0-combo-exclusive").or eq("#{prefix}-combo-exclusive")
      end

      it "is Deluxe Combo for Regular and Deluxe beside figures and both" do
        store_shop_values(editions: [ "Deluxe A", "Deluxe B", "Deluxe Combo" ], colours: [], scales: [])
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = run(two({ "Edition" => %w[Regular Deluxe] }, { "Version" => figures }))

        expect(editions(prepared)).to eq([ "Regular A", "Regular B", "Combo", "Deluxe A", "Deluxe B", "Deluxe Combo" ])
        expect(variant_requests).to be_empty
      end
    end

    describe "an entry the shop lacks" do
      it "is named with its variant and what to do, and no variant gets an edition; created and read, every variant gets one" do
        without_entry("Exclusive Combo")
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = run(reader)

        expect(gap(prepared)).to eq(
          "The shop has no edition \"Exclusive Combo\", which the variant \"Extra Kim Dokja Bust | Both\" would get (\"Both\" with \"Extra Kim Dokja Bust\"). " \
          "Create the edition \"Exclusive Combo\" in Shopify and read the shop's entries again, or set the edition of this variant yourself. " \
          "The variants of this listing get these editions together: until then none has one."
        )
        expect(editions(prepared)).to eq([ nil ] * 6)
        expect(prepared.variants.order(:id).last.unresolved_options).to eq([ { "name" => "DLC", "value" => "Extra Kim Dokja Bust" }, { "name" => "Version", "value" => "Both" } ])
        expect(variant_requests).to be_empty
        expect(note_codes(prepared)).not_to include("variant_values_proposed")
        Imports::Decisions.new(prepared, by: owner).finish_review
        expect(prepared.reload.state).to eq("review")
        expect(due(prepared)).to be_nil

        store_shop_values(editions: [ "Exclusive Combo" ], colours: [], scales: [])
        expect(due(prepared)).to eq("variant_values")
        prepare(prepared.reload)

        expect(editions(prepared)).to eq(names)
        expect(prepared.reload.state).to eq("ready")
        expect(prepared.variants.flat_map(&:unresolved_options)).to be_empty
        expect(due(prepared)).to be_nil
        expect(variant_requests).to be_empty
      end

      it "names every entry that is missing, each with the variants that would get it" do
        without_entry("Exclusive Combo", "Exclusive B", "Regular A")
        stub_model("Kim Dokja & Yoo Joonghyuk")
        product = two({ "DLC" => extra }, { "Version" => figures, "Scale" => [] }.slice("Version"), scale: "1:6/1:4")
        product.variants.destroy_all
        extra.product(figures, %w[1:6 1:4]).each_with_index { |(dlc, version, scale), index| add(product, "v#{index}", { "DLC" => dlc, "Version" => version, "Scale" => scale }, position: index) }
        prepared = run(product)

        expect(gap(prepared)).to eq(
          "The shop has no edition \"Regular A\", which the variants \"No | Kim Dokja | 1:6\" and \"No | Kim Dokja | 1:4\" would get (\"Kim Dokja\" with \"No\"). " \
          "Create the edition \"Regular A\" in Shopify and read the shop's entries again, or set the edition of these variants yourself. " \
          "The shop has no edition \"Exclusive B\", which the variants \"Extra Kim Dokja Bust | Yoo Joonghyuk | 1:6\" and \"Extra Kim Dokja Bust | Yoo Joonghyuk | 1:4\" would get " \
          "(\"Yoo Joonghyuk\" with \"Extra Kim Dokja Bust\"). " \
          "Create the edition \"Exclusive B\" in Shopify and read the shop's entries again, or set the edition of these variants yourself. " \
          "The shop has no edition \"Exclusive Combo\", which the variants \"Extra Kim Dokja Bust | Both | 1:6\" and \"Extra Kim Dokja Bust | Both | 1:4\" would get " \
          "(\"Both\" with \"Extra Kim Dokja Bust\"). " \
          "Create the edition \"Exclusive Combo\" in Shopify and read the shop's entries again, or set the edition of these variants yourself. " \
          "The variants of this listing get these editions together: until then none has one."
        )
        expect(editions(prepared).uniq).to eq([ nil ])
      end

      it "is not asked for once a person set that variant: the others get theirs" do
        without_entry("Exclusive Combo")
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = run(reader)

        set(prepared, "v5", "A+B")
        prepare(prepared.reload)

        expect(editions(prepared)).to eq(names.first(5) + [ "A+B" ])
        expect(edition_origins(prepared)).to eq(%w[derived] * 5 + %w[manual])
        expect(prepared.reload.state).to eq("ready")
      end

      it "leaves the variants what they hold where an entry they got is gone from the shop, and waits" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = run(reader)
        without_entry("Exclusive A")

        prepare(prepared.reload)

        expect(gap(prepared)).to include("The shop has no edition \"Exclusive A\", which the variant \"Extra Kim Dokja Bust | Kim Dokja\" would get")
        # They hold names: the sentence does not say that none has one.
        expect(gap(prepared)).to end_with("The variants of this listing get these editions together: until then every variant keeps what it has.")
        expect(editions(prepared)).to eq(names)
        expect(edition_origins(prepared).uniq).to eq(%w[derived])
        expect(prepared.variants.order(:id).map(&:sku).compact.size).to eq(6)
        expect(prepared.reload.state).to eq("review")
      end
    end

    describe "scales and other patterns of the supplier's catalogue" do
      it "leaves a scale option out of the two: twelve variants, the SKUs ending with the scale" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        product = reader(scale: "1:6/1:4")
        product.variants.destroy_all
        extra.product(figures, %w[1:6 1:4]).each_with_index { |(dlc, version, scale), index| add(product, "v#{index}", { "DLC" => dlc, "Version" => version, "figure scale" => scale }, position: index) }
        prepared = run(product)

        expect(rows(prepared).map { |row| row.values_at(0, 2) }).to eq(names.flat_map { |name| [ [ name, "1:6" ], [ name, "1:4" ] ] })
        expect(prepared.variants.order(:id).map(&:sku)).to eq(
          %w[regular-a regular-b combo exclusive-a exclusive-b exclusive-combo].flat_map { |slug| [ "#{prefix}-#{slug}-1-to-6", "#{prefix}-#{slug}-1-to-4" ] }
        )
        expect(variant_requests).to be_empty
      end

      it "reads Regular and EX beside an option called Figure, with and without Both" do
        stub_model("Trio")
        with = run(two({ "Edition" => %w[Regular EX] }, { "Figure" => %w[Tokomaki Sufolaki Both] }, studio: "Some Studio", character: "Trio"))
        expect(editions(with)).to eq(names)

        without = run(two({ "Figure" => %w[Tokomaki Sufolaki] }, { "Edition" => %w[EX Regular] }, studio: "Some Studio", character: "Trio", external_id: "second"))
        expect(editions(without)).to eq([ "Exclusive A", "Regular A", "Exclusive B", "Regular B" ])
        expect(variant_requests).to be_empty
      end

      it "takes the supplier's own letters where every figure states one, also listed out of order" do
        stub_model("Trio")
        prepared = run(two({ "DLC" => [ "No DLC", "With DLC" ] }, { "Version" => [ "B: Sufolaki", "A: Tokomaki" ] }, studio: "Some Studio", character: "Trio"))

        expect(editions(prepared)).to eq([ "Regular B", "Regular A", "Exclusive B", "Exclusive A" ])
        expect(edition_origins(prepared).uniq).to eq(%w[derived])
        expect(reason(prepared, "variant_values_proposed")["detail"]).to include("lettered as the supplier wrote them")
        expect(variant_requests).to be_empty
      end

      # A letter beside a name may be lettering or a name ("L" beside
      # "Light"): the two options are not put together, and the sentence
      # says so (review of #116, 6d).
      it "does not put the options together where one figure states a letter and another does not, and says why" do
        stub_model("Trio")
        prepared = run(two({ "DLC" => extra }, { "Figure" => [ "Tokomaki", "A: Sufolaki" ] }, studio: "Some Studio", character: "Trio"))

        expect(gap(prepared)).to include(
          "The options \"DLC\" and \"Figure\" were not combined into editions such as \"Regular A\": \"A: Sufolaki\" (Figure) is or begins with a single letter " \
          "and \"Tokomaki\" does not: whether that is the supplier's lettering or part of a name cannot be told. Set the edition of each variant yourself."
        )
        expect(gap(prepared)).not_to include("the supplier itself gives it another letter")
        expect(editions(prepared) & names).to be_empty
        expect(step(prepared).details).not_to have_key("paired")
        expect(prepared.reload.state).to eq("review")
      end

      # Check 10 for the pair (#101: no letter by code that differs from one
      # a value may state itself, in its wider reading): "C.C." may be a
      # name or the supplier's C, and code is not sure.
      it "gives no letter that differs from one a value may state itself: C.C., D.Va, Type B, Mr. X are a person's, with the reason" do
        store_shop_values(editions: [ "Regular C", "Exclusive C" ], colours: [], scales: [])
        {
          [ "C.C.", "D.Va", "Lelouch" ] => "\"C.C.\" (Character) would get the letter A here, and may state the letter C itself",
          [ "Type B", "Type A" ] => "\"Type B\" (Character) would get the letter A here, and may state the letter B itself",
          [ "B-Sufolaki", "A-Tokomaki" ] => "\"B-Sufolaki\" (Character) would get the letter A here, and may state the letter B itself",
          [ "Mr. X", "Mr. Y", "Both" ] => "\"Mr. X\" (Character) would get the letter A here, and may state the letter X itself",
          # Second review of #116, 1: a capital that stands alone anywhere in the value.
          %w[Type-B Type-A] => "\"Type-B\" (Character) would get the letter A here, and may state the letter B itself",
          [ "Ver.B Sufolaki", "Ver.A Tokomaki" ] => "\"Ver.B Sufolaki\" (Character) would get the letter A here, and may state the letter B itself",
          [ "Type B. Sufolaki", "Type A. Tokomaki" ] => "\"Type B. Sufolaki\" (Character) would get the letter A here, and may state the letter B itself",
          [ "Type II", "Type I" ] => "\"Type I\" (Character) would get the letter B here, and may state the letter I itself",
          [ "Tokomaki", "E.T" ] => "\"E.T\" (Character) would get the letter B here, and may state the letter E or T itself",
          [ "A.C", "Tokomaki" ] => "\"A.C\" (Character) would get the letter A here, and may state the letter C itself",
          [ "Sufolaki J. Third", "Tokomaki" ] => "\"Sufolaki J. Third\" (Character) would get the letter A here, and may state the letter J itself",
          [ "Tokomaki", "Killer B", "Third" ] => nil,
          [ "Tokomaki", "Sufolaki", "Vitamin B" ] => "\"Vitamin B\" (Character) would get the letter C here, and may state the letter B itself"
        }.each_with_index do |(figures, why), index|
          stub_model("Trio #{index}")
          prepared = run(two({ "DLC" => extra }, { "Character" => figures }, studio: "Some Studio", character: "Trio #{index}"))

          if why
            expect(gap(prepared)).to include(
              "The options \"Character\" and \"DLC\" were not combined into editions such as \"Regular A\": #{why}: " \
              "whether that is the supplier's lettering or part of a name cannot be told. Set the edition of each variant yourself."
            ), figures.inspect
            expect(editions(prepared).grep(/\A(?:Regular|Exclusive) [A-Z]\z/)).to be_empty, figures.inspect
            expect(step(prepared).details).not_to have_key("paired")
            expect(prepared.reload.state).to eq("review")
          else
            # "Killer B" comes second: B is the letter the order gives it.
            expect(editions(prepared)).to eq([ "Regular A", "Regular B", "Regular C", "Exclusive A", "Exclusive B", "Exclusive C" ]), figures.inspect
            expect(prepared.reload.state).to eq("ready")
          end
        end
      end

      it "gives such values their letters where they agree with the order, and reads the initial of a name the title has as part of the name" do
        {
          %w[Type-A Type-B] => "Types", [ "D'Tokomaki", "O’Sufolaki" ] => "Apostrophes", [ "A-Tokomaki", "Sufolaki" ] => "Hyphen",
          [ "Sufolaki J. Third", "Tokomaki" ] => "Sufolaki J. Third & Tokomaki", [ "B: Tokomaki", "A: Sufolaki J. Third" ] => "Tokomaki & Sufolaki J. Third"
        }.each_with_index do |(figures, character), index|
          stub_model(character)
          prepared = run(two({ "DLC" => extra }, { "Character" => figures }, studio: "Some Studio", character: character, external_id: "agree-#{index}"))

          letters = figures.first.start_with?("B:") ? %w[B A] : %w[A B]
          expect(editions(prepared)).to eq(letters.map { |letter| "Regular #{letter}" } + letters.map { |letter| "Exclusive #{letter}" }), figures.inspect
          expect(prepared.reload.state).to eq("ready")
        end
        expect(variant_requests).to be_empty
      end

      # The supplier's description letters the figures itself where a line
      # is a letter and the name of a value, and nothing else.
      describe "a description that letters the figures" do
        def described(text, figures = [ "Yoo Joonghyuk", "Kim Dokja" ], character: "Kim Dokja & Yoo Joonghyuk", **changes)
          stub_model(character)
          run(two({ "DLC" => extra }, { "Figure" => figures }, description: text, character: character, **changes))
        end

        it "makes the listing a person's where the order would give a figure another letter" do
          prepared = described("A: Kim Dokja\nB: Yoo Joonghyuk")

          expect(gap(prepared)).to include(
            "The options \"DLC\" and \"Figure\" were not combined into editions such as \"Regular A\": \"Yoo Joonghyuk\" (Figure) would get the letter A here, " \
            "and the supplier's description letters it B. Set the edition of each variant yourself."
          )
          expect(editions(prepared).compact.grep(/Regular|Exclusive/)).to be_empty
          expect(step(prepared).details).not_to have_key("paired")
          expect(prepared.reload.state).to eq("review")
        end

        it "is one line that does so: the other figure's letter need not be said" do
          expect(gap(described("Details\nB - Yoo Joonghyuk ver.\nSize: 40cm", external_id: "one"))).to include("\"Yoo Joonghyuk\" (Figure) would get the letter A here, and the supplier's description letters it B")
          expect(gap(described("C) Kim Dokja", external_id: "c"))).to include("\"Kim Dokja\" (Figure) would get the letter B here, and the supplier's description letters it C")
        end

        it "reads the listing where the description agrees, says more than the name, or letters something else" do
          [ "A: Yoo Joonghyuk\nB: Kim Dokja", "A: Kim Dokja with his sword\nB: Yoo Joonghyuk on a rock", "A: Regular\nB: With bust", "Kim Dokja and Yoo Joonghyuk, back to back", nil ]
            .each_with_index do |text, index|
            prepared = described(text, external_id: "fine-#{index}", character: "Pair #{index}")

            expect(editions(prepared)).to eq([ "Regular A", "Regular B", "Exclusive A", "Exclusive B" ]), text.inspect
            expect(prepared.reload.state).to eq("ready"), text.inspect
          end
          expect(variant_requests).to be_empty
        end

        it "reads the supplier's own labels of the values against it too, and no bare letter" do
          labelled = described("B: Kim Dokja", [ "A: Kim Dokja", "B: Yoo Joonghyuk" ], external_id: "labelled")
          expect(gap(labelled)).to include("\"A: Kim Dokja\" (Figure) would get the letter A here, and the supplier's description letters it B")

          bare = described("B: A\nA: B", %w[A B], external_id: "bare", character: "Bare")
          expect(editions(bare)).to eq([ "Regular A", "Regular B", "Exclusive A", "Exclusive B" ])
        end

        # The lines are part of what the step read: a description that
        # changes makes it due, and it is read by code.
        it "is read again once the description changes, without a model" do
          prepared = described("A: Kim Dokja\nB: Yoo Joonghyuk")
          expect(due(prepared)).to be_nil
          requests = variant_requests.size

          prepared.supplier_product.update_columns(description: "A: Yoo Joonghyuk\nB: Kim Dokja")
          expect(due(prepared)).to eq("variant_values")
          prepare(prepared.reload)

          expect(editions(prepared)).to eq([ "Regular A", "Regular B", "Exclusive A", "Exclusive B" ])
          expect(prepared.reload.state).to eq("ready")
          expect(variant_requests.size).to eq(requests)
        end

        # The lines are named in what the step read wherever the two options
        # are read together, also where nothing was written yet.
        it "is read again once the description letters the figures, where the pair waited for an entry of the shop" do
          without_entry("Exclusive B")
          prepared = described(nil)
          expect(gap(prepared)).to include("The shop has no edition \"Exclusive B\"")
          expect(due(prepared)).to be_nil

          prepared.supplier_product.update_columns(description: "A: Kim Dokja\nB: Yoo Joonghyuk")
          expect(due(prepared)).to eq("variant_values")
          prepare(prepared.reload)

          expect(gap(prepared)).to include("\"Yoo Joonghyuk\" (Figure) would get the letter A here, and the supplier's description letters it B")
          expect(editions(prepared).compact.grep(/Regular|Exclusive/)).to be_empty
        end

        # As for the letters a value may state: a figure whose letter the
        # variants hold is not asked about, and a figure added later gets
        # the next letter.
        it "goes on giving letters where the description letters otherwise a figure whose letter the variants hold" do
          store_shop_values(editions: [ "Regular C", "Exclusive C" ], colours: [], scales: [])
          prepared = described(nil, %w[Tokomaki Sufolaki], studio: "Some Studio", character: "Trio")
          expect(editions(prepared)).to eq([ "Regular A", "Regular B", "Exclusive A", "Exclusive B" ])
          product = prepared.supplier_product
          product.update_columns(description: "A: Sufolaki\nB: Tokomaki")
          add(product, "v4", { "DLC" => "No", "Figure" => "Third" }, position: 4)
          add(product, "v5", { "DLC" => "Extra Kim Dokja Bust", "Figure" => "Third" }, position: 5)

          prepare(prepared.reload)

          expect(editions(prepared)).to eq([ "Regular A", "Regular B", "Exclusive A", "Exclusive B", "Regular C", "Exclusive C" ])
          expect(prepared.reload.state).to eq("ready")
          expect(variant_requests).to be_empty
        end

        it "moves no letter the variants hold where the description letters them otherwise later" do
          prepared = described(nil)
          expect(editions(prepared)).to eq([ "Regular A", "Regular B", "Exclusive A", "Exclusive B" ])

          prepared.supplier_product.update_columns(description: "A: Kim Dokja\nB: Yoo Joonghyuk")
          prepare(prepared.reload)

          expect(editions(prepared)).to eq([ "Regular A", "Regular B", "Exclusive A", "Exclusive B" ])
          expect(gap(prepared)).to be_nil
          expect(prepared.reload.state).to eq("ready")
        end
      end

      it "takes a person's letter for such a value as their word, and the wait ends once every such value has one" do
        store_shop_values(editions: [ "Regular C", "Exclusive C" ], colours: [], scales: [])
        stub_model("Trio") { openai_http(openai_refusal) }
        prepared = run(two({ "DLC" => extra }, { "Character" => [ "C.C.", "D.Va", "Lelouch" ] }, studio: "Some Studio", character: "Trio"))
        expect(editions(prepared).compact).to be_empty

        set(prepared, "v0", "Regular A")
        prepare(prepared.reload)
        expect(gap(prepared)).to include("\"D.Va\" (Character) would get the letter B here, and may state the letter D itself")
        expect(editions(prepared).compact).to eq([ "Regular A" ])

        set(prepared, "v4", "Exclusive B")
        prepare(prepared.reload)
        expect(editions(prepared)).to eq([ "Regular A", "Regular B", "Regular C", "Exclusive A", "Exclusive B", "Exclusive C" ])
        expect(edition_origins(prepared)).to eq(%w[manual derived derived derived manual derived])
        expect(prepared.reload.state).to eq("ready")
      end

      it "leaves With DLC and No DLC, alone in a listing, the shop's entries they are" do
        stub_model("Solo")
        prepared = run(listing(studio: "Some Studio", character: "Solo", variants: [ [ "a", { "DLC" => "No DLC" } ], [ "b", { "DLC" => "With DLC" } ] ]))

        expect(editions(prepared)).to eq([ "No DLC", "With DLC" ])
        expect(edition_origins(prepared)).to eq(%w[supplier supplier])
        expect(step(prepared).details).not_to have_key("paired")
      end
    end

    describe "what stays a person's" do
      # The option values of each case, and the reason the two are not put together.
      {
        "the supplier words Regular and EX and also offers an extra" => [
          { "DLC" => [ "No", "Extra Bust" ] }, { "Edition" => %w[Regular EX] },
          "both say how rich a version is (Regular, Deluxe or Exclusive, or an extra that is there or not), and none says which figure or version it is"
        ],
        "the extra has three choices" => [
          { "DLC" => [ "None", "Bust head", "Bust torso" ] }, { "Version" => [ "Kim Dokja", "Yoo Joonghyuk" ] },
          "\"DLC\" offers an extra in 3 choices, and the rule reads exactly two, one with it and one without"
        ],
        "the extra's two choices are both with it" => [
          { "DLC" => [ "Bonus head", "Extra sword" ] }, { "Version" => [ "Kim Dokja", "Yoo Joonghyuk" ] },
          "\"DLC\" offers an extra, but its two values (\"Bonus head\" and \"Extra sword\") are not read as one with it and one without"
        ],
        "the extra's other choice is the extra alone" => [
          { "DLC" => [ "No DLC", "DLC only" ] }, { "Version" => [ "Kim Dokja", "Yoo Joonghyuk" ] },
          "\"DLC\" offers an extra, but its two values (\"No DLC\" and \"DLC only\") are not read as one with it and one without"
        ],
        # Second review of #116, 3: the extra by itself in other words.
        "the extra's other choice is the extra alone, worded \"alone\"" => [
          { "DLC" => [ "No", "DLC alone" ] }, { "Version" => [ "Kim Dokja", "Yoo Joonghyuk" ] },
          "\"DLC\" offers an extra, but its two values (\"No\" and \"DLC alone\") are not read as one with it and one without"
        ],
        "the extra's other choice is the part alone" => [
          { "DLC" => [ "No", "DLC Part Alone" ] }, { "Version" => [ "Kim Dokja", "Yoo Joonghyuk" ] },
          "\"DLC\" offers an extra, but its two values (\"No\" and \"DLC Part Alone\") are not read as one with it and one without"
        ],
        "the extra's other choice is the extra purchased separately" => [
          { "DLC" => [ "No", "DLC Purchased Separately" ] }, { "Version" => [ "Kim Dokja", "Yoo Joonghyuk" ] },
          "\"DLC\" offers an extra, but its two values (\"No\" and \"DLC Purchased Separately\") are not read as one with it and one without"
        ],
        "the extra's other choice is the extra, separate" => [
          { "DLC" => [ "No DLC", "DLC separate" ] }, { "Version" => [ "Kim Dokja", "Yoo Joonghyuk" ] },
          "\"DLC\" offers an extra, but its two values (\"No DLC\" and \"DLC separate\") are not read as one with it and one without"
        ],
        "the other option is the size" => [
          { "DLC" => [ "No", "Extra Bust" ] }, { "Size" => %w[M L] }, "\"Size\" says how large a version is, not which figure or version it is"
        ],
        "the other option's letters may be sizes" => [
          { "DLC" => [ "No", "Extra Bust" ] }, { "Version" => %w[M L] }, "\"M\" and \"L\" (Version) may be sizes, and are not read as the supplier's letters for versions"
        ],
        "the extra is the lighting" => [
          { "LED" => [ "No LED", "With LED" ] }, { "Version" => [ "Kim Dokja", "Yoo Joonghyuk" ] },
          "neither says how rich a version is (Regular, Deluxe or Exclusive, or an extra that is there or not)"
        ],
        "the other option's names are entries of the shop" => [
          { "Version" => %w[Regular Deluxe] }, { "Type" => %w[Naughty Bikini] }, "\"Naughty\" (Type) is itself an edition of the shop"
        ],
        "nothing shows that the other option's names are figures" => [
          { "DLC" => [ "No", "Extra Bust" ] }, { "Pose" => %w[Tokomaki Sufolaki] },
          "nothing shows that \"Tokomaki\" and \"Sufolaki\" (Pose) are figures or versions of equal standing: no letter, not in the listing's title, " \
          "and the option is not called Figure or Character"
        ]
      }.each do |name, (tier, which, why)|
        it "is a listing where #{name}: read as before, and the sentence says why" do
          stub_model("Kim Dokja & Yoo Joonghyuk")
          prepared = run(two(tier, which))

          expect(step(prepared).details).not_to have_key("paired")
          expect(review_codes(prepared)).to include("variant_values_missing")
          expect(gap(prepared)).to include(
            "The options \"#{[ tier.keys.first, which.keys.first ].sort.join('" and "')}\" were not combined into editions such as \"Regular A\": #{why}. " \
            "Set the edition of each variant yourself."
          )
          expect(editions(prepared) & names).to be_empty
        end
      end

      # Review of #116, 1 and 2: a value that is no set of the others is no
      # further figure either. Nothing of the rule is written, the listing
      # waits, and the sentence names the value.
      {
        [ "Figure", [ "A", "B", "C + LED" ] ] => "\"C + LED\" (Figure) is not read as the set of the other values: \"c\" and \"led\" are neither one of them nor a word for a set",
        [ "Figure", [ "A", "B", "A + Bonus head" ] ] =>
          "\"A + Bonus head\" (Figure) is not read as the set of the other values: \"bonus\" and \"head\" are neither one of them nor a word for a set",
        [ "Figure", [ "A", "B", "C (18+)" ] ] => "\"C (18+)\" (Figure) is not read as the set of the other values: \"c\" and \"18\" are neither one of them nor a word for a set",
        [ "Figure", [ "A", "B", "Deluxe Set" ] ] => "\"Deluxe Set\" (Figure) is not read as the set of the other values: \"deluxe\" is neither one of them nor a word for a set",
        [ "Figure", [ "A", "B", "A+B with DLC" ] ] =>
          "\"A+B with DLC\" (Figure) is not read as the set of the other values: \"with\" and \"dlc\" are neither one of them nor a word for a set",
        [ "Figure", [ "A", "B", "All" ] ] => "\"All\" (Figure) may be several figures together, and is no word for the set that is read here",
        [ "Figure", [ "A", "B", "Duo" ] ] => "\"Duo\" (Figure) may be several figures together, and is no word for the set that is read here",
        [ "Figure", [ "A", "B", "Double Pack" ] ] => "\"Double Pack\" (Figure) may be several figures together, and is no word for the set that is read here",
        [ "Version", [ "Kim Dokja", "Yoo Joonghyuk", "Kim Dokja & Sword" ] ] =>
          "\"Kim Dokja & Sword\" (Version) is not read as the set of the other values: \"sword\" is neither one of them nor a word for a set",
        [ "Figure", [ "Luffy", "Zoro", "Sanji", "Luffy & Zoro" ] ] => "\"Luffy & Zoro\" (Figure) names only some of the other values",
        [ "Figure", [ "Nami", "Robin", "Luffy and Zoro" ] ] =>
          "\"Luffy and Zoro\" (Figure) is not read as the set of the other values: \"luffy\" and \"zoro\" are neither one of them nor a word for a set",
        [ "Figure", [ "A: Kim", "B: Yoo", "C: Kim + Sword" ] ] =>
          "\"C: Kim + Sword\" (Figure) is not read as the set of the other values: \"sword\" is neither one of them nor a word for a set",
        [ "Figure", [ "A", "B", "C: 18+ Cast off" ] ] =>
          "\"C: 18+ Cast off\" (Figure) is not read as the set of the other values: \"18\", \"cast\", and \"off\" are neither one of them nor a word for a set",
        # Second review of #116, 2: a set without a word for one is no third figure.
        [ "Figure", [ "Kim Dokja", "Yoo Joonghyuk", "3in1" ] ] => "\"3in1\" (Figure) speaks of 3, and 2 other values are offered",
        [ "Figure", [ "Kim Dokja", "Yoo Joonghyuk", "Everything" ] ] => "\"Everything\" (Figure) may be several figures together, and is no word for the set that is read here",
        [ "Figure", [ "Kim Dokja", "Yoo Joonghyuk", "Collection" ] ] => "\"Collection\" (Figure) may be several figures together, and is no word for the set that is read here",
        [ "Figure", [ "Kim Dokja", "Yoo Joonghyuk", "Ensemble" ] ] => "\"Ensemble\" (Figure) may be several figures together, and is no word for the set that is read here",
        [ "Figure", [ "Kim Dokja", "Yoo Joonghyuk", "Random" ] ] =>
          "\"Random\" (Figure) is not read as the name of a figure: \"random\" is a word for a kind, a part or a state of a product, or for its sale",
        # Second review of #116, 1: the supplier's letter in a form that is no label here.
        [ "Figure", [ "(B) Yoo", "(A) Kim" ] ] => "\"(B) Yoo\" (Figure) is not read as the name of a figure: it has a number, a bracket or another sign",
        [ "Figure", [ "Yoo (B)", "Kim (A)" ] ] => "\"Yoo (B)\" (Figure) is not read as the name of a figure: it has a number, a bracket or another sign",
        [ "Figure", [ "[B] Yoo", "[A] Kim" ] ] => "\"[B] Yoo\" (Figure) is not read as the name of a figure: it has a number, a bracket or another sign",
        [ "Figure", %w[B_Yoo A_Kim] ] => "\"B_Yoo\" (Figure) is not read as the name of a figure: it has a number, a bracket or another sign",
        [ "Figure", %w[B：Yoo A：Kim] ] => "\"B：Yoo\" (Figure) is not read as the name of a figure: it has a number, a bracket or another sign",
        [ "Figure", [ "Type B: Yoo", "Type A: Kim" ] ] => "\"Type B: Yoo\" (Figure) is not read as the name of a figure: it has a number, a bracket or another sign",
        [ "Figure", [ "Yoo (Ver. B)", "Kim (Ver. A)" ] ] => "\"Yoo (Ver. B)\" (Figure) is not read as the name of a figure: it has a number, a bracket or another sign",
        [ "Figure", %w[Type-B Type-A] ] =>
          "\"Type-B\" (Figure) would get the letter A here, and may state the letter B itself: whether that is the supplier's lettering or part of a name cannot be told",
        [ "Figure", [ "Kim Dokja", "Yoo Joonghyuk", "Completo" ] ] =>
          "the listing's title names \"Kim Dokja\" and \"Yoo Joonghyuk\" and not \"Completo\" (Figure): whether that is one more figure or several of them together cannot be told",
        [ "Figure", %w[Statue Bust] ] => "\"Statue\" (Figure) is not read as the name of a figure: \"statue\" is a word for a kind, a part or a state of a product, or for its sale",
        [ "Figure", [ "Kim Dokja", "Naughty Yoo" ] ] => "\"Naughty Yoo\" (Figure) is not read as the name of a figure: \"naughty\" is a word of the shop's editions or colours"
      }.each do |(name, ones), why|
        it "is a listing with #{ones.last.inspect} beside #{ones[0..-2].to_sentence}: no Regular C, nothing of the rule's, and the sentence says why" do
          stub_model("Kim Dokja & Yoo Joonghyuk")
          prepared = run(two({ "DLC" => extra }, { name => ones }))

          expect(step(prepared).details).not_to have_key("paired")
          expect(prepared.reload.state).to eq("review")
          expect(review_codes(prepared)).to include("variant_values_missing")
          expect(gap(prepared)).to include(
            "The options \"#{[ "DLC", name ].sort.join('" and "')}\" were not combined into editions such as \"Regular A\": #{why}. Set the edition of each variant yourself."
          )
          expect(editions(prepared).compact.grep(/Regular|Exclusive|Combo/)).to be_empty
        end
      end

      # The same values as the set of the figures they name: read.
      {
        [ "Version", [ "Kim Dokja", "Yoo Joonghyuk", "Kim Dokja & Yoo Joonghyuk" ] ] => [ "Kim Dokja & Yoo Joonghyuk", "Regular A", "Regular B" ],
        [ "Version", [ "Kim Dokja", "Yoo Joonghyuk", "Kim Dokja, Yoo Joonghyuk" ] ] => [ "Kim Dokja & Yoo Joonghyuk", "Regular A", "Regular B" ],
        [ "Figure", [ "Luffy", "Zoro", "Luffy and Zoro" ] ] => [ "Trio", "Regular A", "Regular B" ],
        [ "Figure", [ "A: Nami", "B: Robin", "C: Nami & Robin" ] ] => [ "Trio", "Regular A", "Regular B" ],
        # Second review of #116, 2: "N in 1" with the number of the other values, and "Full set".
        [ "Figure", [ "Kim Dokja", "Yoo Joonghyuk", "2in1" ] ] => [ "Kim Dokja & Yoo Joonghyuk", "Regular A", "Regular B" ],
        [ "Figure", [ "Kim Dokja", "Yoo Joonghyuk", "2 in 1" ] ] => [ "Kim Dokja & Yoo Joonghyuk", "Regular A", "Regular B" ],
        [ "Version", [ "Kim Dokja", "Yoo Joonghyuk", "Full Set" ] ] => [ "Kim Dokja & Yoo Joonghyuk", "Regular A", "Regular B" ]
      }.each do |(name, ones), (character, *first)|
        it "takes #{ones.last.inspect} for the set of #{ones[0..-2].to_sentence}: Combo and the set with the extra, no Regular C" do
          stub_model(character)
          prepared = run(two({ "DLC" => extra }, { name => ones }, character: character))

          expect(editions(prepared)).to eq(first + [ "Combo", "Exclusive A", "Exclusive B", "Exclusive Combo" ])
          expect(prepared.reload.state).to eq("ready")
          expect(variant_requests).to be_empty
        end
      end

      it "is a listing with a third option, a colour option included: the colours are read as before" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        product = reader
        product.variants.destroy_all
        extra.product(%w[A B], %w[Red Blue]).each_with_index { |(dlc, version, colour), index| add(product, "v#{index}", { "DLC" => dlc, "Version" => version, "Colour" => colour }, position: index) }
        prepared = run(product)

        expect(step(prepared).details).not_to have_key("paired")
        expect(gap(prepared)).to include(
          "The options \"Colour\", \"DLC\", and \"Version\" were not combined into editions such as \"Regular A\": that is done for exactly two options, and here 3 have values to read."
        )
        expect(editions(prepared).uniq).to eq([ nil ])
      end

      it "is a variant that has a value for only one of the two options" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        product = reader
        add(product, "v6", { "Version" => "Kim Dokja" }, position: 6)
        prepared = run(product)

        expect(step(prepared)).to have_attributes(status: "succeeded")
        expect(step(prepared).details).not_to have_key("paired")
        expect(editions(prepared)).not_to include("Regular A", "Exclusive A")
        expect(gap(prepared)).to include(
          "The options \"DLC\" and \"Version\" were not combined into editions such as \"Regular A\": the variant \"Kim Dokja\" has a value for only one of the two. " \
          "Set the edition of each variant yourself."
        )
      end

      # Nearly read (a word for several figures), and complete option by
      # option, because the photos tell the figures apart by their colours:
      # the reason is no wait of its own.
      it "does not wait for a listing that was nearly put together and is complete option by option" do
        store_shop_values(editions: [], colours: %w[Black], scales: [])
        figures = %w[Tokomaki Sufolaki All]
        colours = figures.zip(%w[Red Blue Black]).to_h
        stub_model("Pair", colours.transform_values { |colour| { "colour" => colour } }, colours.transform_values { |colour| { "colour_only" => "yes", "colour" => colour } })
        prepared = run(two({ "Edition" => %w[Regular Deluxe] }, { "Figure" => figures }, studio: "Some Studio", character: "Pair"))

        expect(rows(prepared).map { |row| row.first(2) }).to eq(%w[Regular Deluxe].product(%w[Red Blue Black]))
        expect(gap(prepared)).to be_nil
        expect(prepared.reload.state).to eq("ready")
      end

      # Nearly read, and a person set every edition: what is left to say is
      # what is wrong with their values, not to set them.
      it "does not tell a person to set the editions who set every one, where the options were nearly put together" do
        stub_model("Kim Dokja & Yoo Joonghyuk") { openai_http(openai_refusal) }
        prepared = run(two({ "DLC" => extra }, { "Figure" => %w[A B All] }))
        expect(gap(prepared)).to include("were not combined into editions such as \"Regular A\"")

        %w[v0 v1 v2 v3 v4 v5].zip([ "Regular A", "Regular A", "Combo", "Exclusive A", "Exclusive B", "Exclusive Combo" ]).each { |key, edition| set(prepared, key, edition) }
        prepare(prepared.reload)

        expect(gap(prepared)).to include("would be alike")
        expect(gap(prepared)).not_to include("were not combined", "Set the edition of each variant yourself")
        expect(prepared.reload.state).to eq("review")
      end

      # The reason of a refusal is a sentence beside a wait, never a wait of
      # its own: a listing the reading option by option completes stays ready.
      it "does not wait for a listing that is complete option by option, whatever kept the two from being put together" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = run(two({ "Edition" => %w[Regular Deluxe] }, { "Figure" => [ "Red version", "Blue version" ] }))

        expect(step(prepared).details).not_to have_key("paired")
        expect(rows(prepared).map { |row| row.first(2) }).to eq([ %w[Regular Red], %w[Regular Blue], %w[Deluxe Red], %w[Deluxe Blue] ])
        expect(gap(prepared)).to be_nil
        expect(prepared.reload.state).to eq("ready")
      end
    end

    describe "what the variants hold" do
      it "keeps the letters when the supplier withdraws the first figure, and gives a figure added later the next one" do
        store_shop_values(editions: [ "Regular C", "Exclusive C" ], colours: [], scales: [])
        stub_model("Trio")
        product = two({ "DLC" => extra }, { "Figure" => %w[Tokomaki Sufolaki Both] }, studio: "Some Studio", character: "Trio")
        prepared = run(product)
        product.variants.where(variant_key: %w[v0 v3]).destroy_all
        add(product, "v6", { "DLC" => "No", "Figure" => "Third" }, position: 6)
        add(product, "v7", { "DLC" => "Extra Kim Dokja Bust", "Figure" => "Third" }, position: 7)

        prepare(prepared.reload)

        listed = prepared.variants.reload.select(&:active?).sort_by(&:id).map { |variant| [ variant.variant_key, variant.edition ] }
        expect(listed).to eq([ [ "v1", "Regular B" ], [ "v2", "Combo" ], [ "v4", "Exclusive B" ], [ "v5", "Exclusive Combo" ], [ "v6", "Regular C" ], [ "v7", "Exclusive C" ] ])
        expect(prepared.reload.state).to eq("ready")
        expect(variant_requests).to be_empty
      end

      # A value nothing shows to be a figure ends the reading of the two
      # together. What the variants got from it stays; the new ones are a
      # person's, and their edition ends the wait.
      it "keeps what the variants hold where a value added later is not read as a figure, names the new variants, and ends with a person's editions" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        product = reader
        prepared = run(product)
        skus = prepared.variants.order(:id).map(&:sku)
        add(product, "v6", { "DLC" => "No", "Version" => "Lantern" }, position: 6)
        add(product, "v7", { "DLC" => "Extra Kim Dokja Bust", "Version" => "Lantern" }, position: 7)

        prepare(prepared.reload)

        expect(editions(prepared)).to eq(names + [ nil, nil ])
        expect(edition_origins(prepared).first(6).uniq).to eq(%w[derived])
        expect(prepared.variants.order(:id).first(6).map(&:sku)).to eq(skus)
        expect(gap(prepared)).to eq(
          "The variants \"No | Lantern\" and \"Extra Kim Dokja Bust | Lantern\" have no edition yet. The other variants got theirs from two options of the listing put together, " \
          "which was not done this time: \"Both\" (Version) speaks of 2, and 3 other values are offered. Set the edition of these variants yourself; the others keep theirs."
        )
        expect(step(prepared).details).not_to have_key("paired")
        expect(variant_requests).to be_empty

        store_shop_values(editions: [ "Regular C", "Exclusive C" ], colours: [], scales: [])
        set(prepared, "v6", "Regular C")
        set(prepared, "v7", "Regular C")
        prepare(prepared.reload)
        # The check of the whole holds for what stands too.
        expect(gap(prepared)).to eq("\"No | Lantern\" and \"Extra Kim Dokja Bust | Lantern\" would be alike: Regular C / 1:6.")
        expect(prepared.reload.state).to eq("review")

        set(prepared, "v7", "Exclusive C")
        prepare(prepared.reload)

        expect(editions(prepared)).to eq(names + [ "Regular C", "Exclusive C" ])
        expect(edition_origins(prepared)).to eq(%w[derived] * 6 + %w[manual manual])
        expect(prepared.reload.state).to eq("ready")
        expect(variant_requests).to be_empty
      end

      it "waits for the entry of a figure added later, names it, and leaves the others what they hold" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        product = two({ "DLC" => extra }, { "Figure" => %w[Tokomaki Sufolaki] }, studio: "Some Studio", character: "Trio")
        prepared = run(product)
        expect(editions(prepared)).to eq([ "Regular A", "Regular B", "Exclusive A", "Exclusive B" ])
        add(product, "v4", { "DLC" => "No", "Figure" => "Third" }, position: 4)
        add(product, "v5", { "DLC" => "Extra Kim Dokja Bust", "Figure" => "Third" }, position: 5)

        prepare(prepared.reload)

        expect(gap(prepared)).to include("The shop has no edition \"Regular C\", which the variant \"No | Third\" would get", "The shop has no edition \"Exclusive C\"")
        expect(editions(prepared)).to eq([ "Regular A", "Regular B", "Exclusive A", "Exclusive B", nil, nil ])
        expect(prepared.variants.order(:id).first(4).map(&:sku).compact.size).to eq(4)

        store_shop_values(editions: [ "Regular C", "Exclusive C" ], colours: [], scales: [])
        prepare(prepared.reload)
        expect(editions(prepared)).to eq([ "Regular A", "Regular B", "Exclusive A", "Exclusive B", "Regular C", "Exclusive C" ])
        expect(prepared.reload.state).to eq("ready")
      end

      it "leaves a person's value on its variant, names the others, and counts it in the check of the whole" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = run(reader)
        set(prepared, "v0", "Limited")
        prepare(prepared.reload)

        expect(editions(prepared)).to eq([ "Limited" ] + names.drop(1))
        expect(edition_origins(prepared)).to eq(%w[manual] + %w[derived] * 5)
        expect(prepared.reload.state).to eq("ready")

        expect(variant_requests).to be_empty
      end

      # Review of #116, 3: the letter belongs to the value of the which-one
      # option. A person's edition fixes it where it is a name of the rule
      # or a bare letter.
      it "gives the other variant of a figure the letter of a person's edition: Regular A by hand, Exclusive A by the rule" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = first_run_without_entry
        set(prepared, "v0", "Regular A")

        prepare(prepared.reload)

        expect(editions(prepared)).to eq(names)
        expect(edition_origins(prepared)).to eq(%w[manual] + %w[derived] * 5)
        expect(prepared.reload.state).to eq("ready")
        expect(variant_requests).to be_empty
      end

      it "takes the letter of a person's edition for its figure also where it is not the first: Yoo Joonghyuk is A, Kim Dokja the next" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = first_run_without_entry
        set(prepared, "v4", "Exclusive A")

        prepare(prepared.reload)

        expect(editions(prepared)).to eq([ "Regular B", "Regular A", "Combo", "Exclusive B", "Exclusive A", "Exclusive Combo" ])
        expect(edition_origins(prepared)).to eq(%w[derived] * 4 + %w[manual derived])
        expect(prepared.reload.state).to eq("ready")
      end

      it "takes a bare letter a person set for the letter of its figure" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = first_run_without_entry
        set(prepared, "v1", "B")

        prepare(prepared.reload)

        expect(editions(prepared)).to eq([ "Regular A", "B", "Combo", "Exclusive A", "Exclusive B", "Exclusive Combo" ])
        expect(prepared.reload.state).to eq("ready")
      end

      it "gives a figure its letter where only one of its variants has a person's edition that names none" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = first_run_without_entry
        set(prepared, "v0", "Limited")

        prepare(prepared.reload)

        expect(editions(prepared)).to eq([ "Limited" ] + names.drop(1))
        expect(prepared.reload.state).to eq("ready")
      end

      # The next letter is one no variant of the product holds, a withdrawn
      # one and a person's bare letter included.
      it "gives a figure added later no letter a person set bare for a figure that is withdrawn since" do
        store_shop_values(editions: [ "Regular C", "Exclusive C" ], colours: [], scales: [])
        stub_model("Trio")
        product = two({ "DLC" => extra }, { "Figure" => %w[Tokomaki Sufolaki] }, studio: "Some Studio", character: "Trio")
        prepared = first_run_without_entry(product)
        set(prepared, "v0", "A")
        set(prepared, "v2", "A")
        prepare(prepared.reload)
        expect(editions(prepared)).to eq([ "A", "Regular B", "A", "Exclusive B" ])

        product.variants.where(variant_key: %w[v0 v2]).destroy_all
        add(product, "v4", { "DLC" => "No", "Figure" => "Third" }, position: 4)
        add(product, "v5", { "DLC" => "Extra Kim Dokja Bust", "Figure" => "Third" }, position: 5)
        prepare(prepared.reload)

        listed = prepared.variants.reload.select(&:active?).sort_by(&:id).map { |variant| [ variant.variant_key, variant.edition ] }
        expect(listed).to eq([ [ "v1", "Regular B" ], [ "v3", "Exclusive B" ], [ "v4", "Regular C" ], [ "v5", "Exclusive C" ] ])
      end

      it "gives a figure no letter whose every variant has a person's edition that names none, and the next figure the first letter" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = first_run_without_entry
        set(prepared, "v0", "Limited")
        set(prepared, "v3", "Naughty")

        prepare(prepared.reload)

        expect(editions(prepared)).to eq([ "Limited", "Regular A", "Combo", "Naughty", "Exclusive A", "Exclusive Combo" ])
        expect(reason(prepared, "variant_values_proposed")["detail"]).to include("\"Kim Dokja\" → nothing, \"Yoo Joonghyuk\" → A")
        expect(prepared.reload.state).to eq("ready")
      end

      it "waits where a person's edition gives a figure another letter than its other variant holds, and moves nothing" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = run(reader)
        set(prepared, "v0", "Regular B")
        prepare(prepared.reload)

        expect(gap(prepared)).to eq(
          "The editions of this listing's variants do not agree on a letter: the variants with \"Kim Dokja\" (Version) have editions with different letters (A and B). " \
          "Set the editions so that every value of \"Version\" has one letter of its own (\"Regular A\" and \"Exclusive A\" for the first, B for the second), " \
          "or set the edition of every variant yourself. Until then every variant keeps what it has."
        )
        expect(editions(prepared)).to eq([ "Regular B" ] + names.drop(1))
        expect(edition_origins(prepared)).to eq(%w[manual] + %w[derived] * 5)
        expect(prepared.reload.state).to eq("review")
        expect(variant_requests).to be_empty

        set(prepared, "v0", "Regular A")
        prepare(prepared.reload)
        expect(editions(prepared)).to eq(names)
        expect(prepared.reload.state).to eq("ready")
      end

      it "ends that wait where the person hands the edition back: it fixes no letter any more, and is read anew" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = run(reader)
        set(prepared, "v0", "Regular B")
        prepare(prepared.reload)
        expect(prepared.reload.state).to eq("review")

        Imports::Decisions.new(prepared.reload, by: owner).unlock("edition", variant: prepared.variants.find_by!(variant_key: "v0"))
        prepare(prepared.reload)

        expect(editions(prepared)).to eq(names)
        expect(edition_origins(prepared).uniq).to eq(%w[derived])
        expect(prepared.reload.state).to eq("ready")
      end

      it "waits where a person's editions give two figures the same letter, until the person set the rest" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = run(reader)
        set(prepared, "v0", "Regular B")
        set(prepared, "v3", "Exclusive B")
        prepare(prepared.reload)

        expect(gap(prepared)).to include(
          "The editions of this listing's variants do not agree on a letter: \"Kim Dokja\" and \"Yoo Joonghyuk\" (Version) have editions with the same letter (B)."
        )
        expect(editions(prepared)).to eq([ "Regular B", "Regular B", "Combo", "Exclusive B", "Exclusive B", "Exclusive Combo" ])
        expect(prepared.reload.state).to eq("review")

        set(prepared, "v1", "Regular A")
        set(prepared, "v4", "Exclusive A")
        prepare(prepared.reload)
        expect(editions(prepared)).to eq([ "Regular B", "Regular A", "Combo", "Exclusive B", "Exclusive A", "Exclusive Combo" ])
        expect(prepared.reload.state).to eq("ready")
      end

      it "waits where a person's edition has another letter than the supplier writes for the figure, and gives the others theirs once it agrees" do
        stub_model("Trio")
        prepared = first_run_without_entry(two({ "DLC" => extra }, { "Figure" => [ "A: Tokomaki", "B: Sufolaki" ] }, studio: "Some Studio", character: "Trio"))
        set(prepared, "v0", "Regular B")

        prepare(prepared.reload)

        expect(gap(prepared)).to include(
          "The editions of this listing's variants do not agree on a letter: \"A: Tokomaki\" (Figure) has an edition with the letter B, and the supplier writes A."
        )
        expect(editions(prepared)).to eq([ "Regular B", nil, nil, nil ])
        expect(prepared.reload.state).to eq("review")
        expect(variant_requests).to be_empty

        set(prepared, "v0", "Regular A")
        prepare(prepared.reload)
        expect(editions(prepared)).to eq([ "Regular A", "Regular B", "Exclusive A", "Exclusive B" ])
        expect(prepared.reload.state).to eq("ready")
      end

      it "asks for no agreement where a person set every edition: their letters stand as they are" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = first_run_without_entry
        mixed = [ "Regular B", "Regular A", "Combo", "Exclusive A", "Exclusive B", "Exclusive Combo" ]
        prepared.variants.order(:id).zip(mixed).each { |variant, edition| set(prepared, variant.variant_key, edition) }

        prepare(prepared.reload)

        expect(editions(prepared)).to eq(mixed)
        expect(gap(prepared)).to be_nil
        expect(prepared.reload.state).to eq("ready")
      end

      # Review of #116, 4: the supplier withdraws both figures and leaves
      # the set. What the rule gave stays, and nobody is asked. Another case
      # than a set beside coloured versions of one option ("stay where the
      # supplier adds a version", above): there no variant ever held a tier
      # with a letter from code, which only the two options together give.
      it "keeps Combo and the set with the extra when the supplier withdraws both figures, and asks nobody" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        product = reader
        prepared = run(product)
        skus = prepared.variants.where(variant_key: %w[v2 v5]).order(:id).map(&:sku)
        product.variants.where(variant_key: %w[v0 v1 v3 v4]).destroy_all

        prepare(prepared.reload)

        listed = prepared.variants.reload.select(&:active?).sort_by(&:id)
        expect(listed.map { |variant| [ variant.variant_key, variant.edition, variant.origin_of("edition") ] }).to eq([ %w[v2 Combo derived], [ "v5", "Exclusive Combo", "derived" ] ])
        expect(listed.map(&:sku)).to eq(skus)
        expect(gap(prepared)).to be_nil
        expect(variant_requests).to be_empty
        expect(prepared.reload.state).to eq("ready")
      end

      it "gives the figures their names again when the supplier lists them again: no letter moves" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        product = reader
        prepared = run(product)
        skus = prepared.variants.order(:id).map(&:sku)
        gone = product.variants.where(variant_key: %w[v0 v1 v3 v4]).order(:position).map { |variant| [ variant.variant_key, variant.options, variant.position ] }
        product.variants.where(variant_key: %w[v0 v1 v3 v4]).destroy_all
        prepare(prepared.reload)

        # Listed again, the second figure before the first.
        gone.each { |key, options, position| add(product, key, options, position: 10 + (position.even? ? position + 1 : position - 1)) }
        prepare(prepared.reload)

        by_key = prepared.variants.reload.sort_by(&:variant_key)
        expect(by_key.map(&:edition)).to eq(names)
        expect(by_key.map(&:sku)).to match_array(skus)
        expect(by_key).to all(be_active)
        expect(prepared.reload.state).to eq("ready")
        expect(variant_requests).to be_empty
      end

      # The names of withdrawn variants are no reason to stand: variants
      # the supplier lists anew, with one option, are read by their words.
      it "does not stand on names only withdrawn variants hold" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        product = reader
        prepared = run(product)
        product.variants.destroy_all
        add(product, "v6", { "Version" => "Regular" }, position: 6)
        add(product, "v7", { "Version" => "Deluxe" }, position: 7)

        prepare(prepared.reload)

        listed = prepared.variants.reload.select(&:active?).sort_by(&:id).map { |variant| [ variant.variant_key, variant.edition, variant.origin_of("edition") ] }
        expect(listed).to eq([ %w[v6 Regular supplier], %w[v7 Deluxe supplier] ])
        expect(gap(prepared)).to be_nil
      end

      it "stands on what the rule gave only while no doubt is open: with one, the listing is read as before" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        product = reader
        prepared = run(product)
        product.variants.where(variant_key: %w[v0 v1 v3 v4]).destroy_all
        record = step(prepared)
        record.update_columns(result: record.result.merge("review" => [ { "code" => "variant_values_unconfirmed", "detail" => "The model was not sure." } ]))

        prepare(prepared.reload, force: %w[variant_values])

        expect(variant_requests).not_to be_empty
      end

      it "reads nothing together while the shop's entries were never read" do
        ShopReference.delete_all
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = run(reader)

        expect(step(prepared).details).not_to have_key("paired")
        expect(gap(prepared)).to include("The shop's editions and colours have not been read: read the shop's entries again.")
        expect(gap(prepared)).not_to include("The shop has no edition")
        expect(editions(prepared).uniq).to eq([ nil ])
      end

      # An edition a person emptied is not one they set (#116): the variant
      # is named, the others keep their names and letters.
      it "waits where a person emptied the editions of a figure's variants, and names those variants" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = run(reader)
        set(prepared, "v0", "")
        set(prepared, "v3", "")
        prepare(prepared.reload)

        expect(editions(prepared).map(&:presence)).to eq([ nil, "Regular B", "Combo", nil, "Exclusive B", "Exclusive Combo" ])
        expect(gap(prepared)).to eq(
          "\"No | Kim Dokja\", \"Extra Kim Dokja Bust | Kim Dokja\" have no edition, which other variants have. " \
          "\"No | Kim Dokja\" and \"Extra Kim Dokja Bust | Kim Dokja\" would be alike: 1:6."
        )
        expect(prepared.reload.state).to eq("review")
        expect(variant_requests).to be_empty

        set(prepared, "v0", "Limited")
        set(prepared, "v3", "Naughty")
        prepare(prepared.reload)
        expect(editions(prepared)).to eq([ "Limited", "Regular B", "Combo", "Naughty", "Exclusive B", "Exclusive Combo" ])
        expect(prepared.reload.state).to eq("ready")
      end

      it "reads a value a person handed back anew from the supplier's words" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = run(reader)
        set(prepared, "v0", "Limited")
        prepare(prepared.reload)

        Imports::Decisions.new(prepared.reload, by: owner).unlock("edition", variant: prepared.variants.find_by!(variant_key: "v0"))
        prepare(prepared.reload)

        expect(editions(prepared)).to eq(names)
        expect(edition_origins(prepared).uniq).to eq(%w[derived])
        expect(prepared.reload.state).to eq("ready")
      end

      it "gives a variant that is left out for its price its name all the same, and moves nothing when it returns" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        product = reader
        product.variants.find_by!(variant_key: "v0").update!(full_price: BigDecimal("30"))
        prepared = run(product)
        expect(prepared.variants.find_by!(variant_key: "v0")).to be_excluded
        expect(editions(prepared)).to eq(names)

        product.variants.find_by!(variant_key: "v0").update!(full_price: BigDecimal("300"))
        prepare(prepared.reload)
        expect(editions(prepared)).to eq(names)
        expect(prepared.reload.state).to eq("ready")
      end

      it "leaves a product of the shop what the rule gave it, asks nobody, and leaves a variant the supplier adds later to a person" do
        store_shop_values(editions: [ "Regular C", "Exclusive C" ], colours: [], scales: [])
        stub_model("Trio")
        product = two({ "DLC" => extra }, { "Figure" => %w[Tokomaki Sufolaki] }, studio: "Some Studio", character: "Trio")
        prepared = run(product)
        given = rows(prepared)
        link = prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7001", origin: "created", linked_by: owner)
        prepared.variants.each do |variant|
          link.shop_variants.create!(prepared_variant: variant, shopify_variant_id: "gid://shopify/ProductVariant/#{variant.id}",
                                     inventory_item_id: "gid://shopify/InventoryItem/#{variant.id}", basis: "created", sku: variant.sku)
        end

        prepare(prepared.reload, force: %w[variant_values])
        expect(rows(prepared)).to eq(given)
        expect(gap(prepared)).to be_nil

        add(product, "v4", { "DLC" => "No", "Figure" => "Third" }, position: 4)
        add(product, "v5", { "DLC" => "Extra Kim Dokja Bust", "Figure" => "Third" }, position: 5)
        prepare(prepared.reload)

        expect(rows(prepared).first(4)).to eq(given)
        expect(editions(prepared).last(2)).to eq([ nil, nil ])
        expect(gap(prepared)).to eq(
          "The variants \"No | Third\" and \"Extra Kim Dokja Bust | Third\" have no edition yet. The other variants got theirs from two options of the listing put together, " \
          "which was not done this time: the variant \"No | Tokomaki\" is in the shop already. Set the edition of these variants yourself; the others keep theirs."
        )

        set(prepared, "v4", "Regular C")
        set(prepared, "v5", "Exclusive C")
        prepare(prepared.reload)
        expect(gap(prepared)).to be_nil
        expect(rows(prepared).first(4)).to eq(given)
        expect(variant_requests).to be_empty
      end

      it "does not read the two options together where a variant is the shop's: the listing is read as before" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = Imports::Intake.call(reader)
        run(prepared)
        first = prepared.variants.order(:id).first
        prepared.variants.update_all(edition: nil, field_origins: {})
        link = prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7001", origin: "created", linked_by: owner)
        link.shop_variants.create!(prepared_variant: first, shopify_variant_id: "gid://shopify/ProductVariant/7101", inventory_item_id: "gid://shopify/InventoryItem/7201", basis: "created", sku: "sku-7101")

        prepare(prepared.reload, force: %w[variant_values])

        expect(step(prepared).details).not_to have_key("paired")
        expect(first.reload.edition).to be_nil
        expect(editions(prepared)).not_to include("Regular A", "Regular B", "Exclusive A")
        expect(gap(prepared)).to include(
          "The options \"DLC\" and \"Version\" were not combined into editions such as \"Regular A\": the variant \"No | Kim Dokja\" is in the shop already. " \
          "Set the edition of each variant yourself."
        )
      end

      it "does not read them together where a variant holds an edition the rule did not give: the listing is read as before" do
        stub_model("Kim Dokja & Yoo Joonghyuk", "Extra Kim Dokja Bust" => { "edition" => "Limited" })
        prepared = Imports::Intake.call(two({ "DLC" => extra }, { "Version" => [ "Kim Dokja" ] }))
        run(prepared)
        expect(step(prepared).details).not_to have_key("paired")
        prepared.variants.order(:id).zip([ %w[Regular derived], %w[Limited model] ]).each do |variant, (edition, origin)|
          variant.update_columns(edition: edition, field_origins: variant.field_origins.merge("edition" => origin))
        end
        add(prepared.supplier_product, "v2", { "DLC" => "No", "Version" => "Yoo Joonghyuk" }, position: 2)
        add(prepared.supplier_product, "v3", { "DLC" => "Extra Kim Dokja Bust", "Version" => "Yoo Joonghyuk" }, position: 3)

        prepare(prepared.reload)

        expect(step(prepared).details).not_to have_key("paired")
        expect(editions(prepared).compact - %w[Regular Limited]).to be_empty
        expect(variant_requests.size).to eq(2)
        # The sentence names the variant and what it holds, not "did not come from these options".
        expect(gap(prepared)).to include(
          "the variant \"Extra Kim Dokja Bust | Kim Dokja\" already has the edition \"Limited\" from an earlier run, which this rule does not replace. " \
          "Set the edition of each variant yourself."
        )
      end

      it "does not read them together where a variant holds a colour from an earlier run, and names it" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = Imports::Intake.call(reader)
        run(prepared)
        prepared.variants.update_all(edition: "Regular", field_origins: { "edition" => "derived" })
        last = prepared.variants.order(:id).last
        last.update_columns(color: "Red", field_origins: { "edition" => "derived", "color" => "model" })

        prepare(prepared.reload, force: %w[variant_values])

        expect(step(prepared).details).not_to have_key("paired")
        expect(editions(prepared) & names).to be_empty
        expect(gap(prepared)).to include(
          "the variant \"Extra Kim Dokja Bust | Both\" already has the colour \"Red\" from an earlier run, which this rule does not replace. Set the edition of each variant yourself."
        )
      end

      it "reads them together over the regular edition a variant got because no option gave one" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = Imports::Intake.call(reader)
        run(prepared)
        prepared.variants.each { |variant| variant.update_columns(edition: "Regular", field_origins: variant.field_origins.merge("edition" => "derived")) }

        prepare(prepared.reload, force: %w[variant_values])

        expect(editions(prepared)).to eq(names)
        expect(step(prepared).details).to include("paired" => %w[DLC Version])
      end

      it "does not read them together while a doubt about a variant is open" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = run(reader)
        record = step(prepared)
        record.update_columns(result: record.result.merge("review" => [ { "code" => "variant_values_unconfirmed", "detail" => "The model was not sure." } ]))
        prepared.variants.update_all(edition: nil, field_origins: {})

        prepare(prepared.reload, force: %w[variant_values])

        expect(step(prepared).details).not_to have_key("paired")
      end

      it "is not due again by what it wrote, and asks nobody on any later run" do
        stub_model("Kim Dokja & Yoo Joonghyuk")
        prepared = run(reader)

        expect(due(prepared)).to be_nil
        expect(prepare(prepared.reload).ran).to be_empty
        prepare(prepared.reload, force: %w[variant_values])
        expect(editions(prepared)).to eq(names)
        expect(due(prepared)).to be_nil
        expect(variant_requests).to be_empty
      end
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

    # #116: "Regular A" of one listing and "Regular A" of another are two
    # letters given in two orders.
    it "never joins a pair by a tier with a letter given in the supplier's order, and does by the set's name or a name the supplier wrote" do
      given = create(:prepared_variant, edition: "Regular A", scale: "1:6", field_origins: { "edition" => "derived" })
      other = create(:prepared_variant, edition: "Regular A", scale: "1:6", field_origins: { "edition" => "derived" })
      written = create(:prepared_variant, edition: "Regular A", scale: "1:6", field_origins: { "edition" => "supplier" })
      set = create(:prepared_variant, edition: "Exclusive Combo", scale: "1:6", field_origins: { "edition" => "derived" })

      expect(Imports::Successors::Rule::Pair.new(old: given, new: other)).not_to be_stated
      expect(Imports::Successors::Rule::Pair.new(old: written, new: other)).not_to be_stated
      expect(Imports::Successors::Rule::Pair.new(old: written, new: written)).to be_stated
      expect(Imports::Successors::Rule::Pair.new(old: set, new: set)).to be_stated
    end

    it "joins a pair by the supplier's own letters" do
      own = create(:prepared_variant, edition: "A", scale: "1:6", field_origins: { "edition" => "supplier" })
      other = create(:prepared_variant, edition: "A", scale: "1:6", field_origins: { "edition" => "supplier" })

      expect(Imports::Successors::Rule::Pair.new(old: own, new: other)).to be_stated
    end
  end
end
