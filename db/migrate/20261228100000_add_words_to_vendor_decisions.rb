# One word per vendor (#162, pull request 3; docs/SHOPIFY.md, "The older
# products and the supplier's catalogue"): beside "not this supplier's" a
# person can say that the supplier lists nothing of a studio, or which studio
# a vendor is at the supplier.
#
# * word: what the row says. Existing rows get theirs from not_suppliers,
#   which stays and is written as before. It may be empty: until the release
#   is through, the version before this one still writes rows without it, and
#   VendorDecision#word reads such a row by its not_suppliers.
# * known_as: the studio as the catalogue writes it, for that word alone.
# * products: for "nothing_listed", the products the page showed with it
#   ([{ "id", "title" }]). The word holds for these and for no other.
#
# It marks no vendor.
class AddWordsToVendorDecisions < ActiveRecord::Migration[8.1]
  def change
    add_column :vendor_decisions, :word, :string
    add_column :vendor_decisions, :known_as, :string
    add_column :vendor_decisions, :products, :jsonb, null: false, default: []

    reversible do |direction|
      direction.up { execute "UPDATE vendor_decisions SET word = CASE WHEN not_suppliers THEN 'not_suppliers' ELSE 'taken_back' END" }
    end

    add_check_constraint :vendor_decisions, "word IN ('not_suppliers', 'nothing_listed', 'known_as', 'taken_back')", name: "vendor_decisions_word_known"
    add_check_constraint :vendor_decisions, "word IS NULL OR (word = 'not_suppliers') = not_suppliers", name: "vendor_decisions_word_agrees"
    add_check_constraint :vendor_decisions, "(word IS NOT DISTINCT FROM 'known_as') = (known_as IS NOT NULL)", name: "vendor_decisions_known_as_names_a_studio"
    add_check_constraint :vendor_decisions, "jsonb_typeof(products) = 'array' AND (word IS NOT DISTINCT FROM 'nothing_listed') = (products <> '[]'::jsonb)",
                         name: "vendor_decisions_nothing_listed_names_its_products"
  end
end
