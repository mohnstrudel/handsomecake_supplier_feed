require "rails_helper"

# What a preparation makes of a listing: variants, prices, images, names,
# SKUs, and what it leaves to a person.
RSpec.describe "Preparing a product for the shop" do
  let(:supplier) { create(:fnc_supplier) }
  let(:attributes) do
    {
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6",
      release_date: Date.new(2027, 6, 30), release_date_precision: "day"
    }
  end

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  def listing(variants: [ {} ], images: 2, **changes) = supplier_listing(variants: variants, images: images, **attributes, **changes)
  def analysis(**changes) = openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge(changes.stringify_keys)))
  def review_codes(prepared) = codes(prepared.reload.review_reasons)
  def note_codes(prepared) = codes(prepared.reload.notes)
  def variant_of(prepared, key) = prepared.variants.reload.detect { |variant| variant.variant_key == key }

  describe "variants" do
    # The shop's entries the option values below are read against (#73).
    before { store_shop_values(editions: %w[Regular Deluxe Naughty], colours: %w[Pink Black]) }

    it "become the shop's variants, each with its edition, scale and SKU" do
      prepared = prepare(listing(scale: "1:4, 1:6", variants: [
        { variant_key: "regular", options: { "Edition" => "Regular", "Scale" => "1/6" }, full_price: BigDecimal("300") },
        { variant_key: "deluxe", options: { "Edition" => "Deluxe Version", "Scale" => "1/4 Scale" }, full_price: BigDecimal("520") }
      ])).prepared

      expect(prepared.variants.map { |variant| [ variant.name, variant.sku, variant.price_status ] }).to eq([
        [ "Regular / 1:6", "dragon-studio-messmer-regular-1-to-6", "calculated" ],
        [ "Deluxe / 1:4", "dragon-studio-messmer-deluxe-1-to-4", "calculated" ]
      ])
      expect(prepared.title).to eq("Elden Ring - Messmer | 1:4/1:6 Resin Statues | by Dragon Studio")
      expect(prepared.state).to eq("ready")
      expect(prepared.variants.flat_map { |variant| variant.sources.map(&:role) }).to eq(%w[base base])
    end

    # The owner, 2026-12-09: what the variants do not differ in is no part of a SKU.
    it "have a SKU of studio and character when the product has one variant" do
      prepared = prepare(listing).prepared

      expect(prepared.variants.sole).to have_attributes(edition: "Regular", scale: "1:6", sku: "dragon-studio-messmer")
      expect(prepared.title).to eq("Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio")
    end

    it "name in their SKUs only what they differ in" do
      scales = prepare(listing(scale: "1:4, 1:6", variants: [
        { variant_key: "small", options: { "Scale" => "1/6" } }, { variant_key: "large", options: { "Scale" => "1/4" }, full_price: BigDecimal("520") }
      ])).prepared
      editions = prepare(listing(external_id: "editions", studio: "Other Studio", variants: [
        { variant_key: "regular", options: { "Edition" => "Regular" } }, { variant_key: "deluxe", options: { "Edition" => "Deluxe" }, full_price: BigDecimal("520") }
      ])).prepared

      expect(scales.variants.map(&:sku)).to eq(%w[dragon-studio-messmer-1-to-6 dragon-studio-messmer-1-to-4])
      expect(editions.variants.map(&:sku)).to eq(%w[other-studio-messmer-regular other-studio-messmer-deluxe])
      expect(editions.variants.map(&:scale)).to eq(%w[1:6 1:6])
    end

    it "tell a colour apart: as an option of its own and as a part of the SKU" do
      prepared = prepare(listing(variants: [
        { variant_key: "pink", options: { "Color" => "Pink" } }, { variant_key: "black", options: { "Color" => "Black" } }
      ])).prepared

      expect(prepared.variants.map { |variant| [ variant.edition, variant.color, variant.sku ] }).to eq([
        [ "Regular", "Pink", "dragon-studio-messmer-pink" ],
        [ "Regular", "Black", "dragon-studio-messmer-black" ]
      ])
      expect(prepared.title).to eq("Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio")
      expect(prepared.state).to eq("ready")
    end

    # #73, check 12: a colour some variants have and others lack is a gap
    # (the plan's option_value_missing said so only at the push).
    it "leave a variant without a colour plain next to one that has a colour, and report it" do
      prepared = prepare(listing(variants: [ { variant_key: "plain" }, { variant_key: "pink", options: { "Color" => "Pink" } } ])).prepared

      expect(prepared.variants.map(&:sku)).to eq(%w[dragon-studio-messmer dragon-studio-messmer-pink])
      expect(review_codes(prepared)).to eq(%w[variant_values_missing])
      expect(prepared.review_reasons.first["detail"]).to include("has no colour, which other variants have")
      expect(prepared.state).to eq("review")
    end

    it "never share a SKU" do
      prepared = prepare(listing(variants: [
        { variant_key: "a", options: { "Edition" => "Regular" } }, { variant_key: "b", options: { "Edition" => "Standard" } }
      ])).prepared

      expect(prepared.variants.map(&:sku)).to eq([ nil, nil ])
      # #73, check 12: two variants alike are a gap of the variants already.
      expect(review_codes(prepared)).to eq(%w[variant_values_missing sku_not_unique])
      expect(prepared.state).to eq("review")
    end

    # #73: a value code does not read is asked about, also where every
    # variant has it; a sure answer without an edition leaves Regular.
    it "are the regular edition where a model is sure the one variant's option value names none" do
      prepared = prepare(listing(variants: [ { variant_key: "odd", options: { "Style" => "Battle Damaged" } } ])).prepared

      expect(prepared.variants.sole).to have_attributes(edition: "Regular", sku: "dragon-studio-messmer", unresolved_options: [])
      expect(asked).to include("variant_options")
      expect(review_codes(prepared)).to eq([])
      expect(prepared.state).to eq("ready")
    end

    it "have no SKU where the edition is not known and other variants have one" do
      stub_openai_pipeline("variant_options" => openai_http(openai_refusal))
      prepared = prepare(listing(variants: [
        { variant_key: "deluxe", options: { "Edition" => "Deluxe" } }, { variant_key: "odd", options: { "Style" => "Battle Damaged" } }
      ])).prepared

      expect(prepared.variants.map(&:sku)).to eq([ "dragon-studio-messmer-deluxe", nil ])
      expect(variant_of(prepared, "odd").unresolved_options).to eq([ { "name" => "Style", "value" => "Battle Damaged" } ])
      expect(review_codes(prepared)).to eq(%w[variant_values_missing sku_incomplete])
      # The variant is called by what is known of it.
      expect(prepared.review_reasons.last["detail"]).to eq("No SKU without the edition of 1:6.")
    end

    # The owner, 2026-12-09: a scale nobody states is left out everywhere.
    it "have no scale when the supplier states none: none is worked out from the height" do
      prepared = prepare(listing(scale: nil, dimensions: { "height" => 30, "unit" => "cm" })).prepared

      expect(prepared.variants.sole).to have_attributes(scale: nil, name: "Regular", sku: "dragon-studio-messmer")
      expect(prepared.title).to eq("Elden Ring - Messmer | Resin Statue | by Dragon Studio")
      expect(prepared.notes).to be_empty
      expect(prepared.state).to eq("ready")
    end

    it "are left out below the minimum price, with a note" do
      prepared = prepare(listing(scale: "1:4, 1:6", variants: [
        { variant_key: "small", options: { "Scale" => "1/6" }, full_price: BigDecimal("49.99") },
        { variant_key: "large", options: { "Scale" => "1/4" }, full_price: BigDecimal("50.00") }
      ])).prepared

      expect(variant_of(prepared, "small")).to have_attributes(status: "excluded", status_reasons: [ "below_minimum_price" ], price_status: "pending", price_eur: nil, sku: nil)
      # A variant that is not offered tells nothing apart.
      expect(variant_of(prepared, "large")).to have_attributes(status: "active", price_status: "calculated", sku: "dragon-studio-messmer")
      expect(prepared.title).to eq("Elden Ring - Messmer | 1:4 Resin Statue | by Dragon Studio")
      expect(note_codes(prepared)).to eq(%w[variants_below_minimum])
      expect(prepared.state).to eq("ready")
    end

    it "exclude the product when every one of them is below the minimum price, before a model is asked" do
      prepared = prepare(listing(variants: [ { full_price: BigDecimal("49.99") } ])).prepared

      expect(prepared.state).to eq("excluded")
      expect(codes(prepared.exclusion_reasons)).to eq(%w[below_minimum_price])
      expect(step_states(prepared)).to include("variants" => "succeeded", "pricing" => "skipped", "image_review" => "skipped")
      expect(openai_requests).to be_empty
    end

    it "are withdrawn, not deleted, when the supplier no longer offers them" do
      product = listing(scale: "1:4, 1:6", variants: [
        { variant_key: "small", options: { "Scale" => "1/6" } }, { variant_key: "large", options: { "Scale" => "1/4" }, full_price: BigDecimal("520") }
      ])
      prepared = prepare(product).prepared
      expect(variant_of(prepared, "small").sku).to eq("dragon-studio-messmer-1-to-6")
      product.variants.find_by(variant_key: "large").destroy!

      prepare(prepared)

      expect(variant_of(prepared, "large")).to have_attributes(status: "withdrawn", status_reasons: [ "not_listed" ], sku: nil, price_eur: be_present)
      # The SKU of the one that is left stays: the other was offered.
      expect(variant_of(prepared, "small")).to have_attributes(status: "active", sku: "dragon-studio-messmer-1-to-6")
      expect(prepared.reload.title).to eq("Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio")
    end

    it "come back when the supplier offers them again" do
      product = listing(variants: [ { variant_key: "only" } ])
      prepared = prepare(product).prepared
      price = prepared.variants.sole.price_eur
      product.variants.sole.destroy!
      prepare(prepared)
      create(:product_variant, product: product, variant_key: "only")

      prepare(prepared)

      expect(prepared.variants.reload.sole).to have_attributes(status: "active", sku: "dragon-studio-messmer", price_eur: price)
      expect(prepared.variants.sole.sources.count).to eq(1)
    end

    it "keep their SKU and their price when the names are built again" do
      prepared = prepare(listing, random: fixed_random(1)).prepared
      before = prepared.variants.sole.attributes.slice("sku", "price_eur", "price_surcharge_eur")

      expect(prepare(prepared, force: %w[variants pricing identity], random: fixed_random(3)).ran).to eq(%w[variants pricing identity])

      expect(prepared.variants.reload.sole.attributes.slice("sku", "price_eur", "price_surcharge_eur")).to eq(before)
      expect(before["sku"]).to eq("dragon-studio-messmer")
      expect(prepared.reload.state).to eq("ready")
    end

    it "need a person when the full price is not known, and are never priced from the deposit" do
      prepared = prepare(listing(variants: [ { full_price: nil, deposit_price: BigDecimal("100") } ])).prepared

      expect(prepared.variants.sole).to have_attributes(supplier_price_usd: nil, price_status: "unavailable", price_eur: nil, cost_per_item_eur: nil)
      expect(review_codes(prepared)).to eq(%w[full_price_unknown])
    end

    it "need a person when the price is not in USD" do
      prepared = prepare(listing(variants: [ { currency: "EUR" } ])).prepared

      expect(prepared.variants.sole).to have_attributes(supplier_price_usd: nil, price_status: "unavailable")
      expect(review_codes(prepared)).to eq(%w[currency_not_usd])
    end

    it "need a person when the listing has none" do
      prepared = prepare(listing(variants: [])).prepared

      expect(review_codes(prepared)).to include("no_variants")
      expect(prepared.state).to eq("review")
    end
  end

  describe "prices" do
    def priced(usd, random: fixed_random(0), **changes)
      prepare(listing(variants: [ { variant_key: "only", full_price: BigDecimal(usd) } ], **changes), random: random).prepared
    end

    it "are calculated from the full price, the ECB rate and the shipping tier" do
      variant = priced("300.00").variants.sole
      quote = Pricing::Calculator.call(full_price_usd: BigDecimal("300"), usd_per_eur: BigDecimal("1.0865"), surcharge_eur: 0)

      expect(variant).to have_attributes(
        purchase_price_eur: quote.purchase_price_eur, shipping_cost_eur: BigDecimal("150"), gross_price_eur: quote.gross_price_eur,
        price_eur: BigDecimal("820"), cost_per_item_eur: BigDecimal("456.12"), price_surcharge_eur: 0
      )
    end

    it "carry one of the four surcharges, drawn once and kept for every later calculation" do
      prepared = priced("300.00", random: fixed_random(2))
      expect(prepared.variants.sole).to have_attributes(price_surcharge_eur: 15, price_eur: BigDecimal("835"))

      prepared.supplier_product.variants.sole.update!(full_price: BigDecimal("320.00"))
      prepare(prepared, random: fixed_random(0))

      expect(prepared.variants.reload.sole).to have_attributes(price_surcharge_eur: 15, supplier_price_usd: BigDecimal("320"))
      expect(prepared.variants.sole.price_eur % 10).to eq(5)
    end

    it "draw the surcharge for each variant by itself" do
      draws = [ 1, 3 ].each
      random = Object.new
      random.define_singleton_method(:random_number) { |_size| draws.next }
      prepared = prepare(listing(variants: [
        { variant_key: "a", options: { "Edition" => "Regular" } }, { variant_key: "b", options: { "Edition" => "Deluxe" } }
      ]), random: random).prepared

      expect(prepared.variants.map(&:price_surcharge_eur)).to eq([ 5, 20 ])
      expect(prepared.variants.map(&:price_eur)).to eq([ BigDecimal("825"), BigDecimal("840") ])
    end

    it "go up when the supplier raises the price" do
      prepared = priced("300.00")
      prepared.supplier_product.variants.sole.update!(full_price: BigDecimal("340.00"))

      prepare(prepared)

      expect(prepared.variants.reload.sole).to have_attributes(supplier_price_usd: BigDecimal("340"), price_eur: BigDecimal("880"), price_status: "calculated")
      expect(note_codes(prepared)).to be_empty
    end

    it "stay when the supplier lowers the price; the cost follows" do
      prepared = priced("300.00")
      prepared.supplier_product.variants.sole.update!(full_price: BigDecimal("250.00"))

      prepare(prepared)

      expect(prepared.variants.reload.sole).to have_attributes(supplier_price_usd: BigDecimal("250"), price_eur: BigDecimal("820"), cost_per_item_eur: BigDecimal("360.10"), shipping_cost_eur: BigDecimal("100"))
      expect(note_codes(prepared)).to eq(%w[price_kept])
      expect(prepared.notes.sole["detail"]).to include("stays at 820 EUR")
      expect(prepared.state).to eq("ready")
    end

    it "use the latest rate at the time of the calculation and keep it with the price" do
      ExchangeRate.delete_all
      store_rate("1.0865", date: Date.current - 1)
      prepared = priced("300.00")
      expect(prepared.variants.sole).to have_attributes(usd_per_eur: BigDecimal("1.0865"), exchange_rate_date: Date.current - 1)

      store_rate("1.2000", date: Date.current)
      prepared.supplier_product.variants.sole.update!(full_price: BigDecimal("400.00"))
      prepare(prepared)

      expect(prepared.variants.reload.sole).to have_attributes(usd_per_eur: BigDecimal("1.2"), exchange_rate_date: Date.current)
    end

    it "are a person's to set from 1000 USD on" do
      expect(priced("999.99").variants.sole).to have_attributes(price_status: "calculated", shipping_cost_eur: BigDecimal("350"))

      prepared = priced("1000.00", external_id: "second", studio: "Other Studio")
      expect(prepared.variants.sole).to have_attributes(price_status: "manual_required", price_eur: nil, purchase_price_eur: be_present, sku: be_present)
      # And the shipping: the rules name none from 1000 USD on (#48).
      expect(review_codes(prepared)).to eq(%w[manual_price_required shipping_cost_required])
      expect(prepared.state).to eq("review")
    end

    it "are kept as a person set them, whatever the supplier does" do
      prepared = priced("1000.00")
      variant = prepared.variants.sole
      # From 1000 USD on a person sets the price and enters the shipping (#48).
      variant.correct(price_eur: BigDecimal("2499"), manual_shipping_cost_eur: BigDecimal("400"))
      variant.save!

      prepare(prepared)
      expect(prepared.variants.reload.sole).to have_attributes(price_status: "manual", price_eur: BigDecimal("2499"))
      expect(prepared.reload).to have_attributes(state: "ready", review_reasons: [])

      prepared.supplier_product.variants.sole.update!(full_price: BigDecimal("1200.00"))
      prepare(prepared)
      expect(prepared.variants.reload.sole).to have_attributes(price_status: "manual", price_eur: BigDecimal("2499"), supplier_price_usd: BigDecimal("1200"))
    end

    it "wait for a rate instead of being estimated" do
      ExchangeRate.delete_all
      create(:exchange_rate, rate_date: Date.current - 8, fetched_at: 8.days.ago)
      feed = stub_request(:get, Pricing::EcbFeed::URL).to_return(status: 503)

      prepared = priced("300.00")

      expect(feed).to have_been_requested.at_least_once
      expect(prepared.steps.find_by(name: "pricing")).to have_attributes(status: "blocked", blocked_reason: "no_exchange_rate", attempts: 0)
      expect(prepared.variants.sole).to have_attributes(price_status: "pending", price_eur: nil, usd_per_eur: nil)
      expect(step_states(prepared)).to include("identity" => "succeeded", "translation" => "succeeded")
      expect(prepared.state).to eq("waiting")

      store_rate
      expect(prepare(prepared).ran).to eq(%w[pricing])
      expect(prepared.reload.state).to eq("ready")
    end

    it "read the ECB's rate when none is stored" do
      ExchangeRate.delete_all
      stub_request(:get, Pricing::EcbFeed::URL).to_return(status: 200, body: Rails.root.join("spec/fixtures/ecb/eurofxref-daily.xml").read, headers: { "Content-Type" => "text/xml" })

      prepared = travel_to(Time.zone.local(2026, 12, 8, 9)) { priced("300.00") }

      expect(prepared.variants.sole).to have_attributes(usd_per_eur: BigDecimal("1.0865"), exchange_rate_date: Date.new(2026, 12, 7), price_status: "calculated")
    end

    describe "with an addon the supplier sells separately" do
      it "add its full price, which can change the shipping tier" do
        prepared = priced("180.00")
        expect(prepared.variants.sole).to have_attributes(shipping_cost_eur: BigDecimal("50"), price_eur: BigDecimal("440"))
        addon = listing(original_title: "Messmer DLC Head", external_id: "dlc", variants: [ { full_price: BigDecimal("40.00") } ]).variants.sole
        prepared.variants.sole.sources.create!(product_variant: addon, role: "addon")

        expect(prepare(prepared).ran).to eq(%w[variants pricing])

        expect(prepared.variants.reload.sole).to have_attributes(supplier_price_usd: BigDecimal("220"), shipping_cost_eur: BigDecimal("100"))
        expect(prepared.variants.sole.price_eur).to eq(Pricing::Calculator.call(full_price_usd: BigDecimal("220"), usd_per_eur: BigDecimal("1.0865"), surcharge_eur: 0).price_eur)
        expect(prepared.variants.sole.price_eur).to be > BigDecimal("440")
      end

      it "reads several addons in the order they were attached, not in that of an index" do
        prepared = priced("180.00")
        first, second = %w[one two].map { |id| listing(original_title: "Messmer DLC #{id}", external_id: "dlc-#{id}", variants: [ { full_price: BigDecimal("40.00") } ]).variants.sole }
        [ second, first ].each { |addon| prepared.variants.sole.sources.create!(product_variant: addon, role: "addon") }

        [ :id, { id: :desc } ].each do |order|
          product = PreparedProduct.find(prepared.id)
          product.variants.each { |variant| variant.association(:sources).target = variant.sources.reorder(order).to_a }
          step = Imports::Steps::ReadVariants.new(Imports::Context.new(prepared: product, product: product.supplier_product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil))
          expect(step.input["addons"].map(&:second)).to eq([ second.id, first.id ])
        end
      end

      it "need a person when the addon's price is not known" do
        prepared = priced("180.00")
        addon = listing(original_title: "Messmer DLC Head", external_id: "dlc", variants: [ { full_price: nil } ]).variants.sole
        prepared.variants.sole.sources.create!(product_variant: addon, role: "addon")

        prepare(prepared)

        expect(prepared.variants.reload.sole).to have_attributes(supplier_price_usd: nil, price_status: "unavailable", price_eur: BigDecimal("440"))
        expect(review_codes(prepared)).to eq(%w[full_price_unknown])
      end
    end

    it "do not count an option twice that the supplier's variant price already contains" do
      prepared = prepare(listing(variants: [
        { variant_key: "regular", options: { "Edition" => "Regular" }, full_price: BigDecimal("180.00") },
        { variant_key: "deluxe", name: "Deluxe (with DLC head)", options: { "Edition" => "Deluxe" }, full_price: BigDecimal("220.00") }
      ]), random: fixed_random(0)).prepared

      expect(prepared.variants.map(&:supplier_price_usd)).to eq([ BigDecimal("180"), BigDecimal("220") ])
      expect(prepared.variants.map(&:shipping_cost_eur)).to eq([ BigDecimal("50"), BigDecimal("100") ])
    end
  end

  describe "images" do
    # Two of three are left: with one of two, a person would look first
    # (few_images_left, spec/services/imports/few_images_left_spec.rb).
    it "are left out one by one when one shows too much; the product goes on" do
      stub_openai_pipeline("content_review" => openai_review(1 => "approved", 2 => [ "excluded", "exposed_genitals", "Uncovered." ], 3 => "approved"))

      prepared = prepare(listing(images: 3)).prepared

      expect(prepared.images.map { |image| [ image.status, image.reasons ] }).to eq([ [ "approved", [] ], [ "excluded", [ "exposed_genitals" ] ], [ "approved", [] ] ])
      expect(prepared.images.map(&:image_review)).to all(be_present)
      expect(note_codes(prepared)).to eq(%w[images_excluded])
      expect(prepared.state).to eq("ready")
      analysis_request = openai_requests.find { |body| openai_schema(body) == "product_analysis" }
      expect(openai_images(analysis_request).size).to eq(2)
    end

    it "exclude the whole product when one shows what the shop never sells, and nothing more is asked" do
      stub_openai_pipeline("content_review" => openai_review(1 => "approved", 2 => [ "excluded", "explicit_sexual_act" ]))

      prepared = prepare(listing).prepared

      expect(prepared).to have_attributes(state: "excluded", eligibility: "excluded")
      expect(prepared.exclusion_reasons).to eq([ { "code" => "explicit_content", "detail" => "explicit_sexual_act", "step" => "image_review" } ])
      expect(step_states(prepared)).to include("pricing" => "succeeded", "image_review" => "succeeded", "analysis" => "skipped", "copy" => "skipped")
      expect(asked.uniq).to eq(%w[content_review])
    end

    it "never let a possibly sexualised minor through, not even as a draft" do
      stub_openai_pipeline("content_review" => openai_review(1 => [ "excluded", "sexualised_minor" ], 2 => "approved"))

      prepared = prepare(listing).prepared

      expect(prepared.state).to eq("excluded")
      expect(prepared.images.first.status).to eq("excluded")
      expect(asked.uniq).to eq(%w[content_review])
    end

    it "wait for a person when a model is not sure" do
      stub_openai_pipeline("content_review" => openai_review(1 => "approved", 2 => [ "uncertain", "possible_minor", "Hard to say." ]))

      prepared = prepare(listing).prepared

      expect(prepared.images.map(&:status)).to eq(%w[approved manual_review])
      expect(review_codes(prepared)).to eq(%w[images_need_review])
      expect(prepared).to have_attributes(state: "review", eligibility: "manual_review")
      analysis_request = openai_requests.find { |body| openai_schema(body) == "product_analysis" }
      expect(openai_images(analysis_request).size).to eq(1)
    end

    it "are not shown to a model for analysis when none was approved" do
      stub_openai_pipeline("content_review" => openai_review(1 => [ "excluded", "exposed_genitals" ], 2 => [ "excluded", "exposed_genitals" ]))

      prepared = prepare(listing).prepared

      expect(review_codes(prepared)).to include("no_approved_image", "character_unconfirmed")
      expect(asked.uniq).to eq(%w[content_review])
      expect(prepared).to have_attributes(analysis: nil, copy: nil, translations: nil, character: "Messmer the Impaler", state: "review")
      expect(prepared.franchise.name).to eq("Elden Ring")
    end

    it "are a case for a person when the listing has none" do
      prepared = prepare(listing(images: 0)).prepared

      expect(review_codes(prepared)).to include("no_images")
      expect(openai_requests).to be_empty
      expect(prepared.state).to eq("review")
      expect(prepared.variants.sole.price_status).to eq("calculated")
    end

    it "follow the gallery: a new image is reviewed, a removed one is forgotten" do
      product = listing
      prepared = prepare(product).prepared
      product.images.first.destroy!
      added = create(:product_image, product: product, position: 5)
      openai_requests.clear

      result = prepare(prepared)

      expect(result.ran).to include("image_review", "analysis")
      expect(prepared.images.reload.map(&:product_image)).to eq([ product.images.reload.first, added ])
      expect(asked.count("content_review")).to eq(1)
      expect(openai_text(openai_requests.first)).to start_with("Single image.")
    end
  end

  describe "what the model sees" do
    it "excludes a product that is clearly not a statue" do
      stub_openai_pipeline("product_analysis" => analysis(product_type: "plush"))

      prepared = prepare(listing).prepared

      expect(prepared.state).to eq("excluded")
      expect(prepared.exclusion_reasons.sole).to include("code" => "not_a_statue", "detail" => "The model sees: plush.")
      expect(asked).to eq(%w[content_review product_analysis])
    end

    it "leaves the decision to a person when it is not sure, or sees a bust" do
      stub_openai_pipeline("product_analysis" => analysis(product_type: "action_figure", product_type_confidence: "low"))
      expect(review_codes(prepare(listing).prepared)).to eq(%w[product_type_unclear])

      stub_openai_pipeline("product_analysis" => analysis(product_type: "bust"))
      expect(review_codes(prepare(listing(external_id: "bust", studio: "Other Studio")).prepared)).to eq(%w[product_type_unclear])
    end

    it "passes on what it was unsure about" do
      stub_openai_pipeline("product_analysis" => analysis(concerns: [ "The base may be sold separately." ]))

      prepared = prepare(listing).prepared

      expect(prepared.review_reasons.sole).to include("code" => "model_concerns", "detail" => "The base may be sold separately.")
    end

    # What must still reach a person (#98): the step passes on every concern as it stands, and what the model says of
    # the versions stands in for none.
    describe "the model's concerns (#98)" do
      let(:seen) { "Two versions: one on a plain base, one on a ship's deck. The Ex parts are in none of these photos." }
      let(:letters) { [ { variant_key: "a", options: { "Version" => "A" } }, { variant_key: "b", options: { "Version" => "B" } } ] }

      def refusal(prepared) = Imports::Automation::DraftCheck.new.refusal(prepared.reload, nil)&.code

      {
        "another character or product" => [ "The photos show Rellana, the listing names Messmer.", {} ],
        "more statues than the listing offers versions" => [ "The photos show three visibly different statues, the listing offers two versions.", :letters ],
        "contents no photo matches, said of every version" => [ "The title names an LED flame; the photos show the whole statue without one.", {} ],
        "several products the options do not offer" => [ "The listing sells a statue and a separate display case.", {} ],
        "anything else to check" => [ "A size chart in photo 4 says 1/4, the listing says 1/6.", {} ],
        "a doubt about the product type" => [ "The joints in photo 2 may belong to an action figure.", {} ],
        # A concern that names versions, a photo or an edition is passed on like any other: no code reads its text.
        "a sentence about versions all the same" => [ "The listing offers Regular and Ex variants, but the photos show another character.", {} ]
      }.each do |name, (sentence, variants)|
        it "leave the product to a person: #{name}" do
          store_shop_values(editions: %w[Regular Deluxe A B], colours: [])
          stub_openai_pipeline("product_analysis" => analysis(concerns: [ sentence ], versions_seen: seen))

          prepared = prepare(variants == :letters ? listing(variants: letters) : listing).prepared

          expect(prepared.review_reasons).to include(a_hash_including("code" => "model_concerns", "detail" => sentence, "step" => "analysis"))
          expect(prepared.state).to eq("review")
          expect(refusal(prepared)).to eq("not_ready")
          expect(prepared.notes).to include(a_hash_including("code" => "versions_in_photos", "detail" => seen))
        end
      end

      it "are all named in one reason, with the note beside them" do
        stub_openai_pipeline("product_analysis" => analysis(concerns: [ "Another character is shown.", "A display case is sold with it." ], versions_seen: seen))

        prepared = prepare(listing).prepared

        expect(prepared.review_reasons.sole).to include("code" => "model_concerns", "detail" => "Another character is shown. | A display case is sold with it.")
        expect(note_codes(prepared)).to eq(%w[versions_in_photos])
      end

      it "are none where the model only says what it saw of the versions: the product is ready" do
        stub_openai_pipeline("product_analysis" => analysis(versions_seen: seen))

        prepared = prepare(listing).prepared

        expect(prepared).to have_attributes(state: "ready", review_reasons: [], exclusion_reasons: [])
        expect(prepared.notes.sole).to eq("code" => "versions_in_photos", "detail" => seen, "step" => "analysis")
        expect(refusal(prepared)).to eq("no_dry_run")
      end
    end

    it "is a case for a person when the model refuses" do
      stub_openai_pipeline("product_analysis" => openai_http(openai_refusal))

      prepared = prepare(listing).prepared

      expect(review_codes(prepared)).to include("analysis_refused")
      expect(prepared).to have_attributes(analysis: nil, copy: nil, state: "review")
      expect(asked).not_to include("product_copy")
    end

    it "is kept as it was given, apart from the supplier data" do
      prepared = prepare(listing).prepared

      expect(prepared.analysis).to eq(AiHelpers::SAMPLE_ANALYSIS)
      expect(prepared.supplier_product.reload.character).to eq("Messmer the Impaler")
    end
  end

  describe "the franchise" do
    it "is proposed when the shop does not have it yet, and waits for a person to confirm it" do
      stub_openai_pipeline(
        "product_analysis" => analysis(franchise: "Hollow Knight: Silksong", characters: [ { "name" => "Hornet", "confidence" => "high" } ]),
        "franchise_resolution" => openai_http(openai_answer({ "match" => nil, "short_name" => "Hollow Knight", "confidence" => "high" }))
      )

      prepared = prepare(listing(franchise: "Hollow Knight: Silksong", character: "Hornet")).prepared

      expect(prepared.franchise).to have_attributes(name: "Hollow Knight", official_name: "Hollow Knight: Silksong", status: "proposed", origin: "model")
      expect(prepared.origin_of(:franchise_id)).to eq("model")
      expect(review_codes(prepared)).to eq(%w[franchise_unconfirmed])
      expect(prepared.title).to eq("Hollow Knight - Hornet | 1:6 Resin Statue | by Dragon Studio")

      prepared.franchise.update!(status: "confirmed")
      expect(prepare(prepared).ran).to be_empty
      expect(prepared.reload).to have_attributes(state: "ready", review_reasons: [])
    end

    it "is found under another spelling without a model, once a model matched it" do
      create(:franchise, name: "Tensura", official_name: "That Time I Got Reincarnated as a Slime")
      slime = { franchise: "Tensei Shitara Slime Datta Ken", characters: [ { "name" => "Rimuru", "confidence" => "high" } ] }
      stub_openai_pipeline(
        "product_analysis" => analysis(**slime),
        "franchise_resolution" => openai_http(openai_answer({ "match" => "Tensura", "short_name" => nil, "confidence" => "high" }))
      )

      first = prepare(listing(franchise: "Tensei Shitara Slime Datta Ken", character: "Rimuru")).prepared
      second = prepare(listing(franchise: "Tensei Shitara Slime Datta Ken", character: "Rimuru", studio: "Other Studio", external_id: "second")).prepared

      expect([ first, second ].map { |prepared| prepared.franchise.name }).to eq(%w[Tensura Tensura])
      expect(asked.count("franchise_resolution")).to eq(1)
      expect(Franchise.count).to eq(2)
      expect(first.title).to eq("Tensura - Rimuru | 1:6 Resin Statue | by Dragon Studio")
      expect(first.state).to eq("ready")
    end

    it "carries its short name in the title and its full title in the description" do
      create(:franchise, name: "Re:Zero", official_name: "Re:Zero - Starting Life in Another World")
      stub_openai_pipeline("product_analysis" => analysis(franchise: "Re:Zero - Starting Life in Another World", characters: [ { "name" => "Emilia", "confidence" => "high" } ]))

      prepared = prepare(listing(franchise: "Re:Zero - Starting Life in Another World", character: "Emilia")).prepared

      expect(prepared.title).to eq("Re:Zero - Emilia | 1:6 Resin Statue | by Dragon Studio")
      expect(asked).not_to include("franchise_resolution")
      copy_request = openai_requests.find { |body| openai_schema(body) == "product_copy" }
      expect(openai_text(copy_request)).to include("Re:Zero - Starting Life in Another World (Re:Zero)")
    end

    it "is the supplier's when the model saw another one of the shop, and a person settles it" do
      create(:franchise, name: "Dark Souls")
      stub_openai_pipeline("product_analysis" => analysis(franchise: "Dark Souls"))

      prepared = prepare(listing).prepared

      expect(prepared.franchise.name).to eq("Elden Ring")
      expect(review_codes(prepared)).to eq(%w[franchise_conflict])
      expect(FranchiseCharacter.count).to eq(0)
      expect(asked).not_to include("franchise_resolution")
    end

    it "is not taken from a match the model is unsure of" do
      stub_openai_pipeline(
        "product_analysis" => analysis(franchise: "Shadow of the Erdtree Chronicles"),
        "franchise_resolution" => openai_http(openai_answer({ "match" => "Elden Ring", "short_name" => nil, "confidence" => "low" }))
      )

      prepared = prepare(listing(franchise: nil)).prepared

      expect(prepared.franchise).to be_nil
      expect(review_codes(prepared)).to contain_exactly("franchise_uncertain", "franchise_unknown")
      expect(FranchiseAlias.where(name: "Shadow of the Erdtree Chronicles")).to be_empty
      expect(prepared.title).to eq("Messmer | 1:6 Resin Statue | by Dragon Studio")
    end

    it "is found through a character the shop knows when nobody names a franchise" do
      Franchises::Directory.new.add_character(Franchise.find_by!(name: "Elden Ring"), "Messmer", origin: "shop")
      stub_openai_pipeline("product_analysis" => analysis(franchise: nil, franchise_confidence: "low"))

      prepared = prepare(listing(franchise: nil)).prepared

      expect(prepared.franchise.name).to eq("Elden Ring")
      expect(prepared.steps.find_by(name: "franchise").details).to include("source" => "character")
      expect(asked).not_to include("franchise_resolution")
      expect(prepared.state).to eq("ready")
    end

    it "stays unknown, for a person, when nothing names it" do
      stub_openai_pipeline("product_analysis" => analysis(franchise: nil, franchise_confidence: "low"))

      prepared = prepare(listing(franchise: nil)).prepared

      expect(prepared.franchise).to be_nil
      expect(review_codes(prepared)).to eq(%w[franchise_unknown])
      expect(prepared.title).to eq("Messmer | 1:6 Resin Statue | by Dragon Studio")
    end

    it "remembers the characters it was sure of" do
      prepare(listing)

      expect(Franchise.find_by!(name: "Elden Ring").characters.pluck(:name)).to eq(%w[Messmer])
    end

    it "is a person's when a person set it" do
      prepared = prepare(listing).prepared
      other = create(:franchise, name: "Shadow of the Erdtree")
      prepared.correct(franchise_id: other.id)
      prepared.save!
      stub_openai_pipeline("product_analysis" => analysis(franchise: "Dark Souls", theme: "Impaler"))
      prepared.supplier_product.update!(description: "A new text.")

      prepare(prepared)

      expect(prepared.reload.franchise).to eq(other)
      expect(prepared.title).to eq("Shadow of the Erdtree - Messmer | 1:6 Resin Statue | by Dragon Studio")
      expect(asked).not_to include("franchise_resolution")
    end
  end

  describe "the character" do
    it "is the supplier's wording, to be confirmed, when the model is not sure" do
      stub_openai_pipeline("product_analysis" => analysis(characters: [ { "name" => "Messmer", "confidence" => "low" } ]))

      prepared = prepare(listing).prepared

      expect(prepared).to have_attributes(character: "Messmer the Impaler", title: "Elden Ring - Messmer the Impaler | 1:6 Resin Statue | by Dragon Studio")
      expect(prepared.origin_of(:character)).to eq("supplier")
      expect(review_codes(prepared)).to eq(%w[character_unconfirmed])
    end

    it "names up to three characters of a group" do
      stub_openai_pipeline("product_analysis" => analysis(characters: [ { "name" => "Messmer", "confidence" => "high" }, { "name" => "Malenia", "confidence" => "medium" } ]))

      prepared = prepare(listing).prepared

      expect(prepared.character).to eq("Messmer & Malenia")
      expect(prepared.variants.sole.sku).to eq("dragon-studio-messmer-malenia")
    end

    it "is left to a person for a larger group" do
      names = %w[Messmer Malenia Radahn Ranni]
      stub_openai_pipeline("product_analysis" => analysis(characters: names.map { |name| { "name" => name, "confidence" => "high" } }))

      prepared = prepare(listing).prepared

      expect(prepared.character).to eq("Messmer the Impaler")
      expect(review_codes(prepared)).to eq(%w[many_characters])
    end

    it "is missing when nobody names one: no title, no SKU" do
      stub_openai_pipeline("product_analysis" => analysis(characters: []))

      prepared = prepare(listing(character: nil)).prepared

      expect(prepared).to have_attributes(character: nil, title: nil)
      expect(prepared.variants.sole.sku).to be_nil
      expect(review_codes(prepared)).to contain_exactly("character_missing", "sku_incomplete")
    end
  end

  describe "studio, material, dates and place" do
    it "needs a person when the listing names no studio" do
      prepared = prepare(listing(studio: nil)).prepared

      expect(review_codes(prepared)).to contain_exactly("studio_missing", "sku_incomplete")
      expect(prepared.title).to eq("Elden Ring - Messmer | 1:6 Resin Statue")
      expect(prepared.review_reasons.last["detail"]).to eq("No SKU without the studio.")
    end

    it "calls it a resin statue unless the supplier says otherwise" do
      expect(prepare(listing).prepared).to have_attributes(material: "Resin")
      expect(prepare(listing(material: "PVC, ABS", external_id: "pvc", studio: "Other Studio")).prepared).to have_attributes(
        material: "PVC", title: "Elden Ring - Messmer | 1:6 PVC Statue | by Other Studio"
      )
    end

    it "adds the delivery time to the supplier's release date" do
      exact = prepare(listing).prepared
      period = prepare(listing(release_date: Date.new(2027, 6, 1), release_date_precision: "quarter", external_id: "period", studio: "Other Studio")).prepared

      expect(exact).to have_attributes(release_date: Date.new(2027, 9, 30), release_date_basis: "supplier_date", warehouse_location: "In Production")
      expect(period).to have_attributes(release_date: Date.new(2027, 9, 30), release_date_basis: "supplier_period")
      expect(exact.notes + period.notes).to be_empty
    end

    it "assumes a date once when the supplier names none, and keeps it" do
      prepared = travel_to(Time.zone.local(2026, 12, 7, 12)) { prepare(listing(release_date: nil, release_date_precision: nil)).prepared }
      expect(prepared).to have_attributes(release_date: Date.new(2027, 12, 7), release_date_basis: "fallback")
      expect(note_codes(prepared)).to eq(%w[release_date_assumed])

      prepared.supplier_product.update!(edition_size: 199)
      travel_to(Time.zone.local(2027, 2, 1, 12)) { prepare(prepared) }

      expect(prepared.reload).to have_attributes(release_date: Date.new(2027, 12, 7), edition_size: 199)
    end

    it "has goods in stock at the supplier in the warehouse in China, without a date" do
      prepared = prepare(listing(availability: "in_stock")).prepared

      expect(prepared).to have_attributes(warehouse_location: "Warehouse China", release_date: nil, release_date_basis: "in_stock")
    end

    it "takes measurements and edition size from the supplier" do
      prepared = prepare(listing(dimensions: { "height" => 42.5, "unit" => "cm" }, packaging_dimensions: { "height" => 60, "unit" => "cm" }, edition_size: 288)).prepared

      expect(prepared).to have_attributes(dimensions: { "height" => 42.5, "unit" => "cm" }, packed_size: { "height" => 60, "unit" => "cm" }, edition_size: 288)
      expect(prepared.origin_of(:edition_size)).to eq("supplier")
    end
  end

  describe "two statues of the same character by the same studio" do
    let!(:first) { prepare(listing).prepared }

    it "are told apart by the theme, in the SKU and in the title of the second" do
      stub_openai_pipeline("product_analysis" => analysis(theme: "Train Conductor"))

      second = prepare(listing(external_id: "second", original_title: "Elden Ring Messmer Train Conductor Ver. Statue")).prepared

      expect(second.variants.sole.sku).to eq("dragon-studio-messmer-train-conductor")
      expect(second).to have_attributes(theme: "Train Conductor", title: "Elden Ring - Messmer (Train Conductor) | 1:6 Resin Statue | by Dragon Studio", state: "ready")
      expect(note_codes(second)).to eq(%w[theme_in_sku])
      expect(first.variants.reload.sole.sku).to eq("dragon-studio-messmer")
      expect(first.reload.title).to eq("Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio")
    end

    it "leave the theme out where nothing collides" do
      stub_openai_pipeline("product_analysis" => analysis(theme: "Train Conductor"))

      other = prepare(listing(external_id: "other", studio: "Other Studio")).prepared

      expect(other.variants.sole.sku).to eq("other-studio-messmer")
      expect(other).to have_attributes(theme: "Train Conductor", title: "Elden Ring - Messmer | 1:6 Resin Statue | by Other Studio")
      expect(other.notes).to be_empty
    end

    # The owner, 2026-12-09: another statue of the same character is "…-2.0", then "…-3.0".
    it "are a possible duplicate when nothing tells them apart: a numbered SKU is proposed, and a person says which it is" do
      second = prepare(listing(external_id: "second")).prepared

      expect(second.variants.sole.sku).to eq("dragon-studio-messmer-2.0")
      # The title carries the number the SKU got (the owner, 2026-12-09).
      expect(second.title).to eq("Elden Ring - Messmer 2.0 | 1:6 Resin Statue | by Dragon Studio")
      expect(first.reload.title).to eq("Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio")
      expect(review_codes(second)).to eq(%w[possible_duplicate])
      expect(second.review_reasons.sole["detail"]).to eq(
        "The SKU is already in use: dragon-studio-messmer (prepared product #{first.id}). If this is another statue of the character, " \
        "finish the review: its SKU is proposed as dragon-studio-messmer-2.0. If it is the same statue, exclude this product."
      )
      expect(second.state).to eq("review")
      expect(first.variants.reload.sole.sku).to eq("dragon-studio-messmer")
    end

    it "are two statues once a person finished the review, and stay so when the product is prepared again" do
      second = prepare(listing(external_id: "second")).prepared

      Imports::Decisions.new(second, by: "owner@example.com").finish_review
      expect(second.reload.state).to eq("ready")

      prepare(second, force: %w[identity])
      expect(second.reload).to have_attributes(state: "ready", title: "Elden Ring - Messmer 2.0 | 1:6 Resin Statue | by Dragon Studio")
      expect(second.variants.sole.sku).to eq("dragon-studio-messmer-2.0")
    end

    it "count on: the third is 3.0" do
      prepare(listing(external_id: "second"))
      third = prepare(listing(external_id: "third")).prepared

      expect(third.variants.sole.sku).to eq("dragon-studio-messmer-3.0")
      expect(third.title).to eq("Elden Ring - Messmer 3.0 | 1:6 Resin Statue | by Dragon Studio")
    end

    it "put the number after the character, before what tells the variants apart" do
      scales = { studio: "Other Studio", scale: "1:4, 1:6", variants: [ { variant_key: "small", options: { "Scale" => "1/6" } }, { variant_key: "large", options: { "Scale" => "1/4" }, full_price: BigDecimal("520") } ] }
      prepare(listing(external_id: "two-scales", **scales))
      second = prepare(listing(external_id: "two-scales-again", **scales)).prepared

      expect(second.variants.map(&:sku)).to eq(%w[other-studio-messmer-2.0-1-to-6 other-studio-messmer-2.0-1-to-4])
    end

    # The owner's example, 2026-12-09: the plain statue, then the one with a
    # theme, then another plain one. A theme comes before a number, and only
    # the statues no theme tells apart are counted.
    it "number the third statue 2.0 when the second was told apart by its theme" do
      stub_openai_pipeline("product_analysis" => analysis(theme: "Train Conductor"))
      themed = prepare(listing(external_id: "second", original_title: "Elden Ring Messmer Train Conductor Ver. Statue")).prepared
      stub_openai_pipeline
      third = prepare(listing(external_id: "third")).prepared

      expect([ first, themed, third ].map { |prepared| prepared.variants.reload.sole.sku }).to eq(
        %w[dragon-studio-messmer dragon-studio-messmer-train-conductor dragon-studio-messmer-2.0]
      )
      expect([ first, themed, third ].map { |prepared| prepared.reload.title }).to eq([
        "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio",
        "Elden Ring - Messmer (Train Conductor) | 1:6 Resin Statue | by Dragon Studio",
        "Elden Ring - Messmer 2.0 | 1:6 Resin Statue | by Dragon Studio"
      ])
      expect(themed.reload).to have_attributes(state: "ready", review_reasons: [])
      expect(note_codes(themed)).to eq(%w[theme_in_sku])
      expect(review_codes(third)).to eq(%w[possible_duplicate])
    end

    it "ignore a theme that only repeats a name" do
      stub_openai_pipeline("product_analysis" => analysis(theme: "Messmer"))

      second = prepare(listing(external_id: "second")).prepared

      expect(second.theme).to be_nil
      expect(review_codes(second)).to eq(%w[possible_duplicate])
    end

    it "keep a SKU a person gave" do
      second = prepare(listing(external_id: "second")).prepared
      variant = second.variants.sole
      variant.correct(sku: "dragon-studio-messmer-second-sculpt")
      variant.save!

      prepare(second)

      expect(second.variants.reload.sole.sku).to eq("dragon-studio-messmer-second-sculpt")
      expect(second.reload).to have_attributes(state: "ready", review_reasons: [])
    end
  end

  # The owner, 2026-12-09: a person says that a product of the shop is
  # another statue, and where it has this product's SKU or its whole title,
  # this one is numbered, in the SKU and in the title.
  describe "a statue the shop has, which a person said is another one" do
    let(:shop_id) { "gid://shopify/Product/7001" }
    let!(:prepared) { prepare(listing).prepared }

    def declare(prepared, skus) = Imports::Decisions.new(prepared, by: "owner@example.com").declare_other_statue(shop_id, title: "Messmer", basis: "sku", skus: skus)
    def titled(title) = Imports::Decisions.new(prepared, by: "owner@example.com").declare_other_statue(shop_id, title: title, basis: "title")

    it "takes its SKU: the product is numbered on its next preparation, as a note, not as a possible duplicate" do
      declare(prepared, %w[DRAGON-STUDIO-MESSMER])

      prepare(prepared)

      expect(prepared.variants.reload.sole.sku).to eq("dragon-studio-messmer-2.0")
      expect(prepared.reload).to have_attributes(state: "ready", review_reasons: [], title: "Elden Ring - Messmer 2.0 | 1:6 Resin Statue | by Dragon Studio")
      expect(prepared.notes.map { |note| note.slice("code", "detail") }).to include(
        "code" => "number_in_sku",
        "detail" => "dragon-studio-messmer is a SKU of the shop's product 7001, which a person said is another statue: this product's SKU is numbered (dragon-studio-messmer-2.0)."
      )
    end

    # The shop's older products have SKUs of another form: the title is
    # what shows that the statue is there already.
    it "takes its title: a product that would have the whole title is numbered, in the SKU and in the title" do
      titled("elden ring - messmer  | 1:6 Resin Statue | by Dragon Studio")

      prepare(prepared)

      expect(prepared.reload).to have_attributes(state: "ready", review_reasons: [], title: "Elden Ring - Messmer 2.0 | 1:6 Resin Statue | by Dragon Studio")
      expect(prepared.variants.sole.sku).to eq("dragon-studio-messmer-2.0")
      expect(prepared.notes.map { |note| note.slice("code", "detail") }).to include(
        "code" => "number_in_sku",
        "detail" => "The shop's product 7001, which a person said is another statue, has this product's title: this product is numbered 2.0 (dragon-studio-messmer-2.0)."
      )
    end

    it "takes the numbered title as well: the next statue is the 3.0" do
      titled("Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio")
      Imports::Decisions.new(prepared, by: "owner@example.com").declare_other_statue("7002", title: "Elden Ring - Messmer 2.0 | 1:6 Resin Statue | by Dragon Studio", basis: "similar")

      prepare(prepared)

      expect(prepared.reload.title).to eq("Elden Ring - Messmer 3.0 | 1:6 Resin Statue | by Dragon Studio")
      expect(prepared.variants.sole.sku).to eq("dragon-studio-messmer-3.0")
    end

    it "is told apart from a statue with its title by the theme first" do
      stub_openai_pipeline("product_analysis" => analysis(theme: "Train Conductor"))
      themed = prepare(listing(external_id: "themed", studio: "Other Studio")).prepared
      Imports::Decisions.new(themed, by: "owner@example.com").declare_other_statue(shop_id, title: "Elden Ring - Messmer | 1:6 Resin Statue | by Other Studio", basis: "title")

      prepare(themed)

      expect(themed.reload.title).to eq("Elden Ring - Messmer (Train Conductor) | 1:6 Resin Statue | by Other Studio")
      expect(themed.variants.sole.sku).to eq("other-studio-messmer-train-conductor")
      expect(note_codes(themed)).to include("theme_in_sku")
      expect(note_codes(themed)).not_to include("number_in_sku")
    end

    it "leaves a title a person set, and numbers nothing for it" do
      Imports::Decisions.new(prepared, by: "owner@example.com").correct("title" => "Messmer, the second one")
      titled("Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio")

      prepare(prepared)

      expect(prepared.reload.title).to eq("Messmer, the second one")
      expect(prepared.variants.sole.sku).to eq("dragon-studio-messmer")
    end

    it "is told apart by the theme first, as another prepared product would be" do
      stub_openai_pipeline("product_analysis" => analysis(theme: "Train Conductor"))
      themed = prepare(listing(external_id: "themed", studio: "Other Studio")).prepared
      expect(themed.variants.sole.sku).to eq("other-studio-messmer")

      declare(themed, %w[other-studio-messmer])
      prepare(themed)

      expect(themed.variants.reload.sole.sku).to eq("other-studio-messmer-train-conductor")
      expect(note_codes(themed)).to eq(%w[theme_in_sku])
      expect(themed.title).to eq("Elden Ring - Messmer (Train Conductor) | 1:6 Resin Statue | by Other Studio")
    end

    it "counts on past a number another prepared product has, and that stays a possible duplicate" do
      second = prepare(listing(external_id: "second")).prepared
      expect(second.variants.sole.sku).to eq("dragon-studio-messmer-2.0")

      declare(prepared, %w[dragon-studio-messmer])
      prepare(prepared)

      expect(prepared.variants.reload.sole.sku).to eq("dragon-studio-messmer-3.0")
      expect(review_codes(prepared)).to eq(%w[possible_duplicate])
      expect(prepared.review_reasons.sole["detail"]).to eq(
        "The SKU is already in use: dragon-studio-messmer (the shop's product 7001, another statue), dragon-studio-messmer-2.0 (prepared product #{second.id}). " \
        "If this is another statue of the character, finish the review: its SKU is proposed as dragon-studio-messmer-3.0. If it is the same statue, exclude this product."
      )
    end

    it "leaves the possible duplicate with another prepared product as it was, and counts past the shop's number" do
      second = prepare(listing(external_id: "second")).prepared

      declare(second, %w[dragon-studio-messmer-2.0])
      prepare(second)

      expect(second.variants.reload.sole.sku).to eq("dragon-studio-messmer-3.0")
      expect(second.reload.review_reasons.sole["detail"]).to eq(
        "The SKU is already in use: dragon-studio-messmer (prepared product #{prepared.id}). If this is another statue of the character, " \
        "finish the review: its SKU is proposed as dragon-studio-messmer-3.0. If it is the same statue, exclude this product."
      )
    end

    it "changes nothing where the shop's product has neither one of the SKUs nor the title" do
      Imports::Decisions.new(prepared, by: "owner@example.com").declare_other_statue(shop_id, title: "Elden Ring - Messmer the Impaler | Resin Statue | by Dragon Studio", basis: "similar")

      prepare(prepared)

      expect(prepared.variants.reload.sole.sku).to eq("dragon-studio-messmer")
      expect(prepared.reload.title).to eq("Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio")
      expect(note_codes(prepared)).not_to include("number_in_sku")
    end

    it "gives the SKU back once the word is taken back" do
      declare(prepared, %w[dragon-studio-messmer])
      prepare(prepared)
      expect(prepared.variants.reload.sole.sku).to eq("dragon-studio-messmer-2.0")

      Imports::Decisions.new(prepared, by: "owner@example.com").withdraw_other_statue(shop_id)
      prepare(prepared)

      expect(prepared.variants.reload.sole.sku).to eq("dragon-studio-messmer")
      expect(prepared.reload.notes).to be_empty
    end

    it "leaves a SKU a person gave alone" do
      variant = prepared.variants.sole
      variant.correct(sku: "dragon-studio-messmer")
      variant.save!

      declare(prepared, %w[dragon-studio-messmer])
      prepare(prepared)

      expect(prepared.variants.reload.sole.sku).to eq("dragon-studio-messmer")
      expect(prepared.reload.notes).to be_empty
    end
  end

  describe "a person's corrections" do
    let!(:prepared) { prepare(listing).prepared }

    it "survive a new analysis, and what is built from them follows" do
      prepared.correct(character: "Messmer the Impaler")
      prepared.save!
      stub_openai_pipeline("product_analysis" => analysis(characters: [ { "name" => "Somebody Else", "confidence" => "high" } ]))
      prepared.supplier_product.update!(description: "A new text from the supplier.")

      result = prepare(prepared)

      expect(result.ran).to include("analysis", "identity", "copy")
      expect(prepared.reload).to have_attributes(character: "Messmer the Impaler", title: "Elden Ring - Messmer the Impaler | 1:6 Resin Statue | by Dragon Studio")
      expect(prepared.variants.sole.sku).to eq("dragon-studio-messmer-the-impaler")
      expect(prepared.origin_of(:character)).to eq("manual")
      copy_request = openai_requests.reverse.find { |body| openai_schema(body) == "product_copy" }
      expect(openai_text(copy_request)).to include("Messmer the Impaler")
      expect(openai_text(copy_request)).not_to include("Somebody Else")
    end

    it "keep a title as it was written" do
      prepared.correct(title: "Elden Ring - Messmer | 1:6 Resin Statue | Limited")
      prepared.save!
      prepared.supplier_product.update!(studio: "Renamed Studio")

      prepare(prepared)

      expect(prepared.reload).to have_attributes(title: "Elden Ring - Messmer | 1:6 Resin Statue | Limited", studio: "Renamed Studio")
      expect(prepared.variants.sole.sku).to eq("renamed-studio-messmer")
    end

    it "keep a description as it was written, and translate that one" do
      copy = { "heading" => "My heading", "paragraph" => "My own words.", "features" => [ "One" ] }
      prepared.correct(copy: copy)
      prepared.save!
      prepared.supplier_product.update!(description: "A new text from the supplier.")
      openai_requests.clear

      prepare(prepared)

      expect(prepared.reload.copy).to eq(copy)
      expect(asked).to eq(%w[product_analysis translation])
      expect(openai_text(openai_requests.last)).to include("My own words.")
    end

    it "keep a variant's scale and edition, and use them in what is built" do
      variant = prepared.variants.sole
      variant.correct(scale: "1:4", edition: "Deluxe")
      variant.save!

      prepare(prepared)

      # One variant: its SKU names neither.
      expect(prepared.variants.reload.sole).to have_attributes(scale: "1:4", edition: "Deluxe", name: "Deluxe / 1:4", sku: "dragon-studio-messmer")
      expect(prepared.reload.title).to eq("Elden Ring - Messmer | 1:4 Resin Statue | by Dragon Studio")
    end

    it "are given up again when a field is unlocked" do
      prepared.correct(character: "Messmer the Impaler")
      prepared.save!
      prepare(prepared)
      prepared.reload.unlock(:character)
      prepared.save!

      prepare(prepared)

      expect(prepared.reload).to have_attributes(character: "Messmer", title: "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio")
    end
  end

  describe "the description" do
    it "is a case for a person when it is too short or too long" do
      stub_openai_pipeline("product_copy" => openai_http(openai_answer(AiHelpers::SAMPLE_COPY.merge("paragraph" => "Far too short."))))

      prepared = prepare(listing).prepared

      expect(review_codes(prepared)).to eq(%w[copy_length])
      expect(prepared.copy).to include("paragraph" => "Far too short.")
    end

    # The rule against prices is one a person may edit; code looks for amounts all the same.
    it "is a case for a person when it names a money amount, until a person accepted that or corrected the text" do
      priced = AiHelpers::SAMPLE_COPY.merge("heading" => "Messmer for $609", "features" => [ "Yours for 609 USD" ])
      stub_openai_pipeline("product_copy" => openai_http(openai_answer(priced)))

      prepared = prepare(listing).prepared

      expect(prepared.reload).to have_attributes(state: "review", copy: priced)
      expect(prepared.review_reasons).to eq([ {
        "code" => "copy_money_amount", "step" => "copy",
        "detail" => "The description names money amounts: \"$609\" in the heading and \"609 USD\" in feature 1. Correct the description where this is a price, or accept the finding."
      } ])

      Imports::Decisions.new(prepared, by: "owner@example.com").finish_review
      expect(prepared.reload).to have_attributes(state: "ready")
      expect(prepared.review_reasons.sole).to include("code" => "copy_money_amount", "acknowledged" => true, "acknowledged_by" => "owner@example.com")

      other = prepare(listing(external_id: "priced-again", studio: "Other Studio")).prepared
      Imports::Decisions.new(other, by: "owner@example.com").correct(copy: priced.merge("heading" => "Messmer the Impaler", "features" => [ "LED flame" ]))
      prepare(other)
      expect(other.reload).to have_attributes(state: "ready", review_reasons: [])
    end

    it "is not stored when the model refuses, and nothing is translated" do
      stub_openai_pipeline("product_copy" => openai_http(openai_refusal))

      prepared = prepare(listing).prepared

      expect(review_codes(prepared)).to eq(%w[copy_refused])
      expect(prepared).to have_attributes(copy: nil, translations: nil, state: "review")
      expect(asked).not_to include("translation")
      expect(prepared.steps.find_by!(name: "copy").details).to include("written" => false, "instructions" => "2")
    end

    it "keeps only the languages that were translated completely" do
      partial = AiHelpers::SAMPLE_TRANSLATION.merge("fr" => { "heading" => "", "paragraph" => "", "features" => [] })
      stub_openai_pipeline("translation" => openai_http(openai_answer(partial)))

      prepared = prepare(listing).prepared

      expect(prepared.translations.keys).to eq(%w[de])
      expect(review_codes(prepared)).to eq(%w[translation_incomplete])
    end

    # Owner, 2026-12-10 (#42): the material can be part of the data the description is written from.
    describe "and the material" do
      def save_wording(material:) = DescriptionInstruction.create!(Ai::Prompts::ProductCopy::BUILT_IN.to_h.merge(material_in_data: material, action: "saved", saved_by: "owner@example.com"))
      def copy_texts = openai_requests.select { |body| openai_schema(body) == "product_copy" }.map { |body| openai_text(body) }
      def due(prepared) = Imports::Pipeline.new(prepared.reload, ai_blocker: nil).due_step

      it "is sent where the text in use says so: the material the title names" do
        save_wording(material: true)

        resin = prepare(listing).prepared
        pvc = prepare(listing(external_id: "pvc", studio: "Other Studio", material: "PVC")).prepared

        expect(copy_texts).to match([ a_string_including("Studio: Dragon Studio\nMaterial: Resin\n"), a_string_including("Studio: Other Studio\nMaterial: PVC\n") ])
        expect(resin.reload.title).to include("Resin Statue")
        expect(pvc.reload.title).to include("PVC Statue")
      end

      it "writes no description again by being switched on or off; a change of it writes again only a description written with it" do
        prepared = prepare(listing).prepared
        expect(copy_texts.sole).not_to include("Material")
        openai_requests.clear

        save_wording(material: true)
        expect(due(prepared)).to be_nil
        expect(prepare(prepared).ran).to eq([])

        # Written without the material: a new material does not concern it.
        Imports::Decisions.new(prepared, by: "owner@example.com").correct(material: "Polystone")
        expect(prepare(prepared).ran).to eq(%w[identity])
        expect(openai_requests).to be_empty

        # Written again by a person's word, now with it.
        expect(prepare(prepared, force: %w[copy]).ran).to eq(%w[copy])
        expect(copy_texts.sole).to include("Studio: Dragon Studio\nMaterial: Polystone\n")
        expect(due(prepared)).to be_nil

        # Written with the material: a change of it is a change of what the description was written from.
        Imports::Decisions.new(prepared, by: "owner@example.com").correct(material: "Cold-cast porcelain")
        expect(prepare(prepared).ran).to eq(%w[identity copy])
        expect(copy_texts.last).to include("Material: Cold-cast porcelain\n")

        DescriptionInstruction.create!(action: "built_in", saved_by: "owner@example.com")
        expect(due(prepared)).to be_nil
        expect(prepare(prepared).ran).to eq([])
        expect(copy_texts.size).to eq(2)
      end

      # The deploy that let the material be sent changed no copy step's input: the fingerprint below was computed with
      # the code on main (97be05b) for this product, and the scheduled run takes up a product only where one changed.
      # Since #100 the present shape is another; a record in the shape of then still holds.
      it "left the input of every description written before it as one that holds" do
        product = create(:product, :published, supplier: supplier, external_id: "pin-1", original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue",
                                               studio: "Dragon Studio", description: "Messmer stands on a rocky base.", material: "Polystone")
        prepared = create(:prepared_product, supplier_product: product, franchise: Franchise.find_by!(name: "Elden Ring"), character: "Messmer", material: "Resin",
                                             analysis: AiHelpers::SAMPLE_ANALYSIS.merge("visual_summary" => "A tall figure.", "features" => [ "LED flame", "Rocky base" ]))
        step = lambda do
          context = Imports::Context.new(prepared: prepared.reload, product: product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil)
          Imports::Steps::WriteDescription.new(context)
        end
        before = "d7092e5acb333d3ff336bc13152747f2cbbf6fa21877f26d8803015232e13550"

        expect(step.call.alternate_fingerprints).to include(before)
        without = step.call.fingerprint
        save_wording(material: false)
        expect(step.call.fingerprint).to eq(without)
        expect(step.call.alternate_fingerprints).to include(before)
        save_wording(material: true)
        expect(step.call.fingerprint).not_to eq(without)
        expect(step.call.alternate_fingerprints).to include(before, without)
      end
    end

    # Owner, 2026-12-11 (#44): the model that writes the description may see the product's photos.
    describe "and the photos" do
      def save_wording(photos:, material: false)
        DescriptionInstruction.create!(Ai::Prompts::ProductCopy::BUILT_IN.to_h.merge(photos_in_data: photos, material_in_data: material, action: "saved", saved_by: "owner@example.com"))
      end

      def requests_for(schema) = openai_requests.select { |body| openai_schema(body) == schema }
      def due(prepared) = Imports::Pipeline.new(prepared.reload, ai_blocker: nil).due_step
      def copy_step(prepared) = prepared.steps.reload.find_by!(name: "copy")
      def decide(prepared, position, decision) = Imports::Decisions.new(prepared.reload, by: "owner@example.com").decide_image(image_at(prepared, position), decision)
      def image_at(prepared, position) = prepared.images.reload.detect { |image| image.product_image.position == position }

      # The gallery positions of the photos a request carries: FakeWorkspace serves "bytes of image <id>" as the file
      # of an image and writes "rendition <side> of <sha256>" into its rendition.
      def photo_positions(body, product)
        positions = product.images.reload.to_h { |image| [ Digest::SHA256.hexdigest("bytes of image #{image.id}"), image.position ] }
        openai_images(body).map { |part| positions.fetch(Base64.decode64(part["image_url"].delete_prefix("data:image/jpeg;base64,")).delete_prefix("rendition 768 of ")) }
      end

      # The rule of this change that matters most: what is not approved is never sent.
      it "are the approved images the analysis is shown, the first five in gallery order, and never one that is not approved" do
        stub_openai_pipeline(
          "content_review" => openai_review(
            1 => "approved", 2 => [ "excluded", "exposed_genitals", "Uncovered." ], 3 => [ "uncertain", "unclear_image", "Too dark." ], 4 => "approved",
            5 => "approved", 6 => "approved", 7 => [ "uncertain", "possible_minor", "Hard to say." ], 8 => "approved", 9 => "approved", 10 => "approved"
          )
        )
        save_wording(photos: true)
        product = listing(images: 10)

        prepared = prepare(product).prepared

        expect(prepared.images.map(&:status)).to eq(%w[approved excluded manual_review approved approved approved manual_review approved approved approved])
        first = requests_for("product_copy").sole
        expect(photo_positions(first, product)).to eq([ 0, 3, 4, 5, 7 ])
        expect(photo_positions(requests_for("product_analysis").sole, product)).to eq([ 0, 3, 4, 5, 7 ])
        expect(first["instructions"]).to include(Ai::Prompts::ProductCopy::PHOTOS)
        expect(copy_step(prepared).details).to include("written" => true, "photos" => 5, "instructions" => Ai::Prompts::ProductCopy::BUILT_IN.with(photos_in_data: true).version)

        # A person approves the image the review could not decide about and leaves out one it approved.
        decide(prepared, 2, "approved")
        decide(prepared, 3, "excluded")
        expect { decide(prepared, 6, "approved") }.to raise_error(Imports::Error, /can only be left out/)
        openai_requests.clear

        expect(prepare(prepared).ran).to eq(%w[analysis copy image_order])

        expect(photo_positions(requests_for("product_copy").sole, product)).to eq([ 0, 2, 4, 5, 7 ])
        expect(photo_positions(requests_for("product_analysis").sole, product)).to eq([ 0, 2, 4, 5, 7 ])
        expect(prepared.reload.images.select(&:approved?).map { |image| image.product_image.position }).to eq([ 0, 2, 4, 5, 7, 8, 9 ])
      end

      it "are not sent for a product without an approved image: nobody has seen it, and nothing is written" do
        stub_openai_pipeline("content_review" => openai_review(1 => [ "excluded", "exposed_genitals" ], 2 => [ "uncertain", "possible_minor" ]))
        save_wording(photos: true)

        prepared = prepare(listing).prepared

        expect(asked.uniq).to eq(%w[content_review])
        expect(prepared.reload).to have_attributes(analysis: nil, copy: nil)
        expect(copy_step(prepared).details).to eq("written" => false)
      end

      it "write no description again by being switched on or off; a change of them writes again only a description written with them" do
        product = listing(images: 3)
        prepared = prepare(product).prepared
        expect(openai_images(requests_for("product_copy").sole)).to be_empty
        openai_requests.clear

        save_wording(photos: true)
        expect(due(prepared)).to be_nil
        expect(prepare(prepared).ran).to eq([])
        expect(openai_requests).to be_empty

        # Written without photos: another set of approved images changes what the analysis is shown, not what this
        # description was written from.
        decide(prepared, 2, "excluded")
        expect(prepare(prepared).ran).to eq(%w[analysis image_order])
        expect(asked).to eq(%w[product_analysis image_framing])

        # Written again by a person's word, now with them.
        expect(prepare(prepared, force: %w[copy]).ran).to eq(%w[copy])
        expect(photo_positions(requests_for("product_copy").sole, product)).to eq([ 0, 1 ])
        expect(due(prepared)).to be_nil

        # Written with the photos: a change of them is a change of what the description was written from.
        decide(prepared, 0, "excluded")
        expect(prepare(prepared).ran).to eq(%w[analysis copy image_order])
        expect(photo_positions(requests_for("product_copy").last, product)).to eq([ 1 ])

        DescriptionInstruction.create!(action: "built_in", saved_by: "owner@example.com")
        expect(due(prepared)).to be_nil
        expect(prepare(prepared).ran).to eq([])
        expect(requests_for("product_copy").size).to eq(2)
      end

      it "hold a record taken in any of the four shapes of the input under every text, and a run records the shape of its text" do
        prepared = prepare(listing).prepared
        settings = [ false, true ].product([ false, true ])
        step = -> { Imports::Steps::WriteDescription.new(Imports::Context.new(prepared: prepared.reload, product: prepared.supplier_product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil)) }

        recorded = settings.map do |material, photos|
          save_wording(material: material, photos: photos)
          expect(prepare(prepared, force: %w[copy]).ran).to eq(%w[copy])
          expect(copy_step(prepared).input_fingerprint).to eq(step.call.fingerprint)

          settings.each do |other_material, other_photos|
            save_wording(material: other_material, photos: other_photos)
            expect(due(prepared)).to be_nil, "a record taken with material #{material}, photos #{photos} is due with material #{other_material}, photos #{other_photos}"
          end
          copy_step(prepared).input_fingerprint
        end

        expect(recorded.uniq.size).to eq(4)
        # The other four are those of a record from before #100 (steps/write_description_spec.rb).
        expect(step.call.alternate_fingerprints.first(4)).to match_array(recorded)
      end

      # The deploy that let the photos be sent changed no step's input: the fingerprints below were computed with the
      # code on main (0662886) for these products, and the scheduled run takes up a product only where one changed.
      # Since #100 the present shapes of the description's input are others; a record in one of those shapes still holds.
      it "left the input of every description written before as one that holds, and the analysis' input too" do
        product = create(:product, :published, supplier: supplier, external_id: "pin-1", original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue",
                                               studio: "Dragon Studio", description: "Messmer stands on a rocky base.", material: "Polystone")
        prepared = create(:prepared_product, supplier_product: product, franchise: Franchise.find_by!(name: "Elden Ring"), character: "Messmer", material: "Resin",
                                             analysis: AiHelpers::SAMPLE_ANALYSIS.merge("visual_summary" => "A tall figure.", "features" => [ "LED flame", "Rocky base" ]))
        step = lambda do
          context = Imports::Context.new(prepared: prepared.reload, product: product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil)
          Imports::Steps::WriteDescription.new(context)
        end
        plain, with_material = "d7092e5acb333d3ff336bc13152747f2cbbf6fa21877f26d8803015232e13550", "c78efa1a6cfeab41a8ce340dbd979854600a0a1485bb2e8de1d76721bd0c5909"

        expect(step.call.alternate_fingerprints).to include(plain, with_material)
        save_wording(photos: false, material: true)
        expect(step.call.alternate_fingerprints).to include(plain, with_material)
        save_wording(photos: true)
        expect(step.call.alternate_fingerprints).to include(plain, with_material)

        analysed = create(:product, :published, supplier: supplier, external_id: "pin-analysis", original_title: "【PRE-ORDER】Singularity Studio Messmer with LED",
                                                studio: "Singularity Studio", franchise: "Elden Ring", character: "Messmer", material: "PU+Resin", scale: "1/6",
                                                description: "Messmer the Impaler with LED flame.")
        create(:product_variant, product: analysed, name: "Deluxe")
        statuses = %w[approved excluded approved manual_review approved approved approved approved]
        other = create(:prepared_product, supplier_product: analysed)
        statuses.each_with_index do |status, index|
          create(:prepared_image, prepared_product: other, product_image: create(:product_image, product: analysed, position: index), position: index,
                                  sha256: Digest::SHA256.hexdigest("pinned file #{index}"), status: status, reviewed_status: status)
        end
        context = Imports::Context.new(prepared: other.reload, product: analysed, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil)
        # The shape of version 2, which a record may still have (#98): the present input is another.
        analysis = Imports::Steps::Analyze.new(context)
        expect(analysis.alternate_fingerprints).to eq(%w[3e2edb2877c764ec2fce0db90b9a6b166d4167074023aa55e5281748f1b96153])
        expect(analysis.fingerprint).not_to eq("3e2edb2877c764ec2fce0db90b9a6b166d4167074023aa55e5281748f1b96153")
      end

      it "are sent outside a database transaction, as every model call is" do
        levels = []
        stub_openai_pipeline("product_copy" => -> { levels << ActiveRecord::Base.connection.open_transactions; openai_http(openai_answer(AiHelpers::SAMPLE_COPY)) })
        save_wording(photos: true)
        outside = ActiveRecord::Base.connection.open_transactions # the transaction of the example itself

        prepared = prepare(listing).prepared

        expect(levels).to eq([ outside ])
        expect(copy_step(prepared).details).to include("photos" => 2)
      end

      it "are not fetched, and nothing is asked, while model work is off" do
        prepared = prepare(listing).prepared
        save_wording(photos: true)
        openai_requests.clear
        workspaces = fake_workspaces

        result = prepare(prepared, model: false, workspaces: workspaces, force: %w[copy])

        expect(result.ran).to eq(%w[copy])
        expect(copy_step(prepared)).to have_attributes(status: "blocked", blocked_reason: "ai_disabled")
        expect(workspaces.opened.flat_map(&:downloads)).to be_empty
        expect(openai_requests).to be_empty
        expect(prepared.reload.copy).to eq(AiHelpers::SAMPLE_COPY)
      end

      # AGENTS.md, rule 7.
      it "end the run when the image host refuses one, and the step is not tried again by itself" do
        prepared = prepare(listing).prepared
        save_wording(photos: true)
        refusing = workspaces_with(failures: ProductImage.pluck(:id).index_with { Http::BlockedError.new("cdn answered HTTP 403", status: 403) })
        openai_requests.clear

        result = prepare(prepared, workspaces: refusing, force: %w[copy])

        expect(result).to have_attributes(supplier_refused: true, ran: %w[copy])
        expect(copy_step(prepared)).to have_attributes(status: "failed", attempts: 3, error: include("class" => "Http::BlockedError"))
        expect(openai_requests).to be_empty
        expect(AiRequest.where(purpose: "product_copy").count).to eq(1)
        expect(prepared.reload).to have_attributes(state: "failed", copy: AiHelpers::SAMPLE_COPY)
        expect(prepare(prepared, workspaces: refusing).ran).to be_empty
      end

      # #120: the step has not failed; the content review is due again.
      it "do not include a file that changed at the supplier after its review: nothing is asked, and the images are reviewed again" do
        product = listing
        prepared = prepare(product).prepared
        save_wording(photos: true)
        changed = workspaces_with(files: { product.images.first.id => "other bytes" })
        openai_requests.clear

        result = prepare(prepared, workspaces: changed, force: %w[copy])

        expect(result).to have_attributes(supplier_refused: false, ran: %w[copy])
        expect(copy_step(prepared)).to have_attributes(status: "blocked", blocked_reason: "picture_changed", attempts: 0, error: nil)
        expect(prepared.steps.find_by(name: "image_review")).to have_attributes(status: "succeeded", input_fingerprint: nil)
        expect(openai_requests).to be_empty
        expect(prepared.reload).to have_attributes(state: "waiting", copy: AiHelpers::SAMPLE_COPY)
        expect(Imports::Pipeline.new(prepared, ai_blocker: nil).due_step).to eq("image_review")
      end
    end

    # Owner, 2026-12-10 (#42): a person may choose the model of the descriptions and their translations.
    describe "and the model chosen" do
      def choose(model) = DescriptionInstruction.create!(Ai::Prompts::ProductCopy::BUILT_IN.to_h.merge(model: model, action: "saved", saved_by: "owner@example.com"))
      def models_asked = openai_requests.group_by { |body| openai_schema(body) }.transform_values { |bodies| bodies.map { |body| body["model"] }.uniq }

      it "writes the description and its translations; the review, the analysis and the franchise keep their models" do
        create(:franchise, name: "Tensura", official_name: "That Time I Got Reincarnated as a Slime")
        stub_openai_pipeline(
          "product_analysis" => analysis(franchise: "Tensei Shitara Slime Datta Ken", characters: [ { "name" => "Rimuru", "confidence" => "high" } ]),
          "franchise_resolution" => openai_http(openai_answer({ "match" => "Tensura", "short_name" => nil, "confidence" => "high" }))
        )
        choose("gpt-6.2-astra")

        prepared = prepare(listing(franchise: "Tensei Shitara Slime Datta Ken", character: "Rimuru")).prepared

        expect(prepared.reload).to have_attributes(state: "ready", copy: AiHelpers::SAMPLE_COPY)
        expect(models_asked).to eq(
          "content_review" => [ "gpt-6-luna" ], "product_analysis" => [ "gpt-6-luna" ], "franchise_resolution" => [ "gpt-6-luna" ],
          "product_copy" => [ "gpt-6.2-astra" ], "translation" => [ "gpt-6.2-astra" ], "image_framing" => [ "gpt-6-luna" ]
        )
      end

      it "writes nothing again by being chosen; a person's run of the step writes with it" do
        prepared = prepare(listing).prepared
        expect(models_asked.values_at("product_copy", "translation")).to eq([ [ "gpt-6-luna" ], [ "gpt-6-luna" ] ])
        openai_requests.clear

        choose("gpt-6.1-terra")
        expect(Imports::Pipeline.new(prepared.reload, ai_blocker: nil).due_step).to be_nil
        expect(prepare(prepared).ran).to eq([])
        expect(openai_requests).to be_empty

        expect(prepare(prepared, force: %w[copy translation]).ran).to eq(%w[copy translation])
        expect(models_asked).to eq("product_copy" => [ "gpt-6.1-terra" ], "translation" => [ "gpt-6.1-terra" ])
      end

      it "blocks the description and the translation while it has no price, as a model configured without one would" do
        prepared = prepare(listing).prepared
        choose("gpt-6.1-terra")
        AiModelPrice.where(model: "gpt-6.1-terra").delete_all
        openai_requests.clear

        prepare(prepared, force: %w[translation])
        expect(prepared.steps.reload.find_by!(name: "translation")).to have_attributes(status: "blocked", blocked_reason: "ai_price_unknown")
        prepare(prepared, force: %w[copy])
        expect(prepared.steps.reload.find_by!(name: "copy")).to have_attributes(status: "blocked", blocked_reason: "ai_price_unknown")
        expect(openai_requests).to be_empty
        expect(prepared.reload.copy).to eq(AiHelpers::SAMPLE_COPY)
      end
    end

    # docs/AI.md, "The description prompt": a person may save another wording (owner, 2026-12-10).
    describe "with a wording a person saved" do
      let(:wording) { Ai::Prompts::ProductCopy::BUILT_IN.with(paragraph_guidance: "in 5 to 7 sentences. Tell what the scene shows.", paragraph_min_words: 100, paragraph_max_words: 140) }

      def save_wording = DescriptionInstruction.create!(wording.to_h.merge(action: "saved", saved_by: "owner@example.com"))
      def copy_requests = openai_requests.select { |body| openai_schema(body) == "product_copy" }

      it "is written with that wording, and measured by its numbers" do
        save_wording

        prepared = prepare(listing).prepared

        expect(copy_requests.sole["instructions"]).to eq(wording.instructions)
        expect(AiRequest.find_by!(purpose: "product_copy").prompt_version).to eq(wording.version)
        expect(prepared.reload.review_reasons).to eq([ { "code" => "copy_length", "detail" => "The paragraph has 60 words; 100 to 140 are wanted.", "step" => "copy" } ])
        expect(prepared.steps.find_by!(name: "copy").details).to include("written" => true, "words" => 60, "instructions" => wording.version)
      end

      it "writes no description again by being saved; running the step again writes it with the new wording, and the translation follows" do
        prepared = prepare(listing).prepared
        before = prepared.copy
        save_wording
        openai_requests.clear

        expect(prepare(prepared).ran).to eq([])
        expect(openai_requests).to be_empty
        expect(prepared.reload.copy).to eq(before)

        stub_openai_pipeline("product_copy" => openai_http(openai_answer(AiHelpers::SAMPLE_COPY.merge("paragraph" => Array.new(120, "new").join(" ")))))
        result = prepare(prepared, force: %w[copy])

        expect(result.ran).to eq(%w[copy translation])
        expect(asked).to eq(%w[product_copy translation])
        expect(copy_requests.sole["instructions"]).to include("one paragraph of 100 to 140 words in 5 to 7 sentences.")
        expect(prepared.reload.copy["paragraph"]).to start_with("new new")
        expect(prepared.review_reasons).to eq([])
      end

      it "leaves a description a person corrected as it is, also when the step runs again" do
        prepared = prepare(listing).prepared
        corrected = { "heading" => "My heading", "paragraph" => "My own words.", "features" => [ "One" ] }
        Imports::Decisions.new(prepared, by: "owner@example.com").correct(copy: corrected)
        prepare(prepared)
        save_wording
        openai_requests.clear

        result = prepare(prepared, force: %w[copy])

        expect(result.ran).to eq(%w[copy])
        expect(openai_requests).to be_empty
        expect(prepared.reload.copy).to eq(corrected)
        expect(prepared.steps.find_by!(name: "copy").details).to eq("locked" => true)
      end
    end
  end
end
