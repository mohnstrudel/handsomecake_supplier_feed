require "rails_helper"

RSpec.describe Images::Processor do
  subject(:processor) { described_class.new }

  let(:dir) { Dir.mktmpdir("processor-spec-") }

  after { FileUtils.remove_entry(dir) }

  def file_with(bytes, name = "file-#{SecureRandom.hex(4)}")
    path = File.join(dir, name)
    File.binwrite(path, bytes)
    path
  end

  def png(width, height, **options) = file_with(ImageFixtures.png(width, height, **options))

  # [r, g, b] of one pixel of a written file.
  def pixel(path, x, y) = described_class.vips::Image.new_from_file(path).getpoint(x, y).map(&:round)

  def loaded(path) = described_class.vips::Image.new_from_file(path)

  describe "#format_of" do
    it "reads the format from the file's first bytes, whatever the file is called" do
      expect(processor.format_of(file_with("\xFF\xD8\xFF\xE0\x00\x10JFIF".b, "a.png"))).to eq(:jpeg)
      expect(processor.format_of(png(4, 4))).to eq(:png)
      expect(processor.format_of(file_with("GIF89a\x01\x00\x01\x00".b))).to eq(:gif)
      expect(processor.format_of(file_with("RIFF\x24\x00\x00\x00WEBPVP8 ".b))).to eq(:webp)
      expect(processor.format_of(file_with("\x00\x00\x00\x1Cftypavif\x00\x00\x00\x00".b))).to eq(:avif)
    end

    it "refuses everything else, so that no other decoder is ever reached" do
      [ "<svg xmlns='http://www.w3.org/2000/svg'/>", "%PDF-1.7", "push graphic-context\nviewbox 0 0 1 1", "%!PS-Adobe-3.0", "<html>", "" ].each do |content|
        path = file_with(content, "looks-like.jpg")

        expect { processor.format_of(path) }.to raise_error(Images::UnsupportedFormatError, /is not a JPEG, PNG, GIF, WebP or AVIF image/)
        expect { processor.info(path) }.to raise_error(Images::UnsupportedFormatError)
        expect { processor.load(path, box: 64) }.to raise_error(Images::UnsupportedFormatError)
      end
    end
  end

  describe "#info" do
    it "reads format and size" do
      expect(processor.info(png(120, 80))).to eq(described_class::Info.new(format: :png, width: 120, height: 80))
    end

    it "reports a file that only pretends to be an image" do
      broken = file_with("\xFF\xD8\xFF\xE0".b + ("not a jpeg at all " * 20), "broken.jpg")

      expect { processor.info(broken) }.to raise_error(Images::ProcessingError, /libvips could not process broken\.jpg/)
    end

    it "refuses an image with more pixels than it is willing to process" do
      stub_const("#{described_class}::MAX_PIXELS", 5_000)

      expect { processor.info(png(100, 100)) }.to raise_error(Images::ProcessingError, /100 x 100 pixels, more than the 5000/)
      expect { processor.resize(png(100, 100), output: File.join(dir, "out.jpg"), max_side: 50) }.to raise_error(Images::ProcessingError)
      expect(processor.info(png(50, 100))).to have_attributes(width: 50, height: 100)
    end
  end

  describe "#resize" do
    let(:output) { File.join(dir, "out.jpg") }

    it "writes a JPEG that fits into the box and keeps the proportions" do
      info = processor.resize(png(1_200, 800), output: output, max_side: 768)

      expect(info).to eq(described_class::Info.new(format: :jpeg, width: 768, height: 512))
      expect(processor.info(output)).to eq(info)
    end

    it "never enlarges" do
      expect(processor.resize(png(300, 200), output: output, max_side: 768)).to have_attributes(width: 300, height: 200)
    end

    it "keeps the picture's colours" do
      processor.resize(png(400, 400, top: [ 200, 30, 30 ], bottom: [ 20, 40, 160 ]), output: output, max_side: 200)

      expect(pixel(output, 100, 40).zip([ 200, 30, 30 ]).map { |a, b| (a - b).abs }.max).to be <= 6
      expect(pixel(output, 100, 160).zip([ 20, 40, 160 ]).map { |a, b| (a - b).abs }.max).to be <= 6
    end

    it "puts transparency on white" do
      processor.resize(png(200, 200, top: [ 0, 0, 0, 0 ], bottom: [ 20, 40, 160, 255 ]), output: output, max_side: 100)

      expect(loaded(output).bands).to eq(3)
      expect(pixel(output, 50, 20).min).to be >= 250
      expect(pixel(output, 50, 80).zip([ 20, 40, 160 ]).map { |a, b| (a - b).abs }.max).to be <= 6
    end

    it "turns greyscale and 16-bit images into ordinary 8-bit colour" do
      grey = processor.load(png(64, 64, top: [ 128 ]), box: 64)
      deep = processor.load(png(64, 64, top: [ 200, 30, 30 ], depth: 16), box: 64)

      expect([ grey, deep ]).to all(have_attributes(bands: 3, format: :uchar, interpretation: :srgb))
      expect(grey.getpoint(10, 10).map(&:round)).to eq([ 128, 128, 128 ])
      expect(deep.getpoint(10, 10).map(&:round)).to eq([ 200, 30, 30 ])
    end

    it "turns a rotated photo upright" do
      vips = described_class.vips
      sideways = File.join(dir, "sideways.jpg")
      # 90 x 30 pixels, tagged "rotate 90 degrees to view": 30 x 90 when upright.
      vips::Image.black(90, 30).copy(interpretation: :srgb).bandjoin([ vips::Image.black(90, 30), vips::Image.black(90, 30) ])
                 .mutate { |image| image.set_type!(GObject::GINT_TYPE, "orientation", 6) }.jpegsave(sideways)

      expect(processor.resize(sideways, output: output, max_side: 90)).to have_attributes(width: 30, height: 90)
    end
  end

  describe "#load" do
    it "scales a small picture up to the box when asked to" do
      expect(processor.load(png(100, 50), box: 400, enlarge: true)).to have_attributes(width: 400, height: 200)
      expect(processor.load(png(100, 50), box: 400)).to have_attributes(width: 100, height: 50)
    end
  end

  describe ".problem" do
    it "is nil where images can be processed" do
      expect(described_class.problem).to be_nil
    end

    it "names the reason where they cannot" do
      allow(described_class).to receive(:vips).and_raise(Images::ProcessingError, "libvips is not installed or cannot be loaded: Could not open library 'vips.42'")

      expect(described_class.problem).to start_with("libvips is not installed or cannot be loaded")
    end
  end

  it "has libvips refuse its loaders for riskier formats" do
    vips = described_class.vips
    svg = file_with("<svg xmlns='http://www.w3.org/2000/svg' width='10' height='10'/>", "drawing.svg")

    expect { vips::Image.new_from_file(svg).avg }.to raise_error(vips::Error)
  end
end
