# Indexes whose one column is the first column of another index of the same
# table. That one answers the same questions, the foreign key's included, so
# each of these was only written: with every row, and with every update of an
# indexed column.
#
#   franchise_characters.franchise_id             (franchise_id, name_key), unique
#   prepared_images.prepared_product_id           (…, position) and (…, product_image_id), unique
#   prepared_product_sources.prepared_product_id  (…, product_id), unique
#   prepared_variant_sources.prepared_variant_id  (…, product_variant_id), unique
#   prepared_variants.prepared_product_id         (…, position) and (…, variant_key), unique
#   stock_entries.shop_variant_id                 (…, id)
#   successor_candidates.prepared_product_id      (…, successor_id), unique
#
# No unique index goes, and none with a condition.
class RemoveIndexesAnotherOneCovers < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  COVERED = {
    franchise_characters: :franchise_id,
    prepared_images: :prepared_product_id,
    prepared_product_sources: :prepared_product_id,
    prepared_variant_sources: :prepared_variant_id,
    prepared_variants: :prepared_product_id,
    stock_entries: :shop_variant_id,
    successor_candidates: :prepared_product_id
  }.freeze

  def change
    COVERED.each { |table, column| remove_index table, column: column, name: "index_#{table}_on_#{column}", algorithm: :concurrently, if_exists: true }
  end
end
