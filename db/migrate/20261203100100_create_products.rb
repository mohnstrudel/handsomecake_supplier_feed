class CreateProducts < ActiveRecord::Migration[8.1]
  def change
    create_table :products do |t|
      t.references :supplier, null: false, foreign_key: true, index: false
      t.string :external_id
      t.string :source_url, null: false
      t.string :original_title
      t.string :studio
      t.string :character
      t.string :franchise
      t.string :product_type
      t.string :scale
      t.string :material
      t.text :description
      t.jsonb :features, null: false, default: []
      t.integer :edition_size
      t.string :availability, null: false, default: "unknown"
      t.date :release_date
      t.string :release_date_raw
      t.string :release_date_precision
      t.jsonb :dimensions
      t.jsonb :packaging_dimensions
      t.jsonb :raw_data, null: false, default: {}
      t.jsonb :extraction_warnings, null: false, default: []
      t.string :extraction_status, null: false, default: "pending"
      t.string :content_hash
      t.string :thumbnail_url
      t.integer :discovery_position
      # Denormalised from variants for sorting/filtering; variants stay the source of truth.
      t.decimal :min_full_price, precision: 12, scale: 2
      t.decimal :max_full_price, precision: 12, scale: 2
      t.string :currency
      t.boolean :needs_review, null: false, default: false
      t.datetime :reviewed_at
      t.datetime :first_seen_at, null: false
      t.datetime :last_seen_at, null: false
      # First time extracted details became available to feed consumers.
      t.datetime :published_at
      # Last *meaningful* content change (not the last scrape).
      t.datetime :content_changed_at
      t.datetime :last_scraped_at
      t.datetime :last_attempted_at
      t.datetime :refetch_requested_at
      t.datetime :source_updated_at
      t.integer :consecutive_failures, null: false, default: 0
      t.integer :consecutive_not_found, null: false, default: 0
      t.jsonb :last_error
      # Set only after repeated "not found" responses; rows are never deleted automatically.
      t.datetime :delisted_at
      t.timestamps
    end

    add_index :products, [ :supplier_id, :external_id ], unique: true, where: "external_id IS NOT NULL",
              name: "index_products_on_supplier_and_external_id"
    add_index :products, [ :supplier_id, :source_url ], unique: true, name: "index_products_on_supplier_and_source_url"

    # API keyset pagination
    add_index :products, [ :published_at, :id ], order: { published_at: :desc, id: :desc },
              where: "published_at IS NOT NULL", name: "index_products_on_published_at_and_id"
    add_index :products, [ :content_changed_at, :id ], order: { content_changed_at: :desc, id: :desc },
              where: "content_changed_at IS NOT NULL", name: "index_products_on_content_changed_at_and_id"
    add_index :products, [ :first_seen_at, :id ], order: { first_seen_at: :desc, id: :desc }

    # Incremental synchronisation / refresh / retry scheduling
    add_index :products, [ :supplier_id, :extraction_status ]
    add_index :products, [ :supplier_id, :last_scraped_at ]
    add_index :products, [ :supplier_id, :first_seen_at ]
    add_index :products, :refetch_requested_at, where: "refetch_requested_at IS NOT NULL"

    # Filters and search
    add_index :products, :availability
    add_index :products, "lower(studio)", name: "index_products_on_lower_studio"
    add_index :products, "lower(franchise)", name: "index_products_on_lower_franchise"
    add_index :products, :needs_review, where: "needs_review"
    add_index :products, :original_title, using: :gin, opclass: :gin_trgm_ops, name: "index_products_on_title_trgm"
  end
end
