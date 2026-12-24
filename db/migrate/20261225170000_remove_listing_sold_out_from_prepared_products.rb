# The columns of the person's word that a closed listing is sold out, and the
# check that it says who (#69). #51 part 1 replaced the word: such a listing
# gives the owner's own units, otherwise 0, by itself. The model has ignored
# the columns since 2026-12-13, so the code that serves requests while this
# release migrates neither reads nor writes them. The words given stay in
# import_decisions; back, the columns are empty.
class RemoveListingSoldOutFromPreparedProducts < ActiveRecord::Migration[8.1]
  def change
    remove_check_constraint :prepared_products, "(listing_sold_out_at IS NULL) = (listing_sold_out_by IS NULL)", name: "prepared_products_sold_out_says_who"
    remove_column :prepared_products, :listing_sold_out_by, :string
    remove_column :prepared_products, :listing_sold_out_at, :datetime
  end
end
