# The scheduled run keeps the stock (#30, part 1; docs/IMPORT.md, "The
# stock, by itself"): the attempts of its stock writes, and what a run
# records of them.
#
# * scheduled_maintenances: one row per write the scheduled run set out to
#   make of a product's stock, written and committed before anything is
#   sent and never deleted. Unlike a draft, a product's stock is kept again
#   and again: the rows count the run's and the business day's limits, the
#   failures of a day, and the attempts of one product. Its outcome is null
#   while it is not known: a process that died leaves the row open, and
#   the next run closes it as unknown. One open attempt a product.
# * import_runs: why the run's stock writes ended (stock_stop), whether the
#   run set out to keep the stock at all (keeps_stock), and the products
#   whose stock work broke off with an error (stock_errors): each waits
#   until the next business day.
class CreateScheduledMaintenances < ActiveRecord::Migration[8.1]
  def change
    create_table :scheduled_maintenances do |t|
      t.references :prepared_product, null: false, index: true, foreign_key: { on_delete: :restrict }
      t.references :import_run, null: false, foreign_key: { on_delete: :restrict }
      # The run's own maintenance dry run the write rested on.
      t.references :preview, null: false, index: { unique: true }, foreign_key: { to_table: :shop_pushes, on_delete: :restrict }
      # The write, once its outcome is known.
      t.references :shop_push, foreign_key: { on_delete: :nullify }
      # The shop the owner released the writes for (IMPORT_AUTOMATION_SHOP).
      t.string :shop_domain, null: false
      # Whether the rule lowered a variant of it.
      t.boolean :lowers, null: false
      # Whether every variant it was due for was cut to 0 and none raised:
      # the day's limit does not count such an attempt (decision A of #30,
      # "a cut to 0 does not count against the day"). Anything else counts.
      t.boolean :cuts_to_zero, null: false, default: false
      # null while the outcome is not known; else done, incomplete, failed,
      # blocked (the push's status) or unknown (its process died, or no push
      # was recorded).
      t.string :status
      t.datetime :started_at, null: false
      t.datetime :finished_at
      t.timestamps

      t.index :started_at
      t.index :prepared_product_id, unique: true, where: "status IS NULL", name: "index_scheduled_maintenances_one_open_a_product"
      t.check_constraint "status IS NULL OR status IN ('done', 'incomplete', 'failed', 'blocked', 'unknown')", name: "scheduled_maintenances_status_known"
      t.check_constraint "(status IS NULL) = (finished_at IS NULL)", name: "scheduled_maintenances_finished_with_an_outcome"
    end

    # Why the run's stock writes ended (Imports::Automation::STOCK_STOPS).
    add_column :import_runs, :stock_stop, :string
    # Whether the run set out to keep the stock (IMPORT_AUTOMATION_STOCK on, the stage not off).
    add_column :import_runs, :keeps_stock, :boolean, null: false, default: false
    # The prepared products whose stock work broke off with an error in the
    # run (Imports::Automation::MaintenanceCheck, stock_error).
    add_column :import_runs, :stock_errors, :bigint, array: true, null: false, default: []
  end
end
