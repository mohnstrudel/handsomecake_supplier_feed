# What the shop told by webhook about the stock (docs/SHOPIFY.md,
# "Webhooks"): inventory_levels/update, and of it only the inventory item,
# the location, the available number and the times. The webhook's ID is
# unique: a delivery Shopify repeats is taken once.
class CreateStockWebhookEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :stock_webhook_events do |t|
      t.string :webhook_id, null: false
      t.string :inventory_item_id, null: false
      t.string :location_id, null: false
      t.integer :available, null: false
      # The time the shop gives for the number, and when it sent the webhook.
      t.datetime :shop_updated_at, null: false
      t.datetime :triggered_at
      t.datetime :received_at, null: false
      t.datetime :applied_at
      t.string :outcome

      t.index :webhook_id, unique: true
      t.index :inventory_item_id
      t.check_constraint "char_length(webhook_id) BETWEEN 1 AND 100", name: "stock_webhook_events_webhook_id_length"
      t.check_constraint "inventory_item_id ~ '^gid://shopify/InventoryItem/[0-9]+$'", name: "stock_webhook_events_item_is_an_inventory_item"
      t.check_constraint "location_id ~ '^gid://shopify/Location/[0-9]+$'", name: "stock_webhook_events_location_is_a_location"
      t.check_constraint "outcome IS NULL OR outcome IN ('recorded', 'older', 'unknown_item', 'other_location')", name: "stock_webhook_events_outcome_known"
      t.check_constraint "(applied_at IS NULL) = (outcome IS NULL)", name: "stock_webhook_events_applied_with_an_outcome"
    end
  end
end
