class CreateAdminUsersAndSessions < ActiveRecord::Migration[8.1]
  def change
    create_table :admin_users do |t|
      t.string :email, null: false
      t.string :password_digest, null: false
      t.datetime :last_sign_in_at
      t.timestamps
    end

    add_index :admin_users, "lower(email)", unique: true, name: "index_admin_users_on_lower_email"

    create_table :admin_sessions do |t|
      t.references :admin_user, null: false, foreign_key: { on_delete: :cascade }
      t.string :ip_address
      t.string :user_agent
      t.datetime :last_active_at, null: false
      t.timestamps
    end
  end
end
