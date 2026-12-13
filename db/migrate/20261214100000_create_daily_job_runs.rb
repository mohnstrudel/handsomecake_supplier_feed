# The daily run (bin/rails daily:run, Daily::Run): one row per business day
# and job, added when the job is due. It says whether the job is still open,
# how often it was begun and what it came to, in counts. A row of an earlier
# day is never taken up again, and rows are never deleted: four a day.
class CreateDailyJobRuns < ActiveRecord::Migration[8.1]
  def change
    create_table :daily_job_runs do |t|
      # The business day (BUSINESS_TIME_ZONE) the job belongs to.
      t.date :day, null: false
      # stock_listings, listings, shop_stock, report (Daily::Schedule::JOBS).
      t.string :job, null: false
      # waiting:        due and not finished: not begun, the supplier's lock
      #                 was taken, or the time of a tick ran out
      # running:        begun and not ended, or its process died
      # done:           finished for the day
      # failed:         ended with an error; begun again while attempts are
      #                 below DailyJobRun::MAX_ATTEMPTS
      # blocked:        the supplier refused: nothing is read again that day
      # not_configured: the shop's settings are missing
      t.string :status, null: false, default: "waiting"
      # The times it was begun and did not end waiting.
      t.integer :attempts, null: false, default: 0
      # When the job was due from, by the schedule of that day.
      t.datetime :due_at, null: false
      # First begun, and when the last attempt ended.
      t.datetime :started_at
      t.datetime :finished_at
      # Counts only: listings read, updated, failed, deferred, requests; the
      # shop's variants read and recorded; the report's outcome.
      t.jsonb :summary, null: false, default: {}
      # { "class", "message" } of an attempt that did not end well; for the
      # report only what Reports::Daily::Delivery says, never an address.
      t.jsonb :error
      t.timestamps

      t.index [ :day, :job ], unique: true
      t.check_constraint "job IN ('stock_listings', 'listings', 'shop_stock', 'report')", name: "daily_job_runs_job_known"
      t.check_constraint "status IN ('waiting', 'running', 'done', 'failed', 'blocked', 'not_configured')", name: "daily_job_runs_status_known"
      t.check_constraint "attempts >= 0 AND (attempts = 0 OR started_at IS NOT NULL)", name: "daily_job_runs_attempts_counted"
      t.check_constraint "status <> 'running' OR (started_at IS NOT NULL AND attempts > 0)", name: "daily_job_runs_running_was_begun"
      t.check_constraint "(finished_at IS NOT NULL) = (status IN ('done', 'failed', 'blocked', 'not_configured'))", name: "daily_job_runs_finished_when_ended"
      t.check_constraint "jsonb_typeof(summary) = 'object'", name: "daily_job_runs_summary_shape"
      t.check_constraint "error IS NULL OR jsonb_typeof(error) = 'object'", name: "daily_job_runs_error_shape"
    end
  end
end
