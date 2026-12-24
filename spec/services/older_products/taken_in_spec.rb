require "rails_helper"

# A product of the shop taken in for its stock (#51, the revised plan's
# fourth pull request), from the catalogue's card to the link, and what must
# hold of it from then on, each through the code that would do or show it:
# it is not new anywhere, nothing prepares, creates, completes, activates or
# prices it, no model is asked, and nothing writes to the shop before a
# person takes the stock over. Afterwards the stock alone, by the stock rule.
RSpec.describe "A product taken in for its stock", type: :request do
  let(:now) { Time.utc(2026, 12, 24, 10, 5) }
  let(:supplier) { create(:fnc_supplier) }
  let(:prepared) { taken_in("messmer", supplier: supplier).sole }
  let(:listing) { prepared.supplier_product }

  attr_reader :shop

  around { |example| travel_to(now) { with_env(TakeInHelpers::SHOP_ENV) { example.run } } }

  before do
    older_products("messmer", "yagami", "ruri", supplier: supplier)
    # A listing that is new, so that a reader that shows nothing at all is not taken for a right one.
    @fresh = create(:product, :published, supplier: supplier, original_title: "【PRE-ORDER】A listing of today", first_seen_at: 1.hour.ago, published_at: 1.hour.ago, content_changed_at: 1.hour.ago)
  end

  def automate(env = {})
    with_env(stock_released(stage: "activate").merge("IMPORT_AUTOMATION_SINCE" => "2026-12-01", "IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => "test-key").merge(env)) do
      Imports::Automation::Run.new(workspaces: import_workspaces).call.run
    end
  end

  it "is linked and paired, on the hold, with one variant per variant of the listing and no price, step or model work" do
    first, second = taken_in("messmer", "yagami", supplier: supplier)

    expect(first).to have_attributes(hold: "stock_only", held?: true, stock_only?: true, state: "new", eligibility: "undecided")
    expect(first.shop_product).to have_attributes(origin: "existing", basis: "manual", linked_by: "owner@example.com", title: older_title("messmer"))
    expect(second.shop_product.shop_variants.order(:shopify_variant_id).map { |variant| [ variant.shopify_variant_id, variant.sku, variant.basis, variant.managed_since, variant.prepared_variant.scale ] })
      .to eq([ [ variant_id("yagami", 0), "tavi-small", "paired", nil, "1:6" ], [ variant_id("yagami", 1), "tavi-large", "paired", nil, "1:4" ] ])
    expect(PreparedVariant.where(prepared_product: [ first, second ]).pluck(:price_eur, :sku)).to all(eq([ nil, nil ]))
    expect(ImportStep.count).to eq(0)
    expect(AiRequest.count).to eq(0)
    expect(first.decisions.sole).to have_attributes(action: "take_in_for_stock", decided_by: "owner@example.com")
    expect(shop.mutations).to be_empty
    expect(take_ins(supplier).rows.to_h { |row| [ row.id, row.stage ] }).to eq(older_id("messmer") => "taken_in", older_id("yagami") => "taken_in", older_id("ruri") => "to_read")
  end

  describe "the readers of new listings" do
    before { prepared }

    it "dates the listing by its first picture, long before the app read it" do
      expect(listing).to have_attributes(published?: true, published_at: be < 1.year.ago, old_at_first_sight?: true)
    end

    it "is no news of either feed: not among as many items as are new, and behind them with its old date" do
      [ feed_path(format: :xml), feed_path(format: :json) ].each do |path|
        get path, params: { limit: 1 }, headers: api_headers
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(@fresh.source_url)
        expect(response.body).not_to include(listing.source_url)
      end
      get feed_path(format: :json), headers: api_headers
      expect(json["items"].map { |item| item["url"] }).to eq([ @fresh.source_url, listing.source_url ])
      expect(Time.iso8601(json["items"].last["date_published"])).to be < 1.year.ago
    end

    it "stands behind the new ones in the API, by the date of its picture, and not among those since a time before it was read" do
      api_get "/api/v1/products/latest"
      expect(json["data"].map { |item| item["id"] }).to eq([ @fresh.id, listing.id ])
      expect(json["data"].last["published_at"]).to eq(json["data"].last["first_picture_at"])

      api_get "/api/v1/products", params: { since: 1.year.ago.utc.iso8601 }
      expect(json["data"].map { |item| item["id"] }).to eq([ @fresh.id ])
    end

    # docs/MCP.md, "How the delta works" (#114): a consumer that mirrors the catalogue learns once that an old listing exists.
    it "is delivered once by the MCP endpoint's changes, with the old date that says it is no news" do
      https!
      travel(1.minute)
      entry = tool_data("list_product_changes", {}, token: issue_access_token)["products"].select { |product| product["id"] == listing.id }.sole
      expect(entry["published_at"]).to eq(entry["first_picture_at"])
      expect(Time.iso8601(entry["published_at"])).to be < 1.year.ago
    end

    it "is in the daily report neither a new listing nor a product the import took in" do
      content = Reports::Daily::Content.new(period_start: 1.day.ago, period_end: 1.hour.from_now).call
      expect(content["numbers"]).to include("listings_first_seen" => 2, "listings_old_at_first_sight" => 1, "prepared_taken_in" => 0)
      expect(content["new_products"]).to include("items" => [], "total" => 0)
      expect(content["waiting"]["new"]).to eq(0)
      expect(content.to_json).not_to include("Mira")
    end

    it "is among the listings and the prepared products of the admin interface only where it is asked for" do
      expect(Admin::CatalogList.new({}).scope.first).to eq(@fresh)
      expect(Admin::ImportList.new({}).scope).to be_empty
      expect(Admin::ImportList.new({ hold: "stock_only" }).scope).to eq([ prepared ])
      expect(Admin::ShopNumbers.new.states.values.sum).to eq(0)
    end
  end

  describe "the runs" do
    before { prepared }

    it "is not selected, prepared, tried, drafted or activated by the scheduled run in its widest stage, and no model is asked" do
      Shopify::ReferenceSync.call(client: shopify_client)
      # Even were the listing taken for a new one: no picture says that it is old.
      listing.update_columns(first_seen_at: now, first_picture_at: nil)
      @fresh.destroy!

      batch = Imports::Automation::Selection.new(since: Date.new(2026, 12, 1), limit: 10).call
      expect([ batch.listings.to_a, batch.prepared.to_a, batch.listings_waiting, batch.prepared_waiting ]).to eq([ [], [], 0, 0 ])
      automate

      expect(ImportRun.last.status).to eq("done")
      expect([ ImportStep, ShopPush, ScheduledDraft, ScheduledActivation, ScheduledMaintenance, AiRequest ].map(&:count)).to all(eq(0))
      expect(shop.mutations).to be_empty
    end

    it "is not taken for a new listing between the reading of its page and a person's word" do
      stub_fnc_product("yagami")
      ask_for(supplier, "yagami")
      read_portion(supplier)

      expect(ask_of("yagami")).to be_read
      expect(Imports::Automation::Selection.new(since: Date.new(2026, 12, 1), limit: 10).call.listings).to eq([ @fresh ])
    end

    it "is no candidate of the drafts, the activations or the maintenance" do
      with_env(stock_released(stage: "activate").merge("IMPORT_AUTOMATION_SINCE" => "2026-12-01")) do
        expect(Imports::Automation::DraftCheck.new.candidates.to_a).to be_empty
        expect(Imports::Automation::ActivationCheck.new.candidate_ids.to_a).to be_empty
        expect(Imports::Automation::MaintenanceCheck.new.due).to be_empty
      end
    end

    it "is not prepared by a run a person starts either" do
      Imports::Pipeline.new(prepared, workspaces: import_workspaces).run
      expect(ImportStep.count).to eq(0)
      expect(prepared.reload).to have_attributes(state: "new", hold: "stock_only")
    end

    it "costs no reading of its listing by the stock check before the stock is taken over, and is read like every kept one afterwards" do
      Product.update_all(last_scraped_at: 5.days.ago)
      expect(Stock::SupplierCheck.new.due.map(&:id)).not_to include(listing.id)
      prepared.shop_product.shop_variants.sole.update!(managed_since: now, managed_by: "owner@example.com", location_id: StockHelpers::STOCK_LOCATION, purchases_count_from: now.to_date)
      expect(Stock::SupplierCheck.new.due.map(&:id)).to include(listing.id)
    end

    it "is neither created, completed nor activated by a person's push, and keeps its stock in a maintenance run" do
      Shopify::ReferenceSync.call(client: shopify_client)
      [ {}, { activate: true }, { maintain: true } ].each do |mode|
        Shopify::Push.new(by: "owner@example.com", client: shopify_client(allow_mutations: true), seal: Seal::Client.new(token: nil), write: true, **mode).call(prepared.reload)
      end
      expect(shop.mutations).to be_empty
      expect(shop.stock_of("mira")).to eq(5)
    end
  end

  describe "between the link and the take-over" do
    before do
      prepared
      ShopProductSighting.update_all(first_read_at: 10.days.ago)
    end

    def list = Admin::InventoryList.new({})
    def klass = list.comparison[older_id("messmer")]&.klass
    def in_file = InventoryFiles::Plan.new(list: list).then { |plan| plan.rows.map(&:shopify_product_id) + plan.beside.map { |entry| entry.variant.product_id } }

    it "stays in the comparison, and its own link does not take its listing from it" do
      expect(klass).to eq("still_listed")
      expect(list.comparison[older_id("messmer")].reason).to eq("one_card")
      expect(in_file).not_to include(older_id("messmer"))
      # To every other product the listing is taken.
      other = list.comparison[older_id("ruri")]
      expect(other.owner(CatalogCard.find_by!(external_id: fnc_id("messmer")))).to have_attributes(id: older_id("messmer"), by: "import")
    end

    it "is named again once the supplier no longer lists it, and is in the stock file" do
      # Sold out and still in the catalogue is still listed, as for every older product.
      CatalogCard.where(external_id: fnc_id("messmer")).update_all(button: "out_of_stock")
      expect(klass).to eq("still_listed")

      # Ten days later two complete walks have not seen it.
      travel(10.days)
      catalogue_walks(supplier)
      store_inventory(older_rows("messmer"), at: 1.hour.ago)
      expect(klass).to eq("no_longer_listed")
      expect(take_ins(supplier)[older_id("messmer")]).to be_nil
      use_export([ bought(1, variant: 999, product: 999) ])
      expect(in_file).to include(older_id("messmer"))
      expect(list.variants.find { |variant| variant.product_id == older_id("messmer") }.linked).to be(false)
    end

    it "is out of both once its stock is taken over, or once it is released and an ordinary product" do
      prepared.shop_product.shop_variants.sole.update!(managed_since: now, managed_by: "owner@example.com", location_id: StockHelpers::STOCK_LOCATION, purchases_count_from: now.to_date)
      expect([ klass, take_ins(supplier)[older_id("messmer")] ]).to eq([ nil, nil ])
      expect(ShopProduct.awaiting_take_over).to be_empty
      expect(list.variants.find { |variant| variant.product_id == older_id("messmer") }).to have_attributes(kept: true, linked: true)
      ShopVariant.update_all(managed_since: nil, managed_by: nil, purchases_count_from: nil)
      expect(klass).to eq("still_listed")
      prepared.reload.update!(hold: nil)
      expect(klass).to be_nil
    end

    it "takes no discount, and a run writes none" do
      variant = prepared.shop_product.shop_variants.sole
      expect { Imports::Decisions.new(prepared, by: "owner@example.com").set_discount(variant, amount: 5) }.to raise_error(Imports::Error, /Take its stock over first/)
      expect(Discount.count).to eq(0)

      Shopify::ReferenceSync.call(client: shopify_client)
      create_discount(variant)
      Shopify::Push.new(by: "owner@example.com", client: shopify_client(allow_mutations: true), seal: Seal::Client.new(token: nil), maintain: true, write: true).call(prepared.reload)
      expect(shop.mutations).to be_empty
    end

    def create_discount(variant) = variant.discounts.create!(amount_eur: 5, entered_by: "owner@example.com")
  end

  describe "once a person took the stock over" do
    before do
      Shopify::ReferenceSync.call(client: shopify_client)
      prepared
      push(write: false)
      Imports::Decisions.new(prepared.reload, by: "owner@example.com").take_over_stock(prepared.shop_product.shop_variants.to_h { |variant| [ variant.id, 0 ] }, seen: seen)
    end

    def seen = prepared.shop_product.shop_variants.reload.to_h { |variant| [ variant.id, variant.shop_read_at.iso8601(6) ] }

    def push(write:)
      client = shopify_client(allow_mutations: write)
      Shopify::Push.new(by: "owner@example.com", client: client, seal: Seal::Client.new(token: nil), maintain: true, write: write).call(prepared.reload)
    end

    it "is lowered to 0 when the supplier sold out, and nothing else of it is sent" do
      listing.update_columns(availability: "out_of_stock", last_scraped_at: now)
      listing.variants.update_all(availability: "out_of_stock", stock_quantity: nil)

      push(write: true)

      expect(shop.mutations.map(&:first).uniq).to eq([ "SetStock" ])
      expect(shop.stock_of("mira")).to eq(0)
      expect(shop.product_state({ "id" => older_id("messmer") })["product"]).to include("title" => older_title("messmer"), "status" => "ACTIVE")
    end

    it "takes a person's discount like every product the shop had, and nothing else of its price" do
      Imports::Decisions.new(prepared.reload, by: "owner@example.com").set_discount(prepared.shop_product.shop_variants.sole, amount: 5)
      listing.update_columns(last_scraped_at: now)
      push(write: true)
      sent = shop.mutations.reject { |name, _| name == "SetStock" }
      expect(sent.size).to eq(1)
      expect(sent.first.last["variants"].sole.keys).to match_array(%w[id price compareAtPrice])
    end

    # Owner, 2026-12-24 (#51): the same stock rule as for a product the import created (taken_over_refill_spec.rb).
    it "is refilled once nothing is left on offer and the supplier delivers, and nothing else of it is sent" do
      listing.update_columns(last_scraped_at: now, availability: "in_stock", stock_quantity: nil)
      listing.variants.update_all(availability: "in_stock", stock_quantity: nil)
      shop.stock!("mira", 0)
      push(write: true)
      expect(shop.mutations.map(&:first)).to eq([ "SetStock" ])
      expect(shop.stock_of("mira")).to eq(2)
    end

    it "leaves a variant alone that a person left to the shop: no run pairs it, and its stock stays" do
      partly = taken_in("yagami", supplier: supplier, choices: {}).sole
      partly.shop_product.shop_variants.find_by!(sku: "tavi-large").destroy!
      # Also were the product further than it can be on this hold, so that its plan names its variants.
      partly.update_columns(state: "ready")
      Shopify::Push.new(by: "owner@example.com", client: shopify_client, seal: Seal::Client.new(token: nil), maintain: true).call(partly.reload)
      expect(partly.shop_product.shop_variants.reload.pluck(:sku)).to eq([ "tavi-small" ])
    end

    it "is due for the scheduled run's maintenance from then on" do
      listing.variants.update_all(availability: "out_of_stock")
      listing.update_columns(availability: "out_of_stock", last_scraped_at: now)
      expect(with_env(stock_released) { Imports::Automation::MaintenanceCheck.new.due.map(&:prepared_id) }).to eq([ prepared.id ])
    end
  end
end
