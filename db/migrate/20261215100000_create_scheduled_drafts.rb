# Stage 2 of the scheduled run (#28; docs/IMPORT.md, "The drafts"): the stage
# drafts, the products the run set out to create, and an administrator's
# stop of its writes.
#
# * import_runs: the stage drafts, and write_stop, why the run's writes
#   ended, beside ai_stop and shop_stop.
# * scheduled_drafts: one row per prepared product the scheduled run set out
#   to create, written before anything is sent and never deleted, so that it
#   never sets out to create a product twice. Its outcome is null while it
#   is not known: a process that died leaves the row open, and the next run
#   closes it as unknown.
# * automation_stops: an administrator's stop of the run's writes, read
#   before every product. Rows are added and released, never deleted; at
#   most one is not released.
class CreateScheduledDrafts < ActiveRecord::Migration[8.1]
  def change
    remove_check_constraint :import_runs, "stage IN ('dry_run')", name: "import_runs_stage_known"
    add_check_constraint :import_runs, "stage IN ('dry_run', 'drafts')", name: "import_runs_stage_known"
    # Why the run's writes ended (Imports::Automation::WRITE_STOPS).
    add_column :import_runs, :write_stop, :string

    create_table :scheduled_drafts do |t|
      t.references :prepared_product, null: false, index: { unique: true }, foreign_key: { on_delete: :restrict }
      t.references :import_run, null: false, foreign_key: { on_delete: :restrict }
      # The run's own dry run the write rested on.
      t.references :preview, null: false, index: { unique: true }, foreign_key: { to_table: :shop_pushes, on_delete: :restrict }
      # The write, once its outcome is known.
      t.references :shop_push, foreign_key: { on_delete: :nullify }
      # The shop the owner released the writes for (IMPORT_AUTOMATION_SHOP).
      t.string :shop_domain, null: false
      # null while the outcome is not known; else done, incomplete, failed,
      # blocked (the push's status) or unknown (its process died).
      t.string :status
      t.datetime :started_at, null: false
      t.datetime :finished_at
      t.timestamps

      t.index :started_at
      t.check_constraint "status IS NULL OR status IN ('done', 'incomplete', 'failed', 'blocked', 'unknown')", name: "scheduled_drafts_status_known"
      t.check_constraint "(status IS NULL) = (finished_at IS NULL)", name: "scheduled_drafts_finished_with_an_outcome"
    end

    create_table :automation_stops do |t|
      # The session's e-mail address of who stopped and who released it:
      # stored here, never in a log.
      t.string :stopped_by, null: false
      t.string :note, limit: 200
      t.string :released_by
      t.datetime :released_at
      t.timestamps

      # At most one stop in force: unique on a value every unreleased row shares.
      t.index "(released_at IS NULL)", unique: true, where: "released_at IS NULL", name: "index_automation_stops_one_in_force"
      t.check_constraint "(released_by IS NULL) = (released_at IS NULL)", name: "automation_stops_released_by_someone"
    end
  end
end
