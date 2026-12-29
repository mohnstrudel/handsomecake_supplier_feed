require "rails_helper"

# The class of an older product of the shop, compared with the supplier's
# catalogue (#51, the revised plan, section (a)): what the code says by
# itself, each boundary of it, and when a person's word counts. What may
# later set a stock to 0 is "no longer listed", so every doubt has to end in
# "not clear". Every title here is made up.
RSpec.describe OlderProducts::Classes do
  let!(:supplier) { create(:fnc_supplier) }
  let(:now) { Time.utc(2026, 12, 24, 10) }
  let(:walks) { catalogue_walks(supplier) }
  let(:older) { walks.first }
  let(:newer) { walks.last }
  let(:before) { create(:catalog_walk, :complete, supplier: supplier, started_at: 20.days.ago, completed_at: 20.days.ago + 5.hours) }

  around { |example| travel_to(now) { example.run } }

  MIRA = "Made-up Saga - Mira | 1:6 Resin Statue | by Nimbus Studio".freeze

  # Cards by their titles, each of a listing that can be bought; a Hash gives the walk that saw the card last (:older, :before) beside its title.
  def cards(*titles, button: "add_to_cart")
    titles.map do |title|
      title, seen = title.first if title.is_a?(Hash)
      catalogue_card(title, id: 100 + CatalogCard.count, walk: seen ? public_send(seen) : newer, button: button)
    end
  end

  def classes(*products, **options) = described_class.new(products, catalogue: OlderProducts::Catalogue.new(supplier), **options)
  def verdict(product, *others, **options) = classes(product, *others, **options)[product.id]
  def answer(...) = verdict(...).then { |found| [ found.klass, found.reason ] }
  def decide(product, kind, by: "anna@example.com", candidates: [], **attributes)
    OlderProductDecision.create!(shopify_product_id: product.id, kind: kind, product_title: product.title, vendor: product.vendor, candidates: candidates.map { |card| { "id" => card.external_id, "title" => card.title } },
                                 decided_by: by, **attributes)
  end
  def choose(product, card, **options) = decide(product, "card", supplier: supplier, card_external_id: card.external_id, card_title: card.title, **options)

  before { walks }

  describe "what the code says, case by case" do
    # [ what, the shop's title, the vendor, the cards of the catalogue, the class, the reason ]
    [
      [ "one card with the studio and the whole name", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Nimbus Studio 1:6 Tavi" ], "still_listed", "one_card" ],
      [ "the card states no scale", MIRA, "Nimbus Studio", [ "【IN-STOCK】Nimbus Studio Mira" ], "still_listed", "one_card" ],
      [ "the card is sold out: it is listed all the same", MIRA, "Nimbus Studio", [ "[Sold out] Nimbus Studio 1:6 Mira" ], "still_listed", "one_card" ],
      [ "glue words on the card", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira statue ver" ], "still_listed", "one_card" ],
      [ "the studio spaced differently", "Made-up Saga - Mira | by Ling Vale Studio", "Ling Vale Studio", [ "【PRE-ORDER】LingVale Studio Mira" ], "still_listed", "one_card" ],
      [ "the name written as one word", "Made-up Saga - Tavi Orn | by Nimbus Studio", "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio TaviOrn" ], "still_listed", "one_card" ],
      [ "a theme both titles carry", "Made-up Saga - Mira (Beach) | by Nimbus Studio", "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio Beach Mira" ], "still_listed", "one_card" ],
      [ "a collaboration written the same", "Made-up Saga - Mira | by Nimbus × Vale Studio", "Nimbus × Vale Studio", [ "【PRE-ORDER】Nimbus × Vale Studio 1:6 Mira" ], "still_listed", "one_card" ],
      [ "the card the older walk saw and the newer missed", MIRA, "Nimbus Studio", [ { "【PRE-ORDER】Nimbus Studio 1:6 Mira" => :older } ], "not_clear", "card_missed" ],
      [ "the card states another scale", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:4 Mira" ], "not_clear", "near_cards" ],
      [ "a first version, and the catalogue shows it and its 2.0", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Nimbus Studio 1:6 Mira 2.0" ], "still_listed", "one_card" ],
      [ "a fitting card beside one with a second figure", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Nimbus Studio 1:6 Mira & Tavi" ], "still_listed", "one_card" ],
      [ "a fitting card beside one of another scale", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Nimbus Studio 1:4 Mira" ], "still_listed", "one_card" ],
      [ "a fitting card beside one without a scale", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Nimbus Studio Mira" ], "not_clear", "several_cards" ],
      [ "a fitting card the later walk missed, beside a near one it saw", MIRA, "Nimbus Studio", [ { "【PRE-ORDER】Nimbus Studio 1:6 Mira" => :older }, "【PRE-ORDER】Nimbus Studio 1:6 Mira 2.0" ], "not_clear", "card_missed" ],
      [ "a first version, and the catalogue shows only the 2.0", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira 2.0" ], "not_clear", "near_cards" ],
      [ "a 2.0, and the catalogue shows only the first version", "Made-up Saga - Mira 2.0 | by Nimbus Studio", "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira" ], "not_clear", "near_cards" ],
      [ "a 2.0, and the catalogue shows it and the first version", "Made-up Saga - Mira 2.0 | by Nimbus Studio", "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio Mira 2.0", "【PRE-ORDER】Nimbus Studio Mira" ], "still_listed", "one_card" ],
      [ "with LED and Licensed on the card", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira with LED Licensed" ], "still_listed", "one_card" ],
      [ "a card with LED beside one without", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira with LED", "【PRE-ORDER】Nimbus Studio 1:6 Mira" ], "not_clear", "several_cards" ],
      [ "another material on the card", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira PVC" ], "not_clear", "near_cards" ],
      [ "a card whose state is misspelt", MIRA, "Nimbus Studio", [ "【PRE-ODRER】Nimbus Studio 1:6 Mira" ], "still_listed", "one_card" ],
      [ "a card whose state is misspelt names a second version", MIRA, "Nimbus Studio", [ "【PRE-ODRER】Nimbus Studio 1:6 Mira 2.0" ], "not_clear", "near_cards" ],
      [ "a studio whose only card has a misspelt state, and another figure", MIRA, "Nimbus Studio", [ "【PRE-ODRER】Nimbus Studio 1:6 Tavi" ], "no_longer_listed", "no_card" ],
      [ "an edition on the card", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira Deluxe" ], "not_clear", "near_cards" ],
      [ "a theme on the card only", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio Beach Mira" ], "not_clear", "near_cards" ],
      [ "the name inside a longer word", "Made-up Saga - Orrin | by Nimbus Studio", "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio KalOrrin" ], "not_clear", "near_cards" ],
      [ "a studio that only begins alike", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Works Studio Mira" ], "not_clear", "near_cards" ],
      [ "the first word of the studio stands further back in the card's studio", "Made-up Saga - Mira | by Nimbus Art Studio", "Nimbus Art Studio", [ "【PRE-ORDER】Black Nimbus Studio 1:6 Mira" ], "not_clear", "studio_alike" ],
      [ "a name of three words as one word, under a studio spelled alike", "Made-up Saga - Tavi Orn Vale | by Nimbus Studio", "Nimbus Studio", [ "【PRE-ORDER】Nimbvs Studio TaviOrnVale" ], "not_clear", "studio_alike" ],
      [ "a theme of the shop's title under a studio written almost the same", "Made-up Saga - Mira | Tidal Form | by Nimbus Studio", "Nimbus Studio", [ "【PRE-ORDER】Nimbvs Studio Tidal" ], "not_clear", "studio_alike" ],
      [ "one studio of the collaboration", "Made-up Saga - Mira | by Nimbus × Vale Studio", "Nimbus × Vale Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira" ], "not_clear", "near_cards" ],
      [ "the pre-order and the in-stock listing of one figure", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "【IN-STOCK】Nimbus Studio 1:6 Mira" ], "still_listed", "in_stock_first" ],
      [ "no card of the studio shares a word of the name", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Tavi", "【PRE-ORDER】Nimbus Studio Orrin" ], "no_longer_listed", "no_card" ],
      [ "the fitting card is gone: neither walk saw it", MIRA, "Nimbus Studio", [ { "【PRE-ORDER】Nimbus Studio 1:6 Mira" => :before }, "【PRE-ORDER】Nimbus Studio 1:6 Tavi" ], "no_longer_listed", "no_card" ],
      [ "every card of the studio is gone", MIRA, "Nimbus Studio", [ { "【PRE-ORDER】Nimbus Studio 1:6 Tavi" => :before } ], "no_longer_listed", "no_card" ],
      [ "the catalogue never showed the studio", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Other Works 1:6 Mira" ], "not_clear", "studio_unknown" ],
      [ "the catalogue spells the studio differently", "Made-up Saga - Mira | by Cloudislet Studio", "Cloudislet Studio", [ "【PRE-ORDER】Cloudlslet Studio 1:6 Mira" ], "not_clear", "studio_alike" ],
      [ "one card spells the studio differently, the others do not", "Made-up Saga - Mira | by Cloudislet Studio", "Cloudislet Studio", [ "【PRE-ORDER】Cloudlslet Studio 1:6 Mira", "【PRE-ORDER】Cloudislet Studio 1:6 Tavi" ], "not_clear", "studio_alike" ],
      [ "the studio does not come first on the card", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Licensed Nimbus Studio 1:6 Mira", "【PRE-ORDER】Nimbus Studio 1:6 Tavi" ], "not_clear", "studio_alike" ],
      [ "the partner of a collaboration comes first on the card", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Vale × Nimbus Studio 1:6 Mira", "【PRE-ORDER】Nimbus Studio 1:6 Tavi" ], "not_clear", "studio_alike" ],
      [ "a name of two words as one word, under a studio spelled alike", "Made-up Saga - Tavi Orn | by Nimbus Studio", "Nimbus Studio", [ "【PRE-ORDER】Nimbvs Studio TaviOrn", "【PRE-ORDER】Nimbus Studio 1:6 Vale" ], "not_clear", "studio_alike" ],
      [ "a name of one word as two words, under a studio spelled alike", "Made-up Saga - TaviOrn | by Nimbus Studio", "Nimbus Studio", [ "【PRE-ORDER】Nimbvs Studio Tavi Orn", "【PRE-ORDER】Nimbus Studio 1:6 Vale" ], "not_clear", "studio_alike" ],
      [ "only another studio has the figure", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Other Works 1:6 Mira", "【PRE-ORDER】Nimbus Studio 1:6 Tavi" ], "no_longer_listed", "no_card" ],
      [ "a name that differs in one letter", "Made-up Saga - Orrin | by Nimbus Studio", "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Orren" ], "not_clear", "name_alike" ],
      [ "the title has the figure where the franchise belongs", "Mira - Made-up Saga | by Nimbus Studio", "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira" ], "not_clear", "title_order" ],
      [ "a card of the studio is named in other letters", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 米拉", "【PRE-ORDER】Nimbus Studio 1:6 Tavi" ], "not_clear", "unnamed_card" ],
      [ "a card of the studio begins with other letters", MIRA, "Nimbus Studio", [ "【PRE-ORDER】米拉 Nimbus Studio 1:6", "【PRE-ORDER】Nimbus Studio 1:6 Tavi" ], "not_clear", "unnamed_card" ],
      [ "a card without a title is no doubt: the page names it", MIRA, "Nimbus Studio", [ nil, "【PRE-ORDER】Nimbus Studio 1:6 Tavi" ], "no_longer_listed", "no_card" ],
      [ "a name with its long vowels written out on the card", "Made-up Saga - Toshiro | by Nimbus Studio", "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Toushirou" ], "not_clear", "name_alike" ],
      [ "a figure named like its studio, and another figure's card", "Made-up Saga - Nimbus | by Nimbus Studio", "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Tavi" ], "no_longer_listed", "no_card" ],
      [ "a figure named like one studio of the collaboration, and another figure's card of that studio", "Made-up Saga - Vale Orn | by Nimbus × Vale Studio", "Nimbus × Vale Studio", [ "【PRE-ORDER】Vale Studio 1:6 Tavi", "【PRE-ORDER】Nimbus × Vale Studio 1:6 Mira" ], "no_longer_listed", "no_card" ],
      [ "the card repeats the franchise", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Made-up Saga Mira" ], "still_listed", "one_card" ],
      [ "the card repeats the franchise, and there is one without it", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Made-up Saga Mira", "【IN-STOCK】Nimbus Studio 1:6 Mira" ], "not_clear", "several_cards" ],
      [ "the card repeats the franchise and has another number", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Made-up Saga Mira 2.0" ], "not_clear", "near_cards" ],
      [ "the card has the franchise and another figure of it", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Made-up Saga Tavi" ], "not_clear", "title_order" ],
      [ "the shop's title says more than the card", "Made-up Saga - Mira | Beach | by Nimbus Studio", "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira" ], "not_clear", "near_cards" ],
      [ "a short name written apart on the card", "Made-up Saga - 2B | by Nimbus Studio", "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 2 B" ], "still_listed", "one_card" ],
      [ "a character with a number, and only the other number is listed", "Made-up Saga - Unit 18 | by Nimbus Studio", "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Unit 17" ], "not_clear", "near_cards" ],
      [ "a fitting card beside one that only leaves a doubt", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Nimbus Studio 1:6 米拉", "【PRE-ORDER】Nimbvs Studio 1:6 Mira" ], "still_listed", "one_card" ],
      [ "the title names no studio", "Made-up Saga - Mira | 1:6 Resin Statue", "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira" ], "not_clear", "title_form" ],
      [ "the title names no studio, and no card is near", "Made-up Saga - Mira", "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Tavi" ], "not_clear", "title_form" ],
      [ "a name without a Latin letter", "胡桃 | by Nimbus Studio", "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Tavi" ], "not_clear", "title_form" ],
      [ "the vendor is not the title's studio", MIRA, "Our Own Shop", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira" ], "still_listed", "one_card" ],
      [ "the vendor is not the title's studio, and no card is near", MIRA, "Our Own Shop", [ "【PRE-ORDER】Nimbus Studio 1:6 Tavi" ], "not_clear", "studio_differs" ],
      [ "the vendor is not the title's studio, and a card says more", MIRA, "Our Own Shop", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira 2.0" ], "not_clear", "near_cards" ],
      [ "the catalogue knows the vendor and not the title's studio", MIRA, "Vale Studio", [ "【PRE-ORDER】Vale Studio 1:6 Mira" ], "still_listed", "one_card" ],
      [ "the catalogue knows both, the vendor and the title's studio", MIRA, "Vale Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Vale Studio 1:6 Tavi" ], "not_clear", "studio_differs" ],
      [ "the catalogue knows neither", MIRA, "Vale Studio", [ "【PRE-ORDER】Other Works 1:6 Mira" ], "not_clear", "studio_differs" ],
      [ "no vendor", MIRA, "", [ "【PRE-ORDER】Nimbus Studio 1:6 Tavi" ], "not_clear", "studio_differs" ],
      [ "no vendor, and a card fits the title", MIRA, "", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira" ], "not_clear", "studio_differs" ],
      [ "the title's last part is the vendor without by", "Made-up Saga - Mira | 1:6 Resin Statue | Nimbus Studio", "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira" ], "still_listed", "one_card" ],
      [ "the title's last part is the vendor after vom, and no card is near", "Made-up Saga - Mira | vom Nimbus Studio", "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Tavi" ], "no_longer_listed", "no_card" ],
      [ "the title's last part is another word", "Made-up Saga - Mira | Limited", "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Tavi" ], "not_clear", "title_form" ],
      [ "a card names a part of the franchise and nothing else", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Saga", "【PRE-ORDER】Nimbus Studio 1:6 Tavi" ], "not_clear", "franchise_card" ],
      [ "a card names a part of the franchise, and another one is named in other letters", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 米拉", "【PRE-ORDER】Nimbus Studio 1:6 Saga" ], "not_clear", "franchise_card" ],
      [ "a fitting card beside one that names the franchise alone", MIRA, "Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Nimbus Studio 1:6 Saga" ], "still_listed", "one_card" ]
    ].each do |what, title, vendor, catalogue, klass, reason|
      it "#{what}: #{klass.tr('_', ' ')}" do
        cards(*catalogue)

        expect(answer(older_product(1, title, vendor: vendor))).to eq([ klass, reason ])
      end
    end
  end

  describe "a fitting card beside a near one that can be bought" do
    # [ what, the title of the near card, the fitting card's button, the near card's button, the class ]
    [
      [ "a closed pre-order beside another version in stock", "【IN-STOCK】Nimbus Studio 1:6 Mira A version", "out_of_stock", "add_to_cart", "not_clear" ],
      [ "a closed pre-order beside another version whose button does not say", "【IN-STOCK】Nimbus Studio 1:6 Mira A version", "out_of_stock", "choose_options", "not_clear" ],
      [ "a closed pre-order beside another version without a known button", "【IN-STOCK】Nimbus Studio 1:6 Mira A version", "out_of_stock", nil, "not_clear" ],
      [ "a card without a known button beside another version in stock", "【IN-STOCK】Nimbus Studio 1:6 Mira A version", nil, "add_to_cart", "not_clear" ],
      [ "a closed pre-order beside another version that is sold out too", "【IN-STOCK】Nimbus Studio 1:6 Mira A version", "out_of_stock", "out_of_stock", "still_listed" ],
      [ "a closed pre-order beside a figure that shares a part of the title", "【IN-STOCK】Nimbus Studio 1:6 Tavi Saga", "out_of_stock", "add_to_cart", "still_listed" ],
      [ "a closed pre-order beside another figure", "【IN-STOCK】Nimbus Studio 1:6 Tavi", "out_of_stock", "add_to_cart", "still_listed" ],
      [ "an open pre-order beside another version", "【PRE-ORDER】Nimbus Studio 1:6 Mira EX version", "add_to_cart", "add_to_cart", "still_listed" ],
      [ "an open pre-order with options beside another version", "【PRE-ORDER】Nimbus Studio 1:6 Mira EX version", "choose_options", "add_to_cart", "still_listed" ]
    ].each do |what, title, fitting, near, klass|
      it "#{what}: #{klass.tr('_', ' ')}" do
        card, = cards("【PRE-ORDER】Nimbus Studio 1:6 Mira", button: fitting)
        cards(title, button: near)
        found = verdict(older_product(1, MIRA))

        expect([ found.klass, found.reason, found.fitting ]).to eq([ klass, klass == "not_clear" ? "near_cards" : "one_card", [ card.external_id ] ])
      end
    end

    it "asks for every word of the name: a card with a part of it holds nothing back" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Mira Vale", button: "out_of_stock")
      cards("【IN-STOCK】Nimbus Studio 1:6 Mira A version")

      expect(answer(older_product(1, "Made-up Saga - Mira Vale | by Nimbus Studio"))).to eq(%w[still_listed one_card])
    end
  end

  describe "a pre-order and an in-stock listing of one statue" do
    let(:mira) { older_product(1, MIRA) }

    def pair(pre_order: "【PRE-ORDER】Nimbus Studio 1:6 Mira", in_stock: "【IN-STOCK】Nimbus Studio 1:6 Mira", open: "add_to_cart", stocked: "add_to_cart")
      [ cards(in_stock, button: stocked).first, cards(pre_order, button: open).first ]
    end

    # In stock always comes before pre-order for the same statue (owner, 2026-12-27, on #162).
    [ "add_to_cart", "choose_options", "out_of_stock", nil ].product([ "add_to_cart", "choose_options", "out_of_stock", nil ]).each do |open, stocked|
      it "is the in-stock listing: the pre-order's button #{open.inspect}, the in-stock one's #{stocked.inspect}" do
        in_stock, pre_order = pair(open: open, stocked: stocked)

        expect(verdict(mira)).to have_attributes(klass: "still_listed", reason: "in_stock_first", by: "code", card: have_attributes(external_id: in_stock.external_id),
                                                 pre_order: have_attributes(external_id: pre_order.external_id), beside: [], fitting: contain_exactly(in_stock.external_id, pre_order.external_id))
      end
    end

    [ "older", "newer" ].each do |age|
      it "is the in-stock listing where that is the #{age} one" do
        titles = [ "【IN-STOCK】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Nimbus Studio 1:6 Mira" ]
        first, last = cards(*(age == "older" ? titles : titles.reverse))
        first.update_columns(created_at: 1.year.ago)

        expect(verdict(mira)).to have_attributes(reason: "in_stock_first", card: have_attributes(external_id: (age == "older" ? first : last).external_id))
      end
    end

    # [ what, the shop's title, the two cards or more, the reason ]
    [
      [ "another version in another script", MIRA, [ "【PRE-ORDER】Nimbus Studio 1:6 Mira 普通版", "【IN-STOCK】Nimbus Studio 1:6 Mira 豪华版" ], "several_cards" ],
      [ "another script on one of them only", MIRA, [ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "【IN-STOCK】Nimbus Studio 1:6 Mira β" ], "several_cards" ],
      [ "the listing's words on one of them only", MIRA, [ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "【IN-STOCK】Nimbus Studio 1:6 Mira with LED Licensed" ], "in_stock_first" ],
      [ "glue words and another spelling on one of them", "Made-up Saga - Tavi Orn | by Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Tavi Orn", "[In Stock] NIMBUS Studio 1/6 TaviOrn statue" ], "in_stock_first" ],
      [ "the same two scales in another order", "Made-up Saga - Mira | by Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6/1:4 Mira", "【IN-STOCK】Nimbus Studio 1:4/1:6 Mira" ], "in_stock_first" ],
      [ "the franchise on both", MIRA, [ "【PRE-ORDER】Nimbus Studio 1:6 Made-up Saga Mira", "【IN-STOCK】Nimbus Studio 1:6 Made-up Saga Mira" ], "in_stock_first" ],
      [ "the franchise on one of them only", MIRA, [ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "【IN-STOCK】Nimbus Studio 1:6 Made-up Saga Mira" ], "several_cards" ],
      [ "a material on one of them only", "Made-up Saga - Mira | 1:6 PVC Statue | by Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira PVC", "【IN-STOCK】Nimbus Studio 1:6 Mira" ], "several_cards" ],
      [ "two scales", "Made-up Saga - Mira | by Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "【IN-STOCK】Nimbus Studio 1:4 Mira" ], "several_cards" ],
      [ "a scale on one of them only", MIRA, [ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "【IN-STOCK】Nimbus Studio Mira" ], "several_cards" ],
      [ "two pre-orders", MIRA, [ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "[Pre-Order] Nimbus Studio 1:6 Mira" ], "several_cards" ],
      [ "two in-stock listings", MIRA, [ "【IN-STOCK】Nimbus Studio 1:6 Mira", "[In stock] Nimbus Studio 1:6 Mira" ], "several_cards" ],
      [ "a second pre-order", MIRA, [ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Nimbus Studio 1:6 Mira with LED", "【IN-STOCK】Nimbus Studio 1:6 Mira" ], "several_cards" ],
      [ "a third card that does not say which it is", MIRA, [ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "Nimbus Studio 1:6 Mira", "【IN-STOCK】Nimbus Studio 1:6 Mira" ], "several_cards" ],
      [ "a card without a tag", MIRA, [ "Nimbus Studio 1:6 Mira", "【IN-STOCK】Nimbus Studio 1:6 Mira" ], "several_cards" ],
      [ "a tag that is misspelt", MIRA, [ "【PRE-ODRER】Nimbus Studio 1:6 Mira", "【IN-STOCK】Nimbus Studio 1:6 Mira" ], "several_cards" ],
      [ "a tag that says sold out and not which it was", MIRA, [ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "【Sold out】Nimbus Studio 1:6 Mira" ], "several_cards" ]
    ].each do |what, title, catalogue, reason|
      it "#{what}: #{reason.tr('_', ' ')}" do
        cards(*catalogue)

        expect(answer(older_product(1, title))).to eq([ reason == "in_stock_first" ? "still_listed" : "not_clear", reason ])
      end
    end

    it "waits where the later walk did not see the in-stock listing, and is the pre-order once the catalogue no longer shows it" do
      _, pre_order = pair(in_stock: { "【IN-STOCK】Nimbus Studio 1:6 Mira" => :older })
      expect(verdict(mira)).to have_attributes(klass: "not_clear", reason: "card_missed", pre_order: nil)

      CatalogCard.where("title LIKE '%IN-STOCK%'").update_all(last_seen_at: before.completed_at)
      expect(verdict(mira)).to have_attributes(reason: "one_card", card: have_attributes(external_id: pre_order.external_id), pre_order: nil)
    end

    it "asks nothing of the pre-order: the later walk may have missed it" do
      in_stock, = pair(pre_order: { "【PRE-ORDER】Nimbus Studio 1:6 Mira" => :older })

      expect(verdict(mira)).to have_attributes(reason: "in_stock_first", card: have_attributes(external_id: in_stock.external_id))
    end

    it "is held back by another version on sale while the in-stock listing is sold out, never by its own pre-order" do
      pair(stocked: "out_of_stock")
      version, = cards("【PRE-ORDER】Nimbus Studio 1:6 Mira EX version", button: "out_of_stock")
      expect(verdict(mira).then { |found| [ found.reason, found.beside.map(&:external_id) ] }).to eq([ "in_stock_first", [ version.external_id ] ])

      version.update!(button: "add_to_cart")
      expect(verdict(mira)).to have_attributes(klass: "not_clear", reason: "near_cards", beside: [])
      CatalogCard.where("title LIKE '%IN-STOCK%'").update_all(button: "choose_options")
      expect(answer(mira)).to eq(%w[still_listed in_stock_first])
    end

    it "is not said where either listing fits another product of the shop or belongs to one" do
      in_stock, pre_order = pair(in_stock: "【IN-STOCK】Nimbus Studio 1:6 TaviOrn", pre_order: "【PRE-ORDER】Nimbus Studio 1:6 Tavi Orn")
      tavi = older_product(1, "Made-up Saga - Tavi Orn | by Nimbus Studio")
      other = older_product(2, "Made-up Saga - Orn | by Nimbus Studio")
      expect(answer(tavi, other)).to eq(%w[still_listed in_stock_first])

      # The words the other way round are the pre-order's title alone.
      turned = older_product(3, "Made-up Saga - Orn Tavi | by Nimbus Studio")
      expect(classes(turned).fits(turned).map(&:external_id)).to eq([ pre_order.external_id ])
      expect(verdict(tavi, turned)).to have_attributes(reason: "card_for_several", others: [ turned ])
      twin = older_product(4, "Made-up Saga - Tavi Orn | 1:6 Resin Statue | by Nimbus Studio", kept: true)
      expect(verdict(tavi, twin)).to have_attributes(reason: "card_for_several", others: [ twin ])

      [ in_stock, pre_order ].each do |card|
        expect(answer(tavi, other, linked: { card.external_id => other.id })).to eq(%w[not_clear card_taken])
        choose(other, card, candidates: CatalogCard.all)
        expect(answer(tavi, other)).to eq(%w[not_clear card_taken])
        decide(other, "taken_back")
      end
    end

    it "leaves the pre-order to no other product by code, also where a person chose the in-stock listing" do
      in_stock, = pair(in_stock: "【IN-STOCK】Nimbus Studio 1:6 TaviOrn", pre_order: "【PRE-ORDER】Nimbus Studio 1:6 Tavi Orn")
      tavi, turned = older_product(1, "Made-up Saga - Tavi Orn | by Nimbus Studio"), older_product(3, "Made-up Saga - Orn Tavi | by Nimbus Studio")

      expect(verdict(turned, tavi)).to have_attributes(reason: "card_for_several", others: [ tavi ])
      choose(tavi, in_stock, candidates: CatalogCard.all)
      expect(verdict(turned, tavi)).to have_attributes(reason: "card_for_several", others: [ tavi ])
    end

    it "changes no word of a person: who chose the pre-order keeps it, until they take it back" do
      in_stock, pre_order = pair
      choose(mira, pre_order, candidates: CatalogCard.all)
      expect(verdict(mira)).to have_attributes(klass: "still_listed", by: "person", card: have_attributes(external_id: pre_order.external_id), pre_order: nil, beside: [])

      decide(mira, "taken_back")
      expect(verdict(mira).card.external_id).to eq(in_stock.external_id)
    end

    it "leaves a product that was taken in with the pre-order to a person: the import reads that listing" do
      in_stock, pre_order = pair

      expect(answer(mira, linked: { pre_order.external_id => mira.id })).to eq(%w[not_clear several_cards])
      expect(answer(mira, linked: { in_stock.external_id => mira.id })).to eq(%w[still_listed in_stock_first])
    end
  end

  # The import reads the listing a product follows since its pre-order closed (#170).
  describe "a product that follows a new in-stock listing" do
    let(:mira) { older_product(1, MIRA) }
    let(:follows) { ->(card, at: 1.hour.ago) { { mira.id => described_class::Followed.new(external_id: card.external_id, at: at) } } }

    it "is that listing, whatever its title and the other cards say, and by nobody's word but the join's" do
      pre_order, in_stock = cards("【PRE-ORDER】Nimbus Studio 1:6 Mira", "【IN-STOCK】Nimbus Studio 1:6 Mira EX")
      expect(verdict(mira).card.external_id).to eq(pre_order.external_id)

      expect(verdict(mira, followed: follows.call(in_stock))).to have_attributes(klass: "still_listed", reason: "followed", by: "code", card: have_attributes(external_id: in_stock.external_id))
    end

    it "leads over a word about a card given before the join, not over a later one, and never over one that left the product out" do
      pre_order, in_stock = cards("【PRE-ORDER】Nimbus Studio 1:6 Mira", "【IN-STOCK】Nimbus Studio 1:6 Mira")
      joined = follows.call(in_stock)
      choose(mira, pre_order, candidates: CatalogCard.all)
      OlderProductDecision.update_all(created_at: 2.hours.ago)
      expect(verdict(mira, followed: joined)).to have_attributes(reason: "followed", card: have_attributes(external_id: in_stock.external_id))
      # The join undone: the word before it counts again.
      expect(verdict(mira, followed: {})).to have_attributes(by: "person", card: have_attributes(external_id: pre_order.external_id))

      choose(mira, pre_order, candidates: CatalogCard.all)
      expect(verdict(mira, followed: joined)).to have_attributes(by: "person", card: have_attributes(external_id: pre_order.external_id))

      decide(mira, "left_out")
      OlderProductDecision.update_all(created_at: 2.hours.ago)
      expect(answer(mira, followed: joined)).to eq(%w[left_out left_out])
    end

    it "is asked of the catalogue again once that listing is gone from it" do
      pre_order, in_stock = cards("【PRE-ORDER】Nimbus Studio 1:6 Mira", "【IN-STOCK】Nimbus Studio 1:6 Mira EX")
      joined = follows.call(in_stock)
      in_stock.update_columns(last_seen_at: before.completed_at)
      expect(verdict(mira, followed: joined)).to have_attributes(reason: "one_card", card: have_attributes(external_id: pre_order.external_id))
    end

    it "is read from the join of the listing the product reads now, for a product taken in alone" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Mira", "【IN-STOCK】Nimbus Studio 1:6 Mira")
      in_stock = CatalogCard.find_by!("title LIKE '%IN-STOCK%'")
      old = taken_in_with_preorder(supplier: supplier)
      fresh = returned_in_stock(supplier: supplier)
      fresh.supplier_product.update!(external_id: in_stock.external_id)
      row = SuccessorCandidate.create!(prepared_product: old, successor: fresh, product: fresh.supplier_product, former_product: old.supplier_product)
      expect(verdict(mira).reason).not_to eq("followed")

      Imports::Decisions.new(old, by: "owner@example.com").join_successor(row, choices: { old.variants.sole.id.to_s => "default" })
      expect(verdict(mira)).to have_attributes(reason: "followed", card: have_attributes(external_id: in_stock.external_id))
      # A join by which it followed another listing before says nothing of today.
      earlier = returned_in_stock(supplier: supplier)
      earlier.supplier_product.update!(external_id: CatalogCard.find_by!("title LIKE '%PRE-ORDER%'").external_id)
      SuccessorCandidate.create!(prepared_product: old, successor: earlier, product: earlier.supplier_product, status: "joined", carried_by: "person", decided_by: "owner@example.com", decided_at: Time.current)
      expect(verdict(mira).card.external_id).to eq(in_stock.external_id)

      Imports::Decisions.new(old.reload, by: "owner@example.com").undo_join(row.reload)
      expect(verdict(mira).reason).not_to eq("followed")
    end
  end

  describe "a title whose last part says more than the studio" do
    # Compared as the studio the catalogue knows; what else the title or the vendor says is a word of the product.
    [
      [ "by Nimbus Studio (EX Version)", "Nimbus Studio" ], [ "by Nimbus Studio 2.0", "Nimbus Studio" ], [ "by Nimbus Studio Bust", "Nimbus Studio" ], [ "by Nimbus Studio ft. Vale Studio", "Nimbus Studio" ],
      [ "by Nimbus Studio × Vale Studio", "Nimbus Studio" ], [ "by NimbusArt Studio × Vale Studio", "Nimbus Art Studio" ], [ "by Vale Studio (EX Version)", "Nimbus Studio" ], [ "by Nimbus Studio", "Nimbus Studio EX" ]
    ].each do |last, vendor|
      it "keeps a card that does not say so from fitting: “#{last}”, vendor “#{vendor}”" do
        cards("【PRE-ORDER】#{vendor.delete_suffix(' EX')} Mira")

        expect(answer(older_product(1, "Made-up Saga - Mira | #{last}", vendor: vendor))).to eq(%w[not_clear near_cards])
      end
    end

    [ [ "by Nimbus Studio with LED", "Nimbus Studio" ], [ "by Nimbus Studio", "Nimbus Studi" ], [ "by Nimbus Studio", "by Nimbus Studio" ], [ "by Vale Studio", "Nimbus Studio" ] ].each do |last, vendor|
      it "says nothing of the figure: “#{last}”, vendor “#{vendor}”" do
        cards("【PRE-ORDER】Nimbus Studio Mira")

        expect(answer(older_product(1, "Made-up Saga - Mira | #{last}", vendor: vendor))).to eq(%w[still_listed one_card])
      end
    end
  end

  describe "still listed" do
    it "names the card, and shows it as the one candidate" do
      card, = cards("【PRE-ORDER】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Nimbus Studio 1:6 Tavi")

      expect(verdict(older_product(1, MIRA))).to have_attributes(klass: "still_listed", by: "code", decided?: false, fitting: [ card.external_id ], decision: nil, others: [], unseen: [])
      expect(verdict(older_product(1, MIRA)).card.external_id).to eq(card.external_id)
      expect(verdict(older_product(1, MIRA)).candidates.map(&:external_id)).to eq([ card.external_id ])
    end

    it "shows the near cards that do not fit beside it, and none where a person chose the card" do
      card, more, = cards("【PRE-ORDER】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Nimbus Studio 1:6 Mira 2.0", "【PRE-ORDER】Nimbus Studio 1:6 米拉")
      product = older_product(1, MIRA)

      expect(verdict(product).then { |found| [ found.card.external_id, found.beside.map(&:external_id) ] }).to eq([ card.external_id, [ more.external_id ] ])
      choose(product, more, candidates: CatalogCard.all)
      expect(verdict(product)).to have_attributes(klass: "still_listed", by: "person", beside: [])
      expect(verdict(older_product(2, "Made-up Saga - Mira Vale | by Nimbus Studio"))).to have_attributes(reason: "near_cards", beside: [])
    end

    it "says as which studio a product was compared whose vendor is not the studio its title names" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Mira")
      mine = older_product(1, MIRA, vendor: "Our Own Shop")

      expect(verdict(mine)).to have_attributes(klass: "still_listed", compared_as: "Nimbus Studio")
      expect([ verdict(older_product(2, MIRA)), verdict(older_product(3, MIRA, vendor: "")), verdict(older_product(4, "Made-up Saga - Mira | by Vale", vendor: "Our Own Shop")),
               verdict(older_product(5, "Made-up Saga - Mira | Nimbus Studio")) ].map(&:compared_as)).to all(be_nil)
      # And it has the card as any other product of that studio would.
      expect(answer(older_product(2, MIRA), mine)).to eq(%w[not_clear card_for_several])
    end

    it "is said of a card that repeats a franchise of several words, unless a figure's whole name is the same" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Hollow Kingdoms Mira")
      mira = older_product(1, "Hollow Kingdoms - Mira | by Nimbus Studio")

      expect(answer(mira, older_product(2, "Hollow Kingdoms - Hollow Kingdoms Rook | by Other Works", vendor: "Other Works"))).to eq(%w[still_listed one_card])
      expect(answer(mira, older_product(2, "Hollow Kingdoms - HollowKingdoms | by Other Works", vendor: "Other Works"))).to eq(%w[not_clear near_cards])
      franchise = Franchises::Directory.new.register(name: "Hollow Kingdoms", origin: "manual")
      franchise.characters.create!(name: "Kingdoms Rook", name_key: Imports::Names.person_key("Kingdoms Rook"), origin: "manual")
      expect(answer(mira)).to eq(%w[still_listed one_card])
      franchise.characters.create!(name: "Hollow Kingdoms", name_key: Imports::Names.person_key("Hollow Kingdoms"), origin: "manual")
      expect(answer(mira)).to eq(%w[not_clear near_cards])
    end

    it "counts a franchise as one word where the rest of it is glue: its word may be the hero's" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 The Orrin Tavi")
      tavi = older_product(1, "The Orrin - Tavi | by Nimbus Studio")

      expect(answer(tavi)).to eq(%w[still_listed one_card])
      expect(answer(tavi, older_product(2, "The Orrin - Orrin Vale | by Other Works", vendor: "Other Works"))).to eq(%w[not_clear near_cards])
    end

    it "is not said where the card fits another product of the shop as well, whatever that product is" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Mira")
      one = older_product(1, MIRA)

      [ older_product(2, "Made-up Saga - Mira | by Nimbus Studio"), older_product(2, MIRA, kept: true), older_product(2, MIRA, linked: true) ].each do |twin|
        found = verdict(one, twin)
        expect([ found.klass, found.reason, found.others ]).to eq([ "not_clear", "card_for_several", [ twin ] ])
      end
      expect(classes(one, older_product(2, MIRA)).counts).to include("not_clear" => 2, "still_listed" => 0)
      expect(answer(one, older_product(2, "Made-up Saga - Mira 2.0 | by Nimbus Studio"))).to eq(%w[still_listed one_card])
    end

    it "is not said of a card that repeats a franchise named like its hero: it may show two figures" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Orrin Tavi")
      tavi = older_product(1, "Orrin - Tavi | by Nimbus Studio")
      expect(answer(tavi)).to eq(%w[still_listed one_card])

      # The hero is a figure of another product of the shop, whoever its studio is and whether the import knows it.
      expect(answer(tavi, older_product(2, "ORRIN - Orrin Vale | by Other Works", vendor: "Other Works", linked: true))).to eq(%w[not_clear near_cards])
      expect(answer(tavi, older_product(2, "Made-up Saga - Orrin | by Other Works", vendor: "Other Works"))).to eq(%w[still_listed one_card])

      # Or a character of the franchise in the directory.
      franchise = Franchises::Directory.new.register(name: "Orrin", origin: "manual")
      expect(answer(tavi)).to eq(%w[still_listed one_card])
      franchise.characters.create!(name: "Orrin Vale", name_key: Imports::Names.person_key("Orrin Vale"), origin: "manual")
      expect(answer(tavi)).to eq(%w[not_clear near_cards])
    end

    it "is not said where the import linked the card's listing to a product of the shop" do
      card, = cards("【PRE-ORDER】Nimbus Studio 1:6 Mira")

      expect(answer(older_product(1, MIRA), linked: { card.external_id => true })).to eq(%w[not_clear card_taken])
      expect(answer(older_product(1, MIRA), linked: { "another" => true })).to eq(%w[still_listed one_card])
    end

    it "reads the listings the import linked from the database: those of this supplier that have a product in the shop" do
      card, other = cards("【PRE-ORDER】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Nimbus Studio 1:6 Tavi")
      stocked_product(listing: { supplier: supplier, external_id: card.external_id })
      create(:prepared_product, supplier_product: create(:product, supplier: supplier, external_id: other.external_id))
      stocked_product(skus: [ "another-figure" ], listing: { supplier: create(:supplier), external_id: other.external_id })

      expect(answer(older_product(1, MIRA))).to eq(%w[not_clear card_taken])
      expect(answer(older_product(2, "Made-up Saga - Tavi | by Nimbus Studio"))).to eq(%w[still_listed one_card])
    end

    it "is not said where a person chose the card for another product" do
      card, = cards("【PRE-ORDER】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Nimbus Studio Mira Deluxe")
      other = older_product(2, "Made-up Saga - Mira Deluxe | by Nimbus Studio")
      choose(other, card, candidates: CatalogCard.all)
      CatalogCard.find_by(title: "【PRE-ORDER】Nimbus Studio Mira Deluxe").update!(last_seen_at: before.completed_at)

      expect(answer(older_product(1, MIRA), other)).to eq(%w[not_clear card_taken])
    end
  end

  describe "the listings the hourly synchronisation met" do
    let(:product) { older_product(1, MIRA) }
    let(:title) { "【IN-STOCK】Nimbus Studio 1:6 Mira" }
    def listing(title, id: "900", seen: 1.hour.ago, **options) = create(:product, supplier: supplier, external_id: id, original_title: title, first_seen_at: 5.days.ago, last_seen_at: seen, **options)

    before { cards("【PRE-ORDER】Nimbus Studio 1:6 Tavi") }

    it "count beside the cards: a listing that came back since the last walk is not gone" do
      expect(answer(product)).to eq(%w[no_longer_listed no_card])

      found = listing(title, source_url: "https://supplier.example/mira/", thumbnail_url: "https://cdn.example.com/made-up/mira.jpg")
      expect(answer(product)).to eq(%w[still_listed one_card])
      expect(verdict(product).card).to have_attributes(external_id: "900", title: title, url: found.source_url, thumbnail_url: found.thumbnail_url, last_seen_at: found.last_seen_at, kind: nil, button: nil)
    end

    it "do not count where they were last seen before the older walk, or where their page is gone" do
      met = listing(title, seen: older.started_at - 1.second)
      expect(answer(product)).to eq(%w[no_longer_listed no_card])

      met.update!(last_seen_at: 1.hour.ago, delisted_at: 30.minutes.ago)
      expect(answer(product)).to eq(%w[no_longer_listed no_card])
    end

    it "say of a card when it was last seen, whichever saw it later" do
      card = catalogue_card(title, id: 900, walk: older)
      expect(answer(product)).to eq(%w[not_clear card_missed])

      met = listing("Another title", seen: 1.hour.ago)
      expect(answer(product)).to eq(%w[still_listed one_card])
      expect(verdict(product).card).to have_attributes(title: title, last_seen_at: met.last_seen_at)

      met.update!(last_seen_at: 10.days.ago)
      expect(verdict(product)).to have_attributes(reason: "card_missed")
      card.update!(last_seen_at: newer.started_at)
      expect(answer(product)).to eq(%w[still_listed one_card])
    end

    it "say that a card may be gone where the supplier's page of it was found gone after it was seen" do
      card = catalogue_card(title, id: 900, walk: newer)
      met = listing(title, seen: 2.days.ago, delisted_at: card.last_seen_at + 1.hour)
      expect(answer(product)).to eq(%w[not_clear card_missed])

      met.update!(delisted_at: card.last_seen_at)
      expect(answer(product)).to eq(%w[still_listed one_card])
    end

    it "count again once the catalogue showed them after their page was found gone, also without a card" do
      met = listing(title, seen: 1.hour.ago, delisted_at: 20.days.ago)
      expect(answer(product)).to eq(%w[still_listed one_card])

      met.update!(delisted_at: 30.minutes.ago)
      expect(answer(product)).to eq(%w[no_longer_listed no_card])
    end

    it "leave a doubt where only their page could be read since the older walk began, with a card or without" do
      met = listing(title, seen: 40.days.ago, last_scraped_at: older.started_at)
      found = verdict(product)
      expect([ found.klass, found.reason, found.candidates.map(&:external_id) ]).to eq([ "not_clear", "card_missed", [ "900" ] ])

      card = catalogue_card(title, id: 900, walk: newer, last_seen_at: 20.days.ago)
      expect(verdict(product)).to have_attributes(klass: "not_clear", reason: "card_missed")

      met.update!(delisted_at: 1.hour.ago)
      expect(answer(product)).to eq(%w[no_longer_listed no_card])
      met.update!(delisted_at: nil, last_scraped_at: older.started_at - 1.second)
      expect(answer(product)).to eq(%w[no_longer_listed no_card])
      card.update!(last_seen_at: 1.day.ago)
      expect(answer(product)).to eq(%w[still_listed one_card])
    end

    it "say that only the page was read: neither walk nor the synchronisation met the listing" do
      met = listing(title, seen: 40.days.ago, last_scraped_at: 1.hour.ago)
      catalogue = classes(product).catalogue
      expect([ catalogue.page_only?(catalogue.card("900")), catalogue.card("900").page_read_at ]).to eq([ true, met.last_scraped_at ])

      met.update!(last_seen_at: older.started_at)
      classes(product).catalogue.then { |now| expect(now.page_only?(now.card("900"))).to be(false) }
    end

    it "still tell how the supplier spells a studio once their page is gone, and are another supplier's where they are" do
      product = older_product(2, "Made-up Saga - Mira | by Sunken Works", vendor: "Sunken Works")
      create(:product, supplier: create(:supplier), external_id: "901", original_title: "Sunken Works 1:6 Vale", last_seen_at: 1.hour.ago)
      expect(answer(product)).to eq(%w[not_clear studio_unknown])

      listing("Sunken Works 1:6 Vale", id: "902", delisted_at: 1.hour.ago)
      expect(answer(product)).to eq(%w[no_longer_listed no_card])
    end
  end

  it "takes what stands before the name for a franchise the directory knows, under any spelling: a card of it alone may sell its figures as options" do
    tavi, saga = cards("【PRE-ORDER】Nimbus Studio 1:6 Tavi", "【PRE-ORDER】Nimbus Studio 1:6 Made-up Saga")
    expect(answer(older_product(1, MIRA))).to eq(%w[not_clear title_order])

    Franchises::Directory.new.register(name: "Made Up Saga", origin: "manual")
    expect(verdict(older_product(1, MIRA))).to have_attributes(klass: "not_clear", reason: "franchise_card", card: nil, fitting: [])
    expect(verdict(older_product(1, MIRA)).candidates.map(&:external_id)).to eq([ saga.external_id ])

    saga.update!(title: tavi.title)
    expect(answer(older_product(1, MIRA))).to eq(%w[no_longer_listed no_card])
  end

  it "names the reason that says most where several cards leave a doubt, shows them after the near ones, and says what the title has before its name" do
    cards("【PRE-ORDER】Nimbus Studio 1:6 米拉", "【PRE-ORDER】Nimbvs Studio Orrin", "【PRE-ORDER】Nimbus Studio 1:6 Orren", "【PRE-ORDER】Nimbus Studio Made-up Saga")
    product = older_product(1, "Made-up Saga - Orrin | by Nimbus Studio")

    expect(verdict(product)).to have_attributes(reason: "name_alike", franchise: "Made-up Saga", fitting: [])
    expect(verdict(product).candidates.map(&:title)).to eq([ "【PRE-ORDER】Nimbus Studio 1:6 Orren", "【PRE-ORDER】Nimbus Studio 1:6 米拉", "【PRE-ORDER】Nimbus Studio Made-up Saga", "【PRE-ORDER】Nimbvs Studio Orrin" ])
    cards("【PRE-ORDER】Nimbus Studio 1:6 Orrin 2.0")
    expect(verdict(product).then { |found| [ found.reason, found.candidates.size, found.candidates.first.title ] }).to eq([ "near_cards", 5, "【PRE-ORDER】Nimbus Studio 1:6 Orrin 2.0" ])
  end

  describe "a card whose studio cannot be read" do
    it "is a doubt about no product and ends no decision, and is named for a person" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Tavi")
      one, two = older_product(1, MIRA), older_product(2, "Made-up Saga - Orrin | by Nimbus Studio")
      decide(two, "none")
      strange = cards("【预定】米拉 1:6", nil)
      cards({ "【预定】雷姆" => :before })

      found = classes(one, two)
      expect([ found[one.id].reason, found[two.id].klass, found[two.id].reason ]).to eq(%w[no_card no_longer_listed decided])
      expect(found.unreadable.map(&:external_id)).to eq(strange.map(&:external_id))
    end

    it "is one of a studio where that studio's name follows" do
      cards("【预定】米拉 Nimbus Studio 1:6", "【预定】米拉 Other Works")

      expect(classes(older_product(1, MIRA)).unreadable.map(&:title)).to eq([ "【预定】米拉 Other Works" ])
    end

    it "is named by nothing without a basis" do
      cards("【预定】米拉")
      older.update_columns(cards_not_kept: 1)

      expect(classes(older_product(1, MIRA)).unreadable).to eq([])
    end
  end

  describe "who has a card" do
    it "is the product a person chose it for, or the one the import linked it to, by its title in the reading; nobody else" do
      deluxe, beach = cards("【PRE-ORDER】Nimbus Studio 1:6 Mira Deluxe", "【PRE-ORDER】Nimbus Studio Beach Mira")
      one, two = older_product(1, MIRA), older_product(2, "Made-up Saga - Mira Deluxe | by Nimbus Studio")
      choose(two, deluxe, candidates: [ deluxe, beach ])
      kept = older_product(3, "Made-up Saga - Kept | by Nimbus Studio", linked: true)
      found = classes(one, two, kept, linked: { beach.external_id => kept.id, "77" => "gid://shopify/Product/77" })

      mine = ->(product, id) { found.owner(found.catalogue.card(id), product)&.to_h }
      expect(mine.(one, deluxe.external_id)).to eq(id: two.id, title: two.title, by: "person")
      expect(mine.(two, deluxe.external_id)).to be_nil
      expect(mine.(one, beach.external_id)).to eq(id: kept.id, title: kept.title, by: "import")
      expect(found[one.id].owner(found.catalogue.card(deluxe.external_id)).title).to eq(two.title)
      expect(classes(one, linked: { beach.external_id => "gid://shopify/Product/77" })[one.id].then { |verdict| verdict.owner(verdict.candidates.last)&.title }).to be_nil
    end
  end

  it "finds the other product a card fits by a studio of several words too" do
    cards("【PRE-ORDER】Ling Vale Studio 1:6 Mira")
    one, two = %w[Night Dawn].each_with_index.map { |saga, index| older_product(index + 1, "#{saga} Saga - Mira | by Ling Vale Studio", vendor: "Ling Vale Studio") }

    expect(classes(one, two)[one.id]).to have_attributes(reason: "card_for_several", others: [ two ])
  end

  it "gives one product the same class whether it is asked for alone or with all" do
    cards("【PRE-ORDER】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Nimbus Studio 1:6 Tavi 2.0", "【PRE-ORDER】Nimbus Studio 1:6 Orren")
    products = [ older_product(1, MIRA), older_product(2, "Made-up Saga - Mira | by Nimbus Studio"), older_product(3, "Made-up Saga - Tavi | by Nimbus Studio"), older_product(4, "Made-up Saga - Orrin | by Nimbus Studio") ]
    all = classes(*products).verdicts

    expect(all.values.map(&:reason)).to eq(%w[card_for_several card_for_several near_cards name_alike])
    products.each { |product| expect(classes(*products)[product.id]).to have_attributes(reason: all[product.id].reason, others: all[product.id].others, signature: all[product.id].signature) }
    expect(classes(*products)["gid://shopify/Product/99"]).to be_nil
  end

  describe "no longer listed" do
    it "is said of nothing without two complete walks of the last 30 days" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Tavi")
      product = older_product(1, MIRA, first_read_at: 60.days.ago)
      expect(answer(product)).to eq(%w[no_longer_listed no_card])

      newer.update_columns(status: "open", completed_at: nil)
      expect(answer(product)).to eq(%w[not_clear no_basis])

      newer.update_columns(status: "complete", completed_at: newer.started_at + 5.hours)
      travel_to(older.completed_at + 30.days + 1.second)
      expect(answer(product)).to eq(%w[not_clear no_basis])
      travel_to(older.completed_at + 30.days - 1.second)
      expect(answer(product)).to eq(%w[no_longer_listed no_card])
    end

    it "is not said of a product the shop's reading first found after the older walk began: its listing may be newer than the walks" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Tavi")

      expect(answer(older_product(1, MIRA, first_read_at: older.started_at - 1.second))).to eq(%w[no_longer_listed no_card])
      expect(answer(older_product(1, MIRA, first_read_at: older.started_at))).to eq(%w[not_clear new_in_shop])
      expect(answer(older_product(1, MIRA, first_read_at: 1.hour.ago))).to eq(%w[not_clear new_in_shop])
      expect(answer(older_product(1, MIRA, first_read_at: nil))).to eq(%w[not_clear new_in_shop])
    end

    it "is not said while an unfinished walk has seen a card that is near" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Tavi")
      expect(answer(older_product(1, MIRA))).to eq(%w[no_longer_listed no_card])

      catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 Mira Deluxe", id: 900, walk: create(:catalog_walk, supplier: supplier, started_at: 2.hours.ago))
      expect(answer(older_product(1, MIRA))).to eq(%w[not_clear near_cards])
    end

    it "shows no candidate" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Tavi")

      expect(verdict(older_product(1, MIRA))).to have_attributes(klass: "no_longer_listed", by: "code", candidates: [], card: nil, basis: true)
    end
  end

  describe "not clear" do
    it "shows the cards that are near, those that fit first, then by their titles" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Mira Deluxe", "【PRE-ORDER】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Nimbus Studio Beach Mira", "【PRE-ORDER】Nimbus Studio 1:6 Tavi")
      found = verdict(older_product(1, MIRA))

      expect(found.candidates.map(&:title)).to eq([ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Nimbus Studio 1:6 Mira Deluxe", "【PRE-ORDER】Nimbus Studio Beach Mira" ])
      expect(found.fitting).to eq([ found.candidates.first.external_id ])
    end

    it "shows the cards of the vendor and of the studio the title names where the two differ, and of each studio of a collaboration" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Our Own Shop Mira", "【PRE-ORDER】Vale Studio Mira Deluxe")

      expect(verdict(older_product(1, MIRA, vendor: "Our Own Shop")).candidates.map(&:title)).to eq([ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Our Own Shop Mira" ])
      expect(verdict(older_product(2, "Made-up Saga - Mira | by Nimbus × Vale Studio", vendor: "Nimbus × Vale Studio")).candidates.size).to eq(2)
    end

    it "is everything without a basis, with no candidate, and says so" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Mira")
      older.update_columns(cards_not_kept: 1)

      expect(verdict(older_product(1, MIRA))).to have_attributes(klass: "not_clear", reason: "no_basis", basis: false, candidates: [], fitting: [])
    end

    it "is everything where no supplier's catalogue can be compared with" do
      found = described_class.new([ older_product(1, MIRA) ], catalogue: OlderProducts::Catalogue.new(nil))

      expect(found.counts).to eq("still_listed" => 0, "no_longer_listed" => 0, "not_clear" => 1, "left_out" => 0, "not_suppliers" => 0)
      expect(found.reasons).to eq("no_basis" => 1)
    end
  end

  describe "which products are compared" do
    it "leaves out a product the import keeps a variant of, and one it linked to a listing" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Tavi")
      found = classes(older_product(1, MIRA), older_product(2, MIRA, kept: true), older_product(3, MIRA, linked: true), older_product(4, MIRA, kept: true, linked: true))

      expect(found.verdicts.keys).to eq([ "gid://shopify/Product/1" ])
      expect([ found["gid://shopify/Product/2"], found.known_to_import ]).to eq([ nil, 1 ])
      expect(found.counts.values.sum).to eq(1)
    end

    it "gives every compared product exactly one class" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Nimbus Studio 1:6 Tavi 2.0")
      products = [ older_product(1, MIRA), older_product(2, "Made-up Saga - Tavi | by Nimbus Studio"), older_product(3, "Made-up Saga - Orrin | by Nimbus Studio"),
                   older_product(4, "Made-up Saga - Vale | by Other Works", vendor: "Other Works"), older_product(5, "Made-up Saga - Kal | by Nimbus Studio") ]
      VendorDecision.create!(vendor: "Other Works", not_suppliers: true, decided_by: "anna@example.com")
      decide(products.last, "left_out")
      found = classes(*products)

      expect(found.counts).to eq("still_listed" => 1, "no_longer_listed" => 1, "not_clear" => 1, "left_out" => 1, "not_suppliers" => 1)
      expect(described_class::CLASSES.flat_map { |klass| found.ids(klass) }.sort).to eq(products.map(&:id))
      expect(found.ids("not_clear")).to eq([ "gid://shopify/Product/2" ])
      expect([ found.ids_for("near_cards"), found.ids_for("no_card"), found.reasons ]).to eq([ [ "gid://shopify/Product/2" ], [ "gid://shopify/Product/3" ], { "near_cards" => 1 } ])
    end
  end

  describe "a vendor that is not this supplier's" do
    it "takes its products out of every other class, by the vendor as the shop writes it, until the word is taken back" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Mira")
      product = older_product(1, MIRA)
      word = VendorDecision.create!(vendor: "Nimbus Studio", not_suppliers: true, decided_by: "anna@example.com")

      expect(verdict(product)).to have_attributes(klass: "not_suppliers", reason: "vendor", by: "person", vendor_decision: word, candidates: [])
      expect(answer(older_product(2, "Made-up Saga - Tavi | by Nimbus Studios", vendor: "Nimbus Studios"))).to eq(%w[no_longer_listed no_card])

      VendorDecision.create!(vendor: "Nimbus Studio", not_suppliers: false, decided_by: "ben@example.com")
      expect(answer(product)).to eq(%w[still_listed one_card])
    end

    it "comes before a word about the product" do
      product = older_product(1, MIRA)
      decide(product, "left_out")
      VendorDecision.create!(vendor: "Nimbus Studio", not_suppliers: true, decided_by: "anna@example.com")

      expect(answer(product)).to eq(%w[not_suppliers vendor])
    end
  end

  # A person's further words about a vendor (#162). What sets a stock to 0 is "no longer listed": each case where the word must not lead there has an example.
  describe "a vendor of whose studio the supplier lists nothing, as a person said" do
    let(:vale) { older_product(1, "Made-up Saga - Mira | 1:6 Resin Statue | by Other Works", vendor: "Other Works") }

    # The word, said of these products.
    def nothing_of(*products, by: "anna@example.com", at: Time.current)
      VendorDecision.create!(vendor: products.first.vendor, word: "nothing_listed", products: products.map { |product| { "id" => product.id, "title" => product.title } }, decided_by: by, created_at: at)
    end

    it "makes the products it was said of “no longer listed”, by a person, and none that was not among them" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Tavi")
      later = older_product(2, "Made-up Saga - Tavi | by Other Works", vendor: "Other Works")
      expect(answer(vale)).to eq(%w[not_clear studio_unknown])
      word = nothing_of(vale)

      expect(verdict(vale, later)).to have_attributes(klass: "no_longer_listed", reason: "nothing_listed", by: "person", vendor_decision: word, decision: nil, candidates: [], nothing_listed_ended: nil)
      expect(verdict(later, vale)).to have_attributes(klass: "not_clear", reason: "studio_unknown", by: "code", vendor_decision: word, nothing_listed_ended: :not_shown)
      expect(answer(vale.with(id: "gid://shopify/Product/3", vendor: "Other Work"))).to eq(%w[not_clear studio_differs])
      expect(answer(vale.with(title: "Made-up Saga - Mira 2.0 | by Other Works"))).to eq(%w[no_longer_listed nothing_listed])
    end

    # A card of the catalogue => why the product is not clear, with the word as without it.
    {
      "【PRE-ORDER】Other Works 1:6 Mira 2.0" => "near_cards", "【PRE-ORDER】Other Works 1:4 Mira" => "near_cards", "【Early Bird】OtherWorks Mira & Tavi" => "near_cards",
      "【PRE-ORDER】Other Works 1:6 Mirra" => "name_alike", "【PRE-ORDER】Other Work 1:6 Mira" => "studio_alike", "【PRE-ORDER】Vale × Other Works 1:6 Mira" => "studio_alike",
      "【PRE-ORDER】Other Works 1:6 Made-up Saga" => "title_order", "【PRE-ORDER】Other Works 米拉" => "unnamed_card"
    }.each do |card, reason|
      it "says nothing past the card “#{card}”, whether it was there before the word or came after it" do
        cards(card)
        nothing_of(vale)
        expect(answer(vale)).to eq([ "not_clear", reason ])

        VendorDecision.delete_all
        nothing_of(vale, at: 10.days.ago)
        expect(verdict(vale)).to have_attributes(klass: "not_clear", reason: reason, by: "code")
      end
    end

    it "says nothing past a card with the franchise alone, nor of a listing that fits: that one is still listed" do
      nothing_of(vale)
      card, = cards("【PRE-ORDER】Other Works 1:6 Made-up Saga")
      expect(answer(vale, franchises: { Imports::Names.title_key("Made-up Saga") => [ "Mira" ] })).to eq(%w[not_clear franchise_card])

      card.update!(title: "【PRE-ORDER】Other Works 1:6 Mira")
      expect(answer(vale)).to eq(%w[still_listed one_card])
    end

    it "is not asked of a product whose title names no studio or another one, and not of one without a vendor" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Tavi")
      other = [ older_product(2, "Made-up Saga - Mira | Limited", vendor: "Other Works"), older_product(3, "Made-up Saga - Mira | by Third Works", vendor: "Other Works"),
                older_product(4, "Made-up Saga - Mira | by Nimbus Studio", vendor: "Other Works") ]
      nothing_of(vale, *other)

      expect(other.map { |product| answer(product, vale) }).to eq([ %w[not_clear title_form], %w[not_clear studio_differs], %w[not_clear studio_differs] ])
    end

    # A card that appears after the word and names no figure like the product's: the studio is on the catalogue then.
    {
      "【PRE-ORDER】Other Works 1:6 Orrin" => %w[no_longer_listed no_card], "【PRE-ODRER】OTHER-WORKS Studio 1:6 Orrin" => %w[no_longer_listed no_card], "【IN-STOCK】OtherWorks Orrin" => %w[no_longer_listed no_card],
      "【PRE-ORDER】Other Work Studio 1:6 Orrin" => %w[not_clear studio_unknown], "【PRE-ORDER】Vale × Other Works 1:6 Orrin" => %w[not_clear studio_unknown],
      "【PRE-ORDER】Other Work Orrin" => %w[not_clear studio_unknown]
    }.each do |card, expected|
      it "no longer counts once the catalogue shows “#{card}”: #{expected.last}, by the code" do
        nothing_of(vale, at: 10.days.ago)
        cards("【PRE-ORDER】Nimbus Studio 1:6 Orrin")
        expect(answer(vale)).to eq(%w[no_longer_listed nothing_listed])

        cards(card)
        expect(verdict(vale)).to have_attributes(klass: expected.first, reason: expected.last, by: "code")
        expect(verdict(vale).nothing_listed_ended).to have_attributes(title: card) if expected.last == "studio_unknown"
      end
    end

    # The studio stands behind the figure, or beside a studio the catalogue had: no studio of that name is on the list of studios.
    [ "【PRE-ORDER】Made-up Saga Orrin 1:6 Other Works Studio", "【PRE-ORDER】Orrin 1:6 × Other Works", "【PRE-ORDER】Nimbus Studio × Other Works 1:6 Kal", "【PRE-ORDER】Orrin by Other Works 1:4" ].each do |card|
      it "no longer counts once the catalogue shows “#{card}”, wherever the studio stands on it" do
        cards({ "【PRE-ORDER】Nimbus Studio 1:6 Orrin" => :before })
        nothing_of(vale, at: 10.days.ago)
        expect(answer(vale)).to eq(%w[no_longer_listed nothing_listed])

        cards(card)
        expect(verdict(vale)).to have_attributes(klass: "not_clear", reason: "studio_unknown", nothing_listed_ended: have_attributes(title: card))
      end
    end

    it "names the listing that ended it, or that may be of the studio, before it is said again" do
      second = older_product(2, "Made-up Saga - Kal | by Other Works", vendor: "Other Works")
      cards({ "【PRE-ORDER】Nimbus Studio 1:6 Orrin" => :before })
      like = ->(product) { classes(vale, second).listing_like(product)&.title }
      expect(like.(vale)).to be_nil

      nothing_of(vale, at: 10.days.ago)
      cards("【PRE-ORDER】Other Work Studio 1:6 Orrin")
      expect([ like.(vale), like.(second) ]).to eq([ "【PRE-ORDER】Other Work Studio 1:6 Orrin" ] * 2)

      VendorDecision.create!(vendor: "Other Works", word: "taken_back", decided_by: "ben@example.com")
      expect(like.(vale)).to eq("【PRE-ORDER】Other Work Studio 1:6 Orrin")

      nothing_of(vale)
      expect([ like.(vale), like.(second) ]).to eq([ nil, "【PRE-ORDER】Other Work Studio 1:6 Orrin" ])
      expect(answer(vale, second)).to eq(%w[no_longer_listed nothing_listed])

      VendorDecision.delete_all
      expect(like.(vale)).to be_nil
      cards({ "【PRE-ORDER】Rook 1:6 × Other Works" => :before })
      CatalogCard.last.update!(last_seen_at: newer.completed_at)
      expect(like.(vale)).to eq("【PRE-ORDER】Rook 1:6 × Other Works")
    end

    it "does not count past a listing of a studio the vendor was once said to be" do
      cards({ "【PRE-ORDER】Nimbus Studio 1:6 Tavi" => :before })
      VendorDecision.create!(vendor: "Other Works", word: "known_as", known_as: "Nimbus Studio", decided_by: "anna@example.com", created_at: 12.days.ago)
      nothing_of(vale, at: 10.days.ago)
      expect(answer(vale)).to eq(%w[no_longer_listed nothing_listed])

      card, = cards("【PRE-ORDER】Nimbus Studio 1:6 Mira")
      expect(verdict(vale)).to have_attributes(klass: "not_clear", reason: "studio_unknown", nothing_listed_ended: have_attributes(external_id: card.external_id), candidates: [ have_attributes(external_id: card.external_id) ])
    end

    it "reads the studio's name of each card once, however many vendors it was said of" do
      products = (1..6).map { |number| older_product(number, "Made-up Saga - Mira | by Unheard#{number} Works", vendor: "Unheard#{number} Works") }
      products.each_with_index { |product, index| nothing_of(product, at: (10 - index).days.ago) }
      shown = cards(*(1..5).map { |number| "【PRE-ORDER】Nimbus#{number} Studio 1:6 Orrin" }, "【PRE-ORDER】Nameless Orrin")
      allow(OlderProducts::Fit).to receive(:studio_name).and_call_original

      expect(classes(*products).counts["no_longer_listed"]).to eq(6)
      # Once for the studio's key, once for its name.
      expect(OlderProducts::Fit).to have_received(:studio_name).at_most(2 * shown.size).times
    end

    it "counts beside a studio written alike that the catalogue had when it was said, whatever that one lists later that is not near" do
      cards({ "【PRE-ORDER】Other Work Studio 1:6 Orrin" => :before })
      nothing_of(vale, at: 10.days.ago)
      cards("【PRE-ORDER】Other Work Studio 1:6 Kal")

      expect(answer(vale)).to eq(%w[no_longer_listed nothing_listed])
    end

    it "asks each part of a collaboration: one the catalogue had is no news, one that appears is" do
      both = older_product(1, "Made-up Saga - Mira | by Other Works × Third Works", vendor: "Other Works × Third Works")
      cards({ "【PRE-ORDER】Other Works 1:6 Orrin" => :before })
      nothing_of(both, at: 10.days.ago)
      cards("【PRE-ORDER】Other Works 1:6 Kal")
      expect(answer(both)).to eq(%w[no_longer_listed nothing_listed])

      cards("【PRE-ORDER】Third Works Kal")
      expect(verdict(both)).to have_attributes(klass: "not_clear", reason: "studio_unknown", nothing_listed_ended: have_attributes(title: "【PRE-ORDER】Third Works Kal"))
    end

    it "says nothing without a basis, and counts again with the next" do
      nothing_of(vale)
      older.update_columns(cards_not_kept: 1)
      expect(answer(vale)).to eq(%w[not_clear no_basis])

      older.update_columns(cards_not_kept: 0)
      expect(answer(vale)).to eq(%w[no_longer_listed nothing_listed])
    end

    it "comes after a word about the product, also one that no longer counts" do
      nothing_of(vale)
      decide(vale, "left_out")
      expect(answer(vale)).to eq(%w[left_out left_out])

      decide(vale.with(title: "Made-up Saga - Tavi | by Other Works"), "none")
      expect(answer(vale)).to eq(%w[not_clear title_changed])

      decide(vale, "taken_back")
      expect(answer(vale)).to eq(%w[no_longer_listed nothing_listed])
    end

    it "ends with the word that takes it back, and changes the signature of the product" do
      before = verdict(vale).signature
      nothing_of(vale)
      said = verdict(vale).signature
      VendorDecision.create!(vendor: "Other Works", word: "taken_back", decided_by: "ben@example.com")

      expect(answer(vale)).to eq(%w[not_clear studio_unknown])
      expect([ before == said, verdict(vale).signature == before, verdict(vale).vendor_decision ]).to eq([ false, true, nil ])
    end
  end

  describe "a vendor that is another studio at the supplier, as a person said" do
    # The vendor "Nimbuz Collectibles" of the shop is "Nimbus Studio" at the supplier; the code sees no likeness between "Zephyr Works" and it.
    def known_as(vendor = "Zephyr Works", studio: "Nimbus Studio", at: Time.current) = VendorDecision.create!(vendor: vendor, word: "known_as", known_as: studio, decided_by: "anna@example.com", created_at: at)
    def of(title, id: 1, vendor: "Zephyr Works") = older_product(id, "Made-up Saga - #{title}", vendor: vendor)

    # [ what, the shop's title after the franchise, the cards of the catalogue, the class, the reason ]: each rule as it holds for a vendor the catalogue knows.
    [
      [ "one card fits", "Mira | 1:6 Resin Statue | by Zephyr Works", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira" ], "still_listed", "one_card" ],
      [ "the title names the supplier's name", "Mira | 1:6 Resin Statue | by Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira" ], "still_listed", "one_card" ],
      [ "the title's last part has no “by”", "Mira | 1:6 Resin Statue | Zephyr Works", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira" ], "still_listed", "one_card" ],
      [ "with LED, a misspelt tag, and the franchise on the card", "Mira | 1:6 Resin Statue | by Zephyr Works", [ "【PRE-ODRER】Nimbus 1:6 Made-up Saga Mira with LED" ], "still_listed", "one_card" ],
      [ "a pre-order and its in-stock listing", "Mira | by Zephyr Works", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "【IN-STOCK】Nimbus Studio 1:6 Mira" ], "still_listed", "in_stock_first" ],
      [ "two pre-orders", "Mira | by Zephyr Works", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Nimbus Studio 1:4 Mira" ], "not_clear", "several_cards" ],
      [ "a card that says more", "Mira | by Zephyr Works", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira 2.0" ], "not_clear", "near_cards" ],
      [ "another scale", "Mira | 1:6 | by Zephyr Works", [ "【PRE-ORDER】Nimbus Studio 1:4 Mira" ], "not_clear", "near_cards" ],
      [ "an edition after the studio", "Mira | by Zephyr Works (EX Version)", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira" ], "not_clear", "near_cards" ],
      [ "an edition after the supplier's name", "Mira | by Nimbus Studio EX", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira" ], "not_clear", "near_cards" ],
      [ "a name written almost the same", "Mira | by Zephyr Works", [ "【PRE-ORDER】Nimbus Studio 1:6 Mirra" ], "not_clear", "name_alike" ],
      [ "a card with the franchise alone", "Mira | by Zephyr Works", [ "【PRE-ORDER】Nimbus Studio 1:6 Made-up Saga" ], "not_clear", "title_order" ],
      [ "a card of a studio written almost like the supplier's", "Mira | by Zephyr Works", [ "【PRE-ORDER】Nimbus Studio Tavi", "【PRE-ORDER】Nimbuz Studio 1:6 Mira" ], "not_clear", "studio_alike" ],
      [ "a card of the vendor's own name", "Mira | by Zephyr Works", [ "【PRE-ORDER】Nimbus Studio Tavi", "【PRE-ORDER】Zephyr Works 1:6 Mira" ], "not_clear", "near_cards" ],
      [ "nothing near", "Mira | by Zephyr Works", [ "【PRE-ORDER】Nimbus Studio 1:6 Tavi" ], "not_clear", "not_at_studio" ],
      [ "nothing near, where the catalogue has the vendor's own name too", "Mira | by Zephyr Works", [ "【PRE-ORDER】Nimbus Studio 1:6 Tavi", "【PRE-ORDER】Zephyr Works 1:6 Kal" ], "not_clear", "not_at_studio" ],
      [ "nothing near, and the title names the supplier's name and not the vendor", "Mira | by Nimbus Studio", [ "【PRE-ORDER】Nimbus Studio 1:6 Tavi" ], "not_clear", "not_at_studio" ],
      [ "a third studio in the title the catalogue does not know", "Mira | by Third Works", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira" ], "still_listed", "one_card" ],
      [ "that, and nothing near", "Mira | by Third Works", [ "【PRE-ORDER】Nimbus Studio 1:6 Tavi" ], "not_clear", "not_at_studio" ],
      [ "a third studio in the title the catalogue knows", "Mira | by Third Works", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Third Works 1:6 Tavi" ], "not_clear", "studio_differs" ],
      [ "no studio in the title", "Mira | Limited", [ "【PRE-ORDER】Nimbus Studio 1:6 Mira" ], "not_clear", "title_form" ]
    ].each do |what, title, listed, klass, reason|
      it "goes through every rule: #{what} is #{klass}, #{reason}" do
        cards(*listed)
        known_as

        expect(answer(of(title))).to eq([ klass, reason ])
      end
    end

    # A wrong pick must not set the stock of products nobody looked at to 0.
    it "never leads to “no longer listed” by the code, and a person says so of each product" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Tavi", "【PRE-ORDER】Zephyr Works 1:6 Kal")
      product = of("Mira | by Zephyr Works")
      expect(answer(product)).to eq(%w[no_longer_listed no_card])

      known_as
      expect(verdict(product)).to have_attributes(klass: "not_clear", reason: "not_at_studio", by: "code", known_as: "Nimbus Studio", candidates: [])

      decide(product, "none")
      expect(verdict(product)).to have_attributes(klass: "no_longer_listed", reason: "decided", by: "person")
    end

    it "moves no product towards “no longer listed” that a person decided about before: each word stands, or ends in “not clear”" do
      cards({ "【PRE-ORDER】Zephyr Works 1:6 Mira" => :before }, "【PRE-ORDER】Nimbus Studio 1:6 Mira 2.0", "【PRE-ORDER】Nimbus Studio 1:6 Tavi")
      card = CatalogCard.find_by!(title: "【PRE-ORDER】Zephyr Works 1:6 Mira")
      card.update!(last_seen_at: newer.completed_at, last_seen_walk: newer, last_complete_walk: newer)
      mira, kal, tavi, rook = of("Mira | by Zephyr Works"), of("Kal | by Zephyr Works", id: 2), of("Vale | by Zephyr Works", id: 3), of("Mira | by Zephyr Works", id: 4)
      choose(mira, card, candidates: [ card ], created_at: 2.hours.ago)
      decide(kal, "left_out", created_at: 2.hours.ago)
      decide(tavi, "none", created_at: 2.hours.ago)
      decide(rook, "none", candidates: [ card ], created_at: 2.hours.ago)
      now_said = -> { [ mira, kal, tavi, rook ].map { |product| classes(mira, kal, tavi, rook)[product.id].klass } }
      before = now_said.call
      known_as(at: 1.hour.ago)
      after = now_said.call

      expect(before).to eq(%w[still_listed left_out no_longer_listed no_longer_listed])
      expect(after).to eq(%w[not_clear left_out no_longer_listed not_clear])
    end

    it "takes the vendor's own words for the studio's name, but for one that tells two statues apart" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Mira")
      [ "Nimbus Collectibles", "Nimbus × Vale Studio", "Nimbus EX", "Nimbus Bust Studio" ].each { |vendor| known_as(vendor) }

      expect([ "Nimbus Collectibles", "Nimbus × Vale Studio", "Nimbus EX", "Nimbus Bust Studio" ].map { |vendor| answer(of("Mira | by #{vendor}", vendor: vendor)) })
        .to eq([ %w[still_listed one_card], %w[still_listed one_card], %w[not_clear near_cards], %w[not_clear near_cards] ])
    end

    it "asks the products of both spellings: a card that fits one of each is chosen for neither" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Mira")
      known_as
      ours, theirs = of("Mira | by Zephyr Works"), of("Mira | by Nimbus Studio", id: 2, vendor: "Nimbus Studio")

      expect([ answer(ours, theirs), answer(theirs, ours) ]).to eq([ %w[not_clear card_for_several] ] * 2)
      expect(verdict(ours, theirs).others).to eq([ theirs ])
    end

    it "says what the product was compared as, and by whose word" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Mira")
      word = known_as

      expect(verdict(of("Mira | by Zephyr Works"))).to have_attributes(known_as: "Nimbus Studio", compared_as: nil, vendor_decision: word, by: "code")
      expect(verdict(of("Mira | Limited"))).to have_attributes(known_as: nil, vendor_decision: word)
    end

    it "is in the signature of a product, also where its class and its cards stay the same" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Tavi", "【PRE-ORDER】Zephyr Works 1:6 Mira 2.0")
      before = verdict(of("Mira | by Zephyr Works"))
      known_as
      after = verdict(of("Mira | by Zephyr Works"))

      expect([ after.klass, after.reason, after.candidates.map(&:external_id) ]).to eq([ before.klass, before.reason, before.candidates.map(&:external_id) ])
      expect(after.signature).not_to eq(before.signature)
    end

    it "leaves a card of a studio written almost like the one named in doubt" do
      cards("【PRE-ORDER】Nimbus Art Studio 1:6 Tavi", "【PRE-ORDER】Black Nimbus Works 1:6 Mira")
      known_as(studio: "Nimbus Art Studio")

      expect(answer(of("Mira | by Zephyr Works"))).to eq(%w[not_clear studio_alike])
    end

    it "ends a decision made before it, where the studio has a listing the person was not shown, and leaves one that was made beside it" do
      product = of("Mira | by Zephyr Works")
      directory = { Imports::Names.title_key("Made-up Saga") => [ "Mira" ] }
      card, = cards("【PRE-ORDER】Nimbus Studio 1:6 Made-up Saga", "【PRE-ORDER】Nimbus Studio 1:6 Tavi")
      decide(product, "none", created_at: 2.hours.ago)
      expect(card.created_at).to be < 2.hours.ago
      expect(answer(product, franchises: directory)).to eq(%w[no_longer_listed decided])

      known_as(at: 1.hour.ago)
      expect(answer(product, franchises: directory)).to eq(%w[not_clear new_card])

      decide(product, "none")
      expect(answer(product, franchises: directory)).to eq(%w[no_longer_listed decided])
    end

    # A "none" a listing ended must not come back as "no longer listed" because the word about the vendor went: the listing is there all the same.
    describe "that is changed or taken back after a listing ended a person's “none”" do
      let(:product) { of("Mira | by Zephyr Works") }
      let!(:mira) do
        cards({ "【PRE-ORDER】Nimbus Studio 1:6 Tavi" => :before }, { "【PRE-ORDER】Vale Works 1:6 Tavi" => :before })
        known_as(at: 3.days.ago)
        decide(product, "none", created_at: 2.days.ago)
        expect(answer(product)).to eq(%w[no_longer_listed decided])
        cards("【PRE-ORDER】Nimbus Studio 1:6 Mira").first.tap { expect(answer(product)).to eq(%w[not_clear new_card]) }
      end

      def takes_back(vendor = "Zephyr Works", word: "taken_back", **more) = VendorDecision.create!(vendor: vendor, word: word, decided_by: "ben@example.com", **more)

      {
        "is taken back" => ->(spec) { spec.takes_back },
        "is changed to another studio" => ->(spec) { spec.takes_back(word: "known_as", known_as: "Vale Works") },
        "gives way to “nothing of this studio”" => ->(spec) { spec.takes_back(word: "nothing_listed", products: [ { "id" => spec.product.id, "title" => "A" } ]) },
        "gives way to “not this supplier's”, and that is taken back" => ->(spec) { spec.takes_back(word: "not_suppliers") && spec.takes_back }
      }.each do |what, change|
        it "stays “not clear” where the word #{what}, with the listing beside it" do
          change.call(self)

          expect(verdict(product)).to have_attributes(klass: "not_clear", reason: "new_card", unseen: [ mira.external_id ], unseen_studio: "Nimbus Studio", candidates: [ have_attributes(external_id: mira.external_id) ])
        end
      end

      it "stays “not clear” where the shop writes the vendor with other spaces or signs, which no word is about" do
        expect(verdict(product.with(vendor: "Zephyr-Works"))).to have_attributes(klass: "not_clear", reason: "new_card")
      end

      it "counts again once the person was shown the listing and says it again, whatever becomes of the word then" do
        takes_back
        decide(product, "none", candidates: verdict(product).candidates)
        expect(answer(product)).to eq(%w[no_longer_listed decided])

        known_as
        expect(answer(product)).to eq(%w[no_longer_listed decided])
        takes_back
        expect(answer(product)).to eq(%w[no_longer_listed decided])
      end

      it "leaves a “none” alone that no listing of any studio named for the vendor is near" do
        mira.update!(title: "【PRE-ORDER】Nimbus Studio 1:6 Kal")
        takes_back

        expect(verdict(product)).to have_attributes(klass: "no_longer_listed", reason: "decided", candidates: [])
      end

      it "leaves the code's own comparison to the vendor's name: the listing is shown, and chosen by a person only" do
        OlderProductDecision.delete_all
        expect(answer(product)).to eq(%w[still_listed one_card])

        takes_back
        expect(verdict(product)).to have_attributes(klass: "not_clear", reason: "studio_unknown", fitting: [], former: [ have_attributes(external_id: mira.external_id) ])
      end
    end

    it "is nothing for products without a vendor, and ends with the word that takes it back" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Mira")
      known_as("")
      expect(answer(of("Mira | by Nimbus Studio", vendor: ""))).to eq(%w[not_clear studio_differs])

      known_as
      VendorDecision.create!(vendor: "Zephyr Works", word: "taken_back", decided_by: "ben@example.com")
      expect(answer(of("Mira | by Zephyr Works"))).to eq(%w[not_clear studio_unknown])
    end
  end

  describe "the studios a person is offered" do
    it "are those written like the vendor's, or a part of its name, and never the vendor's own" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Tavi", "【PRE-ORDER】Nimbuz Studio 1:6 Tavi", "【PRE-ORDER】Vale Works 1:6 Tavi", "【PRE-ORDER】Third Works 1:6 Tavi", "【PRE-ORDER】Nimbus Art 1:6 Tavi")
      offers = ->(vendor) { older_product(1, "Made-up Saga - Mira | by #{vendor}", vendor: vendor).then { |product| classes(product).studios_like([ product ]).map(&:name) } }

      expect(offers.("Nimbuss Studio")).to eq([ "Nimbus Studio", "Nimbus Art" ])
      expect(offers.("Nimbus Studio")).to eq([ "Nimbuz Studio", "Nimbus Art" ])
      expect(offers.("Vale Works × Third Works")).to eq([ "Third Works", "Vale Works" ])
      expect(offers.("Unheard Of")).to eq([])
    end

    it "come with the parts of the name first, then those written most like it" do
      cards("【PRE-ORDER】Nimbus Art 1:6 Tavi", "【PRE-ORDER】Nimbus Studio 1:6 Tavi", "【PRE-ORDER】Nimbus Vale Works 1:6 Tavi", "【PRE-ORDER】Vale Works 1:6 Tavi", "【PRE-ORDER】Nimbos Studio 1:6 Tavi")
      offers = ->(vendor) { older_product(1, "Made-up Saga - Mira | by #{vendor}", vendor: vendor).then { |product| classes(product).studios_like([ product ]).map(&:name) } }

      expect(offers.("Nimbuss Vale Works").first).to eq("Nimbus Vale Works")
      expect(offers.("Nimbuss × Vale Works").first).to eq("Vale Works")
      expect(offers.("Nimbuss Studio").first).to eq("Nimbus Studio")
    end
  end

  describe "a product a person left out" do
    it "stays left out whatever the catalogue shows, whatever the title becomes, and without a basis" do
      card, = cards("【PRE-ORDER】Nimbus Studio 1:6 Mira")
      product = older_product(1, MIRA)
      word = decide(product, "left_out", candidates: [ card ])

      expect(verdict(product)).to have_attributes(klass: "left_out", reason: "left_out", by: "person", decision: word, candidates: [])
      expect(answer(older_product(1, "Made-up Saga - Another Name | by Other Works", vendor: "Other Works"))).to eq(%w[left_out left_out])
      cards("【PRE-ORDER】Nimbus Studio 1:6 Mira Deluxe")
      expect(answer(product)).to eq(%w[left_out left_out])
      newer.update_columns(cards_not_kept: 3)
      expect(answer(product)).to eq(%w[left_out left_out])
    end

    it "is compared again once that is taken back" do
      cards("【PRE-ORDER】Nimbus Studio 1:6 Mira")
      product = older_product(1, MIRA)
      decide(product, "left_out")
      decide(product, "taken_back")

      expect(verdict(product)).to have_attributes(klass: "still_listed", reason: "one_card", by: "code", decision: nil)
    end
  end

  describe "a person's word that a product is a card" do
    let(:product) { older_product(1, MIRA) }
    let!(:shown) { cards("【PRE-ORDER】Nimbus Studio 1:6 Mira Deluxe", "【PRE-ORDER】Nimbus Studio Beach Mira") }
    let!(:word) { choose(product, shown.first, candidates: shown) }

    it "makes it still listed, with that card" do
      expect(verdict(product)).to have_attributes(klass: "still_listed", reason: "decided", by: "person", decided?: true, lapsed?: false, decision: word, unseen: [])
      expect(verdict(product).card.external_id).to eq(shown.first.external_id)
    end

    it "counts while a candidate that was shown goes, and while another figure of the studio appears" do
      shown.last.update!(last_seen_at: before.completed_at)
      cards("【PRE-ORDER】Nimbus Studio 1:6 Tavi")

      expect(answer(product)).to eq(%w[still_listed decided])
    end

    it "no longer counts once the catalogue no longer shows the card: neither walk saw it" do
      shown.first.update!(last_seen_at: older.started_at)
      expect(answer(product)).to eq(%w[still_listed decided])

      shown.first.update!(last_seen_at: older.started_at - 1.second)
      expect(verdict(product)).to have_attributes(klass: "not_clear", reason: "card_gone", by: "code", lapsed?: true, decision: word)
    end

    it "no longer counts once the title or the vendor was changed in the shop; spacing, case and punctuation are no change" do
      expect(answer(older_product(1, "MADE-UP SAGA – Mira  |  1:6 Resin Statue | by Nimbus Studio"))).to eq(%w[still_listed decided])
      expect(answer(older_product(1, MIRA, vendor: "nimbus  studio"))).to eq(%w[still_listed decided])

      expect(answer(older_product(1, "Made-up Saga - Mira 2.0 | 1:6 Resin Statue | by Nimbus Studio"))).to eq(%w[not_clear title_changed])
      expect(answer(older_product(1, MIRA, vendor: "Nimbus Studios"))).to eq(%w[not_clear title_changed])
    end

    it "no longer counts once a card is near that the person was not shown, and says which" do
      late, = cards("【PRE-ORDER】Nimbus Studio 1:6 Mira 2.0")

      expect(verdict(product)).to have_attributes(klass: "not_clear", reason: "new_card", lapsed?: true, unseen: [ late.external_id ])
      expect(verdict(product).candidates.size).to eq(3)
    end

    it "no longer counts once the supplier gave the card another title; the listing's state and the order of its scales are no change" do
      shown.first.update!(title: "【IN-STOCK】Nimbus Studio 1:6 Mira Deluxe")
      expect(answer(product)).to eq(%w[still_listed decided])

      shown.first.update!(title: "【IN-STOCK】Nimbus Studio 1:6 Tavi")
      expect(verdict(product)).to have_attributes(klass: "not_clear", reason: "card_renamed", lapsed?: true, decision: word)
      shown.first.update!(title: "【IN-STOCK】Nimbus Studio 1:4 Mira Deluxe")
      expect(answer(product)).to eq(%w[not_clear card_renamed])
    end

    it "counts where the supplier only writes the card's two scales in another order" do
      two = older_product(9, "Made-up Saga - Orrin | by Nimbus Studio")
      card, = cards("【PRE-ORDER】Nimbus Studio 1:4/1:6 Orrin Deluxe")
      choose(two, card, candidates: [ card ])
      card.update!(title: "【PRE-ORDER】Nimbus Studio 1:6/1:4 Orrin Deluxe")

      expect(answer(two)).to eq(%w[still_listed decided])
    end

    it "counts where a card appears that only leaves a doubt" do
      cards("【PRE-ORDER】Nimbvs Studio 1:6 Mira")

      expect(answer(product)).to eq(%w[still_listed decided])
    end

    it "no longer counts once the same card is chosen for another product, for either of the two" do
      other = older_product(2, "Made-up Saga - Mira Deluxe | by Nimbus Studio")
      choose(other, shown.first, candidates: shown)

      expect([ answer(product, other), answer(other, product) ]).to eq([ %w[not_clear card_taken], %w[not_clear card_taken] ])
    end

    it "no longer counts once the import linked the card's listing to a product of the shop" do
      expect(answer(product, linked: { shown.first.external_id => true })).to eq(%w[not_clear card_taken])
    end

    it "does not count without a basis, and counts again once there is one" do
      newer.update_columns(cards_not_kept: 1)
      expect(verdict(product)).to have_attributes(klass: "not_clear", reason: "no_basis", lapsed?: true, decision: word)

      newer.update_columns(cards_not_kept: 0)
      expect(answer(product)).to eq(%w[still_listed decided])
    end

    it "does not count for another supplier's card of the same number" do
      OlderProductDecision.where(id: word.id).update_all(supplier_id: create(:supplier).id)

      expect(answer(product)).to eq(%w[not_clear card_gone])
    end

    it "takes no card of this supplier that another supplier's card of the same number was chosen for" do
      other = older_product(2, "Made-up Saga - Mira Deluxe | by Nimbus Studio")
      choose(other, shown.first, candidates: shown).then { |row| OlderProductDecision.where(id: row.id).update_all(supplier_id: create(:supplier).id) }

      expect(answer(product, other)).to eq(%w[still_listed decided])
    end

    it "is replaced by the next word, and gone once it is taken back" do
      decide(product, "none", candidates: shown)
      expect(answer(product)).to eq(%w[no_longer_listed decided])

      decide(product, "taken_back")
      expect(answer(product)).to eq(%w[not_clear near_cards])
    end
  end

  describe "a person's word that the supplier no longer lists a product" do
    let(:product) { older_product(1, MIRA, first_read_at: 1.hour.ago) }
    let!(:shown) { cards("【PRE-ORDER】Nimbus Studio 1:6 Mira Deluxe", "【PRE-ORDER】Nimbus Studio 1:6 Tavi") }
    let!(:word) { decide(product, "none", candidates: shown.first(1)) }

    it "makes it no longer listed, also where the code would not say so" do
      expect(verdict(product)).to have_attributes(klass: "no_longer_listed", reason: "decided", by: "person", decision: word, candidates: shown.first(1).map { |card| verdict(product).candidates.first })
      expect(answer(older_product(2, "Made-up Saga - Vale | by Unseen Works", vendor: "Unseen Works").then { |unknown| decide(unknown, "none") && unknown })).to eq(%w[no_longer_listed decided])
    end

    it "counts while the cards that were shown go, and while another figure of the studio appears" do
      shown.first.update!(last_seen_at: before.completed_at)
      cards("【PRE-ORDER】Nimbus Studio 1:6 Orrin")

      expect(answer(product)).to eq(%w[no_longer_listed decided])
    end

    it "no longer counts once a card is near that the person was not shown: the listing may be back" do
      late, = cards("【IN-STOCK】Nimbus Studio 1:6 Mira")

      expect(verdict(product)).to have_attributes(klass: "not_clear", reason: "new_card", lapsed?: true, unseen: [ late.external_id ], decision: word)
    end

    it "no longer counts once a card that was shown got another title, or one appears that leaves a doubt" do
      shown.first.update!(title: "【IN-STOCK】Nimbus Studio 1:6 Mira Deluxe")
      expect(answer(product)).to eq(%w[no_longer_listed decided])

      shown.first.update!(title: "【IN-STOCK】Nimbus Studio 1:6 Mira")
      expect(verdict(product)).to have_attributes(klass: "not_clear", reason: "new_card", unseen: [ shown.first.external_id ])

      shown.first.update!(title: "【IN-STOCK】Nimbus Studio 1:6 Mira Deluxe")
      late, = cards("【PRE-ORDER】Nimbvs Studio 1:6 Mira")
      expect(verdict(product)).to have_attributes(klass: "not_clear", reason: "new_card", unseen: [ late.external_id ])
    end

    it "no longer counts once the title was changed in the shop" do
      expect(answer(older_product(1, "Made-up Saga - Mira Vale | 1:6 Resin Statue | by Nimbus Studio", first_read_at: 1.hour.ago))).to eq(%w[not_clear title_changed])
    end

    it "does not count without a basis" do
      older.update_columns(stated_total: nil)

      expect(answer(product)).to eq(%w[not_clear no_basis])
    end
  end

  # Words given before the comparison read more titles (#162): the page did not show these cards then, and the catalogue had them.
  describe "a person's word from before a card was shown" do
    let(:product) { older_product(1, MIRA) }
    let(:decided) { 1.hour.ago }
    def there_since(time, *titles) = cards(*titles).each { |card| card.update_columns(created_at: time) }

    it "that none of the cards is the product counts beside a card of the series alone, or one whose tag hid its studio, that was there" do
      there_since(decided - 1.hour, "【PRE-ORDER】Nimbus Studio 1:6 Saga", "【Early Bird】Nimbus Studio 1:6 Mirra", "【Early Bird】Nimbus Studio 1:6 Admiral")
      expect(verdict(product).candidates.size).to eq(3)
      decide(product, "none", created_at: decided)

      expect(verdict(product)).to have_attributes(klass: "no_longer_listed", reason: "decided", unseen: [])
    end

    it "that none of them is the product no longer counts once such a card appears, or one that was shown says something else" do
      word = decide(product, "none", created_at: decided)
      late, = there_since(decided + 1.minute, "【PRE-ORDER】Nimbus Studio 1:6 Saga")
      expect(verdict(product)).to have_attributes(klass: "not_clear", reason: "new_card", unseen: [ late.external_id ], decision: word)

      late.update_columns(created_at: decided - 1.hour)
      expect(answer(product)).to eq(%w[no_longer_listed decided])
      decide(product, "none", candidates: [ late ], created_at: decided)
      expect(answer(product)).to eq(%w[no_longer_listed decided])
      late.update!(title: "【PRE-ORDER】Nimbus Studio 1:6 Made-up")
      expect(answer(product)).to eq(%w[not_clear new_card])
    end

    it "that it is a card counts beside a near one whose tag hid its studio, where nothing showed it then" do
      chosen, = there_since(decided - 1.hour, "【PRE-ORDER】Nimbus Studio 1:6 Mira Deluxe", "【Early Bird】Nimbus Studio 1:6 Admiral")
      choose(product, chosen, candidates: [ chosen ], created_at: decided)

      expect(verdict(product).candidates.size).to eq(2)
      expect(answer(product)).to eq(%w[still_listed decided])
    end

    it "no longer counts beside a card with such a tag that names the figure: the page showed those, so it was not there" do
      card, = there_since(decided - 1.hour, "【Early Bird】Nimbus Studio 1:6 Mira")
      decide(product, "none", created_at: decided)

      expect(verdict(product)).to have_attributes(reason: "new_card", unseen: [ card.external_id ])
    end

    it "counts beside a card kept after it whose listing the synchronisation had met before it" do
      decide(product, "none", created_at: decided)
      card, = there_since(decided + 1.minute, "【PRE-ORDER】Nimbus Studio 1:6 Saga")
      met = create(:product, supplier: supplier, external_id: card.external_id, original_title: card.title, first_seen_at: decided - 1.hour, last_seen_at: card.last_seen_at)
      expect(answer(product)).to eq(%w[no_longer_listed decided])

      met.update!(first_seen_at: decided + 1.second)
      expect(answer(product)).to eq(%w[not_clear new_card])
      card.update_columns(created_at: decided - 1.hour)
      expect(answer(product)).to eq(%w[no_longer_listed decided])
    end

    it "that it is a card with such a tag no longer counts once the tag is another, as before" do
      chosen, = there_since(decided - 1.hour, "【Early Bird】Nimbus Studio 1:6 Mira")
      choose(product, chosen, candidates: [ chosen ], created_at: decided)
      expect(answer(product)).to eq(%w[still_listed decided])

      chosen.update!(title: "【Late Bird】Nimbus Studio 1:6 Mira")
      expect(answer(product)).to eq(%w[not_clear card_renamed])
    end
  end

  describe "the signature of a verdict" do
    let(:product) { older_product(1, MIRA) }

    it "is the same for the same product, class, cards and word, and another once any of them changes" do
      card, = cards("【PRE-ORDER】Nimbus Studio 1:6 Mira Deluxe")
      first = verdict(product).signature
      card.update!(title: "【PRE-ORDER】Nimbus Studio 1:6 Mira EX")
      renamed = verdict(product).signature
      card.update!(title: "【PRE-ORDER】Nimbus Studio 1:6 Mira Deluxe")

      expect(verdict(product).signature).to eq(first)
      expect(first).to match(/\A\h{24}\z/)
      changed = [
        verdict(older_product(1, "#{MIRA} ")).signature,
        verdict(older_product(1, MIRA, vendor: "Nimbus Studios")).signature,
        verdict(older_product(2, MIRA)).signature,
        cards("【PRE-ORDER】Nimbus Studio 1:6 Mira 2.0").then { verdict(product).signature },
        decide(product, "left_out").then { verdict(product).signature },
        decide(product, "taken_back").then { card.update!(last_seen_at: before.completed_at) && verdict(product).signature }
      ]

      expect(([ first, renamed ] + changed).uniq.size).to eq(8)
    end
  end

  it "asks no model, the shop or the supplier, and writes nothing" do
    cards("【PRE-ORDER】Nimbus Studio 1:6 Mira", "【PRE-ORDER】Nimbus Studio 1:6 Tavi 2.0")
    decide(older_product(2, MIRA), "left_out")
    tables = -> { ApplicationRecord.connection.tables.sort.without("schema_migrations", "ar_internal_metadata").to_h { |table| [ table, ApplicationRecord.connection.select_all("SELECT * FROM #{table} ORDER BY 1").to_a ] } }
    before = tables.call

    classes(older_product(1, MIRA), older_product(2, MIRA), older_product(3, "Made-up Saga - Tavi | by Nimbus Studio")).then { |found| [ found.verdicts, found.counts, found.reasons, found.known_to_import ] }

    expect(tables.call).to eq(before)
    expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
  end
end
