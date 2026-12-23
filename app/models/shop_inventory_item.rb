# One variant of the shop as a reading of its inventory found it
# (ShopInventoryReading; #51; docs/SHOPIFY.md, "The shop's inventory"):
# its product, what tells it apart, whether it sells without stock, and its
# numbers at the reading's location. Counts only, and nothing of a customer.
#
# available: what can be sold. committed: what is ordered and not shipped
# yet. on_hand: what is there in all. All three nil where the shop stocks
# the variant at another location only (stocked: false).
#
# Never changed once written; deleted when a later reading replaces its
# reading. Read by the page "Shop inventory" alone (Admin::InventoryList).
class ShopInventoryItem < ApplicationRecord
  # The two answers of the shop to "sell when out of stock?".
  POLICIES = %w[DENY CONTINUE].freeze

  belongs_to :reading, class_name: "ShopInventoryReading", foreign_key: :shop_inventory_reading_id, inverse_of: :items

  # A variant a 0 does not stop: it goes on selling when out of stock, or
  # the shop counts no stock of it at all.
  scope :selling_without_stock, -> { where(inventory_policy: "CONTINUE").or(where(tracked: false)) }

  # The row of a variant as Shopify::Inventory read it.
  def self.row(variant)
    {
      shopify_product_id: variant.product_id, handle: variant.handle, product_title: variant.title, vendor: variant.vendor, product_status: variant.status,
      shopify_variant_id: variant.variant_id, position: variant.position, sku: variant.sku, options: variant.options, inventory_policy: variant.policy,
      tracked: variant.tracked, inventory_item_id: variant.inventory_item_id, stocked: variant.stocked,
      available: variant.available, on_hand: variant.on_hand, committed: variant.committed
    }
  end

  def readonly? = persisted?

  def continues? = inventory_policy == "CONTINUE"
  def sells_without_stock? = continues? || !tracked

  # "Regular / 1:6"; nil for the one variant of a product without options
  # (the shop names it "Default Title").
  def option_values
    values = options.filter_map { |option| option["value"] }
    values.join(" / ") unless values == [ "Default Title" ] || values.empty?
  end
end
