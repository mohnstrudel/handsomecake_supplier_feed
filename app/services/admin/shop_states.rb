module Admin
  # Where a listing stands in the shop, as one word a listing, for the tabs of
  # the supplier catalog (#171): the states of Admin::ShopLinksHelper#shop_state,
  # worked out by the database, so that thousands of listings are counted and
  # filtered in one query. A row of the list gets its state from its
  # Admin::ShopLinks::Entry and its Admin::ShopOutlook; the two follow the same
  # rules, and spec/services/admin/shop_states_spec.rb compares them for every
  # state. The verdict on a ready product is not worked out here: which ones are
  # planned is Admin::ShopOutlook's answer.
  #
  #   states = Admin::ShopStates.new(planned: -> { outlook.planned_ids })
  #   states.counts(scope)              # { "active" => 12, "draft" => 3, … }
  #   states.products(scope, "draft")   # the listings of a scope with that state
  class ShopStates
    # Of a listing the shop has: its status there, "unread" while no push has
    # read it or for a status the app has no word for.
    IN_SHOP = %w[active draft archived unlisted unread].freeze
    # The shop had it, and the latest push that looked did not find it.
    GONE = "gone".freeze
    # Of any other: what happens next (ShopOutlook::KINDS), "none" where the
    # app has nothing to say of it, "not_prepared" without a prepared product.
    NOT_IN_SHOP = (ShopOutlook::KINDS + %w[none not_prepared]).freeze
    ALL = (IN_SHOP + [ GONE ] + NOT_IN_SHOP).freeze

    # The prepared product of a listing, its link, and whether the shop had it
    # when a push last looked: one row a listing.
    JOINS = <<~SQL.squish.freeze
      LEFT JOIN prepared_products ON prepared_products.id = #{ShopLinks::PREPARED}
      LEFT JOIN shop_products ON shop_products.prepared_product_id = prepared_products.id
      LEFT JOIN LATERAL (
        SELECT shop_pushes.product_status, shop_pushes.shopify_product_id FROM shop_pushes
        WHERE shop_pushes.prepared_product_id = shop_products.prepared_product_id AND #{ShopPush::LOOKED}
        ORDER BY shop_pushes.id DESC LIMIT 1
      ) looked ON looked.shopify_product_id = shop_products.shopify_product_id
    SQL
    MISSING = "(looked.shopify_product_id IS NOT NULL AND looked.product_status IS NULL)".freeze
    STATE = <<~SQL.squish.freeze
      CASE
        WHEN prepared_products.id IS NULL THEN 'not_prepared'
        WHEN shop_products.id IS NOT NULL AND NOT #{MISSING} THEN
          CASE looked.product_status WHEN 'ACTIVE' THEN 'active' WHEN 'DRAFT' THEN 'draft' WHEN 'ARCHIVED' THEN 'archived' WHEN 'UNLISTED' THEN 'unlisted' ELSE 'unread' END
        WHEN shop_products.id IS NOT NULL AND NOT #{ShopLinks::EXCLUDED} THEN 'gone'
        WHEN prepared_products.hold = 'joined' THEN 'joined'
        WHEN #{ShopLinks::EXCLUDED} THEN 'excluded'
        WHEN prepared_products.hold = 'paused' THEN 'paused'
        WHEN prepared_products.hold IS NOT NULL THEN 'none'
        WHEN prepared_products.state IN ('new', 'waiting') THEN 'preparing'
        WHEN prepared_products.state IN ('failed', 'review') THEN prepared_products.state
        WHEN prepared_products.state = 'ready' THEN CASE WHEN prepared_products.id IN (:planned) THEN 'planned' ELSE 'waits' END
        ELSE 'none'
      END
    SQL

    # planned: gives the IDs of the ready prepared products the scheduled run
    # goes on with by itself; asked once, and only where they matter.
    def initialize(planned:)
      @planned = planned
    end

    # { state => count } of the listings of a scope, without those with none. One query.
    def counts(scope) = Product.where(id: scope.reselect(:id)).joins(JOINS).group(Arel.sql(state_sql)).count

    # The listings of a scope with one of these states.
    def products(scope, *states)
      unknown = states - ALL
      raise ArgumentError, "unknown state #{unknown.first.inspect}" if unknown.any?

      scope.where(id: Product.joins(JOINS).where(Arel.sql(state_sql(states)).in(states)).select(:id))
    end

    private

    # An empty list of planned products would be IN (NULL), which is never true: what is ready then waits.
    def state_sql(states = ALL)
      planned = states.intersect?(ShopOutlook::FILTERS) ? (@planned_ids ||= @planned.call) : []
      ApplicationRecord.sanitize_sql_array([ STATE, { planned: planned } ])
    end
  end
end
