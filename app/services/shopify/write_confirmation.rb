module Shopify
  # The three things a person has to say before anything is written to the
  # shop: who, which products, and which shop (AGENTS.md). The shop is the
  # configured domain as the person named it: typed for the task (CONFIRM),
  # read on the page whose button they pressed in the admin interface. The
  # two places that build a client that may write ask this and nothing else
  # for it: the task shopify:push and ShopPushJob.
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
