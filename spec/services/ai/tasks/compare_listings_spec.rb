require "rails_helper"

RSpec.describe Ai::Tasks::CompareListings do
  let(:supplier) { create(:fnc_supplier) }
  let(:old_files) { %w[front back side top] }
  let(:new_files) { %w[shop-1 shop-2 shop-3 shop-4] }
  let(:old) { closed_preorder(supplier: supplier, files: old_files) }
  let(:fresh) { new_listing(supplier: supplier, files: new_files) }
  let(:client) { model_client }
  let(:comparison) { { "same_statue" => "yes", "likelihood" => 93, "differences" => [] } }

  before { seed_ai_prices }

  # The files the image host serves, as the content review hashed them.
  def workspace(**options)
    files = old.images.zip(old_files).to_h { |image, file| [ image.product_image_id, file ] }
              .merge(fresh.images.zip(new_files).to_h { |image, file| [ image.product_image_id, file ] })
    FakeWorkspace.new(files: files, **options)
  end

  def compare(workspace: self.workspace) = described_class.new(client: client, workspace: workspace).call(old.reload, fresh.reload)

  def listing_blocks(body) = openai_text(body).scan(%r{<listing>\n(.*?)\n</listing>}m).flatten

  it "shows the two titles and the first three approved photos of each listing, in gallery order" do
    stub_openai(openai_http(openai_answer(comparison)))
    old.images.second.update!(status: "manual_review", reviewed_status: "manual_review")
    fresh.images.first.update!(status: "excluded", reviewed_status: "excluded", reasons: [ "exposed_genitals" ])
    space = workspace

    result = compare(workspace: space)

    body = openai_requests.sole
    expect(openai_schema(body)).to eq("listing_comparison")
    expect(body.dig("text", "format", "strict")).to be(true)
    expect(body.dig("text", "format", "schema")).to include("additionalProperties" => false, "required" => %w[same_statue likelihood differences])
    expect(listing_blocks(body)).to eq([ "Title: #{old.supplier_product.original_title}", "Title: #{fresh.supplier_product.original_title}" ])
    expect(openai_text(body)).not_to match(/USD|300|deposit|release/i)
    expect(openai_images(body).size).to eq(6)
    shown = [ old.images[0], old.images[2], old.images[3], fresh.images[1], fresh.images[2], fresh.images[3] ].map(&:product_image_id)
    expect(space.downloads).to eq(shown)
    expect(result.to_h).to eq(
      "result" => "answered", "prompt_version" => "1", "model" => "gpt-6-luna", "photos" => { "old" => 3, "new" => 3 }, "cached" => false,
      "same_statue" => "yes", "likelihood" => 93, "differences" => []
    )
    expect(AiRequest.sole).to have_attributes(purpose: "listing_comparison", product: fresh.supplier_product, model: "gpt-6-luna")
  end

  it "asks a second time at no cost and without a download" do
    stub_openai(openai_http(openai_answer(comparison)))
    compare
    space = workspace

    result = compare(workspace: space)

    expect(result.cached).to be(true)
    expect(openai_requests.size).to eq(1)
    expect(space.downloads).to be_empty
  end

  it "keeps a likelihood within 0 to 100 only, and every difference" do
    differences = [ { "aspect" => "paint", "detail" => " Another  colour. " }, { "aspect" => "base", "detail" => "" } ]
    stub_openai(openai_http(openai_answer({ "same_statue" => "unsure", "likelihood" => 140, "differences" => differences })))

    expect(compare.to_h).to include(
      "same_statue" => "unsure", "likelihood" => nil,
      "differences" => [ { "aspect" => "paint", "detail" => "Another colour." }, { "aspect" => "base", "detail" => "" } ]
    )
  end

  it "records a refusal" do
    stub_openai(openai_http(openai_refusal))

    expect(compare.to_h).to include("result" => "refused", "refusal" => "I can't help with that.")
  end

  it "says a photo could not be had when a file of either listing is gone or changed, and sends nothing" do
    gone = old.images.first.product_image
    expect(compare(workspace: workspace(failures: { gone.id => Http::NotFoundError.new("HTTP 404") })).to_h)
      .to include("result" => "unavailable", "detail" => "HTTP 404")

    changed = fresh.images.first.product_image
    files = { changed.id => "another file" }
    space = FakeWorkspace.new(files: old.images.zip(old_files).to_h { |image, file| [ image.product_image_id, file ] }.merge(files))
    expect(compare(workspace: space).to_h).to include("result" => "unavailable", "detail" => /changed at the supplier/)
    expect(openai_requests).to be_empty
    expect(AiRequest.count).to eq(0)
  end

  it "lets a refusal by the image host through" do
    blocked = fresh.images.first.product_image

    expect { compare(workspace: workspace(failures: { blocked.id => Http::BlockedError.new("HTTP 403") })) }.to raise_error(Http::BlockedError)
  end

  it "asks nothing when a side has no approved photo" do
    fresh.images.each { |image| image.update!(status: "manual_review", reviewed_status: "manual_review") }

    expect(compare).to be_nil
    expect(openai_requests).to be_empty
  end
end
