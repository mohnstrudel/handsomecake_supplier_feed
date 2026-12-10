namespace :mail do
  desc "Send a test message to confirm the SMTP settings: bin/rails mail:test TO=you@example.com"
  task test: :environment do
    recipient = ENV["TO"].to_s.strip
    abort "Set TO=<address>." if recipient.empty?
    abort "Mail is not configured: set SMTP_ADDRESS (see docs/ENVIRONMENT.md)." unless FeedSettings.mail_configured?

    SystemMailer.test_message(recipient).deliver_now
    puts "Test message sent to #{recipient} through #{FeedSettings.smtp_settings[:address]}."
  rescue StandardError => e
    abort "Delivery failed: #{e.class}: #{e.message}"
  end
end
