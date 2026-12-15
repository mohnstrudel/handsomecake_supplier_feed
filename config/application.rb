require_relative "boot"

require "rails"
require "active_model/railtie"
require "active_job/railtie"
require "active_record/railtie"
require "action_controller/railtie"
require "action_mailer/railtie"
require "action_view/railtie"

Bundler.require(*Rails.groups)

# Used by config/environments/production.rb, which runs before autoloading exists.
require_relative "../lib/json_log_formatter"
# The settings read before Rails exists (config/database.yml, config/queue.yml,
# the log level): plain Ruby, read once a process (docs/ARCHITECTURE.md, "Settings").
require_relative "../lib/boot_settings"

module HandsomecakeSupplierFeed
  class Application < Rails::Application
    config.load_defaults 8.1

    config.autoload_lib(ignore: %w[assets tasks json_log_formatter.rb boot_settings.rb])

    config.time_zone = "UTC"
    config.active_record.default_timezone = :utc

    # Background jobs are stored in PostgreSQL (Solid Queue): no Redis. They are
    # run inside Puma or by a separate job process (config/puma.rb, bin/jobs),
    # and a job that was enqueued survives a dyno restart. The intent of an
    # admin action is still stored on the product first
    # (products.refetch_requested_at), so the scheduled synchronisation picks
    # the work up as well.
    config.active_job.queue_adapter = :solid_queue

    config.generators do |generators|
      generators.system_tests = nil
      generators.test_framework :rspec, fixtures: false, view_specs: false, helper_specs: false, routing_specs: false
      generators.helper false
      generators.assets false
    end
  end
end
