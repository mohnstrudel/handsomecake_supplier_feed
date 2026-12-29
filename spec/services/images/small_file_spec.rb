require "rails_helper"

# One small picture behind an address, read once for its fingerprint (#165).
RSpec.describe Images::SmallFile do
  let(:supplier) { create(:fnc_supplier) }
  let(:card_url) { card_picture_url("a") }
  let(:shop_url) { shop_picture_url("a") }
  let(:of_supplier) { described_class.of_supplier(supplier) }
  let(:of_shop) { described_class.of_shop }

  before { stub_fnc_robots }

  it "gives the picture's fingerprint, hash and size, and keeps no file" do
    stub_picture(card_url, seed: 4)
    paths = []
    allow_any_instance_of(Images::Processor).to receive(:info).and_wrap_original { |original, path| (paths << path) && original.call(path) }

    found = of_supplier.read(card_url)

    file = Tempfile.create(binmode: true) { |own| own.write(picture_file(4)) && own.flush && Images::Processor.new.fingerprint(own.path) }
    expect(found).to have_attributes(fingerprint: file.to_s, sha256: Digest::SHA256.hexdigest(picture_file(4)), byte_size: picture_file(4).bytesize)
    expect(paths.map { |path| File.exist?(path) }.uniq).to eq([ false ])
  end

  it "sends each request once, whatever comes back" do
    stub_request(:get, shop_url).to_return(status: 503)
    expect { of_shop.read(shop_url) }.to raise_error(Http::StatusError)
    stub_request(:get, card_url).to_timeout
    expect { of_supplier.read(card_url) }.to raise_error(Http::RequestFailedError)

    expect(a_request(:get, shop_url)).to have_been_made.once
    expect(a_request(:get, card_url)).to have_been_made.once
  end

  it "says of a file that is gone, is no picture, is empty or is damaged which it is" do
    { { status: 404 } => Http::NotFoundError, { body: "<html>", headers: { "Content-Type" => "text/html" } } => Images::NotAnImageError, { body: "" } => Images::NotAnImageError,
      { body: "no picture at all, whatever the header says" } => Images::Error, { body: picture_file(1)[0, 400] } => Images::Error }.each do |answer, error|
      stub_picture(shop_url, **answer)
      expect { of_shop.read(shop_url) }.to raise_error(error), answer.keys.inspect
    end
  end

  it "gives a file to work with only where it was decoded whole, of whatever format" do
    Dir.mktmpdir do |dir|
      File.binwrite(File.join(dir, "a.png"), picture_file(1))
      Images::Processor.new.resize(File.join(dir, "a.png"), output: File.join(dir, "a.jpg"), max_side: 180)
      { "image/png" => File.binread(File.join(dir, "a.png")), "image/jpeg" => File.binread(File.join(dir, "a.jpg")) }.each do |type, file|
        stub_picture(shop_url, body: file, headers: { "Content-Type" => type })
        expect(of_shop.file(shop_url) { |path, _, bytes| [ File.size(path), bytes ] }).to eq([ file.bytesize ] * 2)
        # The header is good, the rest of the data is not there.
        stub_picture(shop_url, body: file.byteslice(0, file.bytesize * 2 / 3), headers: { "Content-Type" => type })
        expect { |block| of_shop.file(shop_url, &block) }.to raise_error(Images::ProcessingError)
      end
    end
  end

  it "stops at a file of too many bytes, and opens no picture of too many pixels" do
    stub_picture(shop_url, body: "\x89PNG".b + ("x" * described_class::MAX_BYTES))
    expect { of_shop.read(shop_url) }.to raise_error(Http::ResponseTooLargeError)

    stub_picture(shop_url, body: ImageFixtures.png(3_000, 2_001))
    expect_any_instance_of(Images::Processor).not_to receive(:fingerprint)
    expect { of_shop.read(shop_url) }.to raise_error(Images::TooLargeError)
  end

  it "knows its own hosts alone: no foreign address, and no redirect to one" do
    foreign = "https://pictures.example.com/a.jpg"
    expect { of_shop.read(foreign) }.to raise_error(Http::UnsafeUrlError)
    expect { of_shop.read(card_url) }.to raise_error(Http::UnsafeUrlError)
    expect { of_supplier.read(foreign) }.to raise_error(Http::UnsafeUrlError)
    expect { of_supplier.read("http://cdn11.bigcommerce.com/a.jpg") }.to raise_error(Http::UnsafeUrlError)

    [ [ shop_url, of_shop, Http::TooManyRedirectsError ], [ card_url, of_supplier, Http::UnsafeUrlError ] ].each do |url, files, error|
      stub_request(:get, url).to_return(status: 302, headers: { "Location" => foreign })
      expect { files.read(url) }.to raise_error(error)
    end
    expect(a_request(:get, foreign)).not_to have_been_made
  end

  it "takes a host of its own that has no address just now for one that did not answer" do
    allow(Http::UrlGuard).to receive(:default_resolver).and_return(->(_host) { [] })

    expect { of_shop.read(shop_url) }.to raise_error(an_instance_of(Http::RequestFailedError))
    expect { of_supplier.read(card_url) }.to raise_error(an_instance_of(Http::RequestFailedError))
  end

  it "raises a refusal as it is, and shows the shop's picture server no credential" do
    { 403 => Http::BlockedError, 429 => Http::RateLimitedError }.each do |status, error|
      stub_request(:get, card_url).to_return(status: status)
      expect { of_supplier.read(card_url) }.to raise_error(error)
      expect(described_class::REFUSALS).to include(error)
    end

    with_env(PictureHelpers::SHOP_ENV) do
      stub_picture(shop_url)
      of_shop.read(shop_url)
    end
    expect(a_request(:get, shop_url).with { |request| request.headers.none? { |name, value| "#{name} #{value}".match?(/token|authorization|shpat/i) } }).to have_been_made
  end

  it "waits between two requests: the supplier's asset interval, and a fifth of a second at the shop's picture server" do
    supplier.update!(configuration: supplier.configuration.merge("asset_request_interval_seconds" => 0.7))
    freeze_time
    [ [ card_url, of_supplier, 0.7 ], [ shop_url, of_shop, 0.2 ] ].each do |url, files, seconds|
      stub_picture(url)
      files.read(url)
      NetworkStubs.sleeps.clear
      files.read(url)
      expect(NetworkStubs.sleeps.sum).to be_within(0.01).of(seconds)
    end
  end

  it "collects what libvips holds on to every so many pictures, also where they cannot be read" do
    stub_const("#{described_class}::COLLECT_EVERY", 2)
    stub_picture(shop_url, body: "no picture")
    allow(GC).to receive(:start)
    files = of_shop
    3.times { expect { files.read(shop_url) }.to raise_error(Images::Error) }
    expect(GC).to have_received(:start).once
  end
end
