require "rails_helper"

# A person sets the first or the second image of a new product in the shop
# (owner, 2026-12-15, #80; docs/IMPORT.md, "The image order"): a decision
# like any other, logged, under the product's lock, locking that place.
RSpec.describe Imports::Decisions, "image places" do
  let(:by) { "owner@example.com" }
  let(:listing) { create(:product, :published) }
  let(:prepared) { create(:prepared_product, supplier_product: listing) }
  let!(:images) do
    Array.new(4) { |index| create(:prepared_image, prepared_product: prepared, position: index, product_image: create(:product_image, product: listing, position: index)) }
  end
  let!(:step) { prepared.steps.create!(name: "image_order", status: "succeeded", input_fingerprint: "a" * 64) }

  def decisions = described_class.new(prepared.reload, by: by)
  def places = prepared.reload.slice("first_image_sha256", "second_image_sha256").values

  it "sets the place, locks it, logs it and makes the step due" do
    expect(decisions.place_image(images[2], "first")).to be(true)

    expect(places).to eq([ images[2].sha256, nil ])
    expect(prepared).to be_locked("first_image_sha256")
    expect(prepared.origin_of("first_image_sha256")).to eq("manual")
    expect(prepared.decisions.sole).to have_attributes(action: "place_image", decided_by: by)
    expect(prepared.decisions.sole.details).to eq("image" => images[2].product_image_id, "sha256" => images[2].sha256, "place" => "first")
    expect(step.reload.input_fingerprint).to be_nil
    expect(prepared.shop_images).to eq([ images[2], images[0], images[1], images[3] ])
  end

  it "is kept by the next run of the step, which leaves a locked place alone" do
    decisions.place_image(images[1], "second")

    prepared.reload.prepare("model", "first_image_sha256" => images[0].sha256, "second_image_sha256" => images[3].sha256)

    expect(prepared.second_image_sha256).to eq(images[1].sha256)
    expect(prepared.first_image_sha256).to eq(images[0].sha256)
  end

  it "changes nothing, and logs nothing, where the image holds that place by a person already" do
    decisions.place_image(images[2], "first")

    expect(decisions.place_image(images[2], "first")).to be(false)
    expect(prepared.decisions.count).to eq(1)
  end

  it "locks a place the model chose, when a person confirms it" do
    prepared.prepare("model", "first_image_sha256" => images[2].sha256)
    prepared.save!

    expect(decisions.place_image(images[2], "first")).to be(true)
    expect(prepared.reload).to be_locked("first_image_sha256")
  end

  it "frees the other place where it holds the same image: the newer word wins" do
    decisions.place_image(images[2], "first")

    decisions.place_image(images[2], "second")

    expect(places).to eq([ nil, images[2].sha256 ])
    expect(prepared).not_to be_locked("first_image_sha256")
    expect(prepared.decisions.order(:id).last.details).to include("freed" => "first")
  end

  it "is refused for an image that is not approved" do
    images[1].update!(status: "manual_review", reviewed_status: "manual_review")
    images[3].update!(status: "excluded", reviewed_status: "excluded", reasons: [ "exposed_genitals" ])

    [ images[1], images[3] ].each do |image|
      expect { decisions.place_image(image, "first") }.to raise_error(Imports::Error, "Only an approved image can get a place.")
    end
    expect(places).to eq([ nil, nil ])
    expect(prepared.decisions).to be_empty
  end

  it "is refused for an image a person left out" do
    decisions.decide_image(images[1], "excluded")

    expect { decisions.place_image(images[1].reload, "second") }.to raise_error(Imports::Error, "Only an approved image can get a place.")
  end

  it "is refused for a product the shop has" do
    prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7001", origin: "existing", basis: "manual", linked_by: by)

    expect { decisions.place_image(images[2], "first") }.to raise_error(Imports::Error, "The shop has this product already, so its images keep the order they have there.")
    expect(places).to eq([ nil, nil ])
  end

  it "is refused for an image of another product and for a place that is not one" do
    other = create(:prepared_image)

    expect { decisions.place_image(other, "first") }.to raise_error(ArgumentError)
    expect { decisions.place_image(images[0], "third") }.to raise_error(Imports::Error, "Unknown place.")
  end

  it "cannot be bypassed by a correction" do
    expect { decisions.correct("first_image_sha256" => images[3].sha256) }.to raise_error(Imports::Error, "Use the buttons at the image to choose its place.")
    expect(places).to eq([ nil, nil ])
  end

  it "is handed back by unlocking it, which makes the step due" do
    decisions.place_image(images[2], "first")
    step.update!(input_fingerprint: "b" * 64)

    decisions.unlock("first_image_sha256")

    expect(prepared.reload).not_to be_locked("first_image_sha256")
    expect(step.reload.input_fingerprint).to be_nil
  end

  describe "leaving out a placed image" do
    it "frees its place, also one a person set, and logs that" do
      decisions.place_image(images[2], "first")
      prepared.prepare("model", "second_image_sha256" => images[3].sha256)
      prepared.save!

      decisions.decide_image(images[3], "excluded")
      decisions.decide_image(images[2], "excluded")

      expect(places).to eq([ nil, nil ])
      expect(prepared).not_to be_locked("first_image_sha256")
      expect(prepared.decisions.where(action: "image_decision").order(:id).map { |entry| entry.details["freed"] }).to eq(%w[second first])
    end

    it "keeps the place where another copy of the file stays approved" do
      images[3].update!(sha256: images[2].sha256)
      decisions.place_image(images[2], "first")

      decisions.decide_image(images[2], "excluded")

      expect(places).to eq([ images[2].sha256, nil ])
      expect(prepared.shop_images.first).to eq(images[3])
    end

    it "does not bring the place back when the decision is taken back" do
      decisions.place_image(images[2], "first")
      decisions.decide_image(images[2], "excluded")

      decisions.decide_image(images[2].reload, nil)

      expect(places).to eq([ nil, nil ])
    end
  end
end
