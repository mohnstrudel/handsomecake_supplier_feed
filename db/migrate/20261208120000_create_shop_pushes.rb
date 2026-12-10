# What the import did, or would do, to the shop for one prepared product at
# one time: every step with what was sent and what came back. A dry run is a
# row as well, so that what a person saw before a write can be read later.
class CreateShopPushes < ActiveRecord::Migration[8.1]
  def change
    create_table :shop_pushes do |t|
      t.references :prepared_product, null: false, foreign_key: { on_delete: :cascade }
      # create: a new draft. complete: a product the shop has.
      t.string :action
      t.boolean :dry_run, null: false, default: true
      # blocked, planned (a dry run), done, incomplete, failed
      t.string :status, null: false
      t.string :started_by, null: false
      t.string :shopify_product_id
      t.jsonb :steps, null: false, default: []
      t.jsonb :problems, null: false, default: []
      t.datetime :finished_at
      t.timestamps
    end
    add_check_constraint :shop_pushes, "status IN ('blocked', 'planned', 'done', 'incomplete', 'failed')", name: "shop_pushes_status_known"
    # A dry run changed nothing, so it cannot have done or failed to do something.
    add_check_constraint :shop_pushes, "NOT dry_run OR status IN ('blocked', 'planned')", name: "shop_pushes_dry_run_writes_nothing"
  end
end
