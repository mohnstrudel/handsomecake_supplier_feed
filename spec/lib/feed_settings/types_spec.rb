require "rails_helper"

# What the settings page accepts (FeedSettings::Types): strict, never
# clamped, and the canonical text of what it accepts.
RSpec.describe FeedSettings::Types do
  def cast(key, input) = described_class.cast(FeedSettings::Registry[key], input)
  def accepted(key, input) = cast(key, input).tap { |result| expect(result).to be_ok, "#{key}=#{input.inspect}: #{result.errors.inspect}" }.value
  def refused(key, input) = cast(key, input).tap { |result| expect(result).not_to be_ok, "#{key}=#{input.inspect} was accepted" }.errors

  describe "the bounds of every range" do
    FeedSettings::Registry.movable.select(&:range).each do |definition|
      it "accepts #{definition.key} from #{definition.range.begin} to #{definition.range.end} and nothing outside" do
        range = definition.range
        step = definition.type == :integer ? 1 : BigDecimal("0.01")
        below = range.begin - step
        above = range.end + step
        number = ->(value) { described_class.format_number(value) }

        expect(described_class.cast(definition, number.(range.begin))).to be_ok
        expect(described_class.cast(definition, number.(range.end))).to be_ok
        expect(described_class.cast(definition, number.((range.begin + range.end) / 2))).to be_ok if definition.type == :integer
        expect(described_class.cast(definition, number.(above))).not_to be_ok
        expect(described_class.cast(definition, number.(below))).not_to be_ok if below >= 0
      end
    end
  end

  describe "the choices" do
    FeedSettings::Registry.movable.select(&:choices).each do |definition|
      it "accepts each choice of #{definition.key}, in any case, and nothing else" do
        definition.choices.each do |choice|
          expect(described_class.cast(definition, choice.upcase).value).to eq(choice)
        end
        expect(described_class.cast(definition, "something-else")).not_to be_ok
      end
    end

    it "takes SMTP_ENCRYPTION=none outside production only" do
      expect(accepted("SMTP_ENCRYPTION", "none")).to eq("none")

      allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new("production"))
      expect(refused("SMTP_ENCRYPTION", "none")).to eq([ "is not one of starttls, tls" ])
    end

    it "offers no debug log level" do
      expect(refused("RAILS_LOG_LEVEL", "debug")).to be_present
    end
  end

  it "refuses what is empty, too long or more than one line, whatever the type" do
    expect(refused("SYNC_MAX_PAGES", " ")).to eq([ "is empty" ])
    expect(refused("MAIL_FROM", "a" * 501)).to eq([ "is longer than 500 characters" ])
    expect(refused("SMTP_DOMAIN", "mail.example.com\nmail.other.com")).to eq([ "has more than one line" ])
  end

  it "reads booleans as the readers do, and writes true or false" do
    %w[true TRUE yes on 1].each { |value| expect(accepted("FEEDS_PUBLIC", value)).to eq("true") }
    %w[false No off 0].each { |value| expect(accepted("FEEDS_PUBLIC", value)).to eq("false") }
    expect(refused("FEEDS_PUBLIC", "nein")).to eq([ "is not true or false" ])
  end

  it "takes whole numbers in digits only, refused outside the range, never clamped" do
    expect(accepted("SYNC_MAX_PAGES", "007")).to eq("7")
    expect(refused("SYNC_MAX_PAGES", "31")).to eq([ "is not between 1 and 30" ])
    expect(refused("SYNC_MAX_PAGES", "-1")).to eq([ "is not a whole number" ])
    expect(refused("SYNC_MAX_PAGES", "2.5")).to eq([ "is not a whole number" ])
  end

  it "takes seconds as a decimal without trailing zeros" do
    expect(accepted("HTTP_OPEN_TIMEOUT", "2.50")).to eq("2.5")
    expect(accepted("HTTP_OPEN_TIMEOUT", "3.0")).to eq("3")
    expect(refused("HTTP_OPEN_TIMEOUT", "0.5")).to eq([ "is not between 1 and 60" ])
    expect(refused("HTTP_OPEN_TIMEOUT", "1e3")).to eq([ "is not a number of seconds" ])
  end

  it "takes amounts with at most two decimals, as BigDecimal" do
    expect(accepted("AI_MAX_COST_PER_PRODUCT_USD", "0.50")).to eq("0.5")
    expect(accepted("AI_DAILY_BUDGET_USD", "0")).to eq("0")
    expect(refused("AI_DAILY_BUDGET_USD", "1.005")).to eq([ "is not an amount with at most two decimals" ])
    expect(refused("AI_DAILY_BUDGET_USD", "100.01")).to eq([ "is not between 0 and 100" ])
  end

  it "takes a model's name, and none for the fallback only" do
    expect(accepted("AI_VISION_MODEL", "gpt-6.1-terra")).to eq("gpt-6.1-terra")
    expect(refused("AI_VISION_MODEL", "none of these")).to eq([ "is not the name of a model" ])
    expect(accepted("AI_FALLBACK_MODEL", "OFF")).to eq("none")
    expect(accepted("AI_FALLBACK_MODEL", "gpt-6-luna")).to eq("gpt-6-luna")
  end

  it "takes the report's time from 03:00 to 23:30" do
    expect(accepted("REPORT_TIME", "7:05")).to eq("07:05")
    expect(accepted("REPORT_TIME", "03:00")).to eq("03:00")
    expect(accepted("REPORT_TIME", "23:30")).to eq("23:30")
    expect(refused("REPORT_TIME", "23:31")).to eq([ "is not between 03:00 and 23:30" ])
    expect(refused("REPORT_TIME", "02:59")).to eq([ "is not between 03:00 and 23:30" ])
    expect(refused("REPORT_TIME", "25:00")).to eq([ "is not a time (HH:MM)" ])
  end

  it "takes a real day" do
    expect(accepted("IMPORT_AUTOMATION_SINCE", "2026-12-11")).to eq("2026-12-11")
    expect(refused("IMPORT_AUTOMATION_SINCE", "2026-02-30")).to eq([ "is not a real day" ])
    expect(refused("IMPORT_AUTOMATION_SINCE", "11.12.2026")).to eq([ "is not a day (YYYY-MM-DD)" ])
  end

  it "takes a time zone Rails knows" do
    expect(accepted("BUSINESS_TIME_ZONE", "America/New_York")).to eq("America/New_York")
    expect(refused("BUSINESS_TIME_ZONE", "Mars/Olympus")).to eq([ "is not a time zone Rails knows" ])
  end

  it "takes a host name for the SMTP server, in lower case" do
    expect(accepted("SMTP_ADDRESS", "SMTP.Example.com")).to eq("smtp.example.com")
    expect(accepted("SMTP_ADDRESS", "localhost")).to eq("localhost")
    expect(refused("SMTP_ADDRESS", "smtp://example.com")).to eq([ "is not a host name" ])
  end

  it "takes one public host name for StoreMate, which receives a token" do
    expect(accepted("STOREMATE_API_HOST", "StoreMate.Example.com")).to eq("storemate.example.com")
    [ "https://storemate.example.com", "storemate.example.com/api", "storemate.example.com:8443", "a.example.com, b.example.com", "localhost", "10.0.0.7", "storemate" ].each do |value|
      expect(refused("STOREMATE_API_HOST", value)).to eq([ "is not a host name with a dot" ]), value
    end
  end

  it "keeps the User-Agent's product token: the version and the comment only" do
    expect(accepted("SCRAPER_USER_AGENT", "HandsomeCakeSupplierFeed/1.1 (catalog sync)")).to eq("HandsomeCakeSupplierFeed/1.1 (catalog sync)")
    expect(accepted("SCRAPER_USER_AGENT", "HandsomeCakeSupplierFeed/2")).to eq("HandsomeCakeSupplierFeed/2")
    expect(refused("SCRAPER_USER_AGENT", "Mozilla/5.0 (Windows NT 10.0)").first).to start_with("does not start with HandsomeCakeSupplierFeed/")
    expect(refused("SCRAPER_USER_AGENT", "Googlebot/2.1")).to be_present
    expect(refused("SCRAPER_USER_AGENT", "HandsomeCakeSupplierFeed/1.0 (a) (b)")).to be_present
    expect(refused("SCRAPER_USER_AGENT", "HandsomeCakeSupplierFeed/1.0 Mozilla/5.0")).to be_present
    expect(refused("SCRAPER_USER_AGENT", "HandsomeCakeSupplierFeed/1.0 (#{'x' * 200})")).to eq([ "is longer than 200 characters" ])
  end

  it "takes an https URL or an address as the contact, without parentheses" do
    expect(accepted("SCRAPER_CONTACT", "https://handsomecake.example/bot")).to eq("https://handsomecake.example/bot")
    expect(accepted("SCRAPER_CONTACT", "bot@handsomecake.example")).to eq("bot@handsomecake.example")
    expect(refused("SCRAPER_CONTACT", "http://handsomecake.example/bot")).to be_present
    expect(refused("SCRAPER_CONTACT", "https://example.com/(x)")).to eq([ "holds a parenthesis" ])
  end

  it "takes a sender as an address, or a name and an address" do
    expect(accepted("MAIL_FROM", "Feed <feed@example.com>")).to eq("Feed <feed@example.com>")
    expect(accepted("MAIL_FROM", "feed@example.com")).to eq("feed@example.com")
    expect(refused("MAIL_FROM", "Feed")).to be_present
  end

  it "refuses a list with an entry that is not an address, rather than dropping it" do
    expect(accepted("REPORT_TO", "a@example.com, B@example.com,b@example.com")).to eq("a@example.com, B@example.com")
    expect(refused("REPORT_TO", "a@example.com, nobody")).to eq([ "holds an entry that is not an e-mail address" ])
    expect(refused("REPORT_TO", "a@example.com,,b@example.com")).to eq([ "holds an empty entry" ])
    expect(refused("REPORT_TO", (1..11).map { |n| "p#{n}@example.com" }.join(","))).to eq([ "holds more than 10 entries" ])
  end

  # Every list type: an empty entry anywhere, also at the end, and a list of
  # empty entries alone, are refused with a message, never dropped.
  it "refuses a list with an empty entry or with none, for every list type" do
    { "APP_HOST" => "a.example.com", "OAUTH_REDIRECT_HOSTS" => "claude.ai", "MCP_ALLOWED_ORIGINS" => "https://claude.ai",
      "REPORT_TO" => "a@example.com" }.each do |key, entry|
      expect(accepted(key, entry)).to be_present
      expect(refused(key, ",")).to eq([ "holds no entry" ]), key
      expect(refused(key, " , ")).to eq([ "holds no entry" ]), key
      expect(refused(key, ",,")).to eq([ "holds no entry" ]), key
      expect(refused(key, "#{entry},")).to eq([ "holds an empty entry" ]), key
      expect(refused(key, ",#{entry}")).to eq([ "holds an empty entry" ]), key
    end
  end

  it "takes host names for APP_HOST, a leading dot as Rails reads it" do
    expect(accepted("APP_HOST", "Feed.Example.com, .example.org")).to eq("feed.example.com, .example.org")
    expect(refused("APP_HOST", "https://feed.example.com")).to be_present
  end

  it "takes public host names only as OAuth redirect hosts" do
    expect(accepted("OAUTH_REDIRECT_HOSTS", "chatgpt.com, claude.ai")).to eq("chatgpt.com, claude.ai")
    [ "*.example.com", "localhost", "10.0.0.1", "https://chatgpt.com", "chatgpt.com/path", "intranet" ].each do |value|
      expect(refused("OAUTH_REDIRECT_HOSTS", value)).to be_present, value
    end
  end

  it "takes https origins only for MCP" do
    expect(accepted("MCP_ALLOWED_ORIGINS", "https://chatgpt.com, https://Example.com:8443")).to eq("https://chatgpt.com, https://example.com:8443")
    [ "http://chatgpt.com", "https://chatgpt.com/", "chatgpt.com", "https://*.example.com", "https://127.0.0.1" ].each do |value|
      expect(refused("MCP_ALLOWED_ORIGINS", value)).to be_present, value
    end
  end

  it "takes the shop's myshopify domain only" do
    expect(accepted("SHOPIFY_SHOP_DOMAIN", "Test-Shop.myshopify.com")).to eq("test-shop.myshopify.com")
    expect(refused("SHOPIFY_SHOP_DOMAIN", "shop.example.com")).to eq([ "is not a <name>.myshopify.com domain" ])
  end

  it "takes a quarterly API version" do
    expect(accepted("SHOPIFY_API_VERSION", "2027-01")).to eq("2027-01")
    expect(refused("SHOPIFY_API_VERSION", "2027-02")).to be_present
  end

  it "says why a value is refused without repeating it" do
    FeedSettings::Registry.movable.each do |definition|
      secret = "zq-#{definition.key.downcase}-xv"
      described_class.cast(definition, secret).errors.each do |message|
        expect(message).not_to include(secret)
      end
    end
  end
end
