# One write the scheduled run set out to make: a row of ScheduledDraft,
# ScheduledActivation or ScheduledMaintenance. It is written and committed
# before anything is sent, so that a process that dies during the write
# leaves a trace. Its outcome is nil while it is not known; such a process
# leaves it so, and the next run closes it as unknown. A finished row is
# never changed, and no row is deleted or opened again.
#
# How many rows a product may have, and what the rows count for, is each
# table's own.
module ScheduledAttempt
  extend ActiveSupport::Concern

  # done, incomplete, failed, blocked: the status of the write it made.
  # unknown: its process died while it wrote, or no write was recorded;
  # what was sent is not known.
  STATUSES = %w[done incomplete failed blocked unknown].freeze
  # The outcomes nobody can rely on. What each kind of write ends on them is
  # said in its own model.
  DOUBTFUL = %w[failed unknown].freeze

  # The moments of a business day, from midnight to midnight in the shop's time zone.
  def self.business_day(day)
    zone = FeedSettings.business_time_zone
    zone.local(day.year, day.month, day.day)...zone.local(day.year, day.month, day.day).advance(days: 1)
  end

  included do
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
    scope :on_day, ->(day, by: :started_at) { where(by => ScheduledAttempt.business_day(day)) }

    before_destroy { raise ActiveRecord::ReadOnlyRecord, "An attempt of the scheduled run is kept for good." }
  end

  class_methods do
    # The attempts of today's business day.
    def today(now = Time.current) = on_day(FeedSettings.business_day(now))
  end

  def open? = status.nil?
  def doubtful? = DOUBTFUL.include?(status)

  # The outcome, once: the status of the write, or unknown without one. A
  # write that raised, or whose client met an error of the shop, is failed
  # whatever the push says (failed, #88): the run ends its writes of this
  # kind on it, and the row is what the next runs of the day go by.
  def finish!(push, now: Time.current, failed: false)
    status = if push.nil? then "unknown"
    elsif failed then "failed"
    else push.status
    end
    update!(status: status, shop_push: push, finished_at: now)
  end

  def readonly? = persisted? && finished_at_in_database.present?
end
