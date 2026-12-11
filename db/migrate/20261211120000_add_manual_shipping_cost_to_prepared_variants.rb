# From 1000 USD on the price rules name no shipping: a person enters it, and
# the cost per item is the purchase price plus that shipping (owner,
# 2026-12-11, #48).
#
# What a person entered is a column of its own, beside the shipping the
# stored calculation used: a person's value is never overwritten by a tier,
# and the record says which shipping the cost (and a calculated price)
# rests on. Every shipping stored so far came from a tier of the rules.
class AddManualShippingCostToPreparedVariants < ActiveRecord::Migration[8.1]
  def change
    add_column :prepared_variants, :manual_shipping_cost_eur, :decimal, precision: 10, scale: 2
    add_column :prepared_variants, :shipping_cost_basis, :string
    add_check_constraint :prepared_variants, "manual_shipping_cost_eur IS NULL OR manual_shipping_cost_eur >= 0", name: "prepared_variants_manual_shipping_not_negative"
    add_check_constraint :prepared_variants, "shipping_cost_basis IS NULL OR shipping_cost_basis IN ('rules', 'manual')", name: "prepared_variants_shipping_basis_known"

    reversible { |direction| direction.up { execute "UPDATE prepared_variants SET shipping_cost_basis = 'rules' WHERE shipping_cost_eur IS NOT NULL" } }
    add_check_constraint :prepared_variants, "(shipping_cost_eur IS NULL) = (shipping_cost_basis IS NULL)", name: "prepared_variants_shipping_has_a_basis"
  end
end
