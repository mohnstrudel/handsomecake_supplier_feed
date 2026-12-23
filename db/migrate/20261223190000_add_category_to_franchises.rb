# The category a person files a franchise under on the page "Franchises"
# (#115): one of the shop's own categories, kept with the franchise. It
# gives a product its category and its product type where the shop's own
# products of the franchise do not say (Shopify::ProductPlan#category).
class AddCategoryToFranchises < ActiveRecord::Migration[8.1]
  def change
    add_column :franchises, :category, :string
    add_column :franchises, :category_set_by, :string
    add_column :franchises, :category_set_at, :datetime
  end
end
