require "rails_helper"

# When a picture was uploaded, read from its address (#114): a time where
# the address says one for the listing's own picture, else nothing.
RSpec.describe Suppliers::Fnc::PictureTime do
  let(:now) { Time.utc(2026, 12, 23, 12) }
  let(:base) { "https://cdn11.bigcommerce.com/s-x/images/stencil" }

  def time(url, external_id: "21632") = described_class.call(url, external_id: external_id, now: now)

  it "reads the upload from the forms the recorded pages have, the same in every rendition" do
    uploaded = Time.utc(2026, 12, 3, 12, 16, 39)

    %w[original 1280x1280 698x707 640w].each { |size| expect(time("#{base}/#{size}/products/21632/457211/6__90744.1796300199.png?c=2")).to eq(uploaded), size }
    expect(time("#{base}/320w/products/21632/457211/6__90744.1796300199.PNG")).to eq(uploaded)
    # A name with dots, sizes or a number of its own: the time is the last ten digits before the extension.
    expect(time("#{base}/320w/products/21632/1/a.1796000000.1280.1280__88042.1796300199.jpg?c=2")).to eq(uploaded)
    expect(time("#{base}/320w/products/21632/1/8591064140_n__89787.1796300199.jpg#top")).to eq(uploaded)
    expect(described_class.call("#{base}/320w/products/21632/1/a.1796300199.jpg", external_id: 21632, now: now)).to eq(uploaded)
  end

  it "reads every card and every gallery picture of the recorded pages" do
    entries = [ 1, 2 ].flat_map do |number|
      Suppliers::Fnc::CatalogParser.new(fnc_fixture("catalog_page_#{number}.html"), url: fnc_catalog_url(number), canonicalizer: ->(href) { href }).call.entries
    end
    times = entries.map { |entry| time(entry.thumbnail_url, external_id: entry.external_id) }

    expect(times.size).to eq(40)
    expect(times).to all(be_between(Time.utc(2026, 12, 1), Time.utc(2026, 12, 4)))
    # The supplier's IDs ascend, and so do the uploads of the recorded cards.
    expect(times).to eq(times.sort.reverse)
    FncHelpers::FNC_PRODUCTS.each do |name, product|
      images = parse_fnc_product(name).images
      expect(images.map { |image| time(image.original_url, external_id: product[:id]) }).to all(be_present), name
    end
  end

  it "gives nothing for a picture of another product, or of none, and without an ID" do
    expect(time("#{base}/original/products/21633/457211/a.1796300199.png")).to be_nil
    expect(time("#{base}/original/products/121632/457211/a.1796300199.png")).to be_nil
    expect(time("#{base}/original/image-manager/a.1796300199.png")).to be_nil
    [ nil, "" ].each { |id| expect(time("#{base}/original/products/21632/457211/a.1796300199.png", external_id: id)).to be_nil }
  end

  it "gives nothing for an address of another form" do
    [
      nil, "", "not an address", "#{base}/698x707/products/21632/1/a.jpg?c=2", "#{base}/original/products/21632/1/a.179630019.png",
      "#{base}/original/products/21632/1/a.17963001990.png", "#{base}/original/products/21632/1/a1796300199.png", "#{base}/original/products/21632/1/1796300199.png",
      "#{base}/original/products/21632/1/a.png?t=.1796300199.png", "#{base}/original/products/21632/a.1796300199.png", "#{base}/original/products/21632/1/a.1796300199",
      # The form of og:image, and its size alone: the time must stand at the end.
      "#{base}/original/products/21632/images/457211/a.1796300199.386.513.png", "#{base}/original/products/21632/457211/a.1796300199.386.513.png"
    ].each { |url| expect(time(url)).to be_nil, url.inspect }
  end

  it "gives nothing for a time that cannot be one: before 2009, or after the reading" do
    at = ->(moment) { time("#{base}/original/products/21632/1/a.#{moment.to_i}.png") }

    expect(at.call(Time.utc(2009, 1, 1))).to eq(Time.utc(2009, 1, 1))
    expect(at.call(Time.utc(2009, 1, 1) - 1.second)).to be_nil
    expect(at.call(now)).to eq(now)
    expect(at.call(now + 1.second)).to be_nil
  end

  it "is reached through the adapter; a supplier whose addresses say nothing has no date" do
    url = "#{base}/original/products/21632/1/a.1796300199.png"

    expect(Suppliers::Fnc::Adapter.picture_uploaded_at(url, external_id: "21632", now: now)).to eq(Time.utc(2026, 12, 3, 12, 16, 39))
    expect(Suppliers::BaseAdapter.picture_uploaded_at(url, external_id: "21632")).to be_nil
  end
end
