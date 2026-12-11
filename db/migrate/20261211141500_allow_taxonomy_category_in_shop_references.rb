# Shopify's standard product category, read with the shop's references
# (Shopify::References, issue #58): one more kind of row. The check is
# replaced in the migration's transaction, so there is no moment without it;
# no row is changed.
class AllowTaxonomyCategoryInShopReferences < ActiveRecord::Migration[8.1]
  BEFORE = "kind IN ('location', 'publication', 'locale', 'metafield_definition', 'entry', 'selling_plan_group')".freeze
  AFTER = "kind IN ('location', 'publication', 'locale', 'metafield_definition', 'entry', 'selling_plan_group', 'taxonomy_category')".freeze

  def change
    remove_check_constraint :shop_references, BEFORE, name: "shop_references_kind_known"
    add_check_constraint :shop_references, AFTER, name: "shop_references_kind_known"
  end
end
