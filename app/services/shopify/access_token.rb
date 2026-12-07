module Shopify
  # The Admin API access token, from one of two kinds of app:
  #
  # * An app created in the Dev Dashboard has a client ID and a client
  #   secret. A token is requested with them (client credentials grant) and
  #   is valid for 24 hours; asking again gives a new one. This works only
  #   when the app and the shop belong to the same organization.
  # * A custom app created in the shop's admin before Shopify ended that
  #   kind has one permanent token (SHOPIFY_ADMIN_TOKEN).
  #
  # A requested token lives in the memory of the process and nowhere else:
  # not in the database, not in a cache store, not in a log.
  class AccessToken
    Entry = Data.define(:value, :expires_at)

    GRANT = "client_credentials".freeze
    # A token is replaced this long before it expires.
    MARGIN = 10.minutes
    DEFAULT_LIFETIME = 24.hours
    MAX_RESPONSE_BYTES = 20_000

    @entries = {}
    @mutex = Mutex.new

    class << self
      # Forgets every requested token (specs; a changed client secret).
      def reset! = @mutex.synchronize { @entries.clear }

      def fetch_entry(key) = @mutex.synchronize { @entries[key] }
      def store_entry(key, entry) = @mutex.synchronize { @entries[key] = entry }
      def drop_entry(key) = @mutex.synchronize { @entries.delete(key) }
    end

    def initialize(domain: FeedSettings.shopify_shop_domain, static_token: FeedSettings.shopify_admin_token,
                   client_id: FeedSettings.shopify_client_id, client_secret: FeedSettings.shopify_client_secret,
                   http: nil, clock: -> { Time.current })
      @domain = domain
      @static_token = static_token
      @client_id = client_id
      @client_secret = client_secret
      @http = http
      @clock = clock
    end

    def available? = @domain.present? && (@static_token.present? || (@client_id.present? && @client_secret.present?))

    # A permanent token cannot be replaced by asking again.
    def renewable? = @static_token.blank?

    def value
      raise NotConfiguredError, "No Shopify credentials are set." unless available?
      return @static_token if @static_token.present?

      entry = self.class.fetch_entry(key)
      entry = self.class.store_entry(key, request) if entry.nil? || entry.expires_at <= @clock.call
      entry.value
    end

    # Drops the token in memory and requests a new one: after Shopify
    # rejected it although it had not expired by the clock.
    def renew!
      raise AuthenticationError, "The permanent access token was rejected; it cannot be renewed." unless renewable?

      self.class.drop_entry(key)
      value
    end

    private

    def key = [ @domain, @client_id ]

    def http
      @http ||= Http::Client.for_service(hosts: [ @domain ], max_retries: 1, max_response_bytes: MAX_RESPONSE_BYTES)
    end

    def request
      response = http.post_form(
        "https://#{@domain}/admin/oauth/access_token",
        { "grant_type" => GRANT, "client_id" => @client_id, "client_secret" => @client_secret }, headers: { "Accept" => "application/json" }
      )
      data = parse(response.body)
      token = data["access_token"].to_s
      raise AuthenticationError, "Shopify's answer to the token request contains no access token." if token.empty?

      lifetime = data["expires_in"].to_i.positive? ? data["expires_in"].to_i.seconds : DEFAULT_LIFETIME
      EventLog.info("shopify.token", shop: @domain, expires_in: lifetime.to_i, scopes: data["scope"].to_s.split(",").size)
      Entry.new(value: token, expires_at: @clock.call + [ lifetime - MARGIN, 1.minute ].max)
    rescue Http::Error => e
      raise AuthenticationError, refusal(e)
    end

    def parse(body)
      data = JSON.parse(body.to_s)
      data.is_a?(Hash) ? data : {}
    rescue JSON::ParserError
      {}
    end

    # Shopify's reason, without anything that was sent: the secret travels
    # in the request body and must not come back in a message.
    def refusal(error)
      reason = parse(error.body).values_at("error", "error_description").compact.map(&:to_s).join(": ").truncate(200)
      reason = reason.gsub(@client_secret.to_s, "[secret]") if @client_secret.present?
      message = "Shopify issued no access token"
      message += " (HTTP #{error.status})" if error.status
      message += ": #{reason}" if reason.present?
      message += ". The client credentials grant works only for a shop in the same organization as the app, with the app installed." if reason.include?("shop_not_permitted")
      message.end_with?(".") ? message : "#{message}."
    end
  end
end
