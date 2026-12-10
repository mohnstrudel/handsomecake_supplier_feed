# The quantity a supplier states it has in stock. NULL means the supplier does
# not state one (FNC publishes none for pre-orders); 0 is stored only when the
# supplier says zero.
class AddStockQuantityToProductsAndVariants < ActiveRecord::Migration[8.1]
  def change
    add_column :products, :stock_quantity, :integer
    add_column :product_variants, :stock_quantity, :integer

    add_check_constraint :products, "stock_quantity >= 0", name: "products_stock_quantity_not_negative"
    add_check_constraint :product_variants, "stock_quantity >= 0", name: "product_variants_stock_quantity_not_negative"
  end
end
