require "rails_helper"

# What the page "Discounts" reads (#16; docs/SHOPIFY.md, "Discounts"): every discount with what it is and what happens next, by the
# rules there are (Discount#state, Imports::Automation::PriceCheck, the notes
# of the runs), from the database alone.
RSpec.describe Admin::DiscountList do
  let(:today) { FeedSettings.business_day }
  let(:released) { stock_released.merge("IMPORT_AUTOMATION_PRICES" => "true") }

  def variant_of(origin: "created", **options) = stocked_product(origin: origin, skus: [ "studio-#{SecureRandom.hex(4)}" ], managed: true, **options).then { |prepared| ShopVariant.find_by!(shop_product: prepared.shop_product) }
  def discount(variant = variant_of, **changes) = variant.discounts.create!({ amount_eur: BigDecimal("50"), entered_by: "owner@example.com" }.merge(changes))
  def written(regular = "500", sale = "450", at: 2.days.ago) = { regular_price_eur: BigDecimal(regular), sale_price_eur: BigDecimal(sale), written_at: at, written_run_id: SecureRandom.uuid }
  # Ready, and nothing in the way of its plan, which these made-up products lack much of.
  def plan(blocked:) = allow(Shopify::ProductPlan).to receive(:call).and_return(instance_double(Shopify::ProductPlan::Plan, blocked?: blocked))
  def ready(row)
    plan(blocked: false)
    row.shop_variant.shop_product.prepared_product.tap { |prepared| prepared.update_columns(state: "ready", eligibility: "eligible") }
  end

  def list(state = nil, **options) = described_class.new({ "state" => state }.compact, **options)
  def rows(state = nil) = list(state).page(1)
  def ids(state = nil) = rows(state).map { |row| row.discount.id }
  def to_do(row) = rows.detect { |found| found.discount.id == row.id }.to_do

  # One of each state.
  def one_of_each
    {
      running: discount(**written), waiting: discount, over: discount(**written, ends_on: today - 1),
      lapsed: discount(ends_on: today - 3), closed: discount(**written, ends_on: today - 5, closed_at: 1.hour.ago, closed_run_id: SecureRandom.uuid)
    }
  end

  describe "the tabs" do
    it "sorts each discount by its state, and each number is what the tab lists" do
      all = with_env(released) { one_of_each.transform_values(&:id) }

      with_env(released) do
        [ :running, :waiting, :over ].each { |name| expect(ids(name.to_s)).to eq([ all[name] ]) }
        expect(ids("ended")).to eq(all.values_at(:closed, :lapsed))
        expect(ids).to match_array(all.values)
        found = list
        expect(found.state_counts).to eq(described_class::STATE_WORDS.keys.index_with { |state| ids(state).size })
        expect(found.total).to eq(5)
      end
    end

    it "shows what needs a person first, then what is over, waits and runs, the soonest last day first, and the ended ones last" do
      late, soon = discount(**written, ends_on: today + 9), discount(**written, ends_on: today + 2)
      without = discount(**written)
      closed = discount(closed_at: 1.day.ago)
      waiting = discount
      over = discount(**written, ends_on: today - 1)
      stuck = discount
      ready(waiting)
      with_env(released) { expect(ids).to eq([ stuck, over, waiting, soon, late, without, closed ].map(&:id)) }
    end

    it "takes a value it does not know for none" do
      discount
      [ "x", [ "over" ], { "a" => "b" } ].each { |value| expect(described_class.new({ "state" => value })).to have_attributes(state: nil, query: {}, total: 1) }
      expect(list("over").query).to eq("state" => "over")
    end

    it "gives the link on \"Products\" the number of the tab \"Running\"" do
      one_of_each
      discount(**written, ends_on: today)
      expect(described_class.running).to eq(2)
      expect(described_class.running).to eq(list.state_counts["running"])
    end

    it "gives the pages of a long list, the closed ones included" do
      stub_const("#{described_class}::PER_PAGE", 2)
      found = [ discount, discount(closed_at: 1.day.ago), discount(closed_at: 3.days.ago) ].map(&:id)
      pages = [ 1, 2 ].map { |number| list.then { |one| [ one.page(number).map { |row| row.discount.id }, one.pagination.slice(:page, :pages, :total) ] } }
      expect(pages).to eq([ [ found.first(2), { page: 1, pages: 2, total: 3 } ], [ found.last(1), { page: 2, pages: 2, total: 3 } ] ])
    end
  end

  it "keeps a discount whose write got no answer: over, it is still to be ended, and never among the ended ones" do
    sent = discount(ends_on: today - 1, sent: { "change" => "start", "regular" => "500.0", "price" => "450.0", "compare_at" => "500.0", "from_price" => "500.0", "from_compare_at" => nil, "run_id" => SecureRandom.uuid }, sent_at: 1.hour.ago)
    with_env(released) do
      expect(ids("over")).to eq([ sent.id ])
      expect(rows.sole.price).to have_attributes(regular: BigDecimal("500"), sale: BigDecimal("450"))
      expect(to_do(sent).sentence.to_s).to start_with("The shop did not answer the last write.")
      sent.update!(ends_on: nil, amount_eur: 60, **written)
      expect(rows.sole.changes?(today)).to be(false)
    end
    expect(to_do(sent)).to have_attributes(person?: true)
    expect(to_do(sent).sentence.to_s).to include("No scheduled run reads whether it arrived now.")
  end

  # The run asks the whole plan before it starts one (PriceCheck#plan_refusal), and so does the list.
  it "says that a person has to act where something blocks the plan of a ready product, and not of one the shop had or of an end" do
    waiting, over = discount, discount(**written, ends_on: today - 1)
    before = discount(variant_of(origin: "existing"))
    [ waiting, over ].each { |row| ready(row) }
    plan(blocked: true)
    with_env(released) do
      expect(to_do(waiting)).to have_attributes(person?: true)
      expect(to_do(waiting).sentence.to_s).to include("Something is in the way of this product")
      expect([ to_do(over).person?, to_do(before).person? ]).to eq([ false, false ])
    end
  end

  it "tells a person to close the discount of a product the shop no longer has" do
    row = discount(**written, ends_on: today - 1)
    link = row.shop_variant.shop_product
    link.prepared_product.shop_pushes.create!(dry_run: true, status: "blocked", action: "maintain", started_by: "owner@example.com", shopify_product_id: link.shopify_product_id,
                                              problems: [ { "code" => "shop_product_missing", "detail" => "", "blocks" => true } ], finished_at: Time.current)
    with_env(released) do
      expect(to_do(row)).to have_attributes(person?: true)
      expect(to_do(row).sentence.to_s).to include("no longer has this product", "End the discount")
      expect(ids("needs_you")).to eq([ row.id ])
    end
  end

  describe "the prices of a row" do
    def price(row) = rows.detect { |found| found.discount.id == row.id }.price.then { |found| [ found.regular, found.sale ] }

    it "are what the run wrote, else the prepared price of a product the import created, and not known otherwise" do
      created, existing = variant_of, variant_of(origin: "existing")
      [ created, existing ].each { |variant| variant.prepared_variant.update_columns(price_eur: BigDecimal("700")) }

      expect(price(discount(created))).to eq([ BigDecimal("700"), BigDecimal("650") ])
      expect(price(discount(existing))).to eq([ nil, nil ])
      expect(price(discount(**written("500", "450")))).to eq([ BigDecimal("500"), BigDecimal("450") ])
    end

    it "are not today's for one that was over before a run wrote it" do
      created = variant_of
      created.prepared_variant.update_columns(price_eur: BigDecimal("700"))
      expect(price(discount(created, closed_at: 1.day.ago))).to eq([ nil, nil ])
    end
  end

  describe "what happens next" do
    it "is nothing for one that runs as it was entered, and for an ended one" do
      expect([ discount(**written), discount(ends_on: today - 1), discount(closed_at: 1.day.ago) ].map { |row| to_do(row) }).to eq([ nil, nil, nil ])
    end

    it "is a person's run while no scheduled run writes prices: switched off, or stopped" do
      due = [ discount, discount(**written, ends_on: today - 1), discount(**written("500", "470")) ]
      due.zip([ "puts it into the shop", "puts the regular price back", "writes the new price" ]).each do |row, does|
        expect(to_do(row)).to have_attributes(person?: true, sentence: have_attributes(says: "No scheduled run #{does} now.", todo: PlainWords.write_stock))
      end
      expect(list.state_counts).to include("needs_you" => 3, "running" => 1)

      AutomationStop.stop!(by: "owner@example.com")
      with_env(released) { expect(to_do(due.first)).to be_person }
    end

    it "is the scheduled run's while it writes prices" do
      row = discount
      ready(row)
      with_env(released) do
        expect(to_do(row)).to have_attributes(person?: false, sentence: have_attributes(says: "A scheduled run puts it into the shop by itself, usually within the hour."))
        expect(list.state_counts).to include("needs_you" => 0, "waiting" => 1)
      end
    end

    it "is what the scheduled run waits for, and only a person's where nothing ends the wait by itself" do
      blocked, person_at = discount, discount
      ready(person_at).update_columns(run_requested_at: Time.current)
      with_env(released) do
        expect(to_do(blocked)).to have_attributes(person?: true, sentence: have_attributes(says: a_string_including("The product is not ready")))
        expect(to_do(person_at)).to have_attributes(person?: false, sentence: have_attributes(says: a_string_including("Somebody is working on this product")))
      end
    end

    it "is the take-over for a product taken in for its stock alone" do
      row = discount(variant_of(origin: "existing"))
      row.shop_variant.shop_product.prepared_product.update_columns(hold: "stock_only")
      row.shop_variant.update_columns(managed_since: nil, managed_by: nil, purchases_count_from: nil)
      with_env(released) { expect(to_do(row)).to have_attributes(person?: true, sentence: have_attributes(todo: "Take the stock over first.")) }
    end

    it "is a person's for one that runs, where the shop did not show the run's last price" do
      row = discount(**written)
      prepared = row.shop_variant.shop_product.prepared_product
      push = lambda do |dry_run, status, *codes|
        prepared.shop_pushes.create!(dry_run: dry_run, action: "maintain", status: status, started_by: Imports::Automation::BY, finished_at: Time.current, problems: codes.map { |code| { "code" => code, "detail" => "x", "blocks" => false } })
      end
      run = ImportRun.create!(stage: "dry_run", status: "done", trigger: "cli", started_at: Time.current, finished_at: Time.current, batch_limit: 1)
      ScheduledMaintenance.create!(prepared_product: prepared, import_run: run, preview: push.call(true, "planned"), shop_push: push.call(false, "incomplete", "differs_after_write"),
                                   shop_domain: ShopifyHelpers::SHOP, lowers: false, prices_only: true, started_at: Time.current, status: "incomplete", finished_at: Time.current)
      expect(to_do(row)).to have_attributes(person?: true, sentence: have_attributes(says: a_string_starting_with("The price in the shop may be wrong"), todo: PlainWords.write_stock))
    end
  end

  it "does not hold the end of a discount for an amount that was too large" do
    row = discount(**written)
    note = { "code" => "discount_not_below_price", "detail" => "#{row.shop_variant.sku}: the discount of 50.00 is not below the regular price 40.00: nothing of the variant's price is written.", "blocks" => false }
    row.shop_variant.shop_product.prepared_product.shop_pushes.create!(dry_run: true, action: "maintain", status: "planned", started_by: "owner@example.com", finished_at: Time.current, problems: [ note ])
    expect(to_do(row).label).to eq("Discount too large")
    travel_to(1.day.from_now) do
      row.update_columns(ends_on: today - 1)
      expect(to_do(row)).to have_attributes(label: nil, sentence: have_attributes(says: "No scheduled run puts the regular price back now."))
    end
  end

  # Against the stand-in shop, so that the notes are the runs' own.
  describe "a discount a run left alone" do
    let(:berlin) { Time.find_zone("Europe/Berlin") }
    let(:supplier) { create(:fnc_supplier) }

    attr_reader :shop

    before do
      stub_stock_pipeline
      open_stock_shop
    end

    def at(hour, minute = 0) = berlin.local(2026, 12, 16, hour, minute)
    def automate(time, env = {})
      allow(Shopify::Maintenance).to receive(:read_listings, &fresh_listings)
      travel_to(time) { with_env(released.merge(env)) { Imports::Automation::Run.new(workspaces: import_workspaces).call.run } }
    end
    def product = @product ||= travel_to(at(8)) { kept_product(0, supplier: supplier) }
    def enter(amount, at:, **options) = travel_to(at) { Imports::Decisions.new(product.reload, by: "owner@example.com").set_discount(kept_variant(product), amount: amount, **options) }
    def in_shop = shop.product["variants"]["nodes"].sole
    def row(time, env = released) = travel_to(time) { with_env(env) { described_class.new.page(1).sole } }

    it "names a crossed-out price somebody set in the shop, until a run no longer finds it" do
      product
      in_shop["compareAtPrice"] = "999.00"
      enter(50, at: at(9))
      automate(at(10))

      found = row(at(10, 5)).to_do
      expect(found).to have_attributes(person?: true, label: "A discount made by hand")
      expect(found.sentence.to_s).to include("#{sku_of(0)} already has a crossed-out price in the shop", "Remove the crossed-out price in Shopify.")
      expect(found.found_at).to be_within(5.minutes).of(at(10))
      # Another amount does not settle it, nor does a run that keeps the stock alone and looks at no price.
      enter(60, at: at(10, 10))
      shop.sell(sku_of(0), 2)
      automate(at(10, 20), "IMPORT_AUTOMATION_PRICES" => "false")
      expect(product.shop_pushes.last.notes.map { |note| note["code"] }).to include("values_left")
      expect(row(at(10, 25)).to_do.label).to eq("A discount made by hand")

      in_shop["compareAtPrice"] = nil
      automate(at(12))
      expect(row(at(12, 5))).to have_attributes(state: "in_shop", to_do: nil)
    end

    it "names a price somebody changed while the discount ran, also once it is over" do
      product
      enter(50, at: at(9), ends_on: "2026-12-16")
      automate(at(10))
      in_shop["price"] = "1.00"
      travel_to(at(11)) { Shopify::Push.new(by: "owner@example.com", client: shopify_client, seal: Seal::Client.new(token: nil), maintain: true).call(product.reload) }

      expect(row(at(11, 5), {})).to have_attributes(state: "in_shop", to_do: have_attributes(person?: true, label: "Discount changed in the shop"))
      expect(row(at(11) + 1.day, {})).to have_attributes(state: "over_in_shop", to_do: have_attributes(person?: true, label: "Discount changed in the shop"))
    end

    it "names an amount that is too large, until another one is entered" do
      product
      enter(50, at: at(9))
      Discount.sole.update_columns(amount_eur: BigDecimal("9000"))
      automate(at(10))
      expect(row(at(10, 5)).to_do).to have_attributes(person?: true, label: "Discount too large")

      enter(60, at: at(10, 10))
      expect(row(at(10, 15)).to_do.label).to be_nil
    end

    it "does not take the note of an earlier discount of the variant for its own" do
      product
      in_shop["compareAtPrice"] = "999.00"
      enter(50, at: at(9))
      automate(at(10))
      travel_to(at(10, 5)) { Imports::Decisions.new(product.reload, by: "owner@example.com").end_discount(kept_variant(product)) }
      enter(50, at: at(10, 6))
      found = travel_to(at(10, 7)) { with_env(released) { described_class.new({ "state" => "waiting" }).page(1).sole } }
      expect(found.to_do.label).to be_nil
    end
  end

  it "asks a fixed number of queries, whatever the number of discounts, and none of the texts of the products beyond the page" do
    read = -> { with_env(released) { statements { list.tap(&:state_counts).page(1) }.size } }
    one_of_each
    read.call
    before = read.call
    2.times { one_of_each }
    expect(read.call).to eq(before)

    stub_const("#{described_class}::PER_PAGE", 1)
    loaded = 0
    ActiveSupport::Notifications.subscribed(->(*, payload) { loaded += payload[:record_count] if payload[:class_name] == "PreparedProduct" }, "instantiation.active_record") { list.page(1) }
    expect(loaded).to eq(1)
  end

  it "writes nothing" do
    one_of_each
    expect(with_env(released) { statements { list.page(1) } }.grep_v(/\A\s*SELECT/i)).to eq([])
  end
end
