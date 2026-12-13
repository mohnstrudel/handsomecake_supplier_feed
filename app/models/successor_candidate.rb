# A new in-stock listing that may be the successor of a closed pre-order of
# a product in the shop (owner, 2026-12-13; docs/IMPORT.md, "A successor
# listing"). prepared_product is the product of the shop, successor the
# prepared product of the new listing; product and former_product are the
# two listings. The rule finds a pair (Imports::Successors::Rule), the step
# successor records what the photos say (evidence) and, where they do not
# carry, the model's comparison (answer); a person or the code decides
# (Imports::Decisions). A row the rule no longer names lapses.
class SuccessorCandidate < ApplicationRecord
  STATUSES = %w[open joined refused lapsed].freeze
  # What a join rests on: two kinds of photo evidence the code works out,
  # the model's comparison, or a person's decision.
  CARRIERS = %w[identical_photos similar_photos model person].freeze

  belongs_to :prepared_product, inverse_of: :successor_candidates
  belongs_to :successor, class_name: "PreparedProduct", inverse_of: :predecessor_candidates
  belongs_to :product, optional: true
  belongs_to :former_product, class_name: "Product", optional: true

  validates :status, inclusion: { in: STATUSES }
  validates :carried_by, inclusion: { in: CARRIERS }, allow_nil: true
  validates :successor_id, uniqueness: { scope: :prepared_product_id }

  scope :open, -> { where(status: "open") }
  # The rows the prepared product is a side of.
  scope :of, ->(prepared) { where(prepared_product_id: prepared.id).or(where(successor_id: prepared.id)) }

  STATUSES.each { |name| define_method(:"#{name}?") { status == name } }

  # The side of the pair that is not this prepared product.
  def other_side(prepared) = prepared.id == prepared_product_id ? successor : prepared_product
  def side?(prepared) = [ prepared_product_id, successor_id ].include?(prepared&.id)
end
