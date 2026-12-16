# The first and the second image of a new product in the shop (owner,
# 2026-12-15, #80; docs/IMPORT.md, "The image order"): two prepared fields,
# each the SHA-256 of an approved image's file, with an origin and a
# person's lock like every prepared field. A place belongs to the file it
# was made about: when the supplier replaces the file, it matches nothing
# and counts for nothing. prepared_images.position stays the supplier's
# order. No row is changed: no place means the supplier's order.
class AddImagePlacesToPreparedProducts < ActiveRecord::Migration[8.1]
  def change
    add_column :prepared_products, :first_image_sha256, :string, limit: 64
    add_column :prepared_products, :second_image_sha256, :string, limit: 64

    add_check_constraint :prepared_products, "first_image_sha256 IS NULL OR first_image_sha256 ~ '^[0-9a-f]{64}$'", name: "prepared_products_first_image_is_a_file"
    add_check_constraint :prepared_products, "second_image_sha256 IS NULL OR second_image_sha256 ~ '^[0-9a-f]{64}$'", name: "prepared_products_second_image_is_a_file"
    add_check_constraint :prepared_products, "first_image_sha256 IS NULL OR second_image_sha256 IS NULL OR first_image_sha256 <> second_image_sha256",
                         name: "prepared_products_image_places_differ"
  end
end
