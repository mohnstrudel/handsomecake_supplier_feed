# One write the scheduled run set out to make of a product's stock
# (IMPORT_AUTOMATION_STOCK, Imports::Automation::Maintenances, #30;
# docs/IMPORT.md, "The stock, by itself"). Written and committed before
# anything is sent; unlike a draft, a product's stock is kept again and
# again, so a product has many rows, but at most one open. Its outcome is nil
# while it is not known; a process that died during the write leaves it so,
# and the next run closes it as unknown. A finished row is never changed,
# and no row is deleted or opened again. The rows count the limits of a run
# and of a business day, the failures of a day, and the attempts of one
# product a day.
class ScheduledMaintenance < ApplicationRecord
  # done, incomplete, failed, blocked: the status of the write it made.
  # unknown: its process died while it wrote, or no write was recorded;
  # what was sent is not known.
  STATUSES = %w[done incomplete failed blocked unknown].freeze
  # An outcome that ends the run's stock writes, the third of a business day
  # for the day, and leaves the product in doubt (decision D of #30).
  DOUBTFUL = %w[failed unknown].freeze

  belongs_to :prepared_product, inverse_of: :scheduled_maintenances
  belongs_to :import_run
  # The run's own maintenance dry run the write rested on.
  belongs_to :preview, class_name: "ShopPush"
  belongs_to :shop_push, optional: true

  validates :status, inclusion: { in: STATUSES }, allow_nil: true
  validates :shop_domain, :started_at, presence: true
  validates :lowers, :cuts_to_zero, inclusion: { in: [ true, false ] }

  scope :open, -> { where(status: nil) }
  scope :doubtful, -> { where(status: DOUBTFUL) }
  # The attempts the business day's limit counts: all but a cut to 0
  # (decision A of #30).
  scope :counted, -> { where(cuts_to_zero: false) }
  # The attempts begun on a business day (BUSINESS_TIME_ZONE), or those
  # whose outcome was written on it (by: :finished_at).
  scope :on_day, ->(day, by: :started_at) { where(by => ScheduledDraft.business_day(day)) }

  before_destroy { raise ActiveRecord::ReadOnlyRecord, "An attempt of the scheduled run is kept for good." }

  # The attempts of today's business day.
  def self.today(now = Time.current) = on_day(FeedSettings.business_day(now))

  # Whether the attempts of a business day use up its limit
  # (IMPORT_AUTOMATION_STOCK_PER_DAY); more: attempts that may come before.
  # The run's gate and the dashboard ask here (Maintenances, MaintenanceCheck#to_zero_turn).
  def self.day_limit_used_up?(day, more: 0) = on_day(day).counted.count + more >= FeedSettings.import_automation_stock_per_day

  def open? = status.nil?
  def doubtful? = DOUBTFUL.include?(status)

  # The shop accepted the write and did not show what it wrote.
  def differed?
    status == "incomplete" && Array(shop_push&.problems).any? { |problem| problem["code"] == "differs_after_write" }
  end

  # A doubt of the business day: a write that failed, whose outcome is not
  # known, or that the shop did not show as written (decision D of #30).
  def doubt? = doubtful? || differed?

  # How many doubts the writes whose outcome was written on the business day left.
  def self.doubts_on(day) = on_day(day, by: :finished_at).where(status: [ *DOUBTFUL, "incomplete" ]).includes(:shop_push).count(&:doubt?)

  # The outcome, once: the status of the write, or unknown without one. A
  # write that raised, or whose client met an error of the shop, is failed
  # whatever the push says (failed, #88): the run ends its stock writes on
  # it, and the row is what leaves the product in doubt and counts among
  # the day's doubts (decision D of #30).
  def finish!(push, now: Time.current, failed: false)
    status = if push.nil? then "unknown"
    elsif failed then "failed"
    else push.status
    end
    update!(status: status, shop_push: push, finished_at: now)
  end

  def readonly? = persisted? && finished_at_in_database.present?
end
