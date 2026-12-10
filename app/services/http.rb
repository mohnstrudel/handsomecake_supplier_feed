# Outbound HTTP for supplier adapters and for the APIs the application uses:
# SSRF protection, robots.txt policy, per-host rate limiting, bounded retries
# and response-size limits.
module Http
  class Error < StandardError
    # body: what the server answered with the failing status. An API explains
    # its refusal there; it is kept for the caller and never logged.
    attr_reader :url, :status, :body

    def initialize(message = nil, url: nil, status: nil, body: nil)
      super(message)
      @url = url
      @status = status
      @body = body
    end
  end

  # Network failure or timeout after all retries.
  class RequestFailedError < Error; end
  # Unexpected HTTP status that is not worth retrying (or retries exhausted).
  class StatusError < Error; end
  class NotFoundError < StatusError; end
  # The supplier refused automated access (401/403/451, CAPTCHA or bot challenge).
  # Never retried and never worked around.
  class BlockedError < Error; end
  class RateLimitedError < Error
    attr_reader :retry_after

    def initialize(message = nil, retry_after: nil, **options)
      super(message, **options)
      @retry_after = retry_after
    end
  end
  class RobotsDisallowedError < Error; end
  class UnsafeUrlError < Error; end
  class ResponseTooLargeError < Error; end
  class TooManyRedirectsError < Error; end

  Response = Data.define(:status, :headers, :body, :url, :redirects) do
    def success? = (200..299).cover?(status)

    def header(name)
      headers[name.to_s.downcase]
    end

    def content_type
      header("content-type").to_s.split(";").first.to_s.strip.downcase
    end
  end
end
