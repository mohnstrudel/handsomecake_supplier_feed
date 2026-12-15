module FeedSettings
  # The host check of production (config/environments/production.rb): Rails
  # calls it for every request, for the Host header and for a forwarded host,
  # before the executor runs and before it looks at the exclusion of /up. It
  # reads APP_HOST fresh, so that a saved value holds without a restart,
  # returns its connection and keeps nothing. Every host is allowed while the
  # list is empty, as before without APP_HOST. Where the read fails it takes
  # the environment's value, so that the health check still answers.
  module Hosts
    module_function

    def allowed?(host)
      hosts = list
      hosts.empty? || ActionDispatch::HostAuthorization::Permissions.new(hosts).allows?(host)
    end

    def list
      ActiveRecord::Base.connection_pool.with_connection { FeedSettings.app_hosts }
    rescue ActiveRecord::ActiveRecordError
      FeedSettings.environment_only { FeedSettings.app_hosts }
    end
  end
end
