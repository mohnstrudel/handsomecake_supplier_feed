module Admin
  # Where the preparation of products stands: how many wait for what, what
  # the model work cost, and the list of prepared products.
  class ImportsController < BaseController
    def index
      # The list's filters in one object: the rows, the tabs' numbers and the chips (Admin::ImportList).
      @list = ImportList.new(request.query_parameters)
      # One reader for what the dashboard counts too (Admin::ShopNumbers).
      numbers = ShopNumbers.new
      @counts = numbers.states
      @held = @list.hold_counts
      @successors_proposed = numbers.successors_proposed
      @not_taken_in = numbers.not_prepared
      @budget = Ai::Budget.new.summary
      @ai_blocker = Imports::Pipeline.ai_blocker
      @proposed_franchises = numbers.franchises_to_confirm
      @stock = Stock::Status.counts
      @stock_read_at = numbers.stock_read_at
      # The scheduled run: what an owner set, and what it recorded.
      @last_run = ImportRun.recent.first
      @dry_runs = ShopLinks.dry_run_counts(PreparedProduct.in_state("ready"))
      @state, @hold, @shop, @draft, @stock_filter, @activation = @list.state, @list.hold, @list.shop, @list.draft, @list.stock, @list.activation
      @successor = @list.successor.present?
      @prepared = paginate(@list.scope)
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
  end
end
