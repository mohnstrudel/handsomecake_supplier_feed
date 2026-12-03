class SyncRun < ApplicationRecord
  MODES = %w[incremental initial refresh retry manual].freeze
  STATUSES = %w[running succeeded partial failed blocked interrupted skipped].freeze
  FINISHED_OK = %w[succeeded partial].freeze
  COUNTERS = %i[
    pages_scanned products_discovered products_created products_updated products_unchanged
    products_failed products_deferred requests_count errors_count
  ].freeze
  MAX_ERRORS_RECORDED = 50

  belongs_to :supplier
  has_many :product_changes, dependent: :nullify

  validates :mode, inclusion: { in: MODES }
  validates :status, inclusion: { in: STATUSES }
  validates :started_at, presence: true

  scope :recent, -> { order(started_at: :desc, id: :desc) }
  scope :finished_ok, -> { where(status: FINISHED_OK) }
  scope :unsuccessful, -> { where(status: %w[failed blocked interrupted]) }

  def running? = status == "running"
  def ok? = FINISHED_OK.include?(status)

  def bump(counter, by = 1)
    raise ArgumentError, "unknown counter #{counter}" unless COUNTERS.include?(counter)

    self[counter] += by
  end

  def record_error(scope:, message:, **details)
    self.errors_count += 1
    return if error_summary.size >= MAX_ERRORS_RECORDED

    self.error_summary = error_summary + [ { "scope" => scope.to_s, "message" => message.to_s.truncate(500), "at" => Time.current.utc.iso8601 }.merge(details.compact.stringify_keys) ]
  end

  def finish!(status)
    now = Time.current
    update!(status: status, finished_at: now, duration_ms: ((now - started_at) * 1000).round)
  end
end
