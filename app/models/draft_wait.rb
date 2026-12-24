# Since when a side product waits for its turn (#121; docs/IMPORT.md, "The
# distance of side products"): written by the scheduled run the first time
# it passes the product over for the distance and for nothing else
# (Imports::Automation::Drafts, its only writer). One row per prepared
# product, for good: it is never changed, deleted or opened again, so the 14
# days count from one moment, and a product that waited them out is not
# taken up again by the run (Imports::Automation::DraftCheck,
# side_waited_out).
class DraftWait < ApplicationRecord
  belongs_to :prepared_product, inverse_of: :draft_wait
  # The run that passed it over first.
  belongs_to :import_run

  validates :waiting_since, presence: true

  # The waits that reached the limit by the moment.
  scope :over, ->(now) { where(waiting_since: ..(now - Imports::Automation::Spacing::WAIT_LIMIT)) }
  # The waits that reached the limit within the period (its end is not part
  # of it): what the daily report names as new since the report before.
  scope :over_within, lambda { |period|
    limit = Imports::Automation::Spacing::WAIT_LIMIT
    where(waiting_since: (period.begin - limit)...(period.end - limit))
  }

  before_destroy { raise ActiveRecord::ReadOnlyRecord, "A wait of a side product is kept for good." }

  # Whether the wait reached the limit: from then on the product is a
  # person's to decide.
  def over?(now) = waiting_since <= now - Imports::Automation::Spacing::WAIT_LIMIT

  def readonly? = persisted?
end
