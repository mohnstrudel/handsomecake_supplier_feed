require "rails_helper"

# Outgoing mail outside the test environment (config/initializers/mail.rb),
# loaded here as production and development run it.
RSpec.describe "Mail configuration" do
  around do |example|
    settings = %i[logger raise_delivery_errors perform_deliveries delivery_method default_url_options smtp_settings file_settings]
    saved = settings.index_with { |name| ActionMailer::Base.public_send(name) }
    example.run
  ensure
    saved.each { |name, value| ActionMailer::Base.public_send(:"#{name}=", value) }
  end

  def boot(env)
    allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new(env))
    allow(Rails.application.config).to receive(:after_initialize).and_yield
    load Rails.root.join("config/initializers/mail.rb")
  end

  it "keeps Action Mailer's own log lines, which can name a recipient, out of the production log" do
    boot("production")

    expect(ActionMailer::Base.logger).to be_nil
    expect(ActionMailer::LogSubscriber.new.silenced?("deliver.action_mailer")).to be(true)
  end

  it "keeps them in development" do
    logger = ActionMailer::Base.logger

    boot("development")

    expect(ActionMailer::Base.logger).to be(logger)
  end

  it "skips a delivery in production without SMTP settings, and raises the errors of one with them" do
    boot("production")
    expect(ActionMailer::Base.perform_deliveries).to be(false)

    with_env("SMTP_ADDRESS" => "smtp.example.com") { boot("production") }
    expect(ActionMailer::Base).to have_attributes(delivery_method: :smtp, raise_delivery_errors: true)
  end
end
