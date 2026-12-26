require "rails_helper"

# The page "Take the stock over" of "Shop inventory" (#51): what it shows of
# each variant, what its buttons record and start, what is left alone, and
# that nothing is written to the shop. Every title and number is made up.
RSpec.describe "Admin shop inventory: taking the stock of many products over", type: :request do
  include ActiveJob::TestHelper

  let(:admin) { create(:admin_user, email: "anna@example.com", password: AdminHelpers::ADMIN_PASSWORD) }
  let(:supplier) { create(:fnc_supplier) }

  attr_reader :shop

  around { |example| travel_to(Time.utc(2026, 12, 24, 10, 5)) { with_env(TakeInHelpers::SHOP_ENV) { example.run } } }

  before { sign_in_admin(admin) }

  def html = Nokogiri::HTML5(response.body)
  def main = html.at_css("main").text.squish
  def flash_text = html.at_css(".flash [role]")&.text&.squish
  def row(name) = html.at_css("#list li[data-product='#{@waiting.fetch(name).shop_product.number}']")
  def cell(sku, name) = html.at_css("li[data-variant='#{variant_of(sku).id}'] [data-cell='#{name}']")&.text&.squish
  def units(sku) = html.at_css("#units_#{variant_of(sku).id}")
  def open_page(**query)
    get admin_shop_inventory_take_overs_path(**query)
    expect(response).to have_http_status(:ok)
  end

  def waiting(products, **options) = @waiting = waiting_products(products, supplier: supplier, **options)

  # What the browser would send of the page's form with these products ticked and these units typed ({ sku => text }).
  def form_of(*names, **typed)
    open_page
    form = html.at_css("form#take-overs")
    fields = form.css("input").reject { |input| input["type"] == "checkbox" }.to_h { |input| [ input["name"], input["value"].to_s ] }
    names.each { |name| fields["take[#{@waiting.fetch(name).shop_product.number}]"] = "1" }
    typed.each { |sku, text| fields[units(sku.to_s)["name"]] = text }
    [ form["action"], fields.except("authenticity_token") ]
  end

  def send_form(form)
    action, fields = form
    post action, params: Rack::Utils.parse_nested_query(URI.encode_www_form(fields))
    follow_redirect!
  end

  it "says so where nothing waits, and stands behind the taken-in products" do
    supplier
    open_page
    expect(html.css("main h1").map(&:text)).to eq([ "Take the stock over" ])
    expect(main).to include("No product waits for this. Take products in first.")
    expect(html.at_css("form#take-overs")).to be_nil
  end

  it "needs the shop's numbers of the last 30 minutes, and reads them in a job by queries alone" do
    waiting({ "Mira" => { "mira" => 5 } })
    open_page
    expect(row("Mira").css("input")).to be_empty
    expect(cell("mira", "shop")).to eq("the shop has ?")
    expect(html.at_css("form#take-overs button[type='submit']")["disabled"]).to be_present
    expect(html.at_css("[data-controller='refresh']")).to be_nil

    post read_admin_shop_inventory_take_overs_path
    expect(enqueued_jobs.sole["arguments"].first).to include("awaiting" => true)
    follow_redirect!
    expect(html.at_css("#numbers").text).to include("The app reads the shop's numbers now.")
    expect(html.at_css("[data-controller='refresh']")).to be_present
    perform_enqueued_jobs
    open_page
    expect(cell("mira", "shop")).to start_with("the shop has 5, read")
    expect(row("Mira").at_css("input[type='checkbox']")["checked"]).to be_nil
    expect(shop.mutations).to be_empty

    travel(31.minutes)
    open_page
    expect(row("Mira").css("input")).to be_empty
  end

  it "shows per variant what the supplier says and what the rule makes of it, those on offer without a supplier first" do
    waiting({ "Ava" => { "ava" => 5 }, "Bea" => { "bea" => 1 }, "Cleo" => { "cleo" => 0 }, "Dora" => { "dora" => 4 }, "Edna" => { "edna" => 3 }, "Finn" => { "finn" => 0 } },
            says: { "Dora" => { availability: "out_of_stock" }, "Edna" => { last_error: { "class" => "Timeout" } }, "Bea" => { stock_quantity: 1 } })
    read_waiting
    open_page
    outcome = ->(sku) { cell(sku, "outcome")[/With 0 own units: (.*)\. With 1 or more: the shop offers exactly these\./, 1] }
    expect(outcome.call("ava")).to start_with("5 → 2: more on offer")
    expect(outcome.call("bea")).to start_with("1 stays: on offer")
    expect(outcome.call("cleo")).to start_with("0 → 2: nothing on offer and the supplier delivers")
    expect(outcome.call("dora")).to eq("4 → 0: the supplier sold out")
    expect(outcome.call("edna")).to eq("the shop's number stays as it is: what the supplier has is not known")
    expect(html.css("#list li[data-product]").map { |item| item["data-product"] }).to eq(%w[Dora Ava Bea Edna Cleo Finn].map { |name| @waiting[name].shop_product.number })
    expect(row("Dora").text).to include("on offer without a supplier")
    expect(cell("dora", "supplier")).to eq("Supplier: sold out. The supplier sold out.")
  end

  it "proposes the units StoreMate has free, 0 where its export names no purchase, and nothing where it cannot tell" do
    waiting({ "Ava" => { "ava" => 5 }, "Bea" => { "bea" => 1 } })
    read_waiting
    open_page
    expect([ units("ava")["value"], cell("ava", "basis") ]).to match([ nil, /No export of StoreMate is in use/ ])

    bea = variant_of("bea")
    export = use_export([ storemate_row_for(bea, 1, units: storemate_units(free: 3, linked: 1)) ])
    open_page
    expect([ units("ava")["value"], units("bea")["value"] ]).to eq(%w[0 3])
    expect(cell("bea", "basis")).to include("4 units, 3 free (1 with a sale, 0 left out)")
    expect(cell("bea", "more")).to include("StoreMate shows 3 free units, and the shop offers 1. One may have been sold")
    expect(cell("ava", "more")).to be_nil
    # "Tick all" leaves out the one with something to check first.
    expect(%w[Ava Bea].map { |name| row(name).at_css("input[type='checkbox']")["data-ticks-target"] }).to eq(%w[one alone])

    StoremateWarehouse.find_by!(name: StoremateHelpers::SHELF).destroy!
    open_page
    expect([ units("ava")["value"], units("bea")["value"] ]).to eq([ nil, nil ])
    decide_warehouses
    export.update_columns(created_at: 25.hours.ago)
    open_page
    expect([ units("bea")["value"], cell("bea", "basis") ]).to match([ nil, /more than a day old/ ])
  end

  it "proposes nothing where the export names the product with a variant it cannot tell" do
    waiting({ "Ava" => { "ava" => 5 } })
    read_waiting
    use_export([ storemate_row(1, shopify_product_id: @waiting["Ava"].shop_product.number, variant_id: nil, units: storemate_units(free: 2)) ])
    open_page
    expect([ units("ava")["value"], cell("ava", "basis") ]).to match([ nil, /cannot tell for which variant/ ])
  end

  describe "what the page reads of a request" do
    let(:requests) { instance_double(OlderProducts::TakeOverRequests) }

    # What the one writer of this page is given for these parameters.
    def read(**params)
      given = nil
      allow(OlderProducts::TakeOverRequests).to receive(:new).and_return(requests)
      allow(requests).to receive(:call) { |*arguments| (given = arguments) && OlderProducts::TakeOverRequests::Result.new(saved: [], changed: [], refused: {}) }
      post admin_shop_inventory_take_overs_path, params: params
      given
    end

    def of_product(number) = "gid://shopify/Product/#{number}"

    it "are the ticked rows of one page at most, and none that was sent without its tick" do
      numbers = (1..60).map(&:to_s)
      seen, = read(take: numbers.to_h { |number| [ number, number == "7" ? "0" : "1" ] }, seen: numbers.to_h { |number| [ number, "as shown" ] })

      expect(seen).to eq((numbers - [ "7" ]).first(50).to_h { |number| [ of_product(number), "as shown" ] })
    end

    it "is one text per number of a variant, of a product that has a number, and nothing else" do
      _, units = read(take: { "8" => "1" }, seen: { "8" => "as shown" }, units: { "8" => { "1" => "2", "x" => "3", "2" => { "a" => "b" } }, "9x" => { "1" => "4" }, "10" => "5" })
      expect(units).to eq(of_product(8) => { "1" => "2" })

      expect(read(take: "8", seen: [ "8" ], units: "8")).to eq([ {}, {} ])
    end
  end

  it "takes the ticked products over with the units typed, by name, and writes nothing to the shop" do
    waiting({ "Ava" => { "ava" => 5 }, "Bea" => { "bea-one" => 1, "bea-two" => 6 }, "Cleo" => { "cleo" => 2 } })
    read_waiting
    form = form_of("Ava", "Bea", ava: "3", "bea-one": "0", "bea-two": "7", cleo: "1")
    travel(1.minute)
    send_form(form)

    expect(flash_text).to start_with("The app keeps the stock of 2 products from now on. Nothing is written to the shop yet. The scheduled run does not keep the stock")
    expect(%w[ava bea-one bea-two cleo].map { |sku| variant_of(sku).then { |found| [ found.managed_by, found.offered, found.purchased ] } })
      .to eq([ [ "anna@example.com", 5, 3 ], [ "anna@example.com", 1, 0 ], [ "anna@example.com", 6, 7 ], [ nil, 0, 0 ] ])
    expect(@waiting["Bea"].decisions.sole).to have_attributes(action: "take_over_stock", decided_by: "anna@example.com")
    expect([ ShopPush.count, ShopPushRequest.count, enqueued_jobs.size, shop.mutations.size ]).to eq([ 0, 0, 0, 0 ])
    expect([ row("Ava"), row("Bea") ]).to eq([ nil, nil ])
    expect(row("Cleo")).to be_present

    # The same form once more: nothing counts twice.
    send_form(form)
    expect(flash_text).to start_with("2 products left alone, because what the page showed had changed by then")
    expect(Purchase.count).to eq(2)
  end

  it "leaves alone and names a product that is not what the page showed, whatever changed" do
    changes = {
      "a sale" => -> { variant_of("ava").record_shop_quantity!(4, at: Time.current, via: "webhook", read_at: Time.current) },
      "the supplier" => -> { @waiting["Ava"].supplier_product.update_columns(availability: "out_of_stock") },
      "the export" => -> { use_export([ storemate_row_for(variant_of("ava"), 1, units: storemate_units(free: 1)) ]) },
      "a hold" => -> { @waiting["Ava"].reload.update!(hold: "paused") },
      "the time" => -> { travel(31.minutes) }
    }
    waiting({ "Ava" => { "ava" => 5 }, "Bea" => { "bea" => 5 } })
    read_waiting
    form = form_of("Ava", ava: "0")
    changes.each do |name, change|
      ApplicationRecord.transaction do
        change.call
        send_form(form)
        expect(flash_text).to start_with("1 product left alone, because what the page showed had changed by then: “").and(include("Look again and tick once more.")), name
        expect(ShopVariant.managed.count).to eq(0), name
        raise ActiveRecord::Rollback
      end
    end
  end

  it "takes the others over where one has no usable number, or the app is at it" do
    waiting({ "Ava" => { "ava" => 5 }, "Bea" => { "bea" => 5 }, "Cleo" => { "cleo" => 5 } })
    read_waiting
    allow(Imports::Lock).to receive(:with_prepared_product).and_call_original
    allow(Imports::Lock).to receive(:with_prepared_product).with(satisfy { |given| (given.respond_to?(:id) ? given.id : given) == @waiting["Cleo"].id }, any_args).and_raise(Imports::Busy, "busy")
    form = form_of("Ava", "Bea", "Cleo", ava: "", bea: "2", cleo: "0")
    send_form(form)

    expect(flash_text).to include("The app keeps the stock of 1 product", "“Made-up Saga - Ava | by Nimbus Studio” was left alone: enter your own units for every variant")
    expect(ShopVariant.managed.pluck(:sku)).to include("bea")
    [ "-1", "1.5", "x", "12345" ].each { |text| send_form(form_of("Ava", ava: text)) && expect(variant_of("ava")).not_to(be_managed) }
  end

  # From the latest reading of the shop's inventory; what is taken over does not rest on it.
  it "says beside a variant that the shop sells it without stock" do
    waiting({ "Ava" => { "ava" => 5 }, "Bea" => { "bea" => 5 }, "Cleo" => { "cleo" => 5 } })
    read_waiting
    rows = %w[ava bea cleo].zip([ { policy: "CONTINUE" }, { tracked: false }, {} ]).map do |sku, options|
      variant = variant_of(sku)
      inventory_row(variant.number.to_i, product: variant.shop_product.number.to_i, title: variant.shop_product.title, vendor: "Nimbus Studio", sku: sku, level: [ 5, 5, 0 ], **options)
    end
    store_inventory(rows, at: 1.hour.ago)
    open_page
    expect(cell("ava", "sells-on")).to include("also at 0")
    expect(cell("bea", "untracked")).to include("does not count this variant's stock")
    expect([ cell("cleo", "sells-on"), cell("cleo", "untracked"), cell("ava", "untracked") ]).to eq([ nil, nil, nil ])
  end

  it "says who writes, and warns where the supplier's listings can no longer all be read in time" do
    waiting({ "Ava" => { "ava" => 5 }, "Bea" => { "bea" => 5 } })
    with_env(stock_released) { open_page }
    expect(html.at_css("#writer").text).to include("The scheduled run writes the stock, at most 10 products an hour and 40 a day; one that only goes to 0 comes first and does not count for the day.")
    expect(html.at_css("#capacity")).to be_nil
    with_env(stock_released.merge("STOCK_CHECK_BATCH_SIZE" => "1", "STOCK_SUPPLIER_MAX_AGE_HOURS" => "24")) { open_page }
    expect(html.at_css("#capacity").text).to include("The app reads 1 listing a day", "2 would be added", "Above 1, some are read too rarely")
    AutomationStop.create!(stopped_by: "anna@example.com")
    with_env(stock_released) { open_page }
    expect(html.at_css("#writer").text).to include("The scheduled run writes no stock now: an administrator stopped it.")
  end

  it "takes no parameter it does not know for an answer" do
    waiting({ "Ava" => { "ava" => 5 } })
    read_waiting
    number = @waiting["Ava"].shop_product.number
    [ { take: "x", seen: [ "1" ] }, { take: { number => "1" }, seen: { number => { "a" => "b" } }, units: "x" }, { take: { number => "1" }, seen: { number => "x" }, units: { number => { "a" => "1" } }, page: [ "2" ] } ].each do |given|
      post admin_shop_inventory_take_overs_path, params: given
      expect(response).to have_http_status(:redirect)
    end
    open_page(page: "-3", asked: "x")
    expect(ShopVariant.managed.count).to eq(0)
  end

  describe "giving it back, on the product's page" do
    before do
      waiting({ "Ava" => { "ava" => 5 } })
      read_waiting
      take_over(@waiting["Ava"])
    end

    def product_page = admin_product_preparation_path(@waiting["Ava"].supplier_product)

    it "says what would be written and what not, and records it" do
      maintain(@waiting["Ava"])
      get product_page
      expect(html.at_css("#give-back li").text.squish).to eq("ava: the shop had 5 at the take-over, 0 sold since: 2 → 5")
      expect(html.at_css("#give-back").text.squish).to include("What is not written: the price, a discount, and anything else of the product.")
      travel(1.minute)
      shop.mutations.clear
      post give_back_admin_product_shop_path(@waiting["Ava"].supplier_product)
      follow_redirect!
      expect(flash_text).to start_with("The stock is being given back. The shop does not have the numbers yet.")
      expect(html.at_css("#give-back")).to be_nil
      expect(html.at_css("#stock").text.squish).to include("2 → 5", "given back", "by anna@example.com, not written yet")
      expect(shop.mutations).to be_empty
    end

    it "is done at once where the app changed nothing, and offers the take-over again" do
      get product_page
      expect(html.at_css("#give-back li").text.squish).to eq("ava: the app changed nothing, so nothing is written")
      post give_back_admin_product_shop_path(@waiting["Ava"].supplier_product)
      follow_redirect!
      expect(flash_text).to start_with("The stock is the shop's again.")
      expect(html.css("input[type='submit']").pluck("value")).to include("Take the stock over")
      post give_back_admin_product_shop_path(@waiting["Ava"].supplier_product)
      follow_redirect!
      expect(flash_text).to start_with("Nothing was changed")
    end

    it "says at the button's answer that the last write got none" do
      variant = variant_of("ava")
      variant.update!(stock_sent: { "from" => 5, "to" => 2, "reason" => "cut_back", "settled" => "assumed" }, stock_sent_at: 1.hour.ago, shop_available: 2, shop_available_at: 1.hour.ago)
      get product_page
      expect(html.at_css("#give-back li").text.squish).to include("the shop had 5 at the take-over", "taken away by a write the shop did not answer: 2 stays")
      post give_back_admin_product_shop_path(@waiting["Ava"].supplier_product)
      follow_redirect!
      expect(flash_text).to include("The shop did not answer the app's last write: compare the number below in Shopify.")
      expect(html.at_css("[data-answer-lost]").text.squish).to include("The shop had 5 at the take-over and has 2 now.")
    end
  end
end
