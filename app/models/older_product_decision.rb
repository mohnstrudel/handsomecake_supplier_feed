# A person's word about one older product of the shop (#51; docs/SHOPIFY.md,
# "The older products and the supplier's catalogue"):
#
#   card        it is this card of the supplier's catalogue
#   none        it is none of the cards shown: the supplier no longer lists it
#   left_out    it is left out of everything that follows from a class
#   taken_back  the word before is taken back: the code compares again
#
# Rows are only added, by OlderProducts::Decisions: the latest row of a
# product is its word, the rows before it are the record. No code changes or
# removes one. Whether the latest word still holds is worked out each time
# (OlderProducts::Classes): a word about a product whose title was changed
# since, about a card the catalogue no longer shows or shows under another
# title, or given before a card appeared that the person had not seen, puts the product back to "not
# clear", and the row stays as it is.
class OlderProductDecision < ApplicationRecord
  KINDS = %w[card none left_out taken_back].freeze

  belongs_to :supplier, optional: true

  validates :kind, inclusion: { in: KINDS }
  validates :shopify_product_id, format: { with: ShopProduct::ID }
  validates :decided_by, presence: true

  before_destroy { raise ActiveRecord::ReadOnlyRecord, "A person's word about a product is kept for good." }

  KINDS.each { |name| define_method(:"#{name}?") { kind == name } }

  def readonly? = persisted?

  # What a person said where the page showed that the model takes every listing
  # beside a product for another statue (OlderProducts::Classes::Verdict#shown):
  # { "none" => confirmed, "card" => it is one of them, "left_out" => } in
  # products, by the latest word of each; one taken back is not among them.
  def self.after_hint
    hinted = where("candidates @> ?", [ { "model" => "another" } ].to_json).select(:shopify_product_id)
    where(id: where(shopify_product_id: hinted).group(:shopify_product_id).select("MAX(id)")).where.not(kind: "taken_back").group(:kind).count
  end

  # { the shop's ID of a product => its latest row }
  def self.latest = where(id: group(:shopify_product_id).select("MAX(id)")).index_by(&:shopify_product_id)
end
