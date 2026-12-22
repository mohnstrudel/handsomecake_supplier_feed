# StoreMate's purchases export as a person uploads it (#107, part 1;
# docs/SHOPIFY.md, "StoreMate's export"): what is kept of it, and which of
# StoreMate's warehouses count as the owner's stock.
#
# * storemate_uploads: one row per upload, kept for good with its counts. At
#   most one is a preview (read) and at most one is in use.
# * storemate_purchases: the rows of these two uploads, and of no other.
#   Nothing of a customer: no sale's name, no link, no tracking number, no
#   price. The file itself is not stored.
# * storemate_warehouses: a person's decision per warehouse name.
class CreateStoremateUploads < ActiveRecord::Migration[8.1]
  def change
    create_table :storemate_uploads do |t|
      t.string :uploaded_by, null: false
      t.string :state, null: false, default: "read"
      t.integer :purchases_count, null: false, default: 0
      t.integer :unreadable_count, null: false, default: 0
      # The first 100 rows that could not be read: { "line", "reason" }.
      t.jsonb :unreadable, null: false, default: []
      # Whether the second file, "sold and not linked yet", came with it, its
      # units ({ product => { variant or "0" => units } }, StoreMate's
      # numbers), and when it was made.
      t.boolean :sales_given, null: false, default: false
      t.jsonb :unlinked_sales, null: false, default: {}
      t.datetime :sales_exported_at
      t.date :newest_purchase_on
      t.string :confirmed_by
      t.datetime :confirmed_at
      # The counts of what confirmations recorded (part 2).
      t.jsonb :summary, null: false, default: {}
      t.timestamps

      t.index :state, unique: true, where: "state IN ('read', 'in_use')", name: "index_storemate_uploads_one_preview_one_in_use"
      t.check_constraint "state IN ('read', 'in_use', 'replaced', 'discarded')", name: "storemate_uploads_state_known"
      t.check_constraint "(confirmed_at IS NULL) = (confirmed_by IS NULL)", name: "storemate_uploads_confirmed_says_who"
      t.check_constraint "(state IN ('in_use', 'replaced')) = (confirmed_at IS NOT NULL)", name: "storemate_uploads_in_use_was_confirmed"
    end

    create_table :storemate_purchases do |t|
      t.references :storemate_upload, null: false, index: false, foreign_key: { on_delete: :cascade }
      # The line of the file the row began at.
      t.integer :line, null: false
      t.bigint :storemate_purchase_id, null: false
      t.bigint :storemate_product_id, null: false
      t.bigint :storemate_variant_id
      t.string :shopify_product_id
      t.string :shopify_variant_id
      t.string :sku
      t.string :title, limit: 200
      t.string :variant_title, limit: 100
      t.boolean :deactivated, null: false, default: false
      t.date :purchased_on, null: false
      t.string :order_reference, limit: 100
      t.integer :amount, null: false
      t.integer :units_count, null: false
      # [ { "warehouse", "linked", "closed", "count" } ]: one entry per
      # warehouse and state. closed: the sale is cancelled or refunded.
      t.jsonb :units, null: false, default: []

      t.index %i[storemate_upload_id storemate_purchase_id], unique: true, name: "index_storemate_purchases_once_per_upload"
      t.index %i[storemate_upload_id shopify_variant_id], name: "index_storemate_purchases_on_upload_and_shop_variant"
      t.check_constraint "amount >= 0 AND units_count >= 0", name: "storemate_purchases_counts_not_negative"
      t.check_constraint "shopify_product_id IS NULL OR shopify_product_id ~ '^gid://shopify/Product/[0-9]+$'", name: "storemate_purchases_product_is_a_product"
      t.check_constraint "shopify_variant_id IS NULL OR shopify_variant_id ~ '^gid://shopify/ProductVariant/[0-9]+$'", name: "storemate_purchases_variant_is_a_variant"
    end

    create_table :storemate_warehouses do |t|
      t.string :name, null: false, limit: 100, index: { unique: true }
      t.boolean :counts, null: false
      t.string :decided_by, null: false
      t.timestamps
    end
  end
end
