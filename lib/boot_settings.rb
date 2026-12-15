require "json"

# The six settings a process reads before Rails exists (#76; docs/ARCHITECTURE.md,
# "Settings"): Puma's workers and threads and its Solid Queue plugin
# (config/puma.rb), the database pool (config/database.yml), the job threads
# (config/queue.yml) and the log level (config/environments/production.rb).
# They cannot be read through Active Record, which needs the pool to exist.
#
# In production the value saved on the settings page is read once a process,
# with the pg gem, before Puma forks: one connection to DATABASE_URL, one
# query, closed again. Outside production nothing is opened and the
# environment is read, as before. Without a database or a table (db:create,
# assets:precompile, the first db:migrate) the environment holds, then the
# default, and the state says so: a process never fails to start for a
# setting.
#
# Plain Ruby, ignored by the autoloader like json_log_formatter.rb, and
# nothing in it is defined under FeedSettings: a FeedSettings defined before
# Zeitwerk is set up would keep app/lib/feed_settings.rb from loading.
# The registry of settings (app/lib/feed_settings/registry.rb) takes the
# type, default and range of the six from DEFINITIONS, so there is one
# source.
module BootSettings
  Definition = Data.define(:key, :type, :default, :range, :choices) do
    # Whether a value saved on the page is still accepted. The page saves
    # canonical text only (the page's types), so the check is strict.
    def accepts?(value)
      text = value.to_s
      case type
      when :integer then text.match?(/\A(0|[1-9]\d*)\z/) && range.cover?(text.to_i)
      when :boolean then %w[true false].include?(text)
      when :choice then choices.include?(text)
      else false
      end
    end
  end

  DEFINITIONS = [
    Definition.new(key: "WEB_CONCURRENCY", type: :integer, default: "0", range: 0..4, choices: nil),
    Definition.new(key: "RAILS_MAX_THREADS", type: :integer, default: "3", range: 1..16, choices: nil),
    Definition.new(key: "JOB_THREADS", type: :integer, default: "3", range: 1..10, choices: nil),
    # Its default is computed (db_pool): RAILS_MAX_THREADS + JOB_THREADS + 5.
    Definition.new(key: "DB_POOL", type: :integer, default: nil, range: 5..60, choices: nil),
    Definition.new(key: "SOLID_QUEUE_IN_PUMA", type: :boolean, default: "true", range: nil, choices: nil),
    # debug is not offered: at that level Active Record logs what it writes,
    # supplier text included. A value in the environment is read as before.
    Definition.new(key: "RAILS_LOG_LEVEL", type: :choice, default: "info", range: nil, choices: %w[info warn error].freeze)
  ].to_h { |definition| [ definition.key, definition ] }.freeze

  KEYS = DEFINITIONS.keys.freeze
  QUERY = "SELECT key, value FROM settings WHERE key IN (#{KEYS.each_index.map { |index| "$#{index + 1}" }.join(', ')})".freeze
  CONNECT_TIMEOUT = 3

  # One process's reading. The module's methods use the one of this process.
  class Reader
    attr_reader :reason

    # connector: a callable that takes DATABASE_URL and returns a connection
    # with #exec_params and #close (PG::Connection), for specs a stand-in.
    def initialize(env: ENV, connector: nil, output: $stderr)
      @env = env
      @connector = connector || method(:connect)
      @output = output
    end

    # What a configuration file read from ENV.fetch: the page's value, else
    # the default where the page's value is no longer valid, else ENV.fetch.
    def fetch(key, *default, &block)
      case source(key)
      when :page then stored[key]
      when :page_invalid then fallback(key, default, block)
      else @env.fetch(key, *default, &block)
      end
    end

    # What a configuration file read from ENV[]: the page's value, the empty
    # string where it is no longer valid (so the reader's default holds, never
    # the environment's value), else the environment's value.
    def raw(key)
      case source(key)
      when :page then stored[key]
      when :page_invalid then ""
      else @env[key]
      end
    end

    def source(key)
      if stored.key?(key) then DEFINITIONS.fetch(key).accepts?(stored[key]) ? :page : :page_invalid
      elsif @env[key].to_s.strip.empty? then :default
      else :heroku
      end
    end

    # The database pool, as config/database.yml has always worked it out.
    def db_pool = fetch("DB_POOL") { fetch("RAILS_MAX_THREADS", 3).to_i + fetch("JOB_THREADS", 3).to_i + 5 }

    # As config/puma.rb has always read it: on unless it says no.
    def solid_queue_in_puma? = !%w[0 false no off].include?(raw("SOLID_QUEUE_IN_PUMA").to_s.strip.downcase)

    # The value in effect, as text, for the settings page and ops:check.
    def value(key)
      case key
      when "DB_POOL" then db_pool.to_s
      when "SOLID_QUEUE_IN_PUMA" then solid_queue_in_puma?.to_s
      else fetch(key, DEFINITIONS.fetch(key).default).to_s
      end
    end

    # The page's saved value of a key, whatever it is, or nil.
    def saved(key) = stored[key]

    def production? = (@env["RAILS_ENV"] || @env["RACK_ENV"]) == "production"

    # :environment outside production, :read, or :unreadable (reason says why).
    def state = stored && @state
    # The keys whose saved value is no longer accepted: their default holds.
    def problems = stored && @problems
    # When this process read its settings.
    def started_at = stored && @started_at

    private

    def fallback(key, default, block)
      return block.call(key) if block
      return default.first unless default.empty?

      DEFINITIONS.fetch(key).default
    end

    def stored
      return @stored if defined?(@stored)

      @started_at = Time.now.utc
      @problems = []
      @stored = production? ? read_table : environment_only
      @problems = @stored.reject { |key, value| DEFINITIONS.fetch(key).accepts?(value) }.keys
      say("settings.invalid", keys: @problems) if @problems.any?
      @stored
    end

    def environment_only
      @state = :environment
      {}
    end

    def read_table
      url = @env["DATABASE_URL"].to_s.strip
      return unreadable("DATABASE_URL is not set") if url.empty?

      connection = @connector.call(url)
      rows = connection.exec_params(QUERY, KEYS)
      @state = :read
      rows.to_a.to_h { |row| [ row.fetch("key"), row.fetch("value") ] }.slice(*KEYS)
    rescue StandardError => e
      raise unless pg_error?(e)

      unreadable(e.class.name)
    ensure
      connection&.close
    end

    def unreadable(reason)
      @state = :unreadable
      @reason = reason
      say("settings.boot_unreadable", reason: reason)
      {}
    end

    # PG::Error, without requiring pg for a reader that never connects.
    def pg_error?(error) = defined?(PG::Error) && error.is_a?(PG::Error)

    def connect(url)
      require "pg"
      PG.connect(url, connect_timeout: CONNECT_TIMEOUT, options: "-c statement_timeout=#{CONNECT_TIMEOUT * 1000}")
    end

    # One JSON line, before any logger exists: the event and keys, never a value.
    def say(event, **context)
      @output&.puts(JSON.generate({ event: event }.merge(context)))
    end
  end

  class << self
    def current = @current ||= Reader.new

    def fetch(...) = current.fetch(...)
    def raw(key) = current.raw(key)
    def source(key) = current.source(key)
    def value(key) = current.value(key)
    def saved(key) = current.saved(key)
    def db_pool = current.db_pool
    def solid_queue_in_puma? = current.solid_queue_in_puma?
    def state = current.state
    def reason = current.reason
    def problems = current.problems
    def started_at = current.started_at
  end
end
