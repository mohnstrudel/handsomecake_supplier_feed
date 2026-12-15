module FeedSettings
  # The host check of production (config/environments/production.rb): Rails
  # calls it for every request, for the Host header and for a forwarded host,
  # before the executor runs and before it looks at the exclusion of /up. It
  # reads APP_HOST fresh, so that a saved value holds without a restart,
  # returns its connection and keeps nothing. Every host is allowed while
  # APP_HOST is not set, as before. Where the read fails it takes
  # the environment's value, so that the health check still answers.
  module Hosts
    module_function

    def allowed?(host)
      hosts = list
      return true if hosts.nil?

      hosts.any? && ActionDispatch::HostAuthorization::Permissions.new(hosts).allows?(host)
    end

    # The host names, read once: nil while APP_HOST is not set (every host),
    # and an empty list where it is set but names no host, such as " , ",
    # which refuses every host as it did before the settings page. Only
    # Heroku can hold such a value: the page refuses a list with an empty
    # entry, and a saved value it no longer accepts reads as not set.
    def list
      value = read
      value.to_s.strip.empty? ? nil : FeedSettings.host_names(value)
    end

    # One read, with its connection given back; the environment's value
    # where the table cannot be read.
    def read
      ActiveRecord::Base.connection_pool.with_connection { FeedSettings.raw("APP_HOST") }
    rescue ActiveRecord::ActiveRecordError
      FeedSettings.environment_only { FeedSettings.raw("APP_HOST") }
    end
  end
end
