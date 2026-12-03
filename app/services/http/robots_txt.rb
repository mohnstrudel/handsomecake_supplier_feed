module Http
  # Minimal RFC 9309 robots.txt parser: user-agent groups, Allow/Disallow with
  # `*` and `$`, longest-match precedence (Allow wins ties) and Crawl-delay.
  class RobotsTxt
    Rule = Data.define(:allow, :pattern, :regexp)
    Group = Struct.new(:agents, :rules, :crawl_delay)

    attr_reader :groups

    def self.parse(body)
      new(body.to_s)
    end

    # A robots.txt that could not be found places no restrictions (RFC 9309 §2.3.1.3).
    def self.allow_all = new("")
    # An unreachable robots.txt must be treated as "disallow everything" (§2.3.1.4).
    def self.disallow_all = new("User-agent: *\nDisallow: /\n")

    def initialize(body)
      # A UTF-8 byte order mark would otherwise hide the first User-agent line.
      text = body.to_s.dup.force_encoding(Encoding::UTF_8).scrub.delete_prefix("\uFEFF")
      @groups = parse_groups(text)
    end

    def allowed?(path, user_agent_token)
      path = normalize_path(path)
      return true if path == "/robots.txt"

      rules = rules_for(user_agent_token)
      matches = rules.select { |rule| rule.regexp.match?(path) }
      return true if matches.empty?

      best = matches.max_by { |rule| [ rule.pattern.length, rule.allow ? 1 : 0 ] }
      best.allow
    end

    def crawl_delay(user_agent_token)
      groups_for(user_agent_token).filter_map(&:crawl_delay).max
    end

    # The user-agent line our token is governed by ("*" when only the wildcard
    # group applies). RFC 9309 §2.2.1: the product token is matched as a whole,
    # case-insensitively. A group for "Feed" does not speak for "SupplierFeed".
    def matched_agent(user_agent_token)
      token = user_agent_token.to_s.downcase
      specific = groups.flat_map(&:agents).find { |agent| agent != "*" && agent == token }
      specific || (groups.any? { |g| g.agents.include?("*") } ? "*" : nil)
    end

    private

    def rules_for(user_agent_token)
      groups_for(user_agent_token).flat_map(&:rules)
    end

    def groups_for(user_agent_token)
      agent = matched_agent(user_agent_token)
      return [] unless agent

      groups.select { |group| group.agents.include?(agent) }
    end

    def parse_groups(body)
      groups = []
      current = nil
      collecting_agents = false

      body.each_line do |raw|
        line = raw.sub(/#.*/, "").strip
        next if line.empty?

        key, value = line.split(":", 2).map { |part| part.to_s.strip }
        next if value.nil?

        case key.downcase
        when "user-agent"
          unless collecting_agents
            current = Group.new([], [], nil)
            groups << current
            collecting_agents = true
          end
          current.agents << value.downcase
        when "allow", "disallow"
          collecting_agents = false
          next unless current
          next if value.empty? # "Disallow:" with no value allows everything

          current.rules << Rule.new(allow: key.casecmp?("allow"), pattern: value, regexp: compile(value))
        when "crawl-delay"
          collecting_agents = false
          current.crawl_delay = value.to_f if current && value.match?(/\A\d+(\.\d+)?\z/)
        else
          collecting_agents = false
        end
      end

      groups
    end

    def compile(pattern)
      anchored = pattern.end_with?("$")
      body = normalize_encoding(pattern.delete_suffix("$")).split("*", -1).map { |part| Regexp.escape(part) }.join(".*")
      Regexp.new("\\A#{body}#{anchored ? '\\z' : ''}")
    end

    def normalize_path(path)
      value = path.to_s
      value = "/#{value}" unless value.start_with?("/")
      normalize_encoding(value)
    end

    # RFC 9309 §2.2.2: percent-encoded unreserved characters are compared decoded,
    # so "/%70rivate/" cannot slip past "Disallow: /private/".
    def normalize_encoding(value)
      value.gsub(/%([0-9a-fA-F]{2})/) do
        character = Regexp.last_match(1).hex.chr
        character.match?(/[A-Za-z0-9\-._~]/) ? character : "%#{Regexp.last_match(1).upcase}"
      end
    end
  end
end
