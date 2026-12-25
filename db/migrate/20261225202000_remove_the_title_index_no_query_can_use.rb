# The trigram index of the listings' titles. The only query that looks inside
# a title is Product.search, which finds a term in the title or the studio or
# the character or the franchise, or as the supplier's product ID: PostgreSQL
# would need an index of the kind for each of them to use any. So it reads
# the listings one by one, which is quick for the size of the catalogue, and
# this index was only written: it is the largest of the table, and every
# reading of a listing wrote the parts of its title again.
#
# The extension pg_trgm stays.
class RemoveTheTitleIndexNoQueryCanUse < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    remove_index :products, column: :original_title, name: "index_products_on_title_trgm", using: :gin, opclass: :gin_trgm_ops, algorithm: :concurrently, if_exists: true
  end
end
