# The settings page (#76; docs/ENVIRONMENT.md, docs/ARCHITECTURE.md,
# "Settings"). This migration creates the tables and writes no row: with no
# row the application reads every setting from the environment, as before.
#
# * settings: one row per key that has a value saved on the page. A key is a
#   name of FeedSettings::Registry; the database refuses a key that looks like
#   a secret, which stays in the environment (AGENTS.md, rule 10).
# * setting_changes: what was saved, cleared or taken over, by whom. Rows are
#   only added. A personal value is not kept here (values_kept false).
# * admin_users.owner: who may change an owner switch. Set on the app by a
#   task, never by a page, a seed or a migration; false for everybody here.
class CreateSettings < ActiveRecord::Migration[8.1]
  KEY_IS_A_NAME = "key ~ '^[A-Z][A-Z0-9_]*$'".freeze
  HOLDS_NO_SECRET = "key !~ '(SECRET|TOKEN|PASSWORD|_KEY|CLIENT_ID|USERNAME|DATABASE_URL|ADMIN_EMAIL)'".freeze

  def change
    create_table :settings do |t|
      t.string :key, null: false
      t.text :value, null: false
      # The session's e-mail address of who saved it: stored here, never in a log.
      t.string :saved_by, null: false
      t.timestamps

      t.index :key, unique: true
      t.check_constraint KEY_IS_A_NAME, name: "settings_key_is_a_name"
      t.check_constraint HOLDS_NO_SECRET, name: "settings_hold_no_secret"
    end

    create_table :setting_changes do |t|
      t.string :key, null: false
      t.string :action, null: false
      # The value in effect before and after, and where it came from.
      t.text :old_value
      t.text :new_value
      t.string :source_before
      t.string :source_after
      t.boolean :owner_switch, null: false, default: false
      t.boolean :values_kept, null: false, default: true
      t.string :changed_by, null: false
      t.string :note, limit: 200
      t.datetime :created_at, null: false

      t.index %i[key created_at]
      t.index :created_at, where: "owner_switch", name: "index_setting_changes_of_owner_switches"
      t.check_constraint KEY_IS_A_NAME, name: "setting_changes_key_is_a_name"
      t.check_constraint HOLDS_NO_SECRET, name: "setting_changes_hold_no_secret"
      t.check_constraint "action IN ('saved', 'cleared', 'taken_over')", name: "setting_changes_action_known"
      t.check_constraint "values_kept OR (old_value IS NULL AND new_value IS NULL)", name: "setting_changes_personal_values_not_kept"
      t.check_constraint "(source_before IS NULL OR source_before IN ('page', 'heroku', 'default')) AND " \
                         "(source_after IS NULL OR source_after IN ('page', 'heroku', 'default'))", name: "setting_changes_source_known"
    end

    add_column :admin_users, :owner, :boolean, null: false, default: false
  end
end
