module Shopify
  # The three things that have to be said before anything is written to the
  # shop: who, which products, and which shop (AGENTS.md). The shop is the
  # configured domain as it was named: typed for the task (CONFIRM), read on
  # the page whose button a person pressed in the admin interface, or set by
  # the owner on the settings page or on the app for the scheduled run
  # (IMPORT_AUTOMATION_SHOP). The four places that build a client that may write ask this and nothing
  # else for it: the task shopify:push, ShopPushJob,
  # Imports::Automation::Writer (a draft, the stock with "Released in China", or the
  # activation of its own draft; #28, #30, #29) and FranchisePushJob, for
  # which the second thing said is one franchise instead of products (#115).
  #
  #   confirmation = Shopify::WriteConfirmation.new(by: "Anna", products: [ 12 ], shop: "example.myshopify.com")
  #   confirmation.confirmed?   # all three said, and the shop is the configured one
  #   confirmation.missing      # :name, :products or :shop, the first that is not
  class WriteConfirmation
    attr_reader :by, :products, :franchise, :shop, :domain

    # products: the prepared products of a push. franchise: the one
    # franchise whose entry FranchisePushJob creates (#115), in place of
    # products: a write is of the one or of the other, never of both.
    def initialize(by:, shop:, products: nil, franchise: nil, domain: FeedSettings.shopify_shop_domain)
      raise ArgumentError, "A write is of products or of one franchise's entry, not of both." if products && franchise

      @by = by.to_s.strip.presence
      @of_products = !products.nil?
      @products = Array(products).compact
      @franchise = franchise
      @shop = shop.to_s.strip
      @domain = domain
    end

    def missing
      return :name if by.nil?
      return :products if @of_products && products.empty?
      return :franchise if !@of_products && franchise.nil?

      :shop unless domain.present? && shop == domain
    end

    def confirmed? = missing.nil?
  end
end
