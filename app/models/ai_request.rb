# One call to a model API, or one answer taken from the result cache instead
# of a call. Written by Ai::Client; the cost is an estimate from the token
# counts the provider reported and the price list.
class AiRequest < ApplicationRecord
  STATUSES = %w[reserved succeeded refused cached failed].freeze
  COST_BASES = %w[usage reservation none].freeze
  # The calls that were sent to the provider and came back: what a count of
  # paid calls counts. A reservation is still running, an answer from the
  # cache was never sent.
  PAID = %w[succeeded refused failed].freeze
  # What a row counts for against a budget: the reservation while the call is
  # running, the estimate once it has finished.
  COMMITTED_SQL = "CASE WHEN status = 'reserved' THEN reserved_cost ELSE COALESCE(estimated_cost, 0) END".freeze

  belongs_to :product, optional: true
  belongs_to :ai_model_price, optional: true

  validates :provider, :model, :purpose, :prompt_version, :started_at, presence: true
  validates :fingerprint, format: { with: /\A[0-9a-f]{64}\z/ }
  validates :status, inclusion: { in: STATUSES }
  validates :cost_basis, inclusion: { in: COST_BASES }
  validates :reserved_cost, numericality: { greater_than_or_equal_to: 0 }
  validates :estimated_cost, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true

  scope :reserved, -> { where(status: "reserved") }
  scope :paid, -> { where(status: PAID) }
  scope :since, ->(time) { where(started_at: time..) }
  scope :for_run, ->(run_key) { where(run_key: run_key) }

  def self.committed_cost = sum(Arel.sql(COMMITTED_SQL))

  def reserved? = status == "reserved"
  def cached? = status == "cached"
  def cost = estimated_cost || BigDecimal("0")
end
