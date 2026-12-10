module Admin
  # Whether a supplier's listing is in the shop, for the lists of the admin
  # interface: the prepared product it belongs to has a link to a product of
  # the shop (shop_products), whatever its latest push left open. The status
  # is the one a push last read, as the section "Shop" shows it
  # (Shopify::Overview); nothing here asks the shop. Product learns nothing
  # about the import layer: a list reads this for its page.
  module ShopLinks
    # The prepared product a listing belongs to: the first that has it as a
    # source, as Imports::Intake.linked finds it.
    PREPARED = "(SELECT MIN(prepared_product_sources.prepared_product_id) FROM prepared_product_sources " \
               "WHERE prepared_product_sources.product_id = products.id)".freeze
    IN_SHOP = "EXISTS (SELECT 1 FROM shop_products WHERE shop_products.prepared_product_id = #{PREPARED})".freeze

    # What a list shows about a listing. Without a prepared product it has
    # no link either; status (ACTIVE, DRAFT, …) and read_at are nil while no
    # push has read the shop's product it is linked to.
    Entry = Data.define(:prepared_product_id, :origin, :shopify_product_id, :status, :read_at) do
      def prepared? = !prepared_product_id.nil?
      def in_shop? = !shopify_product_id.nil?
      def created? = origin == "created"
    end

    module_function

    # The listings of a scope that are in the shop, or those that are not.
    def products(scope, in_shop:) = scope.where(in_shop ? IN_SHOP : "NOT #{IN_SHOP}")

    # { product ID => Entry } for the listings of a page: two queries,
    # whatever its length.
    def for(products)
      ids = products.map(&:id)
      return {} if ids.empty?

      rows = Product.where(id: ids).joins("LEFT JOIN shop_products ON shop_products.prepared_product_id = #{PREPARED}")
                    .pluck(:id, Arel.sql(PREPARED), "shop_products.origin", "shop_products.shopify_product_id")
                    .to_h { |id, *link| [ id, link ] }
      states = ShopPush.latest_states(rows.values.filter_map { |prepared, _, shop_id| prepared if shop_id })
      ids.to_h do |id|
        prepared, origin, shop_id = rows[id]
        state = states[prepared] if shop_id
        status = state&.status_of(shop_id)
        [ id, Entry.new(prepared_product_id: prepared, origin: origin, shopify_product_id: shop_id, status: status, read_at: (state.read_at if status)) ]
      end
    end
  end
end
