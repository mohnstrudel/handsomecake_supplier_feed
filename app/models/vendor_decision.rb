# A person's word about a vendor of the shop: its products are not this
# supplier's, or they are after all (#51; docs/SHOPIFY.md, "The older
# products and the supplier's catalogue"). Only a person says so, on the
# vendors' page, never the code. Rows are only added, by
# OlderProducts::Decisions: the latest row of a vendor holds, and the rows
# before it are the record of who said what and when.
#
# The vendor is the text the shop writes, compared as written: a vendor
# renamed in the shop is a new one, and its products are compared again.
class VendorDecision < ApplicationRecord
  validates :decided_by, presence: true
  validates :not_suppliers, inclusion: { in: [ true, false ] }

  before_destroy { raise ActiveRecord::ReadOnlyRecord, "A person's word about a vendor is kept for good." }

  def readonly? = persisted?

  # { vendor => the row that holds for it }
  def self.standing = where(id: group(:vendor).select("MAX(id)")).index_by(&:vendor)
end
