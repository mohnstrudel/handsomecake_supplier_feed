require "rails_helper"

RSpec.describe Images::Workspace do
  let(:supplier) { create(:fnc_supplier) }
  let(:product) { create(:product, :published, supplier: supplier) }
  let(:url) { "https://cdn11.bigcommerce.com/s-5s1ah0hhi7/images/stencil/original/products/1/1/a.png?c=2" }
  let(:image) { create(:product_image, product: product, original_url: url) }
  let(:bytes) { ImageFixtures.png(8, 6) }
  # Stands in for the image library: records what it was asked to make.
  let(:processor) do
    Class.new do
      attr_reader :resized

      def info(_path) = Images::Processor::Info.new(format: :png, width: 8, height: 6)

      def resize(path, output:, max_side:)
        (@resized ||= []) << [ path, max_side ]
        File.binwrite(output, "resized")
        Images::Processor::Info.new(format: :jpeg, width: max_side, height: max_side / 2)
      end
    end.new
  end

  before do
    stub_fnc_robots
    stub_request(:get, url).to_return(status: 200, body: bytes, headers: { "Content-Type" => "image/png" })
  end

  def open_workspace(&block) = described_class.open(supplier, processor: processor, &block)

  it "downloads an image once and keeps its file for the whole block" do
    open_workspace do |workspace|
      entry = workspace.fetch(image)
      again = workspace.fetch(image)

      expect(again).to equal(entry)
      expect(File.binread(entry.path)).to eq(bytes)
      expect(entry).to have_attributes(image: image, sha256: Digest::SHA256.hexdigest(bytes), byte_size: bytes.bytesize)
      expect(workspace.downloads).to eq([ image.id ])
    end

    expect(a_request(:get, url)).to have_been_made.once
    expect(image.reload.sha256).to eq(Digest::SHA256.hexdigest(bytes))
  end

  # What the pictures of a product left in memory must not wait for the next products (#149).
  it "ends with a garbage collection where it fetched a file, also when it raises, and without one where it did not" do
    allow(GC).to receive(:start)

    open_workspace { |_workspace| nil }
    expect(GC).not_to have_received(:start)

    open_workspace { |workspace| workspace.fetch(image) }
    expect(GC).to have_received(:start).once

    expect { open_workspace { |workspace| workspace.fetch(image) && raise("analysis failed") } }.to raise_error("analysis failed")
    expect(GC).to have_received(:start).twice
  end

  it "removes every file when the block ends, also when it raises" do
    paths = []

    expect do
      open_workspace do |workspace|
        entry = workspace.fetch(image)
        paths << entry.path << workspace.rendition(entry, max_side: 768).path
        raise "analysis failed"
      end
    end.to raise_error("analysis failed")

    expect(paths.size).to eq(2)
    expect(paths.map { |path| File.exist?(path) }).to eq([ false, false ])
  end

  it "makes each rendition once" do
    open_workspace do |workspace|
      entry = workspace.fetch(image)
      small = workspace.rendition(entry, max_side: 768)
      large = workspace.rendition(entry, max_side: 1_536)

      expect(workspace.rendition(entry, max_side: 768)).to equal(small)
      expect(small).to have_attributes(width: 768, height: 384, sha256: entry.sha256, max_side: 768)
      expect(large.path).not_to eq(small.path)
      expect(processor.resized.map(&:last)).to eq([ 768, 1_536 ])
    end
  end

  it "passes on why a file cannot be fetched" do
    stub_request(:get, url).to_return(status: 200, body: "<html>not found</html>", headers: { "Content-Type" => "text/html" })

    open_workspace do |workspace|
      expect { workspace.fetch(image) }.to raise_error(Images::NotAnImageError)
      expect(workspace.downloads).to be_empty
    end
  end

  it "says whether a file is an image the application can read" do
    open_workspace do |workspace|
      entry = workspace.fetch(image)
      expect(workspace.readable!(entry)).to have_attributes(width: 8, height: 6)

      allow(processor).to receive(:info).and_raise(Images::UnsupportedFormatError, "not an image")
      other = create(:product_image, product: product, original_url: url.sub("a.png", "b.png"))
      stub_request(:get, other.original_url).to_return(status: 200, body: "plain text", headers: { "Content-Type" => "image/png" })
      expect { workspace.readable!(workspace.fetch(other)) }.to raise_error(Images::UnsupportedFormatError)
    end
  end
end
