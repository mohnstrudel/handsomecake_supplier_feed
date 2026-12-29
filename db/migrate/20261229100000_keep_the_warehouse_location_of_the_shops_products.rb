# "Released in China" by the maintenance run (#168; docs/SHOPIFY.md,
# "Released in China").
#
# shop_products.warehouse_location: the entry the shop's product has as its
# warehouse location, by the entry's ID, as a run last read or wrote it (nil:
# none); warehouse_location_read_at: when (nil: never read).
# warehouse_location_released_at: when the shop was last seen with "Released
# in China", read or written. warehouse_location_tried_at, _tries: when the
# scheduled run last set out to write it, and how often since the goods
# arrived.
#
# scheduled_maintenances.place_only: the attempt wrote the warehouse
# location and no stock.
class KeepTheWarehouseLocationOfTheShopsProducts < ActiveRecord::Migration[8.1]
  def change
    change_table :shop_products, bulk: true do |t|
      t.string :warehouse_location
      t.datetime :warehouse_location_read_at
      t.datetime :warehouse_location_released_at
      t.datetime :warehouse_location_tried_at
      t.integer :warehouse_location_tries, null: false, default: 0
    end
    add_check_constraint :shop_products, "warehouse_location IS NULL OR warehouse_location_read_at IS NOT NULL", name: "shop_products_warehouse_location_was_read"
    add_check_constraint :shop_products, "warehouse_location_tries >= 0 AND (warehouse_location_tries = 0) = (warehouse_location_tried_at IS NULL)",
                         name: "shop_products_warehouse_location_tries_have_a_time"

    add_column :scheduled_maintenances, :place_only, :boolean, null: false, default: false
    add_check_constraint :scheduled_maintenances, "NOT place_only OR NOT (lowers OR cuts_to_zero)", name: "scheduled_maintenances_place_only_writes_no_stock"
  end
end
