module Admin
  class ProductsController < BaseController
    # The sort orders of the list, where they always were (Admin::CatalogList).
    SORTS = CatalogList::SORTS

    before_action :set_product, only: %i[show history refetch reparse retry_images review]

    def index
      @suppliers = Supplier.order(:name)
      # The list's filters and sort order in one object: the rows, the tabs' numbers and the chips (Admin::CatalogList).
      @list = CatalogList.new(request.query_parameters)
      @sort, @direction = @list.sort, @list.direction
      @products = paginate(@list.scope)
      @shop_links = ShopLinks.for(@products)
      # What happens next with those that are prepared and not in the shop, from the object the filter asks (Admin::ShopOutlook).
      @outlooks = @list.outlook.for(@shop_links.values)
      @attention = @list.attention(@products.map(&:id))
      # A search, a select or a page link reloads the frame alone: the list, its tabs and its chips.
      render(partial: "list") if turbo_frame_request_id == "products"
    end

    # The supplier's data as the feed stores it. Its changes stand on History alone (owner, decision AK of #77).
    def show
      @snapshot = @product.snapshot
      @head = ProductHead.new(@product)
    end

    # What happened to the product: the supplier's changes, the steps of its
    # preparation, a person's decisions, and what the model work cost.
    def history
      @changes = @product.changes_log.includes(:sync_run).limit(100)
      @prepared = Imports::Intake.linked(@product)
      @steps = @prepared ? @prepared.steps.to_a : []
      @decisions = @prepared ? @prepared.decisions.recent.limit(100).to_a : []
      @images = @prepared ? @prepared.images.includes(:image_review).to_a : []
      @ai_requests = AiRequest.where(product_id: @product.id).order(started_at: :desc, id: :desc).limit(100).to_a
      # The totals of the model work are the head's, so that "Model cost" in the head and this tab count them once.
      @head = ProductHead.new(@product, prepared: @prepared, steps: @steps, images: @images)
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
  end
end
