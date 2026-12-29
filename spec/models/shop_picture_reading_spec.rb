require "rails_helper"

# A reading of the shop's pictures: one at a time, each slice once (#165).
RSpec.describe ShopPictureReading do
  let(:now) { Time.utc(2026, 12, 28, 10) }

  around { |example| travel_to(now) { with_env(PictureHelpers::SHOP_ENV) { example.run } } }

  def request(**options) = described_class.request!(by: "owner@example.com", **options)
  def found(**products) = products.to_h { |name, pictures| [ "gid://shopify/Product/#{name.to_s.delete('p')}", pictures.map.with_index(1) { |media, position| Shopify::Pictures::Picture.new(media_id: "gid://shopify/MediaImage/#{media}", position: position, url: shop_picture_url(media)) } ] }

  it "is asked for one at a time, until the open one has not moved for a while: then that one is closed" do
    first = request
    expect(request).to be_nil
    first.claim!(0)
    expect(request(now: now + 14.minutes)).to be_nil

    first.alive!(now: now + 14.minutes)
    expect(request(now: now + 28.minutes)).to be_nil
    second = request(now: now + 30.minutes)

    expect(first.reload).to have_attributes(state: "failed", failure: described_class::BROKEN_OFF)
    expect(second).to be_reading
  end

  it "waits longer than a slice that was cut off takes to be made up for" do
    expect(described_class::WAIT).to be > ShopPicturesJob::RESUME_AFTER + ShopPicturesJob::SLICE
  end

  it "gives each slice to whoever takes it first, and to nobody once it was closed" do
    reading = request
    other = described_class.find(reading.id)

    expect([ reading.claim!(0), other.claim!(0), other.claim!(2), other.claim!(1) ]).to eq([ true, false, false, true ])
    expect(reading.reload).to have_attributes(slices: 2, started_at: now)
    reading.fail!("Why.")
    expect([ other.claim!(2), other.alive!, other.keep!(found(p1: [ 11 ])), other.complete! ]).to eq([ false, false, false, false ])
    expect(ShopPicture.count).to eq(0)
  end

  it "keeps the addresses all at once: what stays the same keeps its fingerprint, and what could not be read comes last" do
    reading = request
    reading.keep!(found(p1: [ 11, 12, 13 ], p2: [ 21 ]))
    { 11 => { fingerprint: print_of(1).to_s }, 12 => { failure: "Http::NotFoundError" }, 13 => { fingerprint: print_of(3).to_s.sub(/\A1:/, "0:") } }
      .each { |media, values| ShopPicture.find_by!(media_id: "gid://shopify/MediaImage/#{media}").update!(read_at: now, **values) }

    expect(reading.keep!(found(p2: [ 21, 22 ], p1: [ 14, 12, 11, 13 ]))).to be(true)

    expect(reading).to have_attributes(products_count: 2, pictures_count: 6, addresses_at: now)
    expect(ShopPicture.due.order(:id).pluck(:media_id).map { |id| id[/\d+/] }).to eq(%w[21 22 14 13 12])
    expect(ShopPicture.find_by!(media_id: "gid://shopify/MediaImage/11")).to have_attributes(position: 3, fingerprint: print_of(1).to_s, read_at: now)
  end

  it "keeps nothing of a set the database refuses" do
    reading = request
    reading.keep!(found(p1: [ 11 ]))
    expect { reading.keep!(found(p1: [ 12, 12 ])) }.to raise_error(ActiveRecord::RecordNotUnique)
    expect(ShopPicture.pluck(:media_id)).to eq(%w[gid://shopify/MediaImage/11])
  end
end
