# A job of the daily run on one business day (Daily::Run; table
# daily_job_runs): whether it is still open, how often it was begun and what
# it came to, in counts. Added when the job is due, before any job of the
# tick runs. A row of an earlier day is never taken up again, and rows are
# never deleted.
class DailyJobRun < ApplicationRecord
  # waiting:        due and not finished: not begun, the supplier's lock was
  #                 taken, or the time of a tick ran out
  # running:        begun and not ended, or its process died
  # done:           finished for the day
  # failed:         ended with an error; begun again below MAX_ATTEMPTS
  # blocked:        the supplier refused: nothing is read again that day
  # not_configured: the shop's settings are missing
  STATUSES = %w[waiting running done failed blocked not_configured].freeze
  # An attempt ended: finished_at says when.
  ENDED = %w[done failed blocked not_configured].freeze
  # A job that ended with an error is begun again on the same day until it
  # was begun this often (a wait does not count).
  MAX_ATTEMPTS = 3

  validates :day, :due_at, presence: true
  validates :job, inclusion: { in: Daily::Schedule::JOBS }, uniqueness: { scope: :day }
  validates :status, inclusion: { in: STATUSES }
  validates :attempts, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :summary_is_an_object

  STATUSES.each { |name| define_method(:"#{name}?") { status == name } }

  # Still to be done today: waiting, or failed fewer than MAX_ATTEMPTS times.
  # Done, blocked and not_configured end the day for a job.
  def open? = waiting? || (failed? && attempts < MAX_ATTEMPTS)

  def supplier_job? = Daily::Schedule::SUPPLIER_JOBS.include?(job)

  # A count of the summary, 0 when it has none.
  def count(name) = summary.fetch(name.to_s, 0).to_i

  private

  def summary_is_an_object
    errors.add(:summary, "must be an object") unless summary.is_a?(Hash)
  end
end
