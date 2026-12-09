# A person's word that a product of the shop is another statue than a
# prepared product (owner, 2026-12-09): being found in the shop then no longer
# stands in the way of creating the prepared one. One row per pair. The row
# may go with the prepared product: losing it only brings the block back.
class CreateOtherStatues < ActiveRecord::Migration[8.1]
  def change
    create_table :other_statues do |t|
      t.references :prepared_product, null: false, foreign_key: { on_delete: :cascade }, index: false
      # gid://shopify/Product/…: the product of the shop that is another statue.
      t.string :shopify_product_id, null: false
      # What the shop's product was called when the person said so.
      t.string :title
      # How the shop's product was found: sku, title, similar.
      t.string :basis, null: false
      # The prepared product's SKUs the shop's product has. They are taken for
      # the prepared product, which is numbered on its next preparation.
      t.string :skus, array: true, null: false, default: []
      t.string :decided_by, null: false
      t.datetime :created_at, null: false
    end
    add_index :other_statues, %i[prepared_product_id shopify_product_id], unique: true, name: "index_other_statues_on_pair"
    add_check_constraint :other_statues, "shopify_product_id ~ '^gid://shopify/Product/[0-9]+$'", name: "other_statues_id_is_a_product"
    add_check_constraint :other_statues, "basis IN ('sku', 'title', 'similar')", name: "other_statues_basis_known"
  end
end
