# The latest push of a product is asked for by its page, by "Read the shop
# (dry run)" and by the scheduled run, for one product after the other
# (Shopify::Overview, Shopify::Preview, Imports::Automation.person_at?,
# DraftCheck, Drafts):
#
#   SELECT … FROM shop_pushes WHERE prepared_product_id = ? ORDER BY id DESC LIMIT 1
#
# With an index on the product alone PostgreSQL either reads all pushes of
# the product and sorts them, or walks back through every push of every
# product until it meets one of this product: the more pushes came after
# it, the longer. With both columns it reads the one row. The other tables
# that are asked for the latest row of something have such an index already.
#
# The new index answers what the old one did, so that takes its place.
class IndexThePushesOfAProductInTheirOrder < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  NEW = "index_shop_pushes_on_prepared_product_id_and_id"
  OLD = "index_shop_pushes_on_prepared_product_id"

  # A concurrent build that broke off leaves an index that is not valid and
  # answers nothing. Taken away first, so that the release can be repeated.
  def up
    remove_index :shop_pushes, name: NEW, algorithm: :concurrently, if_exists: true
    add_index :shop_pushes, %i[prepared_product_id id], name: NEW, algorithm: :concurrently
    remove_index :shop_pushes, name: OLD, algorithm: :concurrently, if_exists: true
  end

  def down
    remove_index :shop_pushes, name: OLD, algorithm: :concurrently, if_exists: true
    add_index :shop_pushes, :prepared_product_id, name: OLD, algorithm: :concurrently
    remove_index :shop_pushes, name: NEW, algorithm: :concurrently, if_exists: true
  end
end
