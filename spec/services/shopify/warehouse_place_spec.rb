require "rails_helper"

# "Released in China" (owner, 2026-12-29, #168): the step of a maintenance
# run that sets the warehouse location of goods that arrived at the supplier
# from "In Production" to "Released in China", and nothing else. Against the
# stand-in shop, where P is created with "In Production".
RSpec.describe Shopify::WarehousePlace do
  let(:supplier) { create(:fnc_supplier) }
  let(:p) { kept_product(0, supplier: supplier) }
  let(:by) { ScheduledStockHelpers::PERSON }

  attr_reader :shop

  before do
    stub_stock_pipeline
    open_stock_shop
    p
  end

  # A run of the kind given: values: false is the scheduled run's.
  def run(prepared = p, write: false, confirms: nil, values: false, now: -> { Time.current })
    Shopify::Push.new(by: by, client: shopify_client(allow_mutations: write), seal: Seal::Client.new(token: nil), write: write, maintain: true, values: values,
                      supplier_reader: fresh_listings, now: now).call(prepared.reload, confirms: confirms)
  end

  def written(prepared = p, **options)
    preview = run(prepared, **options)
    [ preview, run(prepared, write: true, confirms: preview, **options) ]
  end

  def codes(push) = push.problems.map { |problem| problem["code"] }
  # The steps but the reading of the shop's entries, which a later day makes first.
  def steps(push) = push.steps_after_readings.map { |entry| [ entry["name"], entry["status"] ] }
  def link = p.reload.shop_product

  describe "the step" do
    it "is planned, written, read back and recorded for goods that arrived, by itself and in a person's run" do
      [ false, true ].each do |values|
        ApplicationRecord.transaction do
          set_place(p, WarehousePlaceHelpers::IN_PRODUCTION)
          shop.mutations.clear
          goods_arrive(p)

          preview, push = written(values: values)

          expect(preview.steps.sole).to include("name" => "warehouse_location", "status" => "planned", "about" => {
            "from" => WarehousePlaceHelpers::IN_PRODUCTION, "had" => "In Production", "to" => WarehousePlaceHelpers::RELEASED, "shows" => "Released in China", "rule" => "goods_arrived"
          })
          expect(Shopify::PushReport.text(preview, p)).to include("Released in China", "the shop had In Production", "in stock at the supplier")
          expect(push.status).to eq("done")
          expect(shop.mutations.map(&:first)).to eq([ "SetMetafields" ])
          expect(place_writes.sole).to include("key" => "warehouse_location", "value" => WarehousePlaceHelpers::RELEASED)
          expect(place_of(p)).to eq(WarehousePlaceHelpers::RELEASED)
          expect(link).to have_attributes(warehouse_location: WarehousePlaceHelpers::RELEASED, warehouse_location_read_at: be_present, warehouse_location_released_at: be_present)
          expect(link.warehouse_location_tries).to eq(values ? 0 : 1)
          raise ActiveRecord::Rollback
        end
      end
    end

    it "is not made for a pre-order, and nothing goes back when the listing is a pre-order again" do
      expect(run.steps).to eq([])

      goods_arrive(p)
      written
      shop.mutations.clear
      goods_on_order(p)

      expect(run.steps).to eq([])
      expect(place_of(p)).to eq(WarehousePlaceHelpers::RELEASED)
    end

    it "is not made for a listing that could not be read, is sold out, closed or gone" do
      goods_arrive(p)
      [ { last_error: { "class" => "Timeout" } }, { availability: "out_of_stock" }, { availability: "discontinued" }, { delisted_at: Time.current } ].each do |attributes|
        ApplicationRecord.transaction do
          p.supplier_product.update_columns(attributes)
          expect(steps(run)).not_to include([ "warehouse_location", "planned" ]), attributes.inspect
          raise ActiveRecord::Rollback
        end
      end
    end

    it "writes over no other value: none, another warehouse, a value the app does not know" do
      goods_arrive(p)
      [ nil, WarehousePlaceHelpers::GERMANY, WarehousePlaceHelpers::RELEASED, "gid://shopify/Metaobject/999" ].each do |value|
        set_place(p, value)
        expect(run.steps).to eq([]), value.inspect
        expect(link.warehouse_location).to eq(value)
      end
    end

    it "sees what a person set between the dry run and the write, and writes nothing" do
      goods_arrive(p)
      preview = run
      set_place(p, WarehousePlaceHelpers::GERMANY)

      push = run(write: true, confirms: preview)

      expect(push.status).to eq("blocked")
      expect(codes(push)).to include("preview_outdated")
      expect(shop.mutations).to eq([])
      expect(place_of(p)).to eq(WarehousePlaceHelpers::GERMANY)
    end

    it "is made though something blocks the plan" do
      goods_arrive(p)
      ShopReference.where(kind: "entry", reference_type: "scale").delete_all
      p.update_columns(state: "review")

      [ false, true ].each do |values|
        push = run(values: values)
        expect(codes(push)).to include("plan_blocked")
        expect(steps(push)).to eq([ [ "warehouse_location", "planned" ] ])
      end
    end

    it "is made by a person's run alone where a person paused or excluded the product, or the import excluded it" do
      goods_arrive(p)
      [ -> { Imports::Decisions.new(p, by: by).pause("checking") }, -> { Imports::Decisions.new(p, by: by).exclude("not ours") }, -> { p.update_columns(state: "excluded", eligibility: "excluded") } ].each do |left|
        ApplicationRecord.transaction do
          left.call
          own = run
          expect(steps(own)).to eq([])
          expect(own.problems.detect { |problem| problem["code"] == "plan_blocked" }&.fetch("detail").to_s).not_to include("Released in China")
          expect(steps(run(values: true))).to eq([ [ "warehouse_location", "planned" ] ])
          raise ActiveRecord::Rollback
        end
        p.reload
      end
    end

    it "says that the product is still in the instalment plan, also of one taken in for its stock alone" do
      goods_arrive(p)
      p.update_columns(warehouse_location: nil)
      group = { "id" => "gid://shopify/SellingPlanGroup/1", "name" => "Partial Payments", "appId" => "Seal" }
      expect(codes(run)).not_to include("still_in_instalment_plan")

      shop.join_group(link.shopify_product_id, group)

      expect(codes(run)).to include("still_in_instalment_plan")
      goods_on_order(p)
      expect(codes(run)).not_to include("still_in_instalment_plan")
    end

    it "needs both entries among the shop's" do
      goods_arrive(p)
      %w[in-production warehouse-china].each do |handle|
        ApplicationRecord.transaction do
          ShopReference.where(handle: handle).delete_all
          expect(run.steps).to eq([]), handle
          raise ActiveRecord::Rollback
        end
      end
    end

    it "obeys a place a person set on the product's page" do
      goods_arrive(p)
      p.correct(warehouse_location: "In Production")
      p.save!

      expect(run.steps).to eq([])
      expect(run(values: true).steps).to eq([])
    end
  end

  describe "whose products" do
    it "is not made for a linked product whose stock nobody took over, and is once a person did" do
      goods_arrive(p)
      link.update!(origin: "existing")
      ShopVariant.update_all(managed_since: nil, managed_by: nil, location_id: nil, purchases_count_from: nil)

      expect(run.steps).to eq([])

      ShopVariant.update_all(managed_since: Time.current, managed_by: by, location_id: "gid://shopify/Location/11", purchases_count_from: Date.current)
      expect(steps(run)).to eq([ [ "warehouse_location", "planned" ] ])

      ShopVariant.update_all(giving_back_since: Time.current, giving_back_by: by)
      expect(link.stock_kept?).to be(false)
      expect(ShopProduct.stock_kept).to eq([])
    end

    it "writes nothing else of a product taken over: no plan's value, no price" do
      goods_arrive(p)
      link.update!(origin: "existing")
      set_place(p, WarehousePlaceHelpers::GERMANY)
      p.update_columns(warehouse_location: "Warehouse China")
      shop.product["variants"]["nodes"].sole.merge!("price" => "500.00")

      expect(run(values: true).steps).to eq([])
    end
  end

  describe "a person's run of a product the import created" do
    it "goes on writing what the plan names, over another value too" do
      p.update_columns(warehouse_location: "Warehouse China")
      set_place(p, WarehousePlaceHelpers::GERMANY)

      preview, push = written(values: true)

      expect(preview.steps.sole["about"]).to include("had" => "Warehouse Germany", "shows" => "Released in China")
      expect(preview.steps.sole["about"]).not_to have_key("rule")
      expect(push.status).to eq("done")
    end

    it "does not take \"Released in China\" back for a plan made before the goods arrived" do
      goods_arrive(p)
      written
      expect(p.reload.warehouse_location).to eq("In Production")

      expect(run(values: true).steps).to eq([])
    end
  end

  describe "by itself" do
    it "does not write over \"In Production\" a person set back after the shop had \"Released in China\", until goods arrive again" do
      travel_to(3.hours.from_now) { goods_arrive(p) && written }
      travel_to(1.day.from_now) do
        set_place(p, WarehousePlaceHelpers::IN_PRODUCTION)
        expect(steps(run)).to eq([])
        # A person's own run offers it.
        expect(steps(run(values: true))).to eq([ [ "warehouse_location", "planned" ] ])
      end
      travel_to(10.days.from_now) { goods_on_order(p) }
      travel_to(20.days.from_now) do
        goods_arrive(p)
        expect(steps(run)).to eq([ [ "warehouse_location", "planned" ] ])
      end
    end

    it "tries a write that failed on another day again, three times in all" do
      goods_arrive(p)
      shop.refuse("SetMetafields", "Value is invalid")
      tried = 5.times.map do |day|
        travel_to((day + 1).days.from_now) do
          preview = run
          run(write: true, confirms: preview) if steps(preview).any?
          again = run
          expect(steps(again)).to eq([])
          steps(preview).size
        end
      end

      expect(tried).to eq([ 1, 1, 1, 0, 0 ])
      expect(link).to have_attributes(warehouse_location_tries: 3, warehouse_location: WarehousePlaceHelpers::IN_PRODUCTION)
    end
  end

  # metafieldsSet with a compareDigest: "The metafield has been modified
  # since it was loaded" (STALE_OBJECT), and nothing of the call is saved.
  describe "a value set between the reading and the write" do
    before { goods_arrive(p) }

    def set_right_before(value)
      shop.respond("SetMetafields") { |variables| set_place(p, value) && shopify_ok(shop.set_metafields(variables)) }
    end

    it "is not written over: no failure, no try, and the next run reads again" do
      set_right_before(WarehousePlaceHelpers::GERMANY)

      _, push = written

      expect(shop.sent("SetMetafields").sole["metafields"].sole["compareDigest"]).to eq(Digest::SHA256.hexdigest(WarehousePlaceHelpers::IN_PRODUCTION))
      expect(place_of(p)).to eq(WarehousePlaceHelpers::GERMANY)
      expect(push.status).to eq("incomplete")
      expect(codes(push)).to eq(%w[values_left warehouse_location_changed_meanwhile])
      expect(link).to have_attributes(warehouse_location_tries: 0, warehouse_location_tried_at: nil)
      expect(run.steps).to eq([])
      expect(link.warehouse_location).to eq(WarehousePlaceHelpers::GERMANY)
    end

    it "is not written over by a person's run of what the plan names, where the shop had none" do
      p.update_columns(warehouse_location: "Warehouse China")
      set_place(p, nil)
      set_right_before(WarehousePlaceHelpers::GERMANY)

      _, push = written(values: true)

      expect(shop.sent("SetMetafields").sole["metafields"].sole).to include("compareDigest" => nil)
      expect(place_of(p)).to eq(WarehousePlaceHelpers::GERMANY)
      expect(codes(push)).to include("warehouse_location_changed_meanwhile")
    end

    it "leaves the tries before it as they were" do
      link.update!(warehouse_location_tried_at: 2.days.ago, warehouse_location_tries: 2)
      ProductChange.where(product: p.supplier_product).update_all(detected_at: 3.days.ago)
      before = link.warehouse_location_tried_at
      set_right_before(WarehousePlaceHelpers::GERMANY)

      written

      expect(link).to have_attributes(warehouse_location_tries: 2, warehouse_location_tried_at: before)
    end
  end

  describe "what becomes of the write" do
    before { goods_arrive(p) }

    it "is incomplete where the shop refuses it and does not show the stock it took" do
      shop.sell(sku_of(0), 2)
      shop.forget("SetStock")
      shop.refuse("SetMetafields", "Value is invalid")

      _, push = written

      expect(push.status).to eq("incomplete")
      expect(steps(push)).to eq([ [ "stock", "ok" ], [ "warehouse_location", "refused" ] ])
      expect(codes(push)).to include("differs_after_write")
    end

    it "fails the run where the shop refuses it, and reads the stock it wrote back all the same" do
      shop.sell(sku_of(0), 2)
      shop.refuse("SetMetafields", "Value is invalid")

      _, push = written

      expect(shop.stock_of(sku_of(0))).to eq(2)
      expect(shopify_requests.map { |body| Shopify::Document.name(body["query"]) }.last(1)).to eq([ "StockLevels" ])

      expect(push.status).to eq("failed")
      expect(steps(push)).to eq([ [ "stock", "ok" ], [ "warehouse_location", "refused" ] ])
      expect(codes(push)).not_to include("differs_after_write")
    end

    it "is incomplete where the shop does not show it, with a note of its own" do
      shop.forget("SetMetafields")

      _, push = written

      expect(push.status).to eq("incomplete")
      expect(codes(push)).to include("warehouse_location_not_shown")
      expect(codes(push)).not_to include("differs_after_write")
      expect(link.warehouse_location).to eq(WarehousePlaceHelpers::IN_PRODUCTION)
    end

    it "is incomplete where the reading after it fails, and the write is known all the same" do
      preview = run
      shop.respond("WarehousePlaces", shopify_ok({ "nodes" => nil }))

      push = run(write: true, confirms: preview)

      expect(push.status).to eq("incomplete")
      expect(codes(push)).to include("warehouse_location_not_shown")
      expect(link.warehouse_location).to eq(WarehousePlaceHelpers::RELEASED)
    end
  end

  describe ".read" do
    it "says the entry of each product, nil for none, and leaves out what the shop no longer has" do
      id = link.shopify_product_id
      expect(described_class.read([ id, "gid://shopify/Product/404" ], client: shopify_client)).to eq(id => WarehousePlaceHelpers::IN_PRODUCTION)
      set_place(p, nil)
      expect(described_class.read([ id ], client: shopify_client)).to eq(id => nil)
      expect(described_class.read([], client: shopify_client)).to eq({})
    end

    it "asks for a hundred at once" do
      shopify_requests.clear
      described_class.read((1..101).map { |number| "gid://shopify/Product/#{number}" }, client: shopify_client)
      expect(shopify_requests.size).to eq(2)
    end

    it "takes an answer that leaves something out for no answer" do
      id = link.shopify_product_id
      [ { "nodes" => [] }, { "nodes" => nil }, { "nodes" => [ { "id" => id } ] }, { "nodes" => [ { "id" => "gid://shopify/Product/2", "metafield" => nil } ] } ].each do |answer|
        shop.respond("WarehousePlaces", shopify_ok(answer))
        expect { described_class.read([ id ], client: shopify_client) }.to raise_error(Shopify::NotReadError)
      end
    end
  end
end
