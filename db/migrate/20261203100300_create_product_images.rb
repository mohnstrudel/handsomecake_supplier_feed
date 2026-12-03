class CreateProductImages < ActiveRecord::Migration[8.1]
  def change
    create_table :product_images do |t|
      t.references :product, null: false, foreign_key: { on_delete: :cascade }, index: false
      # Stable identity of the image within its product (supplier image ID or URL digest).
      t.string :image_key, null: false
      t.string :external_id
      # Best directly usable HTTPS URL (verified original rendition when available).
      t.text :original_url, null: false
      # Largest URL that literally appears in the supplier page.
      t.text :source_url
      t.text :zoom_url
      t.text :thumbnail_url
      t.integer :position, null: false, default: 0
      t.boolean :primary, null: false, default: false
      t.integer :width
      t.integer :height
      t.string :alt_text
      t.string :content_hash
      t.string :content_type
      t.bigint :byte_size
      t.string :url_origin, null: false, default: "page"
      t.string :verification_status, null: false, default: "unverified"
      t.datetime :last_verified_at
      t.timestamps
    end

    add_index :product_images, [ :product_id, :image_key ], unique: true
    add_index :product_images, [ :product_id, :position ]
    add_index :product_images, :product_id, unique: true, where: '"primary"', name: "index_product_images_one_primary_per_product"

    create_table :product_variant_images do |t|
      t.references :product_variant, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :product_image, null: false, foreign_key: { on_delete: :cascade }
      t.timestamps
    end

    add_index :product_variant_images, [ :product_variant_id, :product_image_id ], unique: true,
              name: "index_variant_images_uniqueness"
  end
end
