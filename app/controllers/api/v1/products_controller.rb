module Api
  module V1
    # Products.
    #
    # Ordering (stable, newest first, ties broken by id):
    #   GET /products, /products/latest   published_at DESC, id DESC
    #   GET /products/updated             content_changed_at DESC, id DESC
    #
    # A product is "published" once its details have been extracted. Products
    # that are still pending or whose first extraction failed are listed only
    # when asked for with extraction_status=pending|failed, ordered by
    # first_seen_at instead.
    class ProductsController < BaseController
      def index
        render_products(order_column: query.listing_order_column)
      end

      def latest
        render_products(order_column: query.listing_order_column, default_limit: 20)
      end

      def updated
        since = time_param(:updated_since)
        page = paginate(query.scope.published, "content_changed_at", FeedSettings.api_page_size_default)
        changes = since ? ProductQuery.changes_since(page.records, since) : {}
        render_page(
          page,
          page.records.map { |product| ProductSerializer.new(product, view: view, changes: since ? changes.fetch(product.id, []) : nil).as_json },
          order: "content_changed_at desc, id desc"
        )
      end

      def show
        product = find_product
        render json: { data: ProductSerializer.new(product, view: view).as_json }
      end

      def changes
        product = find_product
        scope = product.changes_log.unscope(:order)
        scope = scope.where(detected_at: time_param(:since)..) if params[:since].present?
        scope = scope.where(change_type: list_param(:change_type, ProductChange::TYPES)) if params[:change_type].present?
        page = CursorPaginator.new(scope, order_column: "detected_at", limit: page_limit, cursor: params[:cursor]).page
        render_page(page, page.records.map { |change| ChangeSerializer.new(change).as_json }, order: "detected_at desc, id desc")
      end

      private

      def render_products(order_column:, default_limit: FeedSettings.api_page_size_default)
        scope = order_column == "published_at" ? query.scope.published : query.scope
        page = paginate(scope, order_column, default_limit)
        render_page(page, page.records.map { |product| ProductSerializer.new(product, view: view).as_json }, order: "#{order_column} desc, id desc")
      end

      def paginate(scope, order_column, default_limit)
        CursorPaginator.new(
          ProductQuery.with_details(scope),
          order_column: order_column, limit: page_limit(default: default_limit), cursor: params[:cursor]
        ).page
      end

      # The request's filters, validated here and applied by the query object
      # that the MCP endpoint uses as well.
      def query
        @query ||= ProductQuery.new(
          supplier: supplier_param,
          statuses: list_param(:extraction_status, Product::EXTRACTION_STATUSES),
          availabilities: list_param(:availability, Product::AVAILABILITIES),
          studio: params[:studio].presence,
          franchise: params[:franchise].presence,
          search: params[:q].presence,
          since: time_param(:since),
          updated_since: time_param(:updated_since)
        )
      end

      def find_product
        ProductQuery.find(params[:id].to_s.delete_suffix(".json"))
      end
    end
  end
end
