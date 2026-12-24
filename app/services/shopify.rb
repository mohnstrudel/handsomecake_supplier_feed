# The shop the import layer prepares products for, reached through Shopify's
# GraphQL Admin API (docs/SHOPIFY.md).
#
# What exists is the connection and a read-only look at how the shop is set
# up. Nothing here changes the shop: Shopify::Client refuses a mutation
# unless it was built to allow one, and nothing builds it that way yet.
module Shopify
  class Error < StandardError; end

  # No shop domain or no credentials in the environment.
  class NotConfiguredError < Error; end

  # A mutation was handed to a client that may only read. Raised before
  # anything is sent.
  class ReadOnlyError < Error; end

  # The credentials were rejected, or no access token could be obtained.
  class AuthenticationError < Error; end

  # The app lacks an access scope for what was asked.
  class AccessDeniedError < Error; end

  # Shopify kept answering "throttled" although the client waited.
  class ThrottledError < Error; end
  # An HTTP 429. THROTTLED is Shopify's own answer before it runs a request;
  # a bare 429 may come from anywhere on the way, so it proves nothing.
  class RateLimitedError < ThrottledError; end

  # The request did not get a usable answer: network, HTTP status, or a body
  # that is not what the API promises.
  class RequestError < Error
    attr_reader :status

    def initialize(message = nil, status: nil)
      super(message)
      @status = status
    end
  end

  # What the shop has was asked for and not read completely: an answer that
  # says less than the question, or a request for the list of products that
  # failed. Never "the shop has none". code: the blocker a plan names it by
  # (Shopify::ProductPlan).
  class NotReadError < Error
    attr_reader :code

    def initialize(message = nil, code: "shop_not_read")
      super(message)
      @code = code
    end
  end

  # The API answered with errors for the query itself.
  class GraphqlError < Error
    attr_reader :codes

    def initialize(message = nil, codes: [])
      super(message)
      @codes = codes
    end
  end
end
