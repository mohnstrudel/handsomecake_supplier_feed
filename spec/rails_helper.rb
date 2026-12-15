require "spec_helper"
ENV["RAILS_ENV"] ||= "test"

# Tests must not depend on the developer's shell: drop every tuning variable and
# use a fixed API token.
ENV.delete_if do |key, _|
  key.start_with?("SYNC_", "HTTP_", "SCRAPER_", "REFRESH_", "RETRY_", "API_", "FNC_", "ADMIN_", "MCP_", "OAUTH_", "SMTP_", "MAIL_", "IMAGE_", "AI_", "OPENAI_", "BUSINESS_", "IMPORT_", "EXCHANGE_", "SHOPIFY_", "SEAL_", "REPORT_", "DAILY_", "STOCK_") ||
    %w[FEEDS_PUBLIC PRODUCT_MAX_FAILURES NOT_FOUND_THRESHOLD SNAPSHOT_RETENTION_DAYS ROBOTS_CACHE_TTL_SECONDS APP_HOST JOB_THREADS DB_POOL RAILS_MAX_THREADS WEB_CONCURRENCY SOLID_QUEUE_IN_PUMA RAILS_LOG_LEVEL].include?(key)
end
ENV["API_TOKEN"] = "test-api-token-0123456789abcdef"

require_relative "../config/environment"
abort("The Rails environment is running in production mode!") if Rails.env.production?
require "rspec/rails"
require "webmock/rspec"

Rails.root.glob("spec/support/**/*.rb").sort.each { |file| require file }

begin
  ActiveRecord::Migration.maintain_test_schema!
rescue ActiveRecord::PendingMigrationError => e
  abort e.to_s.strip
end

# No spec may reach the network. Supplier pages come from spec/fixtures.
WebMock.disable_net_connect!

RSpec.configure do |config|
  config.fixture_paths = [ Rails.root.join("spec/fixtures") ]
  config.use_transactional_fixtures = true
  config.infer_spec_type_from_file_location!
  config.filter_rails_from_backtrace!

  config.include FactoryBot::Syntax::Methods
  config.include ActiveSupport::Testing::TimeHelpers
  config.include FncHelpers
  config.include ApiHelpers, type: :request
  config.include AdminHelpers, type: :request
  config.include McpHelpers
  config.include AiHelpers
  config.include ShopifyHelpers

  config.before do
    # No real DNS lookups and no real sleeping, ever.
    Http::UrlGuard.default_resolver = ->(_host) { [ NetworkStubs::PUBLIC_ADDRESS ] }
    NetworkStubs.sleeps.clear
    Http::Client.default_sleeper = ->(seconds) { NetworkStubs.sleeps << seconds }
    Rails.cache.clear
    Shopify::AccessToken.reset!
  end
end
