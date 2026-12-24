# When the first picture of a listing was uploaded, read by code from the
# picture's address (#114, Synchronization::FirstPicture). Empty until the
# synchronisation meets the listing again or bin/rails suppliers:picture_dates
# ran; a listing without it is placed by first_seen_at, as before.
#
# The index serves the supplier catalog's default order
# (Product::SUPPLIER_TIME, Admin::CatalogList) and the numbers of the
# dashboard that count by it.
class AddFirstPictureAtToProducts < ActiveRecord::Migration[8.1]
  def change
    add_column :products, :first_picture_at, :datetime
    add_index :products, "LEAST(first_picture_at, first_seen_at) DESC NULLS LAST, id DESC", name: "index_products_on_supplier_time_and_id"
  end
end
