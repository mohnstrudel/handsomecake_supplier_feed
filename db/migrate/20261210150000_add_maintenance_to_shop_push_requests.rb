# A dry run a person asks for in the admin interface is one of a push, of
# an activation, or of a maintenance run (docs/SHOPIFY.md, "Stock"). As
# with an activation, a write needs no column of its own: it does what the
# dry run it confirms did.
class AddMaintenanceToShopPushRequests < ActiveRecord::Migration[8.1]
  def change
    add_column :shop_push_requests, :maintain, :boolean, null: false, default: false
    add_check_constraint :shop_push_requests, "NOT maintain OR dry_run", name: "shop_push_requests_maintenance_takes_its_kind_from_preview"
    add_check_constraint :shop_push_requests, "NOT (maintain AND activate)", name: "shop_push_requests_one_kind_of_run"
  end
end
