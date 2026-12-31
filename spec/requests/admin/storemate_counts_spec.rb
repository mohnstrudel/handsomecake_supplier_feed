require "rails_helper"

# The own units as the app counts them and as StoreMate says (#21): the
# section on the page "Purchases" and the page with every variant. And that
# the other pages say what they said, whatever is counted.
RSpec.describe "Admin comparison of the own units with StoreMate", type: :request do
  let!(:supplier) { create(:fnc_supplier) }
  let(:admin) { create(:admin_user, email: "anna@example.com", password: AdminHelpers::ADMIN_PASSWORD) }

  before do
    travel_to(clock("9:20"))
    sign_in_admin(admin)
    decide_warehouses
  end

  def html = Nokogiri::HTML5(response.body)
  def text(selector = "main") = html.at_css(selector)&.text&.squish
  def tabs = html.css("#counts .tabs a").to_h { |tab| [ tab.children.first.text.strip, tab.at_css(".tab-count").text.to_i ] }
  def cells = html.css("#counts tbody tr").map { |row| row.css("td").map { |cell| cell.text.squish } }
  def shown(**query) = get(admin_storemate_counts_path(**query)).then { expect(response).to have_http_status(:ok) }

  # Five variants, three units on offer each: one StoreMate has one unit fewer of, one in doubt, one in doubt that differs, one the same, one the shop did not state in time.
  def usual
    fewer, doubt, both, same, late = %w[orrin tavi mira juna sefa].map { |name| storemate_variant(sku: "made-up-#{name}") }
    ShopProduct.find_each { |link| link.update!(title: "Made-up #{link.shop_variants.sole.sku.split('-').last.capitalize}") }
    [ fewer, doubt, both, same ].each { |variant| shop_says(variant, 3, since: clock("7:30")) }
    shop_says(late, 3, since: clock("9:10"))
    units = [ storemate_has(fewer, free: 2), storemate_has(doubt, free: 3, undecided: 1), storemate_has(both, free: 1, undecided: 1), storemate_has(same, free: 3), storemate_has(late, free: 3) ].flat_map { |has| has[:units] }
    counted({ units: units }, s: clock("8:55"))
    [ fewer, doubt, both, same, late ]
  end

  it "says on \"Purchases\" how many differ and that nothing follows from it" do
    get admin_storemate_uploads_path
    expect(text("#comparison")).to eq("Your own units: the app and StoreMate compared Only to look at. Your stock in the shop still follows what the app counts itself; no number here changes it. The app keeps the stock of no variant yet.")
    variant = storemate_variant(sku: "made-up-ilva")
    get admin_storemate_uploads_path
    expect(text("#comparison")).to include("Nothing is counted yet. The next reading of StoreMate counts the 1 variant the app keeps.")
    variant.given_back!

    usual
    get admin_storemate_uploads_path
    expect(text("#comparison")).to include("Of 5 variants the app keeps, 2 differ, 2 are in doubt, and 1 has no count. Last counted 2026-12-21 09:20 UTC.")
    expect(html.css("#comparison a").map { |link| link["href"] }).to eq([ admin_storemate_counts_path ])
    expect(html.css("#comparison form")).to be_empty
  end

  it "lists the variants, those that differ first, each with where its number comes from" do
    usual
    shown
    expect(tabs).to eq("Different" => 2, "In doubt" => 2, "Not counted" => 1, "The same" => 1)
    expect(cells).to eq([
      [ "Made-up Mira made-up-mira", "3 3 bought, 0 sold", "2 1 free", "A unit is in a warehouse nobody decided about. Decide on the page “Purchases”. In doubt the smaller number counts: 3 before, at most 2 by StoreMate when it was counted." ],
      [ "Made-up Orrin made-up-orrin", "3 3 bought, 0 sold", "2 2 free", "—" ]
    ])
    expect(html.css("main form")).to be_empty
    expect(text).to include("Only to look at", "StoreMate knew your sales until 2026-12-21 09:00 UTC; what the shop sold since is taken off its number.")

    shown(list: "doubt")
    expect(cells.map(&:first)).to eq([ "Made-up Mira made-up-mira", "Made-up Tavi made-up-tavi" ])
    shown(list: "not_counted")
    expect(cells).to eq([ [ "Made-up Sefa made-up-sefa", "3 3 bought, 0 sold", "—", "The app does not know what the shop had at the time until which StoreMate knew your sales. A later reading counts it." ] ])
    shown(list: "same")
    expect(cells.map(&:first)).to eq([ "Made-up Juna made-up-juna" ])
    shown(list: "anything")
    expect(html.at_css("#counts [aria-current]").text.squish).to eq("Different 2")
  end

  it "takes sales since off both numbers, and says what StoreMate lacks" do
    fewer, * = usual
    travel_to(clock("9:41"))
    shop_says(fewer, 2, since: clock("9:40"), via: "webhook")
    shown
    expect(cells.last).to eq([ "Made-up Orrin made-up-orrin", "2 3 bought, 1 sold", "1 2 free, 1 sold in the shop that StoreMate may not know yet", "—" ])
  end

  it "says of a count the last reading did not renew that it is older" do
    usual
    travel_to(clock("10:20"))
    counted(storemate_has(variant_of("made-up-orrin"), free: 2), s: nil)
    shown
    expect(cells.last.last).to eq("Not counted anew: StoreMate does not say until when it knows your sales.")
    expect(text).not_to include("StoreMate knew your sales until")
  end

  it "names the orders StoreMate could not load" do
    usual
    shown
    expect(html.at_css("#failed-sales")).to be_nil
    StoremateUpload.reading.update!(failed_sales_count: 2)
    shown
    expect(text("#failed-sales")).to eq("2 orders could not be loaded into StoreMate. A unit sold with one of them looks free here. Look at them in StoreMate.")
  end

  it "says at once what a reading a person takes comes to" do
    variant = storemate_variant
    shop_says(variant, 3, since: clock("7:30"))
    counted(storemate_has(variant, free: 3), s: clock("8:55"))
    travel 1.minute
    waiting = read_storemate(api_answer(units: storemate_has(variant, free: 1)[:units], shopify_sales_synced_at: clock("9:00").iso8601)).reading
    expect(waiting).to be_waiting
    post use_admin_storemate_reading_path(waiting)
    follow_redirect!
    expect(text(".flash")).to include("No purchase was recorded and no stock was written. Own units by StoreMate: 1 of 1 variants the app keeps counted, 1 changed, 0 in doubt. They are only shown: no stock moves by them.")
    shown
    expect(cells.sole[2]).to eq("1 1 free")
  end

  it "shows a page of them, with a number of queries that does not grow and none for a purchase of StoreMate's" do
    55.times { |index| storemate_variant(sku: "made-up-#{index}") }
    ShopVariant.find_each { |variant| shop_says(variant, 3, since: clock("7:30")) }
    counted(storemate_has(ShopVariant.first, free: 1), s: clock("8:55"))
    queries = []
    counter = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" || payload[:cached] }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { shown }
    expect(cells.size).to eq(50)
    expect(queries.size).to be < 20
    expect(queries.grep(/storemate_purchases/)).to eq([])
    shown(page: 2)
    expect(cells.size).to eq(5)
  end

  it "leaves every other page as it was" do
    fewer, doubt, * = usual
    paths = [ fewer, doubt ].map { |variant| admin_product_preparation_path(variant.prepared_variant.prepared_product.supplier_product) } + [ admin_imports_path, admin_root_path, admin_shop_inventory_take_overs_path ]
    pages = -> { paths.map { |path| get(path).then { html.at_css("main").tap { |main| main.css("[name='authenticity_token']").each(&:remove) }.to_html } } }
    pages.call # the first page after the sign-in says so
    before = pages.call
    StoremateCount.update_all(units: 50, free: 50, own: 50, sold_since: 0, doubts: [], before: nil, most: nil)
    expect(pages.call).to eq(before)
    StoremateCount.delete_all
    ShopQuantity.delete_all
    expect(pages.call).to eq(before)
    expect(before.join).to include("made-up-orrin")
  end
end
