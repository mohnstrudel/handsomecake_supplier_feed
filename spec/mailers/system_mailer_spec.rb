require "rails_helper"

RSpec.describe SystemMailer do
  describe "#test_message" do
    let(:mail) { described_class.test_message("owner@example.com") }

    it "is addressed to the recipient, from the configured sender" do
      expect(mail.to).to eq([ "owner@example.com" ])
      expect(mail[:from].value).to eq("HandsomeCake Supplier Feed <no-reply@localhost>")
      expect(mail.subject).to eq("HandsomeCake Supplier Feed | Test message")
    end

    it "uses MAIL_FROM as the sender" do
      ENV["MAIL_FROM"] = "HandsomeCake <feed@handsomecake.example>"

      expect(mail[:from].value).to eq("HandsomeCake <feed@handsomecake.example>")
    ensure
      ENV.delete("MAIL_FROM")
    end

    it "comes as HTML and as plain text" do
      expect(mail.parts.map(&:content_type)).to contain_exactly(a_string_starting_with("text/plain"), a_string_starting_with("text/html"))
      expect(mail.html_part.body.to_s).to include("<h1>Mail delivery works</h1>")
      expect(mail.text_part.body.to_s).to include("Mail delivery works")
    end

    it "is collected, not sent, in tests" do
      expect { mail.deliver_now }.to change(ActionMailer::Base.deliveries, :size).by(1)
    end
  end
end
