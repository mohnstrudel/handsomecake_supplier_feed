require "rails_helper"

RSpec.describe JsonLogFormatter do
  let(:time) { Time.utc(2026, 12, 3, 18, 0, 0.123r) }

  def line(message, severity = "INFO")
    JSON.parse(described_class.new.call(severity, time, nil, message))
  end

  it "writes one JSON object per line with time and level" do
    output = described_class.new.call("WARN", time, nil, "something happened")

    expect(output).to end_with("\n")
    expect(output.count("\n")).to eq(1)
    expect(JSON.parse(output)).to eq("time" => "2026-12-03T18:00:00.123Z", "level" => "WARN", "message" => "something happened")
  end

  it "keeps the fields of a JSON message top-level" do
    expect(line('{"event":"sync.finished","status":"succeeded","pages":2}'))
      .to include("event" => "sync.finished", "status" => "succeeded", "pages" => 2, "level" => "INFO")
  end

  it "turns the request tag in front of a JSON message into request_id" do
    logged = line('[0b2b1cc9-6d54-4a7e-b871-81d670f08914] {"event":"http.server","path":"/api/v1/products","status":200}')

    expect(logged).to include("request_id" => "0b2b1cc9-6d54-4a7e-b871-81d670f08914", "event" => "http.server", "status" => 200)
    expect(logged).not_to have_key("message")
  end

  it "turns the request tag in front of plain text into request_id" do
    expect(line("[abc-123] Started GET /up")).to include("request_id" => "abc-123", "message" => "Started GET /up")
  end

  it "keeps further tags" do
    expect(line("[abc-123] [admin] hello")).to include("request_id" => "abc-123", "tags" => [ "admin" ], "message" => "hello")
  end

  it "works through ActiveSupport::TaggedLogging exactly as configured in production" do
    io = StringIO.new
    base = ActiveSupport::Logger.new(io)
    base.formatter = described_class.new
    logger = ActiveSupport::TaggedLogging.new(base)

    logger.tagged("req-1") { logger.info({ event: "product.synced", product: 7 }.to_json) }

    expect(JSON.parse(io.string)).to include("request_id" => "req-1", "event" => "product.synced", "product" => 7)
  end

  it "does not mistake text that merely starts with a bracket or a brace for structure" do
    expect(line("[not a tag]without space")).to include("message" => "[not a tag]without space")
    expect(line("{not json")).to include("message" => "{not json")
    expect(line("[1,2,3]")).to include("message" => "[1,2,3]")
  end

  it "accepts a hash" do
    expect(line({ event: "boot", ok: true })).to include("event" => "boot", "ok" => true)
  end

  it "logs an exception with its class and the top of its backtrace" do
    error = RuntimeError.new("boom")
    error.set_backtrace(Array.new(30) { |n| "file.rb:#{n}" })

    expect(line(error, "ERROR")).to include("message" => "RuntimeError: boom", "backtrace" => Array.new(10) { |n| "file.rb:#{n}" })
  end
end
