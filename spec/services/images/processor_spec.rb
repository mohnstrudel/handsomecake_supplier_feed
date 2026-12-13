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

  # The pictures are the spec's own (ImageFixtures.blocks): the repository
  # has no photo (owner, 2026-12-13).
  describe "#fingerprint" do
    let(:vips) { described_class.vips }
    let(:picture) { file_with(ImageFixtures.blocks(900, 1200, seed: 7), "picture.png") }
    let(:fingerprint) { processor.fingerprint(picture) }

    # The picture saved again by libvips.
    def saved_again(name)
      path = File.join(dir, name)
      yield vips::Image.new_from_file(picture), path
      path
    end

    it "gives the same fingerprint for the same file, in its text form" do
      expect(processor.fingerprint(picture)).to eq(fingerprint)
      expect(fingerprint).to have_attributes(version: "1", tone: have_attributes(size: 48))
      expect(fingerprint.ones).to be_between(Images::Fingerprint::MIN_BITS, Images::Fingerprint::MAX_BITS)
      expect(Images::Fingerprint.parse(fingerprint.to_s)).to eq(fingerprint)
      expect(fingerprint.to_s).to match(/\A1:\h{16}:\h{96}\z/)
    end

    it "finds the picture saved again as a JPEG of lower quality, or at half and at double the size, alike" do
      copies = [
        saved_again("low.jpg") { |image, path| image.jpegsave(path, Q: 40) },
        saved_again("half.png") { |image, path| image.resize(0.5).pngsave(path) },
        saved_again("double.png") { |image, path| image.resize(2.0).pngsave(path) },
        saved_again("smaller.jpg") { |image, path| image.resize(0.37).jpegsave(path, Q: 70) }
      ]

      copies.each do |copy|
        again = processor.fingerprint(copy)

        expect(Digest::SHA256.file(copy).hexdigest).not_to eq(Digest::SHA256.file(picture).hexdigest)
        expect(again.alike?(fingerprint)).to be(true), "#{File.basename(copy)}: #{again.distance(fingerprint)} bits apart"
        expect(fingerprint.alike?(again)).to be(true)
      end
    end

    it "finds the picture saved again as WebP alike, where libvips writes WebP" do
      skip "this libvips writes no WebP" unless vips.respond_to?(:get_suffixes) && vips.get_suffixes.include?(".webp")

      copy = saved_again("again.webp") { |image, path| image.webpsave(path, Q: 50) }

      expect(processor.fingerprint(copy).alike?(fingerprint)).to be(true)
    end

    it "tells the same picture in other colours of about the same brightness apart, by its tone" do
      %i[blue green].each do |hue|
        recoloured = processor.fingerprint(file_with(ImageFixtures.blocks(900, 1200, seed: 7, hue: hue)))

        expect(recoloured.distance(fingerprint)).to be <= Images::Fingerprint::MAX_DISTANCE
        expect(recoloured.alike?(fingerprint)).to be(false)
      end
    end

    it "finds another picture not alike" do
      other = processor.fingerprint(file_with(ImageFixtures.blocks(900, 1200, seed: 8)))

      expect(other.distance(fingerprint)).to be > Images::Fingerprint::MAX_DISTANCE
      expect(other.alike?(fingerprint)).to be(false)
    end

    it "finds a flat picture alike to nothing, itself included" do
      flat = processor.fingerprint(png(400, 400, top: [ 120, 120, 120 ]))

      expect(flat.ones).to eq(0)
      expect(flat.alike?(processor.fingerprint(png(400, 400, top: [ 120, 120, 120 ])))).to be(false)
    end

    it "works on the picture upright and on white" do
      transparent = processor.fingerprint(png(300, 300, top: [ 0, 0, 0, 0 ]))

      expect(transparent.tone).to all(be >= 250)
    end

    it "reports a damaged file, and refuses what is not an image" do
      broken = file_with("\xFF\xD8\xFF\xE0".b + ("not a jpeg at all " * 20), "broken.jpg")

      expect { processor.fingerprint(broken) }.to raise_error(Images::ProcessingError, /libvips could not process broken\.jpg/)
      expect { processor.fingerprint(file_with("<svg xmlns='http://www.w3.org/2000/svg'/>")) }.to raise_error(Images::UnsupportedFormatError)
    end

    it "refuses an image with more pixels than it is willing to process" do
      stub_const("#{described_class}::MAX_PIXELS", 5_000)

      expect { processor.fingerprint(png(100, 100)) }.to raise_error(Images::ProcessingError, /more than the 5000/)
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
