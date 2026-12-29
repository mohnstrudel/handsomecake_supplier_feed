require "rails_helper"

# "Needs clarification" of "Shop inventory", product by product (#162): how
# many are left, the listings folded beyond the third, what the keys act on
# (decide_controller.js), and where a save returns to.
RSpec.describe "Admin shop inventory: deciding product by product", type: :request do
  let(:admin) { create(:admin_user, email: "anna@example.com", password: AdminHelpers::ADMIN_PASSWORD) }
  let(:now) { Time.utc(2026, 12, 28, 10) }
  let(:supplier) { create(:fnc_supplier) }
  let(:walk) { catalogue_walks(supplier).last }

  around { |example| travel_to(now) { with_env(PictureHelpers::SHOP_ENV) { example.run } } }

  before { sign_in_admin(admin) }

  def html = Nokogiri::HTML5(response.body)
  def words(node) = node.text.squish
  def product(number) = html.at_css("#list tbody[data-product='#{number}']")
  def order = html.css("#list tbody[data-product]").map { |row| row["data-product"].to_i }
  def cards(scope) = scope.css("[data-card]").map { |card| card["data-card"].to_i }
  # { a key => the choice it ticks }
  def keys(number) = product(number).css("input[data-key]").to_h { |input| [ input["data-key"], input["value"] ] }
  def seen(number) = product(number).at_css("input[name='seen[#{number}]']")["value"]

  def open_page(**query)
    get admin_shop_inventory_path(**query)
    expect(response).to have_http_status(:ok)
  end

  # Products of the shop, each with this many units: { its number => [ name, units ] }.
  def shop(products)
    store_inventory(products.map { |id, (name, units)| inventory_row(id, title: "Made-up Saga - #{name} | by Nimbus Studio", vendor: "Nimbus Studio", handle: "made-up-#{id}", level: [ units, units, 0 ]) }, at: 7.days.ago)
  end

  # So many listings beside Mira, none of which fits: 101, 102, …
  def listings(count, name = "Mira")
    (1..count).map { |index| catalogue_card("【PRE-ORDER】Nimbus Studio #{name} #{index}.0", id: 100 + index, walk: walk, thumbnail_url: card_picture_url(index)) }
  end

  describe "the listings beside a product" do
    before { shop(1 => [ "Mira", 2 ]) }

    it "stand open up to three" do
      listings(3)
      open_page(tab: "not_clear")

      expect(cards(product(1))).to eq([ 101, 102, 103 ])
      expect(product(1).at_css("[data-cell='folded']")).to be_nil
    end

    it "are folded beyond the third, closed, and each can be chosen and saved all the same" do
      listings(11)
      open_page(tab: "not_clear")
      fold = product(1).at_css("details[data-cell='folded']")

      expect(cards(product(1).at_css("ul[aria-label=\"Listings of the supplier's catalogue\"]"))).to eq([ 101, 110, 111 ])
      expect(fold["open"]).to be_nil
      expect(words(fold.at_css("summary"))).to eq("8 more listings")
      expect(cards(fold).size).to eq(8)
      inputs = product(1).css("input[type='radio'][value^='card:']")
      expect(inputs.map { |input| input["value"] }).to eq(cards(product(1)).map { |id| "card:#{id}" })
      expect(inputs.map { |input| [ input["form"], input["name"], input["checked"] ] }.uniq).to eq([ [ "decisions", "choice[1]", nil ] ])

      post admin_shop_inventory_decisions_path, params: { tab: "not_clear", choice: { "1" => inputs.last["value"] }, seen: { "1" => seen(1) } }
      expect(OlderProductDecision.sole.card_external_id).to eq(inputs.last["value"].delete_prefix("card:"))
    end

    it "stand open where they show the product's picture or are new since the decision, however many there are" do
      all = listings(6)
      open_page(tab: "not_clear")
      post admin_shop_inventory_decisions_path, params: { tab: "not_clear", choice: { "1" => "none" }, seen: { "1" => seen(1) } }
      catalogue_card("【PRE-ORDER】Nimbus Studio Mira 9.0", id: 109, walk: walk)
      shop_picture(1, 1, seed: 7)
      all.last(4).each { |card| card_picture(card, seed: 7) }
      open_page(tab: "not_clear")

      expect(product(1).at_css("[data-reason]")["data-reason"]).to eq("new_card")
      expect(cards(product(1))).to eq([ 103, 104, 105, 106, 109, 101, 102 ])
      expect(cards(product(1).at_css("[data-cell='folded']"))).to eq([ 101, 102 ])
    end

    it "are folded where the picture they show is one very many listings show" do
      listings(6).each { |card| card_picture(card, seed: 7) }
      CatalogCard.find_each { |card| card.update!(title: "【PRE-ORDER】Nimbus Studio Keeper #{card.external_id}") }
      shop_picture(1, 1, seed: 7)
      open_page(tab: "not_clear")

      expect(product(1).at_css("[data-reason]")["data-reason"]).to eq("picture_found")
      expect(cards(product(1).at_css("[data-cell='folded']")).size).to eq(3)
    end
  end

  describe "the keys" do
    before { shop(1 => [ "Mira", 2 ], 2 => [ "Tavi", 0 ]) }

    it "move between products that are named by their titles when they are focused" do
      open_page(tab: "not_clear")
      groups = html.css("#list tbody[tabindex='-1']")
      expect(groups.map { |group| html.at_css("##{group['aria-labelledby']}").text.squish }).to match_array([ a_string_including("Mira"), a_string_including("Tavi") ])
    end

    it "name each choice of a product in the order the listings stand in, up to the ninth, and none is ticked" do
      listings(11)
      catalogue_card("【PRE-ORDER】Nimbus Studio Tavi 2.0", id: 150, walk: walk)
      open_page(tab: "not_clear")

      expect(keys(1)).to eq(cards(product(1)).first(9).each.with_index(1).to_h { |id, place| [ place.to_s, "card:#{id}" ] }.merge("0" => "none", "x" => "left_out", "u" => ""))
      expect(keys(2)).to eq("1" => "card:150", "0" => "none", "x" => "left_out", "u" => "")
      expect(html.css("#list input[type='radio'][checked]").map { |input| input["value"] }.uniq).to eq([ "" ])
      # The large view counts the listings in the same order.
      expect(product(1).css("[data-side='listing'] figure img").map { |image| image["src"] }).to eq(product(1).css("li[data-card]").map { |card| card.at_css("img")["src"] })
    end

    it "have no number for a listing that belongs to another product, and count it all the same" do
      ShopInventoryReading.current.update_columns(state: "replaced")
      shop(1 => [ "Mira", 2 ], 3 => [ "Mira | Night", 0 ])
      listings(2)
      open_page(tab: "not_clear")
      post admin_shop_inventory_decisions_path, params: { tab: "not_clear", choice: { "3" => "card:101" }, seen: { "3" => seen(3) } }
      open_page(tab: "not_clear", q: "made-up-1")

      expect(keys(1)).to eq("2" => "card:102", "0" => "none", "x" => "left_out", "u" => "")
    end

    it "are named in a line above the list, with a button to begin, and act on products that can take the focus" do
      listings(1)
      open_page(tab: "not_clear")

      expect(words(html.at_css("#keys"))).to eq("Decide with the keys Keys, while a product is marked: n next product, p previous one, 1–9 it is this listing, 0 no longer listed, x leave it out, u not decided, v pictures large, s save the page.")
      list = html.at_css("#list section")
      expect(list["data-controller"]).to eq("decide")
      expect(list["data-action"]).to eq("keydown->decide#key turbo:load@document->decide#resume")
      expect(list.at_css("#keys button")["data-action"]).to eq("decide#start")
      expect(list.css("tbody").map { |row| row.to_h.slice("id", "tabindex", "data-decide-target") }).to eq([ 1 ].map { |id| { "id" => "product-#{id}", "tabindex" => "-1", "data-decide-target" => "product" } })
      expect(list.at_css("[data-decide-target='save']").to_h).to include("type" => "submit", "form" => "decisions")
      expect(Admin::OlderProductsHelper::KEYS.keys).to eq(%w[n p 1–9 0 x u v s])
    end

    it "are there under “Needs clarification” only" do
      listings(1)
      %w[still_listed no_longer_listed left_out older].each do |tab|
        open_page(tab: tab)
        expect(html.at_css("#keys, #left, [data-controller='decide'], [data-decide-target]")).to be_nil
      end
    end
  end

  it "says how many products are left with the filters, and how many of them have units on offer" do
    listings(1)
    %w[Tavi Orrin].each_with_index { |name, index| catalogue_card("【PRE-ORDER】Nimbus Studio #{name} 2.0", id: 150 + index, walk: walk) }
    shop(1 => [ "Mira", 2 ], 2 => [ "Tavi", 0 ], 3 => [ "Orrin", 1 ])
    open_page(tab: "not_clear")
    expect(words(html.at_css("#left"))).to eq("3 products left, 2 with units on offer.")
    open_page(tab: "not_clear", q: "Tavi")
    expect(words(html.at_css("#left"))).to eq("1 product left with these filters, 0 with units on offer.")
  end

  describe "after a save" do
    before do
      stub_const("Admin::InventoryList::PER_PAGE", 2)
      names = %w[Mira Tavi Orrin Vale Senna]
      names.each_with_index { |name, index| catalogue_card("【PRE-ORDER】Nimbus Studio #{name} 2.0", id: 101 + index, walk: walk) }
      shop(names.each.with_index(1).to_h { |name, id| [ id, [ name, 1 ] ] })
    end

    def save(numbers, **query)
      open_page(**query)
      fields = html.css("form#decisions input[type='hidden']").to_h { |input| [ input["name"], input["value"] ] }.except("authenticity_token")
      post admin_shop_inventory_decisions_path, params: fields.merge(choice: numbers.to_h { |number| [ number.to_s, "left_out" ] }, seen: numbers.to_h { |number| [ number.to_s, seen(number) ] })
      URI(response.location).then { |address| [ Rack::Utils.parse_query(address.query), address.fragment ] }
    end

    it "the list opens with the same filters and at the same page, which has the next products" do
      open_page(tab: "not_clear", why: "near_cards", offer: "yes", sort: "title", page: 2)
      before = order
      address = save(before, tab: "not_clear", why: "near_cards", offer: "yes", sort: "title", page: 2)

      expect(address).to eq([ { "tab" => "not_clear", "why" => "near_cards", "offer" => "yes", "sort" => "title", "page" => "2" }, "list" ])
      follow_redirect!
      expect(order.size).to eq(1)
      expect(order).not_to include(*before)
    end

    it "the last page there is opens, where the one of the save is empty by now" do
      open_page(tab: "not_clear", page: 3)
      save(order, tab: "not_clear", page: 3)
      follow_redirect!

      expect(order.size).to eq(2)
      expect(words(html.at_css("#left"))).to eq("4 products left, 4 with units on offer.")
    end
  end
end
