module Api
  # Parses the ISO 8601 timestamps clients send. A date alone means midnight,
  # and a timestamp without a zone is UTC, whatever the server's own zone is.
  module Timestamp
    DATE = /\A\d{4}-\d{2}-\d{2}\z/
    ZONELESS = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?\z/

    module_function

    # Raises ArgumentError for anything that is not a timestamp.
    def parse(raw)
      text = raw.to_s.strip
      text = "#{text}T00:00:00" if text.match?(DATE)
      text = "#{text}Z" if text.match?(ZONELESS)
      Time.iso8601(text)
    end
  end
end
