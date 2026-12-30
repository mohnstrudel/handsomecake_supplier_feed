# One scheduled run of the import (Imports::Automation::Run): when it ran, in
# which stage, how it ended and what it did. Added when the run starts and
# finished when it ends; a finished run is never changed. It holds counts,
# codes and the sentences the run said, never a prompt, a supplier's text or
# a credential.
class ImportRun < ApplicationRecord
  # The stages a run is recorded in: every stage but off, which records no run.
  STAGES = (FeedSettings::IMPORT_AUTOMATION_STAGES - %w[off]).freeze
  # running:     not finished yet, or its process died (the next run says so)
  # done:        it did what was due, as far as its limit reached
  # time_box:    it stopped at its time box; the rest waits for the next run
  # blocked:     a host refused: the supplier's (AGENTS.md, rule 7), which
  #              ends the run, or ends the readings of listings where it
  #              refused one, or the shop's, which ends its dry runs; or a
  #              draft it set out to create failed, or its outcome is not known;
  #              or a stock write failed, or its outcome is not known (#30);
  #              or an activation failed, or its outcome is not known (#29)
  # failed:      an error it did not expect
  # skipped:     another run was working; this one did nothing
  # interrupted: its process stopped before it finished
  STATUSES = %w[running done time_box blocked failed skipped interrupted].freeze
  TRIGGERS = %w[scheduler cli].freeze
  # listings_new:      new listings it took in and prepared
  # listings_waiting:  new listings left for the next run (limit, time box)
  # products_again:    prepared products it took up again because a step was due
  # products_waiting:  such products left for the next run
  # products_left:     products left to a person or to another process
  # products_failed:   products it could not prepare (an error)
  # steps_run:         steps it executed
  # ai_requests:       calls it sent to a model
  # dry_runs_create, dry_runs_complete, dry_runs_blocked, dry_runs_nothing:
  #                    its dry runs by what a push would do: create the
  #                    product, complete it, nothing (something stands in the
  #                    way), or nothing because the shop has everything
  # dry_runs_left:     ready products whose dry run it left to a person
  # dry_runs_waiting:  dry runs that were due and not made (no credentials,
  #                    the time box, the shop stopped answering)
  # listings_read:     the supplier's listings its dry runs asked the
  #                    supplier for again, for a starting stock: one
  #                    reading of the synchronisation each, a refused or
  #                    failed one too (at most the run's limit)
  # drafts_created, drafts_incomplete, drafts_failed, drafts_blocked:
  #                    the drafts it set out to create (stage drafts), by
  #                    what the write came to
  # drafts_left:       products it could have created and left: a person
  #                    or another process held them, or they were no longer
  #                    eligible when it came to them
  # drafts_waiting:    products it would create that it did not reach (the
  #                    limits, the time, a stop)
  # drafts_spaced:     side products it passed over because their turn had
  #                    not come (#121, Imports::Automation::Spacing)
  # stock_written, stock_incomplete, stock_failed, stock_blocked:
  #                    the stock writes it set out to make (IMPORT_AUTOMATION_STOCK,
  #                    #30), by what the write came to
  # stock_nothing:     products whose stock was due and whose dry run found
  #                    nothing to send (the shop's number was right after
  #                    all, or a refill waits for a reading)
  # stock_left:        products whose stock was due and that it left: a person
  #                    or another process held them, or their dry run was
  #                    blocked or not one a write may rest on
  # stock_waiting:     products whose stock is due that it did not reach (the
  #                    limits, the time, a stop) or that wait for a person
  #                    (Imports::Automation::MaintenanceCheck)
  # places_read:       products whose warehouse location it read first (#168)
  # places_written, places_failed:
  #                    products it set to "Released in China" because their
  #                    goods arrived, and writes of it that failed, have no
  #                    outcome or that the shop does not show
  # places_waiting:    products whose goods arrived that it did not reach or left
  # prices_written, prices_incomplete, prices_failed, prices_blocked:
  #                    the writes of prices, cost, discounts and warehouse
  #                    locations a person set (IMPORT_AUTOMATION_PRICES, #30,
  #                    part 2), by what the write came to
  # prices_nothing:    products it compared with the shop and found right
  # prices_left:       products it left: another process held them, or their
  #                    dry run was blocked or not one a write may rest on
  # prices_waiting:    products due that it did not reach (the limits, the
  #                    time, a stop) or that wait (PriceCheck)
  # activations_done, activations_incomplete, activations_failed, activations_blocked:
  #                    the drafts it set out to activate (stage activate,
  #                    #29), by what the write came to
  # activations_nothing: drafts whose activation dry run found nothing to
  #                    send (a person activated it in the shop)
  # activations_left:  drafts it could have activated and left: a person or
  #                    another process held them, or their dry run was
  #                    blocked or not one a write may rest on
  # activations_waiting: drafts it would activate that it did not reach (the
  #                    limits, the time, a stop)
  COUNTS = %w[
    listings_new listings_waiting products_again products_waiting products_left products_failed steps_run ai_requests
    dry_runs_create dry_runs_complete dry_runs_blocked dry_runs_nothing dry_runs_left dry_runs_waiting listings_read
    drafts_created drafts_incomplete drafts_failed drafts_blocked drafts_left drafts_waiting drafts_spaced
    stock_written stock_incomplete stock_failed stock_blocked stock_nothing stock_left stock_waiting
    places_read places_written places_failed places_waiting
    prices_written prices_incomplete prices_failed prices_blocked prices_nothing prices_left prices_waiting
    activations_done activations_incomplete activations_failed activations_blocked activations_nothing activations_left activations_waiting
  ].freeze
  DRY_RUNS = %w[dry_runs_create dry_runs_complete dry_runs_blocked dry_runs_nothing].freeze
  DRAFTS = %w[drafts_created drafts_incomplete drafts_failed drafts_blocked].freeze
  STOCK = %w[stock_written stock_incomplete stock_failed stock_blocked].freeze
  PRICES = %w[prices_written prices_incomplete prices_failed prices_blocked].freeze
  ACTIVATIONS = %w[activations_done activations_incomplete activations_failed activations_blocked].freeze

  validates :stage, inclusion: { in: STAGES }
  validates :status, inclusion: { in: STATUSES }
  validates :trigger, inclusion: { in: TRIGGERS }
  validates :started_at, presence: true
  validates :batch_limit, numericality: { only_integer: true, greater_than: 0 }

  scope :recent, -> { order(started_at: :desc, id: :desc) }

  STATUSES.each { |name| define_method(:"#{name}?") { status == name } }

  def number(name) = counts.fetch(name.to_s, 0)

  def bump(name, by = 1)
    name = name.to_s
    raise ArgumentError, "unknown count #{name}" unless COUNTS.include?(name)

    self.counts = counts.merge(name => number(name) + by)
  end

  def note(code, detail)
    self.notes = notes + [ { "code" => code.to_s, "detail" => detail.to_s.truncate(500) } ]
  end

  def noted?(code) = notes.any? { |entry| entry["code"] == code.to_s }

  # What the stage the run started with includes, from the lists in
  # FeedSettings: a run keeps it for what it may write.
  def creates_drafts? = FeedSettings::IMPORT_AUTOMATION_DRAFT_STAGES.include?(stage)
  def activates? = FeedSettings::IMPORT_AUTOMATION_ACTIVATE_STAGES.include?(stage)

  def dry_runs = DRY_RUNS.sum { |name| number(name) }
  # The drafts it set out to create, whatever came of them.
  def drafts = DRAFTS.sum { |name| number(name) }
  # The stock writes it set out to make, whatever came of them.
  def stock_writes = STOCK.sum { |name| number(name) }
  # The writes of prices it set out to make, whatever came of them.
  def price_writes = PRICES.sum { |name| number(name) }
  # The activations it set out to make, whatever came of them.
  def activations = ACTIVATIONS.sum { |name| number(name) }
  def duration = finished_at && (finished_at - started_at)
  def readonly? = persisted? && finished_at_in_database.present?
end
