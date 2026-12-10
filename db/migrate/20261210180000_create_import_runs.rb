# The scheduled runs of the import (bin/rails imports:automate; docs/IMPORT.md,
# "The scheduled run"): when each started and ended, the stage it ran in, how
# it ended and what it did. A row is added when a run starts and finished
# when it ends; a finished row is never changed. Counts, codes and the
# sentences a run says: no prompt, no supplier text, no credential.
class CreateImportRuns < ActiveRecord::Migration[8.1]
  def change
    create_table :import_runs do |t|
      t.string :stage, null: false
      t.string :status, null: false
      t.string :trigger, null: false
      t.datetime :started_at, null: false
      t.datetime :finished_at
      # The start date and the limit the run was given.
      t.date :since
      t.integer :batch_limit, null: false
      # What it did, by kind (ImportRun::COUNTS).
      t.jsonb :counts, null: false, default: {}
      # What its model work cost (ai_requests with the run's key).
      t.decimal :ai_cost_usd, precision: 14, scale: 8, null: false, default: 0
      # Why it asked no model, or stopped asking; why its dry runs were not
      # made or stopped.
      t.string :ai_stop
      t.string :shop_stop
      # [{ "code", "detail" }]: what a person should know about the run.
      t.jsonb :notes, null: false, default: []
      t.timestamps

      t.index :started_at
      t.check_constraint "stage IN ('dry_run')", name: "import_runs_stage_known"
      t.check_constraint "status IN ('running', 'done', 'time_box', 'blocked', 'failed', 'skipped', 'interrupted')", name: "import_runs_status_known"
      t.check_constraint "trigger IN ('scheduler', 'cli')", name: "import_runs_trigger_known"
      t.check_constraint "(status = 'running') = (finished_at IS NULL)", name: "import_runs_finished_once_ended"
      t.check_constraint "batch_limit > 0 AND ai_cost_usd >= 0", name: "import_runs_numbers_valid"
      t.check_constraint "jsonb_typeof(counts) = 'object' AND jsonb_typeof(notes) = 'array'", name: "import_runs_record_shapes"
    end
  end
end
