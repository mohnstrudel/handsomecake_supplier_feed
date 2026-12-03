class CreateProductSnapshotsAndThrottles < ActiveRecord::Migration[8.1]
  def change
    # Latest raw supplier response per product (gzip), so the parser can be re-run
    # without contacting the supplier again.
    create_table :product_snapshots do |t|
      t.references :product, null: false, foreign_key: { on_delete: :cascade }, index: { unique: true }
      t.text :url, null: false
      t.integer :http_status
      t.binary :body_gzip, null: false
      t.integer :body_bytesize, null: false, default: 0
      t.string :body_sha256
      t.jsonb :auxiliary, null: false, default: {}
      t.datetime :fetched_at, null: false
      t.timestamps
    end

    # Database-backed per-host request slots: the rate limit holds across dynos and processes.
    create_table :http_throttles do |t|
      t.string :host, null: false
      t.datetime :next_request_at, null: false
      t.timestamps
    end

    add_index :http_throttles, :host, unique: true
  end
end
