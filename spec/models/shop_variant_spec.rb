require "rails_helper"

RSpec.describe ShopVariant do
  let(:prepared_variant) { create(:prepared_variant) }
  let(:link) { prepared_variant.prepared_product.create_shop_product!(shopify_product_id: "gid://shopify/Product/1", origin: "created", linked_by: "owner@example.com") }
  let(:location) { "gid://shopify/Location/11" }

  def mapped(**changes)
    link.shop_variants.create!(
      { prepared_variant: prepared_variant, shopify_variant_id: "gid://shopify/ProductVariant/2", inventory_item_id: "gid://shopify/InventoryItem/3", basis: "created" }.merge(changes)
    )
  end

  def entry(variant, **changes)
    variant.stock_entries.create!({ reason: "starting_stock", quantity_before: 0, quantity_after: 2, change: 2, location_id: location, recorded_by: "owner@example.com", created_at: Time.current }.merge(changes))
  end

  it "is managed only with its basis: since when, by whose word, at which location, and from when purchases count" do
    expect { mapped(managed_since: Time.current) }.to raise_error(ActiveRecord::StatementInvalid, /shop_variants_managed_with_its_basis/)
    expect(mapped(managed_since: Time.current, managed_by: "owner@example.com", purchases_count_from: Date.current, location_id: location)).to be_managed
  end

  it "takes the shop's IDs only" do
    expect { mapped(shopify_variant_id: "7201") }.to raise_error(ActiveRecord::RecordInvalid)
    expect { mapped(inventory_item_id: "gid://shopify/ProductVariant/3") }.to raise_error(ActiveRecord::RecordInvalid)
  end

  it "keeps the newer of two quantities the shop stated" do
    variant = mapped
    expect(variant.record_shop_quantity!(1, at: Time.utc(2026, 12, 10, 12), via: "reading")).to be(true)
    expect(variant.record_shop_quantity!(2, at: Time.utc(2026, 12, 10, 11), via: "webhook")).to be(false)
    expect(variant.reload).to have_attributes(shop_available: 1, shop_available_at: Time.utc(2026, 12, 10, 12), shop_read_via: "reading")
    expect(variant.record_shop_quantity!(0, at: Time.utc(2026, 12, 10, 13), via: "webhook")).to be(true)
    expect(variant.reload.shop_available).to eq(0)
  end

  describe "its stock entries" do
    it "add up to what the import offered" do
      variant = mapped(managed_since: Time.current, managed_by: "owner@example.com", purchases_count_from: Date.current, location_id: location)
      entry(variant)
      entry(variant, reason: "refill", quantity_before: 0, quantity_after: 2, change: 2)
      entry(variant, reason: "sold_out", quantity_before: 1, quantity_after: 0, change: -1)

      expect(variant.offered).to eq(3)
    end

    it "are written once and never changed" do
      written = entry(mapped)

      expect { written.update!(quantity_after: 5) }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect { written.destroy! }.to raise_error(ActiveRecord::ReadOnlyRecord)
    end

    it "say what was written, and a take-over writes nothing" do
      variant = mapped
      expect { entry(variant, change: 3) }.to raise_error(ActiveRecord::StatementInvalid, /stock_entries_change_adds_up/)
      expect { entry(variant, reason: "refill", quantity_before: nil) }.to raise_error(ActiveRecord::StatementInvalid, /stock_entries_only_a_take_over_writes_nothing/)
      expect(entry(variant, reason: "take_over", quantity_before: nil, quantity_after: 4, change: 4)).to be_take_over
    end
  end

  # One rule for a variant and for many at once: the stock rule must not decide otherwise on a list.
  describe ".ledger" do
    it "gives what was bought and offered of each variant, as the variant itself says it, in two queries" do
      created = stocked_product(skus: %w[a-1], origin: "created", managed: true).shop_variants.sole
      taken = stocked_product(skus: %w[a-2], origin: "existing", managed: true).shop_variants.sole
      unmanaged = stocked_product(skus: %w[a-3], origin: "existing").shop_variants.sole
      [ created, taken, unmanaged ].each do |variant|
        variant.purchases.create!(quantity: 1, purchased_on: Date.current, source: "manual", entered_by: "owner@example.com")
        variant.purchases.create!(quantity: 10, purchased_on: 1.year.ago.to_date, source: "manual", entered_by: "owner@example.com")
        variant.purchases.create!(quantity: 100, purchased_on: 1.year.ago.to_date, source: "take_over", entered_by: "owner@example.com")
        variant.purchases.create!(quantity: 1000, purchased_on: Date.current, source: "manual", entered_by: "owner@example.com", voided_at: Time.current, voided_by: "owner@example.com")
      end
      started_with(created, 2)
      variants = [ created, taken, unmanaged ]

      expect(variants.map(&:purchased)).to eq([ 111, 101, 0 ])
      ledger = nil
      expect(count_queries { ledger = described_class.ledger(variants.map(&:id)) }).to eq(2)
      expect(ledger).to eq(variants.to_h { |variant| [ variant.id, { purchased: variant.purchased, offered: variant.offered } ] })
      expect(ledger[created.id][:offered]).to eq(2)
    end
  end
end
