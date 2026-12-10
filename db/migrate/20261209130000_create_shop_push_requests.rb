# What a person asked for in the admin interface: a dry run of the push (a
# preview), or a write that rests on one. The job that does it claims the row
# once (started_at), so that a job that runs a second time, after a restart of
# the worker for instance, does nothing; the outcome is a row of shop_pushes.
class CreateShopPushRequests < ActiveRecord::Migration[8.1]
  def change
    create_table :shop_push_requests do |t|
      t.references :prepared_product, null: false, foreign_key: { on_delete: :cascade }
      t.boolean :dry_run, null: false
      t.string :requested_by, null: false
      # The preview a write rests on. One write per preview: a second click
      # on the same confirmation is refused by this index.
      t.references :confirms, foreign_key: { to_table: :shop_pushes, on_delete: :cascade }, index: { unique: true }
      # The shop's domain as the person typed it to confirm a write.
      t.string :shop_domain
      t.datetime :started_at
      t.datetime :finished_at
      # What came of it.
      t.references :shop_push, foreign_key: { on_delete: :nullify }, index: false
      t.datetime :created_at, null: false
    end
    add_check_constraint :shop_push_requests, "dry_run = (confirms_id IS NULL)", name: "shop_push_requests_a_write_confirms_a_preview"
    add_check_constraint :shop_push_requests, "dry_run OR shop_domain IS NOT NULL", name: "shop_push_requests_a_write_names_the_shop"
    add_check_constraint :shop_push_requests, "finished_at IS NULL OR started_at IS NOT NULL", name: "shop_push_requests_finished_after_started"
  end
end
