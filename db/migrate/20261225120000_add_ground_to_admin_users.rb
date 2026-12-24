# The ground of the admin interface (#111; docs/design/README.md, "The
# ground"): each administrator's own choice of Cream, Sage or Mist. It has a
# default, so that a release that does not know the column goes on working.
class AddGroundToAdminUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :admin_users, :ground, :string, null: false, default: "cream"
    add_check_constraint :admin_users, "ground IN ('cream', 'sage', 'mist')", name: "admin_users_ground_known"
  end
end
