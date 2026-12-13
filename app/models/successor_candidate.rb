# A new in-stock listing that may be the successor of a product in the shop
# whose listing is a closed pre-order, or is gone or shown as discontinued
# (owner, 2026-12-13, on #20 and #68; docs/IMPORT.md, "A successor
# listing"). prepared_product is the product of the shop, successor the
# prepared product of the new listing; product and former_product are the
# two listings. The rule finds a pair (Imports::Successors::Rule), the step
# successor records what the titles and the photos say (evidence, with the
# titles under "title") and, where they do not carry, the model's
# comparison (answer); a person or the code decides (Imports::Decisions). A
# row the rule no longer names lapses.
class SuccessorCandidate < ApplicationRecord
  STATUSES = %w[open joined refused lapsed].freeze
  # What a join rests on: the same title or two kinds of photo evidence the
  # code works out, the model's comparison, or a person's decision.
  CARRIERS = %w[same_title identical_photos similar_photos model person].freeze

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

  # Whether the open proposal keeps the stock of the product of the shop as
  # it is (Stock::Supply): for a pre-order that closed, always (#51 part 1;
  # a row without "known_as" is one); for a listing that was no pre-order,
  # only where the step stored at least one identical or similar pair of
  # photos (owner, 2026-12-13, on #68: "if a photo matches, it is the same
  # figure"). A title alone holds nothing. It reads what the row stores and
  # compares nothing itself.
  def holds_stock?
    Imports::Successors.known_as(basis) == "pre_order" || Imports::Successors.photo_agrees?(evidence)
  end
end
