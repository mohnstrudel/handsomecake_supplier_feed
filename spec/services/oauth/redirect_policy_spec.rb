require "rails_helper"

RSpec.describe Oauth::RedirectPolicy do
  it "allows https URLs on the configured hosts" do
    expect(described_class.allowed?("https://chatgpt.com/connector/oauth/abc")).to be(true)
    expect(described_class.allowed?("https://CHATGPT.com/connector_platform_oauth_redirect")).to be(true)
    expect(described_class.allowed?(URI.parse("https://chatgpt.com/connector/oauth/abc"))).to be(true)
  end

  it "refuses everything else" do
    [
      "http://chatgpt.com/connector/oauth/abc", "https://chatgpt.com.attacker.example/cb", "https://attacker.example/chatgpt.com",
      "https://sub.chatgpt.com/cb", "https://user:pass@chatgpt.com/cb", "https://attacker.example@chatgpt.com/cb",
      "https://chatgpt.com/cb#fragment", "https://chatgpt.com:443@attacker.example/cb", "//chatgpt.com/cb", "chatgpt.com/cb",
      "javascript:alert(1)", "https://", "https://chatgpt .com/cb", "", nil
    ].each do |target|
      expect(described_class.allowed?(target)).to be(false), "#{target.inspect} was allowed"
    end
  end

  it "follows OAUTH_REDIRECT_HOSTS" do
    allow(FeedSettings).to receive(:oauth_redirect_hosts).and_return(%w[claude.ai])

    expect(described_class.allowed?("https://claude.ai/api/mcp/auth_callback")).to be(true)
    expect(described_class.allowed?("https://chatgpt.com/connector/oauth/abc")).to be(false)
    expect(described_class.origins).to eq([ "https://claude.ai" ])
  end

  describe "the setting" do
    around do |example|
      previous = ENV["OAUTH_REDIRECT_HOSTS"]
      example.run
    ensure
      previous.nil? ? ENV.delete("OAUTH_REDIRECT_HOSTS") : ENV["OAUTH_REDIRECT_HOSTS"] = previous
    end

    it "defaults to chatgpt.com and reads a comma-separated list" do
      ENV.delete("OAUTH_REDIRECT_HOSTS")
      expect(FeedSettings.oauth_redirect_hosts).to eq(%w[chatgpt.com])

      ENV["OAUTH_REDIRECT_HOSTS"] = " ChatGPT.com , claude.ai ,, "
      expect(FeedSettings.oauth_redirect_hosts).to eq(%w[chatgpt.com claude.ai])

      ENV["OAUTH_REDIRECT_HOSTS"] = " , "
      expect(FeedSettings.oauth_redirect_hosts).to eq(%w[chatgpt.com])
    end
  end
end
