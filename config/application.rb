require_relative "boot"

require "rails"
require "active_model/railtie"
require "active_job/railtie"
require "active_record/railtie"
require "action_controller/railtie"
require "action_view/railtie"

Bundler.require(*Rails.groups)

# Used by config/environments/production.rb, which runs before autoloading exists.
require_relative "../lib/json_log_formatter"

module HandsomecakeSupplierFeed
  class Application < Rails::Application
    config.load_defaults 8.1

    config.autoload_lib(ignore: %w[assets tasks json_log_formatter.rb])

    config.time_zone = "UTC"
    config.active_record.default_timezone = :utc

    # Admin-triggered single-product fetches run on a small in-process thread
    # pool: no Redis and no worker dyno. The intent is stored in PostgreSQL
    # first (products.refetch_requested_at), so work lost to a dyno restart is
    # picked up by the next scheduled synchronisation.
    config.active_job.queue_adapter = :async

    config.generators do |generators|
      generators.system_tests = nil
      generators.test_framework :rspec, fixtures: false, view_specs: false, helper_specs: false, routing_specs: false
      generators.helper false
      generators.assets false
    end
  end
end
