require "rails_helper"

# The page "Discounts" (#16): every discount a person entered, where it
# stands and what happens next, read from the database, with nothing to
# press but links.
RSpec.describe "Admin discounts", type: :request do
  let(:today) { FeedSettings.business_day }

  before { sign_in_admin(create(:admin_user, email: "anna@example.com", password: AdminHelpers::ADMIN_PASSWORD)) }

  def html = Nokogiri::HTML5(response.body)
  def row(discount) = html.at_css("[data-discount='#{discount.id}']")
  def cell(discount, name) = row(discount).at_css("[data-cell='#{name}']").text.squish
  def day(date) = date.strftime("%d %b %Y")
  def tabs = html.css(".tabs .tab").map { |tab| [ tab.text.squish, tab["href"], tab["aria-current"] ] }

  def variant_of(title, origin: "created", **prepared)
    product = stocked_product(origin: origin, skus: [ title.parameterize ], managed: true)
    product.update_columns(title: title, **prepared)
    product.variants.sole.update_columns(price_eur: BigDecimal("1520"))
    product.shop_product.shop_variants.sole
  end

  def discount(variant, **changes) = variant.discounts.create!({ amount_eur: BigDecimal("49.90"), entered_by: "owner@example.com" }.merge(changes))
  def written(at: Time.current) = { regular_price_eur: BigDecimal("1500"), sale_price_eur: BigDecimal("1450.10"), written_at: at, written_run_id: SecureRandom.uuid }

  it "shows product, variant, prices, since, last day, who entered it and the state, and leads to the form on the product's page" do
    variant = variant_of("First <b>Hero</b>")
    running = discount(variant, **written(at: 3.days.ago), ends_on: today + 4)
    get "/admin/discounts"

    expect(row(running).at_css("th a:not([aria-hidden])").to_h).to include("href" => "/admin/products/#{variant.shop_product.prepared_product.supplier_product.id}/preparation#discount_shop_variant_#{variant.id}")
    expect(row(running).at_css("th a:not([aria-hidden])").text).to eq("First <b>Hero</b>")
    expect(%w[variant sku sale regular amount since until state].map { |name| cell(running, name) }).to eq(
      [ "Regular · 1:6", "first-b-hero-b", "1,450.10 EUR", "regular 1,500.00 EUR", "49.90 EUR",
        "#{day(FeedSettings.business_day(3.days.ago))} entered #{day(today)} by owner@example.com", day(today + 4), "in the shop" ]
    )
    get "/admin/products/#{variant.shop_product.prepared_product.supplier_product.id}/preparation"
    expect(html.at_css("#discount_shop_variant_#{variant.id} form")).to be_present
  end

  it "closes the discount of a product the shop no longer has on the product's page, also one that is over" do
    variant = variant_of("Gone Hero")
    gone = discount(variant, **written, ended_at: 1.hour.ago, ended_by: "bob@example.com")
    prepared = variant.shop_product.prepared_product
    page = "/admin/products/#{prepared.supplier_product.id}"
    get "#{page}/preparation"
    expect(html.at_css("#discount_shop_variant_#{variant.id}").text).not_to include("End the discount")

    prepared.shop_pushes.create!(dry_run: true, status: "blocked", action: "maintain", started_by: "owner@example.com", shopify_product_id: variant.shop_product.shopify_product_id,
                                 problems: [ { "code" => "shop_product_missing", "detail" => "", "blocks" => true } ], finished_at: Time.current)
    get "#{page}/preparation"
    expect(html.at_css("#discount_shop_variant_#{variant.id} form[data-turbo-confirm*='no longer has this product']").text).to include("End the discount")

    delete "#{page}/shop/discount", params: { shop_variant: variant.id }
    expect(flash[:notice]).to eq("Discount closed. The shop no longer has this product or variant, so nothing is sent.")
    get "/admin/discounts"
    expect(cell(gone, "state")).to include("closed", "the shop no longer had it")
  end

  it "says what a person has to do, what goes by itself, and what became of an ended one" do
    over = discount(variant_of("Over Hero"), **written, ends_on: today - 1)
    waiting = discount(variant_of("Waiting Hero", state: "ready", eligibility: "eligible"))
    changed = discount(variant_of("Changed Hero"), **written.merge(sale_price_eur: BigDecimal("1400")))
    before = discount(variant_of("Existing Hero", origin: "existing"))
    back = discount(variant_of("Back Hero"), **written, ended_at: Time.current, ended_by: "bob@example.com", closed_at: Time.current, closed_run_id: SecureRandom.uuid)

    get "/admin/discounts"
    expect(html.at_css("[data-cell='who-writes']").text).to start_with("No scheduled run writes discounts now")
    expect(cell(over, "state")).to include("over, still in the shop", "needs you", "No scheduled run puts the regular price back now. Press \"Check stock and prices (dry run)\".")
    expect(cell(waiting, "since")).to eq("not in the shop entered #{day(today)} by owner@example.com")
    expect(cell(waiting, "until")).to eq("no last day")
    expect(cell(changed, "state")).to include("The amount was changed: the shop still has 1,400.00 EUR.")
    expect([ cell(before, "regular"), cell(before, "sale") ]).to eq([ "off the shop's price when it starts", "—" ])
    expect(cell(back, "until")).to eq("taken back #{day(today)} by bob@example.com")
    expect(cell(back, "state")).to eq("closed the regular price was put back, #{day(today)}")

    allow(Shopify::ProductPlan).to receive(:call).and_return(instance_double(Shopify::ProductPlan::Plan, blocked?: false))
    with_env(stock_released.merge("IMPORT_AUTOMATION_PRICES" => "true")) { get "/admin/discounts" }
    expect(html.at_css("[data-cell='who-writes']").text).to start_with("A scheduled run puts a discount into the shop")
    expect(cell(waiting, "state")).to eq("waiting for a run A scheduled run puts it into the shop by itself, usually within the hour.")
  end

  it "has a tab for each state with the number a click on it lists" do
    discount(variant_of("Running Hero"), **written)
    discount(variant_of("Over Hero"), **written, ends_on: today - 1)
    discount(variant_of("Ended Hero"), closed_at: Time.current)

    get "/admin/discounts"
    expect(tabs).to eq([
      [ "All 3", "/admin/discounts", "true" ], [ "Running 1", "/admin/discounts?state=running", nil ], [ "Waiting 0", "/admin/discounts?state=waiting", nil ],
      [ "Needs you 1", "/admin/discounts?state=needs_you", nil ], [ "Over, still in the shop 1", "/admin/discounts?state=over", nil ], [ "Ended 1", "/admin/discounts?state=ended", nil ]
    ])
    tabs.each do |words, address, _|
      get address
      expect(html.css("[data-discount]").size).to eq(words[/\d+\z/].to_i), words
    end
  end

  it "shows approved pictures only, and none large of an excluded product" do
    variant, excluded, without = variant_of("Shown Hero"), variant_of("Excluded Hero", state: "excluded"), variant_of("Bare Hero")
    pictures = [ variant, excluded ].map do |one|
      create(:prepared_image, prepared_product: one.shop_product.prepared_product, product_image: create(:product_image, product: one.shop_product.prepared_product.supplier_product)).product_image.original_url
    end
    create(:prepared_image, prepared_product: without.shop_product.prepared_product, status: "excluded", reviewed_status: "excluded",
                            product_image: create(:product_image, product: without.shop_product.prepared_product.supplier_product))
    rows = [ variant, excluded, without ].map { |one| discount(one) }

    get "/admin/discounts"
    expect_thumbnail(row(rows[0]), pictures[0])
    expect(row(rows[1]).at_css("[data-controller='preview']")["class"].split).to include("cards:hidden")
    expect_placeholder(row(rows[2]))
  end

  it "says how a discount is entered where a list is empty" do
    get "/admin/discounts"
    expect(html.at_css("[data-cell='empty']").text.squish).to start_with("No discount was entered yet. To enter one, open the page of a product that is in the shop").and end_with("press \"Save the discount\".")
    expect(html.css("table")).to be_empty

    get "/admin/discounts?state=over"
    expect(html.at_css("[data-cell='empty']").text.squish).to start_with("No discount is on this tab. To enter one")
  end

  it "offers no form, and writes, asks and queues nothing" do
    discount(variant_of("Over Hero"), **written, ends_on: today - 1)
    get "/admin/discounts" # the first look warms what every page asks once
    found = nil
    expect { found = statements { get "/admin/discounts" } }.not_to have_enqueued_job
    expect(found.grep(/\A\s*(INSERT|UPDATE|DELETE)/i)).to eq([])
    expect(html.css("main form, main button, main input")).to be_empty
    expect(a_request(:any, //)).not_to have_been_made
  end

  it "is reached from \"Products\", which says how many run" do
    link = -> { get("/admin/imports") && html.at_css("header a[href='/admin/discounts']").text }
    expect(link.call).to eq("Discounts")

    discount(variant_of("Running Hero"), **written)
    discount(variant_of("Waiting Hero"))
    expect(link.call).to eq("Discounts (1 running)")
  end
end
