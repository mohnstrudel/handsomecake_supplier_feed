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
      @state = params[:state] if PreparedProduct::STATES.include?(params[:state])
      @hold = params[:hold] if PreparedProduct::HOLDS.include?(params[:hold])
      @prepared = paginate(filtered.order(updated_at: :desc, id: :desc))
    end

    # Reads the shop's stock of every variant the import knows, in a job:
    # queries only (Stock::Reconciliation). Nothing schedules it.
    def reconcile_stock
      return redirect_to(admin_imports_path, alert: "Shopify is not configured: the shop cannot be read. See docs/SHOPIFY.md.") unless FeedSettings.shopify_configured?

      StockReconciliationJob.perform_later
      redirect_to admin_imports_path, notice: "Reading the shop's stock of every variant… Nothing is written. The numbers here follow once the job is done."
    end

    private

    def filtered
      scope = PreparedProduct.includes(:franchise, :variants, :sources)
      scope = scope.where(state: @state) if @state
      scope = scope.where(hold: @hold) if @hold
      query = text_param(:q) or return scope

      pattern = "%#{PreparedProduct.sanitize_sql_like(query)}%"
      scope.where(
        "prepared_products.title ILIKE :q OR prepared_products.character ILIKE :q OR prepared_products.import_key ILIKE :q " \
        "OR EXISTS (SELECT 1 FROM prepared_variants pv WHERE pv.prepared_product_id = prepared_products.id AND pv.sku ILIKE :q)", q: pattern
      )
    end
  end
end
