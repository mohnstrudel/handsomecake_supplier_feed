module FeedSettings
  # What the settings page accepts for a setting, by its type and its range or
  # list (FeedSettings::Definition), and the canonical text of an accepted
  # value: true/false, digits, a decimal without trailing zeros, lower case
  # for hosts, domains and choices, lists joined by ", ".
  #
  # The page is strict: a value outside its type, range or list is refused,
  # never clamped. A value in the environment keeps the reading it always
  # had (the readers of FeedSettings); where the page would not accept it,
  # the page and ops:check say so. A saved value this check no longer accepts
  # gives the default (FeedSettings.raw).
  module Types
    Result = Data.define(:value, :errors) do
      def ok? = errors.empty?
    end

    MAX_LENGTH = 500
    LIST_MAX = 10

    HOST = /\A(?=.{1,253}\z)[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*\z/
    MODEL = /\A[a-z0-9][a-z0-9._:-]{0,79}\z/i
    PRODUCT_TOKEN = "HandsomeCakeSupplierFeed".freeze
    # The product token, a version, then at most one comment in parentheses:
    # printable ASCII. The page can change the version and the comment, never
    # who the app says it is (AGENTS.md, rule 7).
    USER_AGENT = %r{\A#{PRODUCT_TOKEN}/[0-9A-Za-z.\-]{1,20}(?: \([\x20-\x27\x2A-\x7E]{1,160}\))?\z}
    CONTACT_URL = %r{\Ahttps://[a-z0-9.\-]+(?::\d{1,5})?(?:/[\x21-\x27\x2A-\x7E]*)?\z}i
    SENDER = /\A(?:[^<>\r\n"]{1,80} )?<([^<>\s]+)>\z/
    ORIGIN = %r{\Ahttps://([a-z0-9.\-]+)(?::(\d{1,5}))?\z}

    SENTENCES = {
      boolean: "`true` or `false`",
      model: "a model with a price for today (`config/ai_model_prices.yml`), checked when it is saved",
      fallback_model: "a model with a price for today, checked when it is saved, or `none`",
      time: "`HH:MM` from `#{FeedSettings::REPORT_TIME_EARLIEST}` to `#{FeedSettings::REPORT_TIME_LATEST}`",
      day: "`YYYY-MM-DD`, a real day",
      time_zone: "a time zone name Rails knows, e.g. `Europe/Berlin`",
      text: "a host name",
      user_agent: "`#{PRODUCT_TOKEN}/<version>`, then at most one comment in parentheses; printable ASCII, 200 characters",
      contact: "an `https://` URL or an e-mail address, 120 characters, no parentheses",
      sender: "an address, or a name and an address in angle brackets; one line",
      addresses: "1 to #{LIST_MAX} e-mail addresses, comma separated; an entry that is not one is refused, not dropped",
      hosts: "1 to #{LIST_MAX} host names, comma separated",
      redirect_hosts: "1 to #{LIST_MAX} host names with a dot, comma separated; no scheme, path, wildcard, IP address or `localhost`",
      origins: "1 to #{LIST_MAX} of `https://host` or `https://host:port`, comma separated",
      public_host: "one host name with a dot; no scheme, path, port, IP address or `localhost`",
      shop_domain: "`<name>.myshopify.com`",
      api_version: "`YYYY-MM`, a quarterly version (`-01`, `-04`, `-07`, `-10`)"
    }.freeze

    module_function

    def valid?(definition, input) = cast(definition, input).ok?

    # A Result: the canonical text, or the reasons the value is refused.
    def cast(definition, input)
      text = input.to_s.strip
      return refused("is empty") if text.empty?
      return refused("is longer than #{MAX_LENGTH} characters") if text.length > MAX_LENGTH
      return refused("has more than one line") if text.match?(/[\r\n]/)

      send(:"cast_#{definition.type}", definition, text)
    end

    def format_number(number)
      return number.to_s if number.is_a?(Integer)

      decimal = BigDecimal(number.to_s)
      decimal.frac.zero? ? decimal.to_i.to_s : decimal.to_s("F")
    end

    # --- the types -----------------------------------------------------------

    def cast_boolean(_definition, text)
      case text.downcase
      when "true", "yes", "on", "1" then accepted("true")
      when "false", "no", "off", "0" then accepted("false")
      else refused("is not true or false")
      end
    end

    def cast_integer(definition, text)
      return refused("is not a whole number") unless text.match?(/\A\d+\z/)

      in_range(definition, text.to_i, text.to_i.to_s)
    end

    # A number of seconds: a decimal with at most three places.
    def cast_seconds(definition, text)
      return refused("is not a number of seconds") unless text.match?(/\A\d+(\.\d{1,3})?\z/)

      number = BigDecimal(text)
      in_range(definition, number, format_number(number))
    end

    # USD, at most two decimals (AGENTS.md, rule 3: never a Float).
    def cast_amount(definition, text)
      return refused("is not an amount with at most two decimals") unless text.match?(/\A\d+(\.\d{1,2})?\z/)

      number = BigDecimal(text)
      in_range(definition, number, format_number(number))
    end

    def cast_choice(definition, text)
      value = text.downcase
      definition.choices.include?(value) ? accepted(value) : refused("is not one of #{definition.choices.join(', ')}")
    end

    # The name of a model. Whether it has a price is checked when it is saved;
    # Ai::Client refuses a model without one at the call.
    def cast_model(_definition, text)
      text.match?(MODEL) ? accepted(text) : refused("is not the name of a model")
    end

    # AI_FALLBACK_MODEL: a model, or none (FeedSettings::AI_NO_MODEL).
    def cast_fallback_model(definition, text)
      FeedSettings::AI_NO_MODEL.include?(text.downcase) ? accepted("none") : cast_model(definition, text)
    end

    # REPORT_TIME, from REPORT_TIME_EARLIEST to REPORT_TIME_LATEST.
    def cast_time(_definition, text)
      match = text.match(/\A(\d{1,2}):(\d{2})\z/)
      return refused("is not a time (HH:MM)") unless match && match[1].to_i <= 23 && match[2].to_i <= 59

      value = format("%02d:%02d", match[1].to_i, match[2].to_i)
      first, last = FeedSettings::REPORT_TIME_EARLIEST, FeedSettings::REPORT_TIME_LATEST
      value.between?(first, last) ? accepted(value) : refused("is not between #{first} and #{last}")
    end

    def cast_day(_definition, text)
      return refused("is not a day (YYYY-MM-DD)") unless text.match?(/\A\d{4}-\d{2}-\d{2}\z/)

      accepted(Date.iso8601(text).iso8601)
    rescue Date::Error
      refused("is not a real day")
    end

    def cast_time_zone(_definition, text)
      ActiveSupport::TimeZone[text] ? accepted(text) : refused("is not a time zone Rails knows")
    end

    # A host name (the SMTP server, its HELO domain).
    def cast_text(_definition, text)
      value = text.downcase
      value.match?(HOST) ? accepted(value) : refused("is not a host name")
    end

    def cast_user_agent(_definition, text)
      return refused("is longer than 200 characters") if text.length > 200
      return refused("does not start with #{PRODUCT_TOKEN}/: the page does not change who the app says it is") unless text.start_with?("#{PRODUCT_TOKEN}/")

      text.match?(USER_AGENT) ? accepted(text) : refused("is not #{PRODUCT_TOKEN}/<version> with at most one comment in parentheses")
    end

    def cast_contact(_definition, text)
      return refused("is longer than 120 characters") if text.length > 120
      return refused("holds a parenthesis") if text.match?(/[()]/)

      email?(text) || text.match?(CONTACT_URL) ? accepted(text) : refused("is neither an https:// URL nor an e-mail address")
    end

    def cast_sender(_definition, text)
      return refused("is longer than 200 characters") if text.length > 200

      address = text.match(SENDER)&.[](1) || text
      email?(address) ? accepted(text) : refused("is not an address, or a name and an address in angle brackets")
    end

    def cast_addresses(_definition, text)
      list(text) do |entries|
        wrong = entries.reject { |entry| email?(entry) }
        next refused("holds an entry that is not an e-mail address") if wrong.any?

        accepted(entries.uniq(&:downcase).join(", "))
      end
    end

    # APP_HOST: host names; a leading dot allows the subdomains, as Rails reads it.
    def cast_hosts(_definition, text)
      list(text) do |entries|
        hosts = entries.map(&:downcase)
        next refused("holds an entry that is not a host name") unless hosts.all? { |host| host.delete_prefix(".").match?(HOST) }

        accepted(hosts.uniq.join(", "))
      end
    end

    # OAUTH_REDIRECT_HOSTS: public host names only.
    def cast_redirect_hosts(_definition, text)
      list(text) do |entries|
        hosts = entries.map(&:downcase)
        next refused("holds an entry that is not a host name with a dot") unless hosts.all? { |host| public_host?(host) }

        accepted(hosts.uniq.join(", "))
      end
    end

    # STOREMATE_API_HOST: the one host a token is sent to.
    def cast_public_host(_definition, text)
      host = text.downcase
      public_host?(host) ? accepted(host) : refused("is not a host name with a dot")
    end

    def cast_origins(_definition, text)
      list(text) do |entries|
        origins = entries.map(&:downcase)
        valid = origins.all? do |origin|
          match = origin.match(ORIGIN)
          match && public_host?(match[1]) && (match[2].nil? || match[2].to_i.between?(1, 65_535))
        end
        next refused("holds an entry that is not https://host or https://host:port") unless valid

        accepted(origins.uniq.join(", "))
      end
    end

    def cast_shop_domain(_definition, text)
      value = text.downcase
      value.match?(FeedSettings::SHOPIFY_DOMAIN) ? accepted(value) : refused("is not a <name>.myshopify.com domain")
    end

    def cast_api_version(_definition, text)
      text.match?(/\A20\d\d-(01|04|07|10)\z/) ? accepted(text) : refused("is not a quarterly version (YYYY-MM)")
    end

    # --- helpers ---------------------------------------------------------------

    def accepted(value) = Result.new(value: value, errors: [])
    def refused(reason) = Result.new(value: nil, errors: [ reason ])

    def in_range(definition, number, canonical)
      range = definition.range
      return accepted(canonical) if range.nil? || range.cover?(number)

      refused("is not between #{format_number(range.begin)} and #{format_number(range.end)}")
    end

    # Every entry counts: "a.example.com," holds an empty one, and "," two
    # (split with -1, which keeps the empty entries at the end).
    def list(text)
      entries = text.split(",", -1).map(&:strip)
      return refused("holds no entry") if entries.all?(&:empty?)
      return refused("holds an empty entry") if entries.any?(&:empty?)
      return refused("holds more than #{LIST_MAX} entries") if entries.size > LIST_MAX

      yield entries
    end

    def email?(text) = text.match?(URI::MailTo::EMAIL_REGEXP)

    def public_host?(host)
      host.include?(".") && host.match?(HOST) && !host.match?(/\A[\d.]+\z/) && !host.end_with?("localhost")
    end
  end
end
