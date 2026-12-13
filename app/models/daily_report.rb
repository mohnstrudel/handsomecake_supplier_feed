# The daily report of one business day (Reports::Daily; docs/IMPORT.md, "The
# daily report"): the period it covers, what the mail shows and what became
# of its delivery. Added once, with its content: the day, the period and the
# content never change afterwards, and a sent report does not change at all.
# No address is stored, only how many the report went to.
class DailyReport < ApplicationRecord
  # built:   stored; no delivery begun
  # sending: a delivery began and has not ended, or its process died
  # sent:    the server accepted it
  # failed:  the server refused it, or was not reached
  # unknown: a delivery broke off after it began; it may have arrived
  STATUSES = %w[built sending sent failed unknown].freeze
  # Why nothing was tried yet.
  NOT_SENT_REASONS = %w[no_recipient mail_not_configured].freeze
  # A report covers everything since the previous one (owner's open
  # decision, #23); the first, which has none to follow, the hours before.
  FIRST_PERIOD = 24.hours

  attr_readonly :day, :period_start, :period_end, :content

  validates :day, presence: true, uniqueness: true
  validates :period_start, :period_end, presence: true
  validates :status, inclusion: { in: STATUSES }
  validates :not_sent_reason, inclusion: { in: NOT_SENT_REASONS }, allow_nil: true
  validates :attempts, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :period_in_order
  validate :content_is_an_object

  scope :recent, -> { order(day: :desc) }

  STATUSES.each { |name| define_method(:"#{name}?") { status == name } }

  # The latest report of a day before this one, sent or not.
  def self.before(day) = where(day: ...day).order(day: :desc).first

  # Where the report of a day begins: where the previous report's period
  # ended, so that nothing is reported twice and nothing is left out, also
  # after a day without a report. The first begins FIRST_PERIOD before now.
  def self.period_start_for(day, now) = before(day)&.period_end || (now - FIRST_PERIOD)

  def readonly? = persisted? && status_in_database == "sent"

  private

  def period_in_order
    errors.add(:period_end, "must be after the start of the period") if period_start && period_end && period_start >= period_end
  end

  def content_is_an_object
    errors.add(:content, "must be an object") unless content.is_a?(Hash)
  end
end
