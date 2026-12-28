# The pictures of the comparison on the page "Shop inventory" (#165;
# docs/SHOPIFY.md, "The pictures of the comparison"): fingerprints, never a
# picture.
#
# * card_pictures: one row per picture a card of the supplier's catalogue
#   ever showed, by its address. Rows are only added: a card that gets
#   another picture keeps the fingerprint of the one before.
# * shop_pictures: the pictures of the shop's compared products, as the last
#   complete reading of their addresses found them, replaced by the next.
# * shop_picture_readings: one row per reading a person started, kept.
#
# No column on catalog_cards, products or product_images, and nothing is
# filled here: the two readers do that.
class CreateInventoryPictures < ActiveRecord::Migration[8.1]
  FINGERPRINT = "fingerprint ~ '^[0-9]+:[0-9a-f]{16}:[0-9a-f]{96}$'".freeze

  def change
    create_table :card_pictures do |t|
      t.references :supplier, null: false, index: false, foreign_key: true
      t.string :external_id, null: false
      t.string :url, null: false
      # Images::Fingerprint as text; nil where the picture could not be read.
      t.string :fingerprint
      t.string :sha256
      t.integer :byte_size
      # When it was last asked for, how often, and the class of what went wrong.
      t.datetime :read_at, null: false
      t.integer :attempts, null: false, default: 1
      t.string :failure
      t.timestamps

      t.index %i[supplier_id external_id url], unique: true, name: "index_card_pictures_once_per_address"
      t.check_constraint "fingerprint IS NULL OR #{FINGERPRINT}", name: "card_pictures_fingerprint_is_one"
      t.check_constraint "(fingerprint IS NULL) = (failure IS NOT NULL)", name: "card_pictures_read_or_failed"
    end

    create_table :shop_picture_readings do |t|
      t.string :requested_by, null: false
      t.string :shop_domain, null: false
      t.string :state, null: false, default: "reading"
      # How many slices of the job took it up: each does so once.
      t.integer :slices, null: false, default: 0
      t.datetime :started_at
      # When the addresses of the pictures were read completely.
      t.datetime :addresses_at
      # The last sign of life of its job.
      t.datetime :worked_at
      t.datetime :finished_at
      t.integer :products_count
      t.integer :pictures_count
      # The products that had no picture in the shop then: they have no row in shop_pictures.
      t.string :without_pictures, array: true, null: false, default: []
      t.string :failure, limit: 500
      t.string :error_class
      t.timestamps

      t.index :state, unique: true, where: "state = 'reading'", name: "index_shop_picture_readings_one_open"
      t.check_constraint "state IN ('reading', 'complete', 'failed')", name: "shop_picture_readings_state_known"
      t.check_constraint "(state = 'failed') = (failure IS NOT NULL)", name: "shop_picture_readings_failed_says_why"
      t.check_constraint "(state = 'reading') = (finished_at IS NULL)", name: "shop_picture_readings_finished_has_its_time"
      t.check_constraint "(addresses_at IS NOT NULL) = (products_count IS NOT NULL AND pictures_count IS NOT NULL)", name: "shop_picture_readings_addresses_have_their_counts"
      t.check_constraint "state <> 'complete' OR addresses_at IS NOT NULL", name: "shop_picture_readings_complete_has_addresses"
    end

    create_table :shop_pictures do |t|
      t.string :shopify_product_id, null: false
      t.string :media_id, null: false
      # The place among the product's pictures in the shop, from 1.
      t.integer :position, null: false
      t.string :url, null: false
      t.string :fingerprint
      # nil: not asked for yet.
      t.datetime :read_at
      t.string :failure

      t.index %i[shopify_product_id media_id], unique: true, name: "index_shop_pictures_once_per_product"
      # The pictures still to be asked for, in their order.
      t.index :id, where: "read_at IS NULL", name: "index_shop_pictures_not_read"
      t.check_constraint "shopify_product_id ~ '^gid://shopify/Product/[0-9]+$'", name: "shop_pictures_product_is_a_product"
      t.check_constraint "position > 0", name: "shop_pictures_position_counts_from_one"
      t.check_constraint "fingerprint IS NULL OR #{FINGERPRINT}", name: "shop_pictures_fingerprint_is_one"
      t.check_constraint "(read_at IS NULL AND fingerprint IS NULL AND failure IS NULL) OR (read_at IS NOT NULL AND (fingerprint IS NULL) = (failure IS NOT NULL))",
                         name: "shop_pictures_read_or_failed"
    end
  end
end
