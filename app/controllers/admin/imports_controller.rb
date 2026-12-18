module Admin
  # Where the preparation of products stands: how many wait for what, what
  # the model work cost, and the list of prepared products.
  class ImportsController < BaseController
    def index
      # One reader for what the dashboard counts too (Admin::ShopNumbers).
      numbers = ShopNumbers.new
      @counts = numbers.states
      @held = PreparedProduct.where.not(hold: nil).group(:hold).count
      @successors_proposed = numbers.successors_proposed
      @not_taken_in = Product.published.not_delisted.where.not(id: PreparedProductSource.select(:product_id)).count
      @budget = Ai::Budget.new.summary
      @ai_blocker = Imports::Pipeline.ai_blocker
      @proposed_franchises = numbers.franchises_to_confirm
      @stock = Stock::Status.counts
      @stock_read_at = numbers.stock_read_at
      # The scheduled run: what an owner set, and what it recorded.
      @last_run = ImportRun.recent.first
      @dry_runs = ShopLinks.dry_run_counts(PreparedProduct.in_state("ready"))
      @state = params[:state] if PreparedProduct::STATES.include?(params[:state])
      @hold = params[:hold] if PreparedProduct::HOLDS.include?(params[:hold])
      @shop = params[:shop] if ShopLinks::FILTERS.include?(params[:shop])
      @successor = params[:successor] == "proposed"
      # What the scheduled run's stage 2 would create, or why a product waits (the runs page links here).
      @draft = params[:draft] if Imports::Automation::DraftCheck.filters.include?(params[:draft])
      # What the scheduled run would write of the stock, or why a product waits (#30).
      @stock_filter = params[:stock] if Imports::Automation::MaintenanceCheck.filters.include?(params[:stock])
      # What stage 3 would activate, or why a draft of the scheduled run waits (#29).
      @activation = params[:activation] if Imports::Automation::ActivationCheck.filters.include?(params[:activation])
      @prepared = paginate(filtered.order(updated_at: :desc, id: :desc))
      # A joined product has no listing of its own: its row leads to the product it went into.
      @joined_into = SuccessorCandidate.where(status: "joined", successor_id: @prepared.select(&:joined?).map(&:id))
                                       .includes(prepared_product: :sources).index_by(&:successor_id)
      # The small image of each listed product: an image that is not
      # approved is never shown here, small or large, so a product without
      # one gets the placeholder.
      @thumbnails = PreparedImage.first_approved_urls(@prepared.map(&:id))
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
      scope = ShopLinks.prepared(scope, @shop) if @shop
      scope = scope.successor_proposed if @successor
      scope = scope.where(id: Imports::Automation::DraftCheck.new.ids_with(@draft)) if @draft
      scope = scope.where(id: Imports::Automation::MaintenanceCheck.new.ids_with(@stock_filter)) if @stock_filter
      scope = scope.where(id: Imports::Automation::ActivationCheck.new.ids_with(@activation)) if @activation
      query = text_param(:q) or return scope

      pattern = "%#{PreparedProduct.sanitize_sql_like(query)}%"
      scope.where(
        "prepared_products.title ILIKE :q OR prepared_products.character ILIKE :q OR prepared_products.import_key ILIKE :q " \
        "OR EXISTS (SELECT 1 FROM prepared_variants pv WHERE pv.prepared_product_id = prepared_products.id AND pv.sku ILIKE :q)", q: pattern
      )
    end
  end
end
