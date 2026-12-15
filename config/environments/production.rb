require "active_support/core_ext/integer/time"

Rails.application.configure do
  config.enable_reloading = false
  config.eager_load = true
  config.consider_all_requests_local = false
  config.action_controller.perform_caching = true

  # Puma serves precompiled assets directly on Heroku; they are fingerprinted, so cache them hard.
  config.public_file_server.headers = { "cache-control" => "public, max-age=#{1.year.to_i}" }

  # Heroku terminates TLS at its router.
  config.assume_ssl = true
  config.force_ssl = true
  config.ssl_options = { redirect: { exclude: ->(request) { request.path == "/up" } } }

  # Structured logging: one JSON object per line on STDOUT (Heroku Logplex).
  config.log_tags = [ :request_id ]
  logger = ActiveSupport::Logger.new($stdout)
  logger.formatter = JsonLogFormatter.new
  config.logger = ActiveSupport::TaggedLogging.new(logger)
  # Read once when the process starts (lib/boot_settings.rb).
  config.log_level = BootSettings.fetch("RAILS_LOG_LEVEL", "info")
  config.silence_healthcheck_path = "/up"

  config.lograge.enabled = true
  config.lograge.formatter = Lograge::Formatters::Json.new
  # Request summaries carry no parameters and no query string, so nothing a
  # client sends by mistake (a token in the URL, a password) reaches the log.
  config.lograge.base_controller_class = [ "ActionController::Base", "ActionController::API" ]
  config.lograge.custom_payload { |controller| { remote_ip: controller.request.remote_ip } }
  config.lograge.custom_options = ->(_event) { { event: "http.server" } }

  # Needed by Rails' rate limiting (login and API). Per dyno, which is enough here.
  config.cache_store = :memory_store, { size: 16 * 1024 * 1024 }

  config.active_support.report_deprecations = false
  config.i18n.fallbacks = true
  config.active_record.dump_schema_after_migration = false
  config.active_record.attributes_for_inspect = [ :id ]

  # DNS-rebinding protection: the host names in APP_HOST, read at every
  # request (FeedSettings::Hosts), so that a value saved on the settings page
  # holds without a restart. Every host is allowed while APP_HOST names none.
  # Rails asks the lambda before it looks at the exclusion, so the health
  # check costs one small read, and still answers when that read fails.
  config.hosts = [ ->(host) { FeedSettings::Hosts.allowed?(host) } ]
  config.host_authorization = { exclude: ->(request) { request.path == "/up" } }
end
