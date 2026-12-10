module Admin
  # Where the preparation of products stands: how many wait for what, what
  # the model work cost, and the list of prepared products.
  class ImportsController < BaseController
    def index
      @counts = PreparedProduct.group(:state).count
      @held = PreparedProduct.where.not(hold: nil).group(:hold).count
      @not_taken_in = Product.published.not_delisted.where.not(id: PreparedProductSource.select(:product_id)).count
      @budget = Ai::Budget.new.summary
      @ai_blocker = Imports::Pipeline.ai_blocker
      @proposed_franchises = Franchise.proposed.count
      @stock = Stock::Status.counts
      @stock_read_at = ShopVariant.maximum(:shop_read_at)
      # The scheduled run: what the owner set on the app, and what it recorded.
      @last_run = ImportRun.recent.first
      @dry_runs = ShopLinks.dry_run_counts(PreparedProduct.in_state("ready"))
      @state = params[:state] if PreparedProduct::STATES.include?(params[:state])
      @hold = params[:hold] if PreparedProduct::HOLDS.include?(params[:hold])
      @shop = params[:shop] if ShopLinks::FILTERS.include?(params[:shop])
      @prepared = paginate(filtered.order(updated_at: :desc, id: :desc))
      @thumbnails = thumbnails(@prepared)
    end

    # Reads the shop's stock of every variant the import knows, in a job:
    # queries only (Stock::Reconciliation). Nothing schedules it.
    def reconcile_stock
      return redirect_to(admin_imports_path, alert: "Shopify is not configured: the shop cannot be read. See docs/SHOPIFY.md.") unless FeedSettings.shopify_configured?

      StockReconciliationJob.perform_later
      redirect_to admin_imports_path, notice: "Reading the shop's stock of every variant… Nothing is written. The numbers here follow once the job is done."
    end

    private

    # The small image of each listed product: its first approved image, as
    # the "Prepared data" tab shows it. An image that is not approved is never
    # shown here, small or large, so a product without one gets the
    # placeholder. One query for the page, whatever its length.
    def thumbnails(prepared)
      PreparedImage.approved.where(prepared_product_id: prepared.map(&:id)).joins(:product_image)
                   .order(:prepared_product_id, :position, :id)
                   .pluck(:prepared_product_id, "product_images.thumbnail_url", "product_images.original_url")
                   .each_with_object({}) { |(id, thumbnail, original), urls| urls[id] ||= thumbnail.presence || original }
    end

    def filtered
      scope = PreparedProduct.includes(:franchise, :variants, :sources)
      scope = scope.where(state: @state) if @state
      scope = scope.where(hold: @hold) if @hold
      scope = ShopLinks.prepared(scope, @shop) if @shop
      query = text_param(:q) or return scope

      pattern = "%#{PreparedProduct.sanitize_sql_like(query)}%"
      scope.where(
        "prepared_products.title ILIKE :q OR prepared_products.character ILIKE :q OR prepared_products.import_key ILIKE :q " \
        "OR EXISTS (SELECT 1 FROM prepared_variants pv WHERE pv.prepared_product_id = prepared_products.id AND pv.sku ILIKE :q)", q: pattern
      )
    end
  end
end
