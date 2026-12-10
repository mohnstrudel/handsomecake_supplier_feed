# What activating a draft needs to be recorded (docs/SHOPIFY.md,
# "Activating a draft").
#
# product_status: the status the shop's product had when the push last read
# it, so that the admin interface can say whether the shop has a draft
# without asking the shop.
#
# activate: a dry run a person asked for in the admin interface is one of a
# push or one of an activation. A write needs no such column: it does what
# the dry run it confirms did.
class AddActivationToShopPushes < ActiveRecord::Migration[8.1]
  def change
    add_column :shop_pushes, :product_status, :string
    add_column :shop_push_requests, :activate, :boolean, null: false, default: false
    add_check_constraint :shop_push_requests, "NOT activate OR dry_run", name: "shop_push_requests_a_write_takes_its_kind_from_the_preview"
  end
end
