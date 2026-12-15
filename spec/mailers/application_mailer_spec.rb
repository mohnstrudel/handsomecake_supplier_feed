require "rails_helper"

# Links in mails (ApplicationMailer#default_url_options): the first name in
# APP_HOST, read at every mail, so that a value saved on the settings page
# holds without a restart; without it, the configured default.
RSpec.describe ApplicationMailer do
  let(:mailer_class) do
    Class.new(described_class) do
      def self.name = "LinkMailer"

      def link
        mail(to: "someone@example.com", subject: "Link") { |format| format.text { render plain: admin_settings_url } }
      end
    end
  end

  around do |example|
    configured = ActionMailer::Base.default_url_options
    ActionMailer::Base.default_url_options = { host: "localhost", port: 3000 }
    with_environment("APP_HOST" => nil) { example.run }
  ensure
    ActionMailer::Base.default_url_options = configured
  end

  def link = mailer_class.link.body.to_s.strip

  it "points to the configured default without APP_HOST" do
    expect(link).to eq("http://localhost:3000/admin/settings")
  end

  it "points to the first name in APP_HOST, over https and without the default's port, from Heroku or the page" do
    with_environment("APP_HOST" => "feed.example.com, .example.org") do
      expect(link).to eq("https://feed.example.com/admin/settings")

      save_setting("APP_HOST", "new.example.com")
      expect(link).to eq("https://new.example.com/admin/settings")
    end
  end
end
