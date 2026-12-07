# Outgoing mail. SMTP settings come from the environment (docs/ENVIRONMENT.md).
# Without them nothing leaves the application: development writes messages to
# tmp/mails, production skips the delivery instead of failing the job that
# wanted to send. The test environment collects mail (config/environments/test.rb).
Rails.application.config.after_initialize do
  next if Rails.env.test?

  mailer = ActionMailer::Base
  mailer.raise_delivery_errors = true
  mailer.default_url_options =
    if FeedSettings.app_host then { host: FeedSettings.app_host, protocol: "https" }
    else { host: "localhost", port: ENV.fetch("PORT", 3000) }
    end

  if FeedSettings.mail_configured?
    mailer.delivery_method = :smtp
    mailer.smtp_settings = FeedSettings.smtp_settings
  elsif Rails.env.development?
    mailer.delivery_method = :file
    mailer.file_settings = { location: Rails.root.join("tmp/mails") }
  else
    mailer.perform_deliveries = false
  end
end
