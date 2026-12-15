# The settings page's values are read once a web request (FeedSettings::Store,
# FeedSettings::Current). For ActionController::Base and ::API alike; the
# executor resets the set when the request ends. Jobs and tasks are not
# controllers and read fresh.
ActiveSupport.on_load(:action_controller) do
  before_action { FeedSettings::Store.memoize! }
end
