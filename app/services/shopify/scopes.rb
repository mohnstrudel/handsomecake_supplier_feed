module Shopify
  # The access scopes the app needs, by what they are needed for. The
  # inspection compares them with what the shop granted.
  module Scopes
    # Reading how the shop is set up (Shopify::Inspection). Nothing else is
    # needed until products are written.
    INSPECTION = %w[
      read_products read_inventory read_locations read_publications read_translations read_locales
      read_metaobjects read_metaobject_definitions read_purchase_options
    ].freeze

    # Creating and maintaining products: the product with variants, media
    # and metafields, its stock, its sales channels, its translations, and
    # the attempt to attach the selling plan group.
    IMPORT = %w[write_products write_inventory write_publications write_translations write_purchase_options].freeze

    # Creating an entry (a franchise, a studio) the shop does not have yet.
    # Only needed if the owner wants the import to do that.
    OPTIONAL = %w[write_metaobjects].freeze

    # What Shopify::Push needs before it sends anything: the product with
    # variants, media and metafields, the starting stock, the sales channels
    # and the translations. The instalment plan is Seal's and needs no scope
    # of Shopify's.
    WRITING = %w[write_products write_inventory write_publications write_translations].freeze

    # Keeping the stock (Shopify::Maintenance, docs/SHOPIFY.md, "Stock"):
    # reading the levels and receiving inventory_levels/update
    # (read_inventory), writing them (write_inventory), and for a product the
    # import created its price, cost and warehouse location, for one whose
    # stock was taken over "Released in China", and a discount a person
    # entered, for a product of either origin (write_products).
    # Sales are followed through the levels, not through orders: no
    # read_orders, and no customer data (owner, 2026-12-10).
    STOCK = %w[read_inventory write_inventory write_products].freeze

    module_function

    # A write scope includes reading the same resource.
    def covered?(scope, granted)
      granted.include?(scope) || (scope.start_with?("read_") && granted.include?(scope.sub("read_", "write_")))
    end

    def missing(scopes, granted) = scopes.reject { |scope| covered?(scope, granted) }
  end
end
