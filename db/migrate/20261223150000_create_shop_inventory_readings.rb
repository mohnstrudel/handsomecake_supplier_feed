# The shop's inventory as a person had it read (#51, the revised plan, pull
# request 1; docs/SHOPIFY.md, "The shop's inventory"): every variant of
# the shop with its product and its numbers at the stock location.
#
# * shop_inventory_readings: one row per reading a person started, kept for
#   good with its counts and its outcome. At most one is being read and at
#   most one is the complete one the page shows.
# * shop_inventory_items: the variants of the complete reading, and of no
#   other. A reading that was not complete keeps none, and the next complete
#   one replaces them.
#
# Nothing of a customer: the numbers are counts, and no order is read.
class CreateShopInventoryReadings < ActiveRecord::Migration[8.1]
  def change
    create_table :shop_inventory_readings do |t|
      t.string :requested_by, null: false
      # The shop it was asked of: a reading of another shop is none.
      t.string :shop_domain, null: false
      t.string :state, null: false, default: "reading"
      t.datetime :started_at
      t.datetime :finished_at
      # The location the numbers are of, as the shop named it in the reading.
      t.string :location_id
      t.string :location_name
      t.integer :products_count
      t.integer :variants_count
      # Why a reading was not kept: a sentence of the application, and the
      # error's class.
      t.string :failure, limit: 500
      t.string :error_class
      t.timestamps

      t.index :state, unique: true, where: "state IN ('reading', 'complete')", name: "index_shop_inventory_readings_one_open_one_complete"
      t.check_constraint "state IN ('reading', 'complete', 'replaced', 'failed')", name: "shop_inventory_readings_state_known"
      t.check_constraint "(state IN ('complete', 'replaced')) = (products_count IS NOT NULL AND variants_count IS NOT NULL AND location_id IS NOT NULL AND location_name IS NOT NULL)",
                         name: "shop_inventory_readings_complete_has_its_counts"
      t.check_constraint "(state = 'failed') = (failure IS NOT NULL)", name: "shop_inventory_readings_failed_says_why"
      t.check_constraint "(state = 'reading') = (finished_at IS NULL)", name: "shop_inventory_readings_finished_has_its_time"
      t.check_constraint "location_id IS NULL OR location_id ~ '^gid://shopify/Location/[0-9]+$'", name: "shop_inventory_readings_location_is_a_location"
    end

    create_table :shop_inventory_items do |t|
      t.references :shop_inventory_reading, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.string :shopify_product_id, null: false
      t.string :handle, null: false
      t.string :product_title, null: false
      t.string :vendor, null: false
      # As the shop says it (ACTIVE, DRAFT, ARCHIVED, UNLISTED, …): no status is left out.
      t.string :product_status, null: false
      t.string :shopify_variant_id, null: false
      t.integer :position, null: false
      t.string :sku
      # [ { "name", "value" } ], in the shop's order.
      t.jsonb :options, null: false, default: []
      # DENY, or CONTINUE: the variant sells when it is out of stock.
      t.string :inventory_policy, null: false
      # false: the shop counts no stock of it, and it sells whatever its number.
      t.boolean :tracked, null: false
      t.string :inventory_item_id, null: false
      # Whether the shop stocks it at the reading's location; without, no number.
      t.boolean :stocked, null: false
      t.integer :available
      t.integer :on_hand
      t.integer :committed

      t.index %i[shop_inventory_reading_id shopify_variant_id], unique: true, name: "index_shop_inventory_items_once_per_reading"
      t.index %i[shop_inventory_reading_id shopify_product_id], name: "index_shop_inventory_items_on_reading_and_product"
      t.check_constraint "shopify_product_id ~ '^gid://shopify/Product/[0-9]+$'", name: "shop_inventory_items_product_is_a_product"
      t.check_constraint "shopify_variant_id ~ '^gid://shopify/ProductVariant/[0-9]+$'", name: "shop_inventory_items_variant_is_a_variant"
      t.check_constraint "inventory_item_id ~ '^gid://shopify/InventoryItem/[0-9]+$'", name: "shop_inventory_items_item_is_an_inventory_item"
      t.check_constraint "inventory_policy IN ('DENY', 'CONTINUE')", name: "shop_inventory_items_policy_known"
      t.check_constraint "stocked = (available IS NOT NULL AND on_hand IS NOT NULL AND committed IS NOT NULL) AND (stocked OR (available IS NULL AND on_hand IS NULL AND committed IS NULL))",
                         name: "shop_inventory_items_stocked_has_its_numbers"
    end
  end
end
