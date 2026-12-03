module Http
  # Applies a supplier's robots.txt to outbound requests.
  #
  # Modes (supplier.configuration["robots_policy"]):
  #
  # * "enforce" (default for every supplier): disallowed URLs are refused with
  #   Http::RobotsDisallowedError before any request is made.
  # * "permission_granted": the operator has recorded explicit permission from
  #   the supplier. Disallow rules are not enforced, but robots.txt is still
  #   fetched so its Crawl-delay is honoured and its verdict stays visible.
  #
  # The robots.txt body is cached on the supplier row (PostgreSQL), never on disk.
  class RobotsPolicy
    Verdict = Data.define(:allowed, :enforced, :matched_agent, :crawl_delay)

    # Statuses with which a supplier refuses us robots.txt itself. That is not
    # read as "no restrictions".
    REFUSED_STATUSES = [ 401, 403, 407, 451 ].freeze
    # A robots.txt that could not be fetched is asked for again soon, so one
    # transient failure does not stand for a whole day.
    FAILURE_TTL = 15.minutes

    def initialize(supplier, fetcher:, user_agent_token: FeedSettings.user_agent_token, ttl: FeedSettings.robots_cache_ttl_seconds)
      @supplier = supplier
      @fetcher = fetcher
      @user_agent_token = user_agent_token
      @ttl = ttl
    end

    def check!(uri)
      return unless governed?(uri)

      verdict = verdict_for(uri)
      return if verdict.allowed || !verdict.enforced

      raise RobotsDisallowedError.new(
        "robots.txt of #{uri.host} disallows #{uri.path} for #{@user_agent_token} " \
        "(matched group: #{verdict.matched_agent || 'none'}). Obtain the supplier's permission and record it " \
        "with the permission_granted robots policy before synchronising.",
        url: uri.to_s
      )
    end

    def verdict_for(uri)
      path = uri.query.present? ? "#{uri.path}?#{uri.query}" : uri.path.to_s
      Verdict.new(
        allowed: robots.allowed?(path.presence || "/", @user_agent_token),
        enforced: !@supplier.robots_permission_granted?,
        matched_agent: robots.matched_agent(@user_agent_token),
        crawl_delay: robots.crawl_delay(@user_agent_token)
      )
    end

    # Seconds to wait between requests to the supplier host.
    def request_interval
      [ @supplier.min_request_interval, robots.crawl_delay(@user_agent_token).to_f ].max
    end

    def robots
      @robots ||= begin
        refresh! if stale?
        build_rules
      end
    end

    def governed?(uri)
      uri.host.to_s.downcase == @supplier.host && uri.path != "/robots.txt"
    end

    private

    def stale?
      fetched_at = @supplier.robots_txt_fetched_at
      return true if fetched_at.nil?

      ttl = fetch_failed? ? [ @ttl.to_i, FAILURE_TTL.to_i ].min : @ttl.to_i
      fetched_at < ttl.seconds.ago
    end

    def fetch_failed?
      status = @supplier.robots_txt_status.to_i
      status.zero? || status == 429 || status >= 500
    end

    def refresh!
      status, body = @fetcher.call(robots_url)
      @supplier.update_columns(robots_txt_status: status, robots_txt_body: body.to_s.byteslice(0, 500_000)&.scrub, robots_txt_fetched_at: Time.current)
      EventLog.info("robots.refreshed", supplier: @supplier.slug, status: status)
    end

    def build_rules
      status = @supplier.robots_txt_status.to_i
      if (200..299).cover?(status) then RobotsTxt.parse(@supplier.robots_txt_body)
      elsif REFUSED_STATUSES.include?(status) then RobotsTxt.disallow_all
      elsif (400..499).cover?(status) && status != 429 then RobotsTxt.allow_all
      else RobotsTxt.disallow_all
      end
    end

    def robots_url
      URI.join(@supplier.base_url, "/robots.txt").to_s
    end
  end
end
