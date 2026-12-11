# One thing of the shop a product can refer to, as it was last read
# (Shopify::References). Rows are replaced as a whole by a new reading;
# nothing else writes them. A taxonomy_category row is Shopify's, not the
# shop's: the search for the owner's standard category, read with them.
class ShopReference < ApplicationRecord
  KINDS = %w[location publication locale metafield_definition entry selling_plan_group taxonomy_category].freeze

  validates :kind, inclusion: { in: KINDS }
  validates :shop_id, presence: true, uniqueness: true
  validates :name, :name_key, :read_at, presence: true

  KINDS.each { |name| define_method(:"#{name}?") { kind == name } }
end
