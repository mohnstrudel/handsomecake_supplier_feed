# Which product of the shop a prepared product is: one the shop already had
# when the import met it, or one the import created. The row is what keeps a
# product from being created twice, so it does not go away with anything: a
# prepared product that has one cannot be deleted.
class CreateShopProducts < ActiveRecord::Migration[8.1]
  def change
    create_table :shop_products do |t|
      t.references :prepared_product, null: false, foreign_key: { on_delete: :restrict }, index: { unique: true }
      # gid://shopify/Product/…
      t.string :shopify_product_id, null: false
      # existing: the shop had the product. created: the import created it.
      t.string :origin, null: false
      # How an existing product was found: sku, title, similar, manual.
      t.string :basis
      # The shop's title when the link was made, for a person who reads the row.
      t.string :title
      t.string :linked_by, null: false
      t.timestamps
    end
    add_index :shop_products, :shopify_product_id, unique: true
    add_check_constraint :shop_products, "origin IN ('existing', 'created')", name: "shop_products_origin_known"
    add_check_constraint :shop_products, "shopify_product_id ~ '^gid://shopify/Product/[0-9]+$'", name: "shop_products_id_is_a_product"
  end
end
