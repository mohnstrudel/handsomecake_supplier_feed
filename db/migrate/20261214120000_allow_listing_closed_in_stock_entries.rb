# A listing that closed or is gone gives the owner's own units, otherwise 0,
# like one that sold out (owner, 2026-12-11, confirmed 2026-12-13; issue
# #51): the maintenance run writes it, and the ledger needs the reason. The
# check is replaced in the migration's transaction, so there is no moment
# without it; no row is changed, and the old code, which still serves
# requests during the release phase, writes none of the new reason.
#
# The person's word that such a listing is sold out is no longer needed.
# Its two columns on prepared_products are not dropped here: the code that
# serves requests while the release phase migrates still reads them and
# names them in every insert. The model ignores them now
# (PreparedProduct.ignored_columns), and a later release drops them.
class AllowListingClosedInStockEntries < ActiveRecord::Migration[8.1]
  BEFORE = "reason IN ('starting_stock', 'refill', 'cut_back', 'sold_out', 'own_goods', 'take_over')".freeze
  AFTER = "reason IN ('starting_stock', 'refill', 'cut_back', 'sold_out', 'listing_closed', 'own_goods', 'take_over')".freeze

  def change
    remove_check_constraint :stock_entries, BEFORE, name: "stock_entries_reason_known"
    add_check_constraint :stock_entries, AFTER, name: "stock_entries_reason_known"
  end
end
