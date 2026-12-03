# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_03_200000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"
  enable_extension "pg_trgm"

  create_table "admin_sessions", force: :cascade do |t|
    t.bigint "admin_user_id", null: false
    t.string "ip_address"
    t.string "user_agent"
    t.datetime "last_active_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["admin_user_id"], name: "index_admin_sessions_on_admin_user_id"
  end

  create_table "admin_users", force: :cascade do |t|
    t.string "email", null: false
    t.string "password_digest", null: false
    t.datetime "last_sign_in_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "lower((email)::text)", name: "index_admin_users_on_lower_email", unique: true
  end

  create_table "http_throttles", force: :cascade do |t|
    t.string "host", null: false
    t.datetime "next_request_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["host"], name: "index_http_throttles_on_host", unique: true
  end

  create_table "oauth_access_grants", force: :cascade do |t|
    t.bigint "resource_owner_id", null: false
    t.bigint "application_id", null: false
    t.string "token", null: false
    t.integer "expires_in", null: false
    t.text "redirect_uri", null: false
    t.string "scopes", default: "", null: false
    t.string "code_challenge"
    t.string "code_challenge_method"
    t.datetime "created_at", null: false
    t.datetime "revoked_at"
    t.index ["application_id"], name: "index_oauth_access_grants_on_application_id"
    t.index ["resource_owner_id"], name: "index_oauth_access_grants_on_resource_owner_id"
    t.index ["token"], name: "index_oauth_access_grants_on_token", unique: true
  end

  create_table "oauth_access_tokens", force: :cascade do |t|
    t.bigint "resource_owner_id", null: false
    t.bigint "application_id", null: false
    t.string "token", null: false
    t.string "refresh_token"
    t.integer "expires_in"
    t.string "scopes"
    t.datetime "created_at", null: false
    t.datetime "revoked_at"
    t.string "previous_refresh_token", default: "", null: false
    t.datetime "last_used_at"
    t.index ["application_id"], name: "index_oauth_access_tokens_on_application_id"
    t.index ["refresh_token"], name: "index_oauth_access_tokens_on_refresh_token", unique: true
    t.index ["resource_owner_id"], name: "index_oauth_access_tokens_on_resource_owner_id"
    t.index ["token"], name: "index_oauth_access_tokens_on_token", unique: true
  end

  create_table "oauth_applications", force: :cascade do |t|
    t.string "name", null: false
    t.string "uid", null: false
    t.string "secret"
    t.text "redirect_uri", null: false
    t.string "scopes", default: "", null: false
    t.boolean "confidential", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["uid"], name: "index_oauth_applications_on_uid", unique: true
  end

  create_table "product_changes", force: :cascade do |t|
    t.bigint "product_id", null: false
    t.bigint "sync_run_id"
    t.string "change_type", null: false
    t.string "field_name"
    t.jsonb "previous_value"
    t.jsonb "new_value"
    t.datetime "detected_at", null: false
    t.datetime "created_at", null: false
    t.index ["change_type"], name: "index_product_changes_on_change_type"
    t.index ["detected_at", "id"], name: "index_product_changes_on_detected_at_and_id", order: :desc
    t.index ["product_id", "detected_at", "id"], name: "index_product_changes_on_product_and_detected_at", order: { detected_at: :desc, id: :desc }
    t.index ["sync_run_id"], name: "index_product_changes_on_sync_run_id"
  end

  create_table "product_images", force: :cascade do |t|
    t.bigint "product_id", null: false
    t.string "image_key", null: false
    t.string "external_id"
    t.text "original_url", null: false
    t.text "source_url"
    t.text "zoom_url"
    t.text "thumbnail_url"
    t.integer "position", default: 0, null: false
    t.boolean "primary", default: false, null: false
    t.integer "width"
    t.integer "height"
    t.string "alt_text"
    t.string "content_hash"
    t.string "content_type"
    t.bigint "byte_size"
    t.string "url_origin", default: "page", null: false
    t.string "verification_status", default: "unverified", null: false
    t.datetime "last_verified_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["product_id", "image_key"], name: "index_product_images_on_product_id_and_image_key", unique: true
    t.index ["product_id", "position"], name: "index_product_images_on_product_id_and_position"
    t.index ["product_id"], name: "index_product_images_one_primary_per_product", unique: true, where: "\"primary\""
  end

  create_table "product_snapshots", force: :cascade do |t|
    t.bigint "product_id", null: false
    t.text "url", null: false
    t.integer "http_status"
    t.binary "body_gzip", null: false
    t.integer "body_bytesize", default: 0, null: false
    t.string "body_sha256"
    t.jsonb "auxiliary", default: {}, null: false
    t.datetime "fetched_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["product_id"], name: "index_product_snapshots_on_product_id", unique: true
  end

  create_table "product_variant_images", force: :cascade do |t|
    t.bigint "product_variant_id", null: false
    t.bigint "product_image_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["product_image_id"], name: "index_product_variant_images_on_product_image_id"
    t.index ["product_variant_id", "product_image_id"], name: "index_variant_images_uniqueness", unique: true
  end

  create_table "product_variants", force: :cascade do |t|
    t.bigint "product_id", null: false
    t.string "external_id"
    t.string "variant_key", null: false
    t.string "name", null: false
    t.jsonb "options", default: {}, null: false
    t.string "scale"
    t.decimal "full_price", precision: 12, scale: 2
    t.decimal "deposit_price", precision: 12, scale: 2
    t.decimal "remaining_balance", precision: 12, scale: 2
    t.jsonb "installment_plan", default: [], null: false
    t.string "currency"
    t.string "price_source"
    t.jsonb "dimensions"
    t.jsonb "packaging_dimensions"
    t.string "availability"
    t.integer "position", default: 0, null: false
    t.jsonb "raw_data", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["full_price"], name: "index_product_variants_on_full_price"
    t.index ["product_id", "position"], name: "index_product_variants_on_product_id_and_position"
    t.index ["product_id", "variant_key"], name: "index_product_variants_on_product_id_and_variant_key", unique: true
  end

  create_table "products", force: :cascade do |t|
    t.bigint "supplier_id", null: false
    t.string "external_id"
    t.string "source_url", null: false
    t.string "original_title"
    t.string "studio"
    t.string "character"
    t.string "franchise"
    t.string "product_type"
    t.string "scale"
    t.string "material"
    t.text "description"
    t.jsonb "features", default: [], null: false
    t.integer "edition_size"
    t.string "availability", default: "unknown", null: false
    t.date "release_date"
    t.string "release_date_raw"
    t.string "release_date_precision"
    t.jsonb "dimensions"
    t.jsonb "packaging_dimensions"
    t.jsonb "raw_data", default: {}, null: false
    t.jsonb "extraction_warnings", default: [], null: false
    t.string "extraction_status", default: "pending", null: false
    t.string "content_hash"
    t.string "thumbnail_url"
    t.integer "discovery_position"
    t.decimal "min_full_price", precision: 12, scale: 2
    t.decimal "max_full_price", precision: 12, scale: 2
    t.string "currency"
    t.boolean "needs_review", default: false, null: false
    t.datetime "reviewed_at"
    t.datetime "first_seen_at", null: false
    t.datetime "last_seen_at", null: false
    t.datetime "published_at"
    t.datetime "content_changed_at"
    t.datetime "last_scraped_at"
    t.datetime "last_attempted_at"
    t.datetime "refetch_requested_at"
    t.datetime "source_updated_at"
    t.integer "consecutive_failures", default: 0, null: false
    t.integer "consecutive_not_found", default: 0, null: false
    t.jsonb "last_error"
    t.datetime "delisted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "lower((franchise)::text)", name: "index_products_on_lower_franchise"
    t.index "lower((studio)::text)", name: "index_products_on_lower_studio"
    t.index ["availability"], name: "index_products_on_availability"
    t.index ["content_changed_at", "id"], name: "index_products_on_content_changed_at_and_id", order: :desc, where: "(content_changed_at IS NOT NULL)"
    t.index ["first_seen_at", "id"], name: "index_products_on_first_seen_at_and_id", order: :desc
    t.index ["needs_review"], name: "index_products_on_needs_review", where: "needs_review"
    t.index ["original_title"], name: "index_products_on_title_trgm", opclass: :gin_trgm_ops, using: :gin
    t.index ["published_at", "id"], name: "index_products_on_published_at_and_id", order: :desc, where: "(published_at IS NOT NULL)"
    t.index ["refetch_requested_at"], name: "index_products_on_refetch_requested_at", where: "(refetch_requested_at IS NOT NULL)"
    t.index ["supplier_id", "external_id"], name: "index_products_on_supplier_and_external_id", unique: true, where: "(external_id IS NOT NULL)"
    t.index ["supplier_id", "extraction_status"], name: "index_products_on_supplier_id_and_extraction_status"
    t.index ["supplier_id", "first_seen_at"], name: "index_products_on_supplier_id_and_first_seen_at"
    t.index ["supplier_id", "last_scraped_at"], name: "index_products_on_supplier_id_and_last_scraped_at"
    t.index ["supplier_id", "source_url"], name: "index_products_on_supplier_and_source_url", unique: true
  end

  create_table "suppliers", force: :cascade do |t|
    t.string "name", null: false
    t.string "slug", null: false
    t.string "base_url", null: false
    t.string "adapter", null: false
    t.boolean "active", default: true, null: false
    t.jsonb "configuration", default: {}, null: false
    t.datetime "last_successful_sync_at"
    t.jsonb "last_sync_checkpoint"
    t.text "robots_txt_body"
    t.integer "robots_txt_status"
    t.datetime "robots_txt_fetched_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["slug"], name: "index_suppliers_on_slug", unique: true
  end

  create_table "sync_runs", force: :cascade do |t|
    t.bigint "supplier_id", null: false
    t.string "mode", default: "incremental", null: false
    t.string "trigger", default: "cli", null: false
    t.string "status", default: "running", null: false
    t.datetime "started_at", null: false
    t.datetime "finished_at"
    t.boolean "catalog_scan_complete", default: false, null: false
    t.integer "pages_scanned", default: 0, null: false
    t.integer "products_discovered", default: 0, null: false
    t.integer "products_created", default: 0, null: false
    t.integer "products_updated", default: 0, null: false
    t.integer "products_unchanged", default: 0, null: false
    t.integer "products_failed", default: 0, null: false
    t.integer "products_deferred", default: 0, null: false
    t.integer "requests_count", default: 0, null: false
    t.integer "errors_count", default: 0, null: false
    t.bigint "duration_ms"
    t.jsonb "options", default: {}, null: false
    t.jsonb "checkpoint_before"
    t.jsonb "checkpoint_after"
    t.jsonb "error_summary", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["started_at", "id"], name: "index_sync_runs_on_started_at_and_id", order: :desc
    t.index ["status"], name: "index_sync_runs_on_status"
    t.index ["supplier_id", "started_at"], name: "index_sync_runs_on_supplier_id_and_started_at"
  end

  add_foreign_key "admin_sessions", "admin_users", on_delete: :cascade
  add_foreign_key "oauth_access_grants", "admin_users", column: "resource_owner_id", on_delete: :cascade
  add_foreign_key "oauth_access_grants", "oauth_applications", column: "application_id", on_delete: :cascade
  add_foreign_key "oauth_access_tokens", "admin_users", column: "resource_owner_id", on_delete: :cascade
  add_foreign_key "oauth_access_tokens", "oauth_applications", column: "application_id", on_delete: :cascade
  add_foreign_key "product_changes", "products", on_delete: :cascade
  add_foreign_key "product_changes", "sync_runs", on_delete: :nullify
  add_foreign_key "product_images", "products", on_delete: :cascade
  add_foreign_key "product_snapshots", "products", on_delete: :cascade
  add_foreign_key "product_variant_images", "product_images", on_delete: :cascade
  add_foreign_key "product_variant_images", "product_variants", on_delete: :cascade
  add_foreign_key "product_variants", "products", on_delete: :cascade
  add_foreign_key "products", "suppliers"
  add_foreign_key "sync_runs", "suppliers"
end
