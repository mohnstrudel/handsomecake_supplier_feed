# One run of the statue comparison, started by a person on the page "Shop
# inventory" (#165; docs/AI.md, "The statue comparison"):
#
# * asking:   asked for; ModelComparisonJob works on it, slice by slice. At most one.
# * complete: every question there was has been asked.
# * ended:    it ended before that, and says why: a person stopped it, the
#             ceiling or a budget was reached, or something refused. What was
#             answered is kept, and the next run goes on from there.
#
# slices counts how many slices took it up, each once (#claim!). tried has
# the products it set out to ask about: written before the first request, so
# that one that ends the process is not taken up for ever (TRIES).
class ModelComparisonRun < ApplicationRecord
  STATES = %w[asking complete ended].freeze
  # The most all runs together may ever cost, in USD (owner, 2026-12-29, on
  # #165: at most USD 3 in total). No setting: more needs the owner's word
  # and a change of this line.
  CEILING = BigDecimal("3")
  # What a run needs left to be started: the most one call can cost, a
  # comparison or a look of the content review. With less nothing could be asked.
  ROOM = BigDecimal("0.03")
  # What every run's calls are recorded under (ai_requests.run_key): one
  # name, so that the budget holds each call against what all of them cost.
  KEY = "statue-comparison".freeze
  # After this long without a sign of life the page offers a new run.
  WAIT = 15.minutes
  TRIES = 2
  BROKEN_OFF = "The run had not moved for #{WAIT.inspect} when the next one was asked for. What was answered is kept.".freeze
  STOPPED = "Stopped by hand. What was answered is kept.".freeze

  has_many :model_comparisons, dependent: :restrict_with_error

  validates :requested_by, presence: true
  validates :state, inclusion: { in: STATES }

  STATES.each { |name| define_method(:"#{name}?") { state == name } }

  class << self
    def latest = order(id: :desc).first

    # Asks for a run, one at a time: the new row, or nil where one is still at work. One that stands still is closed first.
    def request!(by:, questions:, now: Time.current)
      transaction do
        waiting = lock.find_by(state: "asking")
        next nil if waiting&.pending?(now)

        waiting&.end!(BROKEN_OFF, now: now)
        create!(requested_by: by, questions_count: questions, created_at: now)
      end
    rescue ActiveRecord::RecordNotUnique
      nil
    end

    # What all runs cost or have reserved, the content reviews made for them
    # included. A call that failed without a word of what it used is
    # recorded with no cost; it may have been billed, so its whole
    # reservation counts here.
    def spent = requests.committed_cost + unbooked
    def left = [ CEILING - spent, BigDecimal("0") ].max
    def used_up? = left < ROOM

    # The limit the budget holds the next call against (Ai::Budget). It counts
    # what is recorded, and lets go first of what a process reserved that died.
    def limit = CEILING - unbooked - requests.reserved.where(started_at: ...Ai::Budget::STALE_AFTER.ago).sum(:reserved_cost)

    private

    def requests = AiRequest.for_run(KEY)
    def unbooked = requests.where(status: "failed", cost_basis: "none").sum(:reserved_cost)
  end

  # Takes the run up for the slice of this number, once.
  def claim!(slice, now: Time.current)
    claimed = self.class.where(id: id, state: "asking", slices: slice).update_all([ "slices = slices + 1, worked_at = :now, updated_at = :now", { now: now } ]) == 1
    reload
    claimed
  end

  # A sign of life. False where the run was closed meanwhile.
  def alive!(now: Time.current) = open_row.update_all(worked_at: now, updated_at: now) == 1

  # Notes that it sets out to ask about a product. False where the run was closed meanwhile.
  def take!(product_id, now: Time.current) = open_row.update_all([ "tried = array_append(tried, :id), worked_at = :now, updated_at = :now", { id: product_id, now: now } ]) == 1

  # The products it does not take up again.
  def done_with = self.class.where(id: id).pick(:tried).tally.select { |_, times| times >= TRIES }.keys.to_set

  def turn?(slice) = asking? && slices == slice
  def pending?(now = Time.current) = asking? && (worked_at || created_at) > now - WAIT

  def complete!(now: Time.current) = close(state: "complete", finished_at: now, updated_at: now)
  def stop!(by:, now: Time.current) = close(state: "ended", ended: STOPPED, stopped_by: by, finished_at: now, updated_at: now)
  def end!(why, error: nil, now: Time.current) = close(state: "ended", ended: why.to_s.truncate(500), error_class: error&.class&.name, finished_at: now, updated_at: now)

  private

  def open_row = self.class.where(id: id, state: "asking")

  def close(**values)
    closed = open_row.update_all(values) == 1
    reload
    closed
  end
end
