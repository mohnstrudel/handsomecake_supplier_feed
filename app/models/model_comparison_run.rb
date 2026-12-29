# One run of the statue comparison, started by a person on the page "Shop
# inventory" (#165; docs/AI.md, "The statue comparison"):
#
# * asking:   asked for; ModelComparisonJob works on it, slice by slice. At most one.
# * complete: every question there was has been asked, as far as it can be:
#             failures has the products that got no answer.
# * ended:    it ended before that, and says why: a person stopped it, the
#             ceiling or a budget was reached, or something refused. What was
#             answered is kept, and the next run goes on from there.
#
# slices counts how many slices took it up, each once (#claim!). tried has
# the products it set out to ask about: written before the first request, so
# that one that ends the process is not taken up for ever (TRIES). failures
# has why a product has no answer (FAILURES), from the moment it is taken up
# until it has one. It is asked about again by the next run, after all others
# (.failed), so that no product keeps the others from being asked. in_a_row
# counts for how many products in a row something did not answer, over all
# slices: a slice may be too short for more than one that hangs.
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
  # Why a product has no answer:
  #   cut_off    the run ended in the middle of it, or did not come back to it
  #   no_answer  a picture server or the model's API did not answer, or with an
  #              error of its own: asked once more within the run
  #   picture    a server sent something else than a picture, so one listing or all could not be asked about
  #   question   the model's API did not take the question, or gave no answer to it
  FAILURES = %w[cut_off no_answer picture question].freeze
  # Those a second try within the run would not mend.
  OF_THE_PRODUCT = %w[picture question].freeze
  # What may not answer (in_a_row): a picture server or the model's API, not at
  # all; and either side's picture server, with web pages in place of pictures.
  SILENT = "silent".freeze
  PAGES = { "shop" => "shop_pages", "listing" => "listing_pages" }.freeze
  # What an API answers that did not run a request (HTTP): it costs nothing.
  NOT_RUN = %w[400 401 403 404 413 422 429].freeze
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

    # The products that got no answer when a run took them up last.
    def failed = order(:id).pluck(:tried, :failures).each_with_object(Set.new) { |(tried, failures), products| products.subtract(tried).merge(failures.keys) }

    # What all runs cost or have reserved, the content reviews made for them
    # included. A call that failed without a word of what it used is
    # recorded with no cost; it may have been billed, so its whole
    # reservation counts here. Not so one the API did not run (NOT_RUN).
    def spent = requests.committed_cost + unbooked
    def left = [ CEILING - spent, BigDecimal("0") ].max
    def used_up? = left < ROOM

    # The limit the budget holds the next call against (Ai::Budget). It counts
    # what is recorded, and lets go first of what a process reserved that died.
    def limit = CEILING - unbooked - requests.reserved.where(started_at: ...Ai::Budget::STALE_AFTER.ago).sum(:reserved_cost)

    private

    def requests = AiRequest.for_run(KEY)
    def unbooked = requests.where(status: "failed", cost_basis: "none").where("COALESCE(error->>'status', '') NOT IN (?)", NOT_RUN).sum(:reserved_cost)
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
  def take!(product_id, now: Time.current)
    open_row.update_all([ "tried = array_append(tried, :id), failures = failures || jsonb_build_object(:id, 'cut_off'), worked_at = :now, updated_at = :now", { id: product_id, now: now } ]) == 1
  end

  # What came of it: an answer, or why there is none (FAILURES).
  def answered!(product_id) = open_row.update_all([ "failures = failures - :id", { id: product_id } ])
  def failed!(product_id, why) = open_row.update_all([ "failures = failures || jsonb_build_object(:id, :why)", { id: product_id, why: why } ])

  # One product more in a row that got no answer of this kind (SILENT, PAGES): how many there are now.
  def missed!(what)
    open_row.update_all([ "in_a_row = jsonb_set(in_a_row, ARRAY[:what], to_jsonb(COALESCE((in_a_row->>:what)::int, 0) + 1))", { what: what } ])
    self.class.where(id: id).pick(:in_a_row).fetch(what, 0)
  end

  # It answered.
  def met!(what) = open_row.where("in_a_row->:what IS NOT NULL", what: what).update_all([ "in_a_row = in_a_row - :what", { what: what } ])

  # The products it does not take up again.
  def done_with
    tried, failures = self.class.where(id: id).pick(:tried, :failures)
    tried.tally.select { |_, times| times >= TRIES }.keys.to_set | failures.select { |_, why| OF_THE_PRODUCT.include?(why) }.keys
  end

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
