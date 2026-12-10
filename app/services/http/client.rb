require "faraday"
require "time"

module Http
  # The only way the application talks to the network: supplier sites through
  # .for_supplier, the APIs it is a customer of through .for_service.
  #
  # Per request: validate the URL (SSRF guard, allow-list), apply the robots.txt
  # policy, wait for the host's rate-limit slot, perform the request with a hard
  # response-size limit, classify the result, and retry transient failures with
  # exponential backoff while honouring Retry-After. Redirects are followed
  # manually so that every hop is validated again.
  #
  # Access refusals (401/403/451, CAPTCHA or bot challenges) raise
  # Http::BlockedError immediately. They are reported, never worked around.
  class Client
    REDIRECT_STATUSES = [ 301, 302, 303, 307, 308 ].freeze
    RETRYABLE_STATUSES = [ 408, 425, 500, 502, 503, 504 ].freeze
    BLOCKED_STATUSES = [ 401, 403, 407, 451 ].freeze
    NOT_FOUND_STATUSES = [ 404, 410 ].freeze
    CHALLENGE_STATUSES = [ 403, 429, 503 ].freeze
    CHALLENGE_MARKERS = [
      "just a moment", "cf-chl", "challenge-platform", "attention required", "captcha",
      "are you a human", "verify you are human", "access denied"
    ].freeze

    class << self
      # Replaceable in tests so that no spec ever really sleeps.
      attr_writer :default_sleeper

      def default_sleeper
        @default_sleeper ||= ->(seconds) { sleep(seconds) }
      end

      def for_supplier(supplier, on_request: nil, **overrides)
        client = new(guard: UrlGuard.new(allowed_hosts: supplier.allowed_hosts), on_request: on_request, **overrides)
        robots = RobotsPolicy.new(
          supplier,
          fetcher: ->(url) { client.fetch_robots(url, interval: supplier.min_request_interval) }
        )
        asset_interval = supplier.setting("asset_request_interval_seconds", 0.5).to_f
        client.robots = robots
        client.interval_for = ->(host) { host == supplier.host ? robots.request_interval : asset_interval }
        client
      end

      # A client for an API the application is a customer of (not a supplier
      # site). The allow-list and the SSRF guard apply as for suppliers. There
      # is no robots.txt for an API, a redirect is refused so that a credential
      # header can never follow one, and the bot-challenge heuristics are off:
      # an API error body is JSON for the caller, not a page to be judged.
      def for_service(hosts:, interval: 0, on_request: nil, **overrides)
        new(
          guard: UrlGuard.new(allowed_hosts: hosts), interval_for: ->(_host) { interval }, on_request: on_request,
          max_redirects: 0, detect_challenges: false, **overrides
        )
      end
    end

    attr_accessor :robots, :interval_for
    attr_reader :user_agent

    def initialize(guard:, robots: nil, interval_for: nil, throttle: nil, sleeper: nil, on_request: nil,
                   user_agent: FeedSettings.user_agent,
                   open_timeout: FeedSettings.http_open_timeout,
                   read_timeout: FeedSettings.http_read_timeout,
                   max_retries: FeedSettings.http_max_retries,
                   retry_base_delay: FeedSettings.http_retry_base_delay,
                   max_backoff: FeedSettings.http_max_backoff,
                   max_retry_after: FeedSettings.http_max_retry_after,
                   max_response_bytes: FeedSettings.http_max_response_bytes,
                   max_redirects: FeedSettings.http_max_redirects,
                   detect_challenges: true,
                   random: Random.new)
      @guard = guard
      @robots = robots
      @interval_for = interval_for || ->(_host) { 0 }
      @sleeper = sleeper || self.class.default_sleeper
      @throttle = throttle || Throttle.new(sleeper: @sleeper)
      @on_request = on_request
      @user_agent = user_agent
      @open_timeout = open_timeout
      @read_timeout = read_timeout
      @max_retries = max_retries
      @retry_base_delay = retry_base_delay
      @max_backoff = max_backoff
      @max_retry_after = max_retry_after
      @max_response_bytes = max_response_bytes
      @max_redirects = max_redirects
      @detect_challenges = detect_challenges
      @random = random
    end

    def get(url, headers: {})
      perform(:get, url, headers: headers)
    end

    def head(url, headers: {})
      perform(:head, url, headers: headers)
    end

    def post_form(url, params, headers: {})
      body = URI.encode_www_form(params)
      perform(:post, url, body: body, headers: { "Content-Type" => "application/x-www-form-urlencoded" }.merge(headers))
    end

    def post_json(url, payload, headers: {})
      perform(:post, url, body: JSON.generate(payload), headers: { "Content-Type" => "application/json", "Accept" => "application/json" }.merge(headers))
    end

    def put_json(url, payload, headers: {})
      perform(:put, url, body: JSON.generate(payload), headers: { "Content-Type" => "application/json", "Accept" => "application/json" }.merge(headers))
    end

    # Fetches a file. The body comes back as the bytes the server sent
    # (ASCII-8BIT), where #get returns text. max_bytes replaces the client's
    # response-size limit for this one request.
    def get_binary(url, headers: {}, max_bytes: nil)
      perform(:get, url, headers: { "Accept" => "*/*" }.merge(headers), binary: true, max_bytes: max_bytes)
    end

    # Returns [status, body] and never raises for HTTP-level problems, because the
    # robots policy has to interpret "missing" and "unreachable" itself.
    def fetch_robots(url, interval: nil)
      response = perform(:get, url, headers: { "Accept" => "text/plain,*/*;q=0.1" }, check_robots: false, interval: interval)
      [ response.status, response.body ]
    rescue BlockedError, StatusError, RateLimitedError => e
      [ e.status || 599, "" ]
    rescue RequestFailedError, TooManyRedirectsError, ResponseTooLargeError
      [ 599, "" ]
    end

    private

    def perform(method, url, headers: {}, body: nil, check_robots: true, interval: nil, binary: false, max_bytes: nil)
      current = url.to_s
      redirects = 0

      loop do
        target = @guard.validate!(current)
        @robots&.check!(target.uri) if check_robots

        response = with_retries(method, target, headers: headers, body: body, interval: interval, binary: binary, max_bytes: max_bytes)
        return response.with(redirects: redirects) unless REDIRECT_STATUSES.include?(response.status)

        unless %i[get head].include?(method)
          raise StatusError.new("Unexpected redirect (HTTP #{response.status}) for #{method.to_s.upcase} #{current}", url: current, status: response.status)
        end

        location = response.header("location").to_s
        raise StatusError.new("Redirect without Location header from #{current}", url: current, status: response.status) if location.empty?

        redirects += 1
        raise TooManyRedirectsError.new("More than #{@max_redirects} redirects starting at #{url}", url: url.to_s) if redirects > @max_redirects

        current = redirect_target(target.uri, location, status: response.status)
      end
    end

    def redirect_target(from, location, status:)
      URI.join(from.to_s, location).to_s
    rescue URI::InvalidURIError
      raise StatusError.new("#{from} redirects (HTTP #{status}) to a Location that is not a valid URL", url: from.to_s, status: status)
    end

    def with_retries(method, target, headers:, body:, interval:, binary:, max_bytes:)
      url = target.uri.to_s
      attempt = 0

      loop do
        attempt += 1
        @throttle.wait!(target.uri.host, interval || @interval_for.call(target.uri.host.to_s.downcase))

        begin
          response = timed_request(method, target, headers: headers, body: body, attempt: attempt, binary: binary, max_bytes: max_bytes)
        rescue Faraday::TimeoutError, Faraday::ConnectionFailed => e
          if attempt > @max_retries
            raise RequestFailedError.new("#{method.to_s.upcase} #{url} failed after #{attempt} attempts: #{e.class.name.demodulize}: #{e.message}", url: url)
          end

          pause(backoff(attempt), url: url, attempt: attempt, reason: e.class.name.demodulize)
          next
        rescue Faraday::SSLError => e
          raise RequestFailedError.new("TLS failure for #{url}: #{e.message}", url: url)
        end

        case classify(response)
        when :ok, :redirect
          return response
        when :not_found
          raise NotFoundError.new("#{url} returned HTTP #{response.status}", url: url, status: response.status, body: response.body)
        when :blocked
          raise BlockedError.new(blocked_message(target, response), url: url, status: response.status, body: response.body)
        when :rate_limited, :retryable
          delay = retry_delay(response, attempt)
          exhausted = attempt > @max_retries || delay.nil?
          if exhausted && response.status == 429
            raise RateLimitedError.new("#{url} is rate limiting requests (HTTP 429)", url: url, status: 429, body: response.body, retry_after: retry_after(response))
          elsif exhausted
            raise StatusError.new("#{url} returned HTTP #{response.status} after #{attempt} attempts", url: url, status: response.status, body: response.body)
          end

          pause(delay, url: url, attempt: attempt, reason: "HTTP #{response.status}")
        else
          raise StatusError.new("#{url} returned unexpected HTTP #{response.status}", url: url, status: response.status, body: response.body)
        end
      end
    end

    def timed_request(method, target, headers:, body:, attempt:, binary:, max_bytes:)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      @on_request&.call(method: method, url: target.uri.to_s)
      response = raw_request(method, target, headers: headers, body: body, binary: binary, max_bytes: max_bytes)
      log_request(method, target, response.status, started, attempt, response.body.bytesize)
      response
    rescue Faraday::Error, ResponseTooLargeError => e
      log_request(method, target, nil, started, attempt, 0, error: e.class.name)
      raise
    end

    def raw_request(method, target, headers:, body:, binary:, max_bytes:)
      buffer = +"".b
      limit = max_bytes || @max_response_bytes
      url = target.uri.to_s

      response = connection.run_request(method, url, body, default_headers.merge(headers)) do |request|
        request.options.context = { pinned_address: target.address }
        next if method == :head

        request.options.on_data = proc do |chunk, received_bytes, _env|
          if received_bytes > limit
            raise ResponseTooLargeError.new("Response from #{url} exceeds #{limit} bytes", url: url)
          end

          buffer << chunk
        end
      end

      response_headers = response.headers.to_h.transform_keys { |key| key.to_s.downcase }
      content = binary ? buffer : decode(buffer, response_headers["content-type"])
      Response.new(status: response.status, headers: response_headers, body: content, url: url, redirects: 0)
    end

    def connection
      @connection ||= Faraday.new(request: { open_timeout: @open_timeout, timeout: @read_timeout }) do |faraday|
        faraday.adapter PinnedNetHttpAdapter
      end
    end

    def default_headers
      { "User-Agent" => @user_agent, "Accept" => "text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.5", "Accept-Language" => "en" }
    end

    def classify(response)
      status = response.status
      return :blocked if challenge?(response)
      return :ok if (200..299).cover?(status)
      return :redirect if REDIRECT_STATUSES.include?(status)
      return :not_found if NOT_FOUND_STATUSES.include?(status)
      return :blocked if BLOCKED_STATUSES.include?(status)
      return :rate_limited if status == 429
      return :retryable if RETRYABLE_STATUSES.include?(status)

      :error
    end

    def challenge?(response)
      return false unless @detect_challenges
      return true if response.header("cf-mitigated").to_s.downcase.include?("challenge")
      return false unless CHALLENGE_STATUSES.include?(response.status)

      sample = response.body.to_s[0, 20_000].downcase
      CHALLENGE_MARKERS.any? { |marker| sample.include?(marker) }
    end

    def blocked_message(target, response)
      kind = challenge?(response) ? "a bot challenge / CAPTCHA" : "HTTP #{response.status}"
      "#{target.uri.host} refused automated access with #{kind} for #{target.uri.path}. " \
        "The request was not retried and no attempt was made to bypass the restriction."
    end

    # nil means "do not retry": the server asked for a longer pause than we are willing to hold a run open for.
    def retry_delay(response, attempt)
      requested = retry_after(response)
      return nil if requested && requested > @max_retry_after

      [ backoff(attempt), requested.to_f ].max
    end

    def retry_after(response)
      value = response.header("retry-after").to_s.strip
      return nil if value.empty?
      return value.to_f if value.match?(/\A\d+(\.\d+)?\z/)

      [ Time.httpdate(value) - Time.now, 0 ].max
    rescue ArgumentError
      nil
    end

    def backoff(attempt)
      base = [ @retry_base_delay * (2**(attempt - 1)), @max_backoff ].min
      base + (base * 0.25 * @random.rand)
    end

    def pause(seconds, url:, attempt:, reason:)
      EventLog.warn("http.retry", host: URI(url).host, attempt: attempt, wait_seconds: seconds.round(2), reason: reason)
      @sleeper.call(seconds)
    end

    def decode(body, content_type)
      charset = content_type.to_s[/charset=["']?([^;"'\s]+)/i, 1]
      encoding = begin
        charset ? Encoding.find(charset) : Encoding::UTF_8
      rescue ArgumentError
        Encoding::UTF_8
      end
      text = body.dup.force_encoding(encoding)
      encoding == Encoding::UTF_8 ? text.scrub : text.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
    end

    def log_request(method, target, status, started, attempt, bytes, error: nil)
      EventLog.info(
        "http.request",
        method: method.to_s.upcase, host: target.uri.host, path: target.uri.path, status: status,
        duration_ms: ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round,
        attempt: attempt, bytes: bytes, error: error
      )
    end
  end
end
