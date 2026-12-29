require "rails_helper"

# The pictures of the shop and of the supplier side by side on the page
# "Shop inventory" (#165): the panel with its button, the marks in words,
# the large view and the order of "Not clear". No product gets a class by them.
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

  it "lists \"Not clear\" with units on offer first, then the products a listing shows a picture of, then by title; another order can be chosen, and no other tab has this one" do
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

  it "gives no product a class: the tabs, the reasons and what is preselected are the same with every picture read" do
    figures = -> { open_page(tab: "not_clear") && [ html.css("#list nav.tabs a").map { |tab| words(tab) }, html.css("[data-verdict]").to_h { |cell| [ cell.ancestors("tbody").first["data-product"], [ cell["data-verdict"], cell["data-reason"] ] ] }, html.css("input[checked]").size ] }
    before = figures.call
    (1..4).each { |id| shop_picture(id, 1, seed: id) && card_picture(@cards[id], seed: id) }
    expect(figures.call).to eq(before)
    expect(html.css("[data-picture='same']").size).to eq(4)
  end

  it "shows no picture on the tabs where nothing is decided" do
    read_tavi
    open_page
    expect(html.css("[data-cell='shop-pictures'], dialog, [data-picture]")).to be_empty
  end

  it "asks the database the same number of questions for one product and for fifty" do
    read_tavi
    open_page(tab: "not_clear")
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
