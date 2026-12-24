require "rails_helper"

RSpec.describe Images::Download do
  let(:supplier) { create(:fnc_supplier) }
  let(:product) { create(:product, :published, supplier: supplier) }
  let(:image_url) { "https://cdn11.bigcommerce.com/s-5s1ah0hhi7/images/stencil/original/products/21577/455643/a.jpg?c=2" }
  let(:image) { create(:product_image, product: product, original_url: image_url) }
  # Not valid UTF-8, as real image data is not.
  let(:bytes) { "\xFF\xD8\xFF\xE0\x00\x10JFIF\x00\xC3\x28\xFE".b * 50 }
  let(:sha256) { Digest::SHA256.hexdigest(bytes) }

  def stub_image(status: 200, body: bytes, content_type: "image/jpeg", headers: {})
    stub_request(:get, image_url).to_return(status: status, body: body, headers: { "Content-Type" => content_type }.merge(headers))
  end

  def download(**options, &block)
    described_class.new(supplier, **options).call(image, &block)
  end

  before { stub_fnc_robots }

  it "hands the block a file with exactly the bytes the CDN sent" do
    stub_image
    seen = nil

    download do |result|
      seen = { bytes: File.binread(result.path), extension: File.extname(result.path), result: result }
    end

    expect(seen[:bytes]).to eq(bytes)
    expect(seen[:extension]).to eq(".jpg")
    expect(seen[:result]).to have_attributes(image: image, sha256: sha256, byte_size: bytes.bytesize, content_type: "image/jpeg")
  end

  it "removes the file when the block ends, also when the block raises" do
    stub_image
    paths = []

    download { |result| paths << result.path }
    expect { download { |result| paths << result.path and raise "analysis failed" } }.to raise_error("analysis failed")

    expect(paths.size).to eq(2)
    expect(paths.map { |path| File.exist?(path) }).to eq([ false, false ])
  end

  it "records the SHA-256 on the image and keeps no binary" do
    stub_image

    freeze_time do
      download { |_result| nil }

      expect(image.reload).to have_attributes(sha256: sha256, sha256_at: Time.current)
    end
    expect(ProductImage.columns.map(&:type)).not_to include(:binary)
  end

  it "leaves the row as it is when told not to record, and still says the file's hash" do
    stub_image

    seen = nil
    download(record: false) { |result| seen = [ result.sha256, File.binread(result.path) ] }

    expect(seen).to eq([ sha256, bytes ])
    expect(image.reload).to have_attributes(sha256: nil, sha256_at: nil)
  end

  # #120: the supplier's CDN compresses a file again; the origin's hash stays.
  it "names the hash the origin states for the file, the same for its strong and its weak form, and keeps it off the supplier's row" do
    stated = { '"957f4a68fd580ac7"' => "957f4a68fd580ac7", 'W/"957f4a68fd580ac7"' => "957f4a68fd580ac7" }

    stated.each do |etag, hash|
      stub_image(headers: { "ETag" => etag, "CF-Polished" => "origSize=132478" })

      expect(download.origin_hash).to eq(hash)
    end
    expect(image.reload.attributes.values).not_to include("957f4a68fd580ac7")
  end

  it "names no origin hash where the response states none" do
    stub_image

    expect(download).to have_attributes(sha256: sha256, origin_hash: nil)
  end

  it "records the hash without a block and creates no file" do
    stub_image

    result = download

    expect(result).to have_attributes(sha256: sha256, path: nil)
    expect(image.reload.sha256).to eq(sha256)
  end

  it "asks the CDN without credentials, cookies or an application token" do
    stub_image

    download

    expect(a_request(:get, image_url).with { |request|
      request.headers.keys.map(&:downcase).none? { |name| %w[authorization cookie].include?(name) }
    }).to have_been_made.once
  end

  it "waits for the CDN's rate-limit slot like every other request" do
    stub_image

    freeze_time do
      download
      download
    end

    expect(NetworkStubs.sleeps).to eq([ 0.5 ])
  end

  it "refuses an answer that is not an image and records nothing" do
    stub_image(body: "<html>Not here</html>", content_type: "text/html")

    expect { download }.to raise_error(Images::NotAnImageError, /text\/html/)
    expect(image.reload.sha256).to be_nil
  end

  it "refuses an empty image" do
    stub_image(body: "")

    expect { download }.to raise_error(Images::NotAnImageError)
  end

  it "refuses a file larger than the limit" do
    stub_image

    expect { download(max_bytes: bytes.bytesize - 1) }.to raise_error(Http::ResponseTooLargeError)
    expect(image.reload.sha256).to be_nil
  end

  it "uses IMAGE_MAX_BYTES as the limit, 25 MB unless set" do
    expect(FeedSettings.image_max_bytes).to eq(25_000_000)
  end

  it "refuses a URL outside the supplier's allow-list" do
    image.update_columns(original_url: "https://images.elsewhere.example/a.jpg")

    expect { download }.to raise_error(Http::UnsafeUrlError)
    expect(a_request(:get, "https://images.elsewhere.example/a.jpg")).not_to have_been_made
  end

  it "reports a missing image as not found" do
    stub_image(status: 404, body: "")

    expect { download }.to raise_error(Http::NotFoundError)
  end
end
