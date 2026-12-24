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

  # The next write gets no answer; arrives: whether the shop took it; error: what the app gets instead.
  def lose_answer(arrives: true, error: Faraday::ConnectionFailed.new("lost"))
    original = shop.method(:set_stock)
    once = true
    shop.define_singleton_method(:set_stock) do |variables|
      next original.call(variables) unless once

      once = false
      original.call(variables) if arrives
      raise error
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

  it "puts a stock back again that never arrived: the shop has the same number since the same moment" do
    mira(6)
    automate
    give_back(@prepared)
    lose_answer(arrives: false)
    person
    expect(variant).to be_stock_unanswered
    travel(5.minutes)
    2.times { automate }
    expect(shop.stock_of("mira")).to eq(6)
    expect(variant).to have_attributes(managed?: false, stock_sent: nil)
    expect(written).to eq([ [ 6, 2 ], [ 2, 6 ], [ 2, 6 ] ])
  end

  it "puts a stock back that a process died on before the shop took it" do
    mira(6)
    automate
    give_back(@prepared)
    lose_answer(arrives: false, error: Interrupt.new)
    expect { person }.to raise_error(Interrupt)
    travel(1.day)
    Stock::Reconciliation.new(client: shopify_client).call
    automate
    expect([ shop.stock_of("mira"), variant.managed? ]).to eq([ 6, false ])
  end

  it "takes THROTTLED for a refusal, since Shopify never ran the request, and a bare HTTP 429 for no answer" do
    mira(6)
    automate
    give_back(@prepared)
    lose_answer(arrives: false, error: Shopify::ThrottledError.new("throttled"))
    person
    expect(variant).to have_attributes(giving_back?: true, stock_sent: nil)
    lose_answer(arrives: false, error: Shopify::RateLimitedError.new("429"))
    person
    expect(variant).to be_stock_unanswered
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

  [ :person, :automate ].each do |by|
    [ 0, 1 ].each do |sold|
      it "cuts to 0 anew what never arrived, with #{sold} sold meanwhile, once the shop was read (#{by})" do
        mira(2)
        automate
        sold_out
        lose_answer(arrives: false)
        send(by)
        shop.sell("mira", sold) if sold.positive?
        travel(1.day)
        Stock::Reconciliation.new(client: shopify_client).call
        sold_out
        automate
        # The scheduled run's own doubt (decision D of #30) waits for a person where the shop shows another number.
        if by == :automate && sold.positive?
          expect(shop.stock_of("mira")).to eq(1)
          expect(Imports::Automation::MaintenanceCheck.new.summary["waiting"]).to eq("stock_in_doubt" => 1)
          person
        end
        expect([ shop.stock_of("mira"), variant.stock_sent ]).to eq([ 0, nil ])
      end
    end
  end

  # The webhook's time can lie after the one the shop gives with the quantity: no later reading is newer than it then.
  it "is settled by a reading whose time a webhook's is ahead of, by the newest number known, and that number stays" do
    mira(0, own: 3)
    sold_out
    lose_answer
    person
    read = Time.iso8601(shop.instance_eval { stock_row("mira") }["updatedAt"])
    travel(10.seconds)
    variant.record_shop_quantity!(2, at: read + 1, via: "webhook", read_at: Time.current)
    expect(Stock::Status.counts).to include("unanswered" => 1, "not_at_target" => 0)
    expect(Reports::Daily::Content.new(period_start: 1.day.ago, period_end: Time.current).call.dig("stock", "counts", "unanswered")).to eq(1)

    travel(1.day)
    expect(variant.record_shop_quantity!(3, at: read, via: "reading")).to be(false)
    expect(variant).to have_attributes(stock_unanswered?: false, stock_sent: nil, shop_available: 2, shop_available_at: read + 1, offered: 3)
    expect(Stock::Status.counts).to include("unanswered" => 0)
  end

  it "does not take an old reading's word that nothing arrived against a newer number" do
    mira(0, own: 3)
    before = variant.shop_available_at
    sold_out
    lose_answer
    person
    travel(5.minutes)
    variant.record_shop_quantity!(0, at: Time.current, via: "webhook")
    variant.record_shop_quantity!(0, at: before, via: "reading")
    expect(variant).to have_attributes(offered: 3, stock_sent: include("settled" => "assumed"))
  end

  # The app's clock and the shop's are never compared (Q6 of the review: own units sold and offered again).
  [ -300, 0, 300 ].each do |skew|
    it "offers no sold unit again where the shop's clock is #{skew} seconds off" do
      shop_clock = -> { (Time.current + skew).utc.iso8601 }
      @prepared = waiting_products({ "Mira" => { "mira" => 0 } }, supplier: supplier).values.sole
      shop.define_singleton_method(:tick) { shop_clock.call }
      read_waiting
      take_over(@prepared, own: { "mira" => 3 })
      travel(1.minute)
      sold_out
      lose_answer
      person
      travel(90.seconds)
      shop.sell("mira", 3)
      2.times { automate }
      expect([ shop.stock_of("mira"), written ]).to eq([ 0, [ [ 0, 3 ] ] ])
    end
  end

  it "takes another number of the same second for a change: something arrived or was sold" do
    mira(0, own: 3)
    before = variant.shop_available_at
    sold_out
    lose_answer
    person
    travel(5.minutes)
    variant.record_shop_quantity!(3, at: before, via: "reading")
    expect(variant).to have_attributes(offered: 3, stock_sent: nil)
  end

  it "leaves units alone that the app never touched where a cut never arrived and the stock is given back" do
    mira(6)
    lose_answer(arrives: false)
    person
    give_back(@prepared)
    shop.stock!("mira", 7)
    travel(5.minutes)
    2.times { automate }
    expect([ shop.stock_of("mira"), variant.managed?, written.size ]).to eq([ 7, false, 1 ])
  end

  it "enters a write once that a reading settled before its answer came" do
    mira(0, own: 3)
    sold_out
    original = shop.method(:set_stock)
    example = self
    shop.define_singleton_method(:set_stock) do |variables|
      original.call(variables).tap do
        example.travel(2.minutes)
        Stock::Reconciliation.new(client: example.shopify_client).call
      end
    end
    person
    expect(variant.stock_entries.pluck(:reason, :change)).to eq([ [ "take_over", 0 ], [ "own_goods", 3 ] ])
    expect(variant).to have_attributes(offered: 3, stock_sent: nil)
    automate
    expect(written.size).to eq(1)
  end

  it "says what the shop had where a cut without an answer is given back: nobody knows whether the units were sold" do
    mira(6)
    lose_answer
    automate
    travel(5.minutes)
    Stock::Reconciliation.new(client: shopify_client).call
    helpers = ApplicationController.helpers.extend(Admin::StockHelper)
    expect(helpers.give_back_text(variant)).to eq("the shop had 6 at the take-over, 4 sold since, or taken away by a write the shop did not answer: 2 stays")
    give_back(@prepared)
    automate
    expect([ shop.stock_of("mira"), variant.managed?, written.size ]).to eq([ 2, false, 1 ])
    expect(lost_note).to include("The shop had 6 at the take-over and has 2 now. Check the number in Shopify")
  end
end
