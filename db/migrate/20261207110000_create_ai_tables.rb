# The import layer's model calls: what a call may cost, what each call did
# cost, what it answered, and the content review of each gallery image.
# Nothing here belongs to the supplier data.
class CreateAiTables < ActiveRecord::Migration[8.1]
  def change
    create_table :ai_model_prices do |t|
      t.string :provider, null: false
      t.string :model, null: false
      # Per 1,000,000 tokens.
      t.decimal :input_per_million, precision: 12, scale: 6, null: false
      t.decimal :cached_input_per_million, precision: 12, scale: 6, null: false
      t.decimal :cache_write_per_million, precision: 12, scale: 6, null: false
      t.decimal :output_per_million, precision: 12, scale: 6, null: false
      t.string :currency, null: false, default: "USD"
      t.date :valid_from, null: false
      t.string :source
      t.timestamps

      t.index %i[provider model valid_from], unique: true
    end

    create_table :ai_requests do |t|
      t.string :provider, null: false
      t.string :model, null: false
      t.string :purpose, null: false
      t.string :prompt_version, null: false
      t.string :fingerprint, null: false, limit: 64
      t.references :product, foreign_key: { on_delete: :nullify }
      t.references :ai_model_price, foreign_key: { on_delete: :nullify }
      # Groups the calls of one run (a benchmark, later an import run).
      t.string :run_key
      t.string :status, null: false, default: "reserved"
      t.integer :input_tokens
      t.integer :cached_input_tokens
      t.integer :cache_write_tokens
      t.integer :output_tokens
      t.integer :reasoning_tokens
      t.jsonb :usage, null: false, default: {}
      # What the call was allowed to cost at most, set before it was sent.
      t.decimal :reserved_cost, precision: 14, scale: 8, null: false, default: 0
      t.decimal :estimated_cost, precision: 14, scale: 8
      # usage: from the token counts the provider reported. reservation: the
      # provider reported none, the reserved amount stands in. none: no cost.
      t.string :cost_basis, null: false, default: "none"
      t.string :currency, null: false, default: "USD"
      t.integer :duration_ms
      t.integer :retry_count, null: false, default: 0
      t.string :provider_request_id
      t.jsonb :error
      t.datetime :started_at, null: false
      t.datetime :finished_at
      t.timestamps

      t.index %i[status started_at]
      t.index :started_at
      t.index %i[run_key started_at], where: "run_key IS NOT NULL"
      t.index :fingerprint
      t.check_constraint "status IN ('reserved', 'succeeded', 'refused', 'cached', 'failed')", name: "ai_requests_status_known"
    end

    # One answer per fingerprint: the same question is never paid for twice.
    create_table :ai_results do |t|
      t.string :fingerprint, null: false, limit: 64
      t.string :provider, null: false
      t.string :model, null: false
      t.string :purpose, null: false
      t.string :prompt_version, null: false
      t.jsonb :output
      # Set when the model declined to answer; output is null then.
      t.text :refusal
      t.references :ai_request, foreign_key: { on_delete: :nullify }
      t.timestamps

      t.index :fingerprint, unique: true
    end

    # The content review of one image file, identified by the SHA-256 of its
    # bytes. Keyed by what produced the verdict, so that a new model, prompt
    # or set of rules reviews the image again.
    create_table :image_reviews do |t|
      t.string :sha256, null: false, limit: 64
      t.string :provider, null: false
      t.string :model, null: false
      t.string :prompt_version, null: false
      t.string :rules_version, null: false
      t.string :status, null: false
      t.jsonb :reasons, null: false, default: []
      t.text :note
      t.string :basis, null: false
      # The model that gave the final verdict; differs from model after an
      # escalation to the fallback model.
      t.string :decided_by_model
      t.references :ai_request, foreign_key: { on_delete: :nullify }
      t.timestamps

      t.index %i[sha256 provider model prompt_version rules_version], unique: true, name: "index_image_reviews_on_image_and_reviewer"
      t.check_constraint "status IN ('approved', 'manual_review', 'excluded')", name: "image_reviews_status_known"
    end
  end
end
