module FeedSettings
  # What this process started with, for the settings marked as read when a
  # process starts: the six process settings (BootSettings) and the SMTP
  # settings Action Mailer was given (config/initializers/mail.rb). The page
  # and ops:check show it beside what the next start would read.
  module Started
    SMTP = %w[SMTP_ADDRESS SMTP_PORT SMTP_AUTHENTICATION SMTP_ENCRYPTION SMTP_DOMAIN].freeze

    module_function

    # Called by the mail initializer with what it applied: no credential.
    def capture_mail(at: Time.current)
      @mail = { "SMTP_ADDRESS" => FeedSettings.smtp_address, "SMTP_PORT" => FeedSettings.smtp_port.to_s,
                "SMTP_AUTHENTICATION" => FeedSettings.smtp_authentication,
                "SMTP_ENCRYPTION" => FeedSettings.smtp_encryption(FeedSettings.smtp_port), "SMTP_DOMAIN" => FeedSettings.smtp_domain }
      @mail_at = at
    end

    # The value this process started with, as text, or nil where it was not
    # recorded (the test environment configures mail itself).
    def value(key)
      return BootSettings.value(key) if BootSettings::DEFINITIONS.key?(key)

      @mail&.fetch(key, nil)
    end

    def recorded?(key) = BootSettings::DEFINITIONS.key?(key) || (@mail && SMTP.include?(key))

    def at(key) = BootSettings::DEFINITIONS.key?(key) ? BootSettings.started_at : @mail_at
  end
end
