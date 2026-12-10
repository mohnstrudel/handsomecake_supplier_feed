# The import layer's own data: what the shop will offer, prepared from what
# a supplier states. Nothing here is supplier data, and nothing here is read
# by the API, the feeds or the MCP endpoint.
#
# The links to supplier rows (products, variants, images) are removed by the
# database when such a row goes away, so that the supplier synchronisation
# never has to know about this layer. The prepared rows themselves stay.
class CreateImportTables < ActiveRecord::Migration[8.1]
  def change
    create_table :exchange_rates do |t|
      # quote_currency units per one unit of base_currency: 1 EUR = rate USD.
      t.string :base_currency, null: false, limit: 3
      t.string :quote_currency, null: false, limit: 3
      t.decimal :rate, precision: 14, scale: 6, null: false
      # The day the rate is for, as its publisher states it.
      t.date :rate_date, null: false
      t.string :source, null: false
      t.datetime :fetched_at, null: false
      t.timestamps

      t.index %i[source base_currency quote_currency rate_date], unique: true, name: "index_exchange_rates_on_pair_and_date"
      t.check_constraint "rate > 0", name: "exchange_rates_rate_positive"
    end

    create_table :franchises do |t|
      # The name used in titles: the short form where one is established.
      t.string :name, null: false
      # The full official title, kept for descriptions.
      t.string :official_name
      t.string :status, null: false, default: "proposed"
      t.string :origin, null: false
      t.string :confidence
      t.jsonb :evidence, null: false, default: {}
      t.string :shopify_metaobject_id
      t.timestamps

      t.index "lower((name)::text)", unique: true, name: "index_franchises_on_lower_name"
      t.index :shopify_metaobject_id, unique: true, where: "shopify_metaobject_id IS NOT NULL"
      t.check_constraint "status IN ('confirmed', 'proposed')", name: "franchises_status_known"
    end

    # Every spelling a franchise is known under, its own names included.
    create_table :franchise_aliases do |t|
      t.references :franchise, null: false, foreign_key: { on_delete: :cascade }
      t.string :name, null: false
      t.string :name_key, null: false
      t.timestamps

      t.index :name_key, unique: true
    end

    create_table :franchise_characters do |t|
      t.references :franchise, null: false, foreign_key: { on_delete: :cascade }
      t.string :name, null: false
      # Independent of the order of the name's parts: "Gojo Satoru" and
      # "Satoru Gojo" are one character.
      t.string :name_key, null: false
      t.string :origin, null: false
      t.timestamps

      t.index %i[franchise_id name_key], unique: true
      t.index :name_key
    end

    create_table :prepared_products do |t|
      # The stable identity of this product in the import. Set before
      # anything is created elsewhere, and never changed.
      t.string :import_key, null: false
      t.string :state, null: false, default: "new"
      t.string :eligibility, null: false, default: "undecided"
      t.jsonb :review_reasons, null: false, default: []
      t.jsonb :exclusion_reasons, null: false, default: []
      t.jsonb :notes, null: false, default: []

      t.references :franchise, foreign_key: { on_delete: :nullify }
      t.string :character
      t.string :theme
      t.string :studio
      t.string :material
      t.string :title

      # { "heading", "paragraph", "features" } in English, and the same per
      # language: { "de" => {...}, "fr" => {...} }.
      t.jsonb :copy
      t.jsonb :translations

      t.string :warehouse_location
      t.date :release_date
      t.string :release_date_basis
      t.jsonb :dimensions
      t.jsonb :packed_size
      t.integer :edition_size

      # What the model said about the product, kept as it was said.
      t.jsonb :analysis

      # Where each prepared value comes from, and which fields a person set:
      # those are never overwritten by a later automatic run.
      t.jsonb :field_origins, null: false, default: {}
      t.string :locked_fields, array: true, null: false, default: []

      t.datetime :prepared_at
      t.timestamps

      t.index :import_key, unique: true
      t.index :state
      t.check_constraint "state IN ('new', 'waiting', 'failed', 'review', 'ready', 'excluded')", name: "prepared_products_state_known"
      t.check_constraint "eligibility IN ('undecided', 'eligible', 'manual_review', 'excluded')", name: "prepared_products_eligibility_known"
    end

    # Which supplier listings a prepared product is made from. Several
    # listings can be one product (a pre-order that comes back as in stock
    # under a new URL), and one listing can become several products.
    create_table :prepared_product_sources do |t|
      t.references :prepared_product, null: false, foreign_key: { on_delete: :cascade }
      t.references :product, null: false, foreign_key: { on_delete: :cascade }
      t.string :role, null: false, default: "primary"
      # The listing's address when it was linked: kept as a historical alias.
      t.string :source_url, null: false
      t.timestamps

      t.index %i[prepared_product_id product_id], unique: true, name: "index_prepared_product_sources_uniqueness"
      t.index :prepared_product_id, unique: true, where: "role = 'primary'", name: "index_prepared_product_sources_one_primary"
      t.check_constraint "role IN ('primary', 'alias')", name: "prepared_product_sources_role_known"
    end

    create_table :prepared_variants do |t|
      t.references :prepared_product, null: false, foreign_key: { on_delete: :cascade }
      t.string :variant_key, null: false
      t.integer :position, null: false, default: 0
      t.string :status, null: false, default: "active"
      t.jsonb :status_reasons, null: false, default: []

      t.string :name
      t.string :scale
      t.string :scale_basis
      t.string :edition
      t.string :color
      # Option values of the supplier that could not be read as a scale, an
      # edition or a colour.
      t.jsonb :unresolved_options, null: false, default: []
      t.jsonb :dimensions
      t.string :sku

      # The price calculation. The basis is the supplier's full price in USD;
      # the exchange rate and the surcharge are fixed when they are first
      # used and stay as they are.
      t.decimal :supplier_price_usd, precision: 12, scale: 2
      t.decimal :usd_per_eur, precision: 14, scale: 6
      t.date :exchange_rate_date
      t.string :exchange_rate_source
      t.integer :price_surcharge_eur
      t.decimal :purchase_price_eur, precision: 14, scale: 4
      t.decimal :shipping_cost_eur, precision: 10, scale: 2
      t.decimal :gross_price_eur, precision: 14, scale: 4
      t.decimal :price_eur, precision: 10, scale: 2
      t.decimal :cost_per_item_eur, precision: 10, scale: 2
      t.string :price_status, null: false, default: "pending"
      t.string :pricing_rules_version
      t.datetime :priced_at

      t.jsonb :field_origins, null: false, default: {}
      t.string :locked_fields, array: true, null: false, default: []
      t.timestamps

      t.index %i[prepared_product_id variant_key], unique: true, name: "index_prepared_variants_on_product_and_key"
      t.index %i[prepared_product_id position]
      t.index "lower((sku)::text)", unique: true, where: "sku IS NOT NULL", name: "index_prepared_variants_on_lower_sku"
      t.check_constraint "status IN ('active', 'excluded', 'withdrawn')", name: "prepared_variants_status_known"
      t.check_constraint "price_status IN ('pending', 'calculated', 'manual', 'manual_required', 'unavailable')", name: "prepared_variants_price_status_known"
      t.check_constraint "price_surcharge_eur IS NULL OR price_surcharge_eur IN (0, 5, 15, 20)", name: "prepared_variants_surcharge_known"
      t.check_constraint "price_eur IS NULL OR price_eur >= 0", name: "prepared_variants_price_not_negative"
    end

    # What a prepared variant is made of at the supplier: the statue itself
    # and, where it is sold separately, an addon whose price is added.
    create_table :prepared_variant_sources do |t|
      t.references :prepared_variant, null: false, foreign_key: { on_delete: :cascade }
      t.references :product_variant, null: false, foreign_key: { on_delete: :cascade }
      t.string :role, null: false, default: "base"
      t.timestamps

      t.index %i[prepared_variant_id product_variant_id], unique: true, name: "index_prepared_variant_sources_uniqueness"
      t.index :prepared_variant_id, unique: true, where: "role = 'base'", name: "index_prepared_variant_sources_one_base"
      t.check_constraint "role IN ('base', 'addon')", name: "prepared_variant_sources_role_known"
    end

    # The gallery of a prepared product with the outcome of the content
    # review per image. Only "approved" images are ever handed on.
    create_table :prepared_images do |t|
      t.references :prepared_product, null: false, foreign_key: { on_delete: :cascade }
      t.references :product_image, null: false, foreign_key: { on_delete: :cascade }
      t.references :image_review, foreign_key: { on_delete: :nullify }
      t.integer :position, null: false, default: 0
      t.string :sha256, limit: 64
      t.string :status, null: false, default: "manual_review"
      t.jsonb :reasons, null: false, default: []
      t.text :note
      t.timestamps

      t.index %i[prepared_product_id product_image_id], unique: true, name: "index_prepared_images_uniqueness"
      t.index %i[prepared_product_id position]
      t.check_constraint "status IN ('approved', 'manual_review', 'excluded')", name: "prepared_images_status_known"
    end

    # The state of each step of the preparation, per prepared product. A step
    # that succeeded for an input is not run again for the same input.
    create_table :import_steps do |t|
      t.references :prepared_product, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.string :name, null: false
      t.string :status, null: false, default: "pending"
      t.string :input_fingerprint, limit: 64
      t.integer :attempts, null: false, default: 0
      t.string :blocked_reason
      t.jsonb :error
      # { "details" => {...}, "review" => [...], "exclusion" => [...], "notes" => [...] }
      t.jsonb :result, null: false, default: {}
      t.datetime :started_at
      t.datetime :finished_at
      t.timestamps

      t.index %i[prepared_product_id name], unique: true
      t.index %i[status name]
      t.check_constraint "status IN ('pending', 'running', 'succeeded', 'failed', 'blocked', 'skipped')", name: "import_steps_status_known"
    end
  end
end
