require "rails_helper"
require "rake"

RSpec.describe "rake mail:test" do
  before(:all) do
    Rake.application = Rake::Application.new
    Rails.application.load_tasks
  end

  before { Rake::Task["mail:test"].reenable }

  def invoke(env)
    output = StringIO.new
    original_stdout = $stdout
    env.each { |key, value| ENV[key] = value }
    $stdout = output
    Rake::Task["mail:test"].invoke
    output.string
  ensure
    $stdout = original_stdout
    env.each_key { |key| ENV.delete(key) }
  end

  it "sends the test message through the configured server" do
    output = nil

    expect { output = invoke("TO" => "owner@example.com", "SMTP_ADDRESS" => "smtp.example.com") }
      .to change(ActionMailer::Base.deliveries, :size).by(1)

    expect(ActionMailer::Base.deliveries.last.to).to eq([ "owner@example.com" ])
    expect(output).to include("Test message sent to owner@example.com through smtp.example.com.")
  end

  it "stops when mail is not configured" do
    expect { invoke("TO" => "owner@example.com") }
      .to raise_error(SystemExit).and output(/Mail is not configured: set SMTP_ADDRESS/).to_stderr
    expect(ActionMailer::Base.deliveries).to be_empty
  end

  it "stops without a recipient" do
    expect { invoke("SMTP_ADDRESS" => "smtp.example.com") }.to raise_error(SystemExit).and output(/Set TO=/).to_stderr
  end
end
