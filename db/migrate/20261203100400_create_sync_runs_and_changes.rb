class CreateSyncRunsAndChanges < ActiveRecord::Migration[8.1]
  def change
    create_table :sync_runs do |t|
      t.references :supplier, null: false, foreign_key: true, index: false
      t.string :mode, null: false, default: "incremental"
      t.string :trigger, null: false, default: "cli"
      t.string :status, null: false, default: "running"
      t.datetime :started_at, null: false
      t.datetime :finished_at
      t.boolean :catalog_scan_complete, null: false, default: false
      t.integer :pages_scanned, null: false, default: 0
      t.integer :products_discovered, null: false, default: 0
      t.integer :products_created, null: false, default: 0
      t.integer :products_updated, null: false, default: 0
      t.integer :products_unchanged, null: false, default: 0
      t.integer :products_failed, null: false, default: 0
      t.integer :products_deferred, null: false, default: 0
      t.integer :requests_count, null: false, default: 0
      t.integer :errors_count, null: false, default: 0
      t.bigint :duration_ms
      t.jsonb :options, null: false, default: {}
      t.jsonb :checkpoint_before
      t.jsonb :checkpoint_after
      t.jsonb :error_summary, null: false, default: []
      t.timestamps
    end

    add_index :sync_runs, [ :supplier_id, :started_at ]
    add_index :sync_runs, [ :started_at, :id ], order: { started_at: :desc, id: :desc }
    add_index :sync_runs, :status

    create_table :product_changes do |t|
      t.references :product, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :sync_run, foreign_key: { on_delete: :nullify }
      t.string :change_type, null: false
      t.string :field_name
      t.jsonb :previous_value
      t.jsonb :new_value
      t.datetime :detected_at, null: false
      t.datetime :created_at, null: false
    end

    add_index :product_changes, [ :product_id, :detected_at, :id ], order: { detected_at: :desc, id: :desc },
              name: "index_product_changes_on_product_and_detected_at"
    add_index :product_changes, [ :detected_at, :id ], order: { detected_at: :desc, id: :desc }
    add_index :product_changes, :change_type
  end
end
