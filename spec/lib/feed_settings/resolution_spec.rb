require "rails_helper"

# Where a setting's value comes from (FeedSettings.raw, FeedSettings.source):
# the value saved on the settings page, else Heroku's config var, else the
# default. A saved value a later release no longer accepts gives the
# default, never Heroku's value.
RSpec.describe "Resolving a setting" do
  around { |example| with_environment("SYNC_MAX_PAGES" => nil, "IMPORT_AUTOMATION" => nil, "HTTP_OPEN_TIMEOUT" => nil) { example.run } }

  it "reads the environment while nothing is saved: the app behaves as before" do
    expect(Setting.count).to eq(0)
    expect(FeedSettings.sync_max_pages).to eq(10)
    expect(FeedSettings.source("SYNC_MAX_PAGES")).to eq(:default)

    with_environment("SYNC_MAX_PAGES" => "7") do
      expect(FeedSettings.raw("SYNC_MAX_PAGES")).to eq("7")
      expect(FeedSettings.sync_max_pages).to eq(7)
      expect(FeedSettings.source("SYNC_MAX_PAGES")).to eq(:heroku)
    end
  end

  it "takes the page's value before Heroku's, and Heroku's before the default" do
    with_environment("SYNC_MAX_PAGES" => "7") do
      save_setting("SYNC_MAX_PAGES", "4")

      expect(FeedSettings.raw("SYNC_MAX_PAGES")).to eq("4")
      expect(FeedSettings.sync_max_pages).to eq(4)
      expect(FeedSettings.source("SYNC_MAX_PAGES")).to eq(:page)
    end
    expect(FeedSettings.sync_max_pages).to eq(4)
  end

  it "gives the default, never Heroku's value, for a saved value that is no longer accepted" do
    with_environment("IMPORT_AUTOMATION" => "drafts", "SYNC_MAX_PAGES" => "7") do
      store_setting_row("IMPORT_AUTOMATION", "publish")
      store_setting_row("SYNC_MAX_PAGES", "99")

      expect(FeedSettings.raw("IMPORT_AUTOMATION")).to eq("")
      expect(FeedSettings.import_automation_stage).to eq("off")
      expect(FeedSettings.import_automation_creates_drafts?).to be(false)
      expect(FeedSettings.source("IMPORT_AUTOMATION")).to eq(:page_invalid)
      expect(FeedSettings.sync_max_pages).to eq(10)
      expect(FeedSettings.source("SYNC_MAX_PAGES")).to eq(:page_invalid)
    end
  end

  it "says once a process and key that a saved value is no longer accepted, by the key alone" do
    FeedSettings::Invalid.instance_variable_set(:@seen, Set.new)
    lines = []
    allow(Rails.logger).to receive(:warn) { |*, &block| lines << block.call }
    store_setting_row("SYNC_MAX_PAGES", "99")
    store_setting_row("REPORT_TO", "someone-private@example.com, nobody")

    3.times { FeedSettings.sync_max_pages && FeedSettings.report_recipients && FeedSettings.source("SYNC_MAX_PAGES") }
    save_setting("SYNC_EXTRA_PAGES", "2")
    FeedSettings.sync_extra_pages

    expect(lines.map { |line| JSON.parse(line) }).to eq([ { "event" => "settings.invalid", "key" => "SYNC_MAX_PAGES" },
                                                          { "event" => "settings.invalid", "key" => "REPORT_TO" } ])
    expect(lines.join).not_to include("99", "private", "nobody")
  ensure
    FeedSettings::Invalid.instance_variable_set(:@seen, Set.new)
  end

  it "turns the empty string into each special reader's default" do
    { "BUSINESS_TIME_ZONE" => -> { FeedSettings.business_time_zone.tzinfo.name == "Europe/Berlin" },
      "REPORT_TIME" => -> { FeedSettings.report_time == "06:30" && FeedSettings.report_time_invalid.nil? },
      "IMPORT_AUTOMATION_SINCE" => -> { FeedSettings.import_automation_since.nil? },
      "IMPORT_AUTOMATION_SHOP" => -> { FeedSettings.import_automation_shop.nil? },
      "SHOPIFY_SHOP_DOMAIN" => -> { FeedSettings.shopify_shop_domain.nil? },
      "SHOPIFY_API_VERSION" => -> { FeedSettings.shopify_api_version == FeedSettings::SHOPIFY_API_VERSION },
      "AI_REASONING_EFFORT" => -> { FeedSettings.ai_reasoning_effort == "low" },
      "AI_FALLBACK_MODEL" => -> { FeedSettings.ai_fallback_model == "gpt-6.1-terra" },
      "SCRAPER_USER_AGENT" => -> { FeedSettings.user_agent == FeedSettings::DEFAULT_USER_AGENT },
      "SMTP_ADDRESS" => -> { FeedSettings.smtp_settings.nil? },
      "SMTP_ENCRYPTION" => -> { FeedSettings.smtp_encryption(587) == "starttls" },
      "REPORT_TO" => -> { FeedSettings.report_recipients.empty? },
      "MAIL_FROM" => -> { FeedSettings.mail_from == "HandsomeCake Supplier Feed <no-reply@localhost>" },
      "APP_HOST" => -> { FeedSettings.app_hosts.empty? },
      "OAUTH_REDIRECT_HOSTS" => -> { FeedSettings.oauth_redirect_hosts == %w[chatgpt.com] },
      "AI_DAILY_BUDGET_USD" => -> { FeedSettings.ai_daily_budget_usd == BigDecimal("3") },
      "FEEDS_PUBLIC" => -> { FeedSettings.feeds_public? == false } }.each do |key, default|
      with_environment(key => { "BUSINESS_TIME_ZONE" => "Asia/Tokyo", "REPORT_TIME" => "08:00", "IMPORT_AUTOMATION_SINCE" => "2026-01-01",
                                "IMPORT_AUTOMATION_SHOP" => "test-shop.myshopify.com", "SHOPIFY_SHOP_DOMAIN" => "test-shop.myshopify.com",
                                "SHOPIFY_API_VERSION" => "2027-01", "AI_REASONING_EFFORT" => "high", "AI_FALLBACK_MODEL" => "none",
                                "SCRAPER_USER_AGENT" => "HandsomeCakeSupplierFeed/9", "SMTP_ADDRESS" => "smtp.example.com", "SMTP_ENCRYPTION" => "tls",
                                "REPORT_TO" => "a@example.com", "MAIL_FROM" => "x@example.com", "APP_HOST" => "feed.example.com",
                                "OAUTH_REDIRECT_HOSTS" => "claude.ai", "AI_DAILY_BUDGET_USD" => "9", "FEEDS_PUBLIC" => "true" }.fetch(key)) do
        Setting.where(key: key).delete_all
        store_setting_row(key, "!not valid!")

        expect(default.call).to be(true), "#{key} does not fall back to its default"
      end
    end
  end

  it "ignores a row of a key the registry does not have" do
    with_environment("SOME_GONE_SETTING" => "from heroku") do
      store_setting_row("SOME_GONE_SETTING", "from the page")

      expect(FeedSettings.raw("SOME_GONE_SETTING")).to eq("from heroku")
    end
  end

  it "reads the environment alone where told to, as a process does while it starts" do
    save_setting("SYNC_MAX_PAGES", "4")

    with_environment("SYNC_MAX_PAGES" => "7") do
      expect(FeedSettings.environment_only { FeedSettings.sync_max_pages }).to eq(7)
      expect(FeedSettings.environment_only { FeedSettings.source("SYNC_MAX_PAGES") }).to eq(:heroku)
      expect(FeedSettings.sync_max_pages).to eq(4)
    end
  end

  it "falls back to the environment at the start where the table cannot be read" do
    allow(FeedSettings::Store).to receive(:value).and_raise(ActiveRecord::StatementInvalid, "PG::UndefinedTable")

    with_environment("SYNC_MAX_PAGES" => "7") do
      expect(FeedSettings.at_start { FeedSettings.sync_max_pages }).to eq(7)
      expect { FeedSettings.sync_max_pages }.to raise_error(ActiveRecord::StatementInvalid)
    end
  end

  it "keeps reading the secrets from the environment only" do
    with_environment("OPENAI_API_KEY" => "sk-from-the-environment") do
      expect(FeedSettings.openai_api_key).to eq("sk-from-the-environment")
      expect(FeedSettings.raw("OPENAI_API_KEY")).to eq("sk-from-the-environment")
      expect(settings_queries { FeedSettings.openai_api_key }).to be_empty
    end
  end

  it "keeps a supplier's own request interval above the setting" do
    supplier = create(:fnc_supplier)
    save_setting("SYNC_MIN_REQUEST_INTERVAL", "600")

    expect(supplier.min_request_interval).to eq(10.0)
    expect(FeedSettings.default_request_interval).to eq(600.0)
    expect(FeedSettings::Types.cast(FeedSettings::Registry["SYNC_MIN_REQUEST_INTERVAL"], "0")).not_to be_ok
  end
end
