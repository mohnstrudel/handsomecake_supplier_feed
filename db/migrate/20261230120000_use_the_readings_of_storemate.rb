# StoreMate's readings are used in place of the uploaded export where a
# person chose so (#21, the second pull request; docs/SHOPIFY.md, "StoreMate
# over its API").
#
# storemate_uploads: two more states of a reading. waiting: far from the one
# in force, so that a person looks at it first; one at most, with its rows.
# left: a person left it alone. confirmed_by and confirmed_at say of a
# reading who answered and when; a reading nobody was asked about has none.
#
# storemate_warehouses: warehouse_id is StoreMate's number of the warehouse.
# A row with it is a decision for the readings, a row without it one by the
# name alone, for the uploads. taken_over: made from the decision by name,
# and nobody decided for the warehouse itself since.
#
# inventory_files: until when StoreMate knew the shop's sales as the file was
# made. A reading's own times move on while StoreMate says the same.
class UseTheReadingsOfStoremate < ActiveRecord::Migration[8.1]
  KNOWN = {
    before: "(source = 'upload' AND state IN ('read', 'in_use', 'replaced', 'discarded')) OR (source = 'api' AND state IN ('kept', 'passed', 'refused'))",
    after: "(source = 'upload' AND state IN ('read', 'in_use', 'replaced', 'discarded')) OR (source = 'api' AND state IN ('kept', 'waiting', 'passed', 'left', 'refused'))"
  }.freeze
  ANSWER = "(generated_at IS NOT NULL AND failed_sales_count IS NOT NULL AND failed_sales_count >= 0 AND digest IS NOT NULL)".freeze
  CONFIRMED = "(state IN ('in_use', 'replaced')) = (confirmed_at IS NOT NULL)".freeze

  def change
    exchange "storemate_uploads_state_known", KNOWN[:before], KNOWN[:after]
    exchange "storemate_uploads_reading_has_its_answer", "state NOT IN ('kept', 'passed') OR #{ANSWER}", "state NOT IN ('kept', 'waiting', 'passed', 'left') OR #{ANSWER}"
    exchange "storemate_uploads_in_use_was_confirmed", CONFIRMED, "source = 'api' OR (#{CONFIRMED})"
    add_check_constraint :storemate_uploads, "state <> 'left' OR confirmed_at IS NOT NULL", name: "storemate_uploads_left_says_who"
    add_index :storemate_uploads, :state, unique: true, where: "state = 'waiting'", name: "index_storemate_uploads_one_reading_waits"

    change_table :storemate_warehouses, bulk: true do |t|
      t.bigint :warehouse_id
      t.boolean :taken_over, null: false, default: false
    end
    remove_index :storemate_warehouses, :name, unique: true, name: "index_storemate_warehouses_on_name"
    add_index :storemate_warehouses, :name, unique: true, where: "warehouse_id IS NULL", name: "index_storemate_warehouses_on_name"
    add_index :storemate_warehouses, :warehouse_id, unique: true
    add_check_constraint :storemate_warehouses, "NOT taken_over OR warehouse_id IS NOT NULL", name: "storemate_warehouses_taken_over_for_a_number"

    add_column :inventory_files, :units_known_until, :datetime
  end

  private

  def exchange(name, before, after)
    remove_check_constraint :storemate_uploads, before, name: name
    add_check_constraint :storemate_uploads, after, name: name
  end
end
