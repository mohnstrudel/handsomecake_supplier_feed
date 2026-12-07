class ApplicationMailer < ActionMailer::Base
  default from: -> { FeedSettings.mail_from }
  layout "mailer"
end
