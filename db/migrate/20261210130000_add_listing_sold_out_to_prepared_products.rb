# A listing that closed or is gone is not sold out (owner, 2026-12-08): its
# stock stays and is not refilled until a person says it is sold out or the
# supplier shows it again. This is that person's word, with who and when.
class AddListingSoldOutToPreparedProducts < ActiveRecord::Migration[8.1]
  def change
    add_column :prepared_products, :listing_sold_out_at, :datetime
    add_column :prepared_products, :listing_sold_out_by, :string
    add_check_constraint :prepared_products, "(listing_sold_out_at IS NULL) = (listing_sold_out_by IS NULL)", name: "prepared_products_sold_out_says_who"
  end
end
