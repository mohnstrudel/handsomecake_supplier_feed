# The ledger of the one write the page "Franchises" makes to the shop
# (#115; docs/SHOPIFY.md, "A franchise's entry"): one row per attempt to
# give a franchise a person confirmed its entry, with who asked, which shop
# the button named, the similar entries the page showed, and what came of
# it. A finished row is never changed.
#
# * One open row per franchise: a double click asks once.
# * The franchise is kept by its name: a franchise merged into another is
#   gone from the directory, and its attempts stay.
class CreateFranchisePushes < ActiveRecord::Migration[8.1]
  def change
    create_table :franchise_pushes do |t|
      t.bigint :franchise_id
      t.string :franchise_name, null: false
      t.string :requested_by, null: false
      t.string :shop_domain, null: false
      # The IDs of the shop's similar entries the page named beside the button.
      t.jsonb :shown_ids, null: false, default: []
      t.string :status
      t.text :detail
      t.string :shopify_metaobject_id
      # The similar entries the attempt's own reading found: [{ "id", "name" }].
      t.jsonb :similar_entries, null: false, default: []
      # What was asked and sent, as shop_pushes.steps: name, status, operation, variables, errors.
      t.jsonb :steps, null: false, default: []
      t.datetime :started_at
      t.datetime :finished_at
      t.datetime :created_at, null: false

      t.index :franchise_id, unique: true, where: "finished_at IS NULL", name: "index_franchise_pushes_one_open_per_franchise"
      t.index %i[franchise_id id]
      t.check_constraint "(finished_at IS NULL) = (status IS NULL)", name: "franchise_pushes_status_when_finished"
      t.check_constraint "status IS NULL OR status IN ('created', 'linked', 'similar', 'blocked', 'refused', 'failed', 'unknown')", name: "franchise_pushes_status_known"
      t.check_constraint "status NOT IN ('created', 'linked') OR shopify_metaobject_id IS NOT NULL", name: "franchise_pushes_entry_named"
      t.check_constraint "jsonb_typeof(shown_ids) = 'array' AND jsonb_typeof(similar_entries) = 'array' AND jsonb_typeof(steps) = 'array'", name: "franchise_pushes_record_shapes"
    end
    add_foreign_key :franchise_pushes, :franchises, on_delete: :nullify
  end
end
