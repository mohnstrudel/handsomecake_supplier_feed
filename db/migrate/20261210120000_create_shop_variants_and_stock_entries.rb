# The stock of the shop's products (docs/SHOPIFY.md, "Stock").
#
# shop_variants: which variant of the shop a prepared variant is, the
# inventory item behind it, whether the import manages its stock (since
# when, at which location, by whose word), and the latest quantity the shop
# stated there with the time the shop gives for it.
#
# stock_entries: what the import offered, one row per quantity it wrote
# (the starting stock, a refill, a cut, its own goods) and the quantity it
# took over from a person. The sum of `change` is what it offered; what the
# shop has now is subtracted from that to find what was sold. Written once,
# never changed.
#
# shop_pushes.run_id: the run that wrote a stock entry. The push's row is
# written when the run ends, the entry right after the shop accepted the
# write, so both carry the run's ID.
class CreateShopVariantsAndStockEntries < ActiveRecord::Migration[8.1]
  def change
    create_table :shop_variants do |t|
      t.references :prepared_variant, null: false, foreign_key: { on_delete: :restrict }, index: { unique: true }
      t.references :shop_product, null: false, foreign_key: { on_delete: :restrict }
      t.string :shopify_variant_id, null: false
      t.string :inventory_item_id, null: false
      t.string :basis, null: false
      t.string :sku
      t.string :location_id
      t.datetime :managed_since
      t.string :managed_by
      t.date :purchases_count_from
      t.integer :shop_available
      t.datetime :shop_available_at
      t.datetime :shop_read_at
      t.string :shop_read_via
      t.timestamps
    end
    add_index :shop_variants, :shopify_variant_id, unique: true
    add_index :shop_variants, :inventory_item_id, unique: true
    add_check_constraint :shop_variants, "basis IN ('created', 'paired')", name: "shop_variants_basis_known"
    add_check_constraint :shop_variants, "shopify_variant_id ~ '^gid://shopify/ProductVariant/[0-9]+$'", name: "shop_variants_id_is_a_variant"
    add_check_constraint :shop_variants, "inventory_item_id ~ '^gid://shopify/InventoryItem/[0-9]+$'", name: "shop_variants_item_is_an_inventory_item"
    add_check_constraint :shop_variants, "location_id IS NULL OR location_id ~ '^gid://shopify/Location/[0-9]+$'", name: "shop_variants_location_is_a_location"
    add_check_constraint :shop_variants,
                         "(managed_since IS NULL AND managed_by IS NULL AND purchases_count_from IS NULL) OR " \
                         "(managed_since IS NOT NULL AND managed_by IS NOT NULL AND purchases_count_from IS NOT NULL AND location_id IS NOT NULL)",
                         name: "shop_variants_managed_with_its_basis"
    add_check_constraint :shop_variants, "shop_read_via IS NULL OR shop_read_via IN ('reading', 'webhook', 'push')", name: "shop_variants_read_via_known"
    add_check_constraint :shop_variants, "(shop_read_at IS NULL) = (shop_read_via IS NULL)", name: "shop_variants_reading_has_its_source"

    create_table :stock_entries do |t|
      t.references :shop_variant, null: false, foreign_key: { on_delete: :restrict }
      t.string :reason, null: false
      t.integer :quantity_before
      t.integer :quantity_after, null: false
      t.integer :change, null: false
      t.string :location_id, null: false
      t.uuid :run_id
      t.string :recorded_by, null: false
      t.jsonb :details, null: false, default: {}
      t.datetime :created_at, null: false
    end
    add_index :stock_entries, [ :shop_variant_id, :id ]
    add_index :stock_entries, :run_id
    add_check_constraint :stock_entries, "reason IN ('starting_stock', 'refill', 'cut_back', 'sold_out', 'own_goods', 'take_over')", name: "stock_entries_reason_known"
    add_check_constraint :stock_entries, "change = quantity_after - COALESCE(quantity_before, 0)", name: "stock_entries_change_adds_up"
    add_check_constraint :stock_entries, "(quantity_before IS NULL) = (reason = 'take_over')", name: "stock_entries_only_a_take_over_writes_nothing"
    add_check_constraint :stock_entries, "location_id ~ '^gid://shopify/Location/[0-9]+$'", name: "stock_entries_location_is_a_location"

    add_column :shop_pushes, :run_id, :uuid
    add_index :shop_pushes, :run_id, unique: true
  end
end
