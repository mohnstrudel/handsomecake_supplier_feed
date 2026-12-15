require "rails_helper"

RSpec.describe FeedSettings do
  def with_env(values)
    values.each { |key, value| ENV[key] = value }
    yield
  ensure
    values.each_key { |key| ENV.delete(key) }
  end

  describe ".smtp_settings" do
    it "is absent without SMTP_ADDRESS, so nothing is sent" do
      expect(described_class.smtp_settings).to be_nil
      expect(described_class).not_to be_mail_configured
    end

    it "requires STARTTLS on the submission port by default" do
      with_env("SMTP_ADDRESS" => "smtp.example.com", "SMTP_USERNAME" => "feed", "SMTP_PASSWORD" => "secret") do
        expect(described_class.smtp_settings).to eq(
          address: "smtp.example.com", port: 587, user_name: "feed", password: "secret", authentication: "plain",
          open_timeout: 10, read_timeout: 30, enable_starttls: true
        )
        expect(described_class).to be_mail_configured
      end
    end

    it "uses implicit TLS on port 465" do
      with_env("SMTP_ADDRESS" => "smtp.example.com", "SMTP_PORT" => "465") do
        expect(described_class.smtp_settings).to include(port: 465, tls: true)
        expect(described_class.smtp_settings).not_to include(:enable_starttls)
      end
    end

    it "sends no credentials when no user name is set" do
      with_env("SMTP_ADDRESS" => "smtp.example.com", "SMTP_PASSWORD" => "orphan") do
        expect(described_class.smtp_settings.keys).not_to include(:user_name, :password, :authentication)
      end
    end

    it "goes without encryption only when told to, for a local mail catcher" do
      with_env("SMTP_ADDRESS" => "localhost", "SMTP_PORT" => "1025", "SMTP_ENCRYPTION" => "none") do
        expect(described_class.smtp_settings).to include(enable_starttls: false, enable_starttls_auto: false)
      end
    end

    it "ignores an unknown encryption and stays encrypted" do
      with_env("SMTP_ADDRESS" => "smtp.example.com", "SMTP_ENCRYPTION" => "plaintext") do
        expect(described_class.smtp_settings).to include(enable_starttls: true)
      end
    end
  end

  describe ".app_host" do
    it "is the first name in APP_HOST" do
      with_env("APP_HOST" => " feed.example.com , feed-1a2b.herokuapp.com") do
        expect(described_class.app_host).to eq("feed.example.com")
      end
      expect(described_class.app_host).to be_nil
    end

    # #76: a leading dot stands for the subdomains (Rails' host check), not for a host a link can name.
    it "is the first exact name, never an entry with a leading dot" do
      with_env("APP_HOST" => ".example.com, feed.example.com") do
        expect(described_class.app_host).to eq("feed.example.com")
        expect(described_class.mail_url_options).to eq(host: "feed.example.com", protocol: "https", port: nil)
      end
      with_env("APP_HOST" => ".example.com") { expect(described_class.app_host).to be_nil }
    end
  end

  describe ".report_recipients" do
    it "is none without REPORT_TO: the daily report is then stored, not sent" do
      expect(described_class.report_recipients).to eq([])
    end

    it "takes the entries that are addresses, each once" do
      with_env("REPORT_TO" => " owner@example.com, shop@example.com ,,OWNER@example.com, owner@example.com") do
        expect(described_class.report_recipients).to eq(%w[owner@example.com shop@example.com])
      end
    end

    it "drops what is not an address, and counts as not set when nothing is left" do
      with_env("REPORT_TO" => "Owner <owner@example.com>, owner, @example.com, owner@, owner@example.com") do
        expect(described_class.report_recipients).to eq(%w[owner@example.com])
      end
      with_env("REPORT_TO" => "not an address; nor@this one") do
        expect(described_class.report_recipients).to eq([])
      end
    end

    it "falls back to no other address" do
      with_env("ADMIN_EMAIL" => "admin@example.com", "MAIL_FROM" => "feed@example.com", "REPORT_TO" => " ") do
        expect(described_class.report_recipients).to eq([])
      end
    end
  end
end
