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
      UNPUBLISHED_STATUSES = %w[pending failed].freeze
      CHANGES_PER_PRODUCT = 25

      def index
        render_products(order_column: listing_order_column)
      end

      def latest
        render_products(order_column: listing_order_column, default_limit: 20)
      end

      def updated
        since = time_param(:updated_since)
        page = paginate(filtered_scope.published, "content_changed_at", FeedSettings.api_page_size_default)
        changes = since ? changes_since(page.records, since) : {}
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
        scope = order_column == "published_at" ? filtered_scope.published : filtered_scope
        page = paginate(scope, order_column, default_limit)
        render_page(page, page.records.map { |product| ProductSerializer.new(product, view: view).as_json }, order: "#{order_column} desc, id desc")
      end

      def paginate(scope, order_column, default_limit)
        CursorPaginator.new(
          scope.includes(:supplier, images: :variant_images, variants: :variant_images),
          order_column: order_column, limit: page_limit(default: default_limit), cursor: params[:cursor]
        ).page
      end

      def statuses
        @statuses ||= list_param(:extraction_status, Product::EXTRACTION_STATUSES)
      end

      # Unpublished products have no published_at, so a listing that asks for
      # them (alone or together with published ones) is ordered by discovery time.
      def listing_order_column
        statuses.present? && statuses.intersect?(UNPUBLISHED_STATUSES) ? "first_seen_at" : "published_at"
      end

      def filtered_scope
        scope = Product.all
        if (supplier = supplier_param)
          scope = scope.where(supplier: supplier)
        end
        scope = scope.where(extraction_status: statuses) if statuses.present?
        if (availabilities = list_param(:availability, Product::AVAILABILITIES))
          scope = scope.where(availability: availabilities)
        end
        scope = scope.where("lower(products.studio) = ?", params[:studio].to_s.strip.downcase) if params[:studio].present?
        scope = scope.where("lower(products.franchise) = ?", params[:franchise].to_s.strip.downcase) if params[:franchise].present?
        scope = scope.search(params[:q]) if params[:q].present?
        if (since = time_param(:since))
          # `since` means "newly discovered and available since".
          scope = scope.where(listing_order_column => since..)
        end
        if (updated_since = time_param(:updated_since))
          # Meaningful content changes only; a re-scrape that finds nothing new does not count.
          scope = scope.where(content_changed_at: updated_since..)
        end
        scope
      end

      # Accepts the numeric id or "<supplier>:<external_id>", e.g. "fnc:21577".
      def find_product
        scope = Product.includes(:supplier, images: :variant_images, variants: :variant_images)
        id = params[:id].to_s.delete_suffix(".json")
        if (match = id.match(/\A([a-z0-9_-]+):(.+)\z/i))
          scope.for_supplier_slug(match[1].downcase).find_by!(external_id: match[2])
        else
          raise ActiveRecord::RecordNotFound unless id.match?(/\A\d+\z/)

          scope.find(id)
        end
      end

      def changes_since(products, since)
        ProductChange.where(product_id: products.map(&:id), detected_at: since..).order(detected_at: :desc, id: :desc)
                     .group_by(&:product_id).transform_values { |changes| changes.first(CHANGES_PER_PRODUCT) }
      end
    end
  end
end
