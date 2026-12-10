source "https://rubygems.org"

# Heroku installs the Ruby version recorded in Gemfile.lock (RUBY VERSION).
ruby file: ".ruby-version"

gem "rails", "~> 8.1.4", ">= 8.1.4.1"
# The modern asset pipeline for Rails [https://github.com/rails/propshaft]
gem "propshaft"
# PostgreSQL in development, test and production
gem "pg", "~> 1.6"
# Puma 7+ is recommended by Heroku for router keep-alive compatibility
gem "puma", ">= 7.0"
# Use JavaScript with ESM import maps [https://github.com/rails/importmap-rails]
gem "importmap-rails"
# Hotwire
gem "turbo-rails"
gem "stimulus-rails"
# Tailwind CSS via the standalone CLI (no Node.js build step)
gem "tailwindcss-rails"

# Outbound HTTP and HTML parsing for supplier adapters
gem "faraday", "~> 2.12"
gem "nokogiri", "~> 1.18"

# Reading purchase files (bin/rails stock:purchases); no longer a default gem since Ruby 3.4
gem "csv", "~> 3.3"

# Admin authentication (has_secure_password)
gem "bcrypt", "~> 3.1"

# Single-line structured request logs
gem "lograge", "~> 0.14"

# MCP endpoint for AI clients (official SDK of the Model Context Protocol)
gem "mcp", "~> 1.12"
# OAuth 2.1 authorization server that protects the MCP endpoint
gem "doorkeeper", "~> 5.9", ">= 5.9.10"

# Background jobs stored in PostgreSQL: no Redis
gem "solid_queue", "~> 1.7"

# Scaled copies and contact sheets of gallery images for the import layer
# (libvips; loaded only when an image is processed)
gem "ruby-vips", "~> 2.2", require: false

# Windows does not include zoneinfo files, so bundle the tzinfo-data gem
gem "tzinfo-data", platforms: %i[ windows jruby ]

# Reduces boot times through caching; required in config/boot.rb
gem "bootsnap", require: false

group :development, :test do
  gem "debug", platforms: %i[ mri windows ], require: "debug/prelude"
  gem "bundler-audit", require: false
  gem "brakeman", require: false
  gem "rubocop-rails-omakase", require: false
  gem "rspec-rails", "~> 8.0"
  gem "factory_bot_rails", "~> 6.4"
end

group :development do
  gem "web-console"
end

group :test do
  gem "webmock", "~> 3.25"
end
