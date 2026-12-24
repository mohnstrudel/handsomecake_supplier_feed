require "rails_helper"

# A stock write whose answer is lost (docs/SHOPIFY.md, "A write without an
# answer"; #51): the shop may have taken it, or not. Nothing puts a unit on
# sale again that may have been sold.
RSpec.describe "A stock write without an answer" do
  let(:supplier) { create(:fnc_supplier) }

  attr_reader :shop

  around { |example| travel_to(Time.utc(2026, 12, 16, 9, 30)) { with_env(TakeInHelpers::SHOP_ENV) { example.run } } }

  def variant = variant_of("mira")
  def written = shop.sent("SetStock").map { |sent| sent.dig("input", "quantities").sole.values_at("changeFromQuantity", "quantity") }
  def reader = ->(ids) { Product.where(id: ids).update_all(last_scraped_at: Time.current) && [] }
  def person = maintain(@prepared, reader: reader)

  def automate(minutes = 31)
    travel(minutes.minutes)
    allow(Shopify::Maintenance).to receive(:read_listings, &reader)
    with_env(stock_released) { Imports::Automation::Run.new(workspaces: import_workspaces).call.run }
  end

  # The next write gets no answer; arrives: whether the shop took it.
  def lose_answer(arrives: true)
    original = shop.method(:set_stock)
    once = true
    shop.define_singleton_method(:set_stock) do |variables|
      next original.call(variables) unless once

      once = false
      original.call(variables) if arrives
      raise Faraday::ConnectionFailed, "lost"
    end
  end

  def mira(had, own: 0)
    @prepared = waiting_products({ "Mira" => { "mira" => had } }, supplier: supplier).values.sole
    read_waiting
    take_over(@prepared, own: { "mira" => own })
    travel(1.minute)
  end

  def sold_out = @prepared.supplier_product.update_columns(availability: "out_of_stock", last_scraped_at: Time.current)
  def lost_note = ApplicationController.helpers.then { |helpers| helpers.extend(Admin::StockHelper).stock_answer_text(variant) }

  [ :person, :automate ].each do |by|
    it "puts a stock back once at most, also where sales bring the number back to the one before (#{by})" do
      mira(6)
      automate
      give_back(@prepared)
      travel(1.hour)
      lose_answer
      send(by)
      expect(shop.stock_of("mira")).to eq(6)
      expect(variant).to be_stock_unanswered
      expect(lost_note).to include("The app sent 2 → 6", "Nothing is written until the shop's number was read again.")
      shop.sell("mira", 4)
      2.times { automate }
      travel(31.minutes) && person

      expect(written).to eq([ [ 6, 2 ], [ 2, 6 ] ])
      expect(shop.stock_of("mira")).to eq(2)
      expect(variant).to have_attributes(managed?: false, giving_back?: false)
      expect(lost_note).to include("The app sends this only once and writes nothing more. The last reading showed 2. Check the number in Shopify")

      # A new take-over starts clean.
      read_waiting
      take_over(@prepared)
      expect(variant.stock_sent).to be_nil
    end
  end

  it "does not put a stock back again that never arrived: a person sets the number" do
    mira(6)
    automate
    give_back(@prepared)
    lose_answer(arrives: false)
    2.times { automate }
    expect([ shop.stock_of("mira"), variant.managed? ]).to eq([ 2, false ])
    expect(written).to eq([ [ 6, 2 ], [ 2, 6 ] ])
  end

  it "sends a put-back again that the shop refused because of a sale" do
    mira(6)
    automate
    give_back(@prepared)
    shop.sell_before_write("mira", 1)
    automate
    expect(variant).to have_attributes(giving_back?: true, stock_sent: nil)
    automate
    expect([ shop.stock_of("mira"), variant.managed? ]).to eq([ 5, false ])
  end

  it "counts own units that may have been sold as sold, says so, and a purchase offers them again" do
    mira(0, own: 3)
    sold_out
    lose_answer
    person
    shop.sell("mira", 3)
    automate
    expect([ shop.stock_of("mira"), written ]).to eq([ 0, [ [ 0, 3 ] ] ])
    expect(variant.stock_entries.last).to have_attributes(reason: "own_goods", change: 3, details: { "answer" => "lost", "shop" => 0 })
    expect(lost_note).to include("so the app counts 3 units as sold.", "record them as a purchase")

    travel(1.day)
    Imports::Decisions.new(@prepared.reload, by: "owner@example.com").record_purchase(variant, quantity: 3, purchased_on: FeedSettings.business_day)
    sold_out
    automate
    expect([ shop.stock_of("mira"), variant.stock_sent ]).to eq([ 3, nil ])
  end

  it "enters a raise the shop shows, and writes one anew that did not arrive: the shop's number is older than the write" do
    mira(0, own: 3)
    sold_out
    lose_answer
    person
    shop.sell("mira", 1)
    automate
    expect(variant).to have_attributes(offered: 3, stock_sent: nil)
    expect([ shop.stock_of("mira"), written.size ]).to eq([ 2, 1 ])

    shop.sell("mira", 2)
    travel(1.day)
    Imports::Decisions.new(@prepared.reload, by: "owner@example.com").record_purchase(variant, quantity: 2, purchased_on: FeedSettings.business_day)
    travel(1.hour)
    sold_out
    lose_answer(arrives: false)
    person
    expect(shop.stock_of("mira")).to eq(0)
    automate
    expect([ shop.stock_of("mira"), variant.stock_sent, variant.offered ]).to eq([ 2, nil, 5 ])
  end

  it "is not settled by a webhook, which may come late, nor before a request can be over" do
    mira(0, own: 3)
    sold_out
    lose_answer
    person
    travel(5.minutes)
    variant.record_shop_quantity!(3, at: Time.current, via: "webhook")
    expect(variant).to be_stock_unanswered
    variant.record_shop_quantity!(3, at: Time.current, via: "reading", read_at: 5.minutes.ago)
    expect(variant).to be_stock_unanswered
    expect(Stock::Status.rows.sole).to have_attributes(due?: false, decision: have_attributes(reason: "answer_open"))
    variant.record_shop_quantity!(3, at: Time.current, via: "reading")
    expect(variant).to have_attributes(stock_unanswered?: false, offered: 3)
  end

  it "records what it sends before it is sent, and takes it back where the token was turned down" do
    mira(0, own: 3)
    seen = nil
    probe = -> { variant.stock_sent }
    shop.define_singleton_method(:set_stock) do |_variables|
      seen = probe.call
      raise Shopify::AuthenticationError, "no"
    end
    person
    expect(seen).to include("from" => 0, "to" => 3, "reason" => "own_goods")
    expect(variant.stock_sent).to be_nil
  end

  it "gives nothing back at once after a refill without an answer: the next run takes it back" do
    mira(0)
    lose_answer
    automate
    expect(shop.stock_of("mira")).to eq(2)
    give_back(@prepared)
    expect(variant).to be_giving_back
    travel(31.minutes)
    person
    expect([ shop.stock_of("mira"), variant.managed? ]).to eq([ 0, false ])
  end
end
