require "rails_helper"

# What the job makes of a webhook the receiver took (Stock::Webhook.apply):
# the variant's number, unless the import knows a newer one or it is
# another location's.
RSpec.describe Stock::Webhook do
  include ShopifyHelpers

  let(:at) { Time.utc(2026, 12, 10, 9) }

  def event(variant_or_item, available: 1, updated: at, location: StockHelpers::STOCK_LOCATION)
    item = variant_or_item.is_a?(ShopVariant) ? variant_or_item.inventory_item_id : variant_or_item
    StockWebhookEvent.create!(webhook_id: SecureRandom.uuid, inventory_item_id: item, location_id: location, available: available, shop_updated_at: updated, received_at: updated + 2.seconds)
  end

  describe ".apply" do
    let(:variant) { stocked_product(origin: "created", managed: true).shop_variants.sole }

    it "records the number with the shop's time, once" do
      delivered = event(variant)

      expect(described_class.apply(delivered)).to eq("recorded")
      expect(variant.reload).to have_attributes(shop_available: 1, shop_available_at: at, shop_read_at: at + 2.seconds, shop_read_via: "webhook")

      shop_stated(variant, 2, at: at + 1.minute)
      expect(described_class.apply(delivered.reload)).to eq("recorded")
      expect(variant.reload.shop_available).to eq(2)
    end

    it "never lets an older number replace a newer one: webhooks arrive out of order" do
      shop_stated(variant, 0, at: at + 1.minute)

      expect(described_class.apply(event(variant, available: 2))).to eq("older")
      expect(variant.reload).to have_attributes(shop_available: 0, shop_available_at: at + 1.minute, shop_read_via: "reading")
    end

    it "takes no number of another location than the import keeps the stock at" do
      expect(described_class.apply(event(variant, location: "gid://shopify/Location/12"))).to eq("other_location")
      expect(variant.reload.shop_available).to be_nil
    end

    it "takes the location the import reads at for a variant it only observes" do
      read_shop_references
      observed = stocked_product(skus: [ "other-sku" ]).shop_variants.sole

      expect(described_class.apply(event(observed, location: "gid://shopify/Location/12"))).to eq("other_location")
      expect(described_class.apply(event(observed))).to eq("recorded")
      expect(observed.reload).to have_attributes(shop_available: 1, location_id: StockHelpers::STOCK_LOCATION)
    end

    it "says so when no variant has the inventory item" do
      expect(described_class.apply(event("gid://shopify/InventoryItem/404"))).to eq("unknown_item")
      expect(StockWebhookEvent.sole.outcome).to eq("unknown_item")
    end
  end

  it "is applied by its job, which sends nothing" do
    variant = stocked_product(origin: "created", managed: true).shop_variants.sole
    delivered = event(variant)

    StockWebhookJob.perform_now(delivered.id)
    StockWebhookJob.perform_now(-1)

    expect(delivered.reload.outcome).to eq("recorded")
    expect(a_request(:any, //)).not_to have_been_made
  end
end
