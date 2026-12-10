# What a push found in the shop and what it would write, so that a person can
# decide about what was found, and a write from the admin interface can rest
# on the dry run the person looked at (docs/SHOPIFY.md, "In the admin
# interface"). Older rows have neither: they were not read for that.
class AddReadingToShopPushes < ActiveRecord::Migration[8.1]
  def change
    # The products of the shop that were found for the prepared product, as
    # Shopify::ExistingProducts gave them; null when the shop was not asked.
    add_column :shop_pushes, :matches, :jsonb
    # Shopify::ProductPlan::Plan#digest of the plan the push started from.
    add_column :shop_pushes, :plan_digest, :string
  end
end
