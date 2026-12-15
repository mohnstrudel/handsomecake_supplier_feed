require "rails_helper"

# The host check of production (config/environments/production.rb,
# FeedSettings::Hosts): APP_HOST read at every request, every host allowed
# while it names none, and the health check answering whatever happens.
RSpec.describe FeedSettings::Hosts do
  around { |example| with_environment("APP_HOST" => nil) { example.run } }

  it "allows every host while APP_HOST names none, as before" do
    expect(described_class.allowed?("anything.example.com")).to be(true)
  end

  it "allows the listed hosts, in any case and with a port, and a subdomain of an entry with a leading dot" do
    save_setting("APP_HOST", "feed.example.com, .example.org")

    expect(described_class.allowed?("feed.example.com")).to be(true)
    expect(described_class.allowed?("FEED.example.com:443")).to be(true)
    expect(described_class.allowed?("api.example.org")).to be(true)
    expect(described_class.allowed?("evil.example.net")).to be(false)
    expect(described_class.allowed?("feed.example.com.evil.net")).to be(false)
  end

  it "refuses every host where Heroku's APP_HOST is set but names none, as before the settings page" do
    with_environment("APP_HOST" => " , ") do
      expect(described_class.allowed?("feed.example.com")).to be(false)
      expect(described_class.allowed?("")).to be(false)
    end
    with_environment("APP_HOST" => "  ") do
      expect(described_class.allowed?("feed.example.com")).to be(true)
    end
  end

  it "reads the page's value before Heroku's, fresh at every call" do
    with_environment("APP_HOST" => "old.example.com") do
      expect(described_class.allowed?("old.example.com")).to be(true)

      save_setting("APP_HOST", "new.example.com")

      expect(described_class.allowed?("old.example.com")).to be(false)
      expect(described_class.allowed?("new.example.com")).to be(true)
    end
  end

  it "takes Heroku's value where the table cannot be read" do
    allow(FeedSettings::Store).to receive(:value).and_raise(ActiveRecord::ConnectionNotEstablished, "no database")

    with_environment("APP_HOST" => "feed.example.com") do
      expect(described_class.allowed?("feed.example.com")).to be(true)
      expect(described_class.allowed?("evil.example.net")).to be(false)
    end
  end

  it "gives its connection back" do
    pool = ActiveRecord::Base.connection_pool
    allow(pool).to receive(:with_connection).and_call_original

    described_class.allowed?("feed.example.com")

    expect(pool).to have_received(:with_connection).at_least(:once)
  end
end

# The configuration of production in place: config/environments/production.rb
# evaluated against a stand-in configuration, and the host check it sets
# built into Rails' middleware.
RSpec.describe "The host check of production" do
  # Records what the environment file sets, and answers every other call.
  let(:recorder_class) do
    Class.new do
      def initialize(store, path = []) = (@store, @path = store, path)

      def method_missing(name, *args, &block)
        if name.end_with?("=") then @store[(@path + [ name.to_s.delete_suffix("=") ]).join(".")] = args.first
        else self.class.new(@store, @path + [ name.to_s ])
        end
      end

      def respond_to_missing?(*) = true
    end
  end

  let(:production) do
    store = {}
    config = recorder_class.new(store)
    allow(Rails.application).to receive(:configure) { |&block| config.instance_eval(&block) }
    load Rails.root.join("config/environments/production.rb")
    store
  end

  let(:application) { ->(_env) { [ 200, { "content-type" => "text/plain" }, [ "ok" ] ] } }
  let(:middleware) { ActionDispatch::HostAuthorization.new(application, production.fetch("config.hosts"), **production.fetch("config.host_authorization")) }

  def status(host, path = "/admin", forwarded: nil)
    env = Rack::MockRequest.env_for("https://#{host}#{path}", "HTTP_HOST" => host)
    env["HTTP_X_FORWARDED_HOST"] = forwarded if forwarded
    middleware.call(env).first
  end

  around { |example| with_environment("APP_HOST" => nil) { example.run } }

  it "answers every host while APP_HOST names none" do
    expect(status("anything.example.com")).to eq(200)
  end

  it "answers the listed hosts only, for the Host header and a forwarded host" do
    save_setting("APP_HOST", "feed.example.com")

    expect(status("feed.example.com")).to eq(200)
    expect(status("evil.example.net")).to eq(403)
    expect(status("feed.example.com", forwarded: "evil.example.net")).to eq(403)
  end

  it "holds a saved value at the next request, without a restart" do
    expect(status("evil.example.net")).to eq(200)

    save_setting("APP_HOST", "feed.example.com")

    expect(status("evil.example.net")).to eq(403)
  end

  it "answers the health check for any host, with one small read, and also when that read fails" do
    save_setting("APP_HOST", "feed.example.com")

    queries = settings_queries { expect(status("10.1.2.3", "/up")).to eq(200) }
    expect(queries.size).to eq(1)

    allow(FeedSettings::Store).to receive(:value).and_raise(ActiveRecord::ConnectionNotEstablished, "no database")
    with_environment("APP_HOST" => "feed.example.com") do
      expect(status("10.1.2.3", "/up")).to eq(200)
      expect(status("10.1.2.3")).to eq(403)
      expect(status("feed.example.com")).to eq(200)
    end
  end

  it "refuses every host but /up where Heroku's APP_HOST names none" do
    with_environment("APP_HOST" => " , ") do
      expect(status("feed.example.com")).to eq(403)
      expect(status("10.1.2.3", "/up")).to eq(200)
    end
  end

  it "sets the log level from BootSettings" do
    expect(production.fetch("config.log_level")).to eq("info")
  end
end
