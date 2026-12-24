require "rails_helper"

# The image framing (docs/AI.md, "The image framing"): the model describes
# how each approved photo frames the statue, and code checks the answer.
RSpec.describe Ai::Tasks::DescribeFraming do
  let(:product) { create(:product, :published) }
  let(:client) { model_client }

  before { seed_ai_prices }

  # Verdicts in gallery order, each naming the file FakeWorkspace serves for it.
  def gallery(*statuses)
    statuses.each_with_index.map do |status, index|
      image = create(:product_image, product: product, position: index)
      Ai::Tasks::ReviewGallery::Verdict.new(
        image: image, sha256: Digest::SHA256.hexdigest("bytes of image #{image.id}"), status: status, reasons: [], note: nil, basis: nil, decided_by: nil, source: :stored
      )
    end
  end

  def entry(number, **fields)
    { "number" => number, "kind" => "statue", "framing" => "whole", "position" => "centre", "fill" => "large", "detail" => "none", "view" => "front",
      "closer_view_of" => nil, "confidence" => "high" }.merge(fields.stringify_keys)
  end

  def answer(*entries) = openai_http(openai_answer({ "photos" => entries }))

  def describe(verdicts, workspace: FakeWorkspace.new) = described_class.new(client: client, workspace: workspace).call(product, verdicts: verdicts)

  it "shows the approved photos only, each file once, numbered across the sheets, and nothing of the listing" do
    verdicts = gallery(*%w[approved excluded approved manual_review], *Array.new(9, "approved"))
    copy = verdicts[2].with(image: create(:product_image, product: product, position: 20))
    verdicts << copy
    stub_openai(answer(entry(1)))
    space = FakeWorkspace.new

    result = describe(verdicts, workspace: space)

    body = openai_requests.sole
    expect(openai_schema(body)).to eq("image_framing")
    expect(body.dig("text", "format", "strict")).to be(true)
    expect(openai_text(body)).to eq("11 photos of one statue on 2 contact sheets, in the order that follows.\nSheet 1: photos 1, 2, 3, 4, 5, 6, 7, 8, 9.\nSheet 2: photos 10, 11.")
    expect(openai_text(body)).not_to include(product.original_title)
    expect(openai_images(body).size).to eq(2)
    shown = verdicts.select(&:approved?).first(12).uniq(&:sha256)
    expect(space.sheets).to eq([ (1..9).to_a, [ 10, 11 ] ])
    expect(space.downloads).to eq(shown.map { |verdict| verdict.image.id })
    expect(result).to have_attributes(result: "answered", photos: 11, cached: false, model: "gpt-6-luna")
    expect(AiRequest.sole).to have_attributes(purpose: "image_framing", product: product, model: "gpt-6-luna", prompt_version: "1")
  end

  it "shows at most 27 photos" do
    verdicts = gallery(*Array.new(30, "approved"))
    stub_openai(answer(entry(1)))
    space = FakeWorkspace.new

    expect(describe(verdicts, workspace: space).photos).to eq(27)
    expect(space.sheets).to eq([ (1..9).to_a, (10..18).to_a, (19..27).to_a ])
  end

  it "asks a second time at no cost and without a download" do
    verdicts = gallery("approved", "approved")
    stub_openai(answer(entry(1), entry(2)))
    describe(verdicts)
    space = FakeWorkspace.new

    result = describe(verdicts, workspace: space)

    expect(result).to have_attributes(result: "answered", cached: true)
    expect(result.facts.keys).to eq(verdicts.map(&:sha256))
    expect(openai_requests.size).to eq(1)
    expect(space.downloads).to be_empty
    expect(space.sheets).to be_empty
  end

  it "keeps the facts of each photo, by its file" do
    verdicts = gallery("approved", "approved", "approved")
    stub_openai(answer(entry(1, kind: "graphic", framing: "none", position: "none", fill: "none", view: "none"), entry(2, fill: "medium"),
                       entry(3, framing: "detail", detail: "face_upper_body", closer_view_of: 2, confidence: "medium")))

    facts = describe(verdicts).facts

    expect(facts.fetch(verdicts[0].sha256)).to have_attributes(kind: "graphic")
    expect(facts.fetch(verdicts[1].sha256)).to have_attributes(kind: "statue", framing: "whole", fill: "medium", closer_view_of: nil)
    expect(facts.fetch(verdicts[2].sha256)).to have_attributes(framing: "detail", detail: "face_upper_body", closer_view_of: verdicts[1].sha256, confidence: "medium")
  end

  it "drops an entry for a number that was not shown, a second entry for a number, and an entry with an unknown value" do
    verdicts = gallery("approved", "approved", "approved")
    stub_openai(answer(entry(1, fill: "small"), entry(1, fill: "large"), entry(4), entry(0), entry(2, view: "top"), entry(3, number: "3")))

    facts = describe(verdicts).facts

    expect(facts.keys).to eq([ verdicts[0].sha256 ])
    expect(facts.fetch(verdicts[0].sha256).fill).to eq("small")
  end

  it "drops an entry that contradicts itself" do
    verdicts = gallery(*Array.new(5, "approved"))
    stub_openai(answer(
      entry(1, framing: "none"), entry(2, framing: "whole", detail: "prop"), entry(3, framing: "detail", detail: "none"),
      entry(4, framing: "detail", detail: "prop"), entry(5, framing: "most", detail: "none")
    ))

    expect(describe(verdicts).facts.keys).to eq([ verdicts[3].sha256, verdicts[4].sha256 ])
  end

  it "keeps closer_view_of only where it names another photo shown that is the whole statue or most of it" do
    verdicts = gallery(*Array.new(6, "approved"))
    stub_openai(answer(
      entry(1, kind: "graphic", framing: "none", position: "none", fill: "none", view: "none"), entry(2, framing: "most"),
      entry(3, framing: "detail", detail: "prop", closer_view_of: 3), entry(4, framing: "detail", detail: "prop", closer_view_of: 9),
      entry(5, framing: "detail", detail: "prop", closer_view_of: 1), entry(6, framing: "detail", detail: "prop", closer_view_of: 2)
    ))

    facts = describe(verdicts).facts

    expect(verdicts.map { |verdict| facts.fetch(verdict.sha256).closer_view_of }).to eq([ nil, nil, nil, nil, nil, verdicts[1].sha256 ])
  end

  it "does not let a closer view point at a photo whose entry was dropped" do
    verdicts = gallery("approved", "approved")
    stub_openai(answer(entry(1, framing: "whole", detail: "prop"), entry(2, framing: "detail", detail: "prop", closer_view_of: 1)))

    expect(describe(verdicts).facts.fetch(verdicts[1].sha256).closer_view_of).to be_nil
  end

  it "records a refusal, and an answer that was cut off, without facts" do
    verdicts = gallery("approved", "approved")
    stub_openai(openai_http(openai_refusal))

    expect(describe(verdicts)).to have_attributes(result: "refused", facts: {}, detail: "I can't help with that.")

    stub_openai(openai_http(openai_answer({ "photos" => [] }).merge("status" => "incomplete", "incomplete_details" => { "reason" => "max_output_tokens" })))
    expect(describe(gallery("approved", "approved"))).to have_attributes(result: "unusable", facts: {})
  end

  it "says a photo could not be had when a file is gone" do
    verdicts = gallery("approved", "approved")
    stub_openai(answer(entry(1)))

    gone = describe(verdicts, workspace: FakeWorkspace.new(failures: { verdicts[1].image.id => Http::NotFoundError.new("HTTP 404") }))

    expect(gone).to have_attributes(result: "unavailable", detail: "HTTP 404", facts: {})
    expect(openai_requests).to be_empty
  end

  # #120: another file than the review approved is no missing photo. Its
  # content review is due again, which the pipeline sees to.
  it "passes on that a file is no longer the one its review approved, and sends nothing" do
    verdicts = gallery("approved", "approved")
    stub_openai(answer(entry(1)))
    changed = FakeWorkspace.new(files: { verdicts[0].image.id => "other bytes" })

    expect { describe(verdicts, workspace: changed) }.to raise_error(Images::ChangedError) { |error| expect(error.image).to eq(verdicts[0].image) }
    expect(openai_requests).to be_empty
  end

  it "lets a refusal by the image host end the run" do
    verdicts = gallery("approved", "approved")
    stub_openai(answer(entry(1)))
    refusing = FakeWorkspace.new(failures: { verdicts[0].image.id => Http::BlockedError.new("cdn answered HTTP 403", status: 403) })

    expect { describe(verdicts, workspace: refusing) }.to raise_error(Http::BlockedError)
  end
end
