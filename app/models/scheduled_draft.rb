# The scheduled run's one attempt to create a prepared product as a draft
# (stage drafts, Imports::Automation::Drafts; docs/IMPORT.md, "The drafts").
# One row per product for good: whatever came of it, a second attempt is a
# person's push. An outcome in doubt ends the run's writes of drafts for the
# business day, whose limit counts the rows begun on it.
class ScheduledDraft < ApplicationRecord
  include ScheduledAttempt

  belongs_to :prepared_product, inverse_of: :scheduled_draft
end
