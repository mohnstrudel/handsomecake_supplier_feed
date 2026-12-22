require "rails_helper"

# The model tasks with the real image pipeline: downloads through the
# supplier's HTTP client, libvips, and the request as the provider receives it.
RSpec.describe "Model tasks with real image files" do
  let(:supplier) { create(:fnc_supplier) }
  let(:product) { create(:product, :published, supplier: supplier, original_title: "Messmer") }
  let(:client) { Ai::Client.new(provider: Ai::Providers::OpenAi.new(api_key: AiHelpers::TEST_API_KEY)) }
  let(:colours) { [ [ 200, 30, 30 ], [ 30, 60, 200 ], [ 30, 160, 60 ] ] }
  let!(:images) do
    colours.each_with_index.map do |colour, index|
      url = "https://cdn11.bigcommerce.com/s-5s1ah0hhi7/images/stencil/original/products/1/#{index}/photo.png?c=2"
      stub_request(:get, url).to_return(status: 200, body: ImageFixtures.png(900, 1_200, top: colour), headers: { "Content-Type" => "image/png" })
      create(:product_image, product: product, original_url: url, position: index)
    end
  end

  before do
    seed_ai_prices
    stub_fnc_robots
  end

  # The pictures of a request, decoded.
  def sent_pictures(body)
    openai_images(body).map do |part|
      header, data = part["image_url"].split(",", 2)
      expect(header).to eq("data:image/jpeg;base64")
      Images::Processor.vips::Image.new_from_buffer(Base64.strict_decode64(data), "")
    end
  end

  def near?(actual, expected) = actual.zip(expected).all? { |a, b| (a.round - b).abs <= 8 }

  it "sends the gallery as one numbered contact sheet and stores a verdict per file" do
    stub_openai_with { |body| openai_review(1 => "approved", 2 => [ "excluded", "exposed_genitals" ], 3 => "approved") }

    result = Images::Workspace.open(supplier) do |workspace|
      Ai::Tasks::ReviewGallery.new(client: client, workspace: workspace, model: "gpt-6-luna").call(product)
    end

    sheet = sent_pictures(openai_requests.sole).sole
    expect([ sheet.width, sheet.height ]).to eq([ 1_536, 512 ])
    colours.each_with_index { |colour, index| expect(near?(sheet.getpoint((index * 512) + 256, 256), colour)).to be(true) }
    expect(result.verdicts.map(&:status)).to eq(%w[approved excluded approved])
    expect(images.map { |image| image.reload.sha256 }).to all(match(/\A[0-9a-f]{64}\z/))
    expect(ImageReview.pluck(:sha256)).to match_array(images.map(&:sha256))
    images.each { |image| expect(a_request(:get, image.original_url)).to have_been_made.once }
  end

  it "shows the product analysis scaled copies of the approved images only" do
    stub_openai_with do |body|
      openai_schema(body) == "content_review" ? openai_review(1 => "approved", 2 => [ "excluded", "exposed_genitals" ], 3 => "approved") : openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS))
    end

    analysis = Images::Workspace.open(supplier) do |workspace|
      review = Ai::Tasks::ReviewGallery.new(client: client, workspace: workspace, model: "gpt-6-luna").call(product)
      Ai::Tasks::AnalyzeProduct.new(client: client, workspace: workspace, model: "gpt-6-luna").call(product, verdicts: review.verdicts, description: [])
    end

    pictures = sent_pictures(openai_requests.last)
    expect(pictures.map { |picture| [ picture.width, picture.height ] }).to eq([ [ 576, 768 ], [ 576, 768 ] ])
    expect(near?(pictures[0].getpoint(100, 100), colours[0])).to be(true)
    expect(near?(pictures[1].getpoint(100, 100), colours[2])).to be(true)
    expect(analysis.images).to eq([ images[0], images[2] ])
    # Each original was fetched once, for both steps together.
    images.each { |image| expect(a_request(:get, image.original_url)).to have_been_made.once }
  end

  it "leaves a file that is no image to a person and reviews the rest" do
    stub_request(:get, images[1].original_url).to_return(status: 200, body: "<svg xmlns='http://www.w3.org/2000/svg'/>", headers: { "Content-Type" => "image/png" })
    stub_openai_with { |body| openai_approve_all(body) }

    result = Images::Workspace.open(supplier) do |workspace|
      Ai::Tasks::ReviewGallery.new(client: client, workspace: workspace, model: "gpt-6-luna").call(product)
    end

    expect(result.verdicts.map(&:status)).to eq(%w[approved manual_review approved])
    expect(result.verdicts[1].reasons).to eq([ "unreadable_image" ])
    expect(sent_pictures(openai_requests.sole).sole.width).to eq(1_024)
  end

  it "estimates the tokens of a sheet from its real size" do
    stub_openai_with { |body| openai_approve_all(body) }

    Images::Workspace.open(supplier) do |workspace|
      Ai::Tasks::ReviewGallery.new(client: client, workspace: workspace, model: "gpt-6-luna").call(product)
    end

    # 1536 x 512: 48 x 16 patches x 1.2 = 922 image tokens, plus the text.
    price = AiModelPrice.find_by!(model: "gpt-6-luna")
    image_only = Ai::Cost.worst_case(price, input_tokens: 922, max_output_tokens: 4_000)
    expect(AiRequest.sole.reserved_cost).to be_between(image_only, image_only + BigDecimal("0.0005"))
  end
end
