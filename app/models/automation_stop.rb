# An administrator's stop of the scheduled run's writes (its drafts in the
# stages drafts and activate, docs/IMPORT.md, "The drafts", its activations
# in the stage activate, "The activations", #29, and its stock writes under
# IMPORT_AUTOMATION_STOCK, "The stock, by itself", and its writes of the
# prices, "The prices, by themselves", #30): read from the
# database before every product, so that it works at once, also in a run
# that is going. It only stops: releasing it gives back what the stage and
# the switch allow, never more. Rows are
# added and released, never deleted; at most one is in force. Who stopped and
# who released it is kept here, never in a log.
class AutomationStop < ApplicationRecord
  NOTE = 200

  validates :stopped_by, presence: true
  validates :note, length: { maximum: NOTE }

  scope :in_force, -> { where(released_at: nil) }

  before_destroy { raise ActiveRecord::ReadOnlyRecord, "A stop is released, never deleted." }

  # The stop in force, or nil.
  def self.active = in_force.order(:id).last

  # Stops the writes; a stop already in force stays the one.
  def self.stop!(by:, note: nil, now: Time.current)
    active || transaction(requires_new: true) { create!(stopped_by: by, note: note.to_s.squish.truncate(NOTE).presence, created_at: now, updated_at: now) }
  rescue ActiveRecord::RecordNotUnique
    active
  end

  def release!(by:, now: Time.current) = update!(released_by: by, released_at: now)
  def released? = released_at.present?
  def readonly? = persisted? && released_at_in_database.present?
end
