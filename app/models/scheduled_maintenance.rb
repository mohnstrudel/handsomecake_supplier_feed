# One write the scheduled run set out to make of a product's stock
# (IMPORT_AUTOMATION_STOCK, Imports::Automation::Maintenances, #30;
# docs/IMPORT.md, "The stock, by itself"). Unlike a draft, a product's stock
# is kept again and again, so a product has many rows, but at most one open.
# The rows count the limits of a run and of a business day, the failures of
# a day, and the attempts of one product a day. An outcome in doubt ends the
# run's stock writes, the third of a business day for the day, and leaves
# the product in doubt (decision D of #30).
class ScheduledMaintenance < ApplicationRecord
  include ScheduledAttempt

  belongs_to :prepared_product, inverse_of: :scheduled_maintenances

  validates :lowers, :cuts_to_zero, inclusion: { in: [ true, false ] }

  # The attempts the business day's limit counts: all but a cut to 0
  # (decision A of #30).
  scope :counted, -> { where(cuts_to_zero: false) }

  # Whether the attempts of a business day use up its limit
  # (IMPORT_AUTOMATION_STOCK_PER_DAY); more: attempts that may come before.
  # The run's gate and the dashboard ask here (Maintenances, MaintenanceCheck#to_zero_turn).
  def self.day_limit_used_up?(day, more: 0) = on_day(day).counted.count + more >= FeedSettings.import_automation_stock_per_day

  # The shop accepted the write and did not show what it wrote.
  def differed?
    status == "incomplete" && Array(shop_push&.problems).any? { |problem| problem["code"] == "differs_after_write" }
  end

  # A doubt of the business day: a write that failed, whose outcome is not
  # known, or that the shop did not show as written (decision D of #30).
  def doubt? = doubtful? || differed?

  # How many doubts the writes whose outcome was written on the business day left.
  def self.doubts_on(day) = on_day(day, by: :finished_at).where(status: [ *DOUBTFUL, "incomplete" ]).includes(:shop_push).count(&:doubt?)
end
