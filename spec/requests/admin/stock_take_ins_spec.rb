require "rails_helper"

# The page "Take in for the stock" of "Shop inventory" (#51): what it shows
# of each product, what its two buttons save and start, and what they never
# do. Against the stand-in shop and the recorded pages; every title is made up.
RSpec.describe "Admin shop inventory: taking older products in for their stock", type: :request do
  include ActiveJob::TestHelper

  let(:admin) { create(:admin_user, email: "anna@example.com", password: AdminHelpers::ADMIN_PASSWORD) }
  let(:supplier) { create(:fnc_supplier) }

  attr_reader :shop

  around { |example| travel_to(Time.utc(2026, 12, 24, 10, 5)) { with_env(TakeInHelpers::SHOP_ENV) { example.run } } }

  before { sign_in_admin(admin) }

  def html = Nokogiri::HTML5(response.body)
  def main = html.at_css("main").text.squish
  def flash_text = html.at_css(".flash [role]")&.text&.squish
  def tabs = html.css("#list nav.tabs a").to_h { |tab| [ tab.text.squish[/\A(.*) \d+\z/, 1], tab.text.squish[/\d+\z/].to_i ] }
  def current = html.at_css("#list nav.tabs a[aria-current]").text.squish[/\A(.*) \d+\z/, 1]
  def row(name) = html.at_css("#list li[data-product='#{TakeInHelpers::OLDER.fetch(name)[:number]}']")
  def open_page(**query)
    get admin_shop_inventory_take_ins_path(**query)
    expect(response).to have_http_status(:ok)
  end

  # What the browser would send of the page's form, with these rows ticked and these selects changed ({ index => key }).
  def form_of(*names, stage: nil, **selects)
    open_page(**{ stage: stage }.compact)
    form = html.at_css("form#take-ins")
    fields = form.css("input[type='hidden']").to_h { |input| [ input["name"], input["value"] ] }
    fields.merge!(form.css("select").to_h { |select| [ select["name"], select.at_css("option[selected]")&.[]("value").to_s ] })
    names.each { |name| fields["take[#{TakeInHelpers::OLDER.fetch(name)[:number]}]"] = "1" }
    selects.each { |field, value| fields[field.to_s] = value }
    [ form["action"], fields ]
  end

  def send_form(...)
    action, fields = form_of(...)
    post action, params: Rack::Utils.parse_nested_query(URI.encode_www_form(fields.except("authenticity_token")))
    follow_redirect!
  end

  def read_pages(*names)
    names.each { |name| stub_fnc_product(name) }
    ask_for(supplier, *names)
    read_portion(supplier)
  end

  it "says what is missing before there is anything to take in" do
    supplier
    open_page
    expect(main).to include("The shop's inventory was not read yet, so there is nothing to take in.")
    expect(html.css("main h1").map(&:text)).to eq([ "Take in for the stock" ])
    expect(html.at_css("form#take-ins")).to be_nil
  end

  it "says of a product whose listing was found by its picture that a person should look, and leaves the row alone once the picture is another" do
    older_products("messmer", "ruri", supplier: supplier)
    card = CatalogCard.find_by(external_id: fnc_id("messmer"))
    card.update!(title: "【IN-STOCK】Nimbus Studio Harbour Mira")
    shop_picture(1, 1, seed: 7)
    card_picture(card, seed: 7)
    card_picture(CatalogCard.find_by(external_id: fnc_id("ruri")), seed: 8)
    open_page
    expect(row("messmer").at_css("[data-cell='by-picture']").text.squish).to eq("by its picture The titles do not say quite the same. Look at the listing before you tick it: a picture does not tell the version or the size.")
    expect(row("ruri").at_css("[data-cell='by-picture']")).to be_nil

    action, fields = form_of("messmer")
    ShopPicture.sole.update!(fingerprint: print_of(9).to_s)
    post action, params: Rack::Utils.parse_nested_query(URI.encode_www_form(fields.except("authenticity_token")))
    expect(StockTakeIn.count).to eq(0)
    open_page
    expect(row("messmer")).to be_nil
  end

  it "shows a tile with its status in place of a listing's picture the content review held back" do
    older_products("messmer", supplier: supplier)
    card = CatalogCard.find_by!(external_id: fnc_id("messmer"))
    open_page
    expect(row("messmer").at_css("img")["src"]).to eq(card.thumbnail_url)
    HeldBackPicture.create!(url: card.thumbnail_url, status: "excluded")
    open_page
    expect(row("messmer").at_css("img")).to be_nil
    expect(row("messmer").at_css("[data-held-back='excluded']").text.squish).to eq("Held back by the content review")
  end

  it "asks for the ticked listings alone, says how long that takes, and asks the supplier nothing itself" do
    older_products("messmer", "ruri", supplier: supplier)
    open_page
    expect([ tabs["Listing not read"], current ]).to eq([ 2, "Listing not read" ])
    expect(main).to include("2 listings still have to be read. Once asked for, that takes about 1 hour: the synchronisation reads at most 10 minutes an hour for this, one request every 10 seconds")
    expect(html.css("form#take-ins input[type='checkbox'][checked]")).to be_empty

    send_form("messmer")
    expect(flash_text).to start_with("Asked for the page of 1 listing.")
    expect(StockTakeIn.sole).to have_attributes(state: "asked", shopify_product_id: older_id("messmer"), requested_by: "anna@example.com")
    expect(enqueued_jobs).to be_empty
    expect(a_request(:any, /fanaticanimestore|myshopify/)).not_to have_been_made

    open_page(stage: "asked")
    expect(row("messmer").text.squish).to include("asked for by anna@example.com")
  end

  it "shows every pair, takes the ticked products in with one button, and writes nothing to the shop" do
    older_products("messmer", "yagami", supplier: supplier)
    read_pages("messmer", "yagami")
    open_page
    expect(current).to eq("Ready to take in")
    expect(row("yagami").css("dl > div").map { |pair| [ pair.at_css("dt").text.squish, pair.at_css("option[selected]").text ] }).to eq([ [ "1:6 tavi-small (5 available)", "1:6" ], [ "1:4 tavi-large (5 available)", "1:4" ] ])
    expect(html.css("form#take-ins button[type='submit']").map { |button| button.text.squish }).to eq([ "Take in the ticked products" ])

    perform_enqueued_jobs { send_form("yagami") }
    expect(flash_text).to start_with("Taking in 1 product…").and include("Nothing is written to the shop.")
    expect(ShopProduct.sole).to have_attributes(shopify_product_id: older_id("yagami"), linked_by: "anna@example.com")
    expect(shop.mutations).to be_empty
    open_page(stage: "taken_in")
    expect(html.css("#taken-in a").pluck("href")).to include(admin_shop_inventory_take_overs_path)
    expect(row("yagami").at_css("input")).to be_nil
    expect(row("yagami").at_css("a[href$='#shop']").text).to eq("Take its stock over")
    expect(html.at_css("#after-take-over").text.squish).to include("more than 2 on offer is cut to 2", "Once all of them are sold, the app fills them up again")
    expect(main).not_to include("no longer in the comparison")
    open_page
    expect(row("yagami")).to be_nil
    expect(html.at_css("#taken-in").text.squish).to start_with("1 product taken in so far; for 0 of them the app keeps the stock of a variant.")
    expect(html.at_css("#taken-in a")["href"]).to eq(admin_imports_path(hold: "stock_only"))
  end

  it "leaves what is not certain open: a person chooses, and nothing is saved while a variant is open" do
    older_products("ruri", supplier: supplier)
    read_pages("ruri")
    open_page
    expect(current).to eq("Choose the variants")
    regular, other = row("ruri").css("select").to_a
    expect(regular.at_css("option[selected]").text).to start_with("Regular")
    expect(other.at_css("option[selected]")).to be_nil

    send_form("ruri")
    expect(flash_text).to include("was left alone: choose something for every variant.")
    expect(ask_of("ruri")).to be_read

    pink = other.css("option").find { |option| option.text.start_with?("Pink") }["value"]
    send_form("ruri", stage: "to_pair", other["name"] => pink)
    expect(ask_of("ruri")).to have_attributes(state: "confirmed", pairs: include(variant_id("ruri", 1) => pink))
    expect(enqueued_jobs.map { |job| job["job_class"] }).to eq([ "StockTakeInJob" ])
    expect(ShopifyHelpers::SHOP).to eq(enqueued_jobs.sole["arguments"].last)
  end

  it "lets a person choose another variant where code was certain" do
    older_products("yagami", supplier: supplier)
    read_pages("yagami")
    open_page
    small, large = row("yagami").css("select").to_a
    first, second = small.css("option").map { |option| option["value"] }[1, 2]
    send_form("yagami", small["name"] => second, large["name"] => first)
    expect(ask_of("yagami").pairs).to eq(variant_id("yagami", 0) => second, variant_id("yagami", 1) => first)
  end

  it "says why the reading waits after a refusal, and that there is nothing to do only while it goes on" do
    older_products("messmer", supplier: supplier)
    ask_for(supplier, "messmer")
    open_page(stage: "asked")
    expect(main).to include("There is nothing to do.")
    expect(html.at_css("#held-back")).to be_nil

    create(:sync_run, supplier: supplier, status: "blocked")
    open_page(stage: "asked")
    expect(html.at_css("#held-back").text).to include("The supplier refused the app at the last synchronisation, so none of these pages is read now.")
    expect(main).not_to include("There is nothing to do.")
  end

  it "leaves a row alone that changed after the page was opened, and does nothing for none" do
    older_products("messmer", supplier: supplier)
    read_pages("messmer")
    action, fields = form_of("messmer")
    ShopInventoryItem.update_all(sku: "another")
    post action, params: Rack::Utils.parse_nested_query(URI.encode_www_form(fields))
    follow_redirect!
    expect(flash_text).to eq("1 product left alone: what the page showed had changed by then. Look again and tick once more.")

    send_form
    expect(flash_text).to eq("Nothing was ticked, so nothing was done.")
    expect(enqueued_jobs).to be_empty
  end

  it "takes no parameter it does not know for an answer" do
    older_products("messmer", supplier: supplier)
    [ { take: "x", seen: [ "1" ] }, { take: { "1" => "1" }, seen: { "1" => { "a" => "b" } }, pair: "x" }, { take: { "a" => "1" }, seen: { "a" => "b" }, pair: { "1" => "x" }, stage: { "a" => "b" }, page: [ "2" ] } ].each do |given|
      [ read_admin_shop_inventory_take_ins_path, confirm_admin_shop_inventory_take_ins_path ].each do |path|
        post path, params: given
        expect(response).to have_http_status(:redirect)
      end
    end
    open_page(stage: "made-up", page: "-3")
    expect(StockTakeIn.count).to eq(0)
  end

  it "says why a product cannot be taken in here, and what became of one that was not" do
    older_products("messmer", "yagami", supplier: supplier)
    CatalogCard.find_by!(external_id: fnc_id("messmer")).update!(thumbnail_url: picture_of(fnc_id("messmer"), nil))
    open_page(stage: "not_possible")
    expect(row("messmer").at_css("[data-cell='why']").text.squish).to include("The app cannot tell that this listing is an old one")

    read_pages("yagami")
    in_shop = shop.products.fetch(older_id("yagami"))
    in_shop["title"] = "Another"
    perform_enqueued_jobs { send_form("yagami", stage: "to_confirm") }
    open_page(stage: "to_confirm")
    expect(row("yagami").at_css("[data-cell='problem']").text).to include("were changed in the shop since the inventory was read")
  end

  it "has words for every stage, reason, problem and choice" do
    helper = Admin::StockTakeInsHelper
    expect(helper::STAGE_WORDS.keys).to eq(OlderProducts::TakeIns::STAGES)
    expect(helper::STAGE_MEANS.keys).to eq(OlderProducts::TakeIns::STAGES)
    expect(helper::WHY_WORDS.keys).to match_array(OlderProducts::TakeIns::WHY)
    expect(helper::PROBLEM_WORDS.keys).to match_array(StockTakeIn::PROBLEMS)
    expect(helper::BAD_CHOICES.keys).to match_array(OlderProducts::TakeInRequests::BAD)
  end

  describe "the pages of a product that was taken in" do
    before do
      older_products("messmer", supplier: supplier)
      @prepared = taken_in("messmer", supplier: supplier).sole
    end

    it "stands in Shop import only under its hold, by the shop's title" do
      get admin_imports_path
      expect(main).not_to include("Mira")
      get admin_imports_path(hold: "stock_only")
      expect(main).to include(older_title("messmer"), "stock only")
    end

    it "says on its page what it is, offers to read the shop's stock, and lets it be taken over there" do
      get admin_product_preparation_path(@prepared.supplier_product)
      expect(response).to have_http_status(:ok)
      expect(main).to include("Taken in for its stock alone", "taken in for its stock only", "Check stock and prices (dry run)")

      Shopify::ReferenceSync.call(client: shopify_client)
      Shopify::Push.new(by: "owner@example.com", client: shopify_client, seal: Seal::Client.new(token: nil), maintain: true).call(@prepared.reload)
      get admin_product_preparation_path(@prepared.supplier_product)
      expect(main).not_to include("so nothing is refilled")
      expect(main).not_to include("Something is in the way of this product")
      expect(html.css("input[type='submit']").pluck("value")).to include("Take the stock over")
      expect(html.at_css("#after-take-over").text.squish).to include("more than 2 on offer is cut to 2", "Once all of them are sold, the app fills them up again")
      expect(html.at_css("#discounts").text).to include("Take the stock over first; then a discount can be entered.")
      expect(html.css("#discounts form")).to be_empty
    end

    it "says the way out once its link was removed, and offers no link without pairs" do
      Shopify::ReferenceSync.call(client: shopify_client)
      delete link_admin_product_shop_path(@prepared.supplier_product)
      expect(ShopProduct.count).to eq(0)
      match = Shopify::ExistingProducts::Match.new(product_id: older_id("messmer"), title: older_title("messmer"), status: "ACTIVE", basis: "title", sku: nil, bases: %w[title], skus: [])
      @prepared.shop_pushes.create!(status: "blocked", dry_run: true, started_by: "anna@example.com", matches: [ match.to_h.as_json ], steps: [], finished_at: Time.current)
      get admin_product_preparation_path(@prepared.supplier_product)
      expect(html.at_css("#stock-only-unlinked").text.squish).to include("To take it in again, open Take in for the stock", 'press "Release"')
      expect(html.css("#stock-only-unlinked a").pluck("href")).to eq([ admin_shop_inventory_take_ins_path ])
      expect(html.css("button").map { |button| button.text.squish }).to include("Another statue")
      expect(html.css("button").map { |button| button.text.squish }).not_to include("This is the product")
      expect(main).not_to include("A push creates a new draft")
    end
  end
end
