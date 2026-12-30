require "rails_helper"

# One answer of StoreMate's API (#21): what is kept of it, and that one wrong
# value refuses the whole.
RSpec.describe Stock::Storemate::Answer do
  # As it arrives: through JSON.
  def answer(given = api_answer) = described_class.new(JSON.parse(JSON.generate(given), freeze: true))

  def refused(given = api_answer)
    answer(given)
    nil
  rescue Stock::Storemate::Refused => e
    expect_no_canary(e.message, "the message")
    [ e.code, e.message ]
  end

  it "groups the units by purchase, with the warehouses, the sales and the closed ones" do
    given = answer(api_answer(units: [
      api_unit(101), api_unit(102, sale_linked: true, sale_status: "processing"), api_unit(103), api_unit(104, sale_linked: true, sale_status: "cancelled"), api_unit(105, sale_linked: true),
      api_unit(106, warehouse_id: 4, warehouse_name: "Shelf M"), api_unit(90, purchase_id: 7, purchase_date: "2026-11-02", purchase_paid: false, variant_deactivated: true)
    ]))

    expect(given.rows.map { |row| row.slice(:line, :storemate_purchase_id, :purchased_on, :paid, :deactivated, :amount, :units_count) }).to eq([
      { line: 1, storemate_purchase_id: 1, purchased_on: Date.new(2026, 10, 15), paid: true, deactivated: false, amount: 6, units_count: 6 },
      { line: 2, storemate_purchase_id: 7, purchased_on: Date.new(2026, 11, 2), paid: false, deactivated: true, amount: 1, units_count: 1 }
    ])
    shelf = { "warehouse" => "Shelf N", "warehouse_id" => 3 }
    # 105: a linked sale without a status is a sale all the same.
    expect(given.rows.first[:units]).to eq([
      { **shelf, "linked" => false, "closed" => false, "count" => 2 }, { **shelf, "linked" => true, "closed" => false, "count" => 2 }, { **shelf, "linked" => true, "closed" => true, "count" => 1 },
      { "warehouse" => "Shelf M", "warehouse_id" => 4, "linked" => false, "closed" => false, "count" => 1 }
    ])
    expect(given.summary).to eq("units" => 7, "without_sale" => 4, "unlinked_sales" => 0, "missing_units" => 0)
  end

  it "keeps a purchase without units, and one that lacks some, by what it lacks" do
    given = answer(api_answer(units: [ api_unit(101, variant_deactivated: true) ], without_units: [ api_without_units(1, variant_deactivated: true, quantity: 2), api_without_units(9, variant_deactivated: true, purchase_date: "2026-11-02", quantity: 3), api_without_units(10, variant_id: 61) ]))

    expect(given.rows.map { |row| row.values_at(:storemate_purchase_id, :purchased_on, :paid, :deactivated, :amount, :units_count, :title) }).to eq([
      [ 1, Date.new(2026, 10, 15), true, true, 3, 1, "Made-up Statue" ], [ 9, Date.new(2026, 11, 2), nil, true, 3, 0, "Made-up Statue" ], [ 10, Date.new(2026, 10, 15), nil, false, 1, 0, "Made-up Statue" ]
    ])
    expect(given.summary).to include("missing_units" => 6)
  end

  it "keeps a purchase that lacks units also where StoreMate leaves out whether its variant is deactivated: what the units say holds, and without one it is active" do
    lacking = ->(purchase) { api_without_units(purchase).except("variant_deactivated") }
    given = answer(api_answer(units: [ api_unit(101, variant_deactivated: true) ], without_units: [ lacking.call(1), lacking.call(9), api_without_units(10, variant_deactivated: nil) ]))

    expect(given.rows.map { |row| row.values_at(:storemate_purchase_id, :deactivated, :amount, :units_count) }).to eq([ [ 1, true, 2, 1 ], [ 9, false, 1, 0 ], [ 10, false, 1, 0 ] ])
    expect(refused(api_answer(without_units: [ api_without_units(9, variant_deactivated: "false") ]))).to eq([ "field", "StoreMate's answer: purchases_without_units, entry 1, variant_deactivated is missing or of the wrong kind." ])
  end

  it "keeps the units sold and not linked as the second file does, and what names them beside it" do
    given = answer(api_answer(sales: [ api_sale(quantity: 2, shopify_variant_id: "gid://shopify/ProductVariant/7"), api_sale(variant_id: nil, variant_title: nil), api_sale(product_id: 39) ]))

    expect(given.unlinked_sales).to eq("39" => { "60" => 1 }, "40" => { "0" => 1, "60" => 2 })
    expect(given.unlinked_sales_titles).to eq([
      { "product" => 39, "variant" => 60, "title" => "Made-up Statue", "variant_title" => "Regular", "shopify_variant_id" => nil },
      { "product" => 40, "variant" => nil, "title" => "Made-up Statue", "variant_title" => nil, "shopify_variant_id" => nil },
      { "product" => 40, "variant" => 60, "title" => "Made-up Statue", "variant_title" => "Regular", "shopify_variant_id" => "gid://shopify/ProductVariant/7" }
    ])
  end

  it "keeps the times, and takes a load of the shop's sales that is null or missing for none" do
    given = answer(api_answer(generated_at: "2026-12-29T21:00:00Z", shopify_sales_synced_at: "2026-12-29T20:55:00Z", failed_sales_count: 2))
    expect(given).to have_attributes(generated_at: Time.utc(2026, 12, 29, 21), sales_known_until: Time.utc(2026, 12, 29, 20, 55), failed_sales_count: 2)

    expect(answer(api_answer(shopify_sales_synced_at: nil)).sales_known_until).to be_nil
    expect(answer(api_answer.tap { |none| none["meta"].delete("shopify_sales_synced_at") }).sales_known_until).to be_nil
    expect(refused(api_answer(shopify_sales_synced_at: "yesterday")).first).to eq("field")
    expect(refused(api_answer(shopify_sales_synced_at: 1.minute.from_now.utc.iso8601)).first).to eq("times")
  end

  it "is the same answer in another order and at another time, and another one with any change" do
    units = [ api_unit(101), api_unit(102, warehouse_id: 4, warehouse_name: "Shelf M"), api_unit(103, purchase_id: 2) ]
    sales = [ api_sale, api_sale(variant_id: nil) ]
    before = answer(api_answer(units: units, sales: sales)).digest

    expect(answer(api_answer(units: units.reverse, sales: sales.reverse, generated_at: 5.minutes.from_now.utc.iso8601, failed_sales_count: 1)).digest).to eq(before)
    [ { units: units.drop(1) }, { units: [ *units.take(2), api_unit(103, purchase_id: 2, purchase_paid: false) ] }, { sales: [ api_sale(quantity: 2), api_sale(variant_id: nil) ] },
      { sales: [ api_sale(product_title: "Another"), api_sale(variant_id: nil) ] }, { without_units: [ api_without_units(2) ] } ].each do |change|
      expect(answer(api_answer(units: units, sales: sales, **change)).digest).not_to eq(before), change.keys.join
    end
  end

  it "keeps nothing that is not in the format" do
    given = answer(api_answer(sales: [ api_sale ], without_units: [ api_without_units(5) ]))

    expect_no_canary([ given.rows, given.unlinked_sales, given.unlinked_sales_titles, given.summary ].inspect, "the answer")
  end

  it "cuts a long title and a long SKU, and squishes them, as for the export" do
    row = answer(api_answer(units: [ api_unit(101, product_title: " Made-up \n #{'x' * 300}", variant_title: "y" * 200, sku: "z" * 300) ])).rows.sole

    expect(row[:title]).to start_with("Made-up x").and have_attributes(length: 200)
    expect(row.values_at(:variant_title, :sku).map(&:length)).to eq([ 100, 255 ])
  end

  describe "what is refused, as a whole" do
    it "is a field that is missing, in every list and in meta" do
      { units: api_unit(101), sales: api_sale, without_units: api_without_units(5) }.each do |list, entry|
        (entry.keys - StoremateApiHelpers::EXTRA.keys).each do |field|
          next if list == :without_units && field == "variant_deactivated" # May be left out there, see above.

          code, message = refused(api_answer(list => [ entry.except(field) ]))
          expect([ code, message ]).to match([ "field", /, entry 1, #{field} is missing or of the wrong kind\.\z/ ]), "#{list}: #{field}"
        end
      end
      %w[generated_at failed_sales_count units_count unlinked_sales_count purchases_without_units_count].each do |field|
        expect(refused(api_answer.tap { |given| given["meta"].delete(field) })).to eq([ "field", "StoreMate's answer: meta, #{field} is missing or of the wrong kind." ])
      end
    end

    wrong = {
      "id" => [ nil, "101", 0, -1, 1.5, 10**18 ], "purchase_id" => [ nil, "1" ], "purchase_date" => [ nil, "", "2026-02-30", "15.10.2026", "2026-10-15T00:00:00Z", 20261015 ],
      "purchase_paid" => [ nil, "true", 1 ], "product_id" => [ nil, "40" ], "variant_id" => [ "60", 0 ], "product_title" => [ 5, [ "x" ], "a\0b" ], "variant_title" => [ 5 ],
      "shopify_product_id" => [ 7, "7", "gid://shopify/ProductVariant/7", "gid://shopify/Product/7\nx", "" ], "shopify_variant_id" => [ 7, "gid://shopify/Product/7" ], "sku" => [ 5 ],
      "variant_deactivated" => [ nil, "false", 0 ], "warehouse_id" => [ nil, "3" ], "warehouse_name" => [ nil, " ", 3, "x" * 101 ], "sale_linked" => [ nil, "false", 0 ], "sale_status" => [ 5, true ]
    }
    wrong.each do |field, values|
      it "is a unit whose #{field} is of the wrong kind" do
        values.each { |value| expect(refused(api_answer(units: [ api_unit(100), api_unit(101, purchase_id: 2).merge(field => value) ]))).to eq([ "field", "StoreMate's answer: units, entry 2, #{field} is missing or of the wrong kind." ]), value.inspect }
      end
    end

    it "is a quantity that is none, less or not whole, in both other lists" do
      [ 0, -1, nil, "2", 1.5 ].each do |quantity|
        expect(refused(api_answer(sales: [ api_sale(quantity: quantity) ]))&.first).to eq("field"), quantity.inspect
        expect(refused(api_answer(without_units: [ api_without_units(5, quantity: quantity) ]))&.first).to eq("field"), quantity.inspect
      end
    end

    it "is a time of the answer without a zone or that is none" do
      [ nil, "2026-12-29 21:00", "2026-12-29T21:00:00", "2026-13-29T21:00:00Z", "2026-11-31T21:00:00Z", "2027-02-29T21:00:00+01:00", 1_767_042_000 ].each { |time| expect(refused(api_answer(generated_at: time))&.first).to eq("field"), time.inspect }
    end

    it "is a list with another number of entries than meta says" do
      expect(refused(api_answer(units_count: 2))).to eq([ "counts", "StoreMate's answer: units has 1 entries, and units_count says 2." ])
      expect(refused(api_answer(unlinked_sales_count: 1)).first).to eq("counts")
      expect(refused(api_answer(purchases_without_units_count: 1)).first).to eq("counts")
    end

    it "is a list, meta or the answer that is something else" do
      expect(refused([]).first).to eq("kind")
      expect(refused(api_answer.merge("meta" => nil)).first).to eq("kind")
      expect(refused(api_answer.except("unlinked_sales"))).to eq([ "field", "StoreMate's answer: unlinked_sales is missing or not a list." ])
      expect(refused(api_answer.merge("units" => {})).first).to eq("field")
      expect(refused(api_answer(units: [ "canary" ]))).to eq([ "kind", "StoreMate's answer: units, entry 1 is not an object." ])
    end

    it "is a unit, a purchase without units or a pair of product and variant named twice" do
      expect(refused(api_answer(units: [ api_unit(101), api_unit(101) ]))).to eq([ "twice", "StoreMate's answer: units, entry 2 is a unit that was named before." ])
      expect(refused(api_answer(without_units: [ api_without_units(5), api_without_units(5) ])).first).to eq("twice")
      expect(refused(api_answer(sales: [ api_sale, api_sale(quantity: 3) ])).first).to eq("twice")
      expect(refused(api_answer(sales: [ api_sale(variant_id: nil), api_sale(variant_id: nil) ])).first).to eq("twice")
    end

    it "is more purchases than the export may have, with units or without" do
      stub_const("Stock::Storemate::Export::MAX_PURCHASES", 2)
      units = [ api_unit(101), api_unit(102, purchase_id: 2) ]

      expect(answer(api_answer(units: units, without_units: [ api_without_units(2) ])).rows.size).to eq(2)
      expect(refused(api_answer(units: units, without_units: [ api_without_units(3) ]))).to eq([ "too_many", "StoreMate's answer has more than 2 purchases." ])
    end

    it "is a sale's status without a sale: one of the two is wrong, and the unit might look free" do
      expect(refused(api_answer(units: [ api_unit(101, sale_status: "processing") ]))).to eq([ "sale", "StoreMate's answer: units, entry 1 has a sale's status and no sale." ])
    end

    it "is an entry that says something else of its purchase or warehouse than another" do
      { purchase_date: "2026-10-16", purchase_paid: false, product_id: 41, variant_id: 61, sku: "x", variant_deactivated: true, product_title: "Another" }.each do |field, value|
        expect(refused(api_answer(units: [ api_unit(101), api_unit(102, field => value) ]))).to eq([ "apart", "StoreMate's answer: units, entry 2 says something else of its purchase than an entry before it." ])
      end
      [ { variant_id: 61 }, { purchase_date: "2026-10-16" }, { variant_deactivated: true } ].each do |change|
        expect(refused(api_answer(units: [ api_unit(101) ], without_units: [ api_without_units(1, **change) ])).first).to eq("apart"), change.inspect
      end
      expect(refused(api_answer(units: [ api_unit(101), api_unit(102, purchase_id: 2, warehouse_name: "Shelf M") ])).last).to include("of its warehouse than")
    end
  end

  describe "beside the export" do
    let(:prepared) { stocked_product(skus: %w[made-up-regular made-up-deluxe]) }
    let(:regular) { prepared.shop_variants.find_by!(sku: "made-up-regular") }
    let(:deluxe) { prepared.shop_variants.find_by!(sku: "made-up-deluxe") }
    let(:sent) { StoremateHelpers::SENT }

    # The same purchases as the two files and as the API say them.
    def purchases
      [
        [ 1, regular, { product: 40, variant: 60 }, storemate_units(free: 2, linked: 1, closed: 1, others: { sent => [ 2, 4 ] }), 0 ],
        [ 2, deluxe, { product: 40, variant: 61 }, storemate_units(free: 1), 2 ],
        [ 3, deluxe, { product: 40, variant: 61 }, [], 3 ],
        [ 4, nil, { product: 41, variant: 62 }, storemate_units(free: 1, others: { "Shelf X" => [ 1, 0 ] }), 0 ],
        [ 5, nil, { product: 42, variant: nil }, storemate_units(linked: 2), 0 ]
      ]
    end

    def files
      rows = purchases.map do |id, variant, ids, units, missing|
        changes = { product_id: ids[:product], variant_id: ids[:variant], units: units, amount: units.size + missing, order_reference: nil }
        variant ? storemate_row_for(variant, id, **changes) : storemate_row(id, **changes)
      end
      Stock::Storemate::Intake.new(by: "owner@example.com").call(purchases: storemate_file(storemate_csv(rows)), sales: storemate_file(unlinked_sales_csv([ [ 40, 60, 1 ], [ 40, nil, 2 ], [ 40, 77, 1 ] ])))
    end

    def api
      warehouses = { StoremateHelpers::SHELF => 3, sent => 4, "Shelf X" => 5 }
      number = 100
      units = purchases.flat_map do |id, variant, ids, list, _|
        list.map { |unit| api_unit(number += 1, purchase_id: id, product_id: ids[:product], variant_id: ids[:variant], **(variant ? api_shop(variant) : {}), warehouse_id: warehouses.fetch(unit.fetch(:warehouse, "Shelf N")),
                                                     warehouse_name: unit.fetch(:warehouse, "Shelf N"), sale_linked: unit.key?(:sale), sale_status: unit[:sale]) }
      end
      lacking = purchases.select { |*, missing| missing.positive? }.map { |id, variant, ids, _, missing| api_without_units(id, product_id: ids[:product], variant_id: ids[:variant], quantity: missing, **api_shop(variant)) }
      read_storemate(api_answer(units: units, without_units: lacking, sales: [ api_sale(product_id: 40, variant_id: 60), api_sale(variant_id: nil, quantity: 2), api_sale(variant_id: 77) ])).reading
    end

    def plain(holding) = holding.with(decided: nil, doubt: nil, doubts: nil)

    def holdings(upload)
      found = Stock::Storemate::Holdings.new(upload)
      # What a reading says differently on purpose: api_counts_spec.rb.
      lists = Stock::Storemate::Holdings::LISTS.without("no_units", "unreadable").index_with do |name|
        found.list(name).map { |entry| entry.is_a?(Stock::Storemate::Holdings::Holding) ? plain(entry) : entry.is_a?(Stock::Storemate::Holdings::Unmatched) ? [ entry.purchase.storemate_purchase_id, entry.reason ] : (entry.try(:storemate_purchase_id) || entry) }
      end
      [ *[ regular, deluxe ].map { |variant| plain(found.for(variant)) }, lists, found.totals, found.warehouses.map { |warehouse| warehouse.with(number: nil, before: nil) }, found.unlinked_sales, found.incomplete? ]
    end

    it "gives the same Holdings for the same purchases, whole and by the row" do
      decide_warehouses
      from_files, from_api = files, api

      expect(holdings(from_api)).to eq(holdings(from_files))
      expect(holdings(from_api).first).to have_attributes(units: 10, free: 2, linked: 6, closed: 1, unlinked_sales: 1, sold_without_variant: 2, sold_elsewhere: 1, without_units: 0)
      expect(holdings(from_api).second).to have_attributes(units: 1, free: 1, without_units: 1)

      kept = from_files.purchases.map { |purchase| purchase.attributes.except("id", "storemate_upload_id", "line") }
      read = from_api.purchases.map { |purchase| purchase.attributes.except("id", "storemate_upload_id", "line") }
      plain = ->(rows) { rows.map { |row| row.merge("units" => row["units"].map { |entry| entry.except("warehouse_id") }.to_set, "paid" => nil) } }
      expect(plain.call(read)).to eq(plain.call(kept))
    end
  end
end
