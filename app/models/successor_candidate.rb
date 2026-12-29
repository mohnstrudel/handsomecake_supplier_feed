# A new in-stock listing that may be the successor of a product in the shop
# whose listing is a closed pre-order, or is gone or shown as discontinued
# (owner, 2026-12-13, on #20 and #68; docs/IMPORT.md, "A successor
# listing"). prepared_product is the product of the shop, successor the
# prepared product of the new listing; product and former_product are the
# two listings. The rule finds a pair (Imports::Successors::Rule), the step
# successor records what the titles and the photos say (evidence, with the
# titles under "title") and, where they do not carry, the model's
# comparison (answer); a person or the code decides (Imports::Decisions).
#
# An open row that no longer stands lapses, with a reason and its time
# (#71; owner, 2026-12-14): a person paused or excluded either listing, the
# new listing is gone, excluded or in the shop, the product of the shop
# lost its link or reads another listing, another proposal of either was
# joined, or the rule no longer names the pair. Imports::Successors::Lapse
# alone writes it, logged on both products; a lapse never deletes a row.
# Only the step successor opens a lapsed row again, where the rule names
# the pair; no decision does.
class SuccessorCandidate < ApplicationRecord
  STATUSES = %w[open joined refused lapsed].freeze
  # Why an open row lapsed (Imports::Successors::Lapse; docs/IMPORT.md, "When
  # a proposal lapses"). A row that lapsed before #71 has none.
  LAPSE_REASONS = %w[
    listing_paused listing_excluded product_paused product_excluded listing_in_shop product_unlinked product_listing_changed
    another_joined listing_gone listing_ruled_out no_longer_candidate
  ].freeze
  # What a join rests on: the same title or two kinds of photo evidence the
  # code works out, the model's comparison, or a person's decision.
  CARRIERS = %w[same_title identical_photos similar_photos model person].freeze

  belongs_to :prepared_product, inverse_of: :successor_candidates
  belongs_to :successor, class_name: "PreparedProduct", inverse_of: :predecessor_candidates
  belongs_to :product, optional: true
  belongs_to :former_product, class_name: "Product", optional: true

  validates :status, inclusion: { in: STATUSES }
  validates :carried_by, inclusion: { in: CARRIERS }, allow_nil: true
  validates :lapse_reason, inclusion: { in: LAPSE_REASONS }, allow_nil: true
  validates :successor_id, uniqueness: { scope: :prepared_product_id }

  scope :open, -> { where(status: "open") }
  # The rows the prepared product is a side of.
  scope :of, ->(prepared) { where(prepared_product_id: prepared.id).or(where(successor_id: prepared.id)) }

  STATUSES.each { |name| define_method(:"#{name}?") { status == name } }

  # Whether the open proposal keeps the stock of the product of the shop as
  # it is (Stock::Supply): for a pre-order that closed, always (#51 part 1;
  # a row without "known_as" is one); for a listing that was no pre-order,
  # only where the step stored at least one identical or similar pair of
  # photos (owner, 2026-12-13, on #68: "if a photo matches, it is the same
  # figure"). A title alone holds nothing. A pair without one pair of
  # variants is proposed for a product taken in for its stock alone (#170);
  # any other product would have no proposal, and its stock would follow the
  # rule. Such a one holds only where the title carries or a photo agrees. It
  # reads what the row stores and compares nothing itself.
  def holds_stock?
    return true if Imports::Successors.photo_agrees?(evidence)

    pre_order? && (basis.to_h["pairs"] != [] || Imports::Successors.title_state(evidence) == "same")
  end

  # How the old listing is known: a row without a word on it is a pre-order's.
  def pre_order? = Imports::Successors.known_as(basis) == "pre_order"
end
