require "rails_helper"

# What a person decides about a prepared product, and what follows from it.
RSpec.describe Imports::Decisions do
  let(:supplier) { create(:fnc_supplier) }
  let(:attributes) do
    {
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6",
      release_date: Date.new(2027, 6, 30), release_date_precision: "day"
    }
  end
  let(:admin) { "owner@example.com" }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  def listing(**changes) = supplier_listing(**attributes, **changes)
  def decisions(prepared) = described_class.new(prepared, by: admin)
  def review_codes(prepared) = codes(prepared.reload.review_reasons)
  def open_codes(prepared) = codes(prepared.reload.open_review_reasons)
  def logged(prepared) = prepared.decisions.order(:id).map { |entry| [ entry.action, entry.decided_by, entry.details ] }
  def analysis(**changes) = openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge(changes.stringify_keys)))

  it "needs to know who decides" do
    expect { described_class.new(build(:prepared_product), by: " ") }.to raise_error(ArgumentError)
  end

  describe "a correction" do
    it "sets and locks the field, and the next run builds on it" do
      prepared = prepare(listing).prepared
      expect(prepared.title).to start_with("Elden Ring - Messmer |")

      decisions(prepared).correct(character: "Messmer the Impaler")
      prepare(prepared)

      prepared.reload
      expect(prepared).to have_attributes(character: "Messmer the Impaler", locked_fields: %w[character])
      expect(prepared.origin_of("character")).to eq("manual")
      expect(prepared.title).to start_with("Elden Ring - Messmer the Impaler |")
      expect(logged(prepared)).to eq([ [ "correct", admin, { "fields" => %w[character] } ] ])
    end

    it "touches only what differs, and writes nothing when nothing does" do
      prepared = prepare(listing).prepared

      decisions(prepared).correct(character: prepared.character, studio: "Dragon Studio", material: "PVC Statue")

      expect(prepared.reload.locked_fields).to eq(%w[material])
      expect { decisions(prepared).correct(material: "PVC Statue") }.not_to change(ImportDecision, :count)
    end

    it "can empty a field, and it stays empty" do
      prepared = prepare(listing).prepared

      decisions(prepared).correct(theme: nil, edition_size: nil, character: nil)
      prepare(prepared)

      expect(prepared.reload).to have_attributes(character: nil, locked_fields: %w[character])
      expect(open_codes(prepared)).to include("character_missing")
    end

    it "refuses a field that is not a prepared field" do
      prepared = prepare(listing).prepared

      expect { decisions(prepared).correct(state: "ready") }.to raise_error(ArgumentError, /not a prepared field/)
      expect(prepared.reload.state).not_to eq("excluded")
      expect(prepared.decisions).to be_empty
    end

    it "of a price settles a price a person has to set" do
      prepared = prepare(listing(variants: [ { name: "Regular", full_price: BigDecimal("1200"), currency: "USD" } ])).prepared
      variant = prepared.variants.sole
      expect(open_codes(prepared)).to include("manual_price_required")

      decisions(prepared).correct_variant(variant, price_eur: BigDecimal("1790"))
      prepare(prepared)

      expect(variant.reload).to have_attributes(price_eur: BigDecimal("1790"), price_status: "manual", locked_fields: %w[price_eur])
      expect(open_codes(prepared)).not_to include("manual_price_required")
      expect(logged(prepared).last).to eq([ "correct_variant", admin, { "variant" => variant.variant_key, "fields" => %w[price_eur] } ])
    end

    it "does not reach into another product" do
      prepared = prepare(listing).prepared
      other = prepare(listing(external_id: "99", source_url: "https://www.fanaticanimestore.com/other/", character: "Malenia")).prepared

      expect { decisions(prepared).correct_variant(other.variants.first, sku: "X") }.to raise_error(ArgumentError)
      expect { decisions(prepared).decide_image(other.images.first, "excluded") }.to raise_error(ArgumentError)
    end

    it "is handed back by unlocking; the next run decides again" do
      prepared = prepare(listing).prepared
      decisions(prepared).correct(character: "Someone Else")
      prepare(prepared)

      decisions(prepared).unlock("character")
      expect(prepared.reload).to have_attributes(character: "Someone Else", locked_fields: [])
      prepare(prepared)

      expect(prepared.reload.character).to eq("Messmer")
      expect(logged(prepared).last).to eq([ "unlock", admin, { "field" => "character" } ])
      expect { decisions(prepared).unlock("character") }.not_to change(ImportDecision, :count)
    end

    it "is written again after unlocking even when no run saw the correction" do
      prepared = prepare(listing).prepared
      variant = prepared.variants.first
      sku, price = variant.sku, variant.price_eur

      decisions(prepared).correct(character: "Someone Else", copy: { "heading" => "Mine", "paragraph" => "Text.", "features" => [] })
      decisions(prepared).correct_variant(variant, sku: "CUSTOM-1", price_eur: BigDecimal("999"), scale: "1:3")
      %w[character copy].each { |field| decisions(prepared).unlock(field) }
      %w[sku price_eur scale].each { |field| decisions(prepared).unlock(field, variant: variant) }
      expect(variant.reload.locked_fields).to eq([])
      prepare(prepared)

      expect(prepared.reload).to have_attributes(character: "Messmer", copy: AiHelpers::SAMPLE_COPY)
      expect(variant.reload).to have_attributes(sku: sku, scale: "1:6")
      # A calculated price only ever goes up: the higher price stays.
      expect(variant.price_eur).to eq(BigDecimal("999"))
      expect(price).to be < BigDecimal("999")
    end
  end

  describe "finishing a review" do
    it "accepts a doubt, and the product is ready" do
      stub_openai_pipeline("product_analysis" => analysis(concerns: [ "The base looks unfinished." ]))
      prepared = prepare(listing).prepared
      expect(prepared).to have_attributes(state: "review", eligibility: "manual_review")

      decisions(prepared).finish_review

      prepared.reload
      expect(prepared).to have_attributes(state: "ready", eligibility: "eligible")
      expect(prepared.review_reasons.sole).to include("code" => "model_concerns", "acknowledged" => true, "acknowledged_by" => admin)
      expect(prepared.open_review_reasons).to be_empty
      expect(logged(prepared)).to eq([ [ "finish_review", admin, { "accepted" => %w[model_concerns] } ] ])
    end

    it "holds through later runs, and ends when the finding changes" do
      stub_openai_pipeline("product_analysis" => analysis(concerns: [ "The base looks unfinished." ]))
      prepared = prepare(listing).prepared
      decisions(prepared).finish_review

      prepare(prepared, force: %w[identity])
      expect(prepared.reload.state).to eq("ready")

      stub_openai_pipeline("product_analysis" => analysis(concerns: [ "The face differs between two images." ]))
      AiResult.delete_all
      prepare(prepared, force: %w[analysis])

      expect(prepared.reload.state).to eq("review")
      expect(open_codes(prepared)).to eq(%w[model_concerns])
    end

    it "leaves what is missing: such a reason goes away only with its cause" do
      stub_openai_pipeline(
        "product_analysis" => analysis(franchise: "Bloodborne", franchise_confidence: "high", concerns: [ "Check the weapon." ]),
        "franchise_resolution" => openai_http(openai_answer({ "match" => nil, "short_name" => "Bloodborne", "confidence" => "high" }))
      )
      prepared = prepare(listing(franchise: nil)).prepared
      expect(open_codes(prepared)).to include("model_concerns", "franchise_unconfirmed")

      decisions(prepared).finish_review

      expect(open_codes(prepared)).to eq(%w[franchise_unconfirmed])
      expect(prepared.reload.state).to eq("review")

      prepared.franchise.update!(status: "confirmed")
      Imports::State.refresh!(prepared)
      expect(prepared.reload.state).to eq("ready")
    end

    it "does nothing when nothing is open" do
      prepared = prepare(listing).prepared

      expect { decisions(prepared).finish_review }.not_to change(ImportDecision, :count)
      expect(prepared.reload.state).to eq("ready")
    end
  end

  describe "a request for a review" do
    it "keeps a ready product back until a review is finished" do
      prepared = prepare(listing).prepared

      decisions(prepared).flag("  The price looks low. ")

      expect(prepared.reload).to have_attributes(state: "review", review_note: "The price looks low.")
      expect(prepared.review_reasons).to eq([ { "code" => "manual_review", "detail" => "The price looks low." } ])

      prepare(prepared)
      expect(prepared.reload.state).to eq("review")

      decisions(prepared).finish_review
      expect(prepared.reload).to have_attributes(state: "ready", review_note: nil)
    end
  end

  # Main or side for one product (#121): a person's word, like a hold.
  describe "main or side for this product alone" do
    let(:prepared) { prepare(listing).prepared }

    it "sets the product apart from its franchise and back, logs each change, and touches nothing else of the product" do
      before = prepared.reload.attributes.except("standing", "updated_at")

      expect(decisions(prepared).set_standing("main")).to be(true)
      expect(prepared.reload.standing).to eq("main")
      expect(Imports::Standing.of(prepared)).to have_attributes(value: "main", basis: "product")
      expect(decisions(prepared).set_standing(" side ")).to be(true)
      expect(decisions(prepared).set_standing("")).to be(true)

      expect(prepared.reload.standing).to be_nil
      expect(prepared.attributes.except("standing", "updated_at")).to eq(before)
      expect(prepared.field_origins.keys + prepared.locked_fields).not_to include("standing")
      expect(logged(prepared)).to eq([
        [ "set_standing", admin, { "standing" => "main", "was" => "as its franchise" } ],
        [ "set_standing", admin, { "standing" => "side", "was" => "main" } ],
        [ "set_standing", admin, { "standing" => "as its franchise", "was" => "side" } ]
      ])
    end

    it "changes and logs nothing where the product stands so already, and refuses a value that is none of the three" do
      expect(decisions(prepared).set_standing(nil)).to be(false)
      decisions(prepared).set_standing("side")
      expect(decisions(prepared).set_standing("side")).to be(false)
      expect { decisions(prepared).set_standing("both") }.to raise_error(Imports::Error, "Choose \"as its franchise\", main or side.")

      expect(prepared.reload.standing).to eq("side")
      expect(logged(prepared).size).to eq(1)
    end

    it "runs no step and asks no model, and a later run leaves the person's word alone" do
      steps = prepared.steps.order(:id).map { |step| [ step.name, step.status, step.input_fingerprint, step.updated_at ] }
      WebMock.reset_executed_requests!

      decisions(prepared).set_standing("main")

      expect(prepared.steps.reload.order(:id).map { |step| [ step.name, step.status, step.input_fingerprint, step.updated_at ] }).to eq(steps)
      expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
      prepare(prepared)
      expect(prepared.reload.standing).to eq("main")
      # It is in no step's input: nothing ran again for it.
      expect(prepared.steps.order(:id).map { |step| [ step.name, step.input_fingerprint ] }).to eq(steps.map { |name, _status, fingerprint, _at| [ name, fingerprint ] })
    end
  end

  describe "a hold" do
    it "pauses a product: no run works on it, whoever starts it" do
      prepared = Imports::Intake.call(listing)
      decisions(prepared).pause("Waiting for the studio's answer.")

      result = prepare(prepared)
      batch = Imports::Runner.new(products: [ prepared.supplier_product ], client: model_client, workspaces: import_workspaces).call

      expect(result.ran).to eq([])
      expect(batch.rows.sole.ran).to eq([])
      expect(prepared.reload).to have_attributes(state: "new", hold: "paused", hold_note: "Waiting for the studio's answer.")
      expect(prepared.steps).to be_empty
      expect(openai_requests).to be_empty

      decisions(prepared).release
      prepare(prepared)
      expect(prepared.reload).to have_attributes(state: "ready", hold: nil, hold_note: nil)
      expect(logged(prepared).map(&:first)).to eq(%w[pause release])
    end

    it "rules a product out, with the person's reason, until it is taken back" do
      prepared = prepare(listing).prepared

      decisions(prepared).exclude("We do not sell this studio.")

      expect(prepared.reload).to have_attributes(state: "excluded", eligibility: "excluded")
      expect(prepared.exclusion_reasons).to eq([ { "code" => "manual_exclusion", "detail" => "We do not sell this studio." } ])
      expect(prepare(prepared, force: %w[analysis]).ran).to eq([])

      decisions(prepared).release
      expect(prepared.reload).to have_attributes(state: "ready", eligibility: "eligible", exclusion_reasons: [])
    end

    it "does not lift what the content review excluded" do
      stub_openai_pipeline("content_review" => openai_review(1 => "approved", 2 => [ "excluded", "explicit_sexual_act" ]))
      prepared = prepare(listing).prepared

      decisions(prepared).exclude
      decisions(prepared).release

      expect(prepared.reload.state).to eq("excluded")
      expect(codes(prepared.exclusion_reasons)).to eq(%w[explicit_content])
    end
  end

  describe "a decision about an image" do
    let(:undecided) { openai_review(1 => "approved", 2 => [ "uncertain", "censored_genitals", "Hard to say." ]) }
    let(:possible_minor) { openai_review(1 => "approved", 2 => [ "uncertain", "possible_minor", "Hard to say." ]) }

    it "approves an image the review could not decide about, and the analysis sees it on the next run" do
      stub_openai_pipeline("content_review" => undecided)
      prepared = prepare(listing).prepared
      image = prepared.images.second
      expect(prepared.state).to eq("review")

      decisions(prepared).decide_image(image, "approved")

      expect(image.reload).to have_attributes(status: "approved", reviewed_status: "manual_review", decision: "approved", decided_by: admin)
      expect(prepared.reload.state).to eq("ready")
      expect(logged(prepared).sole.last).to include("decision" => "approved", "reviewed" => "manual_review", "sha256" => image.sha256)

      openai_requests.clear
      expect(prepare(prepared).ran).to include("analysis")
      expect(openai_images(openai_requests.find { |body| openai_schema(body) == "product_analysis" }).size).to eq(2)
    end

    it "leaves an image out, also one the review approved" do
      stub_openai_pipeline("content_review" => undecided)
      prepared = prepare(listing).prepared

      decisions(prepared).decide_image(prepared.images.second, "excluded")
      expect(prepared.reload.state).to eq("ready")
      expect(prepared.images.map(&:status)).to eq(%w[approved excluded])

      decisions(prepared).decide_image(prepared.images.first, "excluded")
      expect(prepared.reload.state).to eq("review")
      expect(open_codes(prepared)).to eq(%w[no_approved_image])
    end

    it "can be taken back" do
      stub_openai_pipeline("content_review" => undecided)
      prepared = prepare(listing).prepared
      image = prepared.images.second
      decisions(prepared).decide_image(image, "approved")

      decisions(prepared).decide_image(image, nil)

      expect(image.reload).to have_attributes(status: "manual_review", decision: nil, decided_by: nil, decided_at: nil)
      expect(open_codes(prepared)).to eq(%w[images_need_review])
    end

    it "never approves what the review excluded" do
      stub_openai_pipeline("content_review" => openai_review(1 => "approved", 2 => [ "excluded", "exposed_genitals" ]))
      prepared = prepare(listing).prepared
      image = prepared.images.second

      expect { decisions(prepared).decide_image(image, "approved") }.to raise_error(Imports::Error, /cannot be approved/)
      expect { decisions(prepared).decide_image(image, "seen") }.to raise_error(Imports::Error)
      expect(image.reload.status).to eq("excluded")
      expect(prepared.decisions).to be_empty
    end

    it "never approves an image that may show a minor in a sexualised way; it can only be left out" do
      stub_openai_pipeline("content_review" => possible_minor)
      prepared = prepare(listing).prepared
      image = prepared.images.second
      expect(image).to have_attributes(status: "manual_review", reasons: %w[possible_minor])

      expect { decisions(prepared).decide_image(image, "approved") }.to raise_error(Imports::Error, "This image may show a minor in a sexualised way; it can only be left out.")
      expect(image.reload).to have_attributes(status: "manual_review", decision: nil)
      expect(prepared.reload.state).to eq("review")
      expect(prepared.decisions).to be_empty

      decisions(prepared).decide_image(image, "excluded")
      expect(image.reload.status).to eq("excluded")
      expect(prepared.reload.state).to eq("ready")
    end

    it "does not approve an image either for which a model named the rule about minors without a clear verdict" do
      stub_openai_pipeline("content_review" => openai_review(1 => "approved", 2 => [ "approved", "sexualised_minor", "Contradicts itself." ]))
      prepared = prepare(listing).prepared
      image = prepared.images.second
      expect(image).to have_attributes(status: "manual_review", reasons: %w[sexualised_minor])

      expect { decisions(prepared).decide_image(image, "approved") }.to raise_error(Imports::Error, /can only be left out/)
      expect(image.reload).to have_attributes(status: "manual_review", decision: nil)
    end

    it "is not stored as approved by the database either, whatever decision a row claims" do
      stub_openai_pipeline("content_review" => possible_minor)
      image = prepare(listing).prepared.images.second

      expect { image.update_columns(status: "approved", decision: "approved") }.to raise_error(ActiveRecord::StatementInvalid, /prepared_images_no_approval_of_a_possible_minor/)
    end

    it "ends when a later review finds that the image may show a minor" do
      stub_openai_pipeline("content_review" => undecided)
      prepared = prepare(listing).prepared
      decisions(prepared).decide_image(prepared.images.second, "approved")

      AiResult.delete_all
      ImageReview.delete_all
      stub_openai_pipeline("content_review" => possible_minor)
      prepare(prepared, force: %w[image_review])

      expect(prepared.images.reload.second).to have_attributes(status: "manual_review", reasons: %w[possible_minor], decision: nil)
      expect(prepared.reload.state).to eq("review")
    end

    it "cannot be forced past the database either" do
      stub_openai_pipeline("content_review" => openai_review(1 => "approved", 2 => [ "excluded", "exposed_genitals" ]))
      image = prepare(listing).prepared.images.second

      expect { image.update_columns(status: "approved") }.to raise_error(ActiveRecord::StatementInvalid, /prepared_images_approval_has_a_basis/)
    end

    it "survives a new review of the same file" do
      stub_openai_pipeline("content_review" => undecided)
      prepared = prepare(listing).prepared
      decisions(prepared).decide_image(prepared.images.second, "approved")

      prepare(prepared, force: %w[image_review])

      expect(prepared.images.reload.map(&:status)).to eq(%w[approved approved])
      expect(prepared.reload.state).to eq("ready")
    end

    it "ends when the review now excludes the image" do
      stub_openai_pipeline("content_review" => undecided)
      prepared = prepare(listing).prepared
      decisions(prepared).decide_image(prepared.images.second, "approved")

      AiResult.delete_all
      ImageReview.delete_all
      stub_openai_pipeline("content_review" => openai_review(1 => "approved", 2 => [ "excluded", "exposed_genitals" ]))
      prepare(prepared, force: %w[image_review])

      expect(prepared.images.reload.second).to have_attributes(status: "excluded", reviewed_status: "excluded", decision: nil)
    end

    it "ends when the supplier replaces the file" do
      stub_openai_pipeline("content_review" => undecided)
      prepared = prepare(listing).prepared
      image = prepared.images.second
      decisions(prepared).decide_image(image, "approved")

      image.update_columns(sha256: "f" * 64)
      prepare(prepared, force: %w[image_review])

      expect(image.reload).to have_attributes(status: "manual_review", decision: nil)
    end
  end

  describe "a link to a product of the shop" do
    let(:prepared) { prepare(listing).prepared }
    let(:shop_id) { "gid://shopify/Product/7001" }

    it "says which product of the shop this one is, with who said so and why" do
      expect(decisions(prepared).link_shop_product("7001", title: "  Messmer in the shop ", basis: "title")).to be(true)

      expect(prepared.reload.shop_product).to have_attributes(
        shopify_product_id: shop_id, origin: "existing", basis: "title", title: "Messmer in the shop", linked_by: admin, number: "7001"
      )
      expect(logged(prepared)).to eq([ [ "link_shop_product", admin, { "shop_product" => shop_id, "basis" => "title" } ] ])
      expect(prepared.state).to eq("ready")
    end

    it "is made once: the same link again changes nothing, another one needs the first to be removed" do
      decisions(prepared).link_shop_product(shop_id)

      expect(decisions(prepared).link_shop_product(shop_id)).to be(false)
      expect { decisions(prepared).link_shop_product("7002") }.to raise_error(Imports::Error, /linked to #{shop_id} already/)
      expect(prepared.reload.shop_product.shopify_product_id).to eq(shop_id)
      expect(prepared.decisions.count).to eq(1)
    end

    it "does not give one product of the shop to two prepared products" do
      other = prepare(listing(original_title: "Elden Ring Malenia 1/4 Scale Statue", character: "Malenia", scale: "1:4")).prepared
      decisions(other).link_shop_product(shop_id)

      expect { decisions(prepared).link_shop_product(shop_id) }.to raise_error(Imports::Error, "Prepared product #{other.id} is linked to this product of the shop.")
      expect(prepared.reload.shop_product).to be_nil
    end

    it "takes only a product of the shop and a basis it knows" do
      expect { decisions(prepared).link_shop_product("gid://shopify/ProductVariant/1") }.to raise_error(Imports::Error, /not a product of the shop/)
      expect { decisions(prepared).link_shop_product("seven") }.to raise_error(Imports::Error, /not a product of the shop/)
      expect { decisions(prepared).link_shop_product(shop_id, basis: "guess") }.to raise_error(Imports::Error, "Unknown basis.")
      expect(ShopProduct.count).to eq(0)
    end

    it "can be taken back" do
      decisions(prepared).link_shop_product(shop_id)

      expect(decisions(prepared).unlink_shop_product).to be(true)
      expect(prepared.reload.shop_product).to be_nil
      expect(logged(prepared).last).to eq([ "unlink_shop_product", admin, { "shop_product" => shop_id } ])
      expect(decisions(prepared).unlink_shop_product).to be(false)
    end

    it "stays when the import created the product: without it the product would be created a second time" do
      prepared.create_shop_product!(shopify_product_id: shop_id, origin: "created", linked_by: "import")

      expect { decisions(prepared).unlink_shop_product }.to raise_error(Imports::Error, /the link stays/)
      expect(prepared.reload.shop_product).to be_present
    end

    it "is not made to a product a person said is another statue: that is taken back first, not silently" do
      decisions(prepared).declare_other_statue(shop_id, basis: "similar")

      expect { decisions(prepared).link_shop_product(shop_id) }.to raise_error(Imports::Error, "#{shop_id} was said to be another statue than this product. Take that back first.")
      expect(prepared.reload.shop_product).to be_nil
      expect(prepared.other_statues.sole.shopify_product_id).to eq(shop_id)
    end
  end

  describe "another statue" do
    let(:prepared) { prepare(listing).prepared }
    let(:shop_id) { "gid://shopify/Product/7001" }

    it "says that a product of the shop is another statue, with who said so, what it was called and its SKUs" do
      expect(decisions(prepared).declare_other_statue("7001", title: " Messmer,  the first ", basis: "sku", skus: [ "dragon-studio-messmer", " ", "dragon-studio-messmer" ])).to be(true)

      expect(prepared.reload.other_statues.sole).to have_attributes(
        shopify_product_id: shop_id, title: "Messmer, the first", basis: "sku", skus: %w[dragon-studio-messmer], decided_by: admin, number: "7001"
      )
      expect(logged(prepared)).to eq([ [ "declare_other_statue", admin, { "shop_product" => shop_id, "basis" => "sku", "skus" => %w[dragon-studio-messmer] } ] ])
      expect(prepared.state).to eq("ready")
    end

    it "concerns one pair: the same word again changes nothing, another product of the shop is a decision of its own" do
      decisions(prepared).declare_other_statue(shop_id, basis: "title")

      expect(decisions(prepared).declare_other_statue(shop_id, basis: "similar")).to be(false)
      expect(decisions(prepared).declare_other_statue("7002", basis: "similar")).to be(true)
      expect(prepared.reload.other_statues.map { |other| [ other.shopify_product_id, other.basis ] }).to eq([ [ shop_id, "title" ], [ "gid://shopify/Product/7002", "similar" ] ])
      expect(prepared.decisions.count).to eq(2)
    end

    it "is not said of the product this one is linked to" do
      decisions(prepared).link_shop_product(shop_id)

      expect { decisions(prepared).declare_other_statue(shop_id, basis: "title") }.to raise_error(Imports::Error, /linked to #{shop_id}: that is this product/)
      expect(prepared.reload.other_statues).to be_empty
    end

    it "may be said while the product is linked to another one, and is said for each prepared product on its own" do
      other = prepare(listing(original_title: "Elden Ring Malenia 1/4 Scale Statue", character: "Malenia", scale: "1:4")).prepared
      decisions(other).link_shop_product(shop_id)
      decisions(prepared).link_shop_product("7002")

      expect(decisions(prepared).declare_other_statue(shop_id, basis: "similar")).to be(true)
      expect(other.reload.other_statues).to be_empty
    end

    it "takes only a product of the shop and a basis a search gives" do
      expect { decisions(prepared).declare_other_statue("gid://shopify/ProductVariant/1", basis: "sku") }.to raise_error(Imports::Error, /not a product of the shop/)
      expect { decisions(prepared).declare_other_statue(shop_id, basis: "manual") }.to raise_error(Imports::Error, "Unknown basis.")
      expect(OtherStatue.count).to eq(0)
    end

    it "can be taken back while the product has no link" do
      decisions(prepared).declare_other_statue(shop_id, basis: "similar")

      expect(decisions(prepared).withdraw_other_statue("7001")).to be(true)
      expect(prepared.reload.other_statues).to be_empty
      expect(logged(prepared).last).to eq([ "withdraw_other_statue", admin, { "shop_product" => shop_id } ])
      expect(decisions(prepared).withdraw_other_statue(shop_id)).to be(false)
    end

    it "stays once the product is linked: its SKU may carry the number the word gave it" do
      decisions(prepared).declare_other_statue(shop_id, basis: "sku", skus: %w[dragon-studio-messmer])
      prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7002", origin: "created", linked_by: "import")

      expect { decisions(prepared).withdraw_other_statue(shop_id) }.to raise_error(Imports::Error, /what was said about #{shop_id} stays/)
      expect(prepared.reload.other_statues.size).to eq(1)
    end

    it "goes with the prepared product" do
      decisions(prepared).declare_other_statue(shop_id, basis: "similar")

      PreparedProduct.where(id: prepared.id).delete_all

      expect(OtherStatue.count).to eq(0)
    end
  end

  it "changes nothing while another process is preparing the product" do
    prepared = prepare(listing).prepared
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    other = PG.connect({ dbname: config[:database], host: config[:host], port: config[:port], user: config[:username], password: config[:password] }.compact)
    other.exec("SELECT pg_advisory_lock(#{Imports::Lock::NAMESPACE}, #{prepared.id})")

    expect { decisions(prepared).exclude("No.") }.to raise_error(Imports::Busy, /being prepared right now/)
    expect { decisions(prepared).correct(character: "Someone") }.to raise_error(Imports::Busy)
    expect { decisions(prepared).set_standing("main") }.to raise_error(Imports::Busy)

    expect(prepared.reload).to have_attributes(state: "ready", hold: nil, locked_fields: [], standing: nil)
    expect(prepared.decisions).to be_empty
  ensure
    other&.close
  end

  it "keeps the log entries as they were written" do
    prepared = prepare(listing).prepared
    decisions(prepared).flag("Look.")

    expect { prepared.decisions.sole.update!(decided_by: "someone@example.com") }.to raise_error(ActiveRecord::ReadOnlyRecord)
  end
end
