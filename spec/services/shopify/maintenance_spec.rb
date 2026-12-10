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

      expect(planned(maintain(prepared)).sole.last).to include("to" => 1, "rule" => "refill")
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

    it "keeps the stock of a closed listing and says why" do
      prepared = created_product
      listing(prepared).update_columns(availability: "discontinued", last_scraped_at: Time.current)

      push = maintain(prepared)

      expect(push.steps).to eq([])
      expect(codes(push)).to include("listing_closed")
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

  it "says that goods in stock now are still in the instalment plan, and leaves that to a person" do
    prepared = created_product
    prepared.update_columns(warehouse_location: Imports::WarehouseLocation::WAREHOUSE_CHINA)
    shop.join_group(shop.product["id"], { "id" => "gid://shopify/SellingPlanGroup/77160218953", "name" => "Partial Payments" })

    push = maintain(prepared)

    expect(push.problems).to include(a_hash_including("code" => "still_in_instalment_plan", "blocks" => false))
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
