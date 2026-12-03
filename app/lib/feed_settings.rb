# Central, environment-driven settings. Every value has a safe default so the
# application boots without configuration; see docs/ENVIRONMENT.md.
module FeedSettings
  module_function

  DEFAULT_USER_AGENT = "HandsomeCakeSupplierFeed/1.0 (supplier catalog synchronisation)".freeze

  def user_agent
    base = ENV["SCRAPER_USER_AGENT"].presence || DEFAULT_USER_AGENT
    contact = ENV["SCRAPER_CONTACT"].presence
    contact && !base.include?(contact) ? "#{base} (+#{contact})" : base
  end

  # The product token used for robots.txt group matching (text before the first "/").
  def user_agent_token
    user_agent[/\A[^\/\s(]+/] || "HandsomeCakeSupplierFeed"
  end

  def http_open_timeout = float("HTTP_OPEN_TIMEOUT", 10)
  def http_read_timeout = float("HTTP_READ_TIMEOUT", 30)
  def http_max_retries = integer("HTTP_MAX_RETRIES", 3)
  def http_retry_base_delay = float("HTTP_RETRY_BASE_DELAY", 2)
  def http_max_backoff = float("HTTP_MAX_BACKOFF", 60)
  def http_max_retry_after = float("HTTP_MAX_RETRY_AFTER", 120)
  def http_max_response_bytes = integer("HTTP_MAX_RESPONSE_BYTES", 5_000_000)
  def http_max_redirects = integer("HTTP_MAX_REDIRECTS", 3)

  # Fallback delay between requests to one host when a supplier does not configure its own.
  def default_request_interval = float("SYNC_MIN_REQUEST_INTERVAL", 5)

  def sync_initial_pages = integer("SYNC_INITIAL_PAGES", 1)
  def sync_max_pages = integer("SYNC_MAX_PAGES", 10)
  def sync_extra_pages = integer("SYNC_EXTRA_PAGES", 1)
  def sync_boundary_run_length = integer("SYNC_BOUNDARY_RUN_LENGTH", 3)
  def sync_max_runtime_seconds = integer("SYNC_MAX_RUNTIME_SECONDS", 2400)
  def sync_detail_limit = integer("SYNC_DETAIL_LIMIT", 60)
  def refresh_batch_size = integer("REFRESH_BATCH_SIZE", 15)
  def retry_batch_size = integer("RETRY_BATCH_SIZE", 20)
  def product_max_failures = integer("PRODUCT_MAX_FAILURES", 5)
  def not_found_threshold = integer("NOT_FOUND_THRESHOLD", 3)
  def snapshot_retention_days = integer("SNAPSHOT_RETENTION_DAYS", 180)
  def robots_cache_ttl_seconds = integer("ROBOTS_CACHE_TTL_SECONDS", 86_400)

  def feeds_public? = boolean("FEEDS_PUBLIC", false)
  def admin_session_ttl_days = integer("ADMIN_SESSION_TTL_DAYS", 14)

  def api_page_size_default = integer("API_PAGE_SIZE_DEFAULT", 25)
  def api_page_size_max = integer("API_PAGE_SIZE_MAX", 100)

  # API tokens come from the environment only. API_TOKENS allows rotation
  # (comma separated); API_TOKEN is the single initial token.
  def api_tokens
    [ ENV["API_TOKEN"], *ENV["API_TOKENS"].to_s.split(",") ].filter_map { |t| t.to_s.strip.presence }.uniq
  end

  def integer(key, default)
    value = ENV[key].to_s.strip
    value.match?(/\A-?\d+\z/) ? value.to_i : default
  end

  def float(key, default)
    value = ENV[key].to_s.strip
    value.match?(/\A-?\d+(\.\d+)?\z/) ? value.to_f : default.to_f
  end

  def boolean(key, default)
    value = ENV[key].to_s.strip.downcase
    return default if value.empty?

    %w[1 true yes on].include?(value)
  end
end
