module FeedSettings
  # The changes of settings (table setting_changes), as the settings page and
  # the daily report read them: one reader. An entry names the setting, what
  # was done, the values in effect before and after with their sources, and
  # when; never who (the settings page shows that from the row itself), and
  # never a personal value (the row does not keep one).
  module History
    LIST = 30

    module_function

    # The changes of owner switches, newest first, within the period where one is given.
    def owner_switches(period = nil, limit: LIST) = owner_scope(period).order(created_at: :desc, id: :desc).limit(limit).map { |change| entry(change) }

    def owner_switch_count(period = nil) = owner_scope(period).count

    # The changes of one setting, newest first, as rows (for the settings page).
    def of(key) = SettingChange.where(key: key).order(created_at: :desc, id: :desc)

    # The keys whose saved value is no longer accepted: their default holds.
    def invalid_keys = Registry.movable.select { |definition| FeedSettings.source(definition.key) == :page_invalid }.map(&:key)

    def entry(change)
      definition = Registry[change.key]
      {
        "key" => change.key, "label" => definition&.label, "action" => change.action, "values_kept" => change.values_kept,
        "old_value" => change.old_value, "new_value" => change.new_value, "source_before" => change.source_before,
        "source_after" => change.source_after, "at" => change.created_at.utc.iso8601
      }
    end

    def owner_scope(period)
      scope = SettingChange.where(owner_switch: true)
      period ? scope.where(created_at: period) : scope
    end
  end
end
