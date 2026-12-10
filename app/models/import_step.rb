# The state of one step of the preparation of one prepared product.
class ImportStep < ApplicationRecord
  # pending:   not run yet, or its input changed
  # running:   being worked on
  # succeeded: done for input_fingerprint
  # failed:    ended with an error (see error, attempts)
  # blocked:   cannot run now (see blocked_reason); tried again on the next run
  # skipped:   not needed, because an earlier step ended the preparation
  STATUSES = %w[pending running succeeded failed blocked skipped].freeze
  KINDS = %w[review exclusion notes].freeze

  belongs_to :prepared_product, inverse_of: :steps

  validates :name, presence: true, uniqueness: { scope: :prepared_product_id }
  validates :status, inclusion: { in: STATUSES }

  STATUSES.each { |name| define_method(:"#{name}?") { status == name } }

  def details = result.fetch("details", {})

  # The reasons of one kind this step reported: [{ "code", "detail" }, ...]
  def reasons(kind) = Array(result[kind.to_s])
end
