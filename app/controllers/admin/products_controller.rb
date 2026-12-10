module Admin
  class ProductsController < BaseController
    SORTS = {
      "first_seen" => "products.first_seen_at",
      "title" => "lower(products.original_title)",
      "studio" => "lower(products.studio)",
      "franchise" => "lower(products.franchise)",
      "price" => "products.min_full_price",
      "variants" => "variants_count",
      "availability" => "products.availability",
      "images" => "images_count",
      "status" => "products.extraction_status"
    }.freeze
    FLAGS = %w[needs_review missing_images unknown_price delisted].freeze
    SHOP_FILTERS = %w[yes no].freeze

    before_action :set_product, only: %i[show history refetch reparse retry_images review]

    def index
      @suppliers = Supplier.order(:name)
      @sort = SORTS.key?(params[:sort]) ? params[:sort] : "first_seen"
      @direction = params[:direction] == "asc" ? "asc" : "desc"

      scope = filtered(Product.includes(:supplier)).select(
        "products.*",
        "(SELECT COUNT(*) FROM product_images pi WHERE pi.product_id = products.id) AS images_count",
        "(SELECT COUNT(*) FROM product_variants pv WHERE pv.product_id = products.id) AS variants_count"
      ).order(Arel.sql("#{SORTS.fetch(@sort)} #{@direction} NULLS LAST, products.id DESC"))
      @products = paginate(scope)
      @shop_links = ShopLinks.for(@products)
    end

    def show
      @changes = @product.changes_log.includes(:sync_run).limit(50)
      @snapshot = @product.snapshot
    end

    # What happened to the product: the supplier's changes, the steps of its
    # preparation, a person's decisions, and what the model work cost.
    def history
      @changes = @product.changes_log.includes(:sync_run).limit(100)
      @prepared = Imports::Intake.linked(@product)
      @steps = @prepared ? @prepared.steps.to_a : []
      @decisions = @prepared ? @prepared.decisions.recent.limit(100).to_a : []
      @images = @prepared ? @prepared.images.includes(:image_review).to_a : []
      requests = AiRequest.where(product_id: @product.id)
      @ai_requests = requests.order(started_at: :desc, id: :desc).limit(100).to_a
      @ai_totals = {
        calls: requests.paid.count, cached: requests.where(status: "cached").count, cost: requests.paid.sum(:estimated_cost),
        input: requests.paid.sum(:input_tokens), output: requests.paid.sum(:output_tokens)
      }
    end

    def new
      @url = params[:url].to_s
    end

    # Manual import of a single product by its supplier URL.
    def create
      @url = params[:url].to_s.strip
      result = Synchronization::ManualImport.new(@url).call
      ProductFetchJob.perform_later(result.product.id)
      redirect_to admin_product_path(result.product),
                  notice: result.created ? "Product registered. Fetching details from #{result.supplier.name}…" : "This product is already known. Fetching fresh details…"
    rescue Suppliers::UnsupportedUrlError => e
      flash.now[:alert] = e.message
      render :new, status: :unprocessable_content
    end

    def refetch
      queue_fetch("Re-fetching product details from the supplier…")
    end

    def retry_images
      queue_fetch("Re-fetching the product and verifying its gallery again…", recheck_images: true)
    end

    # Re-runs the parser on the stored snapshot; nothing is requested from the supplier.
    def reparse
      result = Synchronization::ProductSync.new(supplier: @product.supplier, adapter: offline_adapter).reparse(@product)
      if result.failed?
        redirect_to admin_product_path(@product), alert: "Parser run failed: #{result.error.message}"
      else
        redirect_to admin_product_path(result.product), notice: "Parser re-run on the stored snapshot: #{result.outcome} (#{result.changes.size} change(s))."
      end
    end

    def review
      if params[:state] == "reopen"
        @product.update!(needs_review: true, reviewed_at: nil)
        redirect_to admin_product_path(@product), notice: "Product flagged for review."
      else
        @product.update!(needs_review: false, reviewed_at: Time.current)
        redirect_to admin_product_path(@product), notice: "Normalised data marked as reviewed."
      end
    end

    private

    def set_product
      @product = Product.includes(:supplier, images: :variants, variants: :images).find(params[:id])
    end

    def queue_fetch(message, recheck_images: false)
      @product.update!(refetch_requested_at: Time.current)
      ProductFetchJob.perform_later(@product.id, recheck_images: recheck_images)
      redirect_to admin_product_path(@product), notice: message
    end

    # Parsing needs no network; give the adapter a client that cannot make requests.
    def offline_adapter
      @product.supplier.adapter_instance(http: Http::Client.new(guard: Http::UrlGuard.new(allowed_hosts: [])))
    end

    def filtered(scope)
      query, supplier, studio, franchise, days, shop = %i[q supplier studio franchise days shop].map { |name| text_param(name) }
      scope = scope.search(query) if query
      scope = scope.for_supplier_slug(supplier) if supplier
      scope = scope.where(extraction_status: params[:status]) if Product::EXTRACTION_STATUSES.include?(params[:status])
      scope = scope.where(availability: params[:availability]) if Product::AVAILABILITIES.include?(params[:availability])
      scope = scope.where("products.studio ILIKE ?", "%#{Product.sanitize_sql_like(studio)}%") if studio
      scope = scope.where("products.franchise ILIKE ?", "%#{Product.sanitize_sql_like(franchise)}%") if franchise
      scope = scope.where(first_seen_at: days.to_i.days.ago..) if days.to_i.positive?
      scope = scope.where(first_seen_at: Time.current.beginning_of_day..) if days == "today"
      scope = ShopLinks.products(scope, in_shop: shop == "yes") if SHOP_FILTERS.include?(shop)

      case params[:flag]
      when "needs_review" then scope.needing_review
      when "missing_images" then scope.without_images
      when "unknown_price" then scope.with_unknown_full_price
      when "delisted" then scope.where.not(delisted_at: nil)
      else scope
      end
    end
  end
end
