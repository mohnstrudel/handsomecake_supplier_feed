require "rails_helper"

# Outgoing mail outside the test environment (config/initializers/mail.rb),
# loaded here as production and development run it.
RSpec.describe "Mail configuration" do
  around do |example|
    settings = %i[logger raise_delivery_errors perform_deliveries delivery_method default_url_options smtp_settings file_settings]
    saved = settings.index_with { |name| ActionMailer::Base.public_send(name) }
    started = %i[@mail @mail_at].index_with { |name| FeedSettings::Started.instance_variable_get(name) }
    example.run
  ensure
    saved.each { |name, value| ActionMailer::Base.public_send(:"#{name}=", value) }
    started.each { |name, value| FeedSettings::Started.instance_variable_set(name, value) }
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

  it "takes the SMTP settings from a value saved on the settings page before Heroku's" do
    save_setting("SMTP_ADDRESS", "smtp.page.example.com")
    save_setting("SMTP_PORT", "2525")

    with_env("SMTP_ADDRESS" => "smtp.heroku.example.com") { boot("production") }

    expect(ActionMailer::Base.smtp_settings).to include(address: "smtp.page.example.com", port: 2525)
  end

  # db:create, assets:precompile and the first db:migrate load the
  # initializers before the table exists: the start must not fail, and the
  # environment holds.
  [ ActiveRecord::StatementInvalid.new("PG::UndefinedTable"), ActiveRecord::ConnectionNotEstablished.new("no database") ].each do |error|
    it "starts with Heroku's SMTP settings where the table cannot be read (#{error.class.name.demodulize})" do
      allow(Setting).to receive(:where).and_raise(error)
      allow(Setting).to receive(:pluck).and_raise(error)

      expect do
        with_env("SMTP_ADDRESS" => "smtp.heroku.example.com", "SMTP_PORT" => "465") { boot("production") }
      end.not_to raise_error

      expect(ActionMailer::Base).to have_attributes(delivery_method: :smtp)
      expect(ActionMailer::Base.smtp_settings).to include(address: "smtp.heroku.example.com", port: 465, tls: true)
      expect(FeedSettings::Started.value("SMTP_ADDRESS")).to eq("smtp.heroku.example.com")
    end
  end
end
