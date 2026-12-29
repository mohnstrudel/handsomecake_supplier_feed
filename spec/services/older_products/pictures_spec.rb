require "rails_helper"

# What the stored fingerprints say about a product of the shop and a listing
# beside it (#165). They give no product a class.
RSpec.describe OlderProducts::Pictures do
  let(:supplier) { create(:fnc_supplier) }
  let(:walk) { catalogue_walks(supplier).last }
  let(:card) { catalogue_card("【PRE-ORDER】Nimbus Studio Tavi", id: 7, walk: walk, thumbnail_url: card_picture_url("now")) }
  let(:id) { "gid://shopify/Product/1" }

  def mark = described_class.new({ id => [ card ] }).mark(id, card)

  it "finds the same picture, and says which of the product's it is" do
    shop_picture(1, 1, seed: 1)
    shop_picture(1, 2, seed: 2)
    shop_picture(1, 3)
    card_picture(card, seed: 2)

    expect(mark).to have_attributes(kind: :same, found?: true)
    expect(mark.picture.position).to eq(2)
    expect(described_class.new({ id => [ card ] }).found?(id)).to be(true)
  end

  it "finds a picture the listing showed before, and names the one it shows now first" do
    shop_picture(1, 1, seed: 1)
    shop_picture(1, 2, seed: 2)
    card_picture(card, seed: 1, url: card_picture_url("before"))
    card_picture(card, seed: 9)
    expect(mark).to have_attributes(kind: :earlier, found?: true, picture: have_attributes(position: 1))

    CardPicture.find_by!(url: card.thumbnail_url).update!(fingerprint: print_of(2).to_s)
    expect(mark).to have_attributes(kind: :same, picture: have_attributes(position: 2))
  end

  it "says \"another picture\" only where every picture of both sides was read and can be compared" do
    shop_picture(1, 1, seed: 1)
    second = shop_picture(1, 2)
    expect(mark.kind).to eq(:not_read)
    theirs = card_picture(card, seed: 9)
    expect(mark.kind).to eq(:not_read)
    second.update!(read_at: Time.current, failure: "Http::NotFoundError")
    expect(mark.kind).to eq(:unreadable)
    second.update!(failure: nil, fingerprint: Images::Fingerprint.new(version: "1", bits: 1, tone: [ 0 ] * 48).to_s)
    expect(mark.kind).to eq(:unreadable)
    second.update!(fingerprint: print_of(2).to_s)
    expect(mark).to have_attributes(kind: :other, found?: false)
    theirs.update!(fingerprint: nil, failure: "Images::NotAnImageError")
    expect(mark.kind).to eq(:unreadable)
    theirs.update!(failure: nil, fingerprint: print_of(9).to_s.sub(/\A1:/, "0:"))
    expect(mark.kind).to eq(:unreadable)
  end

  it "says so where the product's pictures were not read, and where the listing has none" do
    card_picture(card, seed: 1)
    expect(mark.kind).to eq(:not_read)
    card.update!(thumbnail_url: nil)
    expect(mark).to have_attributes(kind: :none, found?: false)
  end

  it "says that the product has no picture in the shop only where the last reading of the addresses found it so" do
    card_picture(card, seed: 1)
    reading = ShopPictureReading.request!(by: "owner@example.com", domain: ShopifyHelpers::SHOP)
    reading.keep!({ "gid://shopify/Product/2" => [] })
    expect(mark.kind).to eq(:not_read)
    reading.complete!

    again = ShopPictureReading.request!(by: "owner@example.com", domain: ShopifyHelpers::SHOP)
    expect(mark.kind).to eq(:not_read)
    again.keep!({ id => [] })
    expect(mark).to have_attributes(kind: :no_own, found?: false)
    # A reading that is asked for and has no addresses yet changes nothing.
    again.complete!
    ShopPictureReading.request!(by: "owner@example.com", domain: ShopifyHelpers::SHOP)
    expect(mark.kind).to eq(:no_own)
  end

  it "takes no picture of another product or another listing, and no address that is not at the shop's picture server" do
    shop_picture(1, 1, seed: 1, url: "https://pictures.example.com/a.jpg")
    shop_picture(2, 1, seed: 5)
    other = catalogue_card("【PRE-ORDER】Nimbus Studio Mira", id: 8, walk: walk, thumbnail_url: card_picture_url("other"))
    card_picture(card, seed: 5)
    card_picture(other, seed: 1)

    expect(mark.kind).to eq(:other)
    expect(described_class.new({ id => [ card ] }).of(id)).to match([ have_attributes(position: 1, url: nil) ])
  end

  it "builds no client and queues no job, like everything beside it, and the titles and the variants are read without it" do
    Rails.root.glob("app/services/older_products/*.rb").each { |file| expect(file.read).not_to match(/Http::Client|SmallFile\.(of|new)|Shopify::Client|perform_later/), file.basename.to_s }
    # Whose class a picture is asked for is said in one place (Classes#by_picture); a listing's variants and a title are never read from one.
    %w[fit catalogue pairing].each { |name| expect(Rails.root.join("app/services/older_products/#{name}.rb").read).not_to match(/Pictures|ShopPicture|CardPicture|Fingerprint/), name }
  end
end
