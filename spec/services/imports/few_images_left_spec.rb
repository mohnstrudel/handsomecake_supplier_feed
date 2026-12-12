require "rails_helper"

# A product most of whose images the content review excluded waits for a
# person before it goes on (owner, 2026-12-11; #26, question 6; #57): the
# review excluded at least one of its images, and fewer than half of them,
# or only one, are approved. The person looks at the images and accepts
# that, or excludes the product.
RSpec.describe "A product the content review left few images of" do
  include ShopifyHelpers

  let(:supplier) { create(:fnc_supplier) }
  let(:attributes) do
    {
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6",
      release_date: Date.new(2027, 6, 30), release_date_precision: "day"
    }
  end
  let(:admin) { "owner@example.com" }
  let(:excluded) { [ "excluded", "exposed_genitals", "Uncovered." ] }
  let(:undecided) { [ "uncertain", "censored_genitals", "Hard to say." ] }
  let(:look) { "Look at the images, then accept the finding or exclude the product." }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  # verdicts: what the content review says of each image, in gallery order.
  def prepared_with(*verdicts)
    stub_openai_pipeline("content_review" => openai_review(verdicts.each.with_index(1).to_h { |verdict, number| [ number, verdict ] }))
    prepare(supplier_listing(**attributes, images: verdicts.size)).prepared
  end

  def decisions(prepared) = Imports::Decisions.new(prepared.reload, by: admin)
  def open_codes(prepared) = codes(prepared.reload.open_review_reasons)
  def few_left(prepared) = prepared.reload.review_reasons.find { |entry| entry["code"] == "few_images_left" }
  def blockers(prepared) = Shopify::ProductPlan.call(prepared.reload).blockers.map { |problem| [ problem.code, problem.detail ] }

  it "holds a product of 7 images, 5 excluded by the review and 2 approved; accepted, it goes on" do
    prepared = prepared_with(excluded, "approved", excluded, excluded, "approved", excluded, excluded)

    expect(prepared).to have_attributes(state: "review", eligibility: "manual_review")
    expect(prepared.open_review_reasons).to eq([
      { "code" => "few_images_left", "detail" => "The content review excluded 5 of 7 images; 2 are approved. #{look}", "step" => "image_review" }
    ])
    # Prepared all the same, from the two approved images: it only waits for a person.
    expect(step_states(prepared).values.uniq).to eq(%w[succeeded])
    expect(openai_images(openai_requests.find { |body| openai_schema(body) == "product_analysis" }).size).to eq(2)
    read_shop_references
    expect(blockers(prepared)).to include([ "not_ready", "The prepared product is in state \"review\": few_images_left." ])

    decisions(prepared).finish_review

    expect(prepared.reload).to have_attributes(state: "ready", eligibility: "eligible")
    expect(prepared.review_reasons.sole).to include("code" => "few_images_left", "acknowledged" => true, "acknowledged_by" => admin)
    expect(prepared.decisions.sole.details).to eq("accepted" => %w[few_images_left])
    expect(blockers(prepared).map(&:first)).not_to include("not_ready")
    prepare(prepared)
    expect(prepared.reload.state).to eq("ready")
  end

  it "does not hold a product of 4 images, 2 excluded by the review and 2 approved: half are approved" do
    prepared = prepared_with("approved", excluded, "approved", excluded)

    expect(prepared).to have_attributes(state: "ready", review_reasons: [])
    expect(codes(prepared.notes)).to eq(%w[images_excluded])
  end

  it "holds a product of 3 images, 2 excluded by the review and 1 approved" do
    prepared = prepared_with(excluded, "approved", excluded)

    expect(prepared.state).to eq("review")
    expect(open_codes(prepared)).to eq(%w[few_images_left])
    expect(few_left(prepared)["detail"]).to eq("The content review excluded 2 of 3 images; 1 is approved. #{look}")
  end

  it "holds a product of 2 images, 1 excluded by the review: half are approved, but only one is left" do
    prepared = prepared_with("approved", excluded)

    expect(prepared.state).to eq("review")
    expect(few_left(prepared)["detail"]).to eq("The content review excluded 1 of 2 images; 1 is approved. #{look}")
  end

  it "does not hold a product whose only image is approved" do
    prepared = prepared_with("approved")

    expect(prepared).to have_attributes(state: "ready", review_reasons: [])
  end

  it "does not hold a product of 6 images none of which the review excluded, after a person left out 4" do
    prepared = prepared_with(*Array.new(6, "approved"))

    prepared.images.first(4).each { |image| decisions(prepared).decide_image(image, "excluded") }

    expect(prepared.images.reload.map(&:status)).to eq(%w[excluded excluded excluded excluded approved approved])
    expect(prepared.reload).to have_attributes(state: "ready", review_reasons: [])
  end

  it "counts an image the review could not decide about as not approved, until a person approves it" do
    prepared = prepared_with(excluded, undecided, "approved", excluded)

    expect(prepared.images.map(&:status)).to eq(%w[excluded manual_review approved excluded])
    expect(open_codes(prepared)).to eq(%w[few_images_left images_need_review])
    expect(few_left(prepared)["detail"]).to eq("The content review excluded 2 of 4 images; 1 is approved. #{look}")

    decisions(prepared).decide_image(prepared.images.second, "approved")

    expect(prepared.reload).to have_attributes(state: "ready", review_reasons: [])
  end

  it "is not given where no image is approved: that is a reason of its own" do
    prepared = prepared_with(excluded, undecided, excluded)

    expect(codes(prepared.reload.open_review_reasons.select { |entry| entry["step"] == "image_review" })).to eq(%w[no_approved_image images_need_review])
  end

  it "counts an image a person left out as not approved, once the review excluded one" do
    prepared = prepared_with(excluded, *Array.new(5, "approved"))
    expect(prepared.state).to eq("ready")

    prepared.images.last(3).each { |image| decisions(prepared).decide_image(image, "excluded") }

    expect(prepared.reload.state).to eq("review")
    expect(few_left(prepared)["detail"]).to eq("The content review excluded 1 of 6 images; 2 are approved. #{look}")
  end

  describe "an acceptance" do
    it "holds while the numbers it was given on stay the same: a person who leaves out another image holds the product again" do
      prepared = prepared_with(excluded, "approved", excluded, excluded, "approved", excluded, excluded)
      decisions(prepared).finish_review
      image = prepared.images.second

      decisions(prepared).decide_image(image, "excluded")

      expect(prepared.reload.state).to eq("review")
      expect(prepared.open_review_reasons).to eq([
        { "code" => "few_images_left", "detail" => "The content review excluded 5 of 7 images; 1 is approved. #{look}", "step" => "image_review" }
      ])

      # Taken back, the numbers are those that were accepted.
      decisions(prepared).decide_image(image, nil)

      expect(prepared.reload.state).to eq("ready")
      expect(prepared.review_reasons.sole).to include("detail" => "The content review excluded 5 of 7 images; 2 are approved. #{look}", "acknowledged" => true)
    end

    it "is a person's: it is a doubt that can be accepted, not something missing" do
      expect(Imports::State::ACKNOWLEDGEABLE).to include("few_images_left")
      expect(Imports::State::ACKNOWLEDGEABLE).not_to include("no_approved_image", "images_need_review")
    end
  end
end
