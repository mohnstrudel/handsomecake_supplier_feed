require "rails_helper"

# What the pictures make of an older product's class after its titles (#165;
# OlderProducts::Classes#by_picture, OlderProducts::SamePictures): a picture
# tells the figure, never its version or size, and in doubt a person
# decides. Every title here is made up, and so is every fingerprint.
RSpec.describe OlderProducts::Classes, "by the picture" do
  let!(:supplier) { create(:fnc_supplier) }
  let(:now) { Time.utc(2026, 12, 29, 10) }
  let(:walk) { catalogue_walks(supplier).last }

  around { |example| travel_to(now) { example.run } }
  before { walk }

  def title(name, parts = "1:6 Resin Statue") = "Made-up Saga - #{name} | #{parts} | by Nimbus Studio"
  def product(number = 1, name = "Mira", vendor: "Nimbus Studio", **options) = older_product(number, name.include?("|") ? name : title(name), vendor: vendor, **options)

  # A card with this title, whose picture (seed) was read; without a seed it was not read yet, and with :none it has none.
  def card(title, seed: nil, button: "add_to_cart", **attributes)
    id = 100 + CatalogCard.count
    catalogue_card(title, id: id, walk: walk, button: button, thumbnail_url: (card_picture_url(id) unless seed == :none), **attributes).tap { |row| card_picture(row, seed: seed) if seed.is_a?(Integer) }
  end

  def own(*seeds, product: 1) = seeds.each.with_index(1) { |seed, place| shop_picture(product, place, seed: seed) }
  def classes(*products, **options) = described_class.new(products, catalogue: OlderProducts::Catalogue.new(supplier), **options)
  def verdict(*products, **options) = classes(*(products.presence || [ product ]), **options)[(products.first || product).id]
  def answer(...) = verdict(...).then { |found| [ found.klass, found.reason, found.card&.external_id ].compact }

  describe "still listed (same_picture)" do
    it "takes the one listing that shows a picture of the product, where its title says more than the shop's" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 7)
      card("【PRE-ORDER】Nimbus Studio 1:6 Winter Mira", seed: 8)
      expect(answer).to eq(%w[not_clear near_cards])

      own(1, 2, 7)
      expect(answer).to eq(%w[still_listed same_picture 100])
      expect(verdict).to have_attributes(by: "code", by_picture?: true, by_code?: true, pre_order: nil)
    end

    it "takes the listing that says less, of the same figure" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Mira", seed: 7)
      own(7)
      expect(answer(product(1, "Mira Vale"))).to eq(%w[still_listed same_picture 100])
    end

    it "takes the one of several listings that fit the title" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Mira", seed: 8)
      card("【PRE-ORDER】Nimbus Studio Mira", seed: 7)
      expect(answer).to eq(%w[not_clear several_cards])
      own(7)
      expect(answer).to eq(%w[still_listed same_picture 101])
    end

    it "takes the listing that fits, sold out, where the picture says that it is not the other version" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Mira", seed: 7, button: "out_of_stock")
      card("【PRE-ORDER】Nimbus Studio 1:6 Mira A version", seed: 8)
      expect(answer).to eq(%w[not_clear near_cards])
      own(7)
      expect(answer).to eq(%w[still_listed same_picture 100])
    end

    it "takes a listing of a studio written almost the same" do
      card("【PRE-ORDER】Nimbvs Studio 1:6 Mira", seed: 7)
      own(7)
      expect(answer).to eq(%w[still_listed same_picture 100])
    end

    it "counts a picture the listing showed before" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 8).then { |row| card_picture(row, seed: 7, url: card_picture_url("before")) }
      own(7)
      expect(answer).to eq(%w[still_listed same_picture 100])
    end
  end

  describe "in stock before pre-order" do
    it "takes the in-stock listing of the same words where the pre-order shows the picture" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 7)
      card("【IN-STOCK】Nimbus Studio 1:6 Harbour Mira with LED", seed: 9, button: "out_of_stock")
      own(7)
      expect(answer).to eq(%w[still_listed same_picture 101])
      expect(verdict.pre_order.external_id).to eq("100")
      expect(verdict.shown_cards.map(&:external_id)).to eq(%w[101 100])
    end

    it "takes the in-stock listing where both show the picture" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 7)
      card("【IN-STOCK】Nimbus Studio 1:6 Harbour Mira", seed: 7)
      own(7)
      expect(answer).to eq(%w[still_listed same_picture 101])
      expect(verdict.pre_order.external_id).to eq("100")
    end

    it "names the pre-order where the in-stock listing alone shows the picture" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 8)
      card("【IN-STOCK】Nimbus Studio 1:6 Harbour Mira", seed: 7)
      own(7)
      expect(verdict).to have_attributes(reason: "same_picture", card: have_attributes(external_id: "101"), pre_order: have_attributes(external_id: "100"))
    end

    it "leaves it to a person where two in-stock listings say the same, or where the card's tag does not say which it is" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 7)
      2.times { |index| card("【IN-STOCK】Nimbus Studio 1:6 Harbour Mira", seed: 8 + index) }
      own(7)
      expect(answer).to eq(%w[not_clear near_cards])

      CatalogCard.find_by(external_id: "102").update!(last_seen_at: 60.days.ago)
      CatalogCard.find_by(external_id: "100").update!(title: "【Early Bird】Nimbus Studio 1:6 Harbour Mira")
      expect(answer).to eq(%w[not_clear near_cards])
    end

    it "leaves it to a person where an in-stock listing fits the title and the picture is on a pre-order" do
      card("【PRE-ORDER】Nimbus Studio Mira", seed: 7)
      card("【IN-STOCK】Nimbus Studio 1:6 Mira", seed: 8)
      own(7)
      expect(answer).to eq(%w[not_clear several_cards])
    end

    it "leaves it to a person where the card is sold out and an in-stock listing that says more can be bought" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 7, button: "out_of_stock")
      other = card("【IN-STOCK】Nimbus Studio 1:6 Winter Mira", seed: 8)
      own(7)
      expect(answer).to eq(%w[not_clear near_cards])
      other.update!(button: "out_of_stock")
      expect(answer).to eq(%w[still_listed same_picture 100])
      other.update!(button: "add_to_cart")
      CatalogCard.find_by(external_id: "100").update!(button: "add_to_cart")
      expect(answer).to eq(%w[still_listed same_picture 100])
    end
  end

  describe "a card that can no longer be bought beside a pre-order that can" do
    it "counts, whatever the pre-order says beyond the name, and the pre-order stands beside it on the page" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 7, button: "out_of_stock")
      other = card("【PRE-ORDER】Nimbus Studio 1:6 Winter Mira", seed: 8)
      card("【PRE-ORDER】Nimbus Studio 1:6 Spring Mira", seed: 9, button: "out_of_stock")
      own(7)
      expect(answer).to eq(%w[still_listed same_picture 100])
      expect([ verdict.on_sale_beside, verdict.shown_cards, verdict.beside ].map { |cards| cards.map(&:external_id) }).to eq([ %w[101], %w[100 101], %w[102] ])

      other.update!(title: "【PRE-ORDER】Nimbus Studio 1:6 Tavi")
      expect(verdict.on_sale_beside).to eq([])
      other.update!(title: "【PRE-ORDER】Nimbus Studio 1:6 Winter Mira")
      CatalogCard.find_by(external_id: "100").update!(button: "add_to_cart")
      expect([ verdict.on_sale_beside, verdict.beside ].map { |cards| cards.map(&:external_id) }).to eq([ [], %w[102 101] ])
    end

    it "is no matter of a listing the title found" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Mira", button: "out_of_stock")
      card("【PRE-ORDER】Nimbus Studio 1:6 Winter Mira")
      expect([ verdict.reason, verdict.on_sale_beside ]).to eq([ "near_cards", [] ])
    end
  end

  describe "needs clarification" do
    # [ what, the shop's name and parts, the card with the picture ]
    [
      [ "an edition on the card", "Mira", "Nimbus Studio 1:6 Mira EX version" ],
      [ "a number in the shop's title", "Mira 2.0", "Nimbus Studio 1:6 Mira" ],
      [ "a bust", "Mira", "Nimbus Studio 1:6 Mira Bust" ],
      [ "another scale", "Mira", "Nimbus Studio 1:4 Harbour Mira" ],
      [ "another material", "Mira", "Nimbus Studio 1:6 Mira PVC" ],
      [ "a second figure", "Mira", "Nimbus Studio 1:6 Mira & Tavi" ],
      [ "a second figure by an x", "Mira", "Nimbus Studio 1:6 Mira x Tavi" ],
      [ "a trade word", "Mira", "Nimbus Studio 1:6 Mira cast off" ],
      [ "a word in another script", "Mira", "Nimbus Studio 1:6 Harbour Mira 豪华版" ]
    ].each do |what, name, shown|
      it "picture_version: #{what}" do
        card("【PRE-ORDER】#{shown}", seed: 7)
        own(7)
        expect(answer(product(1, name))).to eq(%w[not_clear picture_version])
        expect(verdict(product(1, name)).speaks).to be_any
      end
    end

    it "picture_name: the listing names another figure and shares one word of the name, as a group's photo does" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Captain Tavi", seed: 7)
      own(7)
      captain = product(1, "Captain Mira")
      expect(answer(captain)).to eq(%w[not_clear picture_name])
      expect(verdict(captain).candidates.map(&:external_id)).to eq(%w[100])
      expect(answer(product(1, "Captain Tavi Orn"))).to eq(%w[still_listed same_picture 100])
    end

    it "picture_name: the franchise may be a figure's name" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Tavi Vale", seed: 7)
      own(7)
      mira = product(1, "Tavi - Mira Vale | 1:6 Resin Statue | by Nimbus Studio")
      expect(answer(mira, product(2, "Tavi - Tavi Orn | 1:6 Resin Statue | by Nimbus Studio"))).to eq(%w[not_clear picture_name])
    end

    it "picture_version: another listing says the same with another size that may be the product's" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 7)
      card("【PRE-ORDER】Nimbus Studio 1:4 Harbour Mira", seed: 8)
      own(7)
      no_scale = product(1, title("Mira", "Resin Statue"))
      expect(answer(no_scale)).to eq(%w[not_clear picture_version])
      expect(verdict(no_scale)).to have_attributes(speaks: nil, size: have_attributes(external_id: "101"))
      expect(answer).to eq(%w[still_listed same_picture 100])
    end

    it "picture_version: the in-stock listing says less than the pre-order that shows the picture" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Mira EX", seed: 7)
      card("【IN-STOCK】Nimbus Studio 1:6 Mira EX", seed: 8)
      own(7)
      expect(answer).to eq(%w[not_clear picture_version])
    end

    it "picture_several: two listings that are no pair show its pictures, or one of them a picture of the other" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 7)
      other = card("【PRE-ORDER】Nimbus Studio 1:6 Winter Mira", seed: 8)
      own(7, 8)
      expect(answer).to eq(%w[not_clear picture_several])

      ShopPicture.find_by(position: 2).update!(fingerprint: print_of(9).to_s)
      expect(answer).to eq(%w[still_listed same_picture 100])
      # The other listing shows, beside its own, the picture of the first.
      card_picture(other, seed: 7, url: card_picture_url("before"))
      expect(answer).to eq(%w[not_clear picture_several])
    end

    it "picture_several: a listing that shows the same picture as the one found, though not quite as the shop's is" do
      shop, near, far = [ 0, 3, 7 ].map { |bits| Images::Fingerprint.new(version: "1", bits: print_of(7).bits ^ ((1 << bits) - 1), tone: print_of(7).tone) }
      card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 7).then { CardPicture.last.update!(fingerprint: near.to_s) }
      card("【PRE-ORDER】Nimbus Studio 1:6 Winter Mira", seed: 7).then { CardPicture.last.update!(fingerprint: far.to_s) }
      shop_picture(1, 1, seed: 7).update!(fingerprint: shop.to_s)

      expect([ shop.alike?(near), shop.alike?(far), near.alike?(far) ]).to eq([ true, false, true ])
      expect(answer).to eq(%w[not_clear picture_several])
    end

    it "picture_taken: another product shows the listing's picture, fits it, or has it" do
      shown = card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 7)
      own(7)
      others = [ product(2, "Tavi"), product(3, "Harbour Mira") ]
      expect(answer(product, others.first)).to eq(%w[still_listed same_picture 100])
      expect(answer(product, others.last)).to eq(%w[not_clear picture_taken])
      expect(verdict(product, others.last).others.map(&:id)).to eq([ others.last.id ])

      own(7, product: 2)
      expect(answer(product, others.first)).to eq(%w[not_clear picture_taken])
      ShopPicture.where(shopify_product_id: others.first.id).delete_all

      expect(answer(product, linked: { "100" => "gid://shopify/Product/9" })).to eq(%w[not_clear picture_taken])
      OlderProductDecision.create!(shopify_product_id: others.first.id, kind: "card", product_title: others.first.title, vendor: "Nimbus Studio", candidates: [], decided_by: "anna@example.com",
                                   supplier: supplier, card_external_id: shown.external_id, card_title: shown.title)
      expect(answer(product, others.first)).to eq(%w[not_clear picture_taken])
    end

    # Its pictures are read on after its stock was taken over (#170; ShopPicturesJob).
    it "counts a product taken in for its stock as before, also once it is compared no more: a person decides, and nothing is called no longer listed" do
      shown = card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 7)
      own(7)
      [ {}, { linked: true }, { linked: true, kept: true } ].each do |state|
        taken, third = product(2, "Tavi", **state), product(3, "Orrin", **state)
        expect(answer(product, taken, third)).to eq(%w[still_listed same_picture 100]), state.inspect
        own(7, product: 2)
        found = verdict(product, taken, third)
        expect([ found.klass, found.reason, found.others.map(&:id) ]).to eq([ "not_clear", "picture_taken", [ taken.id ] ]), state.inspect

        # On three products of the shop the picture says nothing: the titles decide.
        own(7, product: 3)
        expect(answer(product, taken, third)).to eq(%w[not_clear near_cards]), state.inspect
        shown.update!(title: "【PRE-ORDER】Nimbus Studio 1:6 Harbour Keeper")
        expect(answer(product, taken, third)).to eq(%w[not_clear picture_found]), state.inspect
        shown.update!(title: "【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira")
        ShopPicture.where.not(shopify_product_id: product.id).delete_all
      end
    end

    it "picture_other_studio: the picture is on a listing of a studio the product is not compared with" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Tavi", seed: 8)
      card("【PRE-ORDER】Other Works Studio 1:6 Mira", seed: 7)
      own(7)
      expect(answer(product(1, "Mira Vale | 1:6 Resin Statue | by Lantern Studio".prepend("Made-up Saga - "), vendor: "Lantern Studio"))).to eq(%w[not_clear picture_other_studio])
      expect(answer(product(1, "Orrin"))).to eq(%w[not_clear picture_other_studio])
    end

    it "picture_found: a listing without a word of the figure's name shows the picture, so the product is not called no longer listed" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Keeper", seed: 7)
      expect(answer).to eq(%w[no_longer_listed no_card])
      own(7)
      expect(answer).to eq(%w[not_clear picture_found])
      expect(verdict.candidates.map(&:external_id)).to eq(%w[100])
    end

    it "picture_found: a listing that shares only a part beside the name" do
      card("【PRE-ORDER】Nimbus Studio 1:1 Tavi Bust", seed: 7)
      own(7)
      bust = product(1, title("Mira", "1:1 Resin Bust"))
      expect(answer(bust)).to eq(%w[not_clear picture_found])
    end

    it "picture_elsewhere: the title fits one listing, and the picture is on another" do
      fitting = card("【PRE-ORDER】Nimbus Studio 1:6 Mira", seed: 8)
      card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 7)
      expect(answer).to eq(%w[still_listed one_card 100])
      own(7)
      expect(answer).to eq(%w[not_clear picture_elsewhere])

      CardPicture.where(external_id: fitting.external_id).delete_all
      expect(answer).to eq(%w[still_listed one_card 100])
      card_picture(fitting, seed: 7)
      expect(answer).to eq(%w[still_listed one_card 100])
    end

    it "picture_elsewhere: not where the pre-order of the same statue shows the picture" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Mira", seed: 7)
      card("【IN-STOCK】Nimbus Studio 1:6 Mira", seed: 8)
      own(7)
      expect(answer).to eq(%w[still_listed in_stock_first 101])
    end

    it "card_missed: the latest walk did not find the listing with the picture" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 7).update!(last_seen_at: 3.days.ago + 5.hours)
      own(7)
      expect(answer).to eq(%w[not_clear card_missed])
    end
  end

  describe "a picture very many show" do
    it "says nothing: a banner on five listings, or in the shop at three products, gives no product a card and takes none away" do
      mira = card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 8)
      banner = Array.new(5) { |index| card("【PRE-ORDER】Nimbus Studio 1:6 Figure#{index}", seed: 7) }
      own(7, 1)
      expect(answer).to eq(%w[not_clear near_cards])
      expect(verdict.pictured).to eq([])

      banner.last(2).each { |row| CardPicture.where(external_id: row.external_id).delete_all }
      expect(answer).to eq(%w[not_clear picture_several])

      CardPicture.where.not(external_id: mira.external_id).delete_all
      CardPicture.last.update!(fingerprint: print_of(7).to_s)
      expect(answer).to eq(%w[still_listed same_picture 100])
      own(7, product: 2)
      own(7, product: 3)
      expect(answer).to eq(%w[not_clear near_cards])
    end

    it "keeps a product from “no longer listed” all the same: a stock is never set to 0 past a picture" do
      Array.new(5) { |index| card("【PRE-ORDER】Nimbus Studio 1:6 Figure#{index}", seed: 7) }
      own(7)
      expect(answer).to eq(%w[not_clear picture_found])
      expect(verdict).to have_attributes(common_picture?: true, pictured: have_attributes(size: 5))
      # Nor is it a word about the listings' studio.
      CatalogCard.find_each { |row| row.update!(title: row.title.sub("Nimbus Studio", "Vale Art Studio")) }
      card("【PRE-ORDER】Nimbus Studio 1:6 Orrin", seed: 9)
      expect(answer).to eq(%w[not_clear picture_found])
    end
  end

  describe "what says nothing" do
    it "leaves the class as the titles give it while a picture of either side was not read yet" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 7)
      other = card("【PRE-ORDER】Nimbus Studio 1:6 Winter Mira")
      own(7)
      expect(answer).to eq(%w[not_clear near_cards])

      card_picture(other, failure: "Http::NotFoundError")
      expect(answer).to eq(%w[still_listed same_picture 100])
      shop_picture(1, 2)
      expect(answer).to eq(%w[not_clear near_cards])
      ShopPicture.last.update!(failure: "Interrupted", read_at: now)
      expect(answer).to eq(%w[not_clear near_cards])
      ShopPicture.last.update!(failure: "Images::NotAnImageError", read_at: now)
      expect(answer).to eq(%w[still_listed same_picture 100])
    end

    it "takes a picture of the shop that was not answered for one that was not read, however often it was asked for" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 7)
      own(7)
      picture = shop_picture(1, 2, failure: "Images::NotAnImageError")
      expect(answer).to eq(%w[still_listed same_picture 100])
      %w[Interrupted Http::RequestFailedError Http::StatusError Images::PageInsteadError Http::RateLimitedError Http::BlockedError].each do |failure|
        picture.update!(failure: failure, attempts: ShopPicture::ATTEMPTS)
        expect(answer).to eq(%w[not_clear near_cards])
        expect(verdict.picture_unread?).to be(true)
      end
      picture.update!(failure: "Http::NotFoundError")
      expect(answer).to eq(%w[still_listed same_picture 100])
      expect(verdict.picture_unread?).to be(false)
    end

    it "leaves “no longer listed” to the titles while a picture was not read: a dead address holds no product back for ever" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Tavi", seed: 8)
      expect(verdict).to have_attributes(klass: "no_longer_listed", picture_unread?: false)
      shop_picture(1, 1, failure: "Http::RequestFailedError")
      expect(verdict).to have_attributes(klass: "no_longer_listed", picture_unread?: true)
    end

    it "waits for a listing whose picture may go well a day later, and not for one without a picture" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 7)
      card("【PRE-ORDER】Nimbus Studio 1:6 Winter Mira", seed: :none)
      other = card("【PRE-ORDER】Nimbus Studio 1:6 Spring Mira")
      own(7)
      card_picture(other, failure: CardPicture::AGAIN.first)
      expect(answer).to eq(%w[not_clear near_cards])
      CardPicture.last.update!(attempts: CardPicture::ATTEMPTS)
      expect(answer).to eq(%w[still_listed same_picture 100])
    end

    it "never leads to “no longer listed”: another picture on every listing changes nothing" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 8)
      own(7)
      expect(answer).to eq(%w[not_clear near_cards])
    end

    it "takes no picture of a listing the catalogue no longer shows" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Tavi", seed: 8)
      card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Keeper", seed: 7).update!(last_seen_at: 60.days.ago)
      own(7)
      expect(answer).to eq(%w[no_longer_listed no_card])
    end

    it "settles nothing for a title without its studio" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Mira", seed: 7)
      own(7)
      expect(answer(product(1, "Made-up Saga - Mira | 1:6 Resin Statue"))).to eq(%w[not_clear title_form])
    end

    it "settles nothing for a product taken in with another listing" do
      card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 7)
      card("【PRE-ORDER】Nimbus Studio 1:6 Winter Mira", seed: 8)
      own(7)
      expect(answer(product, linked: { "101" => product.id })).to eq(%w[not_clear near_cards])
      expect(answer(product, linked: { "100" => product.id })).to eq(%w[still_listed same_picture 100])
    end
  end

  describe "a word of a person" do
    def decide(kind, candidates: [], **attributes)
      OlderProductDecision.create!(shopify_product_id: product.id, kind: kind, product_title: product.title, vendor: product.vendor, candidates: candidates.map { |row| { "id" => row.external_id, "title" => row.title } },
                                   decided_by: "anna@example.com", **attributes)
    end

    it "stands whatever a picture shows: a card, “none” and “left out”" do
      shown = [ card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 7), card("【PRE-ORDER】Nimbus Studio 1:6 Winter Mira", seed: 8) ]
      far = card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Keeper", seed: 9)
      decide("card", candidates: shown, supplier: supplier, card_external_id: shown.last.external_id, card_title: shown.last.title)
      own(7, 9)
      expect(answer).to eq(%w[still_listed decided 101])
      decide("none", candidates: shown)
      expect(answer).to eq(%w[no_longer_listed decided])
      expect(verdict.pictured).to eq([ shown.first, far ].map { |row| verdict.classes.catalogue.card(row.external_id) }.sort_by(&:title))
      decide("left_out", candidates: shown)
      expect(answer).to eq(%w[left_out left_out])
    end

    it "stands about a vendor too, and is not given for a product a picture was found for" do
      card("【PRE-ORDER】Other Works Studio 1:6 Mira", seed: 7)
      lantern = product(1, "Made-up Saga - Mira | 1:6 Resin Statue | by Lantern Studio", vendor: "Lantern Studio")
      said = ->(**attributes) { VendorDecision.create!(vendor: "Lantern Studio", decided_by: "anna@example.com", **attributes) }
      said.(word: "nothing_listed", products: [ { "id" => lantern.id, "title" => lantern.title } ])
      expect(answer(lantern)).to eq(%w[no_longer_listed nothing_listed])
      own(7)
      expect(answer(lantern)).to eq(%w[no_longer_listed nothing_listed])
      said.(word: "taken_back")
      expect(answer(lantern)).to eq(%w[not_clear picture_other_studio])
      said.(word: "nothing_listed", products: [ { "id" => "gid://shopify/Product/2", "title" => "Another" } ])
      expect(answer(lantern)).to eq(%w[not_clear picture_other_studio])
      said.(word: "not_suppliers")
      expect(answer(lantern)).to eq(%w[not_suppliers vendor])
    end
  end

  it "shows the listings with the picture first, then those that fit, then those that name the whole figure" do
    card("【PRE-ORDER】Nimbus Studio 1:6 Mira", seed: 1)
    card("【PRE-ORDER】Nimbus Studio 1:6 Vale", seed: 2)
    card("【PRE-ORDER】Nimbus Studio 1:4 Mira Vale", seed: 3)
    card("【PRE-ORDER】Nimbus Studio 1:6 Mira Vale", seed: 4)
    card("【PRE-ORDER】Nimbus Studio 1:6 Mira Vale 2.0", seed: 7)
    own(7)
    expect(verdict(product(1, "Mira Vale")).candidates.map(&:external_id)).to eq(%w[104 103 102 100 101])
  end

  it "has another signature once a picture is found, though the class stays" do
    card("【PRE-ORDER】Nimbus Studio 1:6 Mira", seed: 7)
    before = verdict.signature
    own(7)
    expect(answer).to eq(%w[still_listed one_card 100])
    expect(verdict.signature).not_to eq(before)
  end

  it "asks the database a fixed number of questions, however many products and pictures there are" do
    card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", seed: 7)
    own(7)
    few = count_queries { classes(product).verdicts }
    5.times { |index| card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Tavi#{index}", seed: 20 + index) && own(20 + index, product: 2 + index) }
    expect(count_queries { classes(product, *Array.new(5) { |index| product(2 + index, "Tavi#{index}") }).verdicts }).to eq(few)
  end
end
