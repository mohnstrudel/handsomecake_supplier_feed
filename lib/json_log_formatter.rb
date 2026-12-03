require "json"
require "logger"

# One JSON object per line: suitable for Heroku's log stream and log drains.
#
# Messages that are JSON themselves (request summaries, EventLog events) are
# merged into the line, so their fields stay top-level and queryable. Tags that
# ActiveSupport::TaggedLogging puts in front of a message ("[request-id] ...")
# become the "request_id" field.
class JsonLogFormatter < ::Logger::Formatter
  TAGS = /\A(?:\[[^\]]*\] )+/

  def call(severity, time, _progname, message)
    payload = { time: time.utc.iso8601(3), level: severity }

    case message
    when Hash
      payload.merge!(message)
    when String
      text = untag(message, payload)
      parsed = text.start_with?("{") ? parse(text) : nil
      parsed ? payload.merge!(parsed) : payload[:message] = text
    when Exception
      payload[:message] = "#{message.class}: #{message.message}"
      payload[:backtrace] = message.backtrace&.first(10)
    else
      payload[:message] = message.inspect
    end

    "#{payload.to_json}\n"
  end

  private

  def untag(message, payload)
    prefix = message[TAGS] or return message

    tags = prefix.scan(/\[([^\]]*)\]/).flatten
    payload[:request_id] = tags.first
    payload[:tags] = tags.drop(1) if tags.size > 1
    message.delete_prefix(prefix)
  end

  def parse(message)
    parsed = JSON.parse(message)
    parsed.is_a?(Hash) ? parsed : nil
  rescue JSON::ParserError
    nil
  end
end
