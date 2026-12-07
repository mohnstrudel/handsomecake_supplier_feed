# Operational mail that is not about products.
class SystemMailer < ApplicationMailer
  # Lets the operator confirm the SMTP settings: bin/rails mail:test TO=you@example.com
  def test_message(recipient)
    @sent_at = Time.current
    mail(to: recipient, subject: "HandsomeCake Supplier Feed | Test message")
  end
end
