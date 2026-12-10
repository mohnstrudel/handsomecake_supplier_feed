# One thing a person decided about a prepared product (Imports::Decisions):
# who, when, what. Written once, never changed.
class ImportDecision < ApplicationRecord
  belongs_to :prepared_product, inverse_of: :decisions

  validates :action, :decided_by, presence: true

  scope :recent, -> { order(id: :desc) }

  def readonly? = persisted?
end
