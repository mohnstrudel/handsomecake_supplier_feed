# Stage 3 of the scheduled run (#29; owner, 2026-12-17: a fourth stage,
# IMPORT_AUTOMATION=activate; docs/IMPORT.md, "The activations"): the stage
# activate, the drafts the run set out to activate, and what a run records
# of them.
#
# * import_runs: the stage activate; why the run's activations ended
#   (activate_stop); and the prepared products whose activation work broke
#   off with an error (activation_errors): each waits until the next
#   business day.
# * scheduled_activations: one row per prepared product the scheduled run
#   set out to activate, written and committed before anything is sent and
#   never deleted, so that it never sends a product a second status. Its
#   outcome is null while it is not known: a process that died leaves the
#   row open, and the next run closes it as unknown.
#
# down puts the constraint of the three stages back and refuses while a run
# of the stage activate is recorded: a finished run is never changed, and a
# rollback of the code needs no rollback of the schema (the older code reads
# such a row; it validates a run on save only).
class CreateScheduledActivations < ActiveRecord::Migration[8.1]
  def up
    remove_check_constraint :import_runs, name: "import_runs_stage_known"
    add_check_constraint :import_runs, "stage IN ('dry_run', 'drafts', 'activate')", name: "import_runs_stage_known"
    # Why the run's activations ended (Imports::Automation::ACTIVATE_STOPS).
    add_column :import_runs, :activate_stop, :string
    # The prepared products whose activation work broke off with an error in
    # the run (Imports::Automation::ActivationCheck, activation_error).
    add_column :import_runs, :activation_errors, :bigint, array: true, null: false, default: []

    create_table :scheduled_activations do |t|
      t.references :prepared_product, null: false, index: { unique: true }, foreign_key: { on_delete: :restrict }
      t.references :import_run, null: false, foreign_key: { on_delete: :restrict }
      # The run's own activation dry run the write rested on.
      t.references :preview, null: false, index: { unique: true }, foreign_key: { to_table: :shop_pushes, on_delete: :restrict }
      # The write, once its outcome is known.
      t.references :shop_push, foreign_key: { on_delete: :nullify }
      # The shop the owner released the writes for (IMPORT_AUTOMATION_SHOP).
      t.string :shop_domain, null: false
      # null while the outcome is not known; else done, incomplete, failed,
      # blocked (the push's status) or unknown (its process died, or no push
      # was recorded).
      t.string :status
      t.datetime :started_at, null: false
      t.datetime :finished_at
      t.timestamps

      t.index :started_at
      t.check_constraint "status IS NULL OR status IN ('done', 'incomplete', 'failed', 'blocked', 'unknown')", name: "scheduled_activations_status_known"
      t.check_constraint "(status IS NULL) = (finished_at IS NULL)", name: "scheduled_activations_finished_with_an_outcome"
    end
  end

  def down
    if select_value("SELECT 1 FROM import_runs WHERE stage = 'activate' LIMIT 1")
      raise ActiveRecord::IrreversibleMigration,
            "A scheduled run of the stage activate is recorded, and a finished run is never changed: the schema is not rolled back past it. " \
            "A rollback of the code needs no rollback of the schema."
    end

    drop_table :scheduled_activations
    remove_column :import_runs, :activation_errors
    remove_column :import_runs, :activate_stop
    remove_check_constraint :import_runs, name: "import_runs_stage_known"
    add_check_constraint :import_runs, "stage IN ('dry_run', 'drafts')", name: "import_runs_stage_known"
  end
end
