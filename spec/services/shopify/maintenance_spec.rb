require "rails_helper"

# The maintenance run: the stock the stock rule wants for the variants the
# import manages, and for a product the import created its price, cost and
# warehouse location. Nothing is created or completed.
RSpec.describe Shopify::Push, "maintaining a product" do
  include ShopifyHelpers

  let(:supplier) { create(:fnc_supplier) }
  let(:attributes) do
    {
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6", edition_size: 199,
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", variants: [ { full_price: BigDecimal("609.00") } ]
    }
  end
  let(:by) { "owner@example.com" }
  let(:sku) { "dragon-studio-messmer" }
  let(:no_seal) { Seal::Client.new(token: nil) }
  let(:reader) { shopify_client }
  let(:writer) { shopify_client(allow_mutations: true) }
  let(:reads) { [] }
  # Reads the listings again, as the synchronisation would: they are fresh afterwards.
  let(:fresh_reader) { ->(ids) { reads << ids.sort && Product.where(id: ids).update_all(last_scraped_at: Time.current) } }

  attr_reader :shop

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  # A product the import created, with a starting stock of 2.
  def created_product
    prepared = prepare(supplier_listing(**attributes)).prepared
    @shop = WritableShop.new(self)
    Shopify::ReferenceSync.call(client: shopify_client)
    described_class.new(by: by, client: writer, seal: no_seal, write: true).call(prepared.reload)
    shop.mutations.clear
    shopify_requests.clear
    prepared.reload
  end

  def maintain(prepared, write: false, confirms: nil, supplier_reader: fresh_reader)
    described_class.new(by: by, client: write ? writer : reader, seal: no_seal, write: write, maintain: true, supplier_reader: supplier_reader).call(prepared, confirms: confirms)
  end

  # A dry run, and the write that confirms it.
  def maintained(prepared, **options)
    preview = maintain(prepared, **options)
    [ preview, maintain(prepared, write: true, confirms: preview, **options) ]
  end

  def variant = ShopVariant.sole
  def codes(push) = push.problems.map { |problem| problem["code"] }
  def planned(push) = push.steps.map { |entry| [ entry["name"], entry["status"], entry["about"] ] }
  def listing(prepared) = prepared.supplier_product

  it "has nothing to do while the stock is what the rule wants, and sends queries only" do
    prepared = created_product

    push = maintain(prepared)

    expect(push).to have_attributes(action: "maintain", status: "planned", dry_run: true, steps: [])
    expect(Shopify::PushReport.verdict(push)).to eq(Shopify::PushReport::NOTHING_TO_MAINTAIN)
    expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq([ "query" ])
    expect(variant.reload).to have_attributes(shop_available: 2, shop_read_via: "reading")
  end

  describe "a refill" do
    it "is written once both units are sold and the supplier delivers: as a compare-and-set, entered in the ledger and read back" do
      prepared = created_product
      shop.sell(sku, 2)

      preview, push = maintained(prepared)

      expect(planned(preview)).to eq([ [ "stock", "planned", { "sku" => sku, "rule" => "refill", "from" => 0, "to" => 2 } ] ])
      expect(push).to have_attributes(status: "done", action: "maintain", dry_run: false)
      expect(shop.sent("SetStock").sole).to include("input" => {
        "name" => "available", "reason" => "correction",
        "quantities" => [ { "inventoryItemId" => variant.inventory_item_id, "locationId" => "gid://shopify/Location/11", "quantity" => 2, "changeFromQuantity" => 0 } ]
      })
      expect(shop.sent("SetStock").sole["key"]).to match(/\A\h{8}-\h{4}-5\h{3}-\h{4}-\h{12}\z/)
      expect(variant.stock_entries.last).to have_attributes(reason: "refill", quantity_before: 0, quantity_after: 2, change: 2, run_id: push.run_id, recorded_by: by)
      expect([ variant.offered, shop.stock_of(sku) ]).to eq([ 4, 2 ])
      expect(variant.reload.shop_read_via).to eq("push")
      expect(shop.mutations.map(&:first)).to eq(%w[SetStock])
    end

    it "is not written earlier: one unit sold leaves the other on offer" do
      prepared = created_product
      shop.sell(sku)

      expect(maintain(prepared).steps).to eq([])
      expect(reads).to eq([])
    end

    it "reads the supplier's listing again first when the reading is older than half an hour" do
      prepared = created_product
      shop.sell(sku, 2)

      maintain(prepared)

      expect(reads).to eq([ [ listing(prepared).id ] ])
    end

    it "is not written when the listing could not be read" do
      prepared = created_product
      shop.sell(sku, 2)
      failing = ->(ids) { Product.where(id: ids).update_all(last_error: { "class" => "Http::StatusError" }) }

      push = maintain(prepared, supplier_reader: failing)

      expect(push.steps).to eq([])
      expect(codes(push)).to include("supplier_unknown")
    end

    it "is no more than the supplier states" do
      prepared = created_product
      shop.sell(sku, 2)
      listing(prepared).update_columns(availability: "in_stock", stock_quantity: 1)

      expect(planned(maintain(prepared)).first.last).to include("to" => 1, "rule" => "refill")
    end

    it "waits for a plan nothing blocks" do
      prepared = created_product
      shop.sell(sku, 2)
      Imports::Decisions.new(prepared, by: by).pause("checking")

      push = maintain(prepared)

      expect(push.steps).to eq([])
      expect(codes(push)).to include("plan_blocked", "refill_waits")
      expect(reads).to eq([])
    end

    # Owner, 2026-12-30 (#182), with a state the import itself gave.
    it "does not wait for an open review once the shop has the product active, while a price does, and waits for it as a draft" do
      prepared = created_product
      shop.sell(sku, 2)
      shop.product["variants"]["nodes"].sole["price"] = "1.00"
      prepared.update!(review_note: "The price looks low")
      Imports::State.refresh!(prepared)
      expect(prepared).to have_attributes(state: "review", eligibility: "manual_review")
      expect(codes(maintain(prepared))).to include("plan_blocked", "refill_waits")

      # The run that reads the product as active is the first that says so; the next one refills.
      shop.product["status"] = "ACTIVE"
      maintain(prepared)
      push = maintain(prepared)

      expect(planned(push)).to eq([ [ "stock", "planned", { "sku" => sku, "rule" => "refill", "from" => 0, "to" => 2 } ] ])
      expect(codes(push)).to eq([ "review_open" ])

      # Set back to a draft by hand since: the run goes by the status it reads itself.
      %w[DRAFT ARCHIVED].each do |status|
        shop.product["status"] = "ACTIVE"
        maintain(prepared)
        shop.product["status"] = status
        push = maintain(prepared, write: true)
        expect(push.steps).to eq([])
        expect(codes(push)).to include("plan_blocked", "refill_waits")
      end
      expect(shop.stock_of(sku)).to eq(0)
    end

    # Owner, 2026-12-22 (#104): beside a link, what only the wider rule
    # finds is a note of the plan and stops nothing.
    it "does not wait for a person's word on another product whose name agrees only by the wider rule" do
      prepared = created_product
      other = shop_product("id" => "gid://shopify/Product/7009", "title" => "Elden Ring - Impaler | Resin Statue | by Dragon Studio")
      shop.products[other["id"]] = other
      shop.sell(sku, 2)

      push = maintain(prepared)

      expect(push.matches.detect { |match| match["product_id"] == other["id"] }).to include("basis" => "similar", "agreed" => a_hash_including("whole" => false))
      expect(planned(push)).to eq([ [ "stock", "planned", { "sku" => sku, "rule" => "refill", "from" => 0, "to" => 2 } ] ])
      expect(codes(push)).not_to include("plan_blocked", "refill_waits")
    end
  end

  describe "lowering" do
    it "takes the offer to 0 when the supplier sold out, also while something blocks the plan" do
      prepared = created_product
      listing(prepared).update_columns(availability: "out_of_stock", last_scraped_at: Time.current)
      Imports::Decisions.new(prepared, by: by).pause("checking")

      _, push = maintained(prepared)

      expect(push.status).to eq("done")
      expect(shop.stock_of(sku)).to eq(0)
      expect(variant.stock_entries.last).to have_attributes(reason: "sold_out", quantity_before: 2, quantity_after: 0, change: -2)
    end

    # The owner's rule changed (2026-12-11, confirmed 2026-12-13): a closed
    # listing no longer keeps its stock until a person says it is sold out;
    # it is treated like one that sold out. This example replaces "keeps the
    # stock of a closed listing and says why".
    it "takes the offer of a closed listing to 0: a compare-and-set, entered in the ledger and read back" do
      prepared = created_product
      listing(prepared).update_columns(availability: "discontinued", last_scraped_at: 3.days.ago)

      preview, push = maintained(prepared)

      expect(planned(preview)).to eq([ [ "stock", "planned", { "sku" => sku, "rule" => "listing_closed", "from" => 2, "to" => 0 } ] ])
      expect(push.status).to eq("done")
      expect(shop.sent("SetStock").sole.dig("input", "quantities", 0)).to include("quantity" => 0, "changeFromQuantity" => 2)
      expect(variant.stock_entries.last).to have_attributes(reason: "listing_closed", quantity_before: 2, quantity_after: 0, change: -2, run_id: push.run_id, details: { "rule" => "listing_closed" })
      expect([ shop.stock_of(sku), variant.reload.shop_available, variant.shop_read_via ]).to eq([ 0, 0, "push" ])
      # A lowering rests on the last reading: nothing is read for it.
      expect(reads).to eq([])
      expect(codes(push)).not_to include("listing_closed", "differs_after_write")
    end

    it "offers the owner's own units at a closed listing" do
      prepared = created_product
      shop.sell(sku)
      Imports::Decisions.new(prepared, by: by).record_purchase(variant, quantity: 3, purchased_on: Date.current, reference: "PO-1")
      listing(prepared).update_columns(availability: "discontinued", last_scraped_at: Time.current)

      _, push = maintained(prepared)

      expect(push.status).to eq("done")
      expect(shop.stock_of(sku)).to eq(2)
      expect(variant.stock_entries.last).to have_attributes(reason: "own_goods", quantity_before: 1, quantity_after: 2)
    end

    it "takes the offer of a closed listing to 0 while something blocks the plan" do
      prepared = created_product
      listing(prepared).update_columns(availability: "discontinued", last_scraped_at: Time.current)
      Imports::Decisions.new(prepared, by: by).pause("checking")

      _, push = maintained(prepared)

      expect(push.status).to eq("done")
      expect(codes(push)).to include("plan_blocked")
      expect(shop.stock_of(sku)).to eq(0)
      expect(variant.stock_entries.last).to have_attributes(reason: "listing_closed", quantity_before: 2, quantity_after: 0, change: -2)
    end

    # The plan's assumption, read from the code: the run works from the
    # shop's variants, not from the plan's, so it reaches the stock of a
    # product that is excluded because its listing is gone.
    it "takes the offer of a gone listing to 0 for a product excluded because of it" do
      prepared = created_product
      listing(prepared).update_columns(availability: "discontinued", delisted_at: Time.current, last_error: { "class" => "Http::NotFoundError" })
      prepared = prepare(prepared).prepared
      expect(prepared.state).to eq("excluded")
      expect(prepared.exclusion_reasons.map { |reason| reason["code"] }).to include("supplier_delisted")

      preview, push = maintained(prepared)

      expect(planned(preview)).to eq([ [ "stock", "planned", { "sku" => sku, "rule" => "listing_closed", "from" => 2, "to" => 0 } ] ])
      expect(push.status).to eq("done")
      expect(shop.stock_of(sku)).to eq(0)
      expect(variant.stock_entries.last).to have_attributes(reason: "listing_closed", quantity_before: 2, quantity_after: 0, change: -2)
    end

    it "lowers nothing for a closed listing while a successor listing is proposed for the product, and says why" do
      prepared = created_product
      listing(prepared).update_columns(availability: "discontinued", last_scraped_at: Time.current)
      SuccessorCandidate.create!(prepared_product: prepared, successor: create(:prepared_product))

      push = maintain(prepared)

      expect(push.steps).to eq([])
      note = push.problems.detect { |problem| problem["code"] == "successor_proposed" }
      expect(note["detail"]).to include(sku, "The listing is closed.", "A successor listing is proposed", "Nothing is lowered or refilled until the proposal is decided.")
    end

    it "lowers nothing for a closed listing whose last reading failed: what it has is not known" do
      prepared = created_product
      listing(prepared).update_columns(availability: "discontinued", last_scraped_at: 1.day.ago, last_error: { "class" => "Http::NotFoundError" })

      push = maintain(prepared)

      expect(push.steps).to eq([])
      expect(codes(push)).to include("supplier_unknown")
      expect(codes(push)).not_to include("listing_closed")
    end
  end

  it "offers the owner's own units: one sold, three bought, two on offer" do
    prepared = created_product
    shop.sell(sku)
    Imports::Decisions.new(prepared, by: by).record_purchase(variant, quantity: 3, purchased_on: Date.current, reference: "PO-1")

    _, push = maintained(prepared)

    expect(push.status).to eq("done")
    expect(shop.stock_of(sku)).to eq(2)
    expect(variant.stock_entries.last).to have_attributes(reason: "own_goods", quantity_before: 1, quantity_after: 2)
  end

  # #104: whether the shop has a second product like it is no reason to go
  # on selling what the supplier no longer delivers.
  describe "while the shop's products are not read completely" do
    def note(push) = push.notes.detect { |problem| problem["code"] == "plan_blocked" }

    it "takes the offer to 0 when the supplier sold out, and says what was not read" do
      prepared = created_product
      listing(prepared).update_columns(availability: "out_of_stock", last_scraped_at: Time.current)
      shop.uncounted = 1

      preview, push = maintained(prepared)

      expect(preview).to have_attributes(status: "planned", shop_not_read?: true, matches: nil)
      expect(preview.steps_after_readings.map { |step| step["name"] }).to eq(%w[stock])
      expect(note(preview)["detail"]).to include("Something blocks the plan (shop_not_read): there is no refill", "were not read completely: the shop counts 2, and 1 were read.")
      expect(push.status).to eq("done")
      expect(shop.stock_of(sku)).to eq(0)
    end

    it "does so also where the request for them failed" do
      prepared = created_product
      listing(prepared).update_columns(availability: "out_of_stock", last_scraped_at: Time.current)
      shop.on("ShopCatalogue") { raise Faraday::ConnectionFailed, "reset" }

      expect(maintained(prepared).last.status).to eq("done")
      expect(shop.stock_of(sku)).to eq(0)
    end

    it "does so also where the shop has more variants with its SKUs than one answer holds" do
      prepared = created_product
      listing(prepared).update_columns(availability: "out_of_stock", last_scraped_at: Time.current)
      allow(shop).to receive(:existing_variants).and_return("productVariants" => page([], more: true, cursor: "c"))

      preview, push = maintained(prepared)

      expect(note(preview)["detail"]).to include("(skus_not_read)", "more variants with these SKUs than one answer holds")
      expect(preview).not_to be_shop_not_read
      expect(push.status).to eq("done")
      expect(shop.stock_of(sku)).to eq(0)
    end

    it "does so also where the list lacks another product the import just created" do
      prepared = created_product
      create(:prepared_product).create_shop_product!(shopify_product_id: "gid://shopify/Product/7009", origin: "created", linked_by: by)
      listing(prepared).update_columns(availability: "out_of_stock", last_scraped_at: Time.current)

      preview, push = maintained(prepared)

      expect(note(preview)["detail"]).to include("(shop_not_read)", "gid://shopify/Product/7009, which the import created within the last hour")
      expect(push.status).to eq("done")
      expect(shop.stock_of(sku)).to eq(0)
    end

    it "offers the owner's own units" do
      prepared = created_product
      Imports::Decisions.new(prepared, by: by).record_purchase(variant, quantity: 3, purchased_on: Date.current, reference: "PO-1")
      shop.uncounted = 1

      expect(maintained(prepared).last.status).to eq("done")
      expect(shop.stock_of(sku)).to eq(3)
    end

    it "ends a discount, and starts none" do
      prepared = created_product
      decisions = Imports::Decisions.new(prepared, by: by)
      decisions.set_discount(variant, amount: 50)
      shop.uncounted = 1
      expect(maintain(prepared).steps_after_readings).to eq([])

      shop.uncounted = 0
      maintained(prepared)
      decisions.end_discount(variant)
      shop.uncounted = 1
      preview, push = maintained(prepared)

      expect(preview.steps_after_readings.sole["variables"]["variants"].sole).to include("compareAtPrice" => nil)
      expect(push.status).to eq("done")
    end

    it "refills nothing and writes no higher price" do
      prepared = created_product
      shop.sell(sku, 2)
      node = shop.product["variants"]["nodes"].sole
      node["price"] = "1.00"
      shop.uncounted = 1

      push = maintain(prepared)

      expect(push.steps_after_readings).to eq([])
      expect(codes(push)).to include("plan_blocked", "refill_waits")
      expect(reads).to eq([])

      shop.uncounted = 0
      expect(maintain(prepared).steps.map { |step| step["name"] }).to match_array(%w[stock prices])
    end
  end

  describe "a sale while the run works" do
    it "makes the write fail instead of being overwritten: nothing is entered, and the run is incomplete" do
      prepared = created_product
      shop.sell(sku)
      Imports::Decisions.new(prepared, by: by).record_purchase(variant, quantity: 3, purchased_on: Date.current, reference: "PO-1")
      preview = maintain(prepared)
      shop.sell_before_write(sku)

      push = maintain(prepared, write: true, confirms: preview)

      expect(push.status).to eq("incomplete")
      expect(codes(push)).to include("stock_changed_meanwhile")
      expect(push.steps.sole).to include("status" => "refused", "errors" => [ a_hash_including("code" => "CHANGE_FROM_QUANTITY_STALE") ])
      expect(shop.stock_of(sku)).to eq(0)
      expect(variant.stock_entries.map(&:reason)).to eq([ "starting_stock" ])
      expect(Shopify::PushReport.verdict(push)).to eq(Shopify::PushReport::MAINTENANCE.fetch("incomplete"))
    end

    # The webhook of the sale comes before the shop's refusal: StoreMate's count knows the unit is sold (#21).
    it "logs what was sold in between, once the shop refused the write" do
      prepared = created_product
      shop.sell(sku)
      Imports::Decisions.new(prepared, by: by).record_purchase(variant, quantity: 3, purchased_on: Date.current, reference: "PO-1")
      preview = maintain(prepared)
      shop.sell_before_write(sku)
      allow_any_instance_of(ShopVariant).to receive(:stock_sent!).and_wrap_original do |sent, *args, **given|
        sent.call(*args, **given)
        sent.receiver.record_shop_quantity!(0, at: Time.current, via: "webhook", location: sent.receiver.location_id, read_at: Time.current)
      end

      expect(maintain(prepared, write: true, confirms: preview).steps.sole).to include("status" => "refused")
      expect(variant.reload.stock_unanswered?).to be(false)
      expect(variant.shop_quantities.reject(&:lowest_only).last).to have_attributes(available: 0, sold: 2)
    end

    it "sends nothing when the shop's number is not the one the preview saw" do
      prepared = created_product
      shop.sell(sku, 2)
      preview = maintain(prepared)
      shop.stock!(sku, 1)

      push = maintain(prepared, write: true, confirms: preview)

      expect(push.status).to eq("blocked")
      expect(codes(push)).to eq([ "preview_outdated" ])
      expect(shop.mutations).to be_empty
    end
  end

  describe "price, cost and warehouse location of a product the import created" do
    it "raises the price to the plan's, never lowers it, and follows the cost both ways" do
      prepared = created_product
      shop.product["variants"]["nodes"].sole.merge!("price" => "500.00")
      shop.product["variants"]["nodes"].sole["inventoryItem"]["unitCost"] = { "amount" => "999.00" }

      preview, push = maintained(prepared)

      expect(preview.steps.map { |entry| entry["name"] }).to eq([ "prices" ])
      expect(push.status).to eq("done")
      planned = Shopify::ProductPlan.call(prepared).variants.sole
      expect(BigDecimal(planned["price"])).to be > BigDecimal("500.00")
      expect(shop.product["variants"]["nodes"].sole).to include("price" => planned["price"])
      expect(shop.product["variants"]["nodes"].sole.dig("inventoryItem", "unitCost", "amount")).to eq(planned["cost"])

      shop.product["variants"]["nodes"].sole["price"] = "9999.00"
      lowered = maintain(prepared)
      expect(lowered.steps).to eq([])
      expect(codes(lowered)).to include("price_kept")
    end

    it "sets the warehouse location the plan says" do
      prepared = created_product
      prepared.update_columns(warehouse_location: "Warehouse China")

      preview, push = maintained(prepared)

      expect(planned(preview).sole.first(2)).to eq([ "warehouse_location", "planned" ])
      expect(push.status).to eq("done")
      expect(shop.product["metafields"]["nodes"].detect { |field| field["key"] == "warehouse_location" }["value"]).to eq("gid://shopify/Metaobject/602")
    end

    it "are left alone while something blocks the plan" do
      prepared = created_product
      shop.product["variants"]["nodes"].sole.merge!("price" => "500.00")
      Imports::Decisions.new(prepared, by: by).pause("checking")

      expect(maintain(prepared).steps).to eq([])
    end
  end

  # The scheduled run keeps the stock alone (#30, part 1): told values:
  # false, a maintenance run asks for no price, cost or discount, and for no
  # warehouse location the plan names ("Released in China" for goods that
  # arrived: warehouse_place_spec.rb), and says so. A person's run is what it always was.
  describe "keeping the stock alone (values: false)" do
    def stock_only(prepared, write: false, confirms: nil)
      described_class.new(by: by, client: write ? writer : reader, seal: no_seal, write: write, maintain: true, values: false,
                          supplier_reader: fresh_reader).call(prepared, confirms: confirms)
    end

    it "sends the stock and no price, cost, warehouse location or discount, and notes values_left; the default still plans them" do
      prepared = created_product
      shop.sell(sku, 2)
      shop.product["variants"]["nodes"].sole.merge!("price" => "500.00")
      shop.product["variants"]["nodes"].sole["inventoryItem"]["unitCost"] = { "amount" => "999.00" }
      prepared.update_columns(warehouse_location: "Warehouse China")
      Imports::Decisions.new(prepared, by: by).set_discount(variant, amount: 50)

      preview = stock_only(prepared)
      expect(preview.steps.map { |entry| entry["name"] }).to eq([ "stock" ])
      expect(codes(preview)).to include("values_left")
      expect(preview.notes.detect { |note| note["code"] == "values_left" }["detail"]).to eq(Shopify::Maintenance::VALUES_LEFT)

      push = stock_only(prepared, write: true, confirms: preview)
      expect(push.status).to eq("done")
      expect(shop.mutations.map(&:first)).to eq(%w[SetStock])
      expect(shop.product["variants"]["nodes"].sole).to include("price" => "500.00", "compareAtPrice" => nil)
      expect(variant.discounts.sole).to have_attributes(written_at: nil, closed_at: nil)

      persons = maintain(prepared)
      expect(persons.steps.map { |entry| entry["name"] }).to include("prices", "warehouse_location")
      expect(codes(persons)).not_to include("values_left")
    end

    it "is told from a person's run by the dry run it rests on: a write of the whole run does not take a dry run of the stock alone" do
      prepared = created_product
      shop.product["variants"]["nodes"].sole.merge!("price" => "500.00")
      shop.sell(sku, 2)
      preview = stock_only(prepared)

      push = maintain(prepared, write: true, confirms: preview)

      expect(push).to have_attributes(status: "blocked")
      expect(codes(push)).to include("preview_outdated")
      expect(shop.mutations).to be_empty
    end
  end

  # A fixed amount a person entered (owner, 2026-12-10; #14): the one way a
  # run lowers a price.
  describe "a discount" do
    def node = shop.product["variants"]["nodes"].sole
    def regular_of(prepared) = BigDecimal(Shopify::ProductPlan.call(prepared).variants.sole["price"])
    def money(value) = Shopify::ProductPlan.amount(value)
    def discount!(prepared, amount, **options) = Imports::Decisions.new(prepared, by: by).set_discount(variant, amount: amount, **options)
    def prices(push) = push.steps.detect { |entry| entry["name"] == "prices" }
    def sent_prices = shop.sent("UpdateVariants").flat_map { |variables| variables["variants"] }

    it "is written while it is on: the regular price less the amount, the regular price crossed out, recorded and read back" do
      prepared = created_product
      regular = regular_of(prepared)
      discount!(prepared, 50)
      allow(EventLog).to receive(:info).and_call_original

      preview, push = maintained(prepared)

      expect(prices(preview)).to include("status" => "planned", "variables" => {
        "productId" => shop.product["id"], "variants" => [ { "id" => node["id"], "price" => money(regular - 50), "compareAtPrice" => money(regular) } ]
      })
      expect(prices(preview)["about"]["variants"].sole).to include("sku" => sku, "discount" => { "change" => "starts", "amount" => "50.00", "regular" => money(regular) })
      expect(push.status).to eq("done")
      expect(node).to include("price" => money(regular - 50), "compareAtPrice" => money(regular))
      expect(variant.discounts.sole).to have_attributes(regular_price_eur: regular, sale_price_eur: regular - 50, written_run_id: push.run_id, written_at: be_present, closed_at: nil)
      expect(EventLog).to have_received(:info).with("shopify.discount", prepared_product: prepared.id, shop_variant: variant.shopify_variant_id, change: "started")
      expect(prepared.reload.variants.sole.price_eur).to eq(regular)
    end

    it "has nothing more to send while nothing changed, and is not raised back by the upward-only rule" do
      prepared = created_product
      discount!(prepared, 50)
      maintained(prepared)

      again = maintain(prepared)

      expect(again.steps).to eq([])
      expect(codes(again)).not_to include("price_kept")
      expect(variant.discounts.sole.run_due?(FeedSettings.business_day)).to be(false)
    end

    it "ends after its last day: the regular price is back, the compare-at price is removed, and the discount is closed" do
      prepared = created_product
      regular = regular_of(prepared)
      discount!(prepared, 50, ends_on: FeedSettings.business_day)
      first = maintained(prepared).last
      variant.discounts.sole.update_columns(ends_on: FeedSettings.business_day - 1)

      preview, push = maintained(prepared)

      expect(prices(preview)["variables"]["variants"]).to eq([ { "id" => node["id"], "price" => money(regular), "compareAtPrice" => nil } ])
      expect(prices(preview)["about"]["variants"].sole["discount"]).to include("change" => "ends", "amount" => "50.00")
      expect(push.status).to eq("done")
      expect(node).to include("price" => money(regular), "compareAtPrice" => nil)
      expect(variant.discounts.sole).to have_attributes(closed_run_id: push.run_id, closed_at: be_present, written_run_id: first.run_id)
      expect(maintain(prepared).steps).to eq([])
    end

    it "ends once a person took it back" do
      prepared = created_product
      regular = regular_of(prepared)
      discount!(prepared, 50)
      maintained(prepared)
      Imports::Decisions.new(prepared, by: by).end_discount(variant)
      allow(EventLog).to receive(:info).and_call_original

      _, push = maintained(prepared)

      expect(push.status).to eq("done")
      expect(node).to include("price" => money(regular), "compareAtPrice" => nil)
      expect(variant.discounts.sole.state(FeedSettings.business_day)).to eq("closed")
      expect(EventLog).to have_received(:info).with("shopify.discount", prepared_product: prepared.id, shop_variant: variant.shopify_variant_id, change: "ended")
    end

    it "follows a regular price that rose meanwhile: both are written again with the same amount off" do
      prepared = created_product
      regular = regular_of(prepared)
      discount!(prepared, 50)
      maintained(prepared)
      prepared.variants.sole.update_columns(price_eur: regular + 100)

      preview, push = maintained(prepared)

      expect(prices(preview)["variables"]["variants"]).to eq([ { "id" => node["id"], "price" => money(regular + 50), "compareAtPrice" => money(regular + 100) } ])
      expect(prices(preview)["about"]["variants"].sole["discount"]).to include("change" => "follows", "regular" => money(regular + 100))
      expect(push.status).to eq("done")
      expect(variant.discounts.sole).to have_attributes(regular_price_eur: regular + 100, sale_price_eur: regular + 50)
    end

    it "keeps its regular price where the plan's fell, and writes another amount off it" do
      prepared = created_product
      regular = regular_of(prepared)
      discount!(prepared, 50)
      maintained(prepared)
      prepared.variants.sole.update_columns(price_eur: regular - 200)
      expect(maintain(prepared).steps).to eq([])

      discount!(prepared, "80")
      expect(variant.discounts.sole.run_due?(FeedSettings.business_day)).to be(true)
      _, push = maintained(prepared)

      expect(push.status).to eq("done")
      expect(node).to include("price" => money(regular - 80), "compareAtPrice" => money(regular))
      expect(variant.discounts.sole).to have_attributes(regular_price_eur: regular, sale_price_eur: regular - 80)
    end

    it "starts from the shop's price where it is above the plan's: no price_kept, and the cost still follows" do
      prepared = created_product
      regular = regular_of(prepared)
      node["price"] = money(regular + 100)
      node["inventoryItem"]["unitCost"] = { "amount" => "999.00" }
      discount!(prepared, 50)

      preview, push = maintained(prepared)

      cost = Shopify::ProductPlan.call(prepared).variants.sole["cost"]
      expect(codes(preview)).not_to include("price_kept")
      expect(prices(preview)["variables"]["variants"]).to eq([
        { "id" => node["id"], "price" => money(regular + 50), "compareAtPrice" => money(regular + 100), "inventoryItem" => { "cost" => cost } }
      ])
      expect(push.status).to eq("done")
      expect(node.dig("inventoryItem", "unitCost", "amount")).to eq(cost)
    end

    it "is the only way a run lowers a price: without one it sends no lower price and no compare-at price" do
      prepared = created_product
      regular = regular_of(prepared)
      discount!(prepared, 50, ends_on: FeedSettings.business_day)
      Imports::Decisions.new(prepared, by: by).end_discount(variant)
      discount!(prepared, 30, ends_on: FeedSettings.business_day)
      variant.discounts.last.update_columns(ends_on: FeedSettings.business_day - 1)
      node["price"] = money(regular - 100)

      _, push = maintained(prepared)

      expect(push.status).to eq("done")
      expect(sent_prices).to eq([ { "id" => node["id"], "price" => money(regular) } ])
      node["price"] = money(regular + 100)
      expect(maintain(prepared).steps).to eq([])
      expect(variant.discounts.map { |row| row.state(FeedSettings.business_day) }).to eq(%w[closed lapsed])
    end

    # Owner, 2026-12-13 (open decision 1 of #14): the end of a discount is
    # always written; its start and its follow wait, its regular price being the plan's.
    describe "while something blocks the plan" do
      def hold(prepared) = Imports::Decisions.new(prepared, by: by).pause("checking")
      def release(prepared) = Imports::Decisions.new(prepared, by: by).release

      it "is not started or followed, and a stop of it is not reported" do
        prepared = created_product
        regular = regular_of(prepared)
        node["compareAtPrice"] = money(regular + 10)
        discount!(prepared, 50)
        hold(prepared)

        push = maintain(prepared)

        expect(push.steps).to eq([])
        expect(push.problems).to include(a_hash_including("code" => "plan_blocked", "detail" => a_string_including(
          "no price or cost is written, and no discount is started or followed. Lowering, the owner's own units, the end of a discount and \"Released in China\" for goods that arrived are."
        )))
        expect(codes(push)).not_to include("compare_at_in_shop")

        node["compareAtPrice"] = nil
        release(prepared)
        maintained(prepared)
        discount!(prepared, 80)
        hold(prepared)

        expect(maintain(prepared).steps).to eq([])
        expect(variant.discounts.sole).to have_attributes(amount_eur: BigDecimal("80"), sale_price_eur: regular - 50)
        expect(node).to include("price" => money(regular - 50), "compareAtPrice" => money(regular))
      end

      it "is ended all the same: the regular price is back, and nothing else of the variant is written" do
        prepared = created_product
        regular = regular_of(prepared)
        discount!(prepared, 50)
        maintained(prepared)
        Imports::Decisions.new(prepared, by: by).end_discount(variant)
        hold(prepared)
        node["inventoryItem"]["unitCost"] = { "amount" => "1.00" }

        preview, push = maintained(prepared)

        expect(codes(preview)).to include("plan_blocked")
        expect(prices(preview)["variables"]["variants"]).to eq([ { "id" => node["id"], "price" => money(regular), "compareAtPrice" => nil } ])
        expect(preview.steps.map { |entry| entry["name"] }).to eq([ "prices" ])
        expect(push.status).to eq("done")
        expect(node).to include("price" => money(regular), "compareAtPrice" => nil)
        expect(node.dig("inventoryItem", "unitCost", "amount")).to eq("1.00")
        expect(variant.discounts.sole).to have_attributes(closed_run_id: push.run_id, closed_at: be_present)
        expect(maintain(prepared).steps).to eq([])
      end

      it "reports a stop of its end, and overwrites nothing" do
        prepared = created_product
        regular = regular_of(prepared)
        discount!(prepared, 50)
        maintained(prepared)
        Imports::Decisions.new(prepared, by: by).end_discount(variant)
        hold(prepared)
        node["price"] = money(regular - 70)

        push = maintain(prepared)

        expect(push.steps).to eq([])
        expect(codes(push)).to include("plan_blocked", "discount_changed_in_shop")
        expect(variant.discounts.sole.state(FeedSettings.business_day)).to eq("over_in_shop")
      end
    end

    it "is not overwritten where the shop's price changed during it: a note naming both, and the stock is still written" do
      prepared = created_product
      regular = regular_of(prepared)
      discount!(prepared, 50)
      maintained(prepared)
      shop.mutations.clear
      node["price"] = money(regular - 70)
      shop.sell(sku, 2)

      preview, push = maintained(prepared)

      expect(preview.steps.map { |entry| entry["name"] }).to eq([ "stock" ])
      expect(push.problems).to include(a_hash_including("code" => "discount_changed_in_shop", "blocks" => false, "detail" =>
        "#{sku}: the run wrote the price #{money(regular - 50)} and the compare-at price #{money(regular)}, and the shop has #{money(regular - 70)} and #{money(regular)}: " \
        "nothing is overwritten. Set the two in the shop as the run wrote them, and the run goes on."))
      expect(push.status).to eq("done")
      expect(shop.mutations.map(&:first)).to eq(%w[SetStock])
      expect(node["price"]).to eq(money(regular - 70))
    end

    it "is not ended where the shop's compare-at price changed during it: the shop's prices stay, and the discount stays open" do
      prepared = created_product
      discount!(prepared, 50)
      maintained(prepared)
      node["compareAtPrice"] = "9999.00"
      Imports::Decisions.new(prepared, by: by).end_discount(variant)

      push = maintain(prepared)

      expect(push.steps).to eq([])
      expect(codes(push)).to include("discount_changed_in_shop")
      expect(variant.discounts.sole.state(FeedSettings.business_day)).to eq("over_in_shop")
    end

    # Another variant in its place is not the one the discount was for.
    it "is noted and left alone where the shop no longer has its variant" do
      prepared = created_product
      regular = regular_of(prepared)
      discount!(prepared, 50)
      maintained(prepared)
      Imports::Decisions.new(prepared, by: by).end_discount(variant)
      gone = variant.shopify_variant_id
      node.merge!("id" => "gid://shopify/ProductVariant/404", "price" => money(regular), "compareAtPrice" => nil)

      push = maintain(prepared)

      expect(push.problems).to include(a_hash_including("code" => "discount_variant_missing", "detail" => "#{sku}: the shop no longer has the variant #{gone} the discount of 50.00 is for: nothing of it is written."))
      expect(push.steps).to eq([])
      expect(variant.discounts.sole.state(FeedSettings.business_day)).to eq("over_in_shop")
    end

    # A draft is activated only as it was planned: a discounted price is a difference like any other.
    it "keeps a draft from being activated while it is in the shop" do
      prepared = created_product
      activation = -> { described_class.new(by: by, client: reader, seal: no_seal, activate: true).call(prepared) }
      expect(codes(activation.call)).not_to include("draft_differs")
      discount!(prepared, 50)
      maintained(prepared)

      push = activation.call

      expect(push.problems).to include(a_hash_including("code" => "draft_differs", "detail" => a_string_including("variant.price")))
      expect(push.steps).to eq([])
    end

    # A request whose answer never came says nothing of what the shop did
    # with it: the next readings do.
    describe "without an answer" do
      let(:today) { FeedSettings.business_day }

      # The shop takes the write and the answer is lost, or it never arrives.
      def lose(arrives:) = arrives ? shop.on("UpdateVariants") { raise Faraday::TimeoutError, "execution expired" } : shop.respond("UpdateVariants") { raise Faraday::TimeoutError, "execution expired" }

      def lost_write(prepared, arrives:)
        lose(arrives: arrives)
        maintained(prepared).last.tap { shop.on("UpdateVariants") { } && shop.respond("UpdateVariants") }
      end

      def take_back(prepared) = Imports::Decisions.new(prepared, by: by).end_discount(variant)
      def discount = variant.discounts.order(:id).last

      it "adopts a start the shop took, and ends it like every other" do
        prepared = created_product
        regular = regular_of(prepared)
        discount!(prepared, 50, ends_on: today)

        push = lost_write(prepared, arrives: true)

        expect(push.status).to eq("failed")
        expect(node).to include("price" => money(regular - 50), "compareAtPrice" => money(regular))
        expect(discount).to have_attributes(written_at: nil, unanswered?: true, sent_at: be_present)
        expect(discount.sent).to include("change" => "start", "run_id" => push.run_id)
        # Over before anything settled it: a run's to settle, never "over before a run wrote it".
        expect([ discount.state(today), discount.state(today + 1), discount.run_due?(today + 1) ]).to eq([ "waiting", "over_in_shop", true ])

        discount.update_columns(ends_on: today - 1)
        maintained(prepared).each { |run| expect(codes(run)).not_to include("compare_at_in_shop", "discount_changed_in_shop") }

        expect(node).to include("price" => money(regular), "compareAtPrice" => nil)
        expect(discount).to have_attributes(closed?: true, closed_run_id: be_present, written_run_id: push.run_id, sent: nil, sent_at: nil)
      end

      it "stays open where a person ends it before a run settled it, and the shop gets its price back" do
        prepared = created_product
        regular = regular_of(prepared)
        discount!(prepared, 50)
        lost_write(prepared, arrives: true)

        take_back(prepared)

        expect(discount).to have_attributes(closed?: false, ended?: true)
        maintained(prepared)
        expect(node).to include("price" => money(regular), "compareAtPrice" => nil)
        expect(discount).to be_closed
      end

      it "writes it anew where the shop still has what it had, but not while the request may still arrive" do
        prepared = created_product
        discount!(prepared, 50)
        lost_write(prepared, arrives: false)

        early = maintain(prepared)
        expect([ codes(early), early.steps ]).to eq([ [ "discount_unanswered" ], [] ])
        expect(discount).to be_unanswered

        travel 61.seconds do
          expect(maintained(prepared).last.status).to eq("done")
          expect(node["compareAtPrice"]).to be_present
          expect(discount).to have_attributes(written_at: be_present, sent: nil)
        end
      end

      it "closes one a person ended and that never arrived, without a write" do
        prepared = created_product
        discount!(prepared, 50)
        lost_write(prepared, arrives: false)
        take_back(prepared)
        expect(discount).not_to be_closed

        travel 61.seconds do
          expect(maintain(prepared).steps).to eq([])
          expect(discount).to have_attributes(closed?: true, closed_run_id: nil, written_at: nil)
        end
      end

      it "adopts a change the shop took, and an end, which closes it" do
        prepared = created_product
        regular = regular_of(prepared)
        discount!(prepared, 50)
        maintained(prepared)
        discount!(prepared, 70)
        lost_write(prepared, arrives: true)

        expect(maintain(prepared)).to have_attributes(steps: [], problems: [])
        expect(discount).to have_attributes(sale_price_eur: regular - 70, unanswered?: false)

        take_back(prepared)
        ended = lost_write(prepared, arrives: true)
        expect(discount).to have_attributes(closed?: false, unanswered?: true)
        expect(maintain(prepared)).to have_attributes(steps: [], problems: [])
        expect(discount).to have_attributes(closed?: true, closed_run_id: ended.run_id)
        expect(node).to include("price" => money(regular), "compareAtPrice" => nil)
      end

      it "starts anew where a person entered it again while its end was without an answer" do
        prepared = created_product
        regular = regular_of(prepared)
        discount!(prepared, 50)
        maintained(prepared)
        take_back(prepared)
        lost_write(prepared, arrives: true)
        discount!(prepared, 60)

        expect(maintained(prepared).last.status).to eq("done")
        expect(node).to include("price" => money(regular - 60), "compareAtPrice" => money(regular))
        expect(discount).to have_attributes(closed?: false, sale_price_eur: regular - 60)
      end

      it "is a person's case where the shop has something else, says what was sent and what was before, and goes on once one of them is back" do
        prepared = created_product
        regular = regular_of(prepared)
        discount!(prepared, 50)
        lost_write(prepared, arrives: true)
        node["price"] = "1.00"

        travel 61.seconds do
          push = maintain(prepared)
          expect(push.steps).to eq([])
          expect(push.problems.sole).to include("code" => "discount_changed_in_shop",
            "detail" => a_string_including("sent the price #{money(regular - 50)} and the compare-at price #{money(regular)}, got no answer, and the shop has 1.00", "had before (#{money(regular)} and no compare-at price)"))
          expect(discount).to be_unanswered
          node["price"] = money(regular - 50)
          expect(maintain(prepared).problems).to eq([])
          expect(discount).to be_written
        end
      end

      it "is known too where the process stopped during the write" do
        prepared = created_product
        discount!(prepared, 50)
        preview = maintain(prepared)
        shop.on("UpdateVariants") { raise SignalException, "TERM" }
        expect { maintain(prepared, write: true, confirms: preview) }.to raise_error(SignalException)

        expect(discount).to be_unanswered
        shop.on("UpdateVariants") { }
        maintain(prepared)
        expect(discount).to be_written
      end

      it "is settled while something blocks the plan" do
        prepared = created_product
        discount!(prepared, 50)
        lost_write(prepared, arrives: true)
        prepared.reload.update_columns(state: "review")
        maintain(prepared)
        expect(discount).to be_written
      end
    end

    it "ends at the plan's price where that rose meanwhile and nothing blocks the plan, and at the recorded one while something does" do
      prepared = created_product
      regular = regular_of(prepared)
      discount!(prepared, 50)
      maintained(prepared)
      prepared.variants.sole.update_columns(price_eur: regular + 100)
      Imports::Decisions.new(prepared, by: by).end_discount(variant)

      prepared.reload.update_columns(state: "review")
      expect(prices(maintain(prepared))["variables"]["variants"].sole).to include("price" => money(regular), "compareAtPrice" => nil)
      prepared.update_columns(state: "ready")
      expect(maintained(prepared).last.status).to eq("done")

      expect(node).to include("price" => money(regular + 100), "compareAtPrice" => nil)
    end

    describe "what the shop answers" do
      it "is a refusal: the run failed, and nothing is recorded on the discount" do
        prepared = created_product
        discount!(prepared, 50)
        shop.refuse("UpdateVariants", "Compare at price is invalid.")

        _, push = maintained(prepared)

        expect(push.status).to eq("failed")
        expect(variant.discounts.sole).to have_attributes(written_at: nil, regular_price_eur: nil, sale_price_eur: nil, written_run_id: nil, sent: nil, sent_at: nil)
      end

      it "is read back: what the shop does not show makes the run incomplete, and the next run stops for it" do
        prepared = created_product
        discount!(prepared, 50)
        shop.forget("UpdateVariants")

        _, push = maintained(prepared)

        expect(push.status).to eq("incomplete")
        expect(push.problems).to include(a_hash_including("code" => "differs_after_write", "detail" => "price, compare-at price or cost (#{sku}) is not what the run wrote."))
        expect(variant.discounts.sole.written_at).to be_present
        expect(codes(maintain(prepared))).to include("discount_changed_in_shop")
      end

      # A `null` the shop takes without removing anything (the input field is
      # not verified against the schema of 2026-10): the price alone is not enough.
      it "reads back the compare-at price too: one the shop kept after an end makes the run incomplete" do
        prepared = created_product
        regular = regular_of(prepared)
        discount!(prepared, 50)
        maintained(prepared)
        Imports::Decisions.new(prepared, by: by).end_discount(variant)
        allow(shop).to receive(:update_variants).and_wrap_original do |original, variables|
          original.call(variables).tap { node["compareAtPrice"] = money(regular) }
        end

        _, push = maintained(prepared)

        expect(node).to include("price" => money(regular), "compareAtPrice" => money(regular))
        expect(push.status).to eq("incomplete")
        expect(push.problems).to include(a_hash_including("code" => "differs_after_write", "detail" => "price, compare-at price or cost (#{sku}) is not what the run wrote."))
        expect(variant.discounts.sole).to be_closed
      end
    end

    describe "after the dry run a person confirmed" do
      it "sends nothing where a discount was entered after it" do
        prepared = created_product
        shop.sell(sku, 2)
        preview = maintain(prepared)
        discount!(prepared, 50)

        push = maintain(prepared, write: true, confirms: preview)

        expect(push.status).to eq("blocked")
        expect(codes(push)).to eq([ "preview_outdated" ])
        expect(shop.mutations).to be_empty
      end

      it "sends nothing where its last day passed after it, in the owner's time zone" do
        prepared = created_product
        today = FeedSettings.business_day
        evening = FeedSettings.business_time_zone.local(today.year, today.month, today.day, 23, 50)
        travel_to(evening - 5.minutes) { discount!(prepared, 50, ends_on: today) }
        preview = travel_to(evening) { maintain(prepared) }
        expect(prices(preview)["about"]["variants"].sole["discount"]).to include("change" => "starts", "last_day" => today.iso8601)

        push = travel_to(evening + 15.minutes) { maintain(prepared, write: true, confirms: preview) }

        expect(push.status).to eq("blocked")
        expect(codes(push)).to eq([ "preview_outdated" ])
        expect(shop.mutations).to be_empty
        expect(variant.discounts.sole.state(today + 1)).to eq("lapsed")
      end
    end
  end

  it "says nothing of goods in stock that are in the instalment plan: they stay in it (owner, 2026-12-30, #22)" do
    prepared = created_product
    prepared.update_columns(warehouse_location: Imports::WarehouseLocation::WAREHOUSE_CHINA)
    shop.join_group(shop.product["id"], { "id" => "gid://shopify/SellingPlanGroup/77160218953", "name" => "Partial Payments" })

    push = maintain(prepared)

    expect(codes(push)).to be_empty
    expect(push.steps.map { |entry| entry["name"] }).to eq([ "warehouse_location" ])
  end

  describe "what keeps it from writing a variant's stock" do
    it "is a variant that keeps no stock at the location, or that the shop no longer knows" do
      prepared = created_product
      shop.product["variants"]["nodes"].sole["stock"] = []

      expect(codes(maintain(prepared))).to include("stock_not_at_location")

      shop.product["variants"]["nodes"].sole["inventoryItem"]["id"] = "gid://shopify/InventoryItem/404"
      expect(codes(maintain(prepared))).to include("stock_item_missing")
    end

    it "is a location other than the one the import keeps the stock at, or no single location" do
      prepared = created_product
      variant.update_columns(location_id: "gid://shopify/Location/99")
      shop.sell(sku, 2)

      push = maintain(prepared)
      expect(push.steps).to eq([])
      expect(codes(push)).to include("stock_location_changed")

      ShopReference.where(kind: "location").find_each { |row| row.update_columns(data: row.data.merge("active" => false)) }
      expect(codes(maintain(prepared))).to eq([ "stock_location_unclear" ])
    end

    it "is a variant whose starting stock is not known" do
      prepared = created_product
      variant.update_columns(managed_since: nil, managed_by: nil, purchases_count_from: nil)
      shop.sell(sku, 2)

      push = maintain(prepared)

      expect(push.steps).to eq([])
      expect(codes(push)).to include("stock_not_recorded")
    end

    it "is a product the shop no longer has: nothing is created again" do
      prepared = created_product
      shop.products.clear

      push = maintain(prepared, write: true)

      expect(push).to have_attributes(status: "blocked", steps: [])
      expect(codes(push)).to eq([ "shop_product_missing" ])
      expect(shop.mutations).to be_empty
    end
  end

  describe "what the shop answers" do
    it "is read back: a write the shop does not show makes the run incomplete" do
      prepared = created_product
      shop.sell(sku, 2)
      shop.forget("SetStock")

      _, push = maintained(prepared)

      expect(push.status).to eq("incomplete")
      expect(push.problems).to include(a_hash_including("code" => "differs_after_write", "detail" => "stock (#{sku}): the shop has 0 after the write, the run wrote 2."))
    end

    it "is a refusal: the run failed, and nothing is entered" do
      prepared = created_product
      shop.sell(sku, 2)
      shop.refuse("SetStock", "The location does not stock this item.")

      _, push = maintained(prepared)

      expect(push.status).to eq("failed")
      expect(variant.stock_entries.map(&:reason)).to eq([ "starting_stock" ])
    end
  end

  describe "a product the shop had" do
    def linked
      prepared = prepare(supplier_listing(**attributes)).prepared
      @shop = WritableShop.new(self, products: [ shop_product(variants: [ shop_variant("sku" => sku) ]) ])
      Shopify::ReferenceSync.call(client: shopify_client)
      shop.stock!(sku, 5)
      Imports::Decisions.new(prepared, by: by).link_shop_product(ShopifyHelpers::SHOP_PRODUCT_ID, basis: "title")
      shopify_requests.clear
      prepared.reload
    end

    it "keeps its stock, price and everything else until a person takes the stock over, and reads what the shop has" do
      prepared = linked

      push = maintain(prepared)

      expect(push.steps).to eq([])
      expect(codes(push)).to include("stock_not_taken_over")
      expect(variant).to have_attributes(basis: "paired", shop_available: 5, shop_read_via: "reading", location_id: StockHelpers::STOCK_LOCATION)
      expect(variant).not_to be_managed
    end

    it "gets the stock the rule wants once a person took it over: above the cap without own units is cut back" do
      prepared = linked
      maintain(prepared)
      Imports::Decisions.new(prepared, by: by).take_over_stock({ variant.id => 0 }, seen: { variant.id => variant.shop_read_at.utc.iso8601(6) })

      _, push = maintained(prepared)

      expect(push.status).to eq("done")
      expect(shop.stock_of(sku)).to eq(2)
      expect(variant.stock_entries.map(&:reason)).to eq(%w[take_over cut_back])
      expect(shop.mutations.map(&:first)).to eq(%w[SetStock])
    end

    # The one price the import writes of such a product (owner, 2026-12-10; #14).
    describe "with a discount" do
      def node = shop.product["variants"]["nodes"].sole
      def decisions(prepared) = Imports::Decisions.new(prepared, by: by)
      def prices(push) = push.steps.detect { |entry| entry["name"] == "prices" }

      # Linked, and its variant paired by a first dry run, as in the admin interface.
      def paired
        prepared = linked
        maintain(prepared)
        prepared
      end

      def taken_over
        prepared = paired
        decisions(prepared).take_over_stock({ variant.id => 0 }, seen: { variant.id => variant.shop_read_at.utc.iso8601(6) })
        prepared
      end

      it "starts from the shop's price, which the run records, writes as compare-at price and puts back; nothing else of the product is written" do
        prepared = paired
        prepared.update_columns(warehouse_location: Imports::WarehouseLocation::WAREHOUSE_CHINA)
        decisions(prepared).set_discount(variant, amount: "55")

        preview, push = maintained(prepared)

        expect(prices(preview)["variables"]).to eq("productId" => ShopifyHelpers::SHOP_PRODUCT_ID, "variants" => [ { "id" => node["id"], "price" => "545.00", "compareAtPrice" => "600.00" } ])
        expect(push.status).to eq("done")
        expect(node).to include("price" => "545.00", "compareAtPrice" => "600.00")
        expect(variant.discounts.sole).to have_attributes(regular_price_eur: BigDecimal("600"), sale_price_eur: BigDecimal("545"))

        decisions(prepared).end_discount(variant)
        preview, push = maintained(prepared)

        expect(prices(preview)["variables"]["variants"]).to eq([ { "id" => node["id"], "price" => "600.00", "compareAtPrice" => nil } ])
        expect(push.status).to eq("done")
        expect(node).to include("price" => "600.00", "compareAtPrice" => nil)
        expect(variant.discounts.sole).to be_closed
        expect(shop.mutations.map(&:first)).to eq(%w[UpdateVariants UpdateVariants])
        expect(shop.sent("UpdateVariants").flat_map { |variables| variables["variants"] }.flat_map(&:keys).uniq).to eq(%w[id price compareAtPrice])
        expect(maintain(prepared).steps).to eq([])
      end

      it "keeps the price recorded at the start while it is on, whatever the plan says" do
        prepared = paired
        decisions(prepared).set_discount(variant, amount: 55)
        maintained(prepared)
        prepared.variants.sole.update_columns(price_eur: BigDecimal("2000.00"))

        expect(maintain(prepared).steps).to eq([])

        decisions(prepared).set_discount(variant, amount: 100)
        preview = maintain(prepared)
        expect(prices(preview)["variables"]["variants"]).to eq([ { "id" => node["id"], "price" => "500.00", "compareAtPrice" => "600.00" } ])
      end

      it "stops where the amount is not below the shop's price: a note, nothing of the price, and the stock is still written" do
        prepared = taken_over
        decisions(prepared).set_discount(variant, amount: 600)

        preview, push = maintained(prepared)

        expect(preview.steps.map { |entry| entry["name"] }).to eq([ "stock" ])
        expect(push.problems).to include(a_hash_including("code" => "discount_not_below_price", "blocks" => false,
                                                          "detail" => "#{sku}: the discount of 600.00 is not below the regular price 600.00: nothing of the variant's price is written."))
        expect(push.status).to eq("done")
        expect(shop.mutations.map(&:first)).to eq(%w[SetStock])
        expect(variant.discounts.sole.written_at).to be_nil
      end

      it "does not replace a compare-at price the shop had: a note, nothing of the price, and the stock is still written" do
        prepared = taken_over
        node["compareAtPrice"] = "650.00"
        decisions(prepared).set_discount(variant, amount: 55)

        preview, push = maintained(prepared)

        expect(preview.steps.map { |entry| entry["name"] }).to eq([ "stock" ])
        expect(push.problems).to include(a_hash_including("code" => "compare_at_in_shop", "blocks" => false, "detail" =>
          "#{sku}: the shop has the compare-at price 650.00 (a discount made by hand?): the discount of 55.00 does not start, and nothing of the variant's price is written, until it is removed in the shop."))
        expect(node).to include("price" => "600.00", "compareAtPrice" => "650.00")
        expect(shop.mutations.map(&:first)).to eq(%w[SetStock])
      end

      it "stops where a person changed the price in the shop during it: nothing is overwritten, and the price is not put back" do
        prepared = paired
        decisions(prepared).set_discount(variant, amount: 55)
        maintained(prepared)
        node["price"] = "520.00"
        decisions(prepared).end_discount(variant)

        push = maintain(prepared)

        expect(push.steps).to eq([])
        expect(push.problems).to include(a_hash_including("code" => "discount_changed_in_shop", "detail" => a_string_including("the run wrote the price 545.00 and the compare-at price 600.00, and the shop has 520.00 and 600.00")))
        expect(variant.discounts.sole.state(FeedSettings.business_day)).to eq("over_in_shop")
      end

      # Owner, 2026-12-13 (open decision 1 of #14): its price was never the plan's.
      it "starts and ends whatever blocks the plan: for such a product the plan plays no part" do
        prepared = paired
        decisions(prepared).set_discount(variant, amount: 55)
        decisions(prepared).pause("checking")

        preview, push = maintained(prepared)

        expect(push.problems).to include(a_hash_including("code" => "plan_blocked", "detail" => a_string_including(
          "there is no refill. Lowering, the owner's own units, the discounts a person entered and \"Released in China\" for goods that arrived are written."
        )))
        expect(prices(preview)["variables"]["variants"]).to eq([ { "id" => node["id"], "price" => "545.00", "compareAtPrice" => "600.00" } ])
        expect(push.status).to eq("done")
        expect(node).to include("price" => "545.00", "compareAtPrice" => "600.00")

        decisions(prepared).set_discount(variant, amount: 100)
        preview, push = maintained(prepared)

        expect(prices(preview)["variables"]["variants"]).to eq([ { "id" => node["id"], "price" => "500.00", "compareAtPrice" => "600.00" } ])
        expect(push.status).to eq("done")

        decisions(prepared).end_discount(variant)
        preview, push = maintained(prepared)

        expect(prices(preview)["variables"]["variants"]).to eq([ { "id" => node["id"], "price" => "600.00", "compareAtPrice" => nil } ])
        expect(push.status).to eq("done")
        expect(node).to include("price" => "600.00", "compareAtPrice" => nil)
        expect(variant.discounts.sole).to be_closed
        expect(shop.mutations.map(&:first)).to eq(%w[UpdateVariants UpdateVariants UpdateVariants])
      end
    end
  end

  it "creates and completes nothing: a product the shop does not have is pushed first" do
    prepared = prepare(supplier_listing(**attributes)).prepared
    @shop = WritableShop.new(self)
    Shopify::ReferenceSync.call(client: shopify_client)

    push = maintain(prepared.reload, write: true)

    expect(push).to have_attributes(status: "blocked", steps: [])
    expect(codes(push)).to eq([ "nothing_to_maintain" ])
    expect(shop.products).to be_empty
  end

  it "is what the confirmed dry run was" do
    prepared = created_product
    shop.sell(sku, 2)
    preview = maintain(prepared)

    push = described_class.new(by: by, client: writer, seal: no_seal, write: true).call(prepared, confirms: preview)

    expect(push.problems.sole["detail"]).to eq("The preview was of a maintenance run, and this is a push: read the shop again.")
    expect(shop.mutations).to be_empty
  end

  describe "reading the listings again" do
    it "goes through the synchronisation, supplier by supplier, and leaves an inactive supplier alone" do
      listing = create(:product, supplier: supplier)
      paused = create(:supplier, active: false)
      other = create(:product, supplier: paused)
      runner = instance_double(Synchronization::Runner, call: nil)
      allow(Synchronization::Runner).to receive(:new).and_return(runner)

      Shopify::Maintenance.read_listings([ listing.id, other.id ])

      expect(Synchronization::Runner).to have_received(:new).once.with(supplier, mode: "refresh", trigger: "shop_push", options: { product_ids: [ listing.id ], detail_limit: 1 })
      expect(runner).to have_received(:call).once
    end
  end

  it "is a run of its own" do
    expect { described_class.new(by: by, client: reader, maintain: true, activate: true) }.to raise_error(ArgumentError, /maintenance run/)
    expect { described_class.new(by: by, client: reader, maintain: true, replace_own_skus: true) }.to raise_error(ArgumentError, /maintenance run/)
  end
end
