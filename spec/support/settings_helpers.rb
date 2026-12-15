# Settings in specs (docs/ENVIRONMENT.md). A spec sets a setting through ENV,
# as before, or through a row of `settings`, as the settings page would save
# it; the table is empty when an example starts (transactional fixtures).
# Nothing saves on the page in this version, so the rows are written here.
module SettingsHelpers
  # A value saved on the page: one the page accepts.
  def save_setting(key, value, by: "owner@example.com")
    Setting.find_or_initialize_by(key: key).tap { |row| row.update!(value: value, saved_by: by) }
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
end

RSpec.configure { |config| config.include SettingsHelpers }
