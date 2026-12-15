# The wrong passwords of the confirmation of an owner switch (#76; AGENTS.md,
# "Changing the settings"): one row per wrong password, per administrator,
# never changed. FeedSettings::Reauth counts the rows of the last fifteen
# minutes and refuses the sixth attempt before it checks a password. The
# count lives in the database so that every process and dyno sees it and a
# restart does not reset it; a correct password adds nothing and takes
# nothing away. No password, address or IP address is kept.
class CreateReauthFailures < ActiveRecord::Migration[8.1]
  def change
    create_table :reauth_failures do |t|
      t.references :admin_user, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.datetime :created_at, null: false

      t.index [ :admin_user_id, :created_at ]
    end
  end
end
