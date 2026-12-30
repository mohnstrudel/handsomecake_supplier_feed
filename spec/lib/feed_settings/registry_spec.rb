require "rails_helper"

# The registry of settings (FeedSettings::Registry): every setting the code
# reads is in it, every reader goes through FeedSettings.raw, and what the
# page would save is what the app reads.
RSpec.describe FeedSettings::Registry do
  # A read of the environment by a literal name: ENV["X"], ENV['X'],
  # ENV.fetch("X" …) or ENV.key?("X").
  literal = /\AENV(?:\[\s*["']([A-Z0-9_]+)["']\s*\]|\.fetch\(\s*["']([A-Z0-9_]+)["']|\.key\?\(\s*["']([A-Z0-9_]+)["']\s*\))/
  # Every other use of ENV, by file: the resolver and its comparison of
  # sources, ops:check's presence of a secret, the boot reader's default
  # environment, and the options of two tasks. Anything else (ENV.to_h,
  # ENV.slice, ENV.values_at, ENV.each, a name in a variable elsewhere)
  # fails the scan.
  allowed = [
    [ "app/lib/feed_settings.rb", /\AENV\[key\]/ ],
    [ "app/services/ops/check.rb", /\AENV\[name\]/ ],
    [ "lib/boot_settings.rb", /\AENV,/ ],
    [ "lib/tasks/imports.rake", /\AENV\[name\]/ ],
    [ "lib/tasks/shopify.rake", /\AENV\[key\]/ ]
  ].freeze

  define_method(:literal) { literal }
  define_method(:allowed) { allowed }

  # The code the scan reads: every file of app, config, lib, db, bin and
  # script, and config.ru; comment lines left out.
  def code_files
    Rails.root.glob("{app,config,lib,db,bin,script}/**/*").select(&:file?).push(Rails.root.join("config.ru"))
               .reject { |path| path.to_s.include?("/node_modules/") || path.extname.in?(%w[.png .jpg .ico .svg .woff2]) }
  end

  # [file, the text from ENV on] for every use of ENV.
  def env_uses(files = code_files)
    files.flat_map do |path|
      relative = path.relative_path_from(Rails.root).to_s
      File.read(path).lines.reject { |line| line.lstrip.start_with?("#") }.flat_map do |line|
        line.to_enum(:scan, /\bENV\b/).map { [ relative, line[Regexp.last_match.begin(0)..] ] }
      end
    end
  end

  def env_reads(uses = env_uses) = uses.filter_map { |file, text| (match = text.match(literal)) && [ file, match.captures.compact.first ] }

  def unexplained(uses) = uses.reject { |file, text| text.match?(literal) || allowed.any? { |path, pattern| path == file && text.match?(pattern) } }

  it "knows every name the code reads from the environment, or lists it as a task option or a platform name" do
    names = env_reads.map(&:last).uniq

    expect(names - described_class::BY_KEY.keys - described_class::NOT_SETTINGS).to eq([])
    expect(described_class::BY_KEY.keys & described_class::NOT_SETTINGS).to eq([])
  end

  it "reads no setting the page takes from the environment directly: every reader goes through FeedSettings.raw" do
    direct = env_reads.select { |_path, name| described_class[name]&.movable? }

    expect(direct).to eq([])
  end

  it "uses ENV otherwise only where the list says so, and every entry of the list is still needed" do
    uses = env_uses

    expect(unexplained(uses)).to eq([])
    expect(allowed.reject { |path, pattern| uses.any? { |file, text| file == path && text.match?(pattern) } }).to eq([])
  end

  it "finds a read of a setting that goes around the resolver in any form" do
    Dir.mktmpdir do |directory|
      file = Pathname(directory).join("reader.rb")
      [ 'ENV.to_h["SMTP_ADDRESS"]', "ENV.slice('SMTP_PORT')", 'ENV.values_at("APP_HOST")', 'ENV.dig("X")', "ENV.each { }", "ENV[name]",
        "ENV['SYNC_MAX_PAGES']" ].each do |code|
        file.write("value = #{code}\n")
        uses = env_uses([ file ])

        expect(uses).not_to be_empty, code
        expect(unexplained(uses).any? || env_reads(uses).any? { |_path, name| described_class[name]&.movable? }).to be(true), code
      end
    end
  end

  it "has a definition for every key FeedSettings reads, and a reader for every definition" do
    source = Rails.root.join("app/lib/feed_settings.rb").read
    read = source.scan(/(?:raw|integer|float|text|decimal|boolean|list)\("([A-Z0-9_]+)"/).flatten.uniq
    direct = source.scan(/ENV\["([A-Z0-9_]+)"\]/).flatten.uniq

    expect(read - described_class.movable.map(&:key)).to eq([])
    expect(direct - described_class.secrets.map(&:key)).to eq([])
    described_class.movable.each do |definition|
      reader = definition.reader
      expect(reader.respond_to?(:call) || FeedSettings.respond_to?(reader)).to be(true), "#{definition.key} has no reader"
      expect { FeedSettings::Entry.for(definition) }.not_to raise_error
    end
  end

  it "describes every setting in a line of English, with a label, a group and no pipe" do
    described_class.all.each do |definition|
      expect(definition.description).to match(/\A[A-Z`"(].+[.)]\z/), definition.key
      expect(definition.description).not_to include("|", "\n")
      expect(definition.label).to be_present
      expect(described_class::GROUPS).to have_key(definition.group)
    end
    expect(described_class.all.map(&:key)).to eq(described_class.all.map(&:key).uniq)
  end

  it "marks the owner switches the plan names, and keeps every secret in Heroku" do
    expect(described_class.owner_switches.map(&:key)).to contain_exactly(
      "IMPORT_AUTOMATION", "IMPORT_AUTOMATION_SHOP", "IMPORT_AUTOMATION_DRAFTS_PER_RUN", "IMPORT_AUTOMATION_DRAFTS_PER_DAY",
      "IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS", "IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN", "IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY",
      "IMPORT_AUTOMATION_STOCK", "IMPORT_AUTOMATION_STOCK_PER_RUN", "IMPORT_AUTOMATION_STOCK_PER_DAY", "IMPORT_AUTOMATION_PRICES",
      "IMPORT_AUTOMATION_MODEL_VARIANTS", "IMPORT_AUTOMATION_SINCE", "SHOPIFY_ADMIN_PUSH_ENABLED", "IMPORT_AI_ENABLED", "IMPORT_JOIN_SUCCESSORS",
      "FEEDS_PUBLIC", "APP_HOST", "SHOPIFY_SHOP_DOMAIN", "SHOPIFY_API_VERSION", "STOREMATE_API_HOST", "SMTP_ADDRESS", "SMTP_PORT", "SMTP_AUTHENTICATION",
      "SMTP_ENCRYPTION", "OAUTH_REDIRECT_HOSTS", "MCP_ALLOWED_ORIGINS", "SCRAPER_USER_AGENT", "SCRAPER_CONTACT"
    )
    expect(described_class.secrets.map(&:key)).to include(*Ops::Check::SECRETS.keys, "ADMIN_EMAIL")
    expect(described_class.secrets).to all(have_attributes(movable?: false))
    expect(described_class.at_start.map(&:key)).to contain_exactly(*BootSettings::KEYS, *FeedSettings::Started::SMTP)
  end

  it "says for every owner switch what a value does, without a personal value, and for nothing else" do
    described_class.owner_switches.each do |definition|
      expect(definition.effect).to respond_to(:call), definition.key
      expect(definition.effect_of(nil)).to match(/\A[A-Z\/].+\.\z/), definition.key
      expect(definition.effect_of("a-value@example.com")).to be_present
    end
    expect(described_class["SCRAPER_CONTACT"].effect_of("bot@example.com")).not_to include("bot@example.com")
    expect(described_class::EFFECTS.keys).to match_array(described_class.owner_switches.map(&:key))
    expect(described_class.all.reject(&:owner?).map(&:effect).compact).to eq([])
  end

  it "takes the six process settings from BootSettings, and both agree on what is accepted" do
    BootSettings::DEFINITIONS.each_value do |boot|
      definition = described_class[boot.key]
      expect(definition.type).to eq(boot.type)
      expect(definition.accepts).to eq(boot.range || boot.choices)
      [ "0", "1", "3", "4", "5", "16", "17", "60", "61", "true", "false", "yes", "info", "warn", "error", "debug", "", "x" ].each do |value|
        canonical = FeedSettings::Types.cast(definition, value)
        expect(canonical.ok? && canonical.value == value).to eq(boot.accepts?(value)), "#{boot.key}=#{value.inspect}"
      end
    end
  end

  describe "the database" do
    def insert(key)
      Setting.transaction(requires_new: true) do
        Setting.connection.exec_insert("INSERT INTO settings (key, value, saved_by, created_at, updated_at) VALUES ($1, 'x', 'spec', now(), now())",
                                       "spec", [ key ])
      end
    end

    it "refuses a row for every secret, and takes one for every setting the page takes" do
      described_class.secrets.each do |definition|
        expect { insert(definition.key) }.to raise_error(ActiveRecord::StatementInvalid, /settings_hold_no_secret/), definition.key
      end
      described_class.movable.each { |definition| expect { insert(definition.key) }.not_to raise_error, definition.key }
    end

    it "keeps no change of a secret either" do
      expect do
        SettingChange.transaction(requires_new: true) do
          SettingChange.connection.exec_insert("INSERT INTO setting_changes (key, action, changed_by, created_at) VALUES ('SMTP_PASSWORD', 'saved', 'spec', now())")
        end
      end.to raise_error(ActiveRecord::StatementInvalid, /setting_changes_hold_no_secret/)
    end
  end

  # What the page would save is what the app reads: for every setting read
  # where it is used, the lowest and the highest value it accepts, or each
  # choice, or a sample of its type, read back exactly by its reader. This
  # ties the page's ranges to the readers' clamps: a range wider than its
  # reader's clamp fails here.
  describe "the round trip of every setting" do
    samples = {
      boolean: %w[true false], model: %w[gpt-6-luna gpt-6.1-terra], fallback_model: %w[none gpt-6-luna],
      time: %w[03:00 06:30 23:30], day: %w[2026-12-11], time_zone: %w[Europe/Berlin UTC America/New_York], text: %w[smtp.example.com localhost],
      user_agent: [ "HandsomeCakeSupplierFeed/1.1 (catalog sync)" ], contact: %w[https://handsomecake.example/bot bot@handsomecake.example],
      sender: [ "Feed <feed@example.com>", "feed@example.com" ], addresses: [ "a@example.com, b@example.com" ],
      hosts: [ "feed.example.com, .example.org" ], redirect_hosts: [ "chatgpt.com, claude.ai" ],
      origins: [ "https://chatgpt.com, https://example.com:8443" ], public_host: %w[storemate.example.com], shop_domain: %w[test-shop.myshopify.com], api_version: %w[2026-10 2027-01]
    }.freeze
    define_method(:samples) { samples }

    def values_of(definition)
      return [ definition.range.begin, definition.range.end ].map { |number| FeedSettings::Types.format_number(number) } if definition.range
      return definition.choices if definition.choices

      samples.fetch(definition.type)
    end

    def expected(definition, text)
      case definition.type
      when :integer then text.to_i
      when :seconds then text.to_f
      when :amount then BigDecimal(text)
      when :boolean then text == "true"
      when :fallback_model then text == "none" ? nil : text
      when :day then Date.iso8601(text)
      when :time_zone then ActiveSupport::TimeZone[text]
      when :addresses, :hosts, :redirect_hosts, :origins then text.split(", ")
      else text
      end
    end

    def reading(definition)
      reader = definition.reader
      reader.respond_to?(:call) ? reader.call : FeedSettings.public_send(reader)
    end

    FeedSettings::Registry.movable.reject { |definition| BootSettings::DEFINITIONS.key?(definition.key) }.each do |definition|
      it "reads #{definition.key} as the page would save it" do
        values_of(definition).each do |text|
          canonical = FeedSettings::Types.cast(definition, text)
          expect(canonical).to be_ok, "#{definition.key}=#{text}: #{canonical.errors.inspect}"
          save_setting(definition.key, canonical.value)

          expect(reading(definition)).to eq(expected(definition, canonical.value)), "#{definition.key}=#{canonical.value}"
          expect(FeedSettings.source(definition.key)).to eq(:page)
        end
      end
    end

    it "covers every setting the page takes" do
      expect(FeedSettings::Registry.movable.map(&:type).uniq - samples.keys - %i[integer seconds amount choice]).to eq([])
    end
  end
end
