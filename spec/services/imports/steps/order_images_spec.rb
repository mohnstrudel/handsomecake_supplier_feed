require "rails_helper"

# The step "image_order" (docs/IMPORT.md, "The image order"): the first
# and the second image of a new product in the shop, from the model's
# description of the approved photos and the rule of code.
RSpec.describe Imports::Steps::OrderImages do
  let(:supplier) { create(:fnc_supplier) }
  let(:listing) do
    supplier_listing(
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6", images: 4, variants: [ { full_price: BigDecimal("609.00") } ]
    )
  end
  # #1 a banner, #2 the whole statue at the edge of a wide picture, #3 the
  # whole statue centred, #4 a closer view of #3.
  let(:framing) do
    {
      1 => { "kind" => "graphic", "framing" => "none", "position" => "none", "fill" => "none", "view" => "none" },
      2 => { "position" => "left", "fill" => "small" },
      4 => { "framing" => "most", "closer_view_of" => 3 }
    }
  end

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline("image_framing" => ->(body) { openai_framing(body, framing) })
  end

  def images(prepared) = prepared.images.order(:position).to_a
  def sha(prepared, number) = images(prepared)[number - 1].sha256
  def record(prepared) = prepared.steps.reload.find_by!(name: "image_order")
  def framing_requests = openai_requests.count { |body| openai_schema(body) == "image_framing" }

  # The step is optional (owner, 2026-12-16, decision 4 of #80): however it
  # ends, the product is ready, eligible and can be planned for the shop.
  def expect_ready_without_it(prepared)
    prepared.reload
    expect(prepared).to have_attributes(state: "ready", eligibility: "eligible")
    expect(prepared.prepared_at).to be_present
    expect(Shopify::ProductPlan.plannable?(prepared)).to be(true)
  end

  it "places the centred whole view first and its closer view second, and the product stays ready" do
    prepared = prepare(listing).prepared.reload

    expect(prepared).to have_attributes(first_image_sha256: sha(prepared, 3), second_image_sha256: sha(prepared, 4), state: "ready")
    expect(prepared.origin_of("first_image_sha256")).to eq("model")
    expect(prepared.origin_of("second_image_sha256")).to eq("model")
    expect(prepared.shop_images.map(&:position)).to eq([ 2, 3, 0, 1 ])
    expect(prepared.notes).to include(
      "code" => "image_order_chosen", "step" => "image_order",
      "detail" => "First in the shop: #3 (the whole statue, centred). On hover: #4 (a closer view of the first)."
    )
    expect(record(prepared).details).to include("ordered" => true, "photos" => 4, "first" => "#3", "second" => "#4")
    expect(record(prepared).details["shots"]).to eq(
      sha(prepared, 1) => "graphic", sha(prepared, 2) => "whole, left, small, front", sha(prepared, 3) => "whole, centre, large, front",
      sha(prepared, 4) => "most, centre, large, front, closer view of #3"
    )
  end

  it "shows the model the approved photos and nothing of the listing" do
    prepared = prepare(listing).prepared
    body = openai_requests.find { |request| openai_schema(request) == "image_framing" }

    expect(framing_numbers(body)).to eq([ 1, 2, 3, 4 ])
    expect(openai_text(body)).not_to include("Messmer")
    expect(asked.last).to eq("image_framing")
    expect(AiRequest.where(purpose: "image_framing").sole.product).to eq(prepared.supplier_product)
  end

  it "does nothing on a second run" do
    prepared = prepare(listing).prepared
    requests = openai_requests.size

    result = prepare(prepared)

    expect(result.ran).to be_empty
    expect(openai_requests.size).to eq(requests)
  end

  # Mutation 7 of the plan: the step's own places in its input would make it run on every run.
  it "does not take the places it wrote into its input" do
    prepared = prepare(listing).prepared.reload
    fingerprint = record(prepared).input_fingerprint

    prepared.prepare("model", "first_image_sha256" => sha(prepared, 2), "second_image_sha256" => nil)
    prepared.save!

    expect(described_class.new(Imports::Context.new(prepared: prepared.reload, product: listing, client: nil, workspace: nil, ai_blocker: nil, now: Time.current,
                                                    random: SecureRandom, directory: nil)).fingerprint).to eq(fingerprint)
  end

  it "keeps the supplier's order where no photo fits as first, as a note and never a review reason" do
    framing.merge!(2 => { "framing" => "detail", "detail" => "prop" }, 3 => { "confidence" => "medium" }, 4 => { "framing" => "detail", "detail" => "foot_leg" })

    prepared = prepare(listing).prepared.reload

    expect(prepared).to have_attributes(first_image_sha256: nil, second_image_sha256: nil, state: "ready", review_reasons: [])
    expect(prepared.shop_images.map(&:position)).to eq([ 0, 1, 2, 3 ])
    expect(codes(prepared.notes)).to include("image_order_kept")
    expect(record(prepared).details).to include("ordered" => false)
  end

  it "keeps the supplier's order where the model refuses, and the product stays ready" do
    stub_openai_pipeline("image_framing" => openai_http(openai_refusal))

    prepared = prepare(listing).prepared.reload

    expect(prepared).to have_attributes(first_image_sha256: nil, second_image_sha256: nil, state: "ready")
    expect(prepared.notes).to include(include("code" => "image_order_kept", "detail" => "The model refused to describe the photos: the supplier's order stays."))
  end

  it "keeps the supplier's order where a photo is gone since its review, without failing the product" do
    prepared = prepare(listing).prepared
    gone = images(prepared).first.product_image_id
    Imports::Decisions.new(prepared, by: "owner@example.com").place_image(images(prepared).last, "first")
    # A new question: the answer to the old one would come from the cache, without a download.
    AiResult.delete_all

    prepare(prepared, workspaces: workspaces_with(failures: { gone => Http::NotFoundError.new("HTTP 404") }))

    expect(record(prepared)).to be_succeeded
    expect(prepared.reload).to have_attributes(state: "ready", second_image_sha256: nil, first_image_sha256: sha(prepared, 4))
    expect(prepared.notes).to include(include("code" => "image_order_kept", "detail" => "A photo is gone at the supplier or changed since its review: the supplier's order stays."))
  end

  it "ends the run where the image host refuses" do
    prepared = prepare(listing).prepared
    Imports::Decisions.new(prepared, by: "owner@example.com").place_image(images(prepared).last, "first")
    AiResult.delete_all
    refusing = workspaces_with(failures: ProductImage.pluck(:id).index_with { Http::BlockedError.new("cdn answered HTTP 403", status: 403) })

    result = prepare(prepared, workspaces: refusing)

    expect(result.supplier_refused).to be(true)
    expect(record(prepared)).to be_failed
    expect_ready_without_it(prepared)
  end

  it "fails on a provider error, and the product is ready without it" do
    stub_openai_pipeline("image_framing" => openai_http(openai_error(message: "The server had an error.", type: "server_error"), status: 500))

    prepared = prepare(listing).prepared

    expect(record(prepared)).to be_failed
    expect(record(prepared).error["class"]).to start_with("Ai::")
    expect(prepared.reload).to have_attributes(first_image_sha256: nil, second_image_sha256: nil)
    expect_ready_without_it(prepared)
    expect(prepared.shop_images.map(&:position)).to eq([ 0, 1, 2, 3 ])
  end

  it "waits where the budget ends at the image framing, and the product is ready without it" do
    allow_any_instance_of(Ai::Budget).to receive(:reserve!).and_wrap_original do |original, attributes, **options|
      raise Ai::BudgetExceededError.new("The daily budget is used up.", limit: :daily) if attributes.with_indifferent_access[:purpose] == "image_framing"

      original.call(attributes, **options)
    end

    result = prepare(listing)

    expect(result.ai_stop).to eq("ai_budget")
    expect(record(result.prepared)).to have_attributes(status: "blocked", blocked_reason: "ai_budget")
    expect(framing_requests).to eq(0)
    expect_ready_without_it(result.prepared)
  end

  it "waits for model work after a person placed an image of a product prepared before the step, and the product stays ready" do
    prepared = prepare(listing).prepared
    record(prepared).update!(input_fingerprint: described_class::BEFORE, result: { "details" => { "ordered" => false, "before" => true } })
    prepared.prepare("model", "first_image_sha256" => nil, "second_image_sha256" => nil)
    prepared.save!
    Imports::Decisions.new(prepared, by: "owner@example.com").place_image(images(prepared)[1], "first")

    prepare(prepared, model: false)

    expect(record(prepared)).to have_attributes(status: "blocked", blocked_reason: "ai_disabled")
    expect(prepared.reload.first_image_sha256).to eq(sha(prepared, 2))
    expect_ready_without_it(prepared)
  end

  it "waits for model work after a person left out a seventh photo, which the analysis is not shown, and the product stays ready" do
    many = supplier_listing(
      supplier: supplier, external_id: "8", source_url: "https://www.fanaticanimestore.com/messmer-8/", original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue",
      franchise: "Elden Ring", character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6", images: 8, variants: [ { full_price: BigDecimal("609.00") } ]
    )
    prepared = prepare(many).prepared
    expect(record(prepared)).to be_succeeded
    Imports::Decisions.new(prepared, by: "owner@example.com").decide_image(images(prepared)[6], "excluded")

    result = prepare(prepared, model: false)

    expect(result.ran).to eq(%w[image_order])
    expect(record(prepared)).to have_attributes(status: "blocked", blocked_reason: "ai_disabled")
    expect(step_states(prepared).except("image_order").values.uniq).to eq([ "succeeded" ])
    expect_ready_without_it(prepared)
  end

  it "hands back a place a person set whose file is gone, says so, and chooses it again" do
    prepared = prepare(listing).prepared
    Imports::Decisions.new(prepared, by: "owner@example.com").place_image(images(prepared)[3], "first")
    allow(EventLog).to receive(:info).and_call_original
    # The supplier removed the photo the person placed first.
    listing.images.find_by!(position: 3).destroy!

    prepare(prepared.reload)

    expect(record(prepared)).to be_succeeded
    expect(prepared.reload).to have_attributes(first_image_sha256: sha(prepared, 3), locked_fields: [])
    expect(prepared.origin_of("first_image_sha256")).to eq("model")
    expect(prepared.notes).to include(include("code" => "image_place_gone", "step" => "image_order",
                                              "detail" => "The image a person placed first is no longer among the approved images (its file was replaced or removed): the place is chosen again."))
    expect(prepared.notes.find { |note| note["code"] == "image_order_chosen" }&.dig("detail")).to start_with("First in the shop: #3 (the whole statue, centred).")
    expect(EventLog).to have_received(:info).with("import.image_place_freed", prepared_product: prepared.id, place: "first")
  end

  it "asks nothing with one approved image, and places nothing" do
    listing.images.drop(1).each(&:destroy!)

    prepared = prepare(listing.reload).prepared.reload

    expect(framing_requests).to eq(0)
    expect(prepared).to have_attributes(first_image_sha256: nil, second_image_sha256: nil, state: "ready")
    expect(record(prepared).details).to eq("ordered" => false, "photos" => 1)
  end

  it "asks nothing where no image is approved" do
    stub_openai_pipeline("content_review" => ->(body) { openai_review(review_numbers(body).index_with { [ "excluded", "exposed_genitals" ] }) })

    prepared = prepare(listing).prepared.reload

    expect(framing_requests).to eq(0)
    expect(prepared).to have_attributes(first_image_sha256: nil, second_image_sha256: nil)
    expect(codes(prepared.review_reasons)).to include("no_approved_image")
  end

  it "shows each file once, and an image that is not approved never" do
    stub_openai_pipeline(
      "content_review" => ->(body) { openai_review(review_numbers(body).index_with { |number| number == 2 ? [ "uncertain", "possible_minor" ] : "approved" }) },
      "image_framing" => ->(body) { openai_framing(body) }
    )
    files = { listing.images.fourth.id => "bytes of image #{listing.images.first.id}" }

    prepare(listing, workspaces: workspaces_with(files: files))

    expect(framing_numbers(openai_requests.find { |request| openai_schema(request) == "image_framing" })).to eq([ 1, 2 ])
  end

  it "keeps a place a person set and chooses the other for it" do
    prepared = prepare(listing).prepared
    Imports::Decisions.new(prepared, by: "owner@example.com").place_image(images(prepared)[1], "first")

    prepare(prepared)

    expect(prepared.reload).to have_attributes(first_image_sha256: sha(prepared, 2), second_image_sha256: sha(prepared, 3))
    expect(prepared.origin_of("first_image_sha256")).to eq("manual")
    expect(prepared.origin_of("second_image_sha256")).to eq("model")
    expect(prepared.notes).to include(include("code" => "image_order_chosen", "detail" => "First in the shop: #2 (set by a person). On hover: #3 (another photo of the statue)."))
  end

  it "asks nothing where a person set both places" do
    prepared = prepare(listing).prepared
    decisions = Imports::Decisions.new(prepared, by: "owner@example.com")
    decisions.place_image(images(prepared)[1], "first")
    decisions.place_image(images(prepared)[0], "second")
    requests = framing_requests

    prepare(prepared)

    expect(framing_requests).to eq(requests)
    expect(prepared.reload).to have_attributes(first_image_sha256: sha(prepared, 2), second_image_sha256: sha(prepared, 1))
    expect(record(prepared).details).to eq("ordered" => false, "set_by_person" => true)
  end

  it "asks nothing for a product the shop has, and leaves the places chosen before as they are" do
    prepared = prepare(listing).prepared.reload
    Imports::Decisions.new(prepared, by: "owner@example.com").link_shop_product("gid://shopify/Product/9001", title: "Messmer")
    requests = framing_requests

    result = prepare(prepared)

    expect(result.ran).to include("image_order")
    expect(framing_requests).to eq(requests)
    expect(prepared.reload).to have_attributes(first_image_sha256: sha(prepared, 3), second_image_sha256: sha(prepared, 4))
    expect(record(prepared).details).to eq("ordered" => false, "in_shop" => true)
  end

  it "waits for model work, and sends nothing while it is off; the product is ready without it" do
    prepared = prepare(listing).prepared
    Imports::Decisions.new(prepared, by: "owner@example.com").place_image(images(prepared)[1], "first")
    requests = openai_requests.size

    prepare(prepared, model: false)

    expect(openai_requests.size).to eq(requests)
    expect(record(prepared)).to have_attributes(status: "blocked", blocked_reason: "ai_disabled")
    expect_ready_without_it(prepared)
  end

  it "lets a record from before the step existed hold: not due, nothing asked, nothing changed" do
    prepared = prepare(listing).prepared
    record(prepared).update!(input_fingerprint: described_class::BEFORE, result: { "details" => { "ordered" => false, "before" => true } })
    prepared.prepare("model", "first_image_sha256" => nil, "second_image_sha256" => nil)
    prepared.save!
    requests = openai_requests.size

    expect(Imports::Pipeline.new(prepared.reload).due_step).to be_nil
    expect(prepare(prepared).ran).to be_empty
    expect(openai_requests.size).to eq(requests)
    expect(prepared.reload).to have_attributes(first_image_sha256: nil, state: "ready")
  end

  it "runs a record from before the step existed once a person ran the step" do
    prepared = prepare(listing).prepared
    record(prepared).update!(input_fingerprint: described_class::BEFORE)
    prepared.prepare("model", "first_image_sha256" => nil, "second_image_sha256" => nil)
    prepared.save!

    expect(prepare(prepared, force: %w[image_order]).ran).to eq(%w[image_order])
    expect(prepared.reload.first_image_sha256).to eq(sha(prepared, 3))
  end
end
