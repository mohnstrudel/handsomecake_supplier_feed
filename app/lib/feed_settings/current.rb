module FeedSettings
  # The saved settings of one web request: loaded by the first read, once,
  # and reset by the executor when the request ends, so that one request sees
  # one consistent set and a list page costs one query however often its rows
  # read a setting. Switched on by the controllers' before_action
  # (config/initializers/feed_settings.rb) and by FeedSettings.with_snapshot,
  # never merely because an executor runs: a job reads fresh.
  #
  # overrides: the values FeedSettings::Store.as_if puts in place of the
  # table within its block, to read what a save would leave in effect
  # without writing it.
  class Current < ActiveSupport::CurrentAttributes
    attribute :memo, :values, :overrides
  end
end
