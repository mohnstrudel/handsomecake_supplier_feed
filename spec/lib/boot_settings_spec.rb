require "rails_helper"

# The settings read before Rails exists (lib/boot_settings.rb): the page's
# value, else the environment, else the default; read with the pg gem in
# production only, and never a reason for a process not to start.
RSpec.describe BootSettings do
  # A connection as PG::Connection answers, with what the table holds.
  let(:connection_class) do
    Struct.new(:rows, :error, :queries, :closed) do
      def exec_params(sql, params)
        raise error if error

        queries << [ sql, params ]
        rows.select { |row| params.include?(row["key"]) }
      end

      def close = self.closed = true
    end
  end

  def connection(rows = {}) = connection_class.new(rows.map { |key, value| { "key" => key, "value" => value } }, nil, [], false)
  def failing(error) = connection_class.new([], error, [], false)

  def reader(env, conn = connection, output: StringIO.new)
    connector = ->(url) { conn.tap { conn.queries << [ :connect, url ] } }
    described_class::Reader.new(env: env, connector: connector, output: output)
  end

  let(:production) { { "RAILS_ENV" => "production", "DATABASE_URL" => "postgres://user:pass@db.example.com/feed" } }

  it "takes the page's value before the environment's, and the environment's before the default" do
    conn = connection("RAILS_MAX_THREADS" => "5", "SOLID_QUEUE_IN_PUMA" => "false")
    boot = reader(production.merge("RAILS_MAX_THREADS" => "2", "JOB_THREADS" => "4"), conn)

    expect(boot.fetch("RAILS_MAX_THREADS", 3)).to eq("5")
    expect(boot.source("RAILS_MAX_THREADS")).to eq(:page)
    expect(boot.fetch("JOB_THREADS", 3)).to eq("4")
    expect(boot.source("JOB_THREADS")).to eq(:heroku)
    expect(boot.fetch("WEB_CONCURRENCY", 0)).to eq(0)
    expect(boot.source("WEB_CONCURRENCY")).to eq(:default)
    expect(boot.solid_queue_in_puma?).to be(false)
    expect(boot.db_pool).to eq(5 + 4 + 5)
    expect(boot.state).to eq(:read)
    expect(conn.queries.count { |query| query.first == described_class::QUERY }).to eq(1)
    expect(conn.closed).to be(true)
  end

  it "reads the table once a process, with one connection it closes" do
    conn = connection("WEB_CONCURRENCY" => "2")
    boot = reader(production, conn)

    3.times { boot.fetch("WEB_CONCURRENCY", 0) && boot.db_pool && boot.value("RAILS_LOG_LEVEL") }

    expect(conn.queries.count { |query| query.first == :connect }).to eq(1)
    expect(conn.queries.last).to eq([ described_class::QUERY, described_class::KEYS ])
  end

  it "gives the default, not the environment's value, for a saved value that is not accepted, and says so" do
    output = StringIO.new
    boot = reader(production.merge("WEB_CONCURRENCY" => "2", "RAILS_LOG_LEVEL" => "warn"),
                  connection("WEB_CONCURRENCY" => "9", "RAILS_LOG_LEVEL" => "debug", "DB_POOL" => "3"), output: output)

    expect(boot.fetch("WEB_CONCURRENCY", 0)).to eq(0)
    expect(boot.fetch("RAILS_LOG_LEVEL", "info")).to eq("info")
    expect(boot.raw("SOLID_QUEUE_IN_PUMA")).to be_nil
    expect(boot.db_pool).to eq(3 + 3 + 5)
    expect(boot.source("WEB_CONCURRENCY")).to eq(:page_invalid)
    expect(boot.problems).to contain_exactly("WEB_CONCURRENCY", "RAILS_LOG_LEVEL", "DB_POOL")
    said = JSON.parse(output.string.lines.first)
    expect(said["event"]).to eq("settings.invalid")
    expect(said["keys"]).to contain_exactly("WEB_CONCURRENCY", "RAILS_LOG_LEVEL", "DB_POOL")
    expect(output.string).not_to include("debug", "postgres://")
  end

  it "takes each of the six at the bounds the page accepts, as the configuration files read them" do
    described_class::DEFINITIONS.each_value do |definition|
      values = definition.range ? [ definition.range.begin, definition.range.end ].map(&:to_s) : (definition.choices || %w[true false])
      values.each do |value|
        boot = reader(production, connection(definition.key => value))
        expect(boot.fetch(definition.key, "default")).to eq(value)
        expect(boot.value(definition.key)).to eq(value)
      end
    end
  end

  [ PG::ConnectionBad, PG::UndefinedTable ].each do |error|
    it "starts with the environment, else the default, when the database answers #{error.name}" do
      output = StringIO.new
      boot = reader(production.merge("RAILS_MAX_THREADS" => "4"), failing(error.new("no")), output: output)

      expect(boot.fetch("RAILS_MAX_THREADS", 3)).to eq("4")
      expect(boot.fetch("JOB_THREADS", 3)).to eq(3)
      expect(boot.state).to eq(:unreadable)
      expect(boot.reason).to eq(error.name)
      expect(JSON.parse(output.string)).to eq("event" => "settings.boot_unreadable", "reason" => error.name)
    end
  end

  it "starts when the connection itself cannot be made" do
    boot = described_class::Reader.new(env: production, connector: ->(_url) { raise PG::ConnectionBad, "could not connect" }, output: nil)

    expect(boot.fetch("WEB_CONCURRENCY", 0)).to eq(0)
    expect(boot.state).to eq(:unreadable)
  end

  it "starts without DATABASE_URL, as assets:precompile does" do
    boot = reader({ "RAILS_ENV" => "production" }, failing(RuntimeError.new("must not connect")))

    expect(boot.db_pool).to eq(3 + 3 + 5)
    expect(boot.state).to eq(:unreadable)
    expect(boot.reason).to eq("DATABASE_URL is not set")
  end

  it "lets any other error through: it hides a database's refusal only" do
    boot = reader(production, failing(NoMethodError.new("a bug")))

    expect { boot.fetch("WEB_CONCURRENCY", 0) }.to raise_error(NoMethodError)
  end

  it "opens nothing outside production and reads the environment, as before" do
    %w[development test].each do |environment|
      boot = reader({ "RAILS_ENV" => environment, "DATABASE_URL" => "postgres://x", "RAILS_MAX_THREADS" => "6" }, failing(RuntimeError.new("must not connect")))

      expect(boot.fetch("RAILS_MAX_THREADS", 3)).to eq("6")
      expect(boot.state).to eq(:environment)
    end
  end

  it "keeps ENV.fetch's reading of the environment: an empty value, a block" do
    boot = reader({ "RAILS_ENV" => "development", "DB_POOL" => "" })

    expect(boot.fetch("DB_POOL") { "computed" }).to eq("")
    expect(boot.fetch("JOB_THREADS") { |key| "#{key} not set" }).to eq("JOB_THREADS not set")
  end

  it "is what this process read: the environment, in the test environment" do
    expect(described_class.state).to eq(:environment)
    expect(described_class.db_pool).to eq(ActiveRecord::Base.connection_pool.size)
  end

  it "defines nothing under FeedSettings, so that Zeitwerk loads app/lib/feed_settings.rb" do
    source = Rails.root.join("lib/boot_settings.rb").read

    expect(source).not_to match(/^\s*(module|class)\s+FeedSettings\b/)
    expect(source).not_to include("FeedSettings::")
    expect(Rails.root.join("config/application.rb").read).to match(/autoload_lib\(ignore: %w\[.*\bboot_settings\.rb\b.*\]\)/)
  end
end
