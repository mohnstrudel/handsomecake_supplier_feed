require "rails_helper"

# Which listings show a picture of which product (#165): the database looks
# for the pairs, and Images::Fingerprint#alike? decides. Made-up fingerprints.
RSpec.describe OlderProducts::SamePictures do
  let(:supplier) { create(:fnc_supplier) }
  let(:random) { Random.new(42) }

  # print_of(seed) with so many bits changed, and its tones by so much.
  def near(seed, bits:, tone: 0)
    print = print_of(seed)
    changed = (0...64).to_a.sample(bits, random: random).sum { |bit| 1 << bit }
    Images::Fingerprint.new(version: "1", bits: print.bits ^ changed, tone: print.tone.map { |value| value > 127 ? value - tone : value + tone })
  end

  def listing(id, print, url: "#{id}") = CardPicture.create!(supplier: supplier, external_id: id.to_s, url: card_picture_url(url), fingerprint: print.to_s, read_at: Time.current)
  def picture(product, place, print) = shop_picture(product, place, seed: 1).update!(fingerprint: print.to_s)
  def gid(number) = "gid://shopify/Product/#{number}"
  def pictures(shown: ->(_) { true }) = described_class.new(supplier, shown: shown)

  it "finds exactly what Images::Fingerprint#alike? says of every pair, wherever the bits differ" do
    shop = Array.new(60) { |index| near(index % 12, bits: index % 7, tone: index % 3 * 9) }
    cards = Array.new(60) { |index| near(index % 15, bits: index % 6) }
    shop.each.with_index(1) { |print, number| picture(number, 1, print) }
    cards.each.with_index(1) { |print, number| listing(number, print) }

    expected = (1..60).to_h { |number| [ number, (1..60).select { |id| shop[number - 1].alike?(cards[id - 1]) }.map(&:to_s).sort ] }
    found = pictures
    expect(expected.values.flatten.size).to be > 40
    expect((1..60).to_h { |number| [ number, found.cards(gid(number)).keys.sort ] }).to eq(expected)
    of_cards = (1..60).to_h { |id| [ id, (1..60).select { |number| shop[number - 1].alike?(cards[id - 1]) }.map { |number| gid(number) }.sort ] }
    expect((1..60).to_h { |id| [ id, found.products(id.to_s, but: nil).sort ] }).to eq(of_cards)
    # Asked of a listing that shows a product's picture.
    asked = of_cards.reject { |_, products| products.empty? }.keys
    expect(asked.to_h { |id| [ id, found.like(id.to_s).sort ] })
      .to eq(asked.to_h { |id| [ id, (1..60).select { |other| other != id && cards[id - 1].alike?(cards[other - 1]) }.map(&:to_s).sort ] })
  end

  it "counts a listing by every picture it showed, and one the catalogue no longer shows not at all" do
    picture(1, 1, print_of(7))
    listing(1, print_of(8))
    listing(1, print_of(7), url: "before")
    listing(2, print_of(8))
    listing(3, print_of(7))
    found = pictures(shown: ->(id) { id != "3" })
    expect(found.cards(gid(1))).to eq("1" => true)
    # The other listing shows the first one's picture of now, which is none of the shop's.
    expect(found.like("1")).to eq(%w[2])
  end

  it "leaves out a fingerprint of an earlier version, and one that says too little" do
    flat = Images::Fingerprint.new(version: "1", bits: 1, tone: [ 200 ] * 48)
    picture(1, 1, flat)
    listing(1, flat)
    picture(2, 1, print_of(7))
    listing(2, print_of(7)).update!(fingerprint: print_of(7).to_s.sub("1:", "0:"))
    expect([ 1, 2 ].map { |number| pictures.cards(gid(number)) }).to eq([ {}, {} ])
  end

  it "says that a picture many listings or several products show says nothing" do
    (1..5).each { |id| listing(id, print_of(7)) }
    picture(1, 1, print_of(7))
    expect(pictures.cards(gid(1))).to eq(%w[1 2 3 4 5].index_with(false))
    CardPicture.last.destroy!
    expect(pictures.telling(gid(1))).to eq(%w[1 2 3 4])
    picture(2, 1, print_of(7))
    expect(pictures.telling(gid(1)).size).to eq(4)
    picture(3, 1, print_of(7))
    expect(pictures.telling(gid(1))).to eq([])
  end

  it "asks a fixed number of questions, however many pictures there are" do
    count = lambda do
      asked = 0
      counter = ->(*, payload) { asked += 1 unless payload[:name].to_s.match?(/SCHEMA|TRANSACTION/) || payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        pictures.then { |found| ShopPicture.distinct.pluck(:shopify_product_id).each { |id| [ found.cards(id).keys.each { |card| found.like(card) }, found.product_read?(id) ] } }
      end
      asked
    end
    picture(1, 1, print_of(1))
    listing(1, print_of(1))
    before = count.call
    (2..12).each { |number| [ picture(number, 1, print_of(number)), listing(number, print_of(number)) ] }
    expect(count.call).to eq(before)
  end

  it "says the same of a picture of the shop in the database as one by one (ShopPicture.read?)" do
    [ { seed: 1 }, {}, *[ "Interrupted", "Http::RequestFailedError", "Http::BlockedError", "Http::NotFoundError", "Images::NotAnImageError" ].map { |failure| { failure: failure } } ].each.with_index(1) { |values, number| shop_picture(number, 1, **values) }
    ShopPicture.create!(shopify_product_id: gid(99), media_id: "gid://shopify/MediaImage/99", position: 1, url: shop_picture_url(99), fingerprint: print_of(1).to_s.sub("1:", "0:"), read_at: Time.current)
    rows = ShopPicture.order(:id).to_a
    expect(ShopPicture.unread.order(:id).to_a).to eq(rows.reject { |row| ShopPicture.read?(row.fingerprint, row.failure) })
    expect(rows.map { |row| pictures.product_read?(row.shopify_product_id) }).to eq([ true, false, false, false, false, true, true, false ])
    expect([ pictures.product_read?(gid(50)), pictures.product_unread?(gid(50)) ]).to eq([ false, false ])
  end
end
