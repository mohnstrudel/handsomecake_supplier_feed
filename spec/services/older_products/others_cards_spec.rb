require "rails_helper"

# The hint beside a product every listing of which is known to be another
# product's (#165; OlderProducts::Classes#others_cards). It gives no class:
# the product stays "needs clarification". Every title here is made up.
RSpec.describe OlderProducts::Classes, "a hint that every listing is another product's" do
  let!(:supplier) { create(:fnc_supplier) }
  let(:now) { Time.utc(2026, 12, 29, 10) }
  let(:walk) { catalogue_walks(supplier).last }
  let(:mira) { older_product(1, title("Captain Mira")) }
  let(:tavi) { older_product(2, title("Captain Tavi")) }
  let(:products) { [ mira, tavi ] }
  let!(:card) { listing("【PRE-ORDER】Nimbus Studio 1:6 Captain Tavi", seed: 7) }

  around { |example| travel_to(now) { example.run } }

  before do
    shop_picture(1, 1, seed: 1)
    shop_picture(2, 1, seed: 7)
  end

  def title(name) = "Made-up Saga - #{name} | 1:6 Resin Statue | by Nimbus Studio"

  def listing(title, seed: nil, id: 100 + CatalogCard.count, **attributes)
    catalogue_card(title, id: id, walk: walk, thumbnail_url: card_picture_url(id), **attributes).tap { |row| card_picture(row, seed: seed) if seed }
  end

  def classes(**options) = described_class.new(products, catalogue: OlderProducts::Catalogue.new(supplier), **options)
  def hint(...) = classes(...).then { |found| found[mira.id].others_cards.transform_values { |other| other.id[/\d+\z/].to_i } }

  it "names the product each listing belongs to, and changes no class" do
    listing("【IN-STOCK】Nimbus Studio 1:6 Captain Vale", seed: 9)
    products << older_product(3, title("Captain Vale"))
    shop_picture(3, 1, seed: 9)

    expect(hint).to eq("100" => 2, "101" => 3)
    expect(classes[mira.id]).to have_attributes(klass: "not_clear", reason: "near_cards")
    expect(classes.ids_of_others_cards).to eq([ mira.id ])
    expect(classes.counts).to include("no_longer_listed" => 0)
  end

  it "is a part of what a save compares: the page showed it" do
    signature = classes[mira.id].signature
    card_picture(card, seed: 8, url: card_picture_url("new"))
    card.update!(thumbnail_url: card_picture_url("new"))
    expect(hint).to be_empty
    expect(classes[mira.id].signature).not_to eq(signature)
  end

  it "takes both listings of a pair, in stock and pre-order" do
    listing("【IN-STOCK】Nimbus Studio 1:6 Captain Tavi", seed: 7)
    expect(hint).to eq("100" => 2, "101" => 2)
  end

  describe "is not given where one thing is not known of one listing" do
    it "no other product fits it, or two do" do
      extra = listing("【PRE-ORDER】Nimbus Studio 1:6 Captain Vale", seed: 9)
      expect(hint).to be_empty
      extra.delete
      expect(hint).to eq("100" => 2)
      products << older_product(3, title("Captain Tavi"))
      expect(hint).to be_empty
    end

    it "it fits this product as well" do
      products[0] = older_product(1, "Made-up Saga - Captain Tavi | 1:6 Resin Statue | by Nimbus Studio")
      expect(classes[mira.id].reason).to eq("card_for_several")
      expect(hint).to be_empty
    end

    it "the other product's picture is not on it, or was only before" do
      CardPicture.delete_all
      expect(hint).to be_empty
      card_picture(card, seed: 8)
      expect(hint).to be_empty
      card_picture(card, seed: 7, url: card_picture_url("before"))
      expect(hint).to be_empty
      CardPicture.find_by(url: card.thumbnail_url).update!(fingerprint: print_of(7).to_s)
      expect(hint).to eq("100" => 2)
    end

    it "a third product shows its picture as well, or very many listings do" do
      products << older_product(3, title("Orrin"))
      expect(hint).to eq("100" => 2)
      third = shop_picture(3, 1, seed: 7)
      expect(hint).to be_empty
      third.destroy!
      4.times { |index| listing("【PRE-ORDER】Vale Art Studio 1:6 Stranger #{index}", seed: 7) }
      expect(hint).to be_empty
    end

    it "the other product is that listing by a person's word, left out, or not compared" do
      by_person = OlderProductDecision.new(shopify_product_id: tavi.id, kind: "card", supplier: supplier, card_external_id: "100", card_title: card.title, product_title: tavi.title, vendor: tavi.vendor, candidates: [ { "id" => "100", "title" => card.title } ], decided_by: "anna@example.com", created_at: now)
      expect(classes(decisions: { tavi.id => by_person })[tavi.id]).to have_attributes(klass: "still_listed", by: "person")
      expect(hint(decisions: { tavi.id => by_person })).to be_empty
      products[1] = older_product(2, title("Captain Tavi"), linked: true)
      expect(hint).to be_empty
    end

    it "the listing states several sizes, or may have been taken down" do
      card.update!(title: "【PRE-ORDER】Nimbus Studio 1:6 & 1:4 Captain Tavi")
      products[1] = older_product(2, "Made-up Saga - Captain Tavi | by Nimbus Studio")
      expect(classes[tavi.id].reason).to eq("one_card")
      expect(hint).to be_empty
      card.update!(title: "【PRE-ORDER】Nimbus Studio 1:6 Captain Tavi")
      expect(hint).to eq("100" => 2)
      card.update!(last_seen_at: 2.days.ago)
      expect(hint).to be_empty

      card.update!(last_seen_at: 1.hour.ago)
      pre_order = listing("【PRE-ORDER】Nimbus Studio 1:6 Captain Tavi", seed: 7)
      card.update!(title: "【IN-STOCK】Nimbus Studio 1:6 Captain Tavi")
      expect(hint).to eq("100" => 2, "101" => 2)
      pre_order.update!(last_seen_at: 2.days.ago)
      expect(classes[tavi.id]).to have_attributes(reason: "in_stock_first", pre_order: have_attributes(external_id: "101"))
      expect(hint).to be_empty
    end

    it "it leaves another doubt than the studio's spelling" do
      listing("【PRE-ORDER】Nimbus Studio 1:6 Captian", seed: 9)
      products << older_product(3, title("Captian"))
      shop_picture(3, 1, seed: 9)
      expect(classes[products.last.id].klass).to eq("still_listed")
      expect(classes.send(:doubts, mira).map(&:last)).to eq([ :name_alike ])
      expect(hint).to be_empty
    end
  end

  describe "is not given where one thing is not known of the product" do
    it "a picture of it was not read, says too little, or is gone, or it has none" do
      picture = shop_picture(1, 2)
      expect(hint).to be_empty
      [ 1, 2**64 - 1 ].each do |bits|
        picture.update!(fingerprint: Images::Fingerprint.new(version: "1", bits: bits, tone: Array.new(48, 200)).to_s, read_at: now)
        expect(hint).to be_empty
      end
      picture.update!(fingerprint: nil, failure: "Http::NotFoundError")
      expect(hint).to be_empty
      picture.update!(fingerprint: print_of(2).to_s, failure: nil)
      expect(hint).to eq("100" => 2)
      ShopPicture.where(shopify_product_id: mira.id).delete_all
      expect(hint).to be_empty
    end

    it "a listing shows a picture of it, also one that is not near, and also before" do
      stranger = listing("【PRE-ORDER】Vale Art Studio 1:6 Stranger", seed: 3)
      expect(hint).to eq("100" => 2)
      card_picture(stranger, seed: 1, url: card_picture_url("before"))
      expect(hint).to be_empty

      # Very many listings show it, so it gives no class and no reason.
      4.times { |index| listing("【PRE-ORDER】Vale Art Studio 1:6 Other #{index}", seed: 1) }
      expect(classes[mira.id]).to have_attributes(reason: "near_cards", common_picture?: false)
      expect(hint).to be_empty
    end

    it "without the listings it would not be called no longer listed: too new, or another vendor" do
      products[0] = older_product(1, title("Captain Mira"), first_read_at: 1.day.ago)
      expect(classes[mira.id].reason).to eq("near_cards")
      expect(hint).to be_empty
      products[0] = older_product(1, title("Captain Mira"), vendor: "Nowhere Studio")
      expect(classes[mira.id].reason).to eq("near_cards")
      expect(hint).to be_empty
    end

    it "a person decided about it before" do
      word = OlderProductDecision.new(shopify_product_id: mira.id, kind: "none", supplier: supplier, product_title: mira.title, vendor: mira.vendor, candidates: [], decided_by: "anna@example.com", created_at: now)
      expect(classes(decisions: { mira.id => word })[mira.id].reason).to eq("new_card")
      expect(hint(decisions: { mira.id => word })).to be_empty
    end
  end
end
