# The scheduled run's one attempt to create a prepared product as a draft
# (stage drafts, Imports::Automation::Drafts; docs/IMPORT.md, "The drafts").
# Written and committed before anything is sent, one row per product for
# good: whatever came of it, a second attempt is a person's push. Its outcome
# is nil while it is not known; a process that died during the write leaves
# it so, and the next run closes it as unknown. A finished row is never
# changed, and no row is deleted or opened again.
class ScheduledDraft < ApplicationRecord
  # done, incomplete, failed, blocked: the status of the write it made.
  # unknown: its process died while it wrote; what was sent is not known.
  STATUSES = %w[done incomplete failed blocked unknown].freeze
  # An outcome that ends the run's writes for the business day.
  DOUBTFUL = %w[failed unknown].freeze

  belongs_to :prepared_product, inverse_of: :scheduled_draft
  belongs_to :import_run
  # The run's own dry run the write rested on.
  belongs_to :preview, class_name: "ShopPush"
  belongs_to :shop_push, optional: true

  validates :status, inclusion: { in: STATUSES }, allow_nil: true
  validates :shop_domain, :started_at, presence: true

  scope :open, -> { where(status: nil) }
  scope :doubtful, -> { where(status: DOUBTFUL) }
  # The attempts begun on a business day (BUSINESS_TIME_ZONE), or those
  # whose outcome was written on it (by: :finished_at).
  scope :on_day, ->(day, by: :started_at) { where(by => ScheduledDraft.business_day(day)) }

  before_destroy { raise ActiveRecord::ReadOnlyRecord, "An attempt of the scheduled run is kept for good." }

  # The moments of a business day, from midnight to midnight in the shop's time zone.
  def self.business_day(day)
    zone = FeedSettings.business_time_zone
    zone.local(day.year, day.month, day.day)...zone.local(day.year, day.month, day.day).advance(days: 1)
  end

  # The attempts of today's business day, which its limit counts.
  def self.today(now = Time.current) = on_day(FeedSettings.business_day(now))

  def open? = status.nil?

  # The outcome, once: the status of the write, or unknown without one. A
  # write that raised, or whose client met an error of the shop, is failed
  # whatever the push says (failed, #88): the run ends the day's writes on
  # it, and the row is what the next runs of the day go by.
  def finish!(push, now: Time.current, failed: false)
    status = if push.nil? then "unknown"
    elsif failed then "failed"
    else push.status
    end
    update!(status: status, shop_push: push, finished_at: now)
  end

  def readonly? = persisted? && finished_at_in_database.present?
end
