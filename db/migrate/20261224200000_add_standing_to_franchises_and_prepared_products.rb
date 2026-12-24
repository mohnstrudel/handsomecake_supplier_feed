# Main or side (#121; owner, 2026-12-24: "Ja, so eine Einstellung pro
# Franchise finde ich gut."): a person says of each franchise whether it is
# one of the shop's main franchises or a side one, on the page "Franchises",
# and may set one product apart from its franchise.
#
# * franchises.standing: main, side, or nothing. Nothing is "not sorted",
#   which counts as side. With who said it and when, as for the category.
# * prepared_products.standing: main, side, or nothing. Nothing is "as its
#   franchise". A person's word alone (Imports::Decisions#set_standing).
#
# Every row starts with nothing: no migration, seed or task sorts a
# franchise or a product.
class AddStandingToFranchisesAndPreparedProducts < ActiveRecord::Migration[8.1]
  def change
    add_column :franchises, :standing, :string
    add_column :franchises, :standing_set_by, :string
    add_column :franchises, :standing_set_at, :datetime
    add_check_constraint :franchises, "standing IS NULL OR standing IN ('main', 'side')", name: "franchises_standing_known"
    add_check_constraint :franchises, "(standing IS NULL) = (standing_set_by IS NULL) AND (standing IS NULL) = (standing_set_at IS NULL)",
                         name: "franchises_standing_says_who"

    add_column :prepared_products, :standing, :string
    add_check_constraint :prepared_products, "standing IS NULL OR standing IN ('main', 'side')", name: "prepared_products_standing_known"
  end
end
