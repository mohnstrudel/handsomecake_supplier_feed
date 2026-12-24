# The file for Shopify's own inventory import (#51, the revised plan, pull
# request 3; docs/SHOPIFY.md, "The stock file"): what each file said, what
# the readings of the shop after it found, and what a person looked at
# before one was made. The application sends none of these files anywhere.
#
# * inventory_files: one row per file, kept for good: which kind, who, when,
#   on which reading of the shop and which export of StoreMate. The columns
#   from checked_reading_id on are written by the check after an import and
#   by the person who looked at its result; nothing else changes.
#   others: { the number of every other variant => on hand }, what the check
#   compares with. It is dropped once the check is over.
# * inventory_file_rows: one row per line of a file, with the numbers it
#   was worked out from and what the check found.
# * inventory_headers: the first line of the shop's own export, the names of
#   its columns alone. Rows are only added; the latest holds.
# * inventory_confirmations: a person looked at what the code cannot decide
#   (InventoryConfirmation). Rows are only added.
class CreateInventoryFiles < ActiveRecord::Migration[8.1]
  def change
    create_table :inventory_headers do |t|
      t.jsonb :names, null: false
      t.string :saved_by, null: false
      t.datetime :created_at, null: false

      t.check_constraint "jsonb_typeof(names) = 'array' AND jsonb_array_length(names) > 0", name: "inventory_headers_names_columns"
    end

    create_table :inventory_files do |t|
      t.string :kind, null: false
      t.string :made_by, null: false
      t.string :shop_domain, null: false
      # Which columns the file had (InventoryFiles::Csv::FORMAT): a try holds for the same ones only.
      t.integer :format, null: false
      t.references :shop_inventory_reading, null: false, foreign_key: true, index: false
      t.references :inventory_header, null: false, foreign_key: true, index: false
      t.references :storemate_upload, foreign_key: true, index: false
      t.references :reverse_of, foreign_key: { to_table: :inventory_files }
      t.string :location_id, null: false
      t.string :location_name, null: false
      t.integer :rows_count, null: false
      # { why a variant was not in it => how many }, and the products left for a further file by its size.
      t.jsonb :beside, null: false, default: {}
      t.integer :postponed, null: false, default: 0
      t.datetime :created_at, null: false

      t.jsonb :others
      t.references :checked_reading, foreign_key: { to_table: :shop_inventory_readings }, index: false
      t.datetime :checked_at
      t.integer :others_changed_count
      t.jsonb :others_changed, null: false, default: []
      t.string :others_confirmed_by
      t.datetime :others_confirmed_at

      t.check_constraint "kind IN ('one_product', 'whole', 'reverse')", name: "inventory_files_kind_known"
      t.check_constraint "(kind = 'reverse') = (reverse_of_id IS NOT NULL)", name: "inventory_files_reverse_names_its_file"
      t.check_constraint "(kind = 'reverse') = (storemate_upload_id IS NULL)", name: "inventory_files_units_have_their_export"
      t.check_constraint "rows_count > 0", name: "inventory_files_says_something"
      t.check_constraint "location_id ~ '^gid://shopify/Location/[0-9]+$'", name: "inventory_files_location_is_a_location"
      t.check_constraint "(checked_at IS NULL) = (checked_reading_id IS NULL) AND (checked_at IS NULL) = (others_changed_count IS NULL)", name: "inventory_files_checked_has_its_result"
      t.check_constraint "(others_confirmed_at IS NULL) = (others_confirmed_by IS NULL)", name: "inventory_files_confirmed_says_who"
    end

    create_table :inventory_file_rows do |t|
      t.references :inventory_file, null: false, foreign_key: true, index: false
      t.string :shopify_product_id, null: false
      t.string :shopify_variant_id, null: false
      t.string :handle, null: false
      t.string :product_title, null: false
      t.jsonb :options, null: false, default: []
      t.string :sku
      # The owner's own free units; none for a row that puts back what was there.
      t.integer :free_units
      t.integer :available, null: false
      t.integer :committed, null: false
      t.integer :unavailable, null: false
      t.integer :on_hand_current, null: false
      t.integer :on_hand_new, null: false

      t.string :outcome
      t.integer :on_hand_read
      t.integer :available_read
      t.integer :committed_read

      t.index %i[inventory_file_id shopify_variant_id], unique: true, name: "index_inventory_file_rows_once_per_file"
      t.check_constraint "shopify_product_id ~ '^gid://shopify/Product/[0-9]+$'", name: "inventory_file_rows_product_is_a_product"
      t.check_constraint "shopify_variant_id ~ '^gid://shopify/ProductVariant/[0-9]+$'", name: "inventory_file_rows_variant_is_a_variant"
      t.check_constraint "on_hand_current <> on_hand_new", name: "inventory_file_rows_change_something"
      t.check_constraint "free_units IS NULL OR (free_units >= 0 AND on_hand_new = free_units + committed + unavailable)", name: "inventory_file_rows_number_follows"
      t.check_constraint "outcome IS NULL OR outcome IN ('as_said', 'not_changed', 'other', 'gone')", name: "inventory_file_rows_outcome_known"
    end

    create_table :inventory_confirmations do |t|
      t.string :kind, null: false
      # What the page showed: [ { "id", … } ].
      t.jsonb :shown, null: false, default: []
      t.integer :shown_count, null: false
      t.string :confirmed_by, null: false
      t.datetime :created_at, null: false

      t.index %i[kind id]
      t.check_constraint "kind IN ('listings', 'units', 'products', 'sales')", name: "inventory_confirmations_kind_known"
      t.check_constraint "shown_count > 0", name: "inventory_confirmations_shows_something"
    end
  end
end
