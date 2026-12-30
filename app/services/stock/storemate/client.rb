module Stock
  module Storemate
    # The one way the application talks to StoreMate (#21; docs/SHOPIFY.md,
    # "StoreMate over its API").
    #
    # * One request: a GET of the full list of units, through
    #   Http::Client.for_service with the host of STOREMATE_API_HOST as the
    #   only one (AGENTS.md, rule 6). No redirect is followed.
    # * The token travels in the Authorization header and nowhere else.
    # * A failure is one of Refused's sentences: no address, no token, nothing
    #   of the body, and no cause that has one of them.
    class Client
      USER_AGENT = "HandsomeCakeSupplierFeed/1.0".freeze
      # To be set anew from the first real answer (#21).
      MAX_RESPONSE_BYTES = 20_000_000
      READ_TIMEOUT = 60
      # A reading that fails is made again an hour later: one more try is enough.
      MAX_RETRIES = 1
      MAX_RETRY_AFTER = 30

      def initialize(host: FeedSettings.storemate_api_host, token: FeedSettings.storemate_api_token, max_response_bytes: MAX_RESPONSE_BYTES, read_timeout: READ_TIMEOUT)
        @host = host
        @token = token
        @max_response_bytes = max_response_bytes
        @read_timeout = read_timeout
      end

      # The settings a request lacks, by name.
      def missing = { "STOREMATE_API_HOST" => @host, "STOREMATE_API_TOKEN" => @token }.select { |_, value| value.blank? }.keys

      # The answer as parsed JSON, for Answer.
      def purchased_units
        raise Refused.new("not_configured", "StoreMate is not configured: #{missing.to_sentence} not set.") if missing.any?

        parse(fetch)
      end

      private

      def http
        @http ||= Http::Client.for_service(hosts: [ @host ], max_response_bytes: @max_response_bytes, read_timeout: @read_timeout, user_agent: USER_AGENT,
                                           max_retries: MAX_RETRIES, max_retry_after: MAX_RETRY_AFTER)
      end

      # As bytes: a text of up to 20 MB would be copied twice on its way.
      def fetch
        response = http.get_binary("https://#{@host}#{Format::PATH}", headers: { "Authorization" => "Bearer #{@token}", "Accept" => "application/json" })
        refuse("status", "StoreMate answered HTTP #{response.status}.") unless response.status == 200

        response.body
      rescue Http::BlockedError => e
        refuse("no_access", "StoreMate refused the token (HTTP #{e.status}). It was not tried again.")
      rescue Http::StatusError, Http::RateLimitedError => e
        refuse("status", "StoreMate answered HTTP #{e.status}.")
      rescue Http::TooManyRedirectsError
        refuse("redirect", "StoreMate answered with a redirect. None is followed.")
      rescue Http::ResponseTooLargeError
        refuse("too_large", "StoreMate's answer is larger than #{@max_response_bytes.to_fs(:delimited)} bytes.")
      rescue Http::UnsafeUrlError
        refuse("host", "The host of STOREMATE_API_HOST cannot be asked: it has no public address.")
      rescue Http::Error => e
        refuse("no_answer", "No answer came from StoreMate (#{e.class.name.demodulize}).")
      end

      # A parser's message quotes what it read: it goes no further.
      def parse(body)
        text = body.force_encoding(Encoding::UTF_8)
        refuse("not_json", "StoreMate's answer is not JSON.") unless text.valid_encoding?

        JSON.parse(text, freeze: true)
      rescue JSON::ParserError
        refuse("not_json", "StoreMate's answer is not JSON.")
      end

      def refuse(code, message) = raise(Refused.new(code, message), cause: nil)
    end
  end
end
