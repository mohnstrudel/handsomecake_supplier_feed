require "rails_helper"

# The pictures of the shop and of the supplier side by side on the page
# "Shop inventory" (#165): the panel with its button, the marks in words,
# the large view, the order of "Needs clarification", and the words of the classes a picture gives.
RSpec.describe "Admin shop inventory: the pictures", type: :request do
  let(:admin) { create(:admin_user, email: "anna@example.com", password: AdminHelpers::ADMIN_PASSWORD) }
  let(:now) { Time.utc(2026, 12, 28, 10) }
  let(:supplier) { create(:fnc_supplier) }
  let(:walk) { catalogue_walks(supplier).last }
  let(:rows) do
    { 1 => [ "Mira", 0 ], 2 => [ "Tavi", 0 ], 3 => [ "Orrin", 3 ], 4 => [ "Vale", 3 ] }.map do |id, (name, units)|
      inventory_row(id, title: "Made-up Saga - #{name} | by Nimbus Studio", vendor: "Nimbus Studio", handle: "made-up-#{id}", level: [ units, units, 0 ])
    end
  end

  around { |example| travel_to(now) { with_env(PictureHelpers::SHOP_ENV) { example.run } } }

  before do
    @cards = { 1 => "Mira 2.0", 2 => "Tavi 2.0", 3 => "Orrin 2.0", 4 => "Vale 2.0" }.to_h { |id, name| [ id, catalogue_card("【IN-STOCK】Nimbus Studio #{name}", id: 100 + id, walk: walk, thumbnail_url: card_picture_url(id)) ] }
    @deluxe = catalogue_card("【PRE-ORDER】Nimbus Studio Tavi Deluxe", id: 112, walk: walk, thumbnail_url: nil)
    store_inventory(rows, at: 7.days.ago)
    sign_in_admin(admin)
  end

  def html = Nokogiri::HTML5(response.body)
  def words(node) = node.text.squish
  def product(number) = html.at_css("#list tbody[data-product='#{number}']")
  def order = html.css("#list tbody[data-product]").map { |row| row["data-product"].to_i }
  def panel(part = "") = words(html.at_css("#pictures #{part}".strip))
  def open_page(**query)
    get admin_shop_inventory_path(**query)
    expect(response).to have_http_status(:ok)
  end

  # Tavi: three pictures and one more; its first listing shows the second.
  def read_tavi
    4.times { |index| shop_picture(2, index + 1, seed: 20 + index) }
    card_picture(@cards[2], seed: 21)
  end

  it "shows the product's first pictures and says beside each listing in words what its picture is" do
    read_tavi
    open_page(tab: "not_clear")

    shown = product(2).css("[data-cell='shop-pictures'] img.thumb-image")
    expect(shown.map { |image| image["src"] }).to eq((1..3).map { |position| shop_picture_url("2-#{position}") })
    expect(shown.map { |image| image["loading"] }.uniq).to eq(%w[lazy])
    expect(product(2).css("[data-cell='shop-pictures'] button").map { |button| button["aria-label"] || words(button) }).to eq([ "Your 1st picture, large", "Your 2nd picture, large", "Your 3rd picture, large", "1 more" ])
    expect(product(2).css("[data-picture]").to_h { |mark| [ mark["data-picture"], words(mark) ] }).to eq("same" => "Same picture as your 2nd", "none" => "The listing has no picture")
    expect(product(1).css("[data-picture]").map { |mark| words(mark) }).to eq([ "Pictures not read yet" ])
    expect(product(1).at_css("[data-cell='shop-pictures']")).to be_nil
  end

  # The comparison asks nothing of these cards; a person is shown them (#162).
  it "shows the picture of a listing of a studio the vendor was once said to be, and puts such a product first and its card among the first to be read" do
    card = catalogue_card("【PRE-ORDER】Vale Art Studio 1:6 Mira", id: 150, walk: walk, thumbnail_url: card_picture_url("former"))
    VendorDecision.create!(vendor: "Nimbus Studio", word: "known_as", known_as: "Vale Art Studio", decided_by: "anna@example.com", created_at: 2.hours.ago)
    VendorDecision.create!(vendor: "Nimbus Studio", word: "taken_back", decided_by: "anna@example.com", created_at: 1.hour.ago)
    shop_picture(1, 1, seed: 7)
    card_picture(card, seed: 7)
    open_page(tab: "not_clear")

    expect(product(1).css("[data-picture]").map { |mark| words(mark) }).to include("Same picture as your 1st")
    expect(product(1).css("dialog [data-side='listing'] img").map { |image| image["src"] }).to include(card_picture_url("former"))
    expect(order).to eq([ 3, 4, 1, 2 ])
    expect(Admin::InventoryList.new({}).cards_in_question).to include("150")
  end

  it "gives every kind of mark its words" do
    helper = ApplicationController.helpers
    picture = OlderProducts::Pictures::Own.new(position: 3, url: nil, read: true, print: nil)
    mark = ->(kind) { Nokogiri::HTML5.fragment(helper.picture_mark(OlderProducts::Pictures::Mark.new(kind: kind, picture: picture))).text.squish }
    expect(%i[same earlier other not_read unreadable none no_own].map(&mark)).to eq([ "Same picture as your 3rd", "Showed your 3rd picture before", "Another picture", "Pictures not read yet", "Pictures cannot be compared", "The listing has no picture", "Your product has no picture in the shop" ])
  end

  it "says of a product without a picture in the shop that it has none, once its addresses were read, and of one not asked about that it was not read" do
    reading = ShopPictureReading.request!(by: "anna@example.com")
    reading.keep!({ "gid://shopify/Product/1" => [] })
    reading.complete!
    open_page(tab: "not_clear")

    expect(product(1).css("[data-picture]").map { |mark| words(mark) }).to eq([ "Your product has no picture in the shop" ])
    expect(words(product(1).at_css("[data-cell='no-shop-picture']"))).to eq("This product has no picture in your shop.")
    expect(words(product(1).at_css("dialog [data-side='own']"))).to include("This product has no picture in your shop.")
    expect(product(3).css("[data-picture]").map { |mark| words(mark) }).to eq([ "Pictures not read yet" ])
    expect(product(3).at_css("[data-cell='no-shop-picture']")).to be_nil
    expect(words(product(3).at_css("dialog [data-side='own']"))).to include("The pictures of this product in your shop were not read yet.")
    expect(panel("#pictures-shop")).to eq("Your shop: no picture to read. 1 older product had no picture in your shop at the last reading (2026-12-28 10:00 UTC), so nothing can be compared there. If you add one, start the reading again.")
  end

  it "opens both sides large: every picture of the shop at the left, the listings at the right, one of each at a time" do
    read_tavi
    open_page(tab: "not_clear")

    dialog = product(2).at_css("dialog")
    expect(dialog["aria-label"]).to eq("Pictures of “Made-up Saga - Tavi | by Nimbus Studio”")
    own, listings = %w[own listing].map { |side| dialog.css("[data-side='#{side}'] figure") }
    expect(own.map { |figure| [ figure.at_css("img")["alt"], figure.key?("hidden") ] })
      .to eq(%w[1st 2nd 3rd 4th].each_with_index.map { |place, index| [ "Your #{place} picture of “Made-up Saga - Tavi | by Nimbus Studio”", index.positive? ] })
    expect(listings.map { |figure| [ figure["data-own"].to_s, figure.key?("hidden") ] }).to eq([ [ "1", false ], [ "", true ] ])
    expect(listings.first.at_css("img").to_h).to include("src" => card_picture_url(2), "alt" => "Picture of the listing “【IN-STOCK】Nimbus Studio Tavi 2.0”", "loading" => "lazy", "referrerpolicy" => "no-referrer")
    expect(words(listings.first)).to include("Same picture as your 2nd", "Listing 1 of 2")
    expect(dialog.css("button").map { |button| button["aria-label"] || words(button) }).to eq([ "Close", "Previous picture of your shop", "Next picture of your shop", "Previous listing", "Next listing" ])
    opener = product(2).at_css("button[data-compare-listing-param]")
    expect(opener.to_h).to include("data-compare-listing-param" => "0", "data-compare-own-param" => "1", "aria-label" => "The picture of “【IN-STOCK】Nimbus Studio Tavi 2.0”, large", "type" => "button")
  end

  it "lists \"Needs clarification\" with units on offer first, then the products a listing shows a picture of, then by title; another order can be chosen, and no other tab has this one" do
    read_tavi
    shop_picture(4, 1, seed: 4)
    card_picture(@cards[4], seed: 4)
    open_page(tab: "not_clear")
    expect(order).to eq([ 4, 3, 2, 1 ])
    expect(html.css("select[name='sort'] option").map { |option| [ words(option), option["selected"].present? ] }.first(2)).to eq([ [ "On offer, same picture first", true ], [ "Title", false ] ])
    expect(html.css("#list nav.tabs a").map { |tab| tab["href"] }.grep(/not_clear/)).to all(satisfy { |href| !href.include?("sort=") })

    open_page(tab: "not_clear", sort: "title")
    expect(order).to eq([ 1, 3, 2, 4 ])
    expect(html.at_css("select[name='sort'] option[selected]")["value"]).to eq("title")
    open_page(sort: "pictures")
    expect(order).to eq([ 1, 3, 2, 4 ])
    expect(html.css("select[name='sort'] option").map { |option| option["value"] }).to eq(%w[title vendor available])
  end

  it "keeps the order over its pages" do
    stub_const("Admin::InventoryList::PER_PAGE", 3)
    read_tavi
    open_page(tab: "not_clear")
    expect(order).to eq([ 3, 4, 2 ])
    open_page(tab: "not_clear", page: 2)
    expect(order).to eq([ 1 ])
  end

  it "changes the tabs by the pictures and preselects nothing: a listing with the product's picture still leaves another version to a person" do
    (1..4).each { |id| shop_picture(id, 1, seed: id) && card_picture(@cards[id], seed: id) }
    @cards[3].update!(title: "【IN-STOCK】Nimbus Studio Harbour Orrin")
    open_page(tab: "not_clear")
    expect(html.css("#list [data-verdict]").map { |cell| [ cell["data-verdict"], cell["data-reason"] ] }).to eq([ %w[not_clear picture_version] ] * 3)
    expect(html.css("#list input[type='radio'][checked]").map { |input| input["value"] }.uniq).to eq([ "" ])
    expect(html.css("[data-picture='same']").size).to eq(3)
    expect(order).not_to include(3)
  end

  describe "what the page says of a picture" do
    def why(number) = words(product(number).at_css("[data-cell='why']"))
    def reason(number) = product(number).at_css("[data-verdict]")["data-reason"]
    def tab(number, name = "not_clear") = open_page(tab: name, q: "made-up-#{number}")

    it "still listed by its picture: the badge, the sentence, a link and a filter that list exactly those" do
      @cards[1].update!(title: "【PRE-ORDER】Nimbus Studio Harbour Mira")
      @cards[4].update!(title: "【PRE-ORDER】Nimbus Studio Vale")
      shop_picture(1, 1, seed: 7)
      card_picture(@cards[1], seed: 7)
      open_page(tab: "still_listed")

      expect(order).to eq([ 1, 4 ])
      expect(product(1).css(".badge").map { |badge| words(badge) }).to include("Still listed", "by its picture")
      expect(product(4).css(".badge").map { |badge| words(badge) }).not_to include("by its picture")
      expect(why(1)).to eq("A listing of the supplier's catalogue shows the same picture as this product. By the titles alone the app could not tell, but nothing in them speaks against it. If it is another version or size, leave the product out or say that the supplier no longer lists it. It can be taken in for its stock.")
      expect(product(1).css("[data-picture]").map { |mark| words(mark) }).to eq([ "Same picture as your 1st" ])
      expect(words(html.at_css("#found-by-picture"))).to eq("1 product found by its picture: the titles do not say quite the same there, so please look through them before you take them in.")

      get html.at_css("#found-by-picture a")["href"]
      expect(order).to eq([ 1 ])
      expect(html.css("#list .chip").map { |chip| words(chip) }).to eq([ "Remove filter Listing found: by its picture" ])
      expect(html.at_css("select[name='found'] option[selected]").text).to eq("by its picture (1)")
      expect(html.at_css("form#decisions input[name='found']")["value"]).to eq("picture")
      expect(html.at_css("#found-by-picture")).to be_nil
      open_page(tab: "not_clear")
      expect(html.at_css("select[name='found']")).to be_nil
    end

    it "every listing is another product's: whose, beside each, a filter that lists exactly those, and nothing chosen" do
      store_inventory(rows + [ inventory_row(5, title: "Made-up Saga - Mira Orrin | by Nimbus Studio", vendor: "Nimbus Studio", handle: "made-up-5", level: [ 2, 2, 0 ]) ], at: 5.days.ago)
      ShopProductSighting.update_all(first_read_at: 7.days.ago)
      @cards[1].update!(title: "【IN-STOCK】Nimbus Studio Mira")
      @cards[3].update!(title: "【IN-STOCK】Nimbus Studio Orrin")
      { 1 => 7, 3 => 8 }.each { |number, seed| shop_picture(number, 1, seed: seed) && card_picture(@cards[number], seed: seed) }
      open_page(tab: "not_clear")
      expect(html.at_css("select[name='hint']")).to be_nil

      shop_picture(5, 1, seed: 9)
      open_page(tab: "not_clear")
      expect(html.css("select[name='hint'] option").map { |option| words(option) }).to eq([ "All", "Each fits another product (1)" ])
      open_page(tab: "not_clear", hint: "others")
      expect(order).to eq([ 5 ])
      expect(html.css("#list .chip").map { |chip| words(chip) }).to eq([ "Remove filter Listings beside it: Each fits another product" ])
      expect(product(5).css("[data-card]").to_h { |listing| [ listing["data-card"], words(listing.at_css("[data-cell='other']")) ] })
        .to eq("101" => "It fits your product “Made-up Saga - Mira | by Nimbus Studio” by its title, and shows its picture.", "103" => "It fits your product “Made-up Saga - Orrin | by Nimbus Studio” by its title, and shows its picture.")
      expect(words(product(5).at_css("[data-cell='others']"))).to start_with("Every listing here fits another product of your shop by its title and shows that product's picture, and the app found no picture of this product on any listing. The app does not say by itself")
      expect(html.css("#list input[type='radio'][checked]").map { |input| input["value"] }).to eq([ "" ])

      get product(5).at_css("[data-cell='other'] a")["href"]
      expect(order).to eq([ 1 ])
      expect(html.css("[data-cell='other'], [data-cell='others']")).to be_empty
    end

    it "names the pre-order whose picture found the in-stock listing, and shows both" do
      @cards[1].update!(title: "【IN-STOCK】Nimbus Studio Harbour Mira")
      pre_order = catalogue_card("【PRE-ORDER】Nimbus Studio Harbour Mira", id: 151, walk: walk, thumbnail_url: card_picture_url("pre"))
      shop_picture(1, 1, seed: 7)
      card_picture(@cards[1], seed: 8)
      card_picture(pre_order, seed: 7)
      tab(1, "still_listed")
      expect(why(1)).to start_with("A pre-order of the supplier's catalogue shows the same picture as this product, and there is an in-stock listing with the same title. The in-stock listing counts, even while it is sold out.")
      expect(product(1).css("[data-card]").map { |card| card["data-card"] }).to eq(%w[101 151])
      expect(words(product(1).at_css("[data-cell='pre-order']"))).to start_with("Pre-order of the same figure: 【PRE-ORDER】Nimbus Studio Harbour Mira")
    end

    # [ the card's title, what the sentence says of the two titles ]
    [
      [ "Nimbus Studio Mira EX version", "The listing says “EX version”, and your title does not." ],
      [ "Nimbus Studio Mira Bust 2.0", "The listing says “Bust 2.0”, and your title does not." ],
      [ "Nimbus Studio Mira & Tavi", "The listing names a second figure." ],
      [ "【EX】Nimbus Studio Mira", "The listing says “EX”, and your title does not." ]
    ].each do |title, says|
      it "picture_version, for “#{title}”" do
        @cards[1].update!(title: title.start_with?("【") ? title : "【PRE-ORDER】#{title}")
        shop_picture(1, 1, seed: 7)
        card_picture(@cards[1], seed: 7)
        tab(1)
        expect(reason(1)).to eq("picture_version")
        expect(why(1)).to eq("A listing shows the same picture as this product, but the titles may mean two versions or sizes. #{says} The supplier often uses one picture for several versions, so the picture does not tell. Open the listing, compare, and choose.")
      end
    end

    it "picture_version: what the shop's title says, the sizes, the material, and a listing of another size" do
      helper = ApplicationController.helpers
      against = ->(**values) { OlderProducts::Fit::Against.new(title: "A card", card: [], shop: [], scales: false, material: false, figures: nil, script: false, **values) }
      verdict = ->(speaks, size: nil) { instance_double(OlderProducts::Classes::Verdict, speaks: speaks, size: size, product: older_product(1, "Made-up Saga - Mira 2.0 Deluxe | by Nimbus Studio")) }
      say = ->(speaks, **size) { helper.send(:against_words, verdict.(speaks, **size)) }
      expect(say.(against.(shop: [ %w[2 0], %w[deluxe] ]))).to eq("Your title says “2.0” and “Deluxe”, and the listing does not.")
      expect(say.(against.(scales: true, material: true, figures: "shop"))).to eq("The sizes in the two titles do not agree; the listing names another material; your title names a second figure.")
      expect(say.(against.(script: true))).to eq("One of the two titles has a word in another script that the other does not have.")
      expect(say.(nil, size: @cards[1])).to eq("The listing “【IN-STOCK】Nimbus Studio Mira 2.0” says the same with another size.")
    end

    it "picture_name: both titles name what the other does not" do
      store_inventory([ inventory_row(1, title: "Made-up Saga - Captain Mira | by Nimbus Studio", vendor: "Nimbus Studio", handle: "made-up-1", level: [ 1, 1, 0 ]) ])
      @cards[1].update!(title: "【PRE-ORDER】Nimbus Studio Captain Tavi")
      shop_picture(1, 1, seed: 7)
      card_picture(@cards[1], seed: 7)
      tab(1)
      expect([ reason(1), why(1) ]).to eq([ "picture_name", "The listing “【PRE-ORDER】Nimbus Studio Captain Tavi” shows the same picture as this product, but the names differ: each title has a word of a name that the other does not have. " \
                                                             "One picture can show several figures, and one figure can have several names, so the picture does not tell. Open the listing, compare, and choose." ])
      get admin_shop_inventory_path(tab: "not_clear", why: "picture_name")
      expect(product(1)).to be_present
    end

    it "names a pre-order that may still be bought beside the listing the picture found, which may not" do
      @cards[1].update!(title: "【PRE-ORDER】Nimbus Studio Harbour Mira", button: "out_of_stock")
      other = catalogue_card("【PRE-ORDER】Nimbus Studio Winter Mira", id: 151, walk: walk, button: "add_to_cart", thumbnail_url: card_picture_url("other"))
      CatalogCard.where.not(external_id: [ @cards[1].external_id, "151" ]).delete_all
      shop_picture(1, 1, seed: 7)
      card_picture(@cards[1], seed: 7)
      card_picture(other, seed: 8)
      tab(1, "still_listed")
      expect(reason(1)).to eq("same_picture")
      expect(why(1)).to include("The listing that counts is not on sale any more, or the catalogue does not say that it is. “【PRE-ORDER】Nimbus Studio Winter Mira” names the same figure too and may still be on sale, but the app did not find your picture on it. " \
                                "If your product is that one, leave the product out.")
      expect(product(1).css("li[data-card]").map { |card| card["data-card"] }).to eq([ @cards[1].external_id, "151" ])
      expect(product(1).at_css("[data-cell='beside']")).to be_nil

      other.update!(button: "out_of_stock")
      tab(1, "still_listed")
      expect(why(1)).to end_with("If it is another version or size, leave the product out or say that the supplier no longer lists it. It can be taken in for its stock.")
    end

    it "says beside “no longer listed” that a picture of the shop could not be read" do
      CatalogCard.where(external_id: @cards.values.map(&:external_id)).update_all(title: "【PRE-ORDER】Nimbus Studio Orrin")
      tab(1, "no_longer_listed")
      expect(why(1)).to end_with("leave it out.")
      shop_picture(1, 1, failure: "Http::RequestFailedError")
      tab(1, "no_longer_listed")
      expect(why(1)).to end_with("Not every picture of it in your shop could be read yet, so a listing may show one of them. Look at the supplier's page yourself, or read the shop's pictures first.")
    end

    it "picture_several, picture_taken, picture_other_studio, picture_elsewhere and picture_found, each in a sentence with what to do" do
      @cards[1].update!(title: "【PRE-ORDER】Nimbus Studio Harbour Mira")
      other = catalogue_card("【PRE-ORDER】Nimbus Studio Winter Mira", id: 151, walk: walk, thumbnail_url: card_picture_url("other"))
      shop_picture(1, 1, seed: 7)
      card_picture(@cards[1], seed: 7)
      second = card_picture(other, seed: 7)
      tab(1)
      expect([ reason(1), why(1) ]).to eq([ "picture_several", "More than one listing shows a picture of this product (they are marked below), so the picture does not tell which one it is. They may be two versions of it. Open them, compare, and choose." ])

      second.update!(fingerprint: print_of(8).to_s)
      shop_picture(4, 1, seed: 7)
      tab(1)
      expect([ reason(1), why(1) ]).to eq([ "picture_taken", "A listing shows the same picture as this product, but it may also be the listing of “Made-up Saga - Vale | by Nimbus Studio”. A listing belongs to one product only: choose it for the right one, and for the other say that the supplier no longer lists it, or leave it out." ])

      ShopPicture.where(shopify_product_id: "gid://shopify/Product/4").delete_all
      @cards[1].update!(title: "【PRE-ORDER】Nimbus Studio Mira")
      CardPicture.where(external_id: "101").update_all(fingerprint: print_of(9).to_s)
      second.update!(fingerprint: print_of(7).to_s)
      tab(1)
      expect([ reason(1), why(1) ]).to eq([ "picture_elsewhere", "One listing fits this title, but the picture of this product is on another listing, and not on that one. So one of the two is misleading. Open the listings, compare, and choose." ])

      @cards[1].update!(last_seen_at: 60.days.ago)
      other.update!(title: "【PRE-ORDER】Nimbus Studio Harbour Keeper")
      tab(1)
      expect([ reason(1), why(1) ]).to eq([ "picture_found", "The listing “【PRE-ORDER】Nimbus Studio Harbour Keeper” shows the same picture as this product, or showed it before, but its title does not name the figure. It may be this figure under another name. Open the listing, compare, and choose." ])
      other.update!(title: "【PRE-ORDER】Other Works Studio Mira")
      tab(1)
      expect([ reason(1), why(1) ]).to eq([ "picture_other_studio", "The listing “【PRE-ORDER】Other Works Studio Mira” shows the same picture as this product, but it is of another studio than the app compared the product with. Two studios can also make the same figure. Open the listing, compare, and choose." ])
      expect(product(1).css("input[type='radio']").map { |input| input["value"] }).to eq([ "card:151", "none", "left_out", "" ])

      post admin_shop_inventory_decisions_path, params: { tab: "not_clear", choice: { "1" => "card:151" }, seen: { "1" => product(1).at_css("input[name='seen[1]']")["value"] } }
      tab(1, "still_listed")
      expect(reason(1)).to eq("decided")
    end

    it "says of a picture many listings show that it may say nothing, and of a listing that is gone what to do" do
      5.times { |index| card_picture(catalogue_card("【PRE-ORDER】Nimbus Studio Figure#{index}", id: 160 + index, walk: walk, thumbnail_url: card_picture_url("banner#{index}")), seed: 7) }
      @cards[1].update!(last_seen_at: 60.days.ago)
      shop_picture(1, 1, seed: 7)
      tab(1)
      expect(reason(1)).to eq("picture_found")
      expect(why(1)).to end_with("the catalogue shows the product's picture. Many listings show that picture, or several products of your shop have it, so it may say nothing. The app does not say by itself that the supplier no longer lists the product. Please decide yourself.")

      CardPicture.delete_all
      @cards[1].update!(title: "【PRE-ORDER】Nimbus Studio Harbour Mira", last_seen_at: 2.days.ago - 20.hours)
      card_picture(@cards[1], seed: 7)
      tab(1)
      expect(reason(1)).to eq("card_missed")
      expect(why(1)).to start_with("A listing shows the same picture as this product, but it may have been taken down")
    end

    it "tells a person who said “no longer listed” that a listing they were not shown has the picture, and changes nothing" do
      tab(1)
      post admin_shop_inventory_decisions_path, params: { tab: "not_clear", choice: { "1" => "none" }, seen: { "1" => product(1).at_css("input[name='seen[1]']")["value"] } }
      shop_picture(1, 1, seed: 7)
      card_picture(@cards[1], seed: 7)
      tab(1, "no_longer_listed")
      expect(why(1)).to end_with("If that was a mistake, take it back.")

      card_picture(catalogue_card("【PRE-ORDER】Nimbus Studio Harbour Keeper", id: 151, walk: walk, thumbnail_url: card_picture_url("keeper")), seed: 7)
      tab(1, "no_longer_listed")
      expect(reason(1)).to eq("decided")
      expect(why(1)).to end_with("But the listing “【PRE-ORDER】Nimbus Studio Harbour Keeper” shows the same picture as this product, or showed it before. The app does not change what you said. If the listing is this figure, take it back.")
    end
  end

  it "shows no picture on the tabs where nothing is decided" do
    read_tavi
    open_page
    expect(html.css("[data-cell='shop-pictures'], dialog, [data-picture]")).to be_empty
  end

  it "asks the database the same number of questions for one product and for fifty" do
    read_tavi
    shop_picture(1, 1, seed: 5)
    open_page(tab: "not_clear")
    # Past the seconds a comparison is shared for.
    travel(Admin::InventoryTurn::SHARED_FOR + 1.second)
    few = count_queries { get admin_shop_inventory_path(tab: "not_clear", q: "Mira") }
    store_inventory(rows + (10..60).map { |id| inventory_row(id, title: "Made-up Saga - Mira | by Nimbus Studio", vendor: "Nimbus Studio") }, at: 6.days.ago)
    (10..60).each { |id| shop_picture(id, 1, seed: id) }
    expect(count_queries { get admin_shop_inventory_path(tab: "not_clear", q: "Mira") }).to eq(few)
    expect(order.size).to eq(50)
  end

  describe "the panel" do
    it "says how many pictures were read and why others could not be, and offers the button" do
      read_tavi
      shop_picture(1, 1, failure: "Http::NotFoundError")
      shop_picture(3, 1, failure: "Images::NotAnImageError")
      shop_picture(3, 2, failure: "Images::UnsupportedFormatError")
      card_picture(@cards[1], failure: "Http::RequestFailedError")
      open_page

      expect(panel("#pictures-shop")).to eq("Your shop: 4 of 7 pictures of 3 older products read. 3 pictures could not be read: 2 not a picture and 1 no longer there. The next reading asks for them again.")
      expect(panel("#pictures-cards")).to start_with("The supplier's listings: 1 of 4 pictures read, the latest 2026-12-28 10:00").and include("The hourly synchronisation reads the others by itself", "1 picture could not be read: 1 not answered.")
      expect(html.at_css("#pictures form")["action"]).to eq("/admin/shop_inventory/pictures")
    end

    it "asks for a reading, one at a time, and queues its job" do
      expect { post admin_shop_inventory_pictures_path }.to have_enqueued_job(ShopPicturesJob).once
      reading = ShopPictureReading.sole
      expect(reading).to have_attributes(state: "reading", requested_by: "anna@example.com", shop_domain: ShopifyHelpers::SHOP)
      expect(response).to redirect_to(admin_shop_inventory_path(anchor: "pictures"))
      expect(flash[:notice]).to include("Reading the shop's pictures")

      expect { post admin_shop_inventory_pictures_path }.not_to have_enqueued_job
      expect(flash[:alert]).to include("being read already")
      expect(ShopPictureReading.count).to eq(1)
      expect(a_request(:any, //)).not_to have_been_made

      reading.claim!(0)
      shop_picture(1, 1)
      reading.update!(addresses_at: now, products_count: 1, pictures_count: 1)
      open_page
      expect(panel("#pictures-shop")).to include("Reading the shop's pictures, asked for by anna@example.com", "1 still to read")
      expect(html.at_css("#pictures form")).to be_nil
    end

    it "says of a reading that stands still, and of one that failed, what to do" do
      reading = ShopPictureReading.request!(by: "anna@example.com")
      travel(16.minutes)
      open_page
      expect(panel("#pictures-shop")).to include("has not moved for 15 minutes", "Start it again")
      expect(html.at_css("#pictures form")).to be_present

      reading.fail!("Why it stopped.")
      open_page
      expect(panel("#pictures-shop")).to include("did not finish. Why it stopped.")
    end

    it "says until when no picture is asked for after the picture server refused one, also once a synchronisation went through" do
      create(:sync_run, supplier: supplier, mode: "refresh", trigger: "card_pictures", status: "blocked", started_at: 3.hours.ago)
      create(:sync_run, supplier: supplier, status: "succeeded", started_at: 1.hour.ago)
      open_page
      expect(panel("#pictures-cards")).to include("The supplier's picture server refused a request, so the app asks for no picture before 2026-12-29 07:00")
      travel(22.hours)
      open_page
      expect(panel("#pictures-cards")).not_to include("refused")
    end

    it "says when the supplier refused, and that Shopify is not configured" do
      run = create(:sync_run, supplier: supplier, mode: "refresh", status: "blocked")
      run.record_error(scope: "picture", message: "no", type: "Http::BlockedError")
      run.save!
      open_page
      expect(panel("#pictures-cards")).to include("The supplier refused the last request")

      ENV.delete("SHOPIFY_ADMIN_TOKEN")
      open_page
      expect(html.at_css("#pictures form")).to be_nil
      expect { post admin_shop_inventory_pictures_path }.not_to change(ShopPictureReading, :count)
      expect(flash[:alert]).to include("Shopify is not configured")
    end
  end
end
