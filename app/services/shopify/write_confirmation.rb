module Shopify
  # The three things that have to be said before anything is written to the
  # shop: who, which products, and which shop (AGENTS.md). The shop is the
  # configured domain as it was named: typed for the task (CONFIRM), read on
  # the page whose button a person pressed in the admin interface, or set by
  # the owner on the settings page or on the app for the scheduled run
  # (IMPORT_AUTOMATION_SHOP). The three places that build a client that may write ask this and nothing
  # else for it: the task shopify:push, ShopPushJob and
  # Imports::Automation::Writer (a draft, the stock alone, or the
  # activation of its own draft; #28, #30, #29).
  #
  #   confirmation = Shopify::WriteConfirmation.new(by: "Anna", products: [ 12 ], shop: "example.myshopify.com")
  #   confirmation.confirmed?   # all three said, and the shop is the configured one
  #   confirmation.missing      # :name, :products or :shop, the first that is not
  class WriteConfirmation
    attr_reader :by, :products, :shop, :domain

    def initialize(by:, products:, shop:, domain: FeedSettings.shopify_shop_domain)
      @by = by.to_s.strip.presence
      @products = Array(products).compact
      @shop = shop.to_s.strip
      @domain = domain
    end

    def missing
      return :name if by.nil?
      return :products if products.empty?

      :shop unless domain.present? && shop == domain
    end

    def confirmed? = missing.nil?
  end
end
