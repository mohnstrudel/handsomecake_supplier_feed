# Outgoing mail. The SMTP server's settings come from FeedSettings (the
# settings page, else the environment; docs/ENVIRONMENT.md), the user name and
# the password from the environment. They are applied when the process starts:
# a saved value holds from the next start (bin/rails daily:run and mail:test
# start a new process each time). Where the settings table cannot be read yet
# (db:create, assets:precompile, the first db:migrate) the environment holds.
# Without them nothing leaves the application: development writes messages to
# tmp/mails, production skips the delivery instead of failing the job that
# wanted to send. The test environment collects mail (config/environments/test.rb).
Rails.application.config.after_initialize do
  next if Rails.env.test?

  mailer = ActionMailer::Base
  mailer.raise_delivery_errors = true
  # Action Mailer's own log lines name the recipients: the failure line
  # prints the server's reply, which often quotes the address, and at debug
  # level the whole message is logged. With no logger it is silent
  # (ActiveSupport::LogSubscriber#silenced?); the daily report logs its own
  # events without any address (Reports::Daily::Delivery).
  mailer.logger = nil if Rails.env.production?
  # Links in mails: the first name in APP_HOST, read at every mail
  # (ApplicationMailer#default_url_options); this is what holds without it.
  mailer.default_url_options = { host: "localhost", port: ENV.fetch("PORT", 3000) }

  FeedSettings.at_start do
    if FeedSettings.mail_configured?
      mailer.delivery_method = :smtp
      mailer.smtp_settings = FeedSettings.smtp_settings
    elsif Rails.env.development?
      mailer.delivery_method = :file
      mailer.file_settings = { location: Rails.root.join("tmp/mails") }
    else
      mailer.perform_deliveries = false
    end
    FeedSettings::Started.capture_mail
  end
end
