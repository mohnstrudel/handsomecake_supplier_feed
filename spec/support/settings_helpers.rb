# Settings in specs (docs/ENVIRONMENT.md). A spec sets a setting through ENV,
# as before, or through a row of `settings` holding a value the page
# accepts; the table is empty when an example starts (transactional
# fixtures).
#
# save_setting writes the row past FeedSettings::Save, the only writer of
# the application: a spec of what a reader reads sets values in
# combinations the guards of a save would refuse (a pool below the
# threads, another shop's domain), and needs no owner for it. A spec of
# saving calls FeedSettings::Save itself (spec/lib/feed_settings/save_spec.rb).
module SettingsHelpers
  # A value saved on the page: one the page accepts (the model's validation).
  def save_setting(key, value, by: "owner@example.com")
    Setting.where(key: key).delete_all
    Setting.new(key: key, value: value, saved_by: by).validate!
    store_setting_row(key, value, by: by)
  end

  # A saved value a later release no longer accepts: written past the
  # model's validation, as an older release would have left it.
  def store_setting_row(key, value, by: "owner@example.com")
    Setting.insert_all!([ { key: key, value: value, saved_by: by, created_at: Time.current, updated_at: Time.current } ])
  end

  # The environment for the block, put back afterwards.
  def with_environment(values)
    saved = values.keys.to_h { |key| [ key, ENV[key] ] }
    values.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    yield
  ensure
    saved&.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  end

  # The statements a block sends to the table `settings`.
  def settings_queries(&block)
    queries = []
    counter = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('"settings"') && !payload[:cached] }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &block)
    queries
  end

  # An administrator marked as owner, as bin/rails admin:owner leaves one.
  def create_owner(**attributes)
    create(:admin_user, **attributes).tap { |admin| admin.update_column(:owner, true) }
  end

  # A save as an owner on the confirmation page would make it: with the
  # password of the factory (AdminHelpers::ADMIN_PASSWORD).
  def confirmed_save(key, value, owner:, hosts: nil, clear: false, password: AdminHelpers::ADMIN_PASSWORD)
    save = FeedSettings::Save.new(by: owner, hosts: hosts, password: password)
    options = { basis: FeedSettings::Save.basis(key), domain: FeedSettings.shopify_shop_domain }
    clear ? save.clear(key, **options) : save.save(key, value, **options)
  end
end

RSpec.configure { |config| config.include SettingsHelpers }
