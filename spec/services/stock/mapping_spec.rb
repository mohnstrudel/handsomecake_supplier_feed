require "rails_helper"

# Which variant of the shop a prepared variant is, for the products that
# were linked or created before the import kept these rows.
RSpec.describe Stock::Mapping do
  include ShopifyHelpers

  let(:supplier) { create(:fnc_supplier) }
  let(:by) { "owner@example.com" }
  let(:sku) { "dragon-studio-messmer" }
  let(:attributes) do
    {
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6", edition_size: 199,
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", variants: [ { full_price: BigDecimal("609.00") } ]
    }
  end

  attr_reader :shop

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  def prepared_for
    prepared = prepare(supplier_listing(**attributes)).prepared
    @shop = WritableShop.new(self)
    Shopify::ReferenceSync.call(client: shopify_client)
    prepared.reload
  end

  def created(prepared)
    Shopify::Push.new(by: by, client: shopify_client(allow_mutations: true), seal: Seal::Client.new(token: nil), write: true).call(prepared)
  end

  # As the product was before the import kept these rows.
  def forget_rows(push)
    StockEntry.delete_all
    ShopVariant.delete_all
    ShopPush.where(id: push.id).update_all(run_id: nil)
  end

  def from_reading(prepared)
    prepared.reload
    plan = Shopify::ProductPlan.call(prepared, references: Shopify::References.new, now: Time.current)
    state = Shopify::ProductState.read(prepared.shop_product.shopify_product_id, client: shopify_client)
    described_class.from_reading!(prepared, plan, state, Shopify::Completion.call(plan, state).variants)
  end

  describe "a product the import created before its variants were recorded" do
    it "is paired from a reading, managed since its creation, with the starting stock the creating push recorded" do
      prepared = prepared_for
      push = created(prepared)
      forget_rows(push)

      row = from_reading(prepared).sole

      expect(row).to have_attributes(
        basis: "created", sku: sku, managed_by: by, location_id: "gid://shopify/Location/11", managed_since: push.finished_at,
        purchases_count_from: FeedSettings.business_day(push.finished_at), shopify_variant_id: shop.product["variants"]["nodes"].sole["id"]
      )
      expect(row.stock_entries.sole).to have_attributes(reason: "starting_stock", quantity_before: 0, quantity_after: 2, run_id: nil, details: { "from_push" => push.id })
    end

    # A purchase is dated in the shop's time zone, whose day begins an hour
    # (winter) or two (summer) before the UTC day.
    it "is managed from the day of its creation in the shop's time zone" do
      prepared = prepared_for
      push = created(prepared)

      { Time.utc(2026, 12, 10, 23, 30) => Date.new(2026, 12, 11), Time.utc(2026, 12, 10, 22, 30) => Date.new(2026, 12, 10) }.each do |at, day|
        forget_rows(push)
        ShopPush.where(id: push.id).update_all(finished_at: at)

        expect(from_reading(prepared).sole).to have_attributes(managed_since: at, purchases_count_from: day)
      end
    end

    it "is recorded once" do
      prepared = prepared_for
      forget_rows(created(prepared))
      from_reading(prepared)

      expect(from_reading(prepared)).to eq([])
      expect([ ShopVariant.count, StockEntry.count ]).to eq([ 1, 1 ])
    end

    it "is not managed when the shop's variant has another SKU than the push sent: nothing is guessed" do
      prepared = prepared_for
      forget_rows(created(prepared))
      shop.product["variants"]["nodes"].sole["sku"] = "changed-by-hand"

      row = from_reading(prepared).sole

      expect(row).to have_attributes(basis: "created", sku: "changed-by-hand")
      expect(row).not_to be_managed
      expect(StockEntry.count).to eq(0)
    end

    # A written push of the import that set another SKU on the variant, as REPLACE_OWN_SKUS does.
    def replace_sku(prepared, with)
      variant = shop.product["variants"]["nodes"].sole
      variant["sku"] = with
      step = { "name" => "variants", "status" => "ok", "operation" => "UpdateVariants",
               "variables" => { "productId" => prepared.shop_product.shopify_product_id, "variants" => [ { "id" => variant["id"], "inventoryItem" => { "sku" => with } } ] } }
      prepared.shop_pushes.create!(action: "complete", dry_run: false, status: "done", started_by: by, shopify_product_id: prepared.shop_product.shopify_product_id, steps: [ step ], finished_at: Time.current)
    end

    it "is managed when the import replaced the SKU it created the variant with: by the option values it was created with" do
      prepared = prepared_for
      push = created(prepared)
      forget_rows(push)
      replace_sku(prepared, "dragon-studio-messmer-statue")

      row = from_reading(prepared).sole

      expect(row).to have_attributes(sku: "dragon-studio-messmer-statue", managed_since: push.finished_at, location_id: "gid://shopify/Location/11")
      expect(row.stock_entries.sole).to have_attributes(reason: "starting_stock", quantity_after: 2, details: { "from_push" => push.id })
    end

    it "is managed once the record identifies a variant that was recorded without its starting stock" do
      prepared = prepared_for
      forget_rows(created(prepared))
      variant = shop.product["variants"]["nodes"].sole
      variant["sku"] = "changed-by-hand"
      expect(from_reading(prepared).sole).not_to be_managed

      variant["sku"] = sku
      expect(from_reading(prepared).sole).to be_managed
      expect(StockEntry.sole).to have_attributes(reason: "starting_stock", quantity_after: 2)
      expect(from_reading(prepared)).to eq([])
    end

    it "is not managed when no push that created it was recorded" do
      prepared = prepared_for
      push = created(prepared)
      forget_rows(push)
      ShopPush.where(id: push.id).delete_all

      expect(from_reading(prepared).sole).not_to be_managed
    end
  end

  describe Stock::Mapping::Creation do
    let(:location) { "gid://shopify/Location/1" }
    let(:creation) do
      described_class.new(
        variants: [ { "sku" => "a-1-to-6", "options" => { "Scale" => "1:6" }, "quantity" => 2, "location" => location },
                    { "sku" => "a-1-to-4", "options" => { "Scale" => "1:4" }, "quantity" => 1, "location" => location } ],
        renamed: [ "gid://shopify/ProductVariant/2" ], run_id: nil, by: "owner@example.com", at: Time.current, push_id: 1
      )
    end

    it "finds what was sent for a variant by its SKU, or by its option values where the import replaced its SKU, and nothing else" do
      expect(creation.sent_for("gid://shopify/ProductVariant/1", "A-1-TO-6", {})).to include("quantity" => 2)
      expect(creation.sent_for("gid://shopify/ProductVariant/2", "a-scale", { "Scale" => "1:4" })).to include("quantity" => 1)
      expect(creation.sent_for("gid://shopify/ProductVariant/3", "a-scale", { "Scale" => "1:4" })).to be_nil
      expect(creation.sent_for("gid://shopify/ProductVariant/2", "a-scale", { "Scale" => "1:5" })).to be_nil
      expect(creation.sent_for("gid://shopify/ProductVariant/2", nil, {})).to be_nil
    end
  end

  describe "a product the shop had" do
    def linked(prepared)
      shop.products[ShopifyHelpers::SHOP_PRODUCT_ID] = shop_product(variants: [ shop_variant("sku" => sku) ])
      Imports::Decisions.new(prepared, by: by).link_shop_product(ShopifyHelpers::SHOP_PRODUCT_ID, basis: "title")
    end

    it "is paired and observed only: its stock is not the import's until a person takes it over" do
      prepared = prepared_for
      linked(prepared)

      row = from_reading(prepared).sole

      expect(row).to have_attributes(basis: "paired", shopify_variant_id: "gid://shopify/ProductVariant/7201", inventory_item_id: "gid://shopify/InventoryItem/7301")
      expect(row).not_to be_managed
      expect(row.stock_entries).to be_empty
    end

    it "is not paired with a variant of the shop that is another prepared variant's already" do
      prepared = prepared_for
      linked(prepared)
      other = create(:prepared_variant)
      other_link = other.prepared_product.create_shop_product!(shopify_product_id: "gid://shopify/Product/9999", origin: "existing", linked_by: by)
      other_link.shop_variants.create!(prepared_variant: other, shopify_variant_id: "gid://shopify/ProductVariant/7201", inventory_item_id: "gid://shopify/InventoryItem/7301", basis: "paired")

      expect(from_reading(prepared)).to eq([])
    end

    it "keeps its link removable while nothing about its stock rests on it" do
      prepared = prepared_for
      linked(prepared)
      from_reading(prepared)

      Imports::Decisions.new(prepared, by: by).unlink_shop_product

      expect(prepared.reload.shop_product).to be_nil
      expect(ShopVariant.count).to eq(0)
    end
  end
end
