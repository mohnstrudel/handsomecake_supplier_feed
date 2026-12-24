# "Push & activate" (#97): one request of a person for the dry run, the
# push and the activation of one product. Such a request is a write; what
# it confirms is the product's latest push as the page showed it, and the
# digest of the plan the page was made of. A write of one kind, as before,
# confirms a dry run and names no digest of its own.
#
# automatic: a dry run nobody clicked for (Shopify::AutoPreview), queued by
# a person's POST about the product. It is told apart from the dry run of
# the button, because only that one lifts a doubt about a write.
class AddPushAndActivateToShopPushRequests < ActiveRecord::Migration[8.1]
  def change
    add_column :shop_push_requests, :combined, :boolean, null: false, default: false
    add_column :shop_push_requests, :plan_digest, :string
    add_column :shop_push_requests, :automatic, :boolean, null: false, default: false
    add_check_constraint :shop_push_requests, "NOT combined OR NOT dry_run", name: "shop_push_requests_push_and_activate_is_a_write"
    add_check_constraint :shop_push_requests, "NOT automatic OR dry_run", name: "shop_push_requests_only_a_dry_run_is_automatic"
    add_check_constraint :shop_push_requests, "combined = (plan_digest IS NOT NULL)", name: "shop_push_requests_push_and_activate_names_its_plan"
  end
end
