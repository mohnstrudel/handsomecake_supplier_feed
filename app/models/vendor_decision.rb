# A person's word about a vendor of the shop (#51, #162; docs/SHOPIFY.md, "The
# older products and the supplier's catalogue"):
#
#   not_suppliers   its products are not this supplier's
#   nothing_listed  the supplier lists nothing of this studio: said of the
#                   products the page showed with it (products)
#   known_as        at the supplier this studio is the one named (known_as),
#                   as the catalogue writes it
#   taken_back      the word before no longer holds
#
# Only a person says so, on the vendors' page, never the code. Rows are only
# added, by OlderProducts::Decisions: the latest row of a vendor holds, and
# the rows before it are the record of who said what and when. What a word
# means for a product is worked out by OlderProducts::Classes.
#
# The vendor is the text the shop writes, compared as written: a vendor
# renamed in the shop is a new one, and its products are compared again.
class VendorDecision < ApplicationRecord
  WORDS = %w[not_suppliers nothing_listed known_as taken_back].freeze

  before_validation { self.not_suppliers = self[:word] == "not_suppliers" if self[:word] }

  validates :decided_by, presence: true
  validates :not_suppliers, inclusion: { in: [ true, false ] }
  validates :word, inclusion: { in: WORDS }
  validates :known_as, presence: true, if: -> { word == "known_as" }
  validates :products, presence: true, if: -> { word == "nothing_listed" }

  before_destroy { raise ActiveRecord::ReadOnlyRecord, "A person's word about a vendor is kept for good." }

  def readonly? = persisted?

  # A row written before #162 says it by not_suppliers alone.
  def word = super || (not_suppliers ? "not_suppliers" : "taken_back")
  def nothing_listed? = word == "nothing_listed"
  def known_as? = word == "known_as"
  def taken_back? = word == "taken_back"

  # Whether the page showed this product when the supplier was said to list nothing of the studio.
  def shown?(shopify_product_id) = products.any? { |product| product["id"] == shopify_product_id }

  # The rows that go on mattering once another word stands: which studios a
  # vendor was ever said to be, and what the supplier was said to list nothing
  # of. The oldest first (OlderProducts::Classes).
  def self.history = where(word: %w[known_as nothing_listed]).order(:id).to_a

  # { vendor => the row that holds for it }
  def self.current = where(id: group(:vendor).select("MAX(id)")).index_by(&:vendor)
end
