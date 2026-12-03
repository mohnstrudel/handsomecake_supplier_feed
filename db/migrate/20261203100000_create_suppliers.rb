class CreateSuppliers < ActiveRecord::Migration[8.1]
  def change
    enable_extension "pg_trgm" unless extension_enabled?("pg_trgm")

    create_table :suppliers do |t|
      t.string :name, null: false
      t.string :slug, null: false
      t.string :base_url, null: false
      t.string :adapter, null: false
      t.boolean :active, null: false, default: true
      t.jsonb :configuration, null: false, default: {}
      t.datetime :last_successful_sync_at
      t.jsonb :last_sync_checkpoint
      # robots.txt is cached in PostgreSQL because the dyno filesystem is ephemeral.
      t.text :robots_txt_body
      t.integer :robots_txt_status
      t.datetime :robots_txt_fetched_at
      t.timestamps
    end

    add_index :suppliers, :slug, unique: true
  end
end
