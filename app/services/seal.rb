# Seal Subscriptions, the app that owns the shop's instalment plan
# ("Partial Payments"). Shopify lets only the app that created a selling plan
# group add products to it, so the assignment goes through Seal's own
# Merchant API (docs/SHOPIFY.md, "The selling plan group").
module Seal
  class Error < StandardError; end

  # No token in the environment.
  class NotConfiguredError < Error; end

  # A change was asked of a client that may only read. Raised before
  # anything is sent.
  class ReadOnlyError < Error; end

  # The token was rejected.
  class AuthenticationError < Error; end

  # Seal answered with something other than what was asked for.
  class RequestError < Error
    attr_reader :status

    def initialize(message = nil, status: nil)
      super(message)
      @status = status
    end
  end
end
