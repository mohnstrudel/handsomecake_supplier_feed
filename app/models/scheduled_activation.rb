# The scheduled run's one attempt to activate a draft it created itself
# (stage activate, Imports::Automation::Activations, #29; docs/IMPORT.md,
# "The activations"). One row per product for good: whatever came of it, a
# second attempt is a person's activation. An outcome in doubt ends the
# run's activations for the business day (decision E of #29), whose limit
# counts the rows begun on it.
class ScheduledActivation < ApplicationRecord
  include ScheduledAttempt

  belongs_to :prepared_product, inverse_of: :scheduled_activation
end
