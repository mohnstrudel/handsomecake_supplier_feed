# One write the scheduled run set out to make of a product's stock
# (IMPORT_AUTOMATION_STOCK, Imports::Automation::Maintenances, #30;
# docs/IMPORT.md, "The stock, by itself"). Unlike a draft, a product's stock
# is kept again and again, so a product has many rows, but at most one open.
# The rows count the limits of a run and of a business day, the failures of
# a day, and the attempts of one product a day. An outcome in doubt ends the
# run's stock writes, the third of a business day for the day, and leaves
# the product in doubt (decision D of #30).
#
# A write may also set the warehouse location of goods that arrived to
# "Released in China" (#168), beside the stock or alone (place_only). The
# doubts, the limits and the attempts of a product are the stock's: what
# became of that step counts for none of them, and neither do the attempts
# that made it alone.
class ScheduledMaintenance < ApplicationRecord
  include ScheduledAttempt

  belongs_to :prepared_product, inverse_of: :scheduled_maintenances

  validates :lowers, :cuts_to_zero, inclusion: { in: [ true, false ] }

  # The attempts that wrote stock, and those that wrote the warehouse location alone.
  scope :of_stock, -> { where(place_only: false) }
  scope :of_place, -> { where(place_only: true) }
  # The attempts the business day's limit counts: all that wrote stock but a
  # cut to 0 (decision A of #30).
  scope :counted, -> { of_stock.where(cuts_to_zero: false) }

  # Whether the attempts of a business day use up its limit
  # (IMPORT_AUTOMATION_STOCK_PER_DAY); more: attempts that may come before.
  # The run's gate and the dashboard ask here (Maintenances, MaintenanceCheck#to_zero_turn).
  def self.day_limit_used_up?(day, more: 0) = on_day(day).counted.count + more >= FeedSettings.import_automation_stock_per_day

  # Whether nothing but the warehouse location went wrong, or cannot be told:
  # the shop answered every stock step the dry run planned, and showed what
  # it took of them.
  def only_the_place_failed?
    place = place_step or return false
    others = shop_push.steps_after_readings - [ place ]
    codes = shop_push.problems.map { |problem| problem["code"] }
    return false if codes.include?("differs_after_write") || others.size != preview.steps.count { |step| step["name"] == "stock" }
    return false unless others.all? { |step| step["status"] == "ok" || Shopify::Maintenance.stale?(step) }

    place["status"] != "ok" || codes.include?(Shopify::WarehousePlace::NOT_SHOWN)
  end

  # What the write came to as far as the stock goes.
  def stock_status
    return status unless only_the_place_failed?

    shop_push.steps.any? { |step| step["name"] == "stock" && Shopify::Maintenance.stale?(step) } ? "incomplete" : "done"
  end

  # Whether the shop took the warehouse location and showed it.
  def place_written?
    place_step.present? && place_step["status"] == "ok" && shop_push.problems.none? { |problem| problem["code"] == Shopify::WarehousePlace::NOT_SHOWN }
  end

  # Whether the write of the warehouse location was sent and did not get
  # there, or cannot be told to have. One the shop refused because its value
  # had changed since it was read is none: nothing was to be written any more.
  def place_failed?
    return false if place_written?
    return place_only? && doubtful? if place_step.nil?

    !Shopify::Maintenance.stale?(place_step)
  end

  # Whether the shop refused the write of the warehouse location, for another reason than a changed value.
  def place_refused? = place_step.present? && place_step["status"] == "refused" && place_failed?

  # The shop accepted the write and did not show what it wrote, whatever else
  # became of the run: a warehouse location that failed beside it does not
  # make it a write that did not arrive (decision D of #30).
  def differed? = Array(shop_push&.problems).any? { |problem| problem["code"] == "differs_after_write" }

  # A doubt of the business day: a write that failed, whose outcome is not
  # known, or that the shop did not show as written (decision D of #30).
  # Of the stock: what became of the warehouse location leaves none (#168).
  def doubt? = !place_only? && ((doubtful? && !only_the_place_failed?) || differed?)

  # How many doubts the writes whose outcome was written on the business day left.
  def self.doubts_on(day) = on_day(day, by: :finished_at).where(status: [ *DOUBTFUL, "incomplete" ]).includes(:shop_push, :preview).count(&:doubt?)

  private

  # The step of the write that sets the warehouse location, or nil.
  def place_step = shop_push&.steps.to_a.detect { |step| step["name"] == Shopify::WarehousePlace::STEP }
end
