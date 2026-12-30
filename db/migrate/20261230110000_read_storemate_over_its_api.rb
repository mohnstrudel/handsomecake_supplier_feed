# StoreMate read over its API (#21, the first pull request; docs/SHOPIFY.md,
# "StoreMate over its API"): a reading is kept beside the uploads and used
# for nothing yet.
#
# storemate_uploads: one row per reading as well (source "api"), in states of
# its own, so that nothing that looks for an upload by its state finds one:
# kept (the last good reading, the only one with rows), passed (an older
# one, its counts alone) and refused (an answer that was not taken, with the
# sentence that says why). generated_at: when StoreMate read its database.
# sales_known_until: the start of its last complete load of the shop's sales,
# as it states it, nil where there was none. failed_sales_count: orders of
# the shop it could not load. last_read_at: when it last answered this.
# digest: of what the answer says, so that the same answer makes no new row.
# unlinked_sales_titles: what names the entries of unlinked_sales.
#
# storemate_purchases: paid, which the export does not say (nil). A purchase
# StoreMate has no unit of has no date in the API, so purchased_on may be
# missing there, and nowhere else.
class ReadStoremateOverItsApi < ActiveRecord::Migration[8.1]
  def change
    change_table :storemate_uploads, bulk: true do |t|
      t.string :source, null: false, default: "upload"
      t.datetime :generated_at
      t.datetime :sales_known_until
      t.integer :failed_sales_count
      t.datetime :last_read_at
      t.string :digest
      t.string :refusal
      t.jsonb :unlinked_sales_titles, null: false, default: []
    end
    remove_check_constraint :storemate_uploads, "state IN ('read', 'in_use', 'replaced', 'discarded')", name: "storemate_uploads_state_known"
    add_check_constraint :storemate_uploads,
                         "(source = 'upload' AND state IN ('read', 'in_use', 'replaced', 'discarded')) OR (source = 'api' AND state IN ('kept', 'passed', 'refused'))",
                         name: "storemate_uploads_state_known"
    add_check_constraint :storemate_uploads, "source <> 'api' OR last_read_at IS NOT NULL", name: "storemate_uploads_reading_has_its_time"
    add_check_constraint :storemate_uploads, "state NOT IN ('kept', 'passed') OR (generated_at IS NOT NULL AND failed_sales_count IS NOT NULL AND failed_sales_count >= 0 AND digest IS NOT NULL)",
                         name: "storemate_uploads_reading_has_its_answer"
    add_check_constraint :storemate_uploads, "(state = 'refused') = (refusal IS NOT NULL)", name: "storemate_uploads_refused_says_why"
    add_index :storemate_uploads, :state, unique: true, where: "state = 'kept'", name: "index_storemate_uploads_one_reading_kept"

    add_column :storemate_purchases, :paid, :boolean
    change_column_null :storemate_purchases, :purchased_on, true
    add_check_constraint :storemate_purchases, "purchased_on IS NOT NULL OR units_count = 0", name: "storemate_purchases_units_have_a_date"
  end
end
