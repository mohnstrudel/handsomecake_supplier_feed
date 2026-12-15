class ApplicationMailer < ActionMailer::Base
  default from: -> { FeedSettings.mail_from }
  layout "mailer"

  # Links point to the first name in APP_HOST, read at every mail, so that a
  # value saved on the settings page holds without a restart. Without it the
  # configured default holds (config/initializers/mail.rb).
  def default_url_options
    options = FeedSettings.mail_url_options
    options ? super.merge(options) : super
  end
end
