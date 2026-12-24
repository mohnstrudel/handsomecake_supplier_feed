require "rails_helper"

# The step "copy" and the supplier's description (#100; owner, 2026-12-24):
# the description prompt is given the lines code kept, and a description
# that exists stays. The texts, the material, the photos and the model are
# in spec/services/imports/preparation_spec.rb.
RSpec.describe Imports::Steps::WriteDescription do
  let(:supplier) { create(:fnc_supplier) }
  let(:admin) { "owner@example.com" }
  let(:payment_plan) do
    [
      "FNC Select – Artistry in every detail.", "EX: extra ship parts and a second head", "- Cloth scroll *1", "Region | Scale/Version | Shipping cost range",
      "United States | / | $40/40-65USD", "Payment Plan", "Deposit:79USD/129USD(paid now)", "Price:239USD/349USD",
      *Array.new(70) { |index| "First month:80USD/110USD, invoice number #{index + 1}" }
    ].join("\n")
  end
  # What FNC's page says where it says nothing about the product.
  let(:nothing_about_it) { "FNC Select – Artistry in every detail.\nPayment Plan\nDeposit:209USD(paid now)\nPrice:609USD" }
  let(:built_in) { Ai::Prompts::ProductCopy::BUILT_IN }
  let(:own_words) { built_in.with(audience: "for collectors who know every edition.", rules: "No prices.", draws_on: "data_and_character", paragraph_max_words: 90) }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  def listing(description: payment_plan, **attributes)
    supplier_listing(
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring", character: "Messmer the Impaler",
      studio: "Dragon Studio", scale: "1:6", material: "PU+Resin", images: 3, release_date: Date.new(2027, 6, 30), release_date_precision: "day",
      description: description, **attributes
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

  def use(wording) = DescriptionInstruction.create!(wording.to_h.merge(action: "saved", saved_by: admin))
  def record(prepared) = prepared.steps.reload.find_by!(name: "copy")
  def due(prepared) = Imports::Pipeline.new(PreparedProduct.find(prepared.id), ai_blocker: nil).due_step
  def copy_requests = openai_requests.select { |body| openai_schema(body) == "product_copy" }
  def texts(prepared) = prepared.reload.attributes.slice("copy", "translations", "locked_fields", "review_reasons", "state")

  describe "its input" do
    it "is the description as code cuts it, the same lines the model is given" do
      prepared = run(listing)

      expect(step(prepared).input["description"]).to eq([ "EX: extra ship parts and a second head", "- Cloth scroll *1" ])
      text = openai_text(copy_requests.sole)
      expect(text).to end_with(
        "Supplier's description, line 1: EX: extra ship parts and a second head\nSupplier's description, line 2: - Cloth scroll *1\n</product>"
      )
      expect(text).not_to match(/USD|Deposit|Price|month|Region|FNC Select/)
      expect(AiRequest.find_by!(purpose: "product_copy").prompt_version).to eq("2")
      # Written down: another digest here, from the cut of the description or the shape of the input, writes the
      # descriptions of version 2 again, products of the shop included (AGENTS.md, "Changing the model work").
      expect(record(prepared).input_fingerprint).to eq(step(prepared).fingerprint).and eq("9cb79fbbba67c44f6edb3ec945d20924d83a0b7fda952b908dae09226a38afda")
    end

    # The pin above is of a listing with short lines: it is the digest from before a long line was sent whole.
    it "has a long line whole, where the analysis is shown its first 300 characters" do
      prose = "She stands on a cliff above the sea, her cloak in the wind. " * 10
      prepared = run(listing(description: "#{prose}\nDeposit:79USD"))

      expect(step(prepared).input["description"]).to eq([ prose.squish ])
      expect(openai_text(copy_requests.sole)).to end_with("Supplier's description, line 1: #{prose.squish}\n</product>")
      analysis = openai_requests.find { |body| openai_schema(body) == "product_analysis" }
      expect(openai_text(analysis)).to include("Line 1: #{prose[0, 300].strip}\n</supplier_description>")
      expect(due(prepared)).to be_nil
    end

    it "moves with a line about the product, not with a price in the payment plan" do
      product = listing
      prepared = run(product)
      openai_requests.clear

      product.update!(description: payment_plan.sub("239USD", "259USD").sub("$40/40-65USD", "$45/45-70USD"))
      expect(due(prepared)).to be_nil

      product.update!(description: payment_plan.sub("a second head", "a third head"))
      expect(step(prepared).recorded?(record(prepared))).to be(false)
      run(prepared)
      expect(copy_requests.size).to eq(1)
      expect(openai_text(copy_requests.sole)).to include("a third head")
    end

    it "leaves the supplier's description as it was" do
      product = listing
      expect { run(product) }.not_to change { product.reload.description }
    end
  end

  describe "a listing whose cut description is empty" do
    it "gets its description from the names, the title and what the photos show, and nobody is asked about it" do
      prepared = run(listing(description: nothing_about_it))

      expect(step(prepared).input["description"]).to eq([])
      expect(openai_text(copy_requests.sole)).to include("What the photos show: ").and end_with("Supplier's title: Elden Ring Messmer the Impaler 1/6 Scale Statue\n</product>")
      expect(prepared).to have_attributes(state: "ready", review_reasons: [], copy: AiHelpers::SAMPLE_COPY)
      expect(due(prepared)).to be_nil
    end
  end

  # The digests of the step's input in its four shapes as the code before #100 (51567df) computed them for these
  # listings: without and with the material, each without and with the photos. A record of that code holds.
  describe "a deploy over the descriptions that exist" do
    shapes = [ [ false, false ], [ false, true ], [ true, false ], [ true, true ] ]
    recorded = {
      "a payment plan of more than 2,500 characters" => %w[
        f7f42b8e26efbfe1264fc41a16d93155420cd721fa42f268aa9c746b47892cb0
        1d9103158a9b2b07650557600e9d3a364c95e23198a3b5cf78df602891680319
        027b026efb65a6528d3bac8901ab3aba5206d2c8e00bbcc153f765f497751857
        b7b24a140a33105d0251e97c9c2e9b2ab6d998f39047e3705179f7a24df4f6e0
      ],
      "nothing about the product" => %w[
        6aee1267acc02299ba62835013bafa5e2a186de64d6d167418cc871be8bb7f43
        f24ab1d62b42e499b77831d0292c54b4059e68b03632309928ef5ded18a245a4
        d6146d191e48ddee856e795fdf441ce92fb39c089b700e24bac2d432f444ccb1
        3df6b53a583644fc7b6c7ea43f4c7c545cc0246fa59d7b81ac47170376509c97
      ],
      "no description" => %w[
        263965c153700131caeb0ed6f0d339180b3423aa43ec8cef5e9622e09333609f
        9819357c59ed3c6b07b40a89f133916c3b4ece3a3a215b424f33c6e6f7ad2aef
        85c68f75369464895b27719426b24d476a950b64b3ce9f6e3d3b61eb47fe497b
        4e40a735bdf675de0f3bd74d1f226e9c1ab005f0004fcc15649bbf4ab3370711
      ]
    }.freeze
    # The same listing with a description a person locked.
    locked = %w[
      919f1a96f820bc6a5e6f8c830ab4991d2d55216f19626cc86bc74b279b6d22f4
      bce3c80fa033305192e8980e89762651644350be4b3f9763ac182dfd9a4a0b2b
      4e0b9b3470d63ca1a892f5a75b088da516f59db37fee8733a3002f50211e421c
      e66c055688217112e0ffc16e25569f5963ed5384cfa486a9e52c645c3c2210d8
    ].freeze

    def description_of(name) = { "nothing about the product" => nothing_about_it, "no description" => nil }.fetch(name, payment_plan)

    # The product as the code before left it: a record with its digest, and no answer in the cache to fall back on.
    def as_it_was(prepared, digest)
      record(prepared).update_columns(input_fingerprint: digest)
      AiResult.where(purpose: %w[product_copy translation]).delete_all
      openai_requests.clear
      prepared.reload
    end

    def nothing_happens(prepared, digest)
      before = texts(prepared)
      expect(due(prepared)).to be_nil
      run(prepared)
      expect(openai_requests).to be_empty
      expect(texts(prepared)).to eq(before)
      expect(record(prepared).input_fingerprint).to eq(digest)
    end

    recorded.each do |name, digests|
      shapes.zip(digests).each do |(material, photos), digest|
        it "writes nothing again for a listing with #{name}, written with#{'out' unless material} the material and with#{'out' unless photos} the photos, whatever text is in use" do
          prepared = as_it_was(run(listing(description: description_of(name))), digest)

          nothing_happens(prepared, digest)
          [ built_in, own_words ].product(shapes).each do |wording, (with_material, with_photos)|
            use(wording.with(material_in_data: with_material, photos_in_data: with_photos))
            nothing_happens(prepared, digest)
          end
        end
      end
    end

    let(:old) { recorded.values.first.first }

    it "is over other shapes than the present ones" do
      prepared = run(listing)
      digests = step(prepared).alternate_fingerprints

      expect(digests.size).to eq(8)
      expect(digests.uniq.size).to eq(8)
      expect(digests.last(4)).to eq(recorded.values.first)
    end

    locked.each do |digest|
      it "leaves a description a person wrote as it is (#{digest.first(8)})" do
        prepared = run(listing)
        Imports::Decisions.new(prepared, by: admin).correct(copy: { "heading" => "My heading", "paragraph" => "My own words.", "features" => [ "One" ] })
        run(prepared)

        nothing_happens(as_it_was(prepared, digest), digest)
      end
    end

    it "leaves a description alone whose finding a person accepted" do
      stub_openai_pipeline("product_copy" => openai_http(openai_answer(AiHelpers::SAMPLE_COPY.merge("heading" => "Messmer for $609"))))
      prepared = run(listing)
      Imports::Decisions.new(prepared, by: admin).finish_review
      expect(prepared.reload.review_reasons.sole).to include("code" => "copy_money_amount", "acknowledged" => true)

      nothing_happens(as_it_was(prepared, old), old)
    end

    it "leaves one alone that waits for a person, and one the model refused" do
      stub_openai_pipeline("product_copy" => openai_http(openai_answer(AiHelpers::SAMPLE_COPY.merge("heading" => "Messmer for $609"))))
      waiting = run(listing)
      expect(waiting.state).to eq("review")
      nothing_happens(as_it_was(waiting, old), old)

      stub_openai_pipeline("product_copy" => openai_http(openai_refusal))
      refused = run(waiting, force: %w[copy])
      expect(refused).to have_attributes(state: "review", copy: nil)
      nothing_happens(as_it_was(refused, old), old)
    end

    it "leaves a product of the shop alone, with a translation a person corrected" do
      prepared = run(listing)
      german = prepared.translations.merge("de" => prepared.translations["de"].merge("heading" => "Meine Überschrift"))
      Imports::Decisions.new(prepared, by: admin).correct(translations: german)
      prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7101", origin: "created", linked_by: admin)
      run(prepared)

      nothing_happens(as_it_was(prepared, old), old)
      expect(prepared.translations["de"]).to include("heading" => "Meine Überschrift")
    end

    # #120: a record of an earlier shape holds across a wait for a step it requires.
    it "holds across a wait" do
      prepared = as_it_was(run(listing), old)
      run(prepared, model: false, force: %w[image_review])
      expect(record(prepared)).to have_attributes(status: "blocked", input_fingerprint: old)
      openai_requests.clear

      run(prepared)

      expect(copy_requests).to be_empty
      expect(record(prepared)).to have_attributes(status: "succeeded", input_fingerprint: old)
    end

    it "gives the cut description to one that is due for another reason, once" do
      prepared = as_it_was(run(listing), old)
      Imports::Decisions.new(prepared, by: admin).correct(character: "Messmer the Kindred")

      run(prepared)

      expect(openai_text(copy_requests.sole)).to include("Characters: Messmer the Kindred", "Supplier's description, line 2: - Cloth scroll *1").and(satisfy { |text| !text.include?("USD") })
      expect(record(prepared).input_fingerprint).to eq(step(prepared).fingerprint)
      expect(due(prepared)).to be_nil
    end

    # The digest does not say which line changed, so such a record ends as it always did.
    it "ends with any change of the stored description, as before" do
      product = listing
      prepared = as_it_was(run(product), old)
      product.update!(description: payment_plan.sub("239USD", "259USD"))

      expect(due(prepared)).to eq("copy")
    end
  end
end
