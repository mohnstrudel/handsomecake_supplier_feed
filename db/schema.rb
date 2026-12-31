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

ActiveRecord::Schema[8.1].define(version: 2026_12_30_130000) do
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
    t.boolean "owner", default: false, null: false
    t.string "ground", default: "cream", null: false
    t.index "lower((email)::text)", name: "index_admin_users_on_lower_email", unique: true
    t.check_constraint "ground::text = ANY (ARRAY['cream'::character varying, 'sage'::character varying, 'mist'::character varying]::text[])", name: "admin_users_ground_known"
  end

  create_table "ai_model_prices", force: :cascade do |t|
    t.string "provider", null: false
    t.string "model", null: false
    t.decimal "input_per_million", precision: 12, scale: 6, null: false
    t.decimal "cached_input_per_million", precision: 12, scale: 6, null: false
    t.decimal "cache_write_per_million", precision: 12, scale: 6, null: false
    t.decimal "output_per_million", precision: 12, scale: 6, null: false
    t.string "currency", default: "USD", null: false
    t.date "valid_from", null: false
    t.string "source"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["provider", "model", "valid_from"], name: "index_ai_model_prices_on_provider_and_model_and_valid_from", unique: true
  end

  create_table "ai_requests", force: :cascade do |t|
    t.string "provider", null: false
    t.string "model", null: false
    t.string "purpose", null: false
    t.string "prompt_version", null: false
    t.string "fingerprint", limit: 64, null: false
    t.bigint "product_id"
    t.bigint "ai_model_price_id"
    t.string "run_key"
    t.string "status", default: "reserved", null: false
    t.integer "input_tokens"
    t.integer "cached_input_tokens"
    t.integer "cache_write_tokens"
    t.integer "output_tokens"
    t.integer "reasoning_tokens"
    t.jsonb "usage", default: {}, null: false
    t.decimal "reserved_cost", precision: 14, scale: 8, default: "0.0", null: false
    t.decimal "estimated_cost", precision: 14, scale: 8
    t.string "cost_basis", default: "none", null: false
    t.string "currency", default: "USD", null: false
    t.integer "duration_ms"
    t.integer "retry_count", default: 0, null: false
    t.string "provider_request_id"
    t.jsonb "error"
    t.datetime "started_at", null: false
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_model_price_id"], name: "index_ai_requests_on_ai_model_price_id"
    t.index ["fingerprint"], name: "index_ai_requests_on_fingerprint"
    t.index ["product_id"], name: "index_ai_requests_on_product_id"
    t.index ["run_key", "started_at"], name: "index_ai_requests_on_run_key_and_started_at", where: "(run_key IS NOT NULL)"
    t.index ["started_at"], name: "index_ai_requests_on_started_at"
    t.index ["status", "started_at"], name: "index_ai_requests_on_status_and_started_at"
    t.check_constraint "status::text = ANY (ARRAY['reserved'::character varying::text, 'succeeded'::character varying::text, 'refused'::character varying::text, 'cached'::character varying::text, 'failed'::character varying::text])", name: "ai_requests_status_known"
  end

  create_table "ai_results", force: :cascade do |t|
    t.string "fingerprint", limit: 64, null: false
    t.string "provider", null: false
    t.string "model", null: false
    t.string "purpose", null: false
    t.string "prompt_version", null: false
    t.jsonb "output"
    t.text "refusal"
    t.bigint "ai_request_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_request_id"], name: "index_ai_results_on_ai_request_id"
    t.index ["fingerprint"], name: "index_ai_results_on_fingerprint", unique: true
  end

  create_table "automation_stops", force: :cascade do |t|
    t.string "stopped_by", null: false
    t.string "note", limit: 200
    t.string "released_by"
    t.datetime "released_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "((released_at IS NULL))", name: "index_automation_stops_one_in_force", unique: true, where: "(released_at IS NULL)"
    t.check_constraint "(released_by IS NULL) = (released_at IS NULL)", name: "automation_stops_released_by_someone"
  end

  create_table "card_pictures", force: :cascade do |t|
    t.bigint "supplier_id", null: false
    t.string "external_id", null: false
    t.string "url", null: false
    t.string "fingerprint"
    t.string "sha256"
    t.integer "byte_size"
    t.datetime "read_at", null: false
    t.integer "attempts", default: 1, null: false
    t.string "failure"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["supplier_id", "external_id", "url"], name: "index_card_pictures_once_per_address", unique: true
    t.check_constraint "(fingerprint IS NULL) = (failure IS NOT NULL)", name: "card_pictures_read_or_failed"
    t.check_constraint "fingerprint IS NULL OR fingerprint::text ~ '^[0-9]+:[0-9a-f]{16}:[0-9a-f]{96}$'::text", name: "card_pictures_fingerprint_is_one"
  end

  create_table "catalog_cards", force: :cascade do |t|
    t.bigint "supplier_id", null: false
    t.string "external_id", null: false
    t.string "url"
    t.string "title"
    t.string "thumbnail_url"
    t.datetime "first_picture_at"
    t.string "kind"
    t.string "button"
    t.bigint "first_seen_walk_id", null: false
    t.bigint "last_seen_walk_id", null: false
    t.bigint "last_complete_walk_id"
    t.datetime "last_seen_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["last_complete_walk_id"], name: "index_catalog_cards_on_last_complete_walk_id"
    t.index ["last_seen_walk_id"], name: "index_catalog_cards_on_last_seen_walk_id"
    t.index ["supplier_id", "external_id"], name: "index_catalog_cards_on_supplier_id_and_external_id", unique: true
    t.check_constraint "button::text = ANY (ARRAY['add_to_cart'::character varying, 'choose_options'::character varying, 'out_of_stock'::character varying]::text[])", name: "catalog_cards_button_known"
    t.check_constraint "kind::text = ANY (ARRAY['pre_order'::character varying, 'in_stock'::character varying]::text[])", name: "catalog_cards_kind_known"
  end

  create_table "catalog_walks", force: :cascade do |t|
    t.bigint "supplier_id", null: false
    t.string "status", default: "open", null: false
    t.string "started_by", null: false
    t.string "resumed_by"
    t.string "stopped_by"
    t.datetime "started_at", null: false
    t.datetime "last_read_at"
    t.datetime "completed_at"
    t.datetime "blocked_at"
    t.datetime "resumed_at"
    t.datetime "stopped_at"
    t.string "start_url", null: false
    t.datetime "waits_until"
    t.string "last_page_url"
    t.string "previous_page_url"
    t.integer "pages_read", default: 0, null: false
    t.integer "slices", default: 0, null: false
    t.integer "restarts", default: 0, null: false
    t.integer "cards_seen", default: 0, null: false
    t.integer "cards_not_kept", default: 0, null: false
    t.bigint "lowest_id"
    t.integer "stated_total"
    t.string "last_error"
    t.datetime "last_error_at"
    t.integer "errors_in_a_row", default: 0, null: false
    t.integer "known_not_seen"
    t.integer "dates_out_of_order"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["supplier_id", "completed_at"], name: "index_catalog_walks_on_supplier_id_and_completed_at"
    t.index ["supplier_id"], name: "index_catalog_walks_one_unfinished_per_supplier", unique: true, where: "((status)::text = ANY ((ARRAY['open'::character varying, 'blocked'::character varying])::text[]))"
    t.check_constraint "(status::text = 'complete'::text) = (completed_at IS NOT NULL)", name: "catalog_walks_complete_has_its_time"
    t.check_constraint "(status::text = 'stopped'::text) = (stopped_at IS NOT NULL)", name: "catalog_walks_stopped_has_its_time"
    t.check_constraint "status::text <> 'blocked'::text OR blocked_at IS NOT NULL", name: "catalog_walks_blocked_has_its_time"
    t.check_constraint "status::text = ANY (ARRAY['open'::character varying, 'complete'::character varying, 'blocked'::character varying, 'stopped'::character varying]::text[])", name: "catalog_walks_status_known"
  end

  create_table "daily_job_runs", force: :cascade do |t|
    t.date "day", null: false
    t.string "job", null: false
    t.string "status", default: "waiting", null: false
    t.integer "attempts", default: 0, null: false
    t.datetime "due_at", null: false
    t.datetime "started_at"
    t.datetime "finished_at"
    t.jsonb "summary", default: {}, null: false
    t.jsonb "error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["day", "job"], name: "index_daily_job_runs_on_day_and_job", unique: true
    t.check_constraint "(finished_at IS NOT NULL) = (status::text = ANY (ARRAY['done'::character varying, 'failed'::character varying, 'blocked'::character varying, 'not_configured'::character varying]::text[]))", name: "daily_job_runs_finished_when_ended"
    t.check_constraint "attempts >= 0 AND (attempts = 0 OR started_at IS NOT NULL)", name: "daily_job_runs_attempts_counted"
    t.check_constraint "error IS NULL OR jsonb_typeof(error) = 'object'::text", name: "daily_job_runs_error_shape"
    t.check_constraint "job::text = ANY (ARRAY['stock_listings'::character varying, 'listings'::character varying, 'shop_stock'::character varying, 'report'::character varying]::text[])", name: "daily_job_runs_job_known"
    t.check_constraint "jsonb_typeof(summary) = 'object'::text", name: "daily_job_runs_summary_shape"
    t.check_constraint "status::text <> 'running'::text OR started_at IS NOT NULL AND attempts > 0", name: "daily_job_runs_running_was_begun"
    t.check_constraint "status::text = ANY (ARRAY['waiting'::character varying, 'running'::character varying, 'done'::character varying, 'failed'::character varying, 'blocked'::character varying, 'not_configured'::character varying]::text[])", name: "daily_job_runs_status_known"
  end

  create_table "daily_reports", force: :cascade do |t|
    t.date "day", null: false
    t.datetime "period_start", null: false
    t.datetime "period_end", null: false
    t.string "status", default: "built", null: false
    t.string "not_sent_reason"
    t.integer "attempts", default: 0, null: false
    t.integer "recipients"
    t.datetime "sent_at"
    t.jsonb "error"
    t.jsonb "content", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["day"], name: "index_daily_reports_on_day", unique: true
    t.check_constraint "(status::text = 'sent'::text) = (recipients IS NOT NULL) AND (recipients IS NULL OR recipients > 0)", name: "daily_reports_sent_to_someone"
    t.check_constraint "(status::text = 'sent'::text) = (sent_at IS NOT NULL)", name: "daily_reports_sent_when_accepted"
    t.check_constraint "attempts >= 0 AND (status::text = 'built'::text) = (attempts = 0)", name: "daily_reports_attempts_counted"
    t.check_constraint "jsonb_typeof(content) = 'object'::text", name: "daily_reports_content_shape"
    t.check_constraint "not_sent_reason IS NULL OR status::text = 'built'::text AND (not_sent_reason::text = ANY (ARRAY['no_recipient'::character varying, 'mail_not_configured'::character varying]::text[]))", name: "daily_reports_not_sent_reason_known"
    t.check_constraint "period_start < period_end", name: "daily_reports_period_in_order"
    t.check_constraint "status::text = ANY (ARRAY['built'::character varying, 'sending'::character varying, 'sent'::character varying, 'failed'::character varying, 'unknown'::character varying]::text[])", name: "daily_reports_status_known"
  end

  create_table "description_instructions", force: :cascade do |t|
    t.string "action", null: false
    t.text "audience"
    t.text "heading_guidance"
    t.text "paragraph_guidance"
    t.text "features_guidance"
    t.integer "heading_max_characters"
    t.integer "paragraph_min_words"
    t.integer "paragraph_max_words"
    t.integer "max_features"
    t.bigint "reused_from_id"
    t.string "saved_by", null: false
    t.datetime "created_at", null: false
    t.string "draws_on"
    t.text "rules"
    t.boolean "material_in_data"
    t.string "model"
    t.boolean "photos_in_data"
    t.check_constraint "(action::text = 'reused'::text) = (reused_from_id IS NOT NULL)", name: "description_instructions_reused_says_from"
    t.check_constraint "(char_length(rules) - char_length(replace(rules, '\n'::text, ''::text))) < 12 AND rules !~ '[^\\n]{251}'::text", name: "description_instructions_rules_fit"
    t.check_constraint "\nCASE\n    WHEN action::text = 'built_in'::text THEN num_nonnulls(audience, heading_guidance, paragraph_guidance, features_guidance, heading_max_characters, paragraph_min_words, paragraph_max_words, max_features) = 0\n    ELSE num_nulls(audience, heading_guidance, paragraph_guidance, features_guidance, heading_max_characters, paragraph_min_words, paragraph_max_words, max_features) = 0\nEND", name: "description_instructions_wording_whole"
    t.check_constraint "action::text <> 'built_in'::text OR num_nonnulls(draws_on, rules, material_in_data, model, photos_in_data) = 0", name: "description_instructions_built_in_bare"
    t.check_constraint "action::text = ANY (ARRAY['saved'::character varying, 'reused'::character varying, 'built_in'::character varying]::text[])", name: "description_instructions_action_known"
    t.check_constraint "audience ~ '\\S'::text AND char_length(audience) <= 1000 AND heading_guidance ~ '\\S'::text AND char_length(heading_guidance) <= 1000 AND paragraph_guidance ~ '\\S'::text AND char_length(paragraph_guidance) <= 1000 AND features_guidance ~ '\\S'::text AND char_length(features_guidance) <= 1000", name: "description_instructions_texts_fit"
    t.check_constraint "draws_on::text = ANY (ARRAY['data'::character varying, 'data_and_character'::character varying]::text[])", name: "description_instructions_draws_on_known"
    t.check_constraint "heading_max_characters >= 20 AND heading_max_characters <= 120", name: "description_instructions_heading_fits"
    t.check_constraint "max_features >= 1 AND max_features <= 10", name: "description_instructions_features_fit"
    t.check_constraint "model::text ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,99}$'::text", name: "description_instructions_model_named"
    t.check_constraint "paragraph_min_words >= 20 AND paragraph_min_words <= 200 AND paragraph_max_words >= 20 AND paragraph_max_words <= 200 AND (paragraph_max_words - paragraph_min_words) >= 10", name: "description_instructions_words_fit"
  end

  create_table "discounts", force: :cascade do |t|
    t.bigint "shop_variant_id", null: false
    t.decimal "amount_eur", precision: 10, scale: 2, null: false
    t.date "ends_on"
    t.string "entered_by", null: false
    t.datetime "ended_at"
    t.string "ended_by"
    t.decimal "regular_price_eur", precision: 10, scale: 2
    t.decimal "sale_price_eur", precision: 10, scale: 2
    t.datetime "written_at"
    t.uuid "written_run_id"
    t.datetime "closed_at"
    t.uuid "closed_run_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "sent"
    t.datetime "sent_at"
    t.index ["shop_variant_id"], name: "index_discounts_on_shop_variant_id"
    t.index ["shop_variant_id"], name: "index_discounts_one_open_per_variant", unique: true, where: "(closed_at IS NULL)"
    t.check_constraint "(ended_at IS NULL) = (ended_by IS NULL)", name: "discounts_ended_says_who"
    t.check_constraint "(regular_price_eur IS NULL) = (sale_price_eur IS NULL) AND (regular_price_eur IS NULL) = (written_at IS NULL) AND (regular_price_eur IS NULL) = (written_run_id IS NULL)", name: "discounts_written_together"
    t.check_constraint "(sent IS NULL) = (sent_at IS NULL) AND (sent IS NULL OR closed_at IS NULL)", name: "discounts_sent_is_open"
    t.check_constraint "amount_eur > 0::numeric", name: "discounts_amount_positive"
    t.check_constraint "closed_run_id IS NULL OR closed_at IS NOT NULL", name: "discounts_closed_by_a_run_is_closed"
    t.check_constraint "sale_price_eur IS NULL OR sale_price_eur > 0::numeric AND sale_price_eur < regular_price_eur", name: "discounts_sale_below_regular"
  end

  create_table "draft_waits", force: :cascade do |t|
    t.bigint "prepared_product_id", null: false
    t.bigint "import_run_id", null: false
    t.datetime "waiting_since", null: false
    t.datetime "created_at", null: false
    t.index ["import_run_id"], name: "index_draft_waits_on_import_run_id"
    t.index ["prepared_product_id"], name: "index_draft_waits_on_prepared_product_id", unique: true
  end

  create_table "exchange_rates", force: :cascade do |t|
    t.string "base_currency", limit: 3, null: false
    t.string "quote_currency", limit: 3, null: false
    t.decimal "rate", precision: 14, scale: 6, null: false
    t.date "rate_date", null: false
    t.string "source", null: false
    t.datetime "fetched_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["source", "base_currency", "quote_currency", "rate_date"], name: "index_exchange_rates_on_pair_and_date", unique: true
    t.check_constraint "rate > 0::numeric", name: "exchange_rates_rate_positive"
  end

  create_table "franchise_aliases", force: :cascade do |t|
    t.bigint "franchise_id", null: false
    t.string "name", null: false
    t.string "name_key", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["franchise_id"], name: "index_franchise_aliases_on_franchise_id"
    t.index ["name_key"], name: "index_franchise_aliases_on_name_key", unique: true
  end

  create_table "franchise_characters", force: :cascade do |t|
    t.bigint "franchise_id", null: false
    t.string "name", null: false
    t.string "name_key", null: false
    t.string "origin", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["franchise_id", "name_key"], name: "index_franchise_characters_on_franchise_id_and_name_key", unique: true
    t.index ["name_key"], name: "index_franchise_characters_on_name_key"
  end

  create_table "franchise_pushes", force: :cascade do |t|
    t.bigint "franchise_id"
    t.string "franchise_name", null: false
    t.string "requested_by", null: false
    t.string "shop_domain", null: false
    t.jsonb "shown_ids", default: [], null: false
    t.string "status"
    t.text "detail"
    t.string "shopify_metaobject_id"
    t.jsonb "similar_entries", default: [], null: false
    t.jsonb "steps", default: [], null: false
    t.datetime "started_at"
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.index ["franchise_id", "id"], name: "index_franchise_pushes_on_franchise_id_and_id"
    t.index ["franchise_id"], name: "index_franchise_pushes_one_open_per_franchise", unique: true, where: "(finished_at IS NULL)"
    t.check_constraint "(finished_at IS NULL) = (status IS NULL)", name: "franchise_pushes_status_when_finished"
    t.check_constraint "(status::text <> ALL (ARRAY['created'::character varying, 'linked'::character varying]::text[])) OR shopify_metaobject_id IS NOT NULL", name: "franchise_pushes_entry_named"
    t.check_constraint "jsonb_typeof(shown_ids) = 'array'::text AND jsonb_typeof(similar_entries) = 'array'::text AND jsonb_typeof(steps) = 'array'::text", name: "franchise_pushes_record_shapes"
    t.check_constraint "status IS NULL OR (status::text = ANY (ARRAY['created'::character varying, 'linked'::character varying, 'similar'::character varying, 'blocked'::character varying, 'refused'::character varying, 'failed'::character varying, 'unknown'::character varying]::text[]))", name: "franchise_pushes_status_known"
  end

  create_table "franchises", force: :cascade do |t|
    t.string "name", null: false
    t.string "official_name"
    t.string "status", default: "proposed", null: false
    t.string "origin", null: false
    t.string "confidence"
    t.jsonb "evidence", default: {}, null: false
    t.string "shopify_metaobject_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "category"
    t.string "category_set_by"
    t.datetime "category_set_at"
    t.string "standing"
    t.string "standing_set_by"
    t.datetime "standing_set_at"
    t.index "lower((name)::text)", name: "index_franchises_on_lower_name", unique: true
    t.index ["shopify_metaobject_id"], name: "index_franchises_on_shopify_metaobject_id", unique: true, where: "(shopify_metaobject_id IS NOT NULL)"
    t.check_constraint "(standing IS NULL) = (standing_set_by IS NULL) AND (standing IS NULL) = (standing_set_at IS NULL)", name: "franchises_standing_says_who"
    t.check_constraint "standing IS NULL OR (standing::text = ANY (ARRAY['main'::character varying, 'side'::character varying]::text[]))", name: "franchises_standing_known"
    t.check_constraint "status::text = ANY (ARRAY['confirmed'::character varying::text, 'proposed'::character varying::text])", name: "franchises_status_known"
  end

  create_table "held_back_pictures", force: :cascade do |t|
    t.string "url", null: false
    t.string "status", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["url"], name: "index_held_back_pictures_on_url", unique: true
    t.check_constraint "status::text = ANY (ARRAY['manual_review'::character varying, 'excluded'::character varying]::text[])", name: "held_back_pictures_status_known"
  end

  create_table "http_throttles", force: :cascade do |t|
    t.string "host", null: false
    t.datetime "next_request_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["host"], name: "index_http_throttles_on_host", unique: true
  end

  create_table "image_reviews", force: :cascade do |t|
    t.string "sha256", limit: 64, null: false
    t.string "provider", null: false
    t.string "model", null: false
    t.string "prompt_version", null: false
    t.string "rules_version", null: false
    t.string "status", null: false
    t.jsonb "reasons", default: [], null: false
    t.text "note"
    t.string "basis", null: false
    t.string "decided_by_model"
    t.bigint "ai_request_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_request_id"], name: "index_image_reviews_on_ai_request_id"
    t.index ["sha256", "provider", "model", "prompt_version", "rules_version"], name: "index_image_reviews_on_image_and_reviewer", unique: true
    t.check_constraint "status::text = ANY (ARRAY['approved'::character varying::text, 'manual_review'::character varying::text, 'excluded'::character varying::text])", name: "image_reviews_status_known"
  end

  create_table "import_decisions", force: :cascade do |t|
    t.bigint "prepared_product_id", null: false
    t.string "action", null: false
    t.string "decided_by", null: false
    t.jsonb "details", default: {}, null: false
    t.datetime "created_at", null: false
    t.index ["prepared_product_id", "id"], name: "index_import_decisions_on_prepared_product_id_and_id"
  end

  create_table "import_runs", force: :cascade do |t|
    t.string "stage", null: false
    t.string "status", null: false
    t.string "trigger", null: false
    t.datetime "started_at", null: false
    t.datetime "finished_at"
    t.date "since"
    t.integer "batch_limit", null: false
    t.jsonb "counts", default: {}, null: false
    t.decimal "ai_cost_usd", precision: 14, scale: 8, default: "0.0", null: false
    t.string "ai_stop"
    t.string "shop_stop"
    t.jsonb "notes", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "write_stop"
    t.string "stock_stop"
    t.boolean "keeps_stock", default: false, null: false
    t.bigint "stock_errors", default: [], null: false, array: true
    t.string "activate_stop"
    t.bigint "activation_errors", default: [], null: false, array: true
    t.boolean "keeps_prices", default: false, null: false
    t.string "price_stop"
    t.index ["started_at"], name: "index_import_runs_on_started_at"
    t.check_constraint "(status::text = 'running'::text) = (finished_at IS NULL)", name: "import_runs_finished_once_ended"
    t.check_constraint "batch_limit > 0 AND ai_cost_usd >= 0::numeric", name: "import_runs_numbers_valid"
    t.check_constraint "jsonb_typeof(counts) = 'object'::text AND jsonb_typeof(notes) = 'array'::text", name: "import_runs_record_shapes"
    t.check_constraint "stage::text = ANY (ARRAY['dry_run'::character varying, 'drafts'::character varying, 'activate'::character varying]::text[])", name: "import_runs_stage_known"
    t.check_constraint "status::text = ANY (ARRAY['running'::character varying, 'done'::character varying, 'time_box'::character varying, 'blocked'::character varying, 'failed'::character varying, 'skipped'::character varying, 'interrupted'::character varying]::text[])", name: "import_runs_status_known"
    t.check_constraint "trigger::text = ANY (ARRAY['scheduler'::character varying, 'cli'::character varying]::text[])", name: "import_runs_trigger_known"
  end

  create_table "import_steps", force: :cascade do |t|
    t.bigint "prepared_product_id", null: false
    t.string "name", null: false
    t.string "status", default: "pending", null: false
    t.string "input_fingerprint", limit: 64
    t.integer "attempts", default: 0, null: false
    t.string "blocked_reason"
    t.jsonb "error"
    t.jsonb "result", default: {}, null: false
    t.datetime "started_at"
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["prepared_product_id", "name"], name: "index_import_steps_on_prepared_product_id_and_name", unique: true
    t.index ["status", "name"], name: "index_import_steps_on_status_and_name"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'running'::character varying::text, 'succeeded'::character varying::text, 'failed'::character varying::text, 'blocked'::character varying::text, 'skipped'::character varying::text])", name: "import_steps_status_known"
  end

  create_table "inventory_confirmations", force: :cascade do |t|
    t.string "kind", null: false
    t.jsonb "shown", default: [], null: false
    t.integer "shown_count", null: false
    t.string "confirmed_by", null: false
    t.datetime "created_at", null: false
    t.index ["kind", "id"], name: "index_inventory_confirmations_on_kind_and_id"
    t.check_constraint "kind::text = ANY (ARRAY['listings'::character varying, 'units'::character varying, 'products'::character varying, 'sales'::character varying]::text[])", name: "inventory_confirmations_kind_known"
    t.check_constraint "shown_count > 0", name: "inventory_confirmations_shows_something"
  end

  create_table "inventory_file_rows", force: :cascade do |t|
    t.bigint "inventory_file_id", null: false
    t.string "shopify_product_id", null: false
    t.string "shopify_variant_id", null: false
    t.string "handle", null: false
    t.string "product_title", null: false
    t.jsonb "options", default: [], null: false
    t.string "sku"
    t.integer "free_units"
    t.integer "available", null: false
    t.integer "committed", null: false
    t.integer "unavailable", null: false
    t.integer "on_hand_current", null: false
    t.integer "on_hand_new", null: false
    t.string "outcome"
    t.integer "on_hand_read"
    t.integer "available_read"
    t.integer "committed_read"
    t.index ["inventory_file_id", "shopify_variant_id"], name: "index_inventory_file_rows_once_per_file", unique: true
    t.check_constraint "free_units IS NULL OR free_units >= 0 AND on_hand_new = (free_units + committed + unavailable)", name: "inventory_file_rows_number_follows"
    t.check_constraint "on_hand_current <> on_hand_new", name: "inventory_file_rows_change_something"
    t.check_constraint "outcome IS NULL OR (outcome::text = ANY (ARRAY['as_said'::character varying, 'not_changed'::character varying, 'other'::character varying, 'gone'::character varying]::text[]))", name: "inventory_file_rows_outcome_known"
    t.check_constraint "shopify_product_id::text ~ '^gid://shopify/Product/[0-9]+$'::text", name: "inventory_file_rows_product_is_a_product"
    t.check_constraint "shopify_variant_id::text ~ '^gid://shopify/ProductVariant/[0-9]+$'::text", name: "inventory_file_rows_variant_is_a_variant"
  end

  create_table "inventory_files", force: :cascade do |t|
    t.string "kind", null: false
    t.string "made_by", null: false
    t.string "shop_domain", null: false
    t.integer "format", null: false
    t.bigint "shop_inventory_reading_id", null: false
    t.bigint "inventory_header_id", null: false
    t.bigint "storemate_upload_id"
    t.bigint "reverse_of_id"
    t.string "location_id", null: false
    t.string "location_name", null: false
    t.integer "rows_count", null: false
    t.jsonb "beside", default: {}, null: false
    t.integer "postponed", default: 0, null: false
    t.datetime "created_at", null: false
    t.jsonb "others"
    t.bigint "checked_reading_id"
    t.datetime "checked_at"
    t.integer "others_changed_count"
    t.jsonb "others_changed", default: [], null: false
    t.string "others_confirmed_by"
    t.datetime "others_confirmed_at"
    t.datetime "units_known_until"
    t.index ["reverse_of_id"], name: "index_inventory_files_on_reverse_of_id"
    t.check_constraint "(checked_at IS NULL) = (checked_reading_id IS NULL) AND (checked_at IS NULL) = (others_changed_count IS NULL)", name: "inventory_files_checked_has_its_result"
    t.check_constraint "(kind::text = 'reverse'::text) = (reverse_of_id IS NOT NULL)", name: "inventory_files_reverse_names_its_file"
    t.check_constraint "(kind::text = 'reverse'::text) = (storemate_upload_id IS NULL)", name: "inventory_files_units_have_their_export"
    t.check_constraint "(others_confirmed_at IS NULL) = (others_confirmed_by IS NULL)", name: "inventory_files_confirmed_says_who"
    t.check_constraint "kind::text = ANY (ARRAY['one_product'::character varying, 'whole'::character varying, 'reverse'::character varying]::text[])", name: "inventory_files_kind_known"
    t.check_constraint "location_id::text ~ '^gid://shopify/Location/[0-9]+$'::text", name: "inventory_files_location_is_a_location"
    t.check_constraint "rows_count > 0", name: "inventory_files_says_something"
  end

  create_table "inventory_headers", force: :cascade do |t|
    t.jsonb "names", null: false
    t.string "saved_by", null: false
    t.datetime "created_at", null: false
    t.check_constraint "jsonb_typeof(names) = 'array'::text AND jsonb_array_length(names) > 0", name: "inventory_headers_names_columns"
  end

  create_table "model_comparison_runs", force: :cascade do |t|
    t.string "requested_by", null: false
    t.string "state", default: "asking", null: false
    t.integer "slices", default: 0, null: false
    t.integer "questions_count", null: false
    t.string "tried", default: [], null: false, array: true
    t.jsonb "failures", default: {}, null: false
    t.jsonb "in_a_row", default: {}, null: false
    t.datetime "worked_at"
    t.datetime "finished_at"
    t.string "ended", limit: 500
    t.string "stopped_by"
    t.string "error_class"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["state"], name: "index_model_comparison_runs_one_open", unique: true, where: "((state)::text = 'asking'::text)"
    t.check_constraint "(state::text = 'asking'::text) = (finished_at IS NULL)", name: "model_comparison_runs_finished_has_its_time"
    t.check_constraint "(state::text = 'ended'::text) = (ended IS NOT NULL)", name: "model_comparison_runs_ended_says_why"
    t.check_constraint "state::text = ANY (ARRAY['asking'::character varying, 'complete'::character varying, 'ended'::character varying]::text[])", name: "model_comparison_runs_state_known"
  end

  create_table "model_comparisons", force: :cascade do |t|
    t.bigint "model_comparison_run_id", null: false
    t.bigint "supplier_id", null: false
    t.string "shopify_product_id", null: false
    t.string "external_id", null: false
    t.string "product_title", null: false
    t.string "card_title", null: false
    t.string "product_pictures", null: false, array: true
    t.string "card_picture", null: false
    t.string "model", null: false
    t.string "prompt_version", null: false
    t.string "rules_version", null: false
    t.string "asked_digest", null: false
    t.string "result", null: false
    t.string "same_statue"
    t.integer "likelihood"
    t.jsonb "differences", default: [], null: false
    t.string "shown_pictures", default: [], null: false, array: true
    t.datetime "created_at", null: false
    t.index ["asked_digest"], name: "index_model_comparisons_once_per_question", unique: true
    t.index ["model_comparison_run_id"], name: "index_model_comparisons_on_model_comparison_run_id"
    t.index ["supplier_id", "external_id"], name: "index_model_comparisons_on_listing"
    t.check_constraint "(result::text = 'answered'::text) = (same_statue IS NOT NULL AND likelihood IS NOT NULL)", name: "model_comparisons_answered_has_its_answer"
    t.check_constraint "asked_digest::text ~ '^[0-9a-f]{64}$'::text", name: "model_comparisons_digest_is_one"
    t.check_constraint "likelihood >= 0 AND likelihood <= 100", name: "model_comparisons_likelihood_is_one"
    t.check_constraint "result::text = ANY (ARRAY['answered'::character varying, 'refused'::character varying, 'unusable'::character varying, 'held_back'::character varying, 'unavailable'::character varying]::text[])", name: "model_comparisons_result_known"
    t.check_constraint "same_statue::text = ANY (ARRAY['yes'::character varying, 'no'::character varying, 'unsure'::character varying]::text[])", name: "model_comparisons_same_statue_known"
    t.check_constraint "shopify_product_id::text ~ '^gid://shopify/Product/[0-9]+$'::text", name: "model_comparisons_product_is_a_product"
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

  create_table "older_product_decisions", force: :cascade do |t|
    t.string "shopify_product_id", null: false
    t.string "kind", null: false
    t.string "product_title", null: false
    t.string "vendor", null: false
    t.bigint "supplier_id"
    t.string "card_external_id"
    t.string "card_title"
    t.jsonb "candidates", default: [], null: false
    t.string "decided_by", null: false
    t.datetime "created_at", null: false
    t.index ["shopify_product_id", "id"], name: "index_older_product_decisions_on_shopify_product_id_and_id"
    t.check_constraint "(kind::text = 'card'::text) = (card_external_id IS NOT NULL AND supplier_id IS NOT NULL)", name: "older_product_decisions_card_names_its_card"
    t.check_constraint "jsonb_typeof(candidates) = 'array'::text", name: "older_product_decisions_candidates_are_a_list"
    t.check_constraint "kind::text = ANY (ARRAY['card'::character varying, 'none'::character varying, 'left_out'::character varying, 'taken_back'::character varying]::text[])", name: "older_product_decisions_kind_known"
    t.check_constraint "shopify_product_id::text ~ '^gid://shopify/Product/[0-9]+$'::text", name: "older_product_decisions_product_is_a_product"
  end

  create_table "other_statues", force: :cascade do |t|
    t.bigint "prepared_product_id", null: false
    t.string "shopify_product_id", null: false
    t.string "title"
    t.string "basis", null: false
    t.string "skus", default: [], null: false, array: true
    t.string "decided_by", null: false
    t.datetime "created_at", null: false
    t.index ["prepared_product_id", "shopify_product_id"], name: "index_other_statues_on_pair", unique: true
    t.check_constraint "basis::text = ANY (ARRAY['sku'::character varying, 'title'::character varying, 'similar'::character varying]::text[])", name: "other_statues_basis_known"
    t.check_constraint "shopify_product_id::text ~ '^gid://shopify/Product/[0-9]+$'::text", name: "other_statues_id_is_a_product"
  end

  create_table "prepared_images", force: :cascade do |t|
    t.bigint "prepared_product_id", null: false
    t.bigint "product_image_id", null: false
    t.bigint "image_review_id"
    t.integer "position", default: 0, null: false
    t.string "sha256", limit: 64
    t.string "status", default: "manual_review", null: false
    t.jsonb "reasons", default: [], null: false
    t.text "note"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "reviewed_status", default: "manual_review", null: false
    t.string "decision"
    t.string "decided_by"
    t.datetime "decided_at"
    t.string "visual_hash"
    t.string "origin_hash"
    t.text "reviewed_url"
    t.string "listed_hash"
    t.string "seen_sha256", limit: 64
    t.index ["image_review_id"], name: "index_prepared_images_on_image_review_id"
    t.index ["prepared_product_id", "position"], name: "index_prepared_images_on_prepared_product_id_and_position"
    t.index ["prepared_product_id", "product_image_id"], name: "index_prepared_images_uniqueness", unique: true
    t.index ["product_image_id"], name: "index_prepared_images_on_product_image_id"
    t.index ["sha256"], name: "index_prepared_images_on_sha256", where: "(sha256 IS NOT NULL)"
    t.check_constraint "decision IS NULL OR (decision::text = ANY (ARRAY['approved'::character varying::text, 'excluded'::character varying::text]))", name: "prepared_images_decision_known"
    t.check_constraint "reviewed_status::text = ANY (ARRAY['approved'::character varying::text, 'manual_review'::character varying::text, 'excluded'::character varying::text])", name: "prepared_images_reviewed_status_known"
    t.check_constraint "status::text <> 'approved'::text OR NOT (reasons @> '[\"possible_minor\"]'::jsonb OR reasons @> '[\"sexualised_minor\"]'::jsonb)", name: "prepared_images_no_approval_of_a_possible_minor"
    t.check_constraint "status::text <> 'approved'::text OR reviewed_status::text = 'approved'::text OR reviewed_status::text = 'manual_review'::text AND decision::text = 'approved'::text", name: "prepared_images_approval_has_a_basis"
    t.check_constraint "status::text = ANY (ARRAY['approved'::character varying::text, 'manual_review'::character varying::text, 'excluded'::character varying::text])", name: "prepared_images_status_known"
  end

  create_table "prepared_product_sources", force: :cascade do |t|
    t.bigint "prepared_product_id", null: false
    t.bigint "product_id", null: false
    t.string "role", default: "primary", null: false
    t.string "source_url", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["prepared_product_id", "product_id"], name: "index_prepared_product_sources_uniqueness", unique: true
    t.index ["prepared_product_id"], name: "index_prepared_product_sources_one_primary", unique: true, where: "((role)::text = 'primary'::text)"
    t.index ["product_id"], name: "index_prepared_product_sources_on_product_id"
    t.check_constraint "role::text = ANY (ARRAY['primary'::character varying::text, 'alias'::character varying::text])", name: "prepared_product_sources_role_known"
  end

  create_table "prepared_products", force: :cascade do |t|
    t.string "import_key", null: false
    t.string "state", default: "new", null: false
    t.string "eligibility", default: "undecided", null: false
    t.jsonb "review_reasons", default: [], null: false
    t.jsonb "exclusion_reasons", default: [], null: false
    t.jsonb "notes", default: [], null: false
    t.bigint "franchise_id"
    t.string "character"
    t.string "theme"
    t.string "studio"
    t.string "material"
    t.string "title"
    t.jsonb "copy"
    t.jsonb "translations"
    t.string "warehouse_location"
    t.date "release_date"
    t.string "release_date_basis"
    t.jsonb "dimensions"
    t.jsonb "packed_size"
    t.integer "edition_size"
    t.jsonb "analysis"
    t.jsonb "field_origins", default: {}, null: false
    t.string "locked_fields", default: [], null: false, array: true
    t.datetime "prepared_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "hold"
    t.text "hold_note"
    t.text "review_note"
    t.jsonb "acknowledged_reasons", default: [], null: false
    t.datetime "run_requested_at"
    t.string "first_image_sha256", limit: 64
    t.string "second_image_sha256", limit: 64
    t.string "standing"
    t.jsonb "version_lines_release"
    t.datetime "version_photos_asked_at"
    t.index ["franchise_id"], name: "index_prepared_products_on_franchise_id"
    t.index ["import_key"], name: "index_prepared_products_on_import_key", unique: true
    t.index ["state"], name: "index_prepared_products_on_state"
    t.check_constraint "eligibility::text = ANY (ARRAY['undecided'::character varying::text, 'eligible'::character varying::text, 'manual_review'::character varying::text, 'excluded'::character varying::text])", name: "prepared_products_eligibility_known"
    t.check_constraint "first_image_sha256 IS NULL OR first_image_sha256::text ~ '^[0-9a-f]{64}$'::text", name: "prepared_products_first_image_is_a_file"
    t.check_constraint "first_image_sha256 IS NULL OR second_image_sha256 IS NULL OR first_image_sha256::text <> second_image_sha256::text", name: "prepared_products_image_places_differ"
    t.check_constraint "hold IS NULL OR (hold::text = ANY (ARRAY['paused'::character varying, 'excluded'::character varying, 'joined'::character varying, 'stock_only'::character varying]::text[]))", name: "prepared_products_hold_known"
    t.check_constraint "second_image_sha256 IS NULL OR second_image_sha256::text ~ '^[0-9a-f]{64}$'::text", name: "prepared_products_second_image_is_a_file"
    t.check_constraint "standing IS NULL OR (standing::text = ANY (ARRAY['main'::character varying, 'side'::character varying]::text[]))", name: "prepared_products_standing_known"
    t.check_constraint "state::text = ANY (ARRAY['new'::character varying::text, 'waiting'::character varying::text, 'failed'::character varying::text, 'review'::character varying::text, 'ready'::character varying::text, 'excluded'::character varying::text])", name: "prepared_products_state_known"
    t.check_constraint "version_lines_release IS NULL OR jsonb_typeof(version_lines_release) = 'object'::text", name: "prepared_products_version_lines_release_is_an_object"
  end

  create_table "prepared_variant_sources", force: :cascade do |t|
    t.bigint "prepared_variant_id", null: false
    t.bigint "product_variant_id", null: false
    t.string "role", default: "base", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["prepared_variant_id", "product_variant_id"], name: "index_prepared_variant_sources_uniqueness", unique: true
    t.index ["prepared_variant_id"], name: "index_prepared_variant_sources_one_base", unique: true, where: "((role)::text = 'base'::text)"
    t.index ["product_variant_id"], name: "index_prepared_variant_sources_on_product_variant_id"
    t.check_constraint "role::text = ANY (ARRAY['base'::character varying::text, 'addon'::character varying::text])", name: "prepared_variant_sources_role_known"
  end

  create_table "prepared_variants", force: :cascade do |t|
    t.bigint "prepared_product_id", null: false
    t.string "variant_key", null: false
    t.integer "position", default: 0, null: false
    t.string "status", default: "active", null: false
    t.jsonb "status_reasons", default: [], null: false
    t.string "name"
    t.string "scale"
    t.string "edition"
    t.string "color"
    t.jsonb "unresolved_options", default: [], null: false
    t.jsonb "dimensions"
    t.string "sku"
    t.decimal "supplier_price_usd", precision: 12, scale: 2
    t.decimal "usd_per_eur", precision: 14, scale: 6
    t.date "exchange_rate_date"
    t.string "exchange_rate_source"
    t.integer "price_surcharge_eur"
    t.decimal "purchase_price_eur", precision: 14, scale: 4
    t.decimal "shipping_cost_eur", precision: 10, scale: 2
    t.decimal "gross_price_eur", precision: 14, scale: 4
    t.decimal "price_eur", precision: 10, scale: 2
    t.decimal "cost_per_item_eur", precision: 10, scale: 2
    t.string "price_status", default: "pending", null: false
    t.string "pricing_rules_version"
    t.datetime "priced_at"
    t.jsonb "field_origins", default: {}, null: false
    t.string "locked_fields", default: [], null: false, array: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "manual_shipping_cost_eur", precision: 10, scale: 2
    t.string "shipping_cost_basis"
    t.index "lower((sku)::text)", name: "index_prepared_variants_on_lower_sku", unique: true, where: "(sku IS NOT NULL)"
    t.index ["prepared_product_id", "position"], name: "index_prepared_variants_on_prepared_product_id_and_position"
    t.index ["prepared_product_id", "variant_key"], name: "index_prepared_variants_on_product_and_key", unique: true
    t.check_constraint "(shipping_cost_eur IS NULL) = (shipping_cost_basis IS NULL)", name: "prepared_variants_shipping_has_a_basis"
    t.check_constraint "manual_shipping_cost_eur IS NULL OR manual_shipping_cost_eur >= 0::numeric", name: "prepared_variants_manual_shipping_not_negative"
    t.check_constraint "price_eur IS NULL OR price_eur >= 0::numeric", name: "prepared_variants_price_not_negative"
    t.check_constraint "price_status::text = ANY (ARRAY['pending'::character varying::text, 'calculated'::character varying::text, 'manual'::character varying::text, 'manual_required'::character varying::text, 'unavailable'::character varying::text])", name: "prepared_variants_price_status_known"
    t.check_constraint "price_surcharge_eur IS NULL OR (price_surcharge_eur = ANY (ARRAY[0, 5, 15, 20]))", name: "prepared_variants_surcharge_known"
    t.check_constraint "shipping_cost_basis IS NULL OR (shipping_cost_basis::text = ANY (ARRAY['rules'::character varying, 'manual'::character varying]::text[]))", name: "prepared_variants_shipping_basis_known"
    t.check_constraint "status::text = ANY (ARRAY['active'::character varying::text, 'excluded'::character varying::text, 'withdrawn'::character varying::text])", name: "prepared_variants_status_known"
  end

  create_table "prepared_version_lines", force: :cascade do |t|
    t.bigint "prepared_product_id", null: false
    t.string "label", null: false
    t.string "text"
    t.jsonb "translations"
    t.string "source"
    t.jsonb "details", default: {}, null: false
    t.jsonb "field_origins", default: {}, null: false
    t.string "locked_fields", default: [], null: false, array: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["prepared_product_id", "label"], name: "index_prepared_version_lines_on_product_and_label", unique: true
    t.check_constraint "char_length(label::text) >= 1 AND char_length(label::text) <= 40 AND label::text = btrim(label::text)", name: "prepared_version_lines_label_is_a_short_text"
    t.check_constraint "source IS NULL OR (source::text = ANY (ARRAY['option'::character varying, 'description'::character varying, 'photos'::character varying, 'letters'::character varying]::text[]))", name: "prepared_version_lines_source_known"
    t.check_constraint "text IS NULL OR char_length(text::text) >= 1 AND char_length(text::text) <= 80", name: "prepared_version_lines_text_is_a_short_line"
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
    t.string "sha256", limit: 64
    t.datetime "sha256_at"
    t.index ["product_id", "image_key"], name: "index_product_images_on_product_id_and_image_key", unique: true
    t.index ["product_id", "position"], name: "index_product_images_on_product_id_and_position"
    t.index ["product_id"], name: "index_product_images_one_primary_per_product", unique: true, where: "\"primary\""
    t.index ["sha256"], name: "index_product_images_on_sha256", where: "(sha256 IS NOT NULL)"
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
    t.integer "stock_quantity"
    t.index ["full_price"], name: "index_product_variants_on_full_price"
    t.index ["product_id", "position"], name: "index_product_variants_on_product_id_and_position"
    t.index ["product_id", "variant_key"], name: "index_product_variants_on_product_id_and_variant_key", unique: true
    t.check_constraint "stock_quantity >= 0", name: "product_variants_stock_quantity_not_negative"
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
    t.integer "stock_quantity"
    t.datetime "not_found_counted_at"
    t.datetime "first_picture_at"
    t.index "LEAST(first_picture_at, first_seen_at) DESC NULLS LAST, id DESC", name: "index_products_on_supplier_time_and_id"
    t.index "lower((franchise)::text)", name: "index_products_on_lower_franchise"
    t.index "lower((studio)::text)", name: "index_products_on_lower_studio"
    t.index ["availability"], name: "index_products_on_availability"
    t.index ["content_changed_at", "id"], name: "index_products_on_content_changed_at_and_id", order: :desc, where: "(content_changed_at IS NOT NULL)"
    t.index ["first_seen_at", "id"], name: "index_products_on_first_seen_at_and_id", order: :desc
    t.index ["needs_review"], name: "index_products_on_needs_review", where: "needs_review"
    t.index ["published_at", "id"], name: "index_products_on_published_at_and_id", order: :desc, where: "(published_at IS NOT NULL)"
    t.index ["refetch_requested_at"], name: "index_products_on_refetch_requested_at", where: "(refetch_requested_at IS NOT NULL)"
    t.index ["supplier_id", "external_id"], name: "index_products_on_supplier_and_external_id", unique: true, where: "(external_id IS NOT NULL)"
    t.index ["supplier_id", "extraction_status"], name: "index_products_on_supplier_id_and_extraction_status"
    t.index ["supplier_id", "first_seen_at"], name: "index_products_on_supplier_id_and_first_seen_at"
    t.index ["supplier_id", "last_scraped_at"], name: "index_products_on_supplier_id_and_last_scraped_at"
    t.index ["supplier_id", "source_url"], name: "index_products_on_supplier_and_source_url", unique: true
    t.check_constraint "stock_quantity >= 0", name: "products_stock_quantity_not_negative"
  end

  create_table "purchases", force: :cascade do |t|
    t.bigint "shop_variant_id", null: false
    t.integer "quantity", null: false
    t.date "purchased_on", null: false
    t.string "reference"
    t.string "source", null: false
    t.string "entered_by", null: false
    t.datetime "voided_at"
    t.string "voided_by"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["shop_variant_id"], name: "index_purchases_on_shop_variant_id"
    t.index ["source", "reference", "shop_variant_id"], name: "index_purchases_once_per_reference", unique: true, where: "((reference IS NOT NULL) AND (voided_at IS NULL))"
    t.check_constraint "(voided_at IS NULL) = (voided_by IS NULL)", name: "purchases_voided_says_who"
    t.check_constraint "quantity > 0", name: "purchases_quantity_positive"
    t.check_constraint "source::text = ANY (ARRAY['manual'::character varying, 'file'::character varying, 'take_over'::character varying]::text[])", name: "purchases_source_known"
  end

  create_table "reauth_failures", force: :cascade do |t|
    t.bigint "admin_user_id", null: false
    t.datetime "created_at", null: false
    t.index ["admin_user_id", "created_at"], name: "index_reauth_failures_on_admin_user_id_and_created_at"
  end

  create_table "scheduled_activations", force: :cascade do |t|
    t.bigint "prepared_product_id", null: false
    t.bigint "import_run_id", null: false
    t.bigint "preview_id", null: false
    t.bigint "shop_push_id"
    t.string "shop_domain", null: false
    t.string "status"
    t.datetime "started_at", null: false
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["import_run_id"], name: "index_scheduled_activations_on_import_run_id"
    t.index ["prepared_product_id"], name: "index_scheduled_activations_on_prepared_product_id", unique: true
    t.index ["preview_id"], name: "index_scheduled_activations_on_preview_id", unique: true
    t.index ["shop_push_id"], name: "index_scheduled_activations_on_shop_push_id"
    t.index ["started_at"], name: "index_scheduled_activations_on_started_at"
    t.check_constraint "(status IS NULL) = (finished_at IS NULL)", name: "scheduled_activations_finished_with_an_outcome"
    t.check_constraint "status IS NULL OR (status::text = ANY (ARRAY['done'::character varying, 'incomplete'::character varying, 'failed'::character varying, 'blocked'::character varying, 'unknown'::character varying]::text[]))", name: "scheduled_activations_status_known"
  end

  create_table "scheduled_drafts", force: :cascade do |t|
    t.bigint "prepared_product_id", null: false
    t.bigint "import_run_id", null: false
    t.bigint "preview_id", null: false
    t.bigint "shop_push_id"
    t.string "shop_domain", null: false
    t.string "status"
    t.datetime "started_at", null: false
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["import_run_id"], name: "index_scheduled_drafts_on_import_run_id"
    t.index ["prepared_product_id"], name: "index_scheduled_drafts_on_prepared_product_id", unique: true
    t.index ["preview_id"], name: "index_scheduled_drafts_on_preview_id", unique: true
    t.index ["shop_push_id"], name: "index_scheduled_drafts_on_shop_push_id"
    t.index ["started_at"], name: "index_scheduled_drafts_on_started_at"
    t.check_constraint "(status IS NULL) = (finished_at IS NULL)", name: "scheduled_drafts_finished_with_an_outcome"
    t.check_constraint "status IS NULL OR (status::text = ANY (ARRAY['done'::character varying, 'incomplete'::character varying, 'failed'::character varying, 'blocked'::character varying, 'unknown'::character varying]::text[]))", name: "scheduled_drafts_status_known"
  end

  create_table "scheduled_maintenances", force: :cascade do |t|
    t.bigint "prepared_product_id", null: false
    t.bigint "import_run_id", null: false
    t.bigint "preview_id", null: false
    t.bigint "shop_push_id"
    t.string "shop_domain", null: false
    t.boolean "lowers", null: false
    t.boolean "cuts_to_zero", default: false, null: false
    t.string "status"
    t.datetime "started_at", null: false
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "place_only", default: false, null: false
    t.boolean "prices_only", default: false, null: false
    t.boolean "ends_discount", default: false, null: false
    t.index ["import_run_id"], name: "index_scheduled_maintenances_on_import_run_id"
    t.index ["prepared_product_id"], name: "index_scheduled_maintenances_on_prepared_product_id"
    t.index ["prepared_product_id"], name: "index_scheduled_maintenances_one_open_a_product", unique: true, where: "(status IS NULL)"
    t.index ["preview_id"], name: "index_scheduled_maintenances_on_preview_id", unique: true
    t.index ["shop_push_id"], name: "index_scheduled_maintenances_on_shop_push_id"
    t.index ["started_at"], name: "index_scheduled_maintenances_on_started_at"
    t.check_constraint "(status IS NULL) = (finished_at IS NULL)", name: "scheduled_maintenances_finished_with_an_outcome"
    t.check_constraint "NOT ends_discount OR prices_only", name: "scheduled_maintenances_a_discount_is_a_price"
    t.check_constraint "NOT place_only OR NOT (lowers OR cuts_to_zero)", name: "scheduled_maintenances_place_only_writes_no_stock"
    t.check_constraint "NOT prices_only OR NOT (lowers OR cuts_to_zero OR place_only)", name: "scheduled_maintenances_prices_only_writes_no_stock"
    t.check_constraint "status IS NULL OR (status::text = ANY (ARRAY['done'::character varying, 'incomplete'::character varying, 'failed'::character varying, 'blocked'::character varying, 'unknown'::character varying]::text[]))", name: "scheduled_maintenances_status_known"
  end

  create_table "setting_changes", force: :cascade do |t|
    t.string "key", null: false
    t.string "action", null: false
    t.text "old_value"
    t.text "new_value"
    t.string "source_before"
    t.string "source_after"
    t.boolean "owner_switch", default: false, null: false
    t.boolean "values_kept", default: true, null: false
    t.string "changed_by", null: false
    t.string "note", limit: 200
    t.datetime "created_at", null: false
    t.index ["created_at"], name: "index_setting_changes_of_owner_switches", where: "owner_switch"
    t.index ["key", "created_at"], name: "index_setting_changes_on_key_and_created_at"
    t.check_constraint "(source_before IS NULL OR (source_before::text = ANY (ARRAY['page'::character varying, 'heroku'::character varying, 'default'::character varying]::text[]))) AND (source_after IS NULL OR (source_after::text = ANY (ARRAY['page'::character varying, 'heroku'::character varying, 'default'::character varying]::text[])))", name: "setting_changes_source_known"
    t.check_constraint "action::text = ANY (ARRAY['saved'::character varying, 'cleared'::character varying, 'taken_over'::character varying]::text[])", name: "setting_changes_action_known"
    t.check_constraint "key::text !~ '(SECRET|TOKEN|PASSWORD|_KEY|CLIENT_ID|USERNAME|DATABASE_URL|ADMIN_EMAIL)'::text", name: "setting_changes_hold_no_secret"
    t.check_constraint "key::text ~ '^[A-Z][A-Z0-9_]*$'::text", name: "setting_changes_key_is_a_name"
    t.check_constraint "values_kept OR old_value IS NULL AND new_value IS NULL", name: "setting_changes_personal_values_not_kept"
  end

  create_table "settings", force: :cascade do |t|
    t.string "key", null: false
    t.text "value", null: false
    t.string "saved_by", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_settings_on_key", unique: true
    t.check_constraint "key::text !~ '(SECRET|TOKEN|PASSWORD|_KEY|CLIENT_ID|USERNAME|DATABASE_URL|ADMIN_EMAIL)'::text", name: "settings_hold_no_secret"
    t.check_constraint "key::text ~ '^[A-Z][A-Z0-9_]*$'::text", name: "settings_key_is_a_name"
  end

  create_table "shop_inventory_items", force: :cascade do |t|
    t.bigint "shop_inventory_reading_id", null: false
    t.string "shopify_product_id", null: false
    t.string "handle", null: false
    t.string "product_title", null: false
    t.string "vendor", null: false
    t.string "product_status", null: false
    t.string "shopify_variant_id", null: false
    t.integer "position", null: false
    t.string "sku"
    t.jsonb "options", default: [], null: false
    t.string "inventory_policy", null: false
    t.boolean "tracked", null: false
    t.string "inventory_item_id", null: false
    t.boolean "stocked", null: false
    t.integer "available"
    t.integer "on_hand"
    t.integer "committed"
    t.index ["shop_inventory_reading_id", "shopify_product_id"], name: "index_shop_inventory_items_on_reading_and_product"
    t.index ["shop_inventory_reading_id", "shopify_variant_id"], name: "index_shop_inventory_items_once_per_reading", unique: true
    t.check_constraint "inventory_item_id::text ~ '^gid://shopify/InventoryItem/[0-9]+$'::text", name: "shop_inventory_items_item_is_an_inventory_item"
    t.check_constraint "inventory_policy::text = ANY (ARRAY['DENY'::character varying, 'CONTINUE'::character varying]::text[])", name: "shop_inventory_items_policy_known"
    t.check_constraint "shopify_product_id::text ~ '^gid://shopify/Product/[0-9]+$'::text", name: "shop_inventory_items_product_is_a_product"
    t.check_constraint "shopify_variant_id::text ~ '^gid://shopify/ProductVariant/[0-9]+$'::text", name: "shop_inventory_items_variant_is_a_variant"
    t.check_constraint "stocked = (available IS NOT NULL AND on_hand IS NOT NULL AND committed IS NOT NULL) AND (stocked OR available IS NULL AND on_hand IS NULL AND committed IS NULL)", name: "shop_inventory_items_stocked_has_its_numbers"
  end

  create_table "shop_inventory_readings", force: :cascade do |t|
    t.string "requested_by", null: false
    t.string "shop_domain", null: false
    t.string "state", default: "reading", null: false
    t.datetime "started_at"
    t.datetime "finished_at"
    t.string "location_id"
    t.string "location_name"
    t.integer "products_count"
    t.integer "variants_count"
    t.string "failure", limit: 500
    t.string "error_class"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["state"], name: "index_shop_inventory_readings_one_open_one_complete", unique: true, where: "((state)::text = ANY ((ARRAY['reading'::character varying, 'complete'::character varying])::text[]))"
    t.check_constraint "(state::text = 'failed'::text) = (failure IS NOT NULL)", name: "shop_inventory_readings_failed_says_why"
    t.check_constraint "(state::text = 'reading'::text) = (finished_at IS NULL)", name: "shop_inventory_readings_finished_has_its_time"
    t.check_constraint "(state::text = ANY (ARRAY['complete'::character varying, 'replaced'::character varying]::text[])) = (products_count IS NOT NULL AND variants_count IS NOT NULL AND location_id IS NOT NULL AND location_name IS NOT NULL)", name: "shop_inventory_readings_complete_has_its_counts"
    t.check_constraint "location_id IS NULL OR location_id::text ~ '^gid://shopify/Location/[0-9]+$'::text", name: "shop_inventory_readings_location_is_a_location"
    t.check_constraint "state::text = ANY (ARRAY['reading'::character varying, 'complete'::character varying, 'replaced'::character varying, 'failed'::character varying]::text[])", name: "shop_inventory_readings_state_known"
  end

  create_table "shop_picture_readings", force: :cascade do |t|
    t.string "requested_by", null: false
    t.string "shop_domain", null: false
    t.string "state", default: "reading", null: false
    t.integer "slices", default: 0, null: false
    t.datetime "started_at"
    t.datetime "addresses_at"
    t.datetime "worked_at"
    t.datetime "finished_at"
    t.integer "products_count"
    t.integer "pictures_count"
    t.string "without_pictures", default: [], null: false, array: true
    t.string "failure", limit: 500
    t.string "error_class"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["state"], name: "index_shop_picture_readings_one_open", unique: true, where: "((state)::text = 'reading'::text)"
    t.check_constraint "(addresses_at IS NOT NULL) = (products_count IS NOT NULL AND pictures_count IS NOT NULL)", name: "shop_picture_readings_addresses_have_their_counts"
    t.check_constraint "(state::text = 'failed'::text) = (failure IS NOT NULL)", name: "shop_picture_readings_failed_says_why"
    t.check_constraint "(state::text = 'reading'::text) = (finished_at IS NULL)", name: "shop_picture_readings_finished_has_its_time"
    t.check_constraint "state::text <> 'complete'::text OR addresses_at IS NOT NULL", name: "shop_picture_readings_complete_has_addresses"
    t.check_constraint "state::text = ANY (ARRAY['reading'::character varying, 'complete'::character varying, 'failed'::character varying]::text[])", name: "shop_picture_readings_state_known"
  end

  create_table "shop_pictures", force: :cascade do |t|
    t.string "shopify_product_id", null: false
    t.string "media_id", null: false
    t.integer "position", null: false
    t.string "url", null: false
    t.string "fingerprint"
    t.datetime "read_at"
    t.string "failure"
    t.integer "attempts", default: 0, null: false
    t.index ["id"], name: "index_shop_pictures_not_read", where: "(read_at IS NULL)"
    t.index ["shopify_product_id", "media_id"], name: "index_shop_pictures_once_per_product", unique: true
    t.check_constraint "\"position\" > 0", name: "shop_pictures_position_counts_from_one"
    t.check_constraint "fingerprint IS NULL OR fingerprint::text ~ '^[0-9]+:[0-9a-f]{16}:[0-9a-f]{96}$'::text", name: "shop_pictures_fingerprint_is_one"
    t.check_constraint "read_at IS NULL AND fingerprint IS NULL AND failure IS NULL OR read_at IS NOT NULL AND (fingerprint IS NULL) = (failure IS NOT NULL)", name: "shop_pictures_read_or_failed"
    t.check_constraint "shopify_product_id::text ~ '^gid://shopify/Product/[0-9]+$'::text", name: "shop_pictures_product_is_a_product"
  end

  create_table "shop_product_sightings", force: :cascade do |t|
    t.string "shopify_product_id", null: false
    t.datetime "first_read_at", null: false
    t.index ["shopify_product_id"], name: "index_shop_product_sightings_on_shopify_product_id", unique: true
    t.check_constraint "shopify_product_id::text ~ '^gid://shopify/Product/[0-9]+$'::text", name: "shop_product_sightings_product_is_a_product"
  end

  create_table "shop_products", force: :cascade do |t|
    t.bigint "prepared_product_id", null: false
    t.string "shopify_product_id", null: false
    t.string "origin", null: false
    t.string "basis"
    t.string "title"
    t.string "linked_by", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "warehouse_location"
    t.datetime "warehouse_location_read_at"
    t.datetime "warehouse_location_released_at"
    t.datetime "warehouse_location_tried_at"
    t.integer "warehouse_location_tries", default: 0, null: false
    t.string "prices_seen"
    t.datetime "prices_looked_at"
    t.string "prices_looked_for"
    t.index ["prepared_product_id"], name: "index_shop_products_on_prepared_product_id", unique: true
    t.index ["shopify_product_id"], name: "index_shop_products_on_shopify_product_id", unique: true
    t.check_constraint "(prices_looked_at IS NULL) = (prices_looked_for IS NULL)", name: "shop_products_prices_looked_for_something"
    t.check_constraint "origin::text = ANY (ARRAY['existing'::character varying, 'created'::character varying]::text[])", name: "shop_products_origin_known"
    t.check_constraint "shopify_product_id::text ~ '^gid://shopify/Product/[0-9]+$'::text", name: "shop_products_id_is_a_product"
    t.check_constraint "warehouse_location IS NULL OR warehouse_location_read_at IS NOT NULL", name: "shop_products_warehouse_location_was_read"
    t.check_constraint "warehouse_location_tries >= 0 AND (warehouse_location_tries = 0) = (warehouse_location_tried_at IS NULL)", name: "shop_products_warehouse_location_tries_have_a_time"
  end

  create_table "shop_push_requests", force: :cascade do |t|
    t.bigint "prepared_product_id", null: false
    t.boolean "dry_run", null: false
    t.string "requested_by", null: false
    t.bigint "confirms_id"
    t.string "shop_domain"
    t.datetime "started_at"
    t.datetime "finished_at"
    t.bigint "shop_push_id"
    t.datetime "created_at", null: false
    t.boolean "activate", default: false, null: false
    t.boolean "maintain", default: false, null: false
    t.boolean "combined", default: false, null: false
    t.string "plan_digest"
    t.boolean "automatic", default: false, null: false
    t.index ["confirms_id"], name: "index_shop_push_requests_on_confirms_id", unique: true
    t.index ["prepared_product_id"], name: "index_shop_push_requests_on_prepared_product_id"
    t.check_constraint "NOT (maintain AND activate)", name: "shop_push_requests_one_kind_of_run"
    t.check_constraint "NOT activate OR dry_run", name: "shop_push_requests_a_write_takes_its_kind_from_the_preview"
    t.check_constraint "NOT automatic OR dry_run", name: "shop_push_requests_only_a_dry_run_is_automatic"
    t.check_constraint "NOT combined OR NOT dry_run", name: "shop_push_requests_push_and_activate_is_a_write"
    t.check_constraint "NOT maintain OR dry_run", name: "shop_push_requests_maintenance_takes_its_kind_from_preview"
    t.check_constraint "combined = (plan_digest IS NOT NULL)", name: "shop_push_requests_push_and_activate_names_its_plan"
    t.check_constraint "dry_run = (confirms_id IS NULL)", name: "shop_push_requests_a_write_confirms_a_preview"
    t.check_constraint "dry_run OR shop_domain IS NOT NULL", name: "shop_push_requests_a_write_names_the_shop"
    t.check_constraint "finished_at IS NULL OR started_at IS NOT NULL", name: "shop_push_requests_finished_after_started"
  end

  create_table "shop_pushes", force: :cascade do |t|
    t.bigint "prepared_product_id", null: false
    t.string "action"
    t.boolean "dry_run", default: true, null: false
    t.string "status", null: false
    t.string "started_by", null: false
    t.string "shopify_product_id"
    t.jsonb "steps", default: [], null: false
    t.jsonb "problems", default: [], null: false
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "matches"
    t.string "plan_digest"
    t.string "product_status"
    t.uuid "run_id"
    t.index ["prepared_product_id", "id"], name: "index_shop_pushes_on_prepared_product_id_and_id"
    t.index ["run_id"], name: "index_shop_pushes_on_run_id", unique: true
    t.check_constraint "NOT dry_run OR (status::text = ANY (ARRAY['blocked'::character varying, 'planned'::character varying]::text[]))", name: "shop_pushes_dry_run_writes_nothing"
    t.check_constraint "status::text = ANY (ARRAY['blocked'::character varying, 'planned'::character varying, 'done'::character varying, 'incomplete'::character varying, 'failed'::character varying]::text[])", name: "shop_pushes_status_known"
  end

  create_table "shop_quantities", force: :cascade do |t|
    t.bigint "shop_variant_id", null: false
    t.integer "available", null: false
    t.integer "sold", null: false
    t.datetime "held_since", null: false
    t.boolean "lowest_only", default: false, null: false
    t.datetime "created_at", null: false
    t.index ["shop_variant_id", "held_since"], name: "index_shop_quantities_on_shop_variant_id_and_held_since"
  end

  create_table "shop_references", force: :cascade do |t|
    t.string "kind", null: false
    t.string "reference_type"
    t.string "shop_id", null: false
    t.string "handle"
    t.string "name", null: false
    t.string "name_key", null: false
    t.jsonb "data", default: {}, null: false
    t.datetime "read_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["kind", "reference_type", "name_key"], name: "index_shop_references_on_kind_and_reference_type_and_name_key"
    t.index ["shop_id"], name: "index_shop_references_on_shop_id", unique: true
    t.check_constraint "kind::text = ANY (ARRAY['location'::character varying::text, 'publication'::character varying::text, 'locale'::character varying::text, 'metafield_definition'::character varying::text, 'entry'::character varying::text, 'selling_plan_group'::character varying::text, 'taxonomy_category'::character varying::text])", name: "shop_references_kind_known"
  end

  create_table "shop_variants", force: :cascade do |t|
    t.bigint "prepared_variant_id", null: false
    t.bigint "shop_product_id", null: false
    t.string "shopify_variant_id", null: false
    t.string "inventory_item_id", null: false
    t.string "basis", null: false
    t.string "sku"
    t.string "location_id"
    t.datetime "managed_since"
    t.string "managed_by"
    t.date "purchases_count_from"
    t.integer "shop_available"
    t.datetime "shop_available_at"
    t.datetime "shop_read_at"
    t.string "shop_read_via"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "giving_back_since"
    t.string "giving_back_by"
    t.jsonb "stock_sent"
    t.datetime "stock_sent_at"
    t.index ["inventory_item_id"], name: "index_shop_variants_on_inventory_item_id", unique: true
    t.index ["prepared_variant_id"], name: "index_shop_variants_on_prepared_variant_id", unique: true
    t.index ["shop_product_id"], name: "index_shop_variants_on_shop_product_id"
    t.index ["shopify_variant_id"], name: "index_shop_variants_on_shopify_variant_id", unique: true
    t.check_constraint "(giving_back_since IS NULL) = (giving_back_by IS NULL) AND (giving_back_since IS NULL OR managed_since IS NOT NULL)", name: "shop_variants_given_back_while_managed"
    t.check_constraint "(stock_sent IS NULL) = (stock_sent_at IS NULL)", name: "shop_variants_stock_sent_has_a_time"
    t.check_constraint "(shop_read_at IS NULL) = (shop_read_via IS NULL)", name: "shop_variants_reading_has_its_source"
    t.check_constraint "basis::text = ANY (ARRAY['created'::character varying, 'paired'::character varying]::text[])", name: "shop_variants_basis_known"
    t.check_constraint "inventory_item_id::text ~ '^gid://shopify/InventoryItem/[0-9]+$'::text", name: "shop_variants_item_is_an_inventory_item"
    t.check_constraint "location_id IS NULL OR location_id::text ~ '^gid://shopify/Location/[0-9]+$'::text", name: "shop_variants_location_is_a_location"
    t.check_constraint "managed_since IS NULL AND managed_by IS NULL AND purchases_count_from IS NULL OR managed_since IS NOT NULL AND managed_by IS NOT NULL AND purchases_count_from IS NOT NULL AND location_id IS NOT NULL", name: "shop_variants_managed_with_its_basis"
    t.check_constraint "shop_read_via IS NULL OR (shop_read_via::text = ANY (ARRAY['reading'::character varying, 'webhook'::character varying, 'push'::character varying]::text[]))", name: "shop_variants_read_via_known"
    t.check_constraint "shopify_variant_id::text ~ '^gid://shopify/ProductVariant/[0-9]+$'::text", name: "shop_variants_id_is_a_variant"
  end

  create_table "solid_queue_batch_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.bigint "batch_id", null: false
    t.datetime "created_at", null: false
    t.index ["batch_id"], name: "index_solid_queue_batch_executions_on_batch_id"
    t.index ["job_id"], name: "index_solid_queue_batch_executions_on_job_id", unique: true
  end

  create_table "solid_queue_batches", force: :cascade do |t|
    t.string "active_job_batch_id"
    t.string "description"
    t.text "on_finish"
    t.text "on_success"
    t.text "on_failure"
    t.text "metadata"
    t.integer "total_jobs", default: 0, null: false
    t.integer "completed_jobs", default: 0, null: false
    t.integer "failed_jobs", default: 0, null: false
    t.datetime "enqueued_at"
    t.datetime "finished_at"
    t.datetime "failed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["active_job_batch_id"], name: "index_solid_queue_batches_on_active_job_batch_id", unique: true
    t.index ["finished_at"], name: "index_solid_queue_batches_on_finished_at"
  end

  create_table "solid_queue_blocked_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.string "queue_name", null: false
    t.integer "priority", default: 0, null: false
    t.string "concurrency_key", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.index ["concurrency_key", "priority", "job_id"], name: "index_solid_queue_blocked_executions_for_release"
    t.index ["expires_at", "concurrency_key"], name: "index_solid_queue_blocked_executions_for_maintenance"
    t.index ["job_id"], name: "index_solid_queue_blocked_executions_on_job_id", unique: true
  end

  create_table "solid_queue_claimed_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.bigint "process_id"
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_claimed_executions_on_job_id", unique: true
    t.index ["process_id", "job_id"], name: "index_solid_queue_claimed_executions_on_process_id_and_job_id"
  end

  create_table "solid_queue_failed_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.text "error"
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_failed_executions_on_job_id", unique: true
  end

  create_table "solid_queue_jobs", force: :cascade do |t|
    t.string "queue_name", null: false
    t.string "class_name", null: false
    t.text "arguments"
    t.integer "priority", default: 0, null: false
    t.string "active_job_id"
    t.datetime "scheduled_at"
    t.datetime "finished_at"
    t.string "concurrency_key"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "batch_id"
    t.index ["active_job_id"], name: "index_solid_queue_jobs_on_active_job_id"
    t.index ["batch_id"], name: "index_solid_queue_jobs_on_batch_id"
    t.index ["class_name"], name: "index_solid_queue_jobs_on_class_name"
    t.index ["finished_at"], name: "index_solid_queue_jobs_on_finished_at"
    t.index ["queue_name", "finished_at"], name: "index_solid_queue_jobs_for_filtering"
    t.index ["scheduled_at", "finished_at"], name: "index_solid_queue_jobs_for_alerting"
  end

  create_table "solid_queue_pauses", force: :cascade do |t|
    t.string "queue_name", null: false
    t.datetime "created_at", null: false
    t.index ["queue_name"], name: "index_solid_queue_pauses_on_queue_name", unique: true
  end

  create_table "solid_queue_processes", force: :cascade do |t|
    t.string "kind", null: false
    t.datetime "last_heartbeat_at", null: false
    t.bigint "supervisor_id"
    t.integer "pid", null: false
    t.string "hostname"
    t.text "metadata"
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.index ["last_heartbeat_at"], name: "index_solid_queue_processes_on_last_heartbeat_at"
    t.index ["name", "supervisor_id"], name: "index_solid_queue_processes_on_name_and_supervisor_id", unique: true
    t.index ["supervisor_id"], name: "index_solid_queue_processes_on_supervisor_id"
  end

  create_table "solid_queue_ready_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.string "queue_name", null: false
    t.integer "priority", default: 0, null: false
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_ready_executions_on_job_id", unique: true
    t.index ["priority", "job_id"], name: "index_solid_queue_poll_all"
    t.index ["queue_name", "priority", "job_id"], name: "index_solid_queue_poll_by_queue"
  end

  create_table "solid_queue_recurring_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.string "task_key", null: false
    t.datetime "run_at", null: false
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_recurring_executions_on_job_id", unique: true
    t.index ["task_key", "run_at"], name: "index_solid_queue_recurring_executions_on_task_key_and_run_at", unique: true
  end

  create_table "solid_queue_recurring_tasks", force: :cascade do |t|
    t.string "key", null: false
    t.string "schedule", null: false
    t.string "command", limit: 2048
    t.string "class_name"
    t.text "arguments"
    t.string "queue_name"
    t.integer "priority", default: 0
    t.boolean "static", default: true, null: false
    t.text "description"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_solid_queue_recurring_tasks_on_key", unique: true
    t.index ["static"], name: "index_solid_queue_recurring_tasks_on_static"
  end

  create_table "solid_queue_scheduled_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.string "queue_name", null: false
    t.integer "priority", default: 0, null: false
    t.datetime "scheduled_at", null: false
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_scheduled_executions_on_job_id", unique: true
    t.index ["scheduled_at", "priority", "job_id"], name: "index_solid_queue_dispatch_all"
  end

  create_table "solid_queue_semaphores", force: :cascade do |t|
    t.string "key", null: false
    t.integer "value", default: 1, null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["expires_at"], name: "index_solid_queue_semaphores_on_expires_at"
    t.index ["key", "value"], name: "index_solid_queue_semaphores_on_key_and_value"
    t.index ["key"], name: "index_solid_queue_semaphores_on_key", unique: true
  end

  create_table "stock_entries", force: :cascade do |t|
    t.bigint "shop_variant_id", null: false
    t.string "reason", null: false
    t.integer "quantity_before"
    t.integer "quantity_after", null: false
    t.integer "change", null: false
    t.string "location_id", null: false
    t.uuid "run_id"
    t.string "recorded_by", null: false
    t.jsonb "details", default: {}, null: false
    t.datetime "created_at", null: false
    t.index ["run_id"], name: "index_stock_entries_on_run_id"
    t.index ["shop_variant_id", "id"], name: "index_stock_entries_on_shop_variant_id_and_id"
    t.check_constraint "(quantity_before IS NULL) = (reason::text = 'take_over'::text)", name: "stock_entries_only_a_take_over_writes_nothing"
    t.check_constraint "change = (quantity_after - COALESCE(quantity_before, 0))", name: "stock_entries_change_adds_up"
    t.check_constraint "location_id::text ~ '^gid://shopify/Location/[0-9]+$'::text", name: "stock_entries_location_is_a_location"
    t.check_constraint "reason::text = ANY (ARRAY['starting_stock'::character varying, 'refill'::character varying, 'cut_back'::character varying, 'sold_out'::character varying, 'listing_closed'::character varying, 'own_goods'::character varying, 'take_over'::character varying, 'put_back'::character varying]::text[])", name: "stock_entries_reason_known"
  end

  create_table "stock_take_ins", force: :cascade do |t|
    t.string "shopify_product_id", null: false
    t.bigint "supplier_id", null: false
    t.string "card_external_id", null: false
    t.string "product_title", null: false
    t.string "state", null: false
    t.string "problem"
    t.integer "units", default: 0, null: false
    t.integer "failures", default: 0, null: false
    t.jsonb "pairs", default: {}, null: false
    t.jsonb "shown", default: {}, null: false
    t.string "requested_by", null: false
    t.datetime "requested_at", null: false
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["shopify_product_id"], name: "index_stock_take_ins_on_shopify_product_id", unique: true
    t.index ["state", "units"], name: "index_stock_take_ins_on_state_and_units"
    t.check_constraint "(finished_at IS NULL) = (state::text = ANY (ARRAY['asked'::character varying, 'confirmed'::character varying]::text[]))", name: "stock_take_ins_finished_when_done"
    t.check_constraint "(state::text = 'refused'::text) = (problem IS NOT NULL)", name: "stock_take_ins_refused_says_why"
    t.check_constraint "jsonb_typeof(pairs) = 'object'::text AND jsonb_typeof(shown) = 'object'::text", name: "stock_take_ins_record_shapes"
    t.check_constraint "shopify_product_id::text ~ '^gid://shopify/Product/[0-9]+$'::text", name: "stock_take_ins_product_is_a_product"
    t.check_constraint "state::text <> 'confirmed'::text OR pairs <> '{}'::jsonb", name: "stock_take_ins_confirmed_has_pairs"
    t.check_constraint "state::text = ANY (ARRAY['asked'::character varying, 'read'::character varying, 'confirmed'::character varying, 'taken_in'::character varying, 'refused'::character varying]::text[])", name: "stock_take_ins_state_known"
  end

  create_table "stock_webhook_events", force: :cascade do |t|
    t.string "webhook_id", null: false
    t.string "inventory_item_id", null: false
    t.string "location_id", null: false
    t.integer "available", null: false
    t.datetime "shop_updated_at", null: false
    t.datetime "triggered_at"
    t.datetime "received_at", null: false
    t.datetime "applied_at"
    t.string "outcome"
    t.index ["inventory_item_id"], name: "index_stock_webhook_events_on_inventory_item_id"
    t.index ["webhook_id"], name: "index_stock_webhook_events_on_webhook_id", unique: true
    t.check_constraint "(applied_at IS NULL) = (outcome IS NULL)", name: "stock_webhook_events_applied_with_an_outcome"
    t.check_constraint "char_length(webhook_id::text) >= 1 AND char_length(webhook_id::text) <= 100", name: "stock_webhook_events_webhook_id_length"
    t.check_constraint "inventory_item_id::text ~ '^gid://shopify/InventoryItem/[0-9]+$'::text", name: "stock_webhook_events_item_is_an_inventory_item"
    t.check_constraint "location_id::text ~ '^gid://shopify/Location/[0-9]+$'::text", name: "stock_webhook_events_location_is_a_location"
    t.check_constraint "outcome IS NULL OR (outcome::text = ANY (ARRAY['recorded'::character varying, 'older'::character varying, 'unknown_item'::character varying, 'other_location'::character varying]::text[]))", name: "stock_webhook_events_outcome_known"
  end

  create_table "storemate_counts", force: :cascade do |t|
    t.bigint "shop_variant_id", null: false
    t.integer "free", null: false
    t.integer "units", null: false
    t.integer "sold_since", null: false
    t.integer "own", null: false
    t.string "doubts", default: [], null: false, array: true
    t.integer "before"
    t.integer "most"
    t.datetime "as_of", null: false
    t.datetime "counted_at", null: false
    t.datetime "created_at", null: false
    t.index ["shop_variant_id", "id"], name: "index_storemate_counts_on_shop_variant_id_and_id"
    t.check_constraint "doubts = '{}'::character varying[] AND units = free AND before IS NULL AND most IS NULL OR doubts <> '{}'::character varying[] AND before IS NOT NULL AND most IS NOT NULL AND own = LEAST(before, most)", name: "storemate_counts_in_doubt_the_smaller"
    t.check_constraint "sold_since >= 0 AND own = (units - sold_since)", name: "storemate_counts_adds_up"
  end

  create_table "storemate_purchases", force: :cascade do |t|
    t.bigint "storemate_upload_id", null: false
    t.integer "line", null: false
    t.bigint "storemate_purchase_id", null: false
    t.bigint "storemate_product_id", null: false
    t.bigint "storemate_variant_id"
    t.string "shopify_product_id"
    t.string "shopify_variant_id"
    t.string "sku"
    t.string "title", limit: 200
    t.string "variant_title", limit: 100
    t.boolean "deactivated", default: false, null: false
    t.date "purchased_on", null: false
    t.string "order_reference", limit: 100
    t.integer "amount", null: false
    t.integer "units_count", null: false
    t.jsonb "units", default: [], null: false
    t.boolean "paid"
    t.index ["storemate_upload_id", "shopify_variant_id"], name: "index_storemate_purchases_on_upload_and_shop_variant"
    t.index ["storemate_upload_id", "storemate_purchase_id"], name: "index_storemate_purchases_once_per_upload", unique: true
    t.check_constraint "amount >= 0 AND units_count >= 0", name: "storemate_purchases_counts_not_negative"
    t.check_constraint "shopify_product_id IS NULL OR shopify_product_id::text ~ '^gid://shopify/Product/[0-9]+$'::text", name: "storemate_purchases_product_is_a_product"
    t.check_constraint "shopify_variant_id IS NULL OR shopify_variant_id::text ~ '^gid://shopify/ProductVariant/[0-9]+$'::text", name: "storemate_purchases_variant_is_a_variant"
  end

  create_table "storemate_uploads", force: :cascade do |t|
    t.string "uploaded_by", null: false
    t.string "state", default: "read", null: false
    t.integer "purchases_count", default: 0, null: false
    t.integer "unreadable_count", default: 0, null: false
    t.jsonb "unreadable", default: [], null: false
    t.boolean "sales_given", default: false, null: false
    t.jsonb "unlinked_sales", default: {}, null: false
    t.datetime "sales_exported_at"
    t.date "newest_purchase_on"
    t.string "confirmed_by"
    t.datetime "confirmed_at"
    t.jsonb "summary", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "source", default: "upload", null: false
    t.datetime "generated_at"
    t.datetime "sales_known_until"
    t.integer "failed_sales_count"
    t.datetime "last_read_at"
    t.string "digest"
    t.string "refusal"
    t.jsonb "unlinked_sales_titles", default: [], null: false
    t.index ["state"], name: "index_storemate_uploads_one_preview_one_in_use", unique: true, where: "((state)::text = ANY ((ARRAY['read'::character varying, 'in_use'::character varying])::text[]))"
    t.index ["state"], name: "index_storemate_uploads_one_reading_kept", unique: true, where: "((state)::text = 'kept'::text)"
    t.index ["state"], name: "index_storemate_uploads_one_reading_waits", unique: true, where: "((state)::text = 'waiting'::text)"
    t.check_constraint "(confirmed_at IS NULL) = (confirmed_by IS NULL)", name: "storemate_uploads_confirmed_says_who"
    t.check_constraint "(state::text <> ALL (ARRAY['kept'::character varying, 'waiting'::character varying, 'passed'::character varying, 'left'::character varying]::text[])) OR generated_at IS NOT NULL AND failed_sales_count IS NOT NULL AND failed_sales_count >= 0 AND digest IS NOT NULL", name: "storemate_uploads_reading_has_its_answer"
    t.check_constraint "(state::text = 'refused'::text) = (refusal IS NOT NULL)", name: "storemate_uploads_refused_says_why"
    t.check_constraint "source::text <> 'api'::text OR last_read_at IS NOT NULL", name: "storemate_uploads_reading_has_its_time"
    t.check_constraint "source::text = 'api'::text OR (state::text = ANY (ARRAY['in_use'::character varying, 'replaced'::character varying]::text[])) = (confirmed_at IS NOT NULL)", name: "storemate_uploads_in_use_was_confirmed"
    t.check_constraint "source::text = 'upload'::text AND (state::text = ANY (ARRAY['read'::character varying, 'in_use'::character varying, 'replaced'::character varying, 'discarded'::character varying]::text[])) OR source::text = 'api'::text AND (state::text = ANY (ARRAY['kept'::character varying, 'waiting'::character varying, 'passed'::character varying, 'left'::character varying, 'refused'::character varying]::text[]))", name: "storemate_uploads_state_known"
    t.check_constraint "state::text <> 'left'::text OR confirmed_at IS NOT NULL", name: "storemate_uploads_left_says_who"
  end

  create_table "storemate_warehouses", force: :cascade do |t|
    t.string "name", limit: 100, null: false
    t.boolean "counts", null: false
    t.string "decided_by", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "warehouse_id"
    t.boolean "taken_over", default: false, null: false
    t.index ["name"], name: "index_storemate_warehouses_on_name", unique: true, where: "(warehouse_id IS NULL)"
    t.index ["warehouse_id"], name: "index_storemate_warehouses_on_warehouse_id", unique: true
    t.check_constraint "NOT taken_over OR warehouse_id IS NOT NULL", name: "storemate_warehouses_taken_over_for_a_number"
  end

  create_table "successor_candidates", force: :cascade do |t|
    t.bigint "prepared_product_id", null: false
    t.bigint "successor_id", null: false
    t.bigint "product_id"
    t.bigint "former_product_id"
    t.string "status", default: "open", null: false
    t.jsonb "basis", default: {}, null: false
    t.jsonb "evidence", default: {}, null: false
    t.jsonb "answer"
    t.jsonb "reasons", default: [], null: false
    t.string "decided_by"
    t.datetime "decided_at"
    t.string "carried_by"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "lapse_reason"
    t.datetime "lapsed_at"
    t.index ["former_product_id"], name: "index_successor_candidates_on_former_product_id"
    t.index ["prepared_product_id", "successor_id"], name: "index_successor_candidates_on_pair", unique: true
    t.index ["product_id"], name: "index_successor_candidates_on_product_id"
    t.index ["successor_id"], name: "index_successor_candidates_on_successor_id"
    t.index ["successor_id"], name: "index_successor_candidates_one_join", unique: true, where: "((status)::text = 'joined'::text)"
    t.check_constraint "(carried_by IS NOT NULL) = (status::text = 'joined'::text)", name: "successor_candidates_join_carried"
    t.check_constraint "(decided_by IS NULL) = (decided_at IS NULL) AND (decided_by IS NOT NULL) = (status::text = ANY (ARRAY['joined'::character varying, 'refused'::character varying]::text[]))", name: "successor_candidates_decided_once"
    t.check_constraint "(lapse_reason IS NULL) = (lapsed_at IS NULL)", name: "successor_candidates_lapse_recorded"
    t.check_constraint "carried_by IS NULL OR (carried_by::text = ANY (ARRAY['same_title'::character varying, 'identical_photos'::character varying, 'similar_photos'::character varying, 'model'::character varying, 'person'::character varying]::text[]))", name: "successor_candidates_carried_by_known"
    t.check_constraint "jsonb_typeof(basis) = 'object'::text AND jsonb_typeof(evidence) = 'object'::text AND jsonb_typeof(reasons) = 'array'::text AND (answer IS NULL OR jsonb_typeof(answer) = 'object'::text)", name: "successor_candidates_record_shapes"
    t.check_constraint "lapse_reason IS NULL OR (lapse_reason::text = ANY (ARRAY['listing_paused'::character varying, 'listing_excluded'::character varying, 'product_paused'::character varying, 'product_excluded'::character varying, 'listing_in_shop'::character varying, 'product_unlinked'::character varying, 'product_listing_changed'::character varying, 'another_joined'::character varying, 'listing_gone'::character varying, 'listing_ruled_out'::character varying, 'no_longer_candidate'::character varying]::text[]))", name: "successor_candidates_lapse_reason_known"
    t.check_constraint "lapse_reason IS NULL OR status::text = 'lapsed'::text", name: "successor_candidates_lapse_of_lapsed"
    t.check_constraint "prepared_product_id <> successor_id", name: "successor_candidates_two_products"
    t.check_constraint "status::text = ANY (ARRAY['open'::character varying, 'joined'::character varying, 'refused'::character varying, 'lapsed'::character varying]::text[])", name: "successor_candidates_status_known"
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
    t.datetime "not_found_held_at"
    t.integer "not_found_held_open"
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

  create_table "vendor_decisions", force: :cascade do |t|
    t.string "vendor", null: false
    t.boolean "not_suppliers", null: false
    t.string "decided_by", null: false
    t.datetime "created_at", null: false
    t.string "word"
    t.string "known_as"
    t.jsonb "products", default: [], null: false
    t.index ["vendor", "id"], name: "index_vendor_decisions_on_vendor_and_id"
    t.check_constraint "(NOT word::text IS DISTINCT FROM 'known_as'::text) = (known_as IS NOT NULL)", name: "vendor_decisions_known_as_names_a_studio"
    t.check_constraint "jsonb_typeof(products) = 'array'::text AND (NOT word::text IS DISTINCT FROM 'nothing_listed'::text) = (products <> '[]'::jsonb)", name: "vendor_decisions_nothing_listed_names_its_products"
    t.check_constraint "word IS NULL OR (word::text = 'not_suppliers'::text) = not_suppliers", name: "vendor_decisions_word_agrees"
    t.check_constraint "word::text = ANY (ARRAY['not_suppliers'::character varying, 'nothing_listed'::character varying, 'known_as'::character varying, 'taken_back'::character varying]::text[])", name: "vendor_decisions_word_known"
  end

  add_foreign_key "admin_sessions", "admin_users", on_delete: :cascade
  add_foreign_key "ai_requests", "ai_model_prices", on_delete: :nullify
  add_foreign_key "ai_requests", "products", on_delete: :nullify
  add_foreign_key "ai_results", "ai_requests", on_delete: :nullify
  add_foreign_key "card_pictures", "suppliers"
  add_foreign_key "catalog_cards", "catalog_walks", column: "first_seen_walk_id"
  add_foreign_key "catalog_cards", "catalog_walks", column: "last_complete_walk_id"
  add_foreign_key "catalog_cards", "catalog_walks", column: "last_seen_walk_id"
  add_foreign_key "catalog_cards", "suppliers"
  add_foreign_key "catalog_walks", "suppliers"
  add_foreign_key "description_instructions", "description_instructions", column: "reused_from_id"
  add_foreign_key "discounts", "shop_variants", on_delete: :restrict
  add_foreign_key "draft_waits", "import_runs", on_delete: :restrict
  add_foreign_key "draft_waits", "prepared_products", on_delete: :cascade
  add_foreign_key "franchise_aliases", "franchises", on_delete: :cascade
  add_foreign_key "franchise_characters", "franchises", on_delete: :cascade
  add_foreign_key "franchise_pushes", "franchises", on_delete: :nullify
  add_foreign_key "image_reviews", "ai_requests", on_delete: :nullify
  add_foreign_key "import_decisions", "prepared_products", on_delete: :cascade
  add_foreign_key "import_steps", "prepared_products", on_delete: :cascade
  add_foreign_key "inventory_file_rows", "inventory_files"
  add_foreign_key "inventory_files", "inventory_files", column: "reverse_of_id"
  add_foreign_key "inventory_files", "inventory_headers"
  add_foreign_key "inventory_files", "shop_inventory_readings"
  add_foreign_key "inventory_files", "shop_inventory_readings", column: "checked_reading_id"
  add_foreign_key "inventory_files", "storemate_uploads"
  add_foreign_key "model_comparisons", "model_comparison_runs"
  add_foreign_key "model_comparisons", "suppliers"
  add_foreign_key "oauth_access_grants", "admin_users", column: "resource_owner_id", on_delete: :cascade
  add_foreign_key "oauth_access_grants", "oauth_applications", column: "application_id", on_delete: :cascade
  add_foreign_key "oauth_access_tokens", "admin_users", column: "resource_owner_id", on_delete: :cascade
  add_foreign_key "oauth_access_tokens", "oauth_applications", column: "application_id", on_delete: :cascade
  add_foreign_key "older_product_decisions", "suppliers"
  add_foreign_key "other_statues", "prepared_products", on_delete: :cascade
  add_foreign_key "prepared_images", "image_reviews", on_delete: :nullify
  add_foreign_key "prepared_images", "prepared_products", on_delete: :cascade
  add_foreign_key "prepared_images", "product_images", on_delete: :cascade
  add_foreign_key "prepared_product_sources", "prepared_products", on_delete: :cascade
  add_foreign_key "prepared_product_sources", "products", on_delete: :cascade
  add_foreign_key "prepared_products", "franchises", on_delete: :nullify
  add_foreign_key "prepared_variant_sources", "prepared_variants", on_delete: :cascade
  add_foreign_key "prepared_variant_sources", "product_variants", on_delete: :cascade
  add_foreign_key "prepared_variants", "prepared_products", on_delete: :cascade
  add_foreign_key "prepared_version_lines", "prepared_products", on_delete: :cascade
  add_foreign_key "product_changes", "products", on_delete: :cascade
  add_foreign_key "product_changes", "sync_runs", on_delete: :nullify
  add_foreign_key "product_images", "products", on_delete: :cascade
  add_foreign_key "product_snapshots", "products", on_delete: :cascade
  add_foreign_key "product_variant_images", "product_images", on_delete: :cascade
  add_foreign_key "product_variant_images", "product_variants", on_delete: :cascade
  add_foreign_key "product_variants", "products", on_delete: :cascade
  add_foreign_key "products", "suppliers"
  add_foreign_key "purchases", "shop_variants", on_delete: :restrict
  add_foreign_key "reauth_failures", "admin_users", on_delete: :cascade
  add_foreign_key "scheduled_activations", "import_runs", on_delete: :restrict
  add_foreign_key "scheduled_activations", "prepared_products", on_delete: :restrict
  add_foreign_key "scheduled_activations", "shop_pushes", column: "preview_id", on_delete: :restrict
  add_foreign_key "scheduled_activations", "shop_pushes", on_delete: :nullify
  add_foreign_key "scheduled_drafts", "import_runs", on_delete: :restrict
  add_foreign_key "scheduled_drafts", "prepared_products", on_delete: :restrict
  add_foreign_key "scheduled_drafts", "shop_pushes", column: "preview_id", on_delete: :restrict
  add_foreign_key "scheduled_drafts", "shop_pushes", on_delete: :nullify
  add_foreign_key "scheduled_maintenances", "import_runs", on_delete: :restrict
  add_foreign_key "scheduled_maintenances", "prepared_products", on_delete: :restrict
  add_foreign_key "scheduled_maintenances", "shop_pushes", column: "preview_id", on_delete: :restrict
  add_foreign_key "scheduled_maintenances", "shop_pushes", on_delete: :nullify
  add_foreign_key "shop_inventory_items", "shop_inventory_readings", on_delete: :cascade
  add_foreign_key "shop_products", "prepared_products", on_delete: :restrict
  add_foreign_key "shop_push_requests", "prepared_products", on_delete: :cascade
  add_foreign_key "shop_push_requests", "shop_pushes", column: "confirms_id", on_delete: :cascade
  add_foreign_key "shop_push_requests", "shop_pushes", on_delete: :nullify
  add_foreign_key "shop_pushes", "prepared_products", on_delete: :cascade
  add_foreign_key "shop_quantities", "shop_variants", on_delete: :cascade
  add_foreign_key "shop_variants", "prepared_variants", on_delete: :restrict
  add_foreign_key "shop_variants", "shop_products", on_delete: :restrict
  add_foreign_key "solid_queue_batch_executions", "solid_queue_batches", column: "batch_id", on_delete: :cascade
  add_foreign_key "solid_queue_batch_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_blocked_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_claimed_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_failed_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_ready_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_recurring_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_scheduled_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "stock_entries", "shop_variants", on_delete: :restrict
  add_foreign_key "stock_take_ins", "suppliers"
  add_foreign_key "storemate_counts", "shop_variants", on_delete: :cascade
  add_foreign_key "storemate_purchases", "storemate_uploads", on_delete: :cascade
  add_foreign_key "successor_candidates", "prepared_products", column: "successor_id", on_delete: :cascade
  add_foreign_key "successor_candidates", "prepared_products", on_delete: :cascade
  add_foreign_key "successor_candidates", "products", column: "former_product_id", on_delete: :nullify
  add_foreign_key "successor_candidates", "products", on_delete: :nullify
  add_foreign_key "sync_runs", "suppliers"
end
